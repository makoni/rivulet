#!/usr/bin/env bash
set -euo pipefail

# Run the packaged binary in the repository's scratch image, with no Swift runtime on disk.
cd "$(dirname "$0")/.."
assets="${RIVULET_BUILD_DIR:-.build/static}/assets"
source Scripts/release-target.sh
(cd "$assets" && sha256sum --check "$asset.sha256")

work=$(mktemp -d)
server=
volume=
cleanup() {
    if [ -n "$server" ]; then docker rm -f "$server" >/dev/null || true; fi
    if [ -n "$volume" ]; then docker volume rm "$volume" >/dev/null || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

install -m 0700 "$assets/$asset" "$work/rivulet"
image=$(docker build --platform "$platform" --quiet --file Dockerfile "$work")
volume=$(docker volume create)
options=(--platform "$platform" --read-only --cap-drop ALL --security-opt no-new-privileges:true
    --tmpfs "/tmp:mode=1777,noexec,nosuid,nodev" --volume "$volume:/var/lib/rivulet"
    --env DATABASE_URL=/var/lib/rivulet/rivulet.db)
test "$(docker inspect --format '{{.Config.User}}' "$image")" = "10001:10001"
version=$(sed -n 's/.*public static let version = "\([^"]*\)".*/\1/p' Sources/RivuletCore/RivuletCore.swift)
test -n "$version"
test "$(docker run --rm --platform "$platform" --network none "$image" version)" = "rivulet $version"
docker run --rm --network none "${options[@]}" "$image" migrate
server=$(docker run --detach "${options[@]}" --env RUN_MIGRATIONS=false \
    --env LISTEN_ADDR=0.0.0.0:8080 --publish 127.0.0.1::8080 "$image" serve)
address=$(docker port "$server" 8080/tcp)
# Docker can accept and reset a connection before the application starts listening.
for attempt in {1..11}; do
    if curl -q --noproxy '*' --fail --silent --max-time 5 "http://$address/healthz" | grep -qx OK; then
        break
    fi
    if [ "$attempt" -eq 11 ]; then
        echo "No OK response from http://$address/healthz" >&2
        docker logs "$server" >&2
        exit 1
    fi
    sleep 1
done
curl -q --noproxy '*' --fail --silent --show-error --max-time 15 "http://$address/readiness" >/dev/null
docker stop --timeout 15 "$server" >/dev/null
test "$(docker inspect --format '{{.State.ExitCode}}' "$server")" = 0
echo "rivulet $version passed the static Linux $arch smoke test"
