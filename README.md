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

The web and Android apps both call the server, so everyone logged in shares the
same checklists, live. Neither works offline yet
([decision 0002](docs/decisions/0002-android-online-only.md)).

⋮ → **Color** picks the app's color, for that browser or phone. Android 12 and
later follow the wallpaper unless another color is chosen; the web and older
phones start out teal.

On first start the Android app asks for the server's address (`https` only),
then **Log in** opens the server's login page in a browser tab. The app stays
logged in as long as it is used at least once every 3 months
([decision 0004](docs/decisions/0004-android-oauth-login.md)). ⋮ → **Log
out** ends that login; the screen it returns to also has **Change server**. The server needs version 2.2 or later, and
Authelia set up for the app by
[home-server-gateway](https://github.com/ananaso/home-server-gateway). Build the app locally in debug mode
(`flutter run`, `flutter build apk --debug`): a debug build installs alongside
the release app. Release APKs come from [CI](#android-releases).

## Versions

The app and server share one `major.minor.patch` version: `version` in
`pubspec.yaml`, mirrored in
`packages/checklist_core/lib/src/version.dart` (a test checks they match).

- **Major:** a breaking change to the API between app and server, or to the
  stored data. The Android app refuses a server with another major version.
- **Minor:** a new feature.
- **Patch:** a fix.

The server updates itself but the phone's app doesn't, so after a major change
install the new release on the phone.

## Local development

Run the server with the web build and no login, on your own machine:

```sh
flutter build web --no-web-resources-cdn && tool/fetch_fallback_fonts.sh build/web/fonts
cd server && dart run bin/server.dart --database /tmp/checklist.sqlite \
  --web-root ../build/web --no-auth --perf-database /tmp/perf.sqlite
# open http://127.0.0.1:8090
```

Performance: the apps time themselves and the server says what got slower; see
[tool/perf/README.md](tool/perf/README.md).

Tests: `dart test` in `packages/checklist_core` and in `server`, and
`flutter test` for the app. CI runs those,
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

### Setup

In Settings > Environments, create an environment named `android-release`.
Under "Deployment branches and tags", choose "Selected branches and tags" and
add only `main`. Then add these to that environment. Do not store them as
repository secrets, which a workflow on any branch can read.

| Name | Kind | Value |
| --- | --- | --- |
| `ANDROID_KEYSTORE_BASE64` | secret | the keystore file, from `base64 -w0 release.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | secret | the keystore's password |
| `ANDROID_KEY_ALIAS` | secret | the key's alias |
| `ANDROID_KEY_PASSWORD` | secret | the key's password |
| `ANDROID_CERT_SHA256` | variable | the certificate's `SHA256` line from `keytool -list -v -keystore release.jks` |

Use the keystore that signed the app already on the phone, and keep a backup of
it: Android refuses an update signed with another key until the old app is
uninstalled. The workflow publishes nothing unless
the APK is signed with the `ANDROID_CERT_SHA256` certificate.
