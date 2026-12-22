# Deploying

Merging to `main` publishes the app. The `image` workflow builds the server and the Flutter web app into one
container image, checks it and pushes it to `ghcr.io/ananaso/checklist:main`. Within the hour,
`podman-auto-update.timer` on the server pulls it and restarts `checklist`, and rolls back if the new one does not
pass its health check. Nothing is built on the server or copied to it by hand.

```
Internet ─► Caddy ── forward_auth ──► Authelia (login, 127.0.0.1:9091; from home-server-gateway)
              │  (only once logged in)
              └── /* ──► checklist container (127.0.0.1:8090) ──► SQLite
                           /api/*  the app's calls and live updates
                           /*      the Flutter web build
```

- The **web app** keeps no data of its own. It calls the checklist server for everything, and a WebSocket tells it
  when anyone changes something, so you both see the same lists live.
- The **checklist container** holds the only copy of the data, in `/var/lib/checklist-data/checklist.sqlite` on the
  server. It listens on localhost only and refuses API calls that didn't come through the login.
- **Authelia** handles logins; Caddy asks it about every request. It is shared with the server's other apps and
  set up from the [home-server-gateway](https://github.com/ananaso/home-server-gateway) repository, along with the
  Caddy snippet (`import authelia`) the checklist site uses.
- The **Android app** uses the server too, and like the web app keeps no lists of its own. It logs in through the
  same Authelia page.

| File | Goes to |
| --- | --- |
| `checklist.container`, `checklist.network` | `/etc/containers/systemd/` |
| `checklist-backup` | `/usr/local/libexec/checklist-backup` |
| `checklist-backup.service`, `checklist-backup.timer` | `/etc/systemd/system/` |
| `caddy/checklist.caddy` | your Caddyfile (paste in or `import`), after the gateway's `authelia.caddy` |

Run the commands on the server, from a checkout of this repository, unless a step says otherwise. Replace
`example.com` with your domain throughout.

The container runs as a fixed range of users on the server (`UIDMap` in `checklist.container`): the image's user is
**1910010001** on the server, and that user owns `/var/lib/checklist-data`. The commands below use that number.

## Shared prerequisites

The cycling-training setup already provides `podman-auto-update.timer` running hourly. On a server without it:

```sh
grep -rl 'AutoUpdate\|io.containers.autoupdate' /etc/containers/systemd   # everything it will update
sudo systemctl edit podman-auto-update.timer   # add the three lines below
#   [Timer]
#   OnCalendar=
#   OnCalendar=hourly
sudo systemctl enable --now podman-auto-update.timer
```

And `sqlite3`, for the backups: `sudo dnf install -y sqlite`.

## The image

Merge to `main` and wait for the `image` workflow to pass. GitHub makes a new package **private** even when its
repository is public. On the package's page (your GitHub profile → Packages → `checklist` → Package settings), set
the visibility to **Public**, then check that the server can pull it without signing in:

```sh
sudo podman pull ghcr.io/ananaso/checklist:main
```

## Moving the server to the image

Do this once, on a server that runs the old `checklist-server.service` (the Dart SDK, `deploy.sh` and
`/srv/checklist`). On a new server, follow [Setting up a new server](#setting-up-a-new-server) instead. Authelia
keeps running as it is: Caddy's `import authelia` snippet from the gateway points at the same `127.0.0.1:9091`.
Authelia's own move to a container comes after this one works; the gateway README has the steps ("Moving from the
systemd service").

The old service ran with `DynamicUser=yes`, so its database is in `/var/lib/private/checklist/` (with
`/var/lib/checklist` a link to it). It is copied, never moved: until [step 9](#9-clean-up), the old setup is
untouched and [Rolling back](#rolling-back) puts it back.

### 1. A backup, with the old server running

```sh
systemctl is-active checklist-server   # active
sudo sqlite3 /var/lib/private/checklist/checklist.sqlite ".backup '/root/checklist-before-container.sqlite'"
sudo sqlite3 /root/checklist-before-container.sqlite "pragma integrity_check; select count(*) from checklists;"
```

The last command prints `ok` and the number of checklists. Note the number. Also save a copy of the Caddyfile, for
rolling back:

```sh
sudo cp /etc/caddy/Caddyfile /etc/caddy/Caddyfile.before-container
```

### 2. Stop the old server

The container takes over its port (8090), and the database must not change while it is copied.

```sh
sudo systemctl disable --now checklist-server-restart.path checklist-server
sudo ss -ltnp | grep ':8090 ' || echo "port free"
sudo ls -la /var/lib/private/checklist/
```

After a clean stop the folder holds only `checklist.sqlite`: the server folds its `-wal` file back in when it
closes. If a `checklist.sqlite-wal` is still there, the next step copies it too.

### 3. Copy the database into the container's folder

```sh
sudo install -d -m 700 -o 1910010001 -g 1910010001 /var/lib/checklist-data
sudo sh -c 'cd /var/lib/private/checklist && for f in checklist.sqlite checklist.sqlite-wal; do
  if [ -e "$f" ]; then install -m 600 -o 1910010001 -g 1910010001 "$f" /var/lib/checklist-data/; fi; done'
sudo ls -ln /var/lib/checklist-data/   # owner and group 1910010001
```

Check the copy as the container's user, so that any file SQLite creates beside it belongs to that user too:

```sh
sudo setpriv --reuid=1910010001 --regid=1910010001 --clear-groups \
  sqlite3 /var/lib/checklist-data/checklist.sqlite "pragma integrity_check; select count(*) from checklists;"
```

It prints `ok` and the same number as step 1. No SELinux step is needed: the unit's `Volume=...:Z` labels the folder
for the container when it starts.

### 4. Container

```sh
sudo cp deploy/checklist.container deploy/checklist.network /etc/containers/systemd/
sudo systemctl daemon-reload
sudo systemctl start checklist
sudo podman healthcheck run checklist && echo healthy
curl -i http://127.0.0.1:8090/healthz                                              # 200 ok
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8090/                    # 200: the web app
curl -s -o /dev/null -w '%{http_code}\n' -X POST http://127.0.0.1:8090/api/rpc     # 401: no user name
sudo ls -lZ /var/lib/checklist-data/   # container_file_t
sudo podman network inspect systemd-checklist --format '{{.Options.isolate}}'       # strict: no other container gets in
```

`systemctl start` returns once the container is healthy. If it fails, see
[The container doesn't start](#the-container-doesnt-start-or-is-unhealthy) and, if need be,
[roll back](#rolling-back).

### 5. Caddy

The checklist block now uses the gateway's `(authelia)` snippet, which lives in its
[caddy/authelia.caddy](https://github.com/ananaso/home-server-gateway/blob/main/caddy/authelia.caddy) together with
the `auth.example.com` site. From a checkout of home-server-gateway:

```sh
sudo install -m 644 caddy/authelia.caddy /etc/caddy/authelia.caddy
sudoedit /etc/caddy/authelia.caddy   # your domain in place of example.com
```

Then, in the Caddyfile:

1. **Remove your existing `auth.example.com { ... }` block.** `authelia.caddy` has its own, and two blocks for the
   same site are an error.
2. Add `import /etc/caddy/authelia.caddy` after the global options block (if any) and before the sites that use it.
3. Replace the `checklist.example.com` block with the one in [caddy/checklist.caddy](caddy/checklist.caddy). The
   `root`, `file_server` and `Cache-Control` lines are gone: the container serves the web app and sets its cache
   headers.

```sh
sudo caddy validate --config /etc/caddy/Caddyfile && sudo systemctl reload caddy
```

`File to import not found: authelia` means the `import /etc/caddy/authelia.caddy` line is missing or comes after the
checklist block.

### 6. Check it in a browser

Open `https://checklist.example.com` in a private window. You are sent to the login page, then back to the app with
all your lists. Tick something on one device and see it change on another (the WebSocket). The Home Screen apps on
the phones keep working as before: same address, same login.

### 7. Backups

```sh
sudo install -d -m 700 -o 1910010001 -g 1910010001 /var/lib/checklist-backup
sudo install -m 755 deploy/checklist-backup /usr/local/libexec/checklist-backup
sudo cp deploy/checklist-backup.service deploy/checklist-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl start checklist-backup && sudo journalctl -u checklist-backup -n 5 --no-pager
sudo systemctl enable --now checklist-backup.timer
```

### 8. Automatic updates

```sh
sudo podman auto-update --dry-run   # lists checklist with the others
```

### 9. Clean up

Once the app has worked from the container for a week or so, remove the old setup. After this,
[Rolling back](#rolling-back) is no longer possible; restore from a backup instead.

```sh
# the old units
sudo rm /etc/systemd/system/checklist-server.service \
  /etc/systemd/system/checklist-server-restart.service /etc/systemd/system/checklist-server-restart.path
sudo systemctl daemon-reload
# the old database (/var/lib/checklist is a link to it)
sudo ls -ld /var/lib/checklist   # ... -> private/checklist
sudo rm /var/lib/checklist && sudo rm -rf /var/lib/private/checklist
# the old web app, server build and Dart SDK, and their SELinux labels
sudo rm -rf /srv/checklist /opt/dart-sdk
sudo semanage fcontext -d '/srv/checklist/web(/.*)?'
sudo semanage fcontext -d '/srv/checklist/server(/.*)?'
sudo rm /etc/caddy/Caddyfile.before-container
```

Keep `/root/checklist-before-container.sqlite` as long as you like; the nightly backups replace it.

If the SSH host `deploy.sh` used (on your own computer) points at an account that existed only to receive the
rsync and run the build, remove that account's key, or the account itself. `rsync` and `unzip` were installed only
for the old deploy; remove them if nothing else uses them.

### Rolling back

Any time before step 9. Changes made in the container since step 2 are not in the old database: to keep them, use
the app's ⋮ → **Export** first, and ⋮ → **Import** (**Replace**) after rolling back.

```sh
sudo systemctl stop checklist
sudo rm /etc/containers/systemd/checklist.container /etc/containers/systemd/checklist.network
sudo systemctl daemon-reload
sudo cp /etc/caddy/Caddyfile.before-container /etc/caddy/Caddyfile
sudo caddy validate --config /etc/caddy/Caddyfile && sudo systemctl reload caddy
sudo systemctl enable --now checklist-server checklist-server-restart.path
journalctl -u checklist-server -n 5 --no-pager   # "Checklist server listening..."
```

If you installed the backup timer, `sudo systemctl disable --now checklist-backup.timer`. `/var/lib/checklist-data`
can stay for another try; remove it before step 3 of that try.

## Setting up a new server

### 1. DNS

Point `checklist.example.com` at the server, the same way as your other Caddy sites. `auth.example.com` comes with
the gateway's setup (next step).

### 2. Authelia

Authelia and the shared Caddy configuration are set up from the
[home-server-gateway](https://github.com/ananaso/home-server-gateway) repository: follow its README, "First-time
setup", if the server does not run it yet. Its configuration already has the one access rule checklist needs, in
`/etc/authelia-gateway/configuration.yml`:

```yaml
    - domain: 'checklist.example.com'
      policy: 'one_factor'
```

### 3. Container

Do [The image](#the-image) and the [shared prerequisites](#shared-prerequisites) first. The server creates an empty
database on its first start.

```sh
sudo ss -ltnp | grep ':8090 ' || echo "port free"
sudo install -d -m 700 -o 1910010001 -g 1910010001 /var/lib/checklist-data
```

Then [step 4 of the move](#4-container) (the 200, 200, 401 checks), then its [step 5](#5-caddy), of which only the
checklist block is left to add: the gateway's setup has already installed and imported `authelia.caddy`, with the
`auth.example.com` site. Then its [step 7](#7-backups) and [step 8](#8-automatic-updates).

Open `https://checklist.example.com`. You should be sent to the Authelia login page, then back to an empty checklist
app.

### 4. Bring over your Android checklists

Only for a phone whose app kept its own lists (versions before 2.0.0). Install the new release over the old app;
uninstalling it first would delete the lists.

1. In the Android app, before connecting: **Export checklists on this phone**, and save the file.
2. Enter `checklist.example.com`, and log in with **Remember me** ticked.
3. ⋮ → **Import**, choose the file, confirm **Replace**.

Import replaces everything on the server, so do it before you both start adding lists. If the server already has
lists you want to keep, don't import: it can't merge them.

### 5. On each phone

1. Open `https://checklist.example.com` in Safari (or Chrome on Android).
2. Log in with **Remember me** ticked, which keeps you logged in for 3 months.
3. Share → **Add to Home Screen**.
4. Open it from the Home Screen and log in once more. Home Screen apps on iOS keep their own cookies, separate from
   Safari.

## Updating

The image updates itself, server and web app together, so the web app never talks to an older server. Reload it
to see a new version. The Android app is updated by installing a new release; it needs the same major version as the
server ([Versions](../README.md#versions)). To update at once rather than within the hour: `sudo podman auto-update`.

When a change touches the files in `deploy/`, pull the checkout, repeat the `cp` or `install` commands for the
changed files and run `sudo systemctl daemon-reload` (and `sudo systemctl restart checklist` for
`checklist.container`, `sudo systemctl reload caddy` for the Caddy block).

## A bad update

An update that fails its health check is rolled back automatically. For one that serves but misbehaves, every
published image also has a `YYYYMMDD-commit` tag (listed on the package's GitHub page). Put that tag in place of
`main` on the `Image=` line of `/etc/containers/systemd/checklist.container`, then:

```sh
sudo systemctl daemon-reload && sudo systemctl restart checklist
```

It stays on that version until the line is set back to `main`.

If the bad version changed the database's layout (a new schema version), an older image may refuse to open it.
Then [restore](#restoring) the backup from before the update as well.

## Backups

`checklist-backup.timer` takes a consistent copy of the database each night, while the server runs, checks it and
keeps 30 days of copies in `/var/lib/checklist-backup/` (set `KEEP_DAYS` in the service to change that). They are on
the same disk as the database: copy them elsewhere for a disk failure. The app's ⋮ → **Export** also downloads
everything as a file that **Import** can restore.

To take one now: `sudo systemctl start checklist-backup && sudo ls -l /var/lib/checklist-backup/`.

### Restoring

```sh
sudo systemctl stop checklist
sudo ls -l /var/lib/checklist-backup/   # pick one
sudo mv /var/lib/checklist-data/checklist.sqlite /var/lib/checklist-data/checklist.sqlite.replaced
sudo rm -f /var/lib/checklist-data/checklist.sqlite-wal /var/lib/checklist-data/checklist.sqlite-shm
sudo install -m 600 -o 1910010001 -g 1910010001 \
  /var/lib/checklist-backup/checklist-YYYYMMDD-HHMMSS.sqlite /var/lib/checklist-data/checklist.sqlite
sudo systemctl start checklist
```

Remove `checklist.sqlite.replaced` once the app looks right.

## Local development

See the [root README](../README.md#local-development).

## Things to know

- Collapsing a group on the home screen collapses it for both of you: it's stored with the data like everything
  else.
- Emoji and symbols in titles use fonts served from `/fonts/` on your own server, so the app makes no requests to
  Google. Other scripts (e.g. Chinese, Japanese) show as empty boxes unless you add them to
  `tool/fetch_fallback_fonts.sh`. The build checks each font file against `tool/fallback_fonts.sha256`; after adding
  a family or upgrading Flutter, update that list as the top of the script describes.
- `/healthz` is for Podman's health check only. Caddy answers it with 404, so it is not reachable from outside.

## Troubleshooting

### The app shows nothing, or reloads once and stops

The server refused its calls. `sudo journalctl -u checklist -n 50 --no-pager` and the browser's network tab:

- `401`: the request reached the server without a login. Check that the checklist block has
  `import authelia @private` and that `/etc/caddy/authelia.caddy` is the gateway's current one (its `copy_headers`
  include `Remote-User`).
- `502`: the container isn't running (`systemctl status checklist`).

### The container doesn't start, or is unhealthy

```sh
systemctl status checklist --no-pager
sudo journalctl -u checklist -n 50 --no-pager
```

- **"unable to open database file" or "Permission denied":** the data folder or a file in it isn't owned by the
  container's user. `sudo ls -ln /var/lib/checklist-data/` must show 1910010001 for the folder and every file in it;
  fix with `sudo chown -R 1910010001:1910010001 /var/lib/checklist-data`. A `-wal` or `-shm` file owned by root
  comes from running `sqlite3` on it as root: use the `setpriv` form from step 3 of the move.
- **Still refused with the right owner:** SELinux. `sudo ausearch -m avc -ts recent` shows the denial; check that the
  unit's `Volume=` line ends in `:Z`.
- **"address already in use":** the old server still holds port 8090: `sudo systemctl disable --now
  checklist-server-restart.path checklist-server`.
- **Unhealthy after an update:** it was rolled back to the previous image. See [A bad update](#a-bad-update).

### The backup failed

`sudo journalctl -u checklist-backup -n 20 --no-pager`. "no database" means the server has not created it yet (or
the path changed); "Permission denied" means `/var/lib/checklist-backup` isn't owned by 1910010001.

### Login loop or 403 from Caddy

`journalctl -u authelia`. Check that the domain in the `access_control` rule matches the site exactly. More in the
[gateway README's troubleshooting](https://github.com/ananaso/home-server-gateway#troubleshooting).

### Locked out, or forgot a password

See the [gateway README, "Users and passwords"](https://github.com/ananaso/home-server-gateway#users-and-passwords).
The users file is `/etc/authelia-gateway/users.yml` (`/etc/authelia/users.yml` until Authelia has moved to its
container).
