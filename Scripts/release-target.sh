# Shared by the build and smoke test. The Linux asset names use Swift's CPU names.
host=$(uname -m)
if [[ $host == arm64 ]]; then host=aarch64; fi
TRIPLE=${RIVULET_STATIC_TRIPLE:-$host-swift-linux-musl}
case "$TRIPLE" in
    x86_64-swift-linux-musl) platform=linux/amd64; machine=x86-64 ;;
    aarch64-swift-linux-musl) platform=linux/arm64; machine='ARM aarch64' ;;
    *) echo "Unsupported static Linux target: $TRIPLE" >&2; exit 1 ;;
esac
arch=${TRIPLE%%-*}
asset=rivulet-linux-$arch-musl
