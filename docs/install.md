# Install Rivulet on Linux

This walkthrough runs Rivulet on a Debian or Ubuntu server with systemd (x86-64 or arm64). You need
sudo access, a free local port, and an HTTPS site if you want to sync over the internet.
The example mounts `https://example.org/api/rivulet` on an existing Nginx site.
Replace the hostname with yours. Your current DNS records and certificate can stay in place.
[Check your app](clients.md) before choosing a path. Some readers require a dedicated host.

Rivulet has no web interface. After installation you will connect a feed reader app.
For a manual installation or a container, see the [deployment guide](deploy.md).
If you already have a database, go straight to [upgrading](#upgrade).

The installer uses Bash, coreutils, systemd, `useradd`, `runuser`, `ss`, `cmp`, `flock` and `curl`.
On a minimal Debian or Ubuntu installation, install missing tools with
`sudo apt-get install curl iproute2 passwd util-linux diffutils ca-certificates`.

## Quick install from a release

This command works after the first release with an `install.sh` asset is published. For a test build,
use the [local files](#1-prepare-a-matching-set-of-files) below.

```sh
curl -q --proto '=https' --proto-redir '=https' -fsSL https://github.com/makoni/rivulet/releases/latest/download/install.sh | sh
```

On first install, enter the public HTTPS URL in the terminal. The default local port is 8080. To pass both
settings directly, use this form instead.

```sh
curl -q --proto '=https' --proto-redir '=https' -fsSL https://github.com/makoni/rivulet/releases/latest/download/install.sh | sh -s -- https://example.org/api/rivulet 18083
```

The script selects the file and SHA-256 digest for your CPU and includes the systemd service files.
It fetches the executable for that exact version over HTTPS, checks it, then uses sudo to
run the same installer as the local procedure. Use a trusted source for the script itself.
To inspect a particular release first, download its script in an empty directory, review
it and check the package without installing it.

```sh
curl -q --proto '=https' --proto-redir '=https' -fsSLO https://github.com/makoni/rivulet/releases/download/v0.1.0/install.sh
less install.sh
sh install.sh --check https://example.org/api/rivulet
```

Run `sh install.sh https://example.org/api/rivulet` to install that version. For automation,
download the script to a file and check curl's exit status before running it. When using
a pipeline in Bash, enable `set -o pipefail` to catch failures of the initial download.

After the service reports `Ready`, [create your account](#3-create-an-account).
You configure HTTPS separately. The script leaves Nginx and DNS unchanged.

## 1. Prepare a matching set of files

Get the static binary, its checksum and the `deploy/` directory from the **same version**.
Run `uname -m` on the server to choose the correct pair.

| Server CPU | Executable | Checksum |
| --- | --- | --- |
| `x86_64` | `rivulet-linux-x86_64-musl` | `rivulet-linux-x86_64-musl.sha256` |
| `aarch64` or `arm64` | `rivulet-linux-aarch64-musl` | `rivulet-linux-aarch64-musl.sha256` |

The directory listing below shows the x86-64 package. For arm64, substitute `aarch64`
for `x86_64` in both filenames, including during manual upgrades.

For a published version, download these two files and the source archive from
[GitHub Releases](https://github.com/makoni/rivulet/releases). Extract the archive and place
both files in its top directory, alongside `deploy/`. Then skip to [check and install](#2-check-and-install).

```text
rivulet-linux-x86_64-musl
rivulet-linux-x86_64-musl.sha256
deploy/
    install.sh
    upgrade.sh
    rivulet.service
    rivulet-ctl
    nginx-rivulet.conf
```

For a local build, use Linux with the same CPU architecture as the server, Swift 6.4.4
and its matching Static Linux SDK. Replace `admin@example.org` with your SSH login.
Run one step at a time and stop on any error. Choose a fresh directory on the server.

```sh
Scripts/build-release.sh
package=$(mktemp -d)
cp -R deploy "$package/"
arch=$(uname -m)
if [ "$arch" = arm64 ]; then arch=aarch64; fi
asset=.build/static/assets/rivulet-linux-$arch-musl
cp "$asset" "$asset.sha256" "$package/"
ssh admin@example.org 'mkdir -m 700 rivulet-install'
scp -r "$package/deploy" "$package"/rivulet-linux-*-musl* admin@example.org:rivulet-install/
```

On the server, run `cd ~/rivulet-install` if you used the commands above.
The server needs no Swift tools. Work in the directory with the two files and `deploy/`
on the server. Use a trusted copy in a directory other users cannot modify. The checksum
checks for corruption in transit. Obtain the installer and checksum from a trusted source.
Use regular files. The installer expects exactly one checksum line in the format produced
by `sha256sum`, including the final newline.

## 2. Check and install

```sh
deploy/install.sh --check https://example.org/api/rivulet 8080
sudo deploy/install.sh https://example.org/api/rivulet 8080
curl -fsS --max-time 15 http://127.0.0.1:8080/readiness
```

The first command checks the local package and prints the URL and listener without running
the binary or changing the server. On a fresh server the second command checks
for existing files, accounts and listeners, verifies the staged binary, creates the service
account and database, runs migrations and starts the service. It enables startup at boot
after readiness returns `OK`. It leaves DNS, TLS, Nginx and the firewall alone.

The last argument is the **local** port (default 8080, range 1024–65535). If 8080 is busy,
choose another port such as 18083 and change the Nginx upstream and local checks to match.
The first argument accepts an HTTPS hostname with optional path segments made of letters,
digits, hyphens and underscores. Use the manual setup for other URL formats.

| Installed item | Purpose |
| --- | --- |
| `/usr/local/bin/rivulet` | Static executable |
| `/usr/local/sbin/rivulet-ctl` | Runs CLI commands as the service account with the service configuration |
| `/etc/systemd/system/rivulet.service` | Starts the daemon as the dedicated `rivulet` user |
| `/etc/rivulet/rivulet.env` | Settings and the generated media signing key |
| `/var/lib/rivulet/rivulet.db` | Live SQLite database |
| `/var/backups/rivulet/` | Destination for manual backups |

Use `sudo rivulet-ctl` for the commands shown as `rivulet` in the other guides. If your
sudo path excludes `/usr/local/sbin`, use the full path. Keep settings as plain, unquoted
`KEY=value` lines, one per line. Do not repeat keys, indent assignments or continue lines with a backslash.
After editing the file with `sudoedit /etc/rivulet/rivulet.env`,
run `sudo systemctl restart rivulet.service`. Keep the media key private and stable so
cached media links survive restarts.

## 3. Create an account

Run these in an interactive terminal. Choose a username such as `alice` and a strong password.
The second command sets separate login pairs for Fever and Google Reader. Skip it if all
clients use REST. FeedFlow's Miniflux option uses Google Reader. Keep the printed Fever
key private.

```sh
sudo rivulet-ctl create-admin
sudo rivulet-ctl integration-credentials
sudo rivulet-ctl status --json
```

## 4. Serve the API over HTTPS

Back up your site configuration. Keep the listener on loopback. Review the
[Nginx snippet](../deploy/nginx-rivulet.conf) and repeat any required site-level
`add_header` directives in the new location. Copy the example only if the destination is free.

```sh
sudo test ! -e /etc/nginx/snippets/rivulet.conf &&
    sudo test ! -L /etc/nginx/snippets/rivulet.conf &&
    sudo install -m 0644 /etc/rivulet/nginx-rivulet.conf.example /etc/nginx/snippets/rivulet.conf
```

Use `sudoedit /etc/nginx/snippets/rivulet.conf`. If the snippet already exists, merge
changes by hand. The example ships with `/rivulet`. **For this walkthrough replace every
`/rivulet` in the snippet with `/api/rivulet`**, including both rewrites. Match the
upstream port to `LISTEN_ADDR` and keep the final slash on `proxy_pass`.
Add this line **inside the existing HTTPS server block**,
alongside its other locations.

```nginx
include /etc/nginx/snippets/rivulet.conf;
```

```sh
sudo nginx -t && sudo systemctl reload nginx
curl -fsS --max-time 15 https://example.org/api/rivulet/readiness
curl -fsS --user alice https://example.org/api/rivulet/v1/me
```

Expect `OK` and then your account details after entering the account password at curl's prompt.
Check the original site too. The trailing slash on `proxy_pass` removes the prefix before
forwarding. The `^~` location keeps the site's static file rules from intercepting icons or
media. `BASE_URL` puts the public prefix back into generated links.

## 5. Connect a reader

Choose the [account type, address and credentials for your app](clients.md#connecting-through-a-reverse-proxy).
The browser landing page only reports `OK`. Fever clients need an existing subscription.
To try the project's Atom feed with a single account, run the following, then sync and
open an entry in your app.

```sh
sudo rivulet-ctl add https://github.com/makoni/rivulet/commits/main.atom
sleep 1
sudo rivulet-ctl refresh
sudo rivulet-ctl status --json
```

The scheduler selects feeds whose next check is strictly in the past, in whole seconds.
The pause lets the first refresh pick up the new feed.

## Troubleshooting

- **Port in use or unrecognized installation.** The installer stops before replacing anything.
  Check `sudo ss -ltnp` and `sudo systemctl status rivulet.service`. Use the upgrade steps for an
  existing service.
- **Startup failed.** Inspect `sudo journalctl -u rivulet.service -n 50`. A partial install
  keeps the files it already wrote. Once the binary, configuration and unit are in place,
  correct the error, run `sudo rivulet-ctl migrate`, start the service, check readiness and
  enable it with `sudo systemctl enable rivulet.service`.
- **Local readiness succeeds but public requests fail.** Check the Nginx server block, prefix
  and upstream port. A 401 on `/v1/me` without credentials is expected.
- **Login works but a subscription is empty.** Check `sudo rivulet-ctl status --json` for
  errors and the next scheduled check. `sudo rivulet-ctl refresh` fetches only feeds due now.

## Upgrade

For a running service installed with this guide, repeat the [release installation command](#quick-install-from-a-release)
during a maintenance window. You initiate each upgrade. No background updater runs.
Stop other CLI jobs and database writers first. Keep an independent off-host backup of the
database and `/etc/rivulet/rivulet.env`, and retain the old executable.

The installer recognizes the service without prompting for a URL. Reusing your original
arguments also works. Existing settings take precedence, including the URL, port and media key.
The installer leaves the service unit, CLI helper, accounts and Nginx configuration intact.

- **Same release.** If the installed executable already matches the release checksum,
  the script reuses the installed file. It still requests sudo, takes the installation lock,
  checks the layout and waits for readiness. Different bytes reporting the installed version cause
  an error before the service stops. Confirm the source of both binaries and use the manual
  procedure if a rebuild is intentional. A second installer exits with an error while the lock is held.
- **Newer release.** The installer checks the package and versions before stopping the
  service. The old binary writes and verifies a snapshot under `/var/backups/rivulet/`.
  Only a verified snapshot receives its final `.db` name. The new binary migrates a private
  copy of the database. Once that succeeds, the installer moves the old executable out of
  service, switches the database and installs the new executable before starting the service.
  Allow space for the backup, the database copy, migration work and both binaries.
- **Failure.** On a backup or migration error the installer attempts to restart the old service. If startup or readiness
  fails after replacement, the installer restores the original executable and database
  before restarting. It reports a failure even when recovery succeeds. Keep the snapshot
  until you have verified your clients and saved a copy off the server. Unexpected SQLite
  journals after shutdown block automatic restart. Follow the recovery steps below.

To check a downloaded release without installing it, run `sh install.sh --check`. With the
[local package](#1-prepare-a-matching-set-of-files), run `sudo deploy/install.sh` from the
new package directory to upgrade. Check the result with `sudo rivulet-ctl version` and
`sudo rivulet-ctl status --json`.

Automatic upgrades refuse downgrades and new development builds. They require the
standard database path, `LISTEN_ADDR=127.0.0.1:8080` (or another port from 1024 to 65535),
`RUN_MIGRATIONS=false`, and the original systemd unit and helper with no unit overrides.
The installer checks the numeric owner, group and mode of the existing files before
stopping the service. The executable and helper must be root:root 0755 and the unit
root:root 0644. The configuration directory and file must be root:rivulet 0750 and
0640 respectively. The database and backup directories must be rivulet:rivulet 0700
and the database file rivulet:rivulet 0600. Check unexpected permissions before retrying.
Use the [manual procedure](#manual-upgrade) for an older unit, a customized installation or a build without
`/readiness`.

### Recover an interrupted upgrade

If the installer reports a successful rollback, check readiness and sign in before retrying.
After a forced interruption, power loss or failed rollback, work through these steps first.

1. Stop other writers and confirm that no installer is running. Stop the unit with
   `sudo systemctl stop rivulet.service`. Keep it stopped while identifying the files.
2. Preserve the configuration, the live database and its matching `-wal`, `-shm` and
   `-journal` files together. The WAL may contain committed data. Never delete one to
   make an upgrade proceed. If a writer is still running, stop it before copying anything.
3. Inspect the directories reported by the installer. Under `/usr/local/bin/.rivulet-upgrade.*`,
   `previous` is a link to the old executable. Under `/var/lib/rivulet/.upgrade.*`, `previous`
   is the old database when present. The public executable path can be empty during the switch.
   A file named `next.db` may be only partly migrated. Preserve all these files for diagnosis.
4. To roll back, choose the verified `/var/backups/rivulet/pre-upgrade-<version>-<time>-<id>.db`
   for that attempt and the executable for that version. Never use a `.pending` file. If the
   interruption came before verification, use a known good backup or have the original database
   and its journals checked together. A rollback loses changes since the snapshot.
5. Follow [Restore a managed installation](backup-restore.md#restore-a-managed-installation).
   After verifying the service, move the interrupted staging directories to private storage
   outside the two installation directories. A leftover executable named `previous` blocks
   another automatic upgrade.

### Manual upgrade

For a customized service, adapt the paths and commands to its configuration. Stop
other database writers. Use a new directory for the next version. Check the package first. Run the commands one at a
time and stop on any error. Keep the old binary, the verified snapshot and a private copy of
`/etc/rivulet/rivulet.env` off the server. The installer sets `RUN_MIGRATIONS=false`, so the
operator decides when to migrate.

```sh
deploy/install.sh --check https://example.org/api/rivulet 8080
sudo systemctl stop rivulet.service
sudo rivulet-ctl backup --verify "/var/backups/rivulet/pre-upgrade-$(date +%Y%m%d-%H%M%S).db"
arch=$(uname -m)
if [ "$arch" = arm64 ]; then arch=aarch64; fi
sudo install -m 0755 "rivulet-linux-$arch-musl" /usr/local/bin/rivulet
sudo rivulet-ctl migrate
sudo rivulet-ctl status --json
sudo systemctl start rivulet.service
curl -fsS --retry 10 --retry-connrefused --retry-delay 1 --max-time 15 http://127.0.0.1:8080/readiness
```

Review changes to the unit and helper in the new release before replacing local customizations.
After changing a unit, run `sudo systemctl daemon-reload`. For a downgrade, [restore the snapshot with its matching binary](backup-restore.md#restore-a-managed-installation).
Keep the database owned by the service account with mode 0600.
