#!/bin/bash
# Make the installer self-contained apart from the versioned Linux executable.
set -euo pipefail
[[ $# -ge 2 && $# -le 3 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.-]+)?$ ]] ||
    { echo 'usage: package-installer.sh VERSION ASSET_DIRECTORY [x86_64|aarch64]' >&2; exit 1; }
version=$1
assets=$2
deploy=$(cd "$(dirname "$0")/../deploy" && pwd)
# A local build packages one target. The release job requires both fresh binaries.
case "${3:-both}" in
    both) targets=(x86_64 aarch64) ;;
    x86_64|aarch64) targets=("$3") ;;
    *) echo 'unsupported installer target' >&2; exit 1 ;;
esac
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# A pipe may end mid-download. The shell reads the complete function before calling it.
{
    cat <<'HEADER'
#!/bin/sh
set -eu
install_release() {
    case "$(uname -sm)" in
HEADER
    for arch in "${targets[@]}"; do
        asset=rivulet-linux-$arch-musl
        digest=$(sha256sum < "$assets/$asset")
        case $arch in
            x86_64) echo "        'Linux x86_64')" ;;
            aarch64) echo "        'Linux aarch64'|'Linux arm64')" ;;
        esac
        printf '            asset=%s\n            digest=%s ;;\n' "$asset" "${digest%% *}"
    done
    cat <<'HEADER'
        *) echo 'No Rivulet package for this platform.' >&2; exit 1 ;;
    esac
    if [ "${1:-}" = --help ]; then
        echo 'Usage: sh install.sh [--check] [https://example.org[/prefix] [port]]'
        echo 'Run without arguments to upgrade or enter a URL for a fresh installation.'
        return
    fi
    if [ "$#" -eq 0 ] && [ ! -e /etc/systemd/system/rivulet.service ]; then
        printf 'Public HTTPS URL (for example https://example.org/rivulet): ' >&2
        IFS= read -r url < /dev/tty
        set -- "$url"
    fi
    case "${1:-}" in
        --check) [ "$#" -le 3 ] || exit 2 ;;
        *) [ "$#" -le 2 ] || exit 2 ;;
    esac
    umask 077
    work=$(mktemp -d /tmp/rivulet.XXXXXXXX)
    trap 'rm -rf -- "$work"' EXIT
    cd "$work"
    mkdir deploy
HEADER
    for file in install.sh upgrade.sh rivulet-ctl rivulet.service nginx-rivulet.conf; do
        printf "    cat > 'deploy/%s' <<'RIVULET_FILE'\n" "$file"
        cat "$deploy/$file"
        echo RIVULET_FILE
    done
    printf '    release=https://github.com/makoni/rivulet/releases/download/v%s\n' "$version"
    cat <<'FOOTER'
    # Reuse matching bytes, but always run the same validation and locked installer.
    installed=
    if [ "${1:-}" != --check ] && [ -f /etc/systemd/system/rivulet.service ] &&
        [ -x /usr/local/bin/rivulet ] && [ -x /usr/local/sbin/rivulet-ctl ]; then
        installed=$(sha256sum < /usr/local/bin/rivulet)
    fi
    echo "$digest  $asset" > "$asset.sha256"
    if [ "${installed%% *}" = "$digest" ]; then
        cp /usr/local/bin/rivulet "$asset"
    else
        echo "Downloading $release/$asset" >&2
        curl -q --proto '=https' --proto-redir '=https' -fsSL --retry 2 --output "$asset" "$release/$asset"
    fi
    if [ "${1:-}" = --check ]; then bash deploy/install.sh "$@"; return; fi
    bash deploy/install.sh --check "$@"
    if [ "$(id -u)" = 0 ]; then
        bash deploy/install.sh "$@"
    else
        sudo bash deploy/install.sh "$@"
    fi
}
{ install_release "$@"; }
FOOTER
} > "$work/install.sh"
sh -n "$work/install.sh"
install -m 0755 "$work/install.sh" "$assets/install.sh"
