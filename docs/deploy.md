# Deploy runbook

On a fresh Debian or Ubuntu server, follow [Install Rivulet on Linux](install.md) for the
optional installer, a dedicated service account, Nginx configuration and a login check.
The manual path below uses the same binary.

One static binary and one SQLite file. The server needs no Swift toolchain, no interpreter and no
other service. The binary is the static musl build `Scripts/build-release.sh` produces; the data is
the file `DATABASE_URL` names.

## Install on Linux x86-64

For a fresh systemd service, use the [one-command release installer](install.md#quick-install-from-a-release).
The steps below install only the executable.

From the same [GitHub release](https://github.com/makoni/rivulet/releases), download
`rivulet-linux-x86_64-musl` and `rivulet-linux-x86_64-musl.sha256` into an empty directory.
Run the following commands there. Installing in `/usr/local/bin` requires write access to it.
If you already run Rivulet, follow [Upgrade](#upgrade) before replacing your binary.

```sh
sha256sum --check rivulet-linux-x86_64-musl.sha256 &&
  install -m 0755 rivulet-linux-x86_64-musl /usr/local/bin/rivulet
rivulet version
```

Check that the version matches the release you chose. To build from source instead, use
`Scripts/build-release.sh` with the matching Swift Static Linux SDK. The default output
directory for the binary and checksum is `.build/static/assets/`.

## Configuration

Only `DATABASE_URL` is required. Set it to a filesystem path such as
`/var/lib/rivulet/rivulet.db`. SQLite `file:` URIs are unsupported. The README lists every variable.
A variable Rivulet does not read is silently ignored, so check the spelling.

```sh
export DATABASE_URL=/var/lib/rivulet/rivulet.db
export LISTEN_ADDR=127.0.0.1:8080
export BASE_URL=https://reader.example.com
export RUN_MIGRATIONS=1
export POLLING_FREQUENCY=60
export POLLING_PARSING_ERROR_LIMIT=3
export LOG_LEVEL=info
export LOG_FORMAT=text
export FETCHER_ALLOW_PRIVATE_NETWORKS=0
```

`LISTEN_ADDR` must be `host:port` (default `127.0.0.1:8080`); a value without a port is an error.
`FETCHER_ALLOW_PRIVATE_NETWORKS` stays off unless you subscribe to feeds on your own network: with it
off, the fetcher refuses loopback and private addresses.

## Zero to running

```sh
# Run as the account that will own the database.
umask 077
sudo install -d -m 0700 -o "$(id -u)" -g "$(id -g)" /var/lib/rivulet
rivulet migrate
rivulet create-admin
rivulet integration-credentials
rivulet add https://example.com/feed.xml --user alice
rivulet status --json
rivulet serve
```

`create-admin`, `create-user`, `reset-password` and `integration-credentials` prompt for passwords on
the terminal. Run them in an interactive shell. If a text prompt reaches the end of input,
the command exits with status 1. Run it again with the terminal attached.
Clients log in with the pairs `integration-credentials`
stores (Google Reader and Fever); until it has run, Google Reader logins answer 401
and Fever answers `auth: 0`. Clients that use the
Miniflux REST API log in with the account password or a key from `rivulet create-api-key`.

`add` stores the subscription without fetching it; `serve` fetches it on its first scheduler pass.
Run `rivulet refresh` to fetch due feeds immediately.

## More accounts

```sh
rivulet create-user
rivulet integration-credentials
rivulet add https://example.com/feed.xml --user bob
```

`create-user` adds a regular account with the same prompts as `create-admin`; each account has its
own feeds, entries and client logins, and once there is more than one, the feed commands need
`--user`. `rivulet reset-password` sets a new password for an account (at least 6 bytes); it
changes the password the REST API's basic auth reads and nothing else, so the account's Google Reader
and Fever pairs and its API keys keep working.
`rivulet remove-user bob` removes the account and everything it owns — feeds, entries, categories, API
keys and integration settings — without asking for confirmation, so take a backup first.

## Manage REST API keys

Give each client its own key. Copy the token when you create it. The list only shows
descriptions and UTC timestamps. A last use of `never` means no successful use was recorded.
Uses before upgrading to a version that tracks this field are unknown.

```sh
rivulet create-api-key "Phone app" --user alice
rivulet api-keys --user alice
rivulet remove-api-key "Phone app" --user alice
```

Use the exact description, including case and spaces. Removal takes effect on the next
request without a restart or a confirmation prompt. Other keys keep working. You can omit
`--user` when there is only one account.

## Running as a service

The [systemd installer](install.md) installs `deploy/rivulet.service`. The unit expects the
`rivulet` system user and group, `/usr/local/bin/rivulet`, and a configuration file at
`/etc/rivulet/rivulet.env`. It restricts writes to the state directory and private temporary
storage. The service cannot see the backup directory. Use `sudo rivulet-ctl` for
maintenance commands with this installation. The helper runs as the service user outside
the daemon's filesystem restrictions.

Workers prepare entries in memory while downloading articles. On a small server
with many crawler feeds, lower `WORKER_POOL_SIZE` to limit concurrent downloads.
The response size limit applies to each request separately.

On SIGTERM or SIGINT, `serve` finishes its current scheduled batch and any due cleanup.
Allow time for slow feeds before forcing a stop. Shutdown cancels manual REST refreshes
that are still fetching and waits for writes already in progress. It cancels pending
notifications, attempts a WAL checkpoint and exits with status 0 on a clean stop.
Notifications interrupted at shutdown are not replayed on restart.

`deploy/compose.yml` with the `Dockerfile` is the container alternative: copy the static binary into
the build context as `rivulet` and put the configuration in `.env` (see `.env.example`).
Keep `LISTEN_ADDR=0.0.0.0:8080` inside the container. The host publishes only
`127.0.0.1:8080` for the HTTPS proxy. A new Docker volume inherits the image directory's
ownership. Before upgrading an existing volume, stop the service, make a backup and
give UID and GID 10001 ownership of the database directory and its contents. The root
filesystem is read-only. Use a separate writable mount for backups.

## Health checks

`/healthz` and `/liveness` say the process is up: they answer `OK` without touching the database.
`/readiness`, `/readyz` and `/healthcheck` say the database is reachable, and answer 503 when the ping
fails. `/healthcheck` answers GET and HEAD; the other paths answer the standard HTTP methods, and
every path is at the root whatever `BASE_URL` carries. A readiness check waits for the database
connection, so give the check a timeout of at least 15 seconds.

```sh
curl -fsS http://127.0.0.1:8080/healthcheck
```

## Backups

The installer creates `/var/backups/rivulet/`. For a manual installation choose an existing
directory outside the live data directory that the database owner can write.

```sh
rivulet backup --verify /var/backups/rivulet/snapshot.db
rivulet vacuum
```

`backup` writes a consistent snapshot with `VACUUM INTO`. It first checks there is room for about
twice the combined size of the database and its WAL in the destination directory. Use
`--force --verify` to replace a previous snapshot only after SQLite integrity, foreign key and
search index checks pass. Without `--force`, a nonempty destination is refused.
`vacuum` rebuilds the live database to release free pages. More detail is in `docs/backup-restore.md`.

## Restore

There is no restore command; restoring is a file swap.

1. Stop all processes using the database.
2. Follow the [restore procedure](backup-restore.md#restoring) to move the database and its
   WAL, shared-memory and rollback journal files aside together, then put the backup in place.
3. Restore the matching executable. Run `rivulet migrate` for a planned upgrade.
4. Start the service. Check readiness and compare `rivulet status --json` with the expected counts.

## Durability

SQLite runs with `synchronous=NORMAL` and WAL: commits reach the OS cache, not the disk, on every
write, so a power loss can lose the refresh round that was running. Each feed refresh is one write
transaction. The WAL is checkpointed when `serve` stops.

## Time

Schedules are stored as Unix seconds. A large clock step moves every feed's schedule: feeds whose
next check is now in the past are fetched at the next pass. Keep the clock synchronised gradually
(`chrony`, or `systemd-timesyncd`).

## Upgrade

For the systemd installation, [repeat the installer command](install.md#upgrade) to upgrade
with backup verification and automatic recovery. For manual installations, follow these steps.

1. Stop the service and take a verified backup with the old binary. Use a fresh path, for example
   `RUN_MIGRATIONS=false rivulet backup --verify /var/backups/rivulet/before-upgrade.db`.
2. Replace the binary and run `rivulet migrate` against the same `DATABASE_URL`. It prints the
   versions applied or reports that the schema is current. If a migration fails, the batch rolls
   back. Fix the reported problem and run the command again.
3. Check `rivulet status --json` and restart the service.

By default, database commands including `serve` and `backup` apply pending migrations automatically.
`RUN_MIGRATIONS=false` skips this step. Explicit `rivulet migrate` always checks the schema.
If the migration history is incompatible, check the database path and binary version. To downgrade,
restore the pre-upgrade backup with the matching binary. Changes made after the backup will be lost.

## Optional: continuous replication

[Litestream](https://litestream.io) can stream the database file to other storage. Rivulet does not
run or configure it; `rivulet backup` is the built-in, point-in-time alternative.
