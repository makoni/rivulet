# Backup and restore

Accounts, feeds, entries and the FTS5 index share one SQLite database (`DATABASE_URL`).
The database backup is self-contained. Keep a separate, private copy of your configuration
and media signing key. For the [systemd installation](install.md), save
`/etc/rivulet/rivulet.env` securely and use `sudo rivulet-ctl` for database commands.

## Taking a backup

`SQLiteStorage.backup(to:)` wraps SQLite's `VACUUM INTO`: it writes a consistent, compacted
snapshot of a live database (readers and the writer keep working) to a new file. The stage-6 CLI
exposes the same helper as `rivulet backup <destination>`, which is the path as the command reads
it: a relative value is the process's working directory, the port does not create a missing parent
directory, and a destination that already holds something is refused rather than overwritten.

The destination must be separate from the live database and its SQLite journal and shared-memory
files, including other names for those files. `--force` allows replacement of a regular file.
The space check and any automatic migration
run first, so a failed upgrade leaves the previous backup intact. Once those steps succeed, the
command removes the old destination before writing the new snapshot. Use a fresh path to keep
the previous copy if the write itself fails. A directory at the destination is never removed.

Rules SQLite enforces for the destination:

- the parent directory must exist;
- the destination must not be an existing non-empty file: a previous backup is refused
  (`output file already exists`), and any other non-empty non-database file fails with
  `file is not a database`; with `--force` the run removes what is there first, so SQLite writes
  to a path it does not find rather than one it found;
- an existing empty file is reused, which is what `--force` does to it too: the run removes it and
writes a new one, so both answers leave the same path with the same content — a different file, the
same rows — and no pin can tell the two apart.

Free space: budget about twice the database size. The snapshot is a complete copy written next to
the source, and keeping the previous backup while the new one is written doubles that space.
`VACUUM INTO` compacts the copy, so it is usually smaller than the live file with its free pages
and WAL.

The `backup` run checks that room at its start, before it writes anything: the estimate is the bytes
the source holds as the filesystem reads them — the main file plus the `-wal` beside it as the
filesystem reads it — times the factor budgeted above, and the room is read at the directory the
destination is in, which is the current directory for a destination named as a bare name. A run
whose destination has less room than that reports it and writes nothing; a destination with exactly
that room is written. A room the filesystem cannot read is reported as a refusal, because the run
cannot know whether the copy fits, and a size it cannot read counts as nothing. `rivulet vacuum` is
not checked, because it rebuilds the file it already holds rather than writing a copy beside it.

```sh
# For manual installations, choose a writable directory outside the data directory.
rivulet backup "/var/backups/rivulet/snapshot-$(date +%F).db"

# Replacing the copy the same name holds is the flag, not the default.
rivulet backup --force "/var/backups/rivulet/snapshot-$(date +%F).db"
```

A backup is a plain SQLite file. Verify it with `PRAGMA quick_check` or restore it to a
scratch directory. With `--verify`, Rivulet closes the source, then checks the snapshot
on a separate connection. If the check cannot run or finds damage, the command reports
failure and leaves the snapshot in place. Use a known-good backup for recovery.

## Restoring

1. Stop the service (`systemctl stop rivulet`) and any commands using the database.
2. Move the database and any matching `-wal` and `-shm` files to a separate directory together.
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
