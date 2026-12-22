# checklist

Create checklists to help you remember things you need to do, repeatedly

## Layout

- `lib/`: the Flutter app (Android and web).
- `packages/checklist_core/`: the data model shared by the app and the
  server: the Drift database, the `ChecklistStore` interface the app's
  screens use, and the client for the server.
- `server/`: the checklist server the web app talks to. It also serves the
  web app's files (`--web-root`).
- `Containerfile`: one image holding the compiled server and the Flutter web
  build, published to `ghcr.io/ananaso/checklist` by the `image` workflow.
- `deploy/`: hosting on the home server (the Podman Quadlet unit, nightly
  backup, Caddy site block); see [deploy/README.md](deploy/README.md). The
  Authelia login comes from
  [home-server-gateway](https://github.com/ananaso/home-server-gateway).
  Merging to `main` deploys: the server pulls the new image by itself.

On Android the app keeps its data on the phone (`flutter run`,
`flutter build apk`). On the web it calls the server, so everyone logged in
shares the same checklists, live.

## Local development

Run the server with the web build and no login, on your own machine:

```sh
flutter build web --no-web-resources-cdn && tool/fetch_fallback_fonts.sh build/web/fonts
cd server && dart run bin/server.dart --database /tmp/checklist.sqlite \
  --web-root ../build/web --no-auth
# open http://127.0.0.1:8090
```

Tests: `dart test` in `packages/checklist_core` and in `server`. CI runs those,
`flutter analyze` and `dart format` in the `check` stage of the Containerfile,
with the SDK versions the image pins: `podman build --target check -f
Containerfile .` runs them the same way.

To try the image the server runs (Podman or Docker; it builds the web app and
the server itself, so it needs neither Flutter nor Dart installed):

```sh
podman build -t checklist -f Containerfile .
podman run --rm --read-only --cap-drop=all --tmpfs /tmp \
  -p 127.0.0.1:8090:8080 -v checklist-dev:/var/lib/checklist checklist
curl -i http://127.0.0.1:8090/healthz                     # 200 ok
curl -i -X POST --data '{}' http://127.0.0.1:8090/api/rpc  # 401: no login
curl -i -X POST -H 'Remote-User: dev' --data '{}' \
  http://127.0.0.1:8090/api/rpc                            # 400 "Expected {method, args}": logged in
```

The image requires a login (the `Remote-User` header Caddy adds), so a
browser pointed at it gets 401s from the API; use the `dart run` command above
to click around. `.github/smoke-test.sh checklist` runs CI's checks of a built
image (with Docker).

## Android releases

Run the `android release` workflow on `main` (Actions > android release > Run
workflow). It builds the release APK, signs it and publishes it as a GitHub
release; open that release on the phone to download and install it. The build
number is the workflow's run number, so each release installs over the last.
The repository is public, so the APKs are too.

It needs four Actions secrets (Settings > Secrets and variables > Actions):

| Secret | Value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | the keystore file, from `base64 -w0 release.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | `storePassword` in `android/key.properties` |
| `ANDROID_KEY_ALIAS` | `keyAlias` in `android/key.properties` |
| `ANDROID_KEY_PASSWORD` | `keyPassword` in `android/key.properties` |

Use the keystore that signed the app already on the phone, and keep a backup of
it: Android refuses an update signed with another key, and uninstalling the app
to get past that deletes its checklists. The run's summary shows the
certificate the APK was signed with.
