# Architecture

## Overview

Rivulet runs as a single binary without an external message queue. Existing reader apps
provide the UI. The CLI and HTTP server share one core.

```
┌─────────────────────────────┐   ┌────────────────────────────────┐
│ CLI (ConsoleKit)            │   │ HTTP server (Vapor)            │
│ serve · migrate · add ·     │   │ Google Reader API · Fever API  │
│ import · refresh · status … │   │ REST v1 · icons · health       │
└──────────────┬──────────────┘   └───────────────┬────────────────┘
               │                                  │
               └───────────────┬──────────────────┘
                               │
        ┌──────────────────────▼─────────────────────────┐
        │                    RivuletApp                  │
        │  application factory · commands · routes ·     │
        │  logging bootstrap                             │
        └──────────────────────┬─────────────────────────┘
                               │
        ┌──────────────────────▼─────────────────────────┐
        │                   RivuletCore                  │
        │  config · storage · fetcher · parser ·         │
        │  sanitizer · scheduler · OPML · rules · token  │
        └──────────────────────┬─────────────────────────┘
                               │
                     SQLite (WAL + FTS5)
```

## Modules

```
Sources/
├── RivuletCore/            # framework-independent core and DocC catalog
│   ├── Config/             # environment → Config, validation
│   ├── Storage/            # Fluent models, repositories and raw SQLKit queries
│   ├── Reader/             # fetcher (+ address resolver seam and address policy), parser, dates,
│   │                       # charset, sanitizer, OPML, the icon finder, the subscription scan,
│   │                       # the scraper and its predefined rules; the fetcher also sends a provider's
│   │                       # POST with Go's redirect rule for its method, body and sensitive headers
│   ├── Scheduler/          # refresh loop plus the retention pass it runs on the cleanup frequency
│   ├── MediaProxy/         # the media link rewrite the client APIs apply, the /proxy/ link check
│   ├── Integration/        # the Fever api_key derivation and the Google Reader contract rules —
│   │                       # the item-id forms, the stream branches, the tag read, the `ts` rule,
│   │                       # and the HTTP client the notification providers send through
│   └── Validation/         # user-name, password and duplicate-name rules, in the reference's order
├── RivuletApp/             # application layer — the only target that knows Vapor
│   ├── Commands/           # server, maintenance, accounts, API keys, feeds and OPML
│   ├── Hashing/            # bcrypt at cost 10, HTTP checks on Vapor's thread pool
│   ├── Logging/            # text/JSON swift-log bootstrap
│   └── Routes/             # health, Google Reader, Fever, REST v1, icons and media proxy
└── rivulet/                # executable: entry point only
```

`RivuletApp` wires the server and commands to `RivuletCore`. Only the app layer imports
Vapor. The core takes configuration values, clocks and runners as inputs.

- `Scheduler` selects due feeds through `FeedRepository` and gives jobs to a `JobRunner`.
  REST requests reach the same pipeline through `ManualRefreshes`.
- `RefreshPipeline` builds each request, fetches and parses the response, optionally scrapes
  pages and checks the icon. The parser receives bytes, a base URL and the check time.
  `RefreshPipeline+Storage` reads the snapshot, checks whether a page needs scraping and
  commits the prepared result through repositories.
- After commit, `IntegrationDispatcher` reads settings and the newly inserted entries on a
  separate checkout. For a saved entry it prepares the event on the caller's connection
  before the caller changes the starred state. Delivery uses a dedicated HTTP client.

## Feed parsing

The parser normalizes RSS 0.91, 0.92 and 2.0, RDF, Atom 0.3 and 1.0, and JSON Feed into
`ParsedFeed` and `ParsedEntry`. Format adapters choose the entry identity before hashing.
Changing the [fallback order](reference-notes.md#entry-identity-and-hashing) can create
a duplicate on the next refresh. Date parsing affects the sort order by publication time.

We evaluated FeedKit as a separate package on 11 encoding, eight parser and three XML
fixtures. It handled correctly labelled legacy text, CDATA, RDF and JSON Feed 1.1.
Preprocessing improved the result, but the following rules still needed our own code.

| Input | Why Rivulet handles it |
| --- | --- |
| Incorrect or missing encoding label | Valid UTF-8 can override a bad label. For other bytes the decoder checks the BOM, HTTP and document metadata, with a Windows-1252 fallback. FeedKit could corrupt the text or reject it. |
| Junk before the prolog, unknown entities, non-feed XML | The XML reader must tolerate the same malformed input as Miniflux and allow decoding before feed detection. |
| Integer, missing or invalid dates | Try Unix seconds before layout parsing. Preserve named-zone and offset rules. An unreadable entry date uses the injected check time. A throwing model decoder could reject the entire feed. |
| Atom 0.3 | The adapter needs the version and the `issued` and `modified` fields that the evaluated models omitted. |

The [fixture inventory](../Tests/RivuletCoreTests/Fixtures/README.md) explains how to reproduce
the reference output. Reconsider a model library if a client needs raw namespace data.
Rivulet uses its own HTML tokenizer, fragment tree and allowlists for sanitization.
SwiftSoup has separate roles in text extraction and scraping. See
[parser differences](parity.md#html-sanitizer) for the security boundaries.

## Data model

| Table | Key columns |
| --- | --- |
| `users` | id, username, password_hash (bcrypt), is_admin, google_reader_username, google_reader_password_hash, fever_username, fever_token, created_at, updated_at |
| `categories` | id, user_id, title, position, created_at, updated_at |
| `integrations` | user_id (primary key, cascades with the user), the settings of the five notification providers: webhook (enabled, url, secret), ntfy, Apprise, Pushover and the Telegram bot; created on the first write |
| `feeds` | id, user_id, category_id, url, site_url, title, description, icon_id, etag, last_modified, next_check_at, check_interval, parsing_error_count, parsing_error_message, user_agent, crawler, scraper_rules, disabled, ignore_http_cache, fetch_via_proxy, archive_read_days, archive_unread_days, the notification values (webhook_url, ntfy_enabled, ntfy_priority, ntfy_topic, pushover_enabled, pushover_priority, apprise_service_urls), fetched_at, created_at, updated_at |
| `entries` | id, user_id, feed_id, hash, title, url, author, content (sanitized HTML), content_text (plain text), status (`unread` / `read`), starred, published_at, created_at, updated_at |
| `entry_tombstones` | feed_id, hash, deleted_at — a tombstoned entry must never be re-inserted |
| `enclosures` | id, entry_id, url, mime_type, size |
| `icons` | id, hash (unique), mime_type, content (BLOB), external_id (random, for the public URL), created_at |
| `api_keys` | id, user_id, token (unique), description, last_used_at, created_at; `UNIQUE (user_id, description)` |
| `entries_fts` | FTS5 virtual table over `title`, `content_text`; synced by triggers |

Categories own their feeds: deleting a category cascades to its feeds, and deleting a feed
cascades to its entries, enclosures and tombstones (upstream parity). Deleting a user cascades to
every row the account owns — its integration settings, API keys, categories, feeds and entries, and
through them the enclosures, the tombstones and, by the delete trigger, the search rows — which is
what `remove-user` relies on.

Indexes target hot paths: entries by `(feed_id, status)`, `(user_id, status, published_at)`,
`(user_id, status, created_at)` and `(user_id, status, starred)` — the last three serve the
user-scoped listings and counts; the retention archive is not user-scoped, so it runs as a
scan bounded by its batch, as in the reference. Feeds by `next_check_at` and
`(user_id, category_id)`; enclosures by `entry_id`; tombstones by `(feed_id, hash)` and
`deleted_at`; FTS5 handles search.

Entry listings use `EntryQuery` (status/starred/feed/category/id filters, date and id cursors,
pagination and optional FTS5 search) through `EntryRepository`, which also owns feed- and
category-scoped mark-as-read. Unread counts are derived from `status` through the same filters;
there is no counter table. Entry lists and counts join `feeds` only to filter by category.
SQLite can count unread rows directly from the user and status index. REST entry pages
load the subscriptions referenced by the page in groups of at most 500 IDs. The single
entry endpoint reads its own subscription. Both lookups are scoped to the account.

`SchemaMigrations.all` lists migrations in order. The names in Fluent's `_fluent_migrations`
must match the start of that list. Batch numbers start at one and advance once per upgrade.
Early CLI builds recorded several layouts as `SchemaV1`. `SchemaV2` adds only missing tables
and settings from that period, preserving existing values. `SchemaV3` adds the per-feed
`refresh_revision` counter, starting at zero for both new and existing feeds. Fresh databases
record all three names in one batch.

`SQLiteStorage.migrate()` checks a current database without taking the write lock. When work
is pending it takes `BEGIN IMMEDIATE`, checks again in case another process upgraded first,
and runs Fluent's migrator on that connection. The schema and log commit or roll back together.

## CLI

The executable calls `RivuletCLI.run` and maps errors to a non-zero exit status.
ConsoleKit dispatches commands in `RivuletApp`.

One-shot commands that use the prepared database run inside `CommandRuntime`. It loads the
configuration, sets up logging and closes the application even if the command fails while
writing its output. A shutdown error cannot mask the command's own error. Backup checks its
destination before opening the database. With `--verify`, it checks the copy after shutdown.

`FeedCommandAccount` resolves a named account or requires exactly one account when the name is
omitted. Retention and notification settings use the same connection for this lookup, the
account's feed lookup and any write. Reading settings leaves the feed timestamp unchanged.

- `serve` — builds the app via `ApplicationFactory`, applies WAL, runs the startup integrity
  check (`PRAGMA quick_check`) before migrations, migrates when `RUN_MIGRATIONS=true`, boots,
  then delegates to Vapor's built-in `ServeCommand` (so `--hostname`/`--port`/`--bind` keep
  working) and waits for the shutdown signal, like `Application.execute()` does. Unsupported
  arguments are rejected before the database is touched, and a damaged database is refused
  instead of served. The default server address comes from `LISTEN_ADDR`.
- `migrate` — applies pending SQLite migrations even when `RUN_MIGRATIONS=false`. The flag
  controls automatic migration before other database commands.
- `version` — prints the version.
- `refresh` — one pass over the due batch, then exit: the batch is read with the values the
  configuration gives the builder, each job runs once through the worker's path, a job that fails is
  reported without stopping the rest, and the pass prints what it ran. Migrations run when the flag
  is on, as `serve` has them gated, and this command does not run them when it is off.
- `status` reads stored feeds and counts without fetching. `status --json` is the stable
  [monitoring contract](parity.md#status-contract). The human output contains a summary.
- `list` defaults to feeds. Optional flags select categories or accounts. Use `status --json`
  for monitoring instead of parsing listing output.

- `create-admin` — the first account, then exit: reads the name as plain console input and the
  password as the secure input, trims both, and writes the admin row with the default "All"
  category. The existence read runs before the rules, as the reference has it, so a stored name is
  skipped whatever its characters are, and a rule failure ends the command with nothing written.
  The stored value is the bcrypt hash at the reference's cost, and the migrations run when the flag
  is on, as the other commands have them gated. Before reading a password the CLI checks
  that standard input is a terminal and that it can open the controlling terminal. Rivulet
  omits the environment path (`CREATE_ADMIN` with `ADMIN_USERNAME` and `ADMIN_PASSWORD`).
- `create-user` — another account, then exit: the same run as `create-admin` (the two commands
  share one path), with the row written as a regular account rather than an admin.
- `reset-password` — a new password for an existing account, then exit (`internal/cli/
  reset_password.go`): the same two reads, the name looked up as the account lookup reads it, the
  password rule `create-admin` applies, and the bcrypt hash written to that row alone, so the
  integration credentials stay as they were. A name with no row ends the run with `user not found`
  and nothing written.
- `remove-user <name>` — one account away, then exit: the row is deleted as the reference's
  `RemoveUser` deletes it, and the schema's cascades take every row the account owns — categories,
  feeds, entries with their attachments, tombstones and search rows, API keys and integration
  settings. A name with no row ends the run with nothing removed. There is no confirmation prompt.
- `integration-credentials` — one account's credential pairs, then exit: reads the account name and
  the two integration names as plain console input and the two passwords as the secure input, trims
  everything, and writes what the run derives — the Fever pair as the digest of `name:password`, the
  Google Reader pair as the bcrypt hash at the reference's cost, and the names as read, without the
  lowercase the account name gets. A blank read keeps what the row already holds. The duplicate
  checks run in the reference's order, with the reference's guard that an empty name is not read at
  all, and a hit ends the command with nothing written. Only a supplied Fever password
  produces a key on the console.
  Migrations run when the flag is on, as the other commands have them gated. With `--provider`
  (`webhook`, `ntfy`, `apprise`, `pushover` or `telegram`) it reads that provider's settings into the
  account's `integrations` row instead, keeping the other providers' values. The command
  displays a webhook secret only when it generates one.
- The rest: `create-api-key`, `api-keys` and `remove-api-key` (REST v1 keys), the feed commands `add`, `remove`, `retention`, `feed-notifications` and `list`, the OPML
  commands `import` and `export`, and the maintenance commands `backup`, `vacuum` and `cleanup` (the
  retention pass once with the `CLEANUP_ARCHIVE_*` values, then exit). See the [full command table](cli.md#commands).

`--help` lists every command and, like `version`, works without configuration.

## HTTP surface

`QueryParameters` reads URL queries for all three client APIs. Malformed pairs are skipped.
The form parsers keep their own error handling and precedence rules.

For REST v1, `RestV1Auth` authenticates once and passes the account ID and `RestV1Request` to
the handler. Each handler decides when to read the ID and decode the body. For example, feed
updates decode the body before looking up the row, while category updates look up the row
first. `RestV1Response` maps errors to the JSON envelope and applies the common headers.
`RestV1Query` builds the same entry filters for listing and counting rows.

- `/healthz` and `/liveness` — liveness probes: every standard method answers `200 OK`, body `OK`, no
  database access (upstream registers them on a method-less pattern; Rivulet registers the standard NIO
  set). `/readiness`, `/readyz` and `GET /healthcheck` — readiness probes: they run the storage ping and
  answer `OK` when it succeeds, otherwise 503 with the quoted database error (`HealthRoutes`).
  `GET /healthcheck` answers GET only, as upstream registers it; the differences are in `docs/parity.md`.
- `POST /accounts/ClientLogin` and `/reader/api/0/…` — the Google Reader API
  (`GoogleReaderRoutes`), authenticated with the integration credentials.
- `/fever` — the Fever API (`FeverRoutes`), authenticated with the `api_key` digest of the Fever pair.
- The [REST v1 endpoints](#rest-v1-endpoints) accept an API key or HTTP Basic credentials.
- `GET /feed-icon/:externalID` — the stored feed icon (`IconRoutes`).
- `GET /proxy/:digest/:url` — the media proxy (`MediaProxyRoutes`): the media a signed link names,
  read from its origin through a fetcher with the media proxy's own timeout.

### REST v1 endpoints

`RestV1Routes` implements 24 of Capy Reader's 25 declared calls. A nonempty
`X-Auth-Token` takes precedence over Basic authentication. An invalid key returns 401.
Manage keys through `create-api-key`, `api-keys` and `remove-api-key`. See
[the client notes](clients.md#capy-reader) for setup and the unsupported category lookup.

| Method and path | Operation |
| --- | --- |
| `GET /v1/me` | Read the authenticated account |
| `GET /v1/categories` | List categories, optionally with `counts=true` |
| `POST /v1/categories` | Create a category |
| `PUT /v1/categories/{categoryID}` | Update a category |
| `DELETE /v1/categories/{categoryID}` | Delete a category |
| `GET /v1/categories/{categoryID}/feeds` | List category feeds |
| `GET /v1/categories/{categoryID}/entries` | List category entries |
| `PUT /v1/categories/{categoryID}/mark-all-as-read` | Mark the category read |
| `GET /v1/feeds` | List feeds |
| `POST /v1/feeds` | Subscribe to a feed |
| `GET /v1/feeds/{feedID}` | Read a feed |
| `PUT /v1/feeds/{feedID}` | Update a feed |
| `DELETE /v1/feeds/{feedID}` | Remove a feed |
| `GET /v1/feeds/{feedID}/icon` | Read a feed icon |
| `PUT /v1/feeds/{feedID}/refresh` | Refresh a feed |
| `PUT /v1/feeds/{feedID}/mark-all-as-read` | Mark the feed read |
| `GET /v1/feeds/{feedID}/entries` | List feed entries |
| `GET /v1/entries` | List matching entries |
| `PUT /v1/entries` | Update entry state in bulk |
| `GET /v1/entries/{entryID}` | Read an entry |
| `PUT /v1/entries/{entryID}/bookmark` | Toggle the star |
| `POST /v1/entries/{entryID}/save` | Request delivery to a configured integration |
| `GET /v1/icons/{iconID}` | Read an icon by ID |
| `GET /v1/integrations/status` | Read integration status |

`ClientSequenceReplayTests` compares these methods and paths with the live route table.
A missing pattern such as `GET /v1/categories/{categoryID}` returns the router's 404.
The client APIs have no browser sessions, REST key management or CORS preflight routes.

## Decisions and deviations from Miniflux

| Topic | Miniflux | Rivulet | Why |
| --- | --- | --- | --- |
| Database | PostgreSQL (required) | SQLite, single file, WAL | Maximal lightness for a personal VPS; zero services to run |
| Full-text search | `tsvector` + `ts_rank` | FTS5 + `bm25()` | SQLite-native; ranking tuned, not matched exactly |
| Feed ↔ icon | `feed_icons` join table (many-to-many) | direct `feeds.icon_id` | One icon per feed is sufficient; dedup by hash retained |
| Integration credentials | configured on the web UI integrations page | set via a CLI command | No web UI (explicit non-goal) |
| Accept-Encoding | `br,gzip` | `gzip` advertised (brotli deferred) | AsyncHTTPClient decompression is gzip/deflate only; documented in parity notes |
| Timestamps | `timestamptz` | unix seconds (INTEGER) | SQLite convention; avoids timezone ambiguity |
| Arrays | PostgreSQL arrays | child tables | SQLite has no array types |
| Web sessions | cookie sessions for the web UI | none | No web UI (explicit non-goal) |
| Bare invocation | `miniflux` starts the server | `rivulet` prints help and fails | The CLI is explicit about what it runs; `serve` is a command like any other |
| Config names | `LISTEN_ADDR`, `BASE_URL`, `LOG_LEVEL`, … | same where meaningful; `DATABASE_URL` = SQLite file path | Familiar to Miniflux users |
| Web UI and REST v1 | full UI + REST v1 | CLI administration and the REST subset used by Capy Reader | Focus on the client APIs that matter |

## Configuration

`EnvironmentValues` reads exact environment keys and trims their values.
Empty values fall back to the defaults — except the choice options (`LOG_LEVEL`, `LOG_FORMAT`,
`POLLING_SCHEDULER`, `MEDIA_PROXY_MODE`) and `MEDIA_PROXY_RESOURCE_TYPES`, whose values are
validated before the fallback (an empty value is an error, like upstream); booleans accept
`1/yes/true/on` and `0/no/false/off` (case-insensitive). Deliberate differences:

- `DATABASE_URL` is required, must be a SQLite file path and must not carry a URL scheme
  (upstream ships a default PostgreSQL DSN).
- `RUN_MIGRATIONS` defaults to `true` (upstream: `false`).
- `LISTEN_ADDR` accepts a single TCP `host:port`; the upstream comma-separated list (including
  Unix socket paths) is rejected with a clear error.
- The choice options are matched case-insensitively (`MEDIA_PROXY_MODE=All` is `all`); upstream
  compares them as written.
- An empty numeric value falls back to its default; upstream runs the validator first, so an empty
  `MEDIA_PROXY_HTTP_CLIENT_TIMEOUT`, for one, is an error there.
- Polling and scheduling minutes, cleanup hours and the HTTP body size must fit in a signed
  integer after conversion to seconds or bytes. A conversion error names the variable and
  stops startup before opening the database.

## Storage and concurrency

- Swift 6 strict concurrency throughout; `async/await` end to end.
- Vapor + SwiftNIO for the server; the same HTTP client stack for fetching feeds.
- Each cached fetcher client uses one event loop from AsyncHTTPClient's shared group.
  This keeps the upload delegate and a reused HTTP/1 channel on the same loop through
  shutdown. Different clients can use different loops, and each pool can still open
  concurrent connections within its usual limit.
- Feed refresh, discovery, icons and scraping share the feed fetcher. The media proxy and
  notification providers have separate fetchers with their own settings. Each keeps up to eight
  idle clients, keyed by host and proxy. Clients expire after 60 seconds. A request can finish
  on an expired client while later requests use its replacement.
- A single deadline includes DNS, redirects and body reads. Blocking system lookups run on the
  NIO thread pool. Cancellation or expiry stops waiting and discards any late DNS answer.
  Each fetcher drains pending requests before closing its clients. Standalone fetchers can
  restart after shutdown. Application teardown closes all three pools permanently.
- SQLite access goes through a thin storage wrapper because the driver manages only
  `PRAGMA foreign_keys` per connection: the wrapper applies the required pragmas on every pooled
  connection checkout (`busy_timeout=5000`, `synchronous=NORMAL`) and `journal_mode=WAL` once per file
  and exposes `Database.withConnection` plus raw SQL via SQLKit. There is no `DatabasePool`
  type in FluentKit — pool configuration lives in `FluentSQLiteConfiguration`.
- `SQLiteStorage.prepare()` enables `journal_mode=WAL`, verifies that SQLite accepted it, and
  runs before migrations.
- Schema-lookup pragmas (`index_info`, `table_info`, …) resolve against the connection's cached
  schema and do not refresh it: a pooled connection that loaded its schema before the migration
  (for example, the one that ran `journal_mode=WAL`) keeps seeing the old schema. Run an
  ordinary statement first (or use a fresh connection) when such a pragma must observe the
  current schema.
- The driver keeps one pooled connection per event loop: `withConnection` bodies must not open
  a nested checkout (repositories take the checked-out connection) — a nested checkout waits
  for the pool and fails on the connection-pool timeout.
- `withTransaction` wraps a checkout in `BEGIN IMMEDIATE` … `COMMIT`, or `ROLLBACK` when the body
  throws. The immediate lock makes a write batch fail cleanly instead of upgrading a read
  snapshot halfway; the tombstone guard is part of the insert statement, so a refresh cannot
  race a cleanup that commits between an existence check and the insert.
- The scheduler owns a task group for one batch and starts at most `WORKER_POOL_SIZE`
  jobs at once. A job failure frees a slot for the next job. Cancelling the tick stops
  new jobs, waits for active children and skips pending retention. SIGINT and SIGTERM let
  the current cycle finish, including any due retention pass. The process installs
  dispatch sources before starting the server. It logs failures and releases each batch
  report before the next wait. The shutdown hook runs once after the loop. SIGHUP
  reload is unsupported.
- The server cancels and joins REST refreshes before stopping the notification dispatcher.
  Every concurrent dispatcher shutdown waits for in-flight sends to finish cancellation
  before the application closes its HTTP clients.
- A refresh snapshots request settings, validators and the feed revision. Network requests,
  parsing and sanitization run outside the write transaction. The writer rechecks ownership
  and settings before merging entries. A subscription change that affects the request or
  processing invalidates the result. Unrelated edits such as a new title survive the merge.
- The first result committed against a revision advances the counter, even for a conditional
  hit or a recorded failure. A delayed response can add missing entries, subject to the
  tombstone check. It cannot overwrite entries, validators, errors, the icon or the schedule.
  This also covers another process refreshing the same feed within the same second.
  Only hashes inserted by a committed transaction are handed to the dispatcher.
- The refresh writer compares up to 64 entries at a time and inserts new ones in input
  order behind a tombstone check. An unchanged entry still counts as updated when
  updates are enabled, without rewriting its HTML or full-text index. A removed
  enclosure still requires a write. Batches containing attachments or duplicate hashes
  use the ordered single-entry path. Every batch shares the feed's transaction.
- WAL allows concurrent readers with a single writer; `busy_timeout` absorbs short lock
  contention; a truncating checkpoint runs on shutdown (a blocked checkpoint is logged and the
  teardown continues); `journal_size_limit` (64 MiB) is the size the WAL is truncated to when it
  is reset after a checkpoint.
- Maintenance lives on the wrapper: `backup(to:)` (`VACUUM INTO`), `vacuum()` (a rebuild followed
  by a truncating checkpoint, so freed pages actually leave the file), `quickCheck()` at `serve`
  startup — a corrupt database is reported as `StorageError.databaseCorrupt` and never served —
  and `checkpoint()` on shutdown. `checkpoint()`/`vacuum()` report a reader that prevents the WAL
  truncation as `StorageError.checkpointBusy` instead of claiming success. The CLI stages forced
  replacements in the destination directory. `--verify` checks the snapshot on a separate
  connection before publication, including foreign keys and FTS5 consistency. See
  [backup and restore](backup-restore.md).
- Retention is a driver (`Retention.run` over `RetentionPolicy`), not a timer: it mirrors the
  reference's two `ArchiveEntries` passes, one transaction each, with the reference defaults, the
  batch guard and the one-day clamp. A feed's own age (`feeds.archive_read_days`,
  `archive_unread_days`, set by `rivulet retention`) replaces the global one for its entries, so a
  negative global age keeps only the feeds without an age of their own instead of skipping the pass.
  `serve` schedules it through the cadence loop's cleanup step, which runs it once the configured
  frequency has passed.
- `Seeding` builds deterministic feed/entry corpora in one transaction (recursive CTE) for
  benchmarks and the opt-in heavy suite.

## Porting rules

- Ported Miniflux code carries a header comment with the original path (see `AGENTS.md`).
- Behavior visible to users or clients must match the reference (see `docs/reference-notes.md`);
  internal structure may differ — SQLite forces a redesigned storage layer anyway.
- Attribution lives in `NOTICE`; keep it accurate as new code and test fixtures are ported.
