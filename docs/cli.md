# CLI and configuration reference

For the [systemd service](install.md), run `sudo rivulet-ctl` in place of `rivulet`.
For manual installations use the database owner's account and environment.
Run `rivulet <command> --help` to see arguments. Use an interactive terminal for
password prompts. See [configuration](#configuration) for the complete list of settings.

## Commands

| Command | What it does |
| --- | --- |
| `rivulet serve` | Start HTTP and background tasks. Use `LISTEN_ADDR` or pass `--hostname`, `--port`, `--bind` or `--unix-socket` |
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
| `rivulet create-api-key <description> [--user <name>]` | Creates an API key for the REST v1 API (`X-Auth-Token`) |
| `rivulet api-keys [--user <name>]` | Lists REST API key descriptions and UTC creation and last-use times without showing tokens |
| `rivulet remove-api-key <description> [--user <name>]` | Revokes the key with that exact description for one account |
| `rivulet add <url>` | Subscribe without fetching. Use `--user` to choose an account and `--category` for an existing category |
| `rivulet remove <url>` | Unsubscribes from a feed and deletes its entries |
| `rivulet retention <url>` | Set `--read-days` and `--unread-days` to days, `never` or `default`. Omit both to inspect the settings |
| `rivulet feed-notifications <url>` | Set delivery with `--ntfy`, `--pushover`, `--ntfy-priority` and `--pushover-priority`. Prefer `--prompt` for `--webhook-url`, `--ntfy-topic` and `--apprise-service-urls`. See [notifications](#notifications) |
| `rivulet list` | List feeds, categories (`--categories`) or accounts (`--users`) |
| `rivulet import <file>` | Imports subscriptions from an OPML file or an http(s) URL |
| `rivulet export` | Writes the subscriptions as OPML to stdout, or to `--file` |
| `rivulet backup <destination>` | Create a snapshot. Use `--verify` to check it and `--force` to replace a nonempty destination |
| `rivulet vacuum` | Rebuilds the database file to release free pages |

`rivulet --help` and `rivulet version` work without configuration. Database commands
require `DATABASE_URL`. Feed commands need `--user` when there are multiple accounts.
`list` and `export` expose full subscription URLs. Keep the output private.
For key rotation, see [REST keys](deploy.md#manage-rest-api-keys).

## Notifications

Configure each provider with `rivulet integration-credentials --provider` followed by its name.
New entries go to enabled providers. Saving an entry sends it only to the webhook.
For ntfy and Pushover, also turn on delivery for the feed.

- `rivulet feed-notifications <url> --user alice --prompt` hides the webhook URL, ntfy
  topic and Apprise service URLs. Leave a value blank to keep it or enter `default` to
  inherit the account setting. Direct values passed with `--webhook-url`, `--ntfy-topic`
  or `--apprise-service-urls` may be visible in process listings and shell history.
- `rivulet feed-notifications <url> --ntfy on --pushover on` enables both. Use `off`
  to disable either. `--ntfy-priority` takes an integer. `--pushover-priority` also
  accepts `lowest` and `low`.

## Configuration

Export settings in the environment before starting the process. Only `DATABASE_URL`
is required. These are the binary defaults. The [systemd installer](install.md)
sets `RUN_MIGRATIONS=false`, a public `BASE_URL` and a persistent media key.
Use `true` or `false` for booleans. Unknown names are ignored.

| Variable | Default | Meaning |
| --- | --- | --- |
| `DATABASE_URL` | — | Path of the SQLite database file |
| `LISTEN_ADDR` | `127.0.0.1:8080` | `host:port` the server listens on |
| `BASE_URL` | `http://localhost` | Public URL including any proxy prefix. Does not mount routes under that prefix |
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
| `SCHEDULER_ENTRY_FREQUENCY_MIN_INTERVAL` | `5` | Shortest interval in minutes (entry frequency) |
| `SCHEDULER_ENTRY_FREQUENCY_MAX_INTERVAL` | `1440` | Longest interval in minutes, also used for feeds with no recent entries (entry frequency) |
| `SCHEDULER_ENTRY_FREQUENCY_FACTOR` | `1` | Multiplies the weekly entry count (entry frequency) |
| `CLEANUP_FREQUENCY_HOURS` | `24` | Hours between retention passes |
| `CLEANUP_ARCHIVE_READ_DAYS` | `60` | Read entries older than this are archived (negative = never); a feed's own value (`rivulet retention`) takes precedence |
| `CLEANUP_ARCHIVE_UNREAD_DAYS` | `180` | Unread entries older than this are archived (negative = never); a feed's own value (`rivulet retention`) takes precedence |
| `CLEANUP_ARCHIVE_BATCH_SIZE` | `10000` | Entries archived per status per pass |
| `HTTP_CLIENT_TIMEOUT` | `20` | Fetch timeout, in seconds |
| `HTTP_CLIENT_MAX_BODY_SIZE` | `15` | Maximum response body in MiB |
| `HTTP_CLIENT_USER_AGENT` | Rivulet's own | User-Agent sent with fetches |
| `HTTP_CLIENT_PROXY` | — | Trusted HTTP or SOCKS5 proxy without credentials for opted-in feeds. [Network policy](security.md#proxy-trust) |
| `FETCHER_IGNORE_HTTP_CACHE` | `false` | Ignore ETag / Last-Modified for every feed |
| `FETCHER_ALLOW_PRIVATE_NETWORKS` | `false` | Allow fetching from private and loopback addresses |
| `INTEGRATION_ALLOW_PRIVATE_NETWORKS` | `false` | Lets the notification integrations reach private and loopback addresses |
| `MEDIA_PROXY_MODE` | `http-only` | Media links served through `/proxy/`: `none`, `http-only` or `all` |
| `MEDIA_PROXY_RESOURCE_TYPES` | `image` | Replaces the default list. Use `image,video,audio` to cover all three kinds |
| `MEDIA_PROXY_PRIVATE_KEY` | random per start | Key the `/proxy/` links are signed with |
| `MEDIA_PROXY_CUSTOM_URL` | — | Point media links at an external proxy instead of `/proxy/` |
| `MEDIA_PROXY_HTTP_CLIENT_TIMEOUT` | `120` | Timeout of a `/proxy/` fetch, in seconds |
