# Backup and restore

Accounts, feeds, entries and the FTS5 index share one SQLite database (`DATABASE_URL`).
The database backup is self-contained. Keep a separate, private copy of your configuration
and media signing key. For the [systemd installation](install.md), save
`/etc/rivulet/rivulet.env` securely and use `sudo rivulet-ctl` for database commands.

## Taking a backup

Use `rivulet backup --verify` to take a consistent, compact snapshot while the service
is running. SQLite's `VACUUM INTO` includes committed changes from the write-ahead log (WAL).

```sh
# For manual installations, choose a writable directory outside the data directory.
rivulet backup --verify "/var/backups/rivulet/snapshot-$(date +%F).db"

# Replace an earlier snapshot only after the new one passes verification.
rivulet backup --force --verify /var/backups/rivulet/latest.db
```

Choose a local file in an existing, private directory (mode 0700). The executable uses
a private file creation mask. Without `--force` it restricts an existing empty target to mode 0600
before writing and refuses an empty target with multiple hard links. Check permissions
on databases and snapshots created by older versions. Keep them readable only by their
owner.
Relative paths start at the current
working directory. SQLite URIs and `:memory:` are unsupported. Keep the destination separate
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

1. Stop the service (`systemctl stop rivulet`) and any commands using the database.
2. Move the database and any matching `-wal`, `-shm` and `-journal` files to a separate directory together.
   Keep them until the restore is verified. A stale WAL can damage a restored database.
3. Copy the backup to the path named by `DATABASE_URL`.
4. Check ownership and permissions: the service user must be able to write the file and its
   directory.
5. When restoring an older backup, run `rivulet migrate` with the target binary. This step
   also works when automatic migrations are disabled.
6. Start the service. Startup runs `PRAGMA quick_check` and refuses to serve a database that
   fails the check, cannot be read at all, or cannot be checked at all — a lock held by another
   connection or a full disk reports through the same error. The reported details show what
   SQLite saw, so page damage and an unreadable file are told apart. Restore another backup
   instead of trying to repair the file.
7. Check the feed totals with `rivulet status --json`.
   Connect a client, check read and starred entries and search for a known title to confirm that the index works.

### Restore a managed installation

For an [interrupted upgrade](install.md#recover-an-interrupted-upgrade), pair the verified
snapshot with the executable that created it. Check the release checksum first. Stop all
writers, keep the original configuration and copy both recovery files to a private directory.
The following example uses the standard paths. Substitute your own files and listener.
Run the commands in a root Bash shell and stop on the first error.

```sh
set -eu
systemctl stop rivulet.service
db=/var/lib/rivulet/rivulet.db
saved=$(mktemp -d /var/tmp/rivulet-restore.XXXXXXXX)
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

Expect `OK`. Check the feed count, sign in and open a previously saved entry. Retain the
original files in a private, durable location until the restore is confirmed. The example
uses a temporary directory for the displaced database files. Move it off the server along
with the other recovery files before relying on it as a backup.

## Why not copy the file directly?

In WAL mode recent commits live in `rivulet.db-wal`; the main file alone can be missing data or
hold a stale snapshot, and copying a live database without its `-wal`/`-shm` is not atomic. A
stop-the-world copy of all three files works (stop the service, copy `rivulet.db*`), but
`VACUUM INTO` is simpler and needs no downtime. Never copy only the main file of a running server.

## Disk-space housekeeping

- `DELETE` (retention, feed removal) marks pages free but never shrinks the file.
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
database. Choose a backup schedule that matches the refresh volume you can afford to lose; a
daily backup is plenty for a feed reader.
