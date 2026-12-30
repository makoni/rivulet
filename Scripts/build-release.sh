#!/usr/bin/env bash
set -euo pipefail

# Build and check the static musl binary with the Swift Static Linux SDK.
# Stage the checked executable, installer and SHA-256 checksum in the build directory's assets folder.
#
# Checks: the SDK is installed and declares the triple; the artifact is a statically linked
# executable; `rivulet version` prints the version the source declares; `migrate` and
# `status --json` work on a fresh database inside the static binary.
#
# Environment (optional):
#   RIVULET_SWIFT_SDK      SDK name (default below)
#   RIVULET_STATIC_TRIPLE  target triple (default: native Linux CPU)
#   RIVULET_BUILD_DIR      scratch path (default .build/static)
#   RIVULET_SKIP_BUILD=1   check an artifact already on disk without rebuilding
#
# Usage: Scripts/build-release.sh

SDK="${RIVULET_SWIFT_SDK:-swift-6.4.4-RELEASE_static-linux-0.1.0}"
OUT="${RIVULET_BUILD_DIR:-.build/static}"
SKIP_BUILD="${RIVULET_SKIP_BUILD:-0}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() { printf 'check failed: %s\n' "$1" >&2; exit 1; }

cd "$REPO"
source Scripts/release-target.sh

if ! command -v swift >/dev/null 2>&1; then
    fail "the run needs the Swift toolchain on PATH"
fi

version=${SDK#swift-}
version=${version%%-RELEASE*}
swift --version | grep -Fq "Swift version $version " || fail "expected Swift $version"

# Let SwiftPM locate the SDK and validate the target using the same environment as the build.
if ! swift sdk configure --show-configuration "$SDK" "$TRIPLE" >/dev/null; then
    fail "SwiftPM could not resolve ${SDK} for ${TRIPLE}"
fi

if [ "$SKIP_BUILD" != "1" ]; then
    swift build -c release --force-resolved-versions --swift-sdk "$SDK" --triple "$TRIPLE" --scratch-path "$OUT"
fi

original="$OUT/out/Products/Release-staticlinux-$arch/rivulet"
if [ ! -x "$original" ]; then
    fail "the build did not leave the artifact the run reads (${original})"
fi

# Leave SwiftPM's output intact. Check the same bytes that will be distributed.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
BIN="$work/$asset"
strip_tool=strip
if [[ $arch != "$host" ]]; then strip_tool=llvm-strip; fi
"$strip_tool" --strip-debug -o "$BIN" "$original"

# Check: the artifact is statically linked.
description=$(LC_ALL=C file -b "$BIN")
if [[ $description != *"$machine"* || $description != *"statically linked"* ]]; then
    fail "expected a statically linked $arch executable, found $description"
fi

# Check: the artifact runs and prints the version the source declares.
declared="$(sed -n 's/.*public static let version = "\([^"]*\)".*/\1/p' \
    "$REPO/Sources/RivuletCore/RivuletCore.swift" || true)"
if [ -z "$declared" ]; then
    fail "the run cannot read the version the source declares"
fi
answer="$("$BIN" version)"
if [ "$answer" != "rivulet ${declared}" ]; then
    fail "the artifact answers with ${answer}, not the version the source declares (${declared})"
fi

# Check: the storage layer works inside the static binary, on a database built for this run.
db="$work/release-check.db"
applied="$(DATABASE_URL="$db" "$BIN" migrate 2>/dev/null | tail -1)"
case "$applied" in
    "Applied "*) ;;
    *) fail "the static binary did not apply the schema: ${applied}" ;;
esac
json="$(DATABASE_URL="$db" "$BIN" status --json)"
if ! printf '%s' "$json" | grep -q '"feeds":\[\]'; then
    fail "status --json on a fresh database did not answer an empty feed list: ${json}"
fi

printf 'static build: %s (%s bytes, %s)\n' "$BIN" "$(stat -c %s "$BIN")" "$(file -b "$BIN")"

mkdir -p "$OUT/assets"
install -m 0755 "$BIN" "$OUT/assets/$asset"
(
    cd "$OUT/assets"
    sha256sum "$asset" > "$asset.sha256"
    sha256sum --check "$asset.sha256"
)
Scripts/package-installer.sh "$declared" "$OUT/assets" "$arch"
