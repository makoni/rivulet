# Deployment and operations

For Debian or Ubuntu on x86-64 or arm64 with systemd, use the [installation guide](install.md).
It covers the dedicated account, service, HTTPS and upgrades. For a manual setup,
start with `rivulet` on your `PATH`. The static Linux binary runs without a Swift
toolchain. For containers, skip to [Docker Compose](#docker-compose).

## Install on Linux x86-64 or arm64

For a fresh systemd service, use the [one-command release installer](install.md#quick-install-from-a-release).
The steps below install only the executable.

From the same [GitHub release](https://github.com/makoni/rivulet/releases), download
`rivulet-linux-x86_64-musl` and `rivulet-linux-x86_64-musl.sha256` into an empty directory.
For arm64, download `rivulet-linux-aarch64-musl` and `rivulet-linux-aarch64-musl.sha256` instead.
Run the following commands there. Installing in `/usr/local/bin` requires write access to it.
If you already run Rivulet, follow [Upgrade](#upgrade) before replacing your binary.

```sh
arch=$(uname -m)
if [ "$arch" = arm64 ]; then arch=aarch64; fi
asset=rivulet-linux-$arch-musl
sha256sum --check "$asset.sha256" &&
  sudo install -m 0755 "$asset" /usr/local/bin/rivulet
rivulet version
```

Check that the version matches the release you chose. To build from source instead, use
`Scripts/build-release.sh` with the matching Swift Static Linux SDK. The default output
directory for the binary and checksum is `.build/static/assets/`.

## Configuration

Run as the user who will own the data. Choose a new private directory on local storage.
Set `DATABASE_URL` to a file path. SQLite `file:` URIs are unsupported. The
[command and configuration reference](cli.md) lists every setting. Export variables
in the process environment. For a manual launch, a file named `.env` alone is insufficient.

```sh
umask 077
mkdir -m 700 "$HOME/rivulet-data"
export DATABASE_URL="$HOME/rivulet-data/rivulet.db"
export LISTEN_ADDR=127.0.0.1:8080
export BASE_URL=http://127.0.0.1:8080
```

For remote clients, set `BASE_URL` to the public HTTPS address, including any prefix.
Keep the local listener on loopback and [configure the reverse proxy](install.md#4-serve-the-api-over-https).
For a manual installation, take the snippet from [the repository](../deploy/nginx-rivulet.conf).
Keep `MEDIA_PROXY_PRIVATE_KEY` stable and private so cached media links survive restarts.
Leave private network access disabled unless you need it and trust the feeds.

## Zero to running

Follow the [local quick start](../README.md#quick-start) from `rivulet migrate` onward
using the environment above. Run password prompts in an interactive terminal. Use
[client setup](clients.md) to choose credentials. Run `rivulet integration-credentials`
before logging in over Google Reader or Fever.

## More accounts

```sh
rivulet create-user
rivulet integration-credentials
rivulet add https://github.com/makoni/rivulet/commits/main.atom --user bob
```

Choose `bob` or replace it with your new account name. `create-user` adds a regular account with the same prompts as `create-admin`; each account has its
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
```

To revoke the key, run `rivulet remove-api-key "Phone app" --user alice`. Use the exact description, including case and spaces. Removal takes effect on the next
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

## Docker Compose

Use a fresh checkout. Place the static Linux executable for the Docker host CPU in the repository root
as `rivulet`. The [Dockerfile](../Dockerfile) builds a minimal image. Use a trusted
local builder. From the repository root, create a private configuration file from
[.env.example](../.env.example) only if you have no existing `.env`.

```sh
test ! -e .env && test ! -L .env && install -m 0600 .env.example .env
```

Check permissions before editing. Set `BASE_URL` and a private `MEDIA_PROXY_PRIVATE_KEY`.
Keep an existing key unchanged. Use `DATABASE_URL=/var/lib/rivulet/rivulet.db` and
`LISTEN_ADDR=0.0.0.0:8080` inside the container.

```sh
docker compose -f deploy/compose.yml build
docker compose -f deploy/compose.yml run --rm rivulet create-admin
docker compose -f deploy/compose.yml up -d
curl -fsS --retry 10 --retry-all-errors --retry-delay 1 --max-time 15 http://127.0.0.1:8080/readiness
docker compose -f deploy/compose.yml exec rivulet /rivulet status --json
```

Wait for `OK` before connecting. Unlike `run`, `exec` needs the executable path after
the service name. The [Compose file](../deploy/compose.yml) publishes the port only on host loopback.
Run `docker compose -f deploy/compose.yml exec rivulet /rivulet integration-credentials` for
Google Reader or Fever. The read-only root filesystem needs a separate writable mount
for backups. A new volume inherits the data directory's ownership. For existing volumes,
stop all writers, back up the data and check that UID and GID 10001 own the directory
and its contents. Preserve the volume when replacing the container.

## Health checks

`/healthz` and `/liveness` say the process is up: they answer `OK` without touching the database.
`/readiness`, `/readyz` and `/healthcheck` say the database is reachable, and answer 503 when the ping
fails. `/healthcheck` answers GET and HEAD; the other paths answer the standard HTTP methods, and
every path is at the root whatever `BASE_URL` carries. A readiness check waits for the database
connection, so give the check a timeout of at least 15 seconds.

```sh
curl -fsS --max-time 15 http://127.0.0.1:8080/readiness
```

## Backups

[Take a verified snapshot](backup-restore.md#taking-a-backup) while the service runs.
Save the configuration and matching executable separately. Test a restore regularly.

## Restore

[Restore the database](backup-restore.md#restoring) with all writers stopped. The guide
covers SQLite journal files, service ownership, startup checks and rollback.

## Durability

[WAL and durability](backup-restore.md#durability) explain what can be lost during a power failure.

## Time

Schedules are stored as Unix seconds. A large clock step moves every feed's schedule: feeds whose
next check is now in the past are fetched at the next pass. Keep the clock synchronised gradually
(`chrony`, or `systemd-timesyncd`).

## Upgrade

For the systemd installation, [repeat the installer command](install.md#upgrade) to upgrade
with backup verification and automatic recovery. For manual installations, follow these steps.

1. Stop the service and take a verified backup with the old binary. Use a fresh path, for example
   `RUN_MIGRATIONS=false rivulet backup --verify "$HOME/before-upgrade.db"`.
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
