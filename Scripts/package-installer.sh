#!/bin/bash
# Make the installer self-contained apart from the versioned Linux executable.
set -euo pipefail
[[ $# == 2 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.-]+)?$ ]] ||
    { echo 'usage: package-installer.sh VERSION ASSET_DIRECTORY' >&2; exit 1; }
version=$1
assets=$2
asset=rivulet-linux-x86_64-musl
deploy=$(cd "$(dirname "$0")/../deploy" && pwd)
digest=$(sha256sum < "$assets/$asset")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# A pipe may end mid-download. The shell reads the complete function before calling it.
{
    cat <<'HEADER'
#!/bin/sh
set -eu
install_release() {
    if [ "$(uname -sm)" != 'Linux x86_64' ]; then
        echo 'Rivulet requires x86-64 Linux.' >&2
        exit 1
    fi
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
    printf '    asset=%s\n' "$asset"
    printf '    digest=%s\n' "${digest%% *}"
    printf '    release=https://github.com/makoni/rivulet/releases/download/v%s\n' "$version"
    cat <<'FOOTER'
    if [ "${1:-}" != --check ] && [ -f /etc/systemd/system/rivulet.service ] &&
        [ -x /usr/local/bin/rivulet ] && [ -x /usr/local/sbin/rivulet-ctl ]; then
        installed=$(sha256sum < /usr/local/bin/rivulet)
        if [ "${installed%% *}" = "$digest" ]; then
            if ! systemctl is-active --quiet rivulet.service; then
                echo 'Rivulet is installed but inactive. Check systemctl status rivulet.service.' >&2
                exit 1
            fi
            echo "Already installed: ${release##*/}"
            return
        fi
    fi
    echo "$digest  $asset" > "$asset.sha256"
    echo "Downloading $release/$asset" >&2
    curl -q --proto '=https' --proto-redir '=https' -fsSL --retry 2 --output "$asset" "$release/$asset"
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
