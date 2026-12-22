# Rivulet

A lightweight, self-hosted feed reader — a Swift port of [Miniflux](https://github.com/miniflux/v2)
(behavioral reference: v2.3.3).

> **Status:** 0.1.0 is in release testing. See the [changelog](CHANGELOG.md) for features
> and upgrade notes and the [release checklist](https://github.com/makoni/rivulet/issues/130)
> for the remaining checks.

Stage states as `docs/plan/README.md`'s table states them:

- Stage 0 - Foundation: done
- Stage 1 - Storage layer: done
- Stage 2 - Feed fetching: done
- Stage 3 - Parsing & sanitization: merged
- Stage 4 - Ingestion & scheduling: done
- Stage 5 - Client APIs & OPML: complete
- Stage 6 - CLI & operations: criteria met
- Stage 7 - Acceptance & hardening: done in code
- Stage 8 - Packaging & deployment: done in code
- Stage 9 - Post-MVP backlog: in progress
- Stage 10 - Miniflux REST v1 subset: done in code

## Install on Linux

On a fresh Debian or Ubuntu x86-64 server with systemd, install the latest published release
from a terminal. This command becomes available with the first release.

```sh
curl -q --proto '=https' --proto-redir '=https' -fsSL https://github.com/makoni/rivulet/releases/latest/download/install.sh | sh
```

Enter your public HTTPS URL when prompted. The installer checks the binary before requesting
sudo and starts the service on loopback. Next, run `sudo rivulet-ctl create-admin` and
[configure HTTPS and your reader](docs/install.md#4-serve-the-api-over-https).

Run the same command again to [upgrade](docs/install.md#upgrade). An identical release
leaves the running service alone. A newer release requires a short maintenance window.
The installer keeps your configuration and verifies a database backup before migrating.

You can also [inspect the script or install from local files](docs/install.md), or follow the
[manual and Docker instructions](docs/deploy.md).

## What it does

A small, single-binary RSS/Atom reader for a personal server:

- **Feed aggregation** — scheduled fetching with conditional requests (ETag / Last-Modified), RSS /
  Atom / RDF / JSON Feed parsing, HTML sanitization, feed icons.
- **SQLite storage** — one database file in WAL mode with FTS5 full-text search, backups and
  vacuum (the retention pass runs on the cadence `serve` sets with `CLEANUP_FREQUENCY_HOURS`). No
  external database service.
- **Client APIs** — Google Reader API (`/accounts/ClientLogin`, `/reader/api/0`), Fever API
  (`/fever`) and the subset of the Miniflux REST v1 API (`/v1`) that Capy Reader uses, so existing
  native clients can connect. The acceptance clients are NetNewsWire, FeedFlow, NewsFlash, Reeder
  Classic and Capy Reader; `docs/clients.md` records what each one was checked against.
- **CLI-first** — no web interface; everything is managed with commands and environment variables.
- **Notifications** — five providers (webhook, ntfy, Apprise, Pushover, Telegram bot): the entries a
  refresh inserts are sent to the providers the account has enabled, while an entry a client saves goes
  to the webhook only, and the send does not hold up the refresh.
- **Health checks** — `/healthz` and `/liveness` for the process, `/readiness`, `/readyz` and
  `/healthcheck` for the database; see `docs/deploy.md`.
- **Built with** — [Vapor 4](https://vapor.codes),
  [Fluent](https://docs.vapor.codes/fluent/overview/) + [SQLite](https://www.sqlite.org),
  [SwiftSoup](https://github.com/scinfu/SwiftSoup) for the entry text. The feed parser and the HTML
  sanitizer are Rivulet's own; `docs/plan/spike-3-parser.md` records why.

## Commands

| Command | What it does |
| --- | --- |
| `rivulet serve` | Runs the HTTP server and the background refresh loop (`LISTEN_ADDR`; Vapor's `--hostname`, `--port`, `--bind` also work) |
| `rivulet migrate` | Applies pending SQLite migrations in order and lists the versions applied |
| `rivulet version` | Prints the version |
| `rivulet refresh` | Refreshes the feeds that are due once, then exits |
| `rivulet cleanup` | Runs the retention pass once (archives old entries per `CLEANUP_ARCHIVE_*`), then exits |
| `rivulet status` | Shows each feed's ID, URL origin, last fetch, errors and next check, plus totals. Use `--json` for machine-readable output |
| `rivulet create-admin` | Creates the admin account (and its default category) |
| `rivulet create-user` | Creates another, regular account (and its default category) |
| `rivulet reset-password` | Sets a new password for an existing account |
| `rivulet remove-user <name>` | Removes an account and everything it owns: feeds, entries, categories, API keys and integration settings |
| `rivulet integration-credentials` | Sets the account's Fever and Google Reader login pairs, or one provider's settings with `--provider` (`webhook`, `ntfy`, `apprise`, `pushover` or `telegram`) |
| `rivulet create-api-key <description>` | Creates an API key for the REST v1 API (`X-Auth-Token`) |
| `rivulet api-keys [--user <name>]` | Lists REST API key descriptions and UTC creation and last-use times without showing tokens |
| `rivulet remove-api-key <description> [--user <name>]` | Revokes the key with that exact description for one account |
| `rivulet add <url>` | Subscribes to a feed; it is fetched on the next refresh (`--user` picks the account when there is more than one) |
| `rivulet remove <url>` | Unsubscribes from a feed and deletes its entries |
| `rivulet retention <url>` | Shows or sets a feed's own retention ages (`--read-days`, `--unread-days`: a number of days, `never`, or `default`) |
| `rivulet feed-notifications <url>` | Shows override status or sets values for one feed. Use `--prompt` for hidden webhook, topic and service inputs. Direct values are visible in process arguments (`--user` picks the account, `--webhook-url`, `--ntfy-topic`, `--apprise-service-urls`: a value or `default`; `--ntfy`, `--pushover`: `on` or `off`; `--ntfy-priority`: an integer; `--pushover-priority`: an integer, `lowest` or `low`) |
| `rivulet list` | Lists feeds; `--categories` lists categories, `--users` lists accounts |
| `rivulet import <file>` | Imports subscriptions from an OPML file or an http(s) URL |
| `rivulet export` | Writes the subscriptions as OPML to stdout, or to `--file` |
| `rivulet backup <destination>` | Writes a consistent copy of the database; refuses to overwrite unless `--force`; `--verify` checks the copy |
| `rivulet vacuum` | Rebuilds the database file to release free pages |

`--help` and `version` work without any configuration; every other command needs `DATABASE_URL`.

## Configuration

Configuration is read from environment variables. Only `DATABASE_URL` is required.

| Variable | Default | Meaning |
| --- | --- | --- |
| `DATABASE_URL` | — | Path of the SQLite database file |
| `LISTEN_ADDR` | `127.0.0.1:8080` | `host:port` the server listens on |
| `BASE_URL` | `http://localhost` | Public URL of the instance |
| `RUN_MIGRATIONS` | `true` | Automatically migrate before database commands. Explicit `migrate` always runs |
| `LOG_LEVEL` | `info` | Log level |
| `LOG_FORMAT` | `text` | `text` or `json` |
| `POLLING_FREQUENCY` | `60` | Minutes between scheduler passes |
| `BATCH_SIZE` | `100` | Feeds refreshed per pass |
| `WORKER_POOL_SIZE` | `16` | Concurrent feed refreshes |
| `POLLING_PARSING_ERROR_LIMIT` | `3` | Errors after which a feed stops being polled (`0` = no limit) |
| `POLLING_LIMIT_PER_HOST` | `0` | Feeds from one host picked per batch (`0` = no limit) |
| `POLLING_SCHEDULER` | `round_robin` | `round_robin`, or `entry_frequency` to poll busy feeds more often |
| `SCHEDULER_ROUND_ROBIN_MIN_INTERVAL` | `60` | Minutes between checks of a feed (round robin) |
| `SCHEDULER_ROUND_ROBIN_MAX_INTERVAL` | `1440` | Longest interval when a feed asks for a delay (round robin) |
| `SCHEDULER_ENTRY_FREQUENCY_MIN_INTERVAL` | `5` | Shortest interval (entry frequency) |
| `SCHEDULER_ENTRY_FREQUENCY_MAX_INTERVAL` | `1440` | Longest interval, also used for feeds with no recent entries (entry frequency) |
| `SCHEDULER_ENTRY_FREQUENCY_FACTOR` | `1` | Multiplies the weekly entry count (entry frequency) |
| `CLEANUP_FREQUENCY_HOURS` | `24` | Hours between retention passes |
| `CLEANUP_ARCHIVE_READ_DAYS` | `60` | Read entries older than this are archived (negative = never); a feed's own value (`rivulet retention`) takes precedence |
| `CLEANUP_ARCHIVE_UNREAD_DAYS` | `180` | Unread entries older than this are archived (negative = never); a feed's own value (`rivulet retention`) takes precedence |
| `CLEANUP_ARCHIVE_BATCH_SIZE` | `10000` | Entries archived per status per pass |
| `HTTP_CLIENT_TIMEOUT` | `20` | Fetch timeout, in seconds |
| `HTTP_CLIENT_MAX_BODY_SIZE` | `15` | Largest feed body, in MiB |
| `HTTP_CLIENT_USER_AGENT` | Rivulet's own | User-Agent sent with fetches |
| `HTTP_CLIENT_PROXY` | — | Trusted HTTP or SOCKS5 proxy without credentials for opted-in feeds. [Network policy](docs/security.md#proxy-trust) |
| `FETCHER_IGNORE_HTTP_CACHE` | `false` | Ignore ETag / Last-Modified for every feed |
| `FETCHER_ALLOW_PRIVATE_NETWORKS` | `false` | Allow fetching from private and loopback addresses |
| `INTEGRATION_ALLOW_PRIVATE_NETWORKS` | `false` | Lets the notification integrations reach private and loopback addresses |
| `MEDIA_PROXY_MODE` | `http-only` | Media links served through `/proxy/`: `none`, `http-only` or `all` |
| `MEDIA_PROXY_RESOURCE_TYPES` | `image` | Media kinds the proxy covers: `image`, `video`, `audio` |
| `MEDIA_PROXY_PRIVATE_KEY` | random per start | Key the `/proxy/` links are signed with |
| `MEDIA_PROXY_CUSTOM_URL` | — | Point media links at an external proxy instead of `/proxy/` |
| `MEDIA_PROXY_HTTP_CLIENT_TIMEOUT` | `120` | Timeout of a `/proxy/` fetch, in seconds |

## Development

Use a current Swift 6 toolchain on Linux or macOS. The pinned dependencies require
Swift 6.2.3 or later. The Linux build and test suite have been verified with Swift 6.4.4.

```sh
swift build
swift test
```

See `AGENTS.md` for the working agreement and `docs/README.md` for the rest of the documentation.

## License and attribution

Rivulet is an independent Swift implementation, inspired by and aiming for compatibility with
[Miniflux](https://github.com/miniflux/v2) — Copyright (c) Frédéric Guillot and contributors,
licensed under the Apache License 2.0. See [NOTICE](NOTICE) for details.

Rivulet itself is licensed under the Apache License, Version 2.0 — see [LICENSE](LICENSE).
