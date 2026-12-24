# Backup and restore

Accounts, feeds, entries and the FTS5 index share one SQLite database (`DATABASE_URL`).
The database backup is self-contained. Keep a separate, private copy of your configuration
and media signing key. For the [systemd installation](install.md), save
`/etc/rivulet/rivulet.env` securely and use `sudo rivulet-ctl` for database commands.

## Taking a backup

Use `rivulet backup --verify` to take a consistent, compact snapshot while the service
is running. SQLite's `VACUUM INTO` includes committed changes from the write-ahead log (WAL).

For the systemd service the installer prepares a private backup directory.

```sh
sudo rivulet-ctl backup --verify "/var/backups/rivulet/snapshot-$(date +%Y%m%d-%H%M%S).db"
```

For a manual installation run as the database owner, with `DATABASE_URL` set.

```sh
mkdir -m 700 "$HOME/rivulet-backups"
rivulet backup --verify "$HOME/rivulet-backups/snapshot-$(date +%Y%m%d-%H%M%S).db"
```

Choose a local file in an existing, private directory (mode 0700). The executable uses
a private file creation mask. Without `--force` it restricts an existing empty target to mode 0600
before writing and refuses an empty target with multiple hard links. Check permissions
on databases and snapshots created by older versions. Keep them readable only by their
owner.
Relative paths start in the current working directory. The systemd helper changes to `/var/lib/rivulet`. SQLite URIs and `:memory:` are unsupported. Keep the destination separate
from the live database and its journal files, including links to them. Use a fresh name if
the destination has a `-wal`, `-shm` or `-journal` file beside it. Never replace a database
that another process is using.

Before opening the database, the command checks for free space in the destination directory
equal to twice the combined size of the source database and its WAL. Leave room for growth
during the backup. An unreadable free-space estimate stops the command.

- By default, SQLite writes directly to a new or empty file. A nonempty destination is refused.
  If verification fails, the file remains for inspection. Keep it out of your restore rotation.
- With `--force`, Rivulet writes a private temporary file in the destination directory,
  closes the source, runs any requested verification and atomically renames the copy into
  place. A migration, write or verification failure leaves the previous copy intact.
  Replacement requires a regular file and a nonempty source database. An abrupt process
  termination can leave a hidden `.rivulet-backup-*` file. After confirming no backup is
  running, discard the interrupted copy.
- With `--verify`, a separate connection runs SQLite's `integrity_check`, checks foreign
  keys and compares the FTS5 search index with the entries table. This can take longer
  than the startup check. The command exits with an error if any check fails or cannot run.

Keep more than one generation of backups. Periodically restore one in a scratch directory.

## Restoring

Choose a verified snapshot. Rollback discards changes since the snapshot. Keep the
configuration and matching binary available. For a systemd installation use the
[managed procedure](#restore-a-managed-installation).

1. Stop the server and every writer, including CLI jobs. Move the original database
   and any matching `-wal`, `-shm` and `-journal` files together to a private directory.
   A stale WAL can damage the restored copy.
2. Copy the snapshot to `DATABASE_URL`. The service user must own the file (0600)
   and be able to write its directory (0700).
3. Restore the matching executable. For a planned upgrade, use the target version
   and run `rivulet migrate` explicitly. Check `rivulet status --json` before restarting.
4. Start the service. It runs `PRAGMA quick_check`. If it fails, check the error
   for locks, disk space or an unreadable file before trying another snapshot.
5. Verify readiness, sign in, check a saved item and search for a known title.
   Keep the original files until you have confirmed recovery.

### Restore a managed installation

For an [interrupted upgrade](install.md#recover-an-interrupted-upgrade), keep the staging
directories and choose the verified pre-upgrade snapshot. Never restore a `.pending` file.

Place a verified backup in `/root/recovery/snapshot.db` and its matching executable in
`/root/recovery/rivulet`. Verify the binary checksum first. Save the service configuration
and old executable separately. Stop other writers. Run this example in a dedicated root
Bash shell, adjusting paths and port as needed. Stop on the first failure.

```sh
set -eu
test -s /root/recovery/snapshot.db
test -s /root/recovery/rivulet
systemctl stop rivulet.service
db=/var/lib/rivulet/rivulet.db
saved=$(mktemp -d /root/recovery/original.XXXXXXXX)
for file in "$db" "$db-wal" "$db-shm" "$db-journal"; do
    if test -e "$file" || test -L "$file"; then
        mv -T "$file" "$saved/${file##*/}"
    fi
done
install -m 0755 /root/recovery/rivulet /usr/local/bin/rivulet
runuser -u rivulet -- sh -c 'umask 077; set -C; cat > "$1"' sh "$db" < /root/recovery/snapshot.db
rivulet-ctl version
rivulet-ctl status --json
systemctl reset-failed rivulet.service
systemctl start rivulet.service
curl -fsS --retry 10 --retry-connrefused --retry-delay 1 --max-time 15 http://127.0.0.1:8080/readiness
```

Expect `OK`. Check the feed count and reader sync. If a step fails, keep the original
files under `/root/recovery/` and identify the failure before restarting or retrying.

## Why not copy the file directly?

In WAL mode recent commits live in `rivulet.db-wal`; the main file alone can be missing data or
hold a stale snapshot, and copying a live database without its `-wal`/`-shm` is not atomic. A
stop-the-world copy of all three files works (stop the service, copy `rivulet.db*`), but
`VACUUM INTO` is simpler and needs no downtime. Never copy only the main file of a running server.

## Disk-space housekeeping

- Deleting rows frees pages for reuse. The database file can remain the same size.
  `SQLiteStorage.vacuum()` rebuilds the database and finishes with a truncating WAL checkpoint, so
  the reclaimed space is released to the filesystem when the call returns; `rivulet vacuum` is the
  command that runs it.
- `SQLiteStorage.checkpoint()` runs `PRAGMA wal_checkpoint(TRUNCATE)`; the server calls it on
  shutdown. A checkpoint blocked by a reader reports `StorageError.checkpointBusy` instead of
  pretending to succeed — retry once the reader is gone.
- `journal_size_limit` (64 MiB) is the size to which the WAL is truncated when SQLite resets it
  after a checkpoint; between checkpoints the file can grow past the limit.

## Durability

WAL mode with `PRAGMA synchronous=NORMAL`: a committed transaction survives an application crash,
while an OS crash or power loss may lose the most recent commits — without corrupting the
database. Choose a backup schedule that matches the refresh volume you can afford to lose; remember
that subscriptions, credentials and read state can also change between backups.
