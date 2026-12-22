#!/bin/bash
# Sourced by install.sh after the local asset has been verified. Keep all writes
# inside the service-owned data tree unprivileged, including recovery.
wait_ready() {
    local attempt body
    for ((attempt=1; attempt<=15; attempt++)); do
        if body=$(curl -q --noproxy '*' -fs --max-time 15 "http://127.0.0.1:$1/readiness") &&
            [[ $body == OK ]] &&
            systemctl is-active --quiet rivulet.service; then
            return 0
        fi
        sleep 1
    done
    echo 'Readiness failed. Check journalctl -u rivulet.service.' >&2
    return 1
}

as_service() {
    runuser -u rivulet -- env -i PATH=/usr/bin:/bin HOME=/var/lib/rivulet "$@"
}

upgrade_installed() {
    local dir=$2 unit=$3 port
    local binary=/usr/local/bin/rivulet helper=/usr/local/sbin/rivulet-ctl
    local database=/var/lib/rivulet/rivulet.db backups=/var/backups/rivulet
    if ! managed_installation; then
        echo 'Unrecognized installation. Use the manual upgrade guide.' >&2
        exit 1
    fi
    systemctl is-active --quiet rivulet.service || { echo 'Service is not active.' >&2; exit 1; }
    upgrade_release "$1"
}

has_permissions() {
    [[ ! -L $1 && $(stat -c '%u:%g:%a' -- "$1") == "$2" ]]
}

managed_installation() {
    local file dropins uid gid
    uid=$(id -u rivulet) || return 1
    gid=$(id -g rivulet) || return 1
    [[ $uid != 0 && $gid != 0 ]] || return 1
    for file in "$binary" "$helper"; do
        [[ -f $file ]] && has_permissions "$file" 0:0:755 || return 1
    done
    [[ -f $unit && -f /etc/rivulet/rivulet.env ]] || return 1
    has_permissions "$unit" 0:0:644 || return 1
    has_permissions /etc/rivulet "0:$gid:750" || return 1
    has_permissions /etc/rivulet/rivulet.env "0:$gid:640" || return 1
    has_permissions "${database%/*}" "$uid:$gid:700" || return 1
    has_permissions "$backups" "$uid:$gid:700" || return 1
    [[ -f $database && -d $backups ]] || return 1
    has_permissions "$database" "$uid:$gid:600" || return 1
    cmp -s "$unit" "$dir/rivulet.service" && cmp -s "$helper" "$dir/rivulet-ctl" || return 1
    [[ $(systemctl show -p FragmentPath --value rivulet.service) == "$unit" ]] || return 1
    dropins=$(systemctl show -p DropInPaths --value rivulet.service) || return 1
    [[ -z $dropins && $(systemctl show -p NeedDaemonReload --value rivulet.service) == no ]] || return 1
    managed_settings /etc/rivulet/rivulet.env
}

# Accept the plain KEY=value format shared by systemd and rivulet-ctl. In particular,
# systemd treats CR as a line separator and allows quoted values to span lines.
managed_settings() {
    local line db='' migrations='' listener=''
    local quoted="^[^=]+=[[:space:]]*['\"]"
    while IFS= read -r line || [[ -n $line ]]; do
        [[ $line != *\\ && $line != *$'\r'* ]] || return 1
        case $line in
            ''|'#'*) continue ;;
            DATABASE_URL=*) [[ -z $db ]] || return 1; db=$line ;;
            RUN_MIGRATIONS=*) [[ -z $migrations ]] || return 1; migrations=$line ;;
            LISTEN_ADDR=*) [[ -z $listener ]] || return 1; listener=$line ;;
            *) [[ $line =~ ^[a-zA-Z_][a-zA-Z0-9_]*= && ! $line =~ $quoted ]] || return 1 ;;
        esac
    done < "$1"
    [[ $db == "DATABASE_URL=$database" && $migrations == RUN_MIGRATIONS=false ]] || return 1
    [[ $listener =~ ^LISTEN_ADDR=127\.0\.0\.1:([1-9][0-9]{3,4})$ ]] || return 1
    port=${BASH_REMATCH[1]}
    (( port >= 1024 && port <= 65535 ))
}

release_version() {
    local output
    output=$(as_service "$1" version) || return 1
    if [[ ! $output =~ ^rivulet\ ([0-9]+\.[0-9]+\.[0-9]+(-dev)?)$ ]]; then
        echo "Unrecognized version from $1" >&2
        return 1
    fi
    echo "${BASH_REMATCH[1]}"
}

# A cleanly closed SQLite database has no active journal. Never split a live
# database from an outstanding WAL when preparing the copy or switching files.
closed_database() {
    local suffix
    for suffix in -wal -shm -journal; do
        if [[ -e $1$suffix || -L $1$suffix ]]; then
            echo "Unexpected SQLite sidecar $1$suffix. Preserve it with its database." >&2
            return 1
        fi
    done
}

restore_installation() {
    local suffix
    if [[ $phase == switching ]]; then
        systemctl stop rivulet.service || return 1
        if [[ -e $binary && ! $bin_stage/previous -ef $binary ]]; then
            mv -T "$binary" "$bin_stage/failed" || return 1
        fi
        if [[ ! $db_stage/previous -ef $database ]]; then
            for suffix in -wal -shm -journal; do
                if [[ -e $database$suffix || -L $database$suffix ]]; then
                    as_service mv -T "$database$suffix" "$db_stage/failed$suffix" || return 1
                fi
            done
            as_service mv -fT "$db_stage/previous" "$database" || return 1
        fi
        if [[ ! $bin_stage/previous -ef $binary ]]; then
            mv -T "$bin_stage/previous" "$binary" || return 1
        fi
    fi
    systemctl reset-failed rivulet.service || return 1
    systemctl start rivulet.service || return 1
    wait_ready "$port" || return 1
    echo "Restored Rivulet $current. The upgrade failed." >&2
}

finish_upgrade() {
    local result=$?
    trap - EXIT
    trap '' INT TERM HUP
    if [[ $phase == stopped ]] && ! closed_database "$database"; then
        # Even a failed backup can leave a journal. Do not open it on restart.
        phase=blocked
    fi
    if [[ $phase == blocked ]]; then
        echo 'Service left stopped. Check the database and journals before restarting.' >&2
    elif [[ $phase == stopped || $phase == switching ]]; then
        if ! restore_installation; then
            echo "Automatic recovery failed. Inspect $bin_stage and $db_stage before restarting." >&2
            exit 1
        fi
    fi
    if [[ -n $db_stage ]]; then as_service rm -rf -- "$db_stage"; fi
    rm -rf -- "$bin_stage"
    exit "$result"
}

# Run in a subshell so rollback owns its EXIT handler and the caller keeps
# its own package cleanup. Each rename stays on the destination filesystem.
upgrade_release() (
    set -euo pipefail
    # A killed installer may have left either version in place. Preserve the recovery files.
    if compgen -G "${binary%/*}/.rivulet-upgrade.*/previous" >/dev/null; then
        echo 'Unfinished upgrade. Follow the recovery guide before retrying.' >&2
        exit 1
    fi
    phase=checking
    db_stage=
    bin_stage=$(mktemp -d "${binary%/*}/.rivulet-upgrade.XXXXXXXX")
    trap finish_upgrade EXIT
    trap 'exit 1' INT TERM HUP
    chmod 0711 "$bin_stage"
    install -m 0755 "$1" "$bin_stage/candidate"
    current=$(release_version "$binary")
    target=$(release_version "$bin_stage/candidate")
    if [[ $current == "$target" ]]; then
        if ! cmp -s "$binary" "$bin_stage/candidate"; then
            echo "Different executable for the installed version $current. Check the release." >&2
            exit 1
        fi
        wait_ready "$port"
        echo "Already installed: v$current"
        exit 0
    fi
    if [[ $target == *-dev || $(printf '%s\n' "${current%-dev}" "$target" | sort -V | tail -1) != "$target" ]]; then
        echo "Refusing to replace $current with $target." >&2
        exit 1
    fi
    wait_ready "$port"
    echo "Upgrading Rivulet $current to $target. Keeping existing settings."
    ln "$binary" "$bin_stage/previous"
    db_stage=$(as_service mktemp -d "${database%/*}/.upgrade.XXXXXXXX")
    snapshot="$backups/pre-upgrade-$current-$(date -u +%Y%m%dT%H%M%SZ)-${db_stage##*.}.db"
    phase=stopped
    systemctl stop rivulet.service
    closed_database "$database" || { phase=blocked; exit 1; }
    "$helper" backup --verify "$snapshot.pending"
    as_service mv -T "$snapshot.pending" "$snapshot"
    echo "Verified backup: $snapshot"
    closed_database "$database" || { phase=blocked; exit 1; }
    as_service cp --reflink=auto "$database" "$db_stage/next.db"
    as_service env DATABASE_URL="$db_stage/next.db" RUN_MIGRATIONS=false "$bin_stage/candidate" migrate
    closed_database "$db_stage/next.db"
    closed_database "$database" || { phase=blocked; exit 1; }
    as_service ln "$database" "$db_stage/previous"
    phase=switching
    # The hard link keeps the old executable. Leave no runnable mismatched pair
    # if the machine reboots between the database and executable renames.
    rm -- "$binary"
    as_service mv -fT "$db_stage/next.db" "$database"
    mv -T "$bin_stage/candidate" "$binary"
    systemctl start rivulet.service
    wait_ready "$port"
    phase=ready
    echo "Ready. Rivulet $target is running. Verified backup: $snapshot"
)
