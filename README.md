# Rivulet

Rivulet is a self-hosted feed reader for people who use native apps. A single Swift
executable fetches RSS, Atom, RDF and JSON Feed subscriptions and keeps your reading
state in SQLite. Manage accounts from the command line and read in your favorite app.
There is no web interface.

See the [0.1.0 changelog](CHANGELOG.md) and [release checklist](https://github.com/makoni/rivulet/issues/130).
The one-command installer requires a published release. For an unpublished build,
use the [local package](docs/install.md#1-prepare-a-matching-set-of-files).

## Linux server

On Debian or Ubuntu with systemd (x86-64 or arm64), [review the installer](docs/install.md#quick-install-from-a-release)
and run it in a terminal once a release is available.

```sh
curl -q --proto '=https' --proto-redir '=https' -fsSL https://github.com/makoni/rivulet/releases/latest/download/install.sh | sh
```

Enter the public HTTPS URL. After installation, [create an account and configure HTTPS](docs/install.md#3-create-an-account).
Repeat the command to [upgrade a running service](docs/install.md#upgrade).

## Quick start

Build from a checkout on Linux or macOS 13+ with Swift 6.2.3 or newer.
The Linux build has been tested with Swift 6.4.4. Use an interactive terminal,
an empty data directory and a free port 8080. Run each step separately.

```sh
swift build
export PATH="$(swift build --show-bin-path):$PATH"
umask 077
mkdir -m 700 "$HOME/rivulet-data"
export DATABASE_URL="$HOME/rivulet-data/rivulet.db"
export BASE_URL=http://127.0.0.1:8080
export LISTEN_ADDR=127.0.0.1:8080
rivulet migrate
rivulet create-admin
```

Choose a username and password. For Fever or Google Reader, also run
`rivulet integration-credentials` to set separate logins. Try the project's Atom
feed. The one-second pause lets the subscription become due.

```sh
rivulet add https://github.com/makoni/rivulet/commits/main.atom
sleep 1
rivulet refresh
rivulet status --json
rivulet serve
```

Leave the server running. In a second terminal,
`curl -fsS --max-time 15 http://127.0.0.1:8080/readiness` should print `OK`.

## Connect a reader

On the same machine, enter `http://127.0.0.1:8080` in a reader that accepts local HTTP.
Use your account password for Miniflux REST, the Google Reader login for NetNewsWire
(FreshRSS) or FeedFlow (Miniflux), and the Fever login with `/fever` appended for
NewsFlash. See [client setup and limitations](docs/clients.md) for Capy Reader,
Reeder Classic and servers under a path prefix.

For a phone or remote client, [configure HTTPS](docs/install.md#4-serve-the-api-over-https).
Set `BASE_URL` to your public HTTPS URL including the prefix, restart the server
and enter that public address in the app.

## Guides

- [Commands and configuration](docs/cli.md) · [Deployment](docs/deploy.md) · [Backup and restore](docs/backup-restore.md)
- [Security](docs/security.md) · [Testing](docs/testing.md) · [Contributing](AGENTS.md) · [Documentation index](docs/README.md)

## License and attribution

Rivulet is an independent Swift port of version 2.3.3 of
[Miniflux](https://github.com/miniflux/v2) — Copyright (c) Frédéric Guillot and contributors,
licensed under the Apache License 2.0. See [NOTICE](NOTICE) for details.

Rivulet itself is licensed under the Apache License, Version 2.0 — see [LICENSE](LICENSE).
