# Plan: container-based deploy for checklist (and a shared Authelia repo)

Goal: apply what adavidson.us and cycling-training now do (build an image in CI, publish to GHCR, the server's
Podman auto-update pulls it, health check rolls back a bad update) to the checklist app, and stop Authelia being
owned by one app while two apps depend on it.

Branch for all repos: `claude/tender-pascal-x27zeq`. Do not open PRs unless asked. Keep real domains, usernames
and addresses out of the repos (the existing READMEs use `example.com`; keep doing that).

## Reference implementations (read these first)

- `adavidson.us`: `.github/workflows/image.yml`, `Containerfile`, `deploy/adavidson-site.container`,
  `deploy/README.md`, `.github/dependabot.yml`
- `cycling-training`: `Containerfile`, `deploy/cycling-dashboard.container` (a stateful container with a data
  volume and UID map), `deploy/cycling-backup*`, `deploy/Caddyfile.snippet`, `deploy/troubleshooting/`
- `checklist` today: `deploy/deploy.sh`, `deploy/systemd/*`, `deploy/caddy/checklist.caddy`,
  `deploy/authelia/*`, `deploy/README.md`

## Decisions already made

1. One image holds the compiled server **and** the Flutter web build. `ChecklistServer` already serves
   `--web-root`, so Caddy only proxies to one container and `/srv/checklist/web` goes away.
2. Runtime image is glibc-based (`debian:*-slim`), not Alpine: Drift's `sqlite3` package downloads a prebuilt
   library that is expected to need glibc. *Unverified; confirm in the first build.*
3. CI builds natively on `ubuntu-24.04-arm`, which removes the "Dart can't cross-compile this server" reason for
   building on the server. The Dart SDK on the server and `deploy.sh` are no longer needed.
4. The Android app is out of scope (local-only data, manual `flutter build apk`).
5. Authelia moves to its own repo (see Workstream E). Recommended and agreed in principle; the user has not yet
   asked for the repo to be created.

## Status (2026-12-21)

- **A. Containerfile:** done, 4cf27a6 (built and run locally on x86_64; arm64 is first built by CI).
- **B. Server changes:** done, 1988372 (health endpoint, `healthcheck` command, `no-cache` for the web files).
- **C. CI and dependency updates:** done, pending the first CI run on arm64: `.github/workflows/image.yml` (checks
  in the Containerfile's `check` stage, smoke test in `.github/smoke-test.sh`, publish), `.github/dependabot.yml`,
  and SHA-256 hashes for the fallback fonts (`tool/fallback_fonts.sha256`). Checks, build and smoke test pass
  locally on x86_64.
- **D. Server-side deploy files and docs:** done, 7a3f669 (Quadlet, backup timer, Caddy block, README with the
  move and rollback); the Authelia files were removed and the README pointed at the gateway in a later commit. The
  move on the server is pending: the user runs it, once the image is published.
- **E. Shared gateway repo:** built in `ananaso/home-server-gateway` (f38b221, d930104), and the app repos now
  point to it. Pending: the user moves Authelia to its container on the server (gateway README, "Moving from the
  systemd service"), after checklist's own move works.

## Workstreams

A and B can start now; C needs A; D needs A and B; E is independent. Each should be a separate commit (or PR).

### A. Containerfile (checklist repo)

- Build stage: Flutter SDK (pin a version; match what the dev machine uses, see `pubspec.yaml` SDK constraints),
  `flutter build web --release --no-web-resources-cdn`, `tool/fetch_fallback_fonts.sh build/web/fonts`
  (needs network at build time; check where it downloads from and whether to pin/verify hashes).
- Server: `dart pub get --enforce-lockfile` then `dart build cli` in `server/` (path dependency on
  `packages/checklist_core`, so copy `packages/` and `server/` only).
- Runtime stage: slim glibc base, compiled bundle plus the web build, `USER 10001:10001`,
  `ARG VERSION`, `LABEL org.opencontainers.image.source`, `EXPOSE 8080`, listen on `0.0.0.0:8080` in the
  container (Quadlet publishes it on loopback only).
- Add `.containerignore` / `.dockerignore` (`.dart_tool`, `build`, `android`, etc).
- Database path comes from a volume at e.g. `/var/lib/checklist`.

### B. Server changes (checklist repo, `server/`)

- A **health check** that works in a slim image with no curl/wget: a `healthcheck` subcommand/flag on the server
  binary (as cycling-training has `python -m cycling_training healthcheck`) that GETs a cheap unauthenticated
  endpoint. Note `requireUser` rejects requests without `Remote-User`; the health endpoint must be exempt or the
  check must carry the header, and must not be reachable through Caddy's public routes.
- Cache headers for the web files: Caddy used to add `Cache-Control: no-cache` for Flutter's unhashed file names.
  Add it in the server's static handler (and confirm the existing gzip handler is enough, or add precompressed
  files).
- Graceful shutdown already exists (SIGTERM); keep it, since SQLite is in WAL mode.
- Add tests next to the existing ones (`dart test` in `server/`).

### C. CI and dependency updates (checklist repo)

- `.github/workflows/image.yml` modelled on adavidson.us: PR builds, push to `main` publishes, weekly rebuild,
  `concurrency` per ref, least-privilege `permissions`, actions pinned by SHA.
- Checks first, in the build stage: `dart test` (checklist_core and server), `flutter analyze` / `dart analyze`,
  `dart format --set-exit-if-changed`.
- Smoke test the running container the way adavidson.us does: read-only, `--cap-drop=all`, `--tmpfs /tmp`,
  a writable volume for the database; check `/`, the API with a `Remote-User` header, a 401 without it, a 404.
- Publish `:main` last and a pinned `YYYYMMDD-sha` tag first.
- `.github/dependabot.yml`: `pub` (root, `packages/checklist_core`, `server`), `github-actions`, `docker`.
- Make the GHCR package public after the first publish (README step, as in adavidson.us).

### D. Server-side deploy files and docs (checklist repo)

- `deploy/checklist.container` (Quadlet): `Image=ghcr.io/ananaso/checklist:main`, `AutoUpdate=registry`,
  `PublishPort=127.0.0.1:8090:8080`, data volume, `UserNS`/`UIDMap` as in cycling-dashboard.container,
  `DropCapability=all`, `NoNewPrivileges`, `ReadOnly`, small `Tmpfs=/tmp`, `PidsLimit`, `MemoryMax`,
  `HealthCmd` + `Notify=healthy` + `HealthOnFailure=kill`.
- Backup: a timer + service doing `sqlite3 .backup`, modelled on `cycling-backup.*`, replacing the README's manual
  command.
- `deploy/caddy/checklist.caddy`: keep `forward_auth`, the public-paths matcher (manifest, favicon, icons), and
  `/api/*` WebSocket support, but proxy everything to the single container. Drop the static `root`/`file_server`.
- **Data migration** (the risky bit): the current service uses `DynamicUser=yes`, so data is under
  `/var/lib/private/checklist`. Write explicit steps to copy it (after a `.backup`) to the new volume with correct
  ownership for the container's user, and to roll back.
- Rewrite `deploy/README.md` in the style of `adavidson.us/deploy/README.md`: one-time move to the image, automatic
  updates, a bad update (pin tag), troubleshooting. Remove `deploy/deploy.sh`, `deploy/systemd/checklist-server*`
  and the Dart SDK / rsync / SELinux-label steps. Update the root `README.md` layout section and local dev notes.

### E. Shared Authelia repo (new repo, name: `home-server-gateway`, chosen because it holds Authelia and the shared Caddy snippets, not only auth)

Why: Authelia is shared infrastructure for checklist and cycling-training (and could front the website's other
pages later). Today its config sits in the checklist repo, and cycling-training's README says to hand-edit
`access_control.rules`. Separate repo means one place to change a rule, one place for the Authelia image update
policy, and neither app repo owns something it doesn't control.

Contents:
- `authelia.container` (Quadlet) using the official image (`ghcr.io/authelia/authelia`, a pinned major tag, fully
  qualified so `AutoUpdate=registry` works), loopback-only `127.0.0.1:9091`, read-only, dropped capabilities, a
  data volume for its SQLite (`/var/lib/authelia`), health check (Authelia's own `healthcheck` command), and
  Podman **secrets** in place of `LoadCredential` for `jwt_secret`, `session_secret`, `storage_key`.
- `configuration.yml` with one `access_control` rule per app domain (the cycling-training rule is user-specific:
  `subject: user:...`, with two-factor; checklist is `one_factor`), `users.yml.example`.
- Shared Caddy bits: the global `trusted_proxies` / `client_ip_headers` block now in
  `cycling-training/deploy/Caddyfile.snippet`, and the `forward_auth` snippet apps reuse (a Caddy `(authelia)`
  snippet is a good fit).
- Shared prerequisites documented once: `containers` lines in `/etc/subuid` and `/etc/subgid`,
  `podman-auto-update.timer` hourly.
- README: first-time setup, adding an app (rule + Caddy snippet), password reset/lockout, rebuild from backup,
  and a back-up for `/var/lib/authelia` and the secrets.
- Afterwards, in the app repos: replace the Authelia steps in `checklist/deploy/README.md` and
  `cycling-training/deploy/README.md` (step 6) with a link to the new repo and the one rule each app needs.
- **Migration:** existing Authelia runs as a systemd service with `DynamicUser`; its state is
  `/var/lib/private/authelia`. Plan the cut-over so logins keep working (copy state and keep the same
  `storage_key`, or accept everyone logging in again), and keep the old unit until the container is verified.

Needs from the user: create the repo (the agent should use `offer_new_repository` once asked), and say whether the
repo should be public (config holds no secrets; password hashes and secrets stay on the server).

## Open questions / things to verify early

- Does the `sqlite3` native library load on `debian-slim` arm64 inside the built bundle? (First build tells us.)
- Flutter version to pin in the Containerfile and CI.
- Fonts script network dependency at image-build time.
- Whether the health endpoint can be exempt from `requireUser` safely.
- Cannot build or run anything in this sandbox (no Flutter, Dart or Podman): CI is the only real test, so expect
  iteration on the first workflow run.
- Order of cut-over on the server: image and Quadlet for checklist first (keeping Authelia as-is), then move
  Authelia last.
