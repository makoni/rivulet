# Changelog

## 0.1.0

Rivulet is a self-hosted feed reader for native clients. This first release runs as a
single Linux x86-64 executable and stores accounts, subscriptions, entries and the search
index in one SQLite database.

### Reading and syncing

- Subscribe to RSS, Atom, RDF and JSON Feed sources. Import and export subscriptions as OPML.
- Sync through the Google Reader and Fever APIs or the subset of Miniflux REST v1 used by
  Capy Reader. Manage accounts and client credentials from the command line.
- List REST API keys and their last recorded use without displaying tokens. Revoke
  a single key by its description without restarting the server.
- Search entries with SQLite FTS5. Fetch full articles with CSS rules or automatic article
  extraction. Configure the media proxy and per-feed retention from the server.
- Send new entries to a webhook, ntfy, Apprise, Pushover or Telegram. A webhook can also
  receive saved entries.

### Running the server

- The server schedules refreshes, adjusts polling intervals and cleans up old entries.
  It supports conditional HTTP requests and blocks private network destinations by default.
- Inspect feed status, check readiness and make verified backups while the server is running.
- Install the static Linux executable and systemd service with a single command. The
  [installation guide](docs/install.md) also covers local packages, HTTPS and client setup.
  Reuse the command for upgrades with verified backups, staged migrations and rollback.

### Upgrading from a development build

Stop the service and make a verified backup with the old binary before upgrading. Run
`rivulet migrate` with the new binary, check `rivulet status --json`, then restart.
The first versioned upgrade adds missing tables and settings to earlier `SchemaV1`
databases. The schema and migration log commit together. To downgrade, restore the
backup with its matching binary.
