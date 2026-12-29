#!/usr/bin/env bash
# Starts the image locked down the way the server's Quadlet runs it, with a new volume for the database, and checks
# what it serves: the web app, the health endpoint, the API with and without the login proxy's Remote-User header,
# and that a checklist outlives a restart. CI runs it on each build; it also works locally:
#
#   .github/smoke-test.sh ghcr.io/ananaso/checklist:main
set -euo pipefail

image="${1:?usage: $0 <image>}"
name=checklist-smoke
base=http://127.0.0.1:8721
# a font the web build must carry (from the committed list)
font="$(awk '!/^#/ { print $2; exit }' "$(dirname "$0")/../tool/fallback_fonts.sha256")"

cleanup() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm "$name" >/dev/null 2>&1 || true
}
fail() {
  echo "FAIL: $*" >&2
  docker logs "$name" >&2 || true
  exit 1
}
check() { # <what> <expected> <actual>
  if [[ "$3" == "$2" ]]; then echo "ok: $1 ($3)"; else fail "$1: expected '$2', got '$3'"; fi
}
status() { # <path> [curl options]
  curl -s -o /dev/null -w '%{http_code}' "${@:2}" "$base$1"
}
header() { # <name> <path>: one response header's value
  curl -s -D - -o /dev/null "$base$2" | tr -d '\r' | awk -v name="$1" 'tolower($1) == tolower(name) ":" { print $2 }'
}
rpc() { # <method> <args as JSON> [curl options]: prints the HTTP status, then the body
  curl -s -w '\n%{http_code}' -X POST -H 'content-type: application/json' \
    -d "{\"method\": \"$1\", \"args\": $2}" "${@:3}" "$base/api/rpc"
}
start() {
  docker start "$name" >/dev/null
  # the image has no curl or wget; the server checks itself, as the Quadlet's HealthCmd does
  for _ in $(seq 30); do
    docker exec "$name" /app/bin/server healthcheck 2>/dev/null && return 0
    sleep 1
  done
  fail "the health check did not pass within 30 seconds"
}
titles() { # the titles of the smoke user's checklists, comma-separated
  local out
  out="$(rpc checklists '{}' -H 'Remote-User: smoke')"
  [[ "${out##*$'\n'}" == 200 ]] || fail "checklists: HTTP ${out##*$'\n'}: ${out%$'\n'*}"
  jq -r '[.result[].title] | join(",")' <<<"${out%$'\n'*}"
}

cleanup
trap cleanup EXIT
# a new named volume starts out as a copy of the image's /var/lib/checklist, owned by the server's user
docker volume create "$name" >/dev/null
docker create --name "$name" --read-only --tmpfs /tmp --cap-drop=all --security-opt no-new-privileges \
  --volume "$name:/var/lib/checklist" -p 127.0.0.1:8721:8080 "$image" >/dev/null
start

check "/ status" 200 "$(status /)"
check "/ type" text/html "$(curl -s -o /dev/null -w '%{content_type}' "$base/" | cut -d';' -f1)"
check "/ cache-control" no-cache "$(header cache-control /)"
check "/main.dart.js status" 200 "$(status /main.dart.js)"
check "/main.dart.wasm status" 200 "$(status /main.dart.wasm)"
check "/ cross-origin-opener-policy" same-origin "$(header cross-origin-opener-policy /)"
check "/ cross-origin-embedder-policy" require-corp "$(header cross-origin-embedder-policy /)"
check "fallback font status" 200 "$(status "/fonts/$font")"
check "/healthz" "ok 200" "$(curl -s -w ' %{http_code}' "$base/healthz")"
check "/no-such-page status" 404 "$(status /no-such-page)"
check "/api/no-such-call status" 404 "$(status /api/no-such-call -H 'Remote-User: smoke')"

out="$(rpc checklists '{}')"
check "API without Remote-User" 401 "${out##*$'\n'}"
out="$(rpc checklists '{}' -H 'Remote-User: smoke' -H 'Origin: https://other.example')"
check "API from another site" 403 "${out##*$'\n'}"
out="$(rpc createChecklist '{"title": "Smoke"}' -H 'Remote-User: smoke')"
check "createChecklist status" 200 "${out##*$'\n'}"
check "createChecklist title" Smoke "$(jq -r .result.title <<<"${out%$'\n'*}")"
check "checklists" Smoke "$(titles)"
# the image keeps timings, in a second database on the volume
check "/api/perf status" 200 "$(status /api/perf -H 'Remote-User: smoke')"

# SIGTERM stops it cleanly, and the checklist is still there afterwards
docker stop "$name" >/dev/null
check "exit code after docker stop" 0 "$(docker inspect -f '{{.State.ExitCode}}' "$name")"
start
check "checklists after a restart" Smoke "$(titles)"
echo "smoke test passed"
