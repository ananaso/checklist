# One image: the compiled server, which also serves the Flutter web build. Built natively on each architecture
# (CI uses an arm64 runner), since Dart doesn't cross-compile a server with native libraries.

# The web app. Flutter is cloned at a release tag, not downloaded as a tarball: Google publishes Linux tarballs
# for x64 only, while a clone works on arm64 too (the first `flutter` run fetches the Dart SDK for the host).
# The Dart image is only a base here (Debian with git, curl and unzip, for every architecture); Flutter brings its
# own Dart, which the Dart image's tag should match (both stages use the same tag).
FROM docker.io/library/dart:3.14.4 AS web
# Keep the two in step with releases_linux.json (https://docs.flutter.dev/install/archive). 3.50.4 bundles
# Dart 3.14.4. Dependabot bumps the Dart image tags but not these: update them by hand in the same pull request,
# to the Flutter release that bundles the new Dart (and the font hashes, see tool/fetch_fallback_fonts.sh).
ARG FLUTTER_VERSION=3.50.4
ARG FLUTTER_COMMIT=fd84ba6db81a704a5cc59ea539c3ecc244c930b3
# a tag can be moved; the commit from the release list can't
RUN git clone --quiet --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git /opt/flutter \
 && test "$(git -C /opt/flutter rev-parse HEAD)" = "$FLUTTER_COMMIT"
ENV PATH=/opt/flutter/bin:$PATH
RUN flutter --disable-analytics && flutter precache --web
WORKDIR /src
# The fallback fonts depend only on the Flutter version, so they are fetched before the sources are copied in
COPY tool/fetch_fallback_fonts.sh tool/fallback_fonts.sha256 tool/
RUN tool/fetch_fallback_fonts.sh /fonts
COPY pubspec.yaml pubspec.lock ./
COPY packages/checklist_core/pubspec.yaml packages/checklist_core/
RUN flutter pub get --enforce-lockfile
COPY analysis_options.yaml ./
COPY lib/ lib/
COPY web/ web/
COPY packages/ packages/
# --wasm also builds the JavaScript version, which browsers without WebAssembly support get, and so does Safari (see
# docs/decisions/0005-web-wasm.md)
RUN flutter build web --release --wasm --no-web-resources-cdn && cp -r /fonts build/web/fonts

# The server, compiled ahead of time. The bundle holds bin/server and lib/ with the SQLite library that the
# sqlite3 package's build hook downloads (and checks against a SHA-256 that the locked package version carries).
FROM docker.io/library/dart:3.14.4 AS server
WORKDIR /src/server
COPY packages/checklist_core/pubspec.yaml /src/packages/checklist_core/
COPY server/pubspec.yaml server/pubspec.lock ./
RUN dart pub get --enforce-lockfile
COPY packages/ /src/packages/
COPY server/ ./
RUN dart build cli --target bin/server.dart --output /out

# Analysis, formatting and tests, with the SDKs and packages the image is built from. Not part of the image (which
# is the last stage); CI runs them first with `docker build --target check --output type=cacheonly .`.
FROM web AS check
COPY server/ server/
COPY test/ test/
RUN cd packages/checklist_core && dart pub get --enforce-lockfile
RUN cd server && dart pub get --enforce-lockfile
RUN flutter analyze --fatal-infos \
 && dart format --output=none --set-exit-if-changed lib test packages server \
 && flutter test \
 && cd packages/checklist_core && dart test \
 && cd ../../server && dart test

# glibc, not Alpine: that SQLite library links against glibc. Nothing else is installed: the server makes no
# outbound connections, so it needs no CA certificates.
FROM docker.io/library/debian:trixie-slim
LABEL org.opencontainers.image.source=https://github.com/ananaso/checklist \
      org.opencontainers.image.title=checklist \
      org.opencontainers.image.description="Checklist server and web app"
COPY --from=server /out/bundle/ /app/
COPY --from=web /src/build/web/ /app/web/
# The database lives here, on a volume. Owned by the user below so that a new volume starts out writable.
RUN install -d -o 10001 -g 10001 -m 0700 /var/lib/checklist
ARG VERSION=dev
LABEL org.opencontainers.image.version=$VERSION
# Stamped on the timings the apps send, to tell which build made them slower.
ENV CHECKLIST_BUILD=$VERSION
USER 10001:10001
EXPOSE 8080
# No HEALTHCHECK: Podman drops it from OCI images; the Quadlet runs `/app/bin/server healthcheck` (HealthCmd=)
ENTRYPOINT ["/app/bin/server"]
CMD ["--listen", "0.0.0.0:8080", "--database", "/var/lib/checklist/checklist.sqlite", "--web-root", "/app/web", \
     "--perf-database", "/var/lib/checklist/perf.sqlite"]
