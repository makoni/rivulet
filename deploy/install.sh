#!/bin/bash
# Run from the directory containing the static Linux asset and its checksum.
set -euo pipefail
export LC_ALL=C
fail() { echo "install: $*" >&2; exit 1; }

check=false
if [[ ${1:-} == --check ]]; then check=true; shift; fi
[[ $# -le 2 ]] || fail 'usage: install.sh [--check] [https://example.org[/prefix] [port]]'
if [[ $# -gt 0 ]]; then
    url=${1%/}
    port=${2-8080}
    label='[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
    [[ $url =~ ^https://$label(\.$label)*(/[a-zA-Z0-9_-]+)*$ ]] ||
        fail 'use an HTTPS hostname and optional path segments containing letters, digits, _ or -'
    if [[ ! $port =~ ^[1-9][0-9]{3,4}$ ]] || (( port < 1024 || port > 65535 )); then
        fail 'choose a loopback port from 1024 to 65535'
    fi
fi

asset=rivulet-linux-x86_64-musl
dir=$(cd -- "$(dirname -- "$0")" && pwd)
for file in "$asset" "$asset.sha256" "$dir/rivulet.service" "$dir/rivulet-ctl" "$dir/upgrade.sh"; do
    [[ -f $file && -r $file ]] || fail "missing or unreadable file: $file"
done
# Compare the one expected record. A checksum file naming a different file cannot pass.
verify() {
    local digest
    digest=$(sha256sum -- "$1")
    [[ $(<"$asset.sha256") == "${digest%% *}  $asset" ]] || fail "checksum mismatch for $asset"
}
settings() {
    printf 'BASE_URL=%s\nLISTEN_ADDR=127.0.0.1:%s\n' "$url" "$port"
}
if $check; then
    verify "$asset"
    echo 'Package verified.'
    if [[ $# -gt 0 ]]; then settings; fi
    exit 0
fi

[[ $EUID == 0 ]] || fail 'run as root or use --check'
[[ $(uname -sm) == 'Linux x86_64' && -d /run/systemd/system ]] ||
    fail 'requires x86-64 Linux running systemd'
for tool in systemctl useradd getent ss curl od tr runuser flock cmp; do
    command -v "$tool" >/dev/null || fail "missing command: $tool"
done
wait_ready() {
    local attempt
    for ((attempt=1; attempt<=15; attempt++)); do
        if [[ $(curl --noproxy '*' -fs --max-time 15 "http://127.0.0.1:$1/readiness") == OK ]] &&
            systemctl is-active --quiet rivulet.service; then
            return 0
        fi
        sleep 1
    done
    echo 'Readiness failed. Check journalctl -u rivulet.service.' >&2
    return 1
}

umask 077
exec 9>/run/rivulet-install.lock
flock -n 9 || fail 'another installation is in progress'
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
install -m 0755 "$asset" "$work/$asset"
verify "$work/$asset"

unit=/etc/systemd/system/rivulet.service
if [[ -e $unit ]]; then
    # shellcheck source=deploy/upgrade.sh
    source "$dir/upgrade.sh"
    upgrade_installed "$work/$asset" "$dir" "$unit"
    exit 0
fi
[[ $# -gt 0 ]] || fail 'a fresh install needs a public HTTPS URL'
for path in /usr/local/bin/rivulet /usr/local/sbin/rivulet-ctl /etc/rivulet \
            /var/lib/rivulet /var/backups/rivulet "$unit" "$unit.d"; do
    [[ ! -e $path && ! -L $path ]] || fail "$path exists. See the upgrade guide."
done
if getent passwd rivulet >/dev/null || getent group rivulet >/dev/null; then
    fail 'the rivulet user or group already exists'
fi
state=$(systemctl show -p LoadState --value rivulet.service)
[[ $state == not-found ]] || fail "existing systemd unit ($state)"
listeners=$(ss -H -ltn "sport = :$port")
[[ -z $listeners ]] || fail "port $port is in use"

useradd --system --user-group --home-dir /var/lib/rivulet --no-create-home \
    --shell /usr/sbin/nologin rivulet
install -d -m 0700 -o rivulet -g rivulet /var/lib/rivulet /var/backups/rivulet
install -d -m 0750 -o root -g rivulet /etc/rivulet
{
    echo 'DATABASE_URL=/var/lib/rivulet/rivulet.db'
    settings
    echo 'RUN_MIGRATIONS=false'
    echo 'FETCHER_ALLOW_PRIVATE_NETWORKS=0'
    echo 'INTEGRATION_ALLOW_PRIVATE_NETWORKS=0'
    printf 'MEDIA_PROXY_PRIVATE_KEY='
    od -v -An -N32 -tx1 /dev/urandom | tr -d ' \n'
    echo
} > "$work/rivulet.env"
install -m 0640 -o root -g rivulet "$work/rivulet.env" /etc/rivulet/rivulet.env
install -Dm 0755 "$work/$asset" /usr/local/bin/rivulet
install -Dm 0755 "$dir/rivulet-ctl" /usr/local/sbin/rivulet-ctl
if [[ -f $dir/nginx-rivulet.conf ]]; then
    install -m 0644 "$dir/nginx-rivulet.conf" /etc/rivulet/nginx-rivulet.conf.example
fi
install -m 0644 "$dir/rivulet.service" "$unit"
systemctl daemon-reload
/usr/local/sbin/rivulet-ctl migrate
systemctl start rivulet.service
if ! wait_ready "$port"; then
    systemctl stop rivulet.service
    exit 1
fi
systemctl enable rivulet.service
echo 'Ready. Next run sudo /usr/local/sbin/rivulet-ctl create-admin'
