# Install Rivulet on Linux

This walkthrough runs Rivulet on a Debian or Ubuntu x86-64 server with systemd. You need
sudo access, a free local port, and an HTTPS site if you want to sync over the internet.
The example mounts `https://example.org/api/rivulet` on an existing Nginx site.
Replace the hostname with yours. Your current DNS records and certificate can stay in place.
[Check your app](clients.md) before choosing a path. Some readers require a dedicated host.

Rivulet has no web interface. After installation you will connect a feed reader app.
For a manual installation or a container, see the [deployment guide](deploy.md).
If you already have a database, go straight to [upgrading](#upgrade).

The installer uses Bash, coreutils, systemd, `useradd`, `runuser`, `ss`, `cmp` and `curl`.
On a minimal Debian or Ubuntu installation, install missing tools with
`sudo apt-get install curl iproute2 passwd util-linux diffutils ca-certificates`.

## 1. Prepare a matching set of files

Get the static binary, its checksum and the `deploy/` directory from the **same version**.
The first release is still in testing. Build the package from a checkout as shown
below. The local installer expects this layout on the server.

```text
rivulet-linux-x86_64-musl
rivulet-linux-x86_64-musl.sha256
deploy/
    install.sh
    rivulet.service
    rivulet-ctl
    nginx-rivulet.conf
```

For a local build, start in the repository on an x86-64 Linux machine with Swift 6.4.4
and its matching Static Linux SDK. Replace `admin@example.org` with your SSH login.
Run one step at a time and stop on any error. Choose a fresh directory on the server.

```sh
Scripts/build-release.sh
package=$(mktemp -d)
cp -R deploy "$package/"
cp .build/static/out/Products/Release-staticlinux-x86_64/rivulet "$package/rivulet-linux-x86_64-musl"
(cd "$package" && sha256sum rivulet-linux-x86_64-musl > rivulet-linux-x86_64-musl.sha256)
ssh admin@example.org 'mkdir -m 700 rivulet-install'
scp -r "$package/deploy" "$package"/rivulet-linux-x86_64-musl* admin@example.org:rivulet-install/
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
the binary or changing the server. The second requires a fresh installation. It checks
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
`KEY=value` lines, one per line. After editing the file with `sudoedit /etc/rivulet/rivulet.env`,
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
    sudo install -m 0644 deploy/nginx-rivulet.conf /etc/nginx/snippets/rivulet.conf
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

- **Port in use or existing installation.** The installer stops before replacing anything.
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

This checkout's `deploy/install.sh` handles a fresh installation only. For an existing
service use the manual procedure below. Stop other database writers before upgrading.

For a systemd installation, use a new directory for the next version. Check the package first. Run the commands one at a
time and stop on any error. Keep the old binary, the verified snapshot and a private copy of
`/etc/rivulet/rivulet.env` off the server. The installer sets `RUN_MIGRATIONS=false`, so the
operator decides when to migrate.

```sh
deploy/install.sh --check https://example.org/api/rivulet 8080
sudo systemctl stop rivulet.service
sudo rivulet-ctl backup --verify "/var/backups/rivulet/pre-upgrade-$(date +%Y%m%d-%H%M%S).db"
sudo install -m 0755 rivulet-linux-x86_64-musl /usr/local/bin/rivulet
sudo rivulet-ctl migrate
sudo rivulet-ctl status --json
sudo systemctl start rivulet.service
curl -fsS --retry 10 --retry-connrefused --retry-delay 1 --max-time 15 http://127.0.0.1:8080/readiness
```

Review changes to the unit and helper in the new release before replacing local customizations.
After changing a unit, run `sudo systemctl daemon-reload`. For a downgrade, [restore the snapshot with its matching binary](backup-restore.md#restore-a-managed-installation).
Keep the database owned by the service account with mode 0600.
