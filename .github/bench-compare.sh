#!/usr/bin/env bash
# Runs tool/perf/bench.js against two images on this machine, one after the other, and appends the second's figures,
# compared with the first's, to a Markdown file. The counts and sizes that got worse are listed in
# build/perf/regressions.txt. CI runs it on pull requests; it also works locally:
#
#   .github/bench-compare.sh ghcr.io/ananaso/checklist:main checklist build/perf/summary.md
set -euo pipefail

usage="usage: $0 <baseline image> <image> <markdown file>"
baseline="${1:?$usage}"
image="${2:?$usage}"
out="${3:?$usage}"
bench="$(dirname "$0")/../tool/perf/bench.js"
results="$(dirname "$0")/../build/perf"
name=checklist-bench
url=http://127.0.0.1:8722

cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

run() { # <image> <label> [bench.js options]
  cleanup
  # no login and a throwaway database; the host's network, since --no-auth only listens on loopback
  docker run -d --name "$name" --network host --tmpfs /tmp "$1" --listen "${url#http://}" \
    --database /tmp/checklist.sqlite --web-root /app/web --no-auth >/dev/null
  for _ in $(seq 30); do
    curl -sf "$url/healthz" >/dev/null && break
    sleep 1
  done
  node "$bench" --url "$url" --label "$2" "${@:3}"
}

run "$baseline" published
run "$image" change --compare "$results/published.json" --markdown "$out" --regressions "$results/regressions.txt"
