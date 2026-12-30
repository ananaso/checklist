# Measuring performance

The apps time themselves as they're used and send the server a summary, so
there's nothing to set up or remember. Look in this order:

1. **The dot** on the home screen's ⋮ button: something has got slower.
2. ⋮ → **Performance**: what it was, and **Trends** for everything else.
3. **This session**, further down the same screen: the details, right now.
4. **`bench.js`**: did a change make things faster or slower, on one machine?

## What gets measured

| Timing | From → to |
| --- | --- |
| Starting up | page or app start → the lists show. Skipped if you had to log in. |
| Actions (ticking, saving, …) | tap → the server's copy of the change is back (a tick shows before that) |
| Loading a screen | asking for its data → having it |
| Slow frames | share of frames that took longer than one refresh of the screen |

Each is split, where it can be, into time in the server and outside it
(network, Caddy, the login check). Time while the app was out of sight isn't
counted. Summaries go up every few minutes and when you leave the app.

## Slowdowns

Each device is compared with itself: the last 7 days against the 28 days of use
before them, so a break from the app doesn't lose what was normal. A
timing is flagged when its 75th percentile is at least 30% and 50 ms worse
(slow frames: the share doubled and passed 5%), given enough samples on at
least three days. It stays flagged against the old normal until it recovers.
If the new speed is fine (a list simply got long), tap **Got it**: that becomes
the normal, and the dot returns only if it gets slower again.

So a new phone, or a new server, needs a couple of weeks of use before it can
be judged, and one used on fewer than three days a week isn't judged at all. The numbers are first guesses; they're in
`server/lib/perf_analysis.dart`.

The history is `perf.sqlite` beside the database (`--perf-database`), kept 90
days and not backed up, so after about three months without use it starts
over.

## This session

What this app has measured since it started, or since **Reset**. To look into
one thing: Reset, do it, then refresh. **Copy** puts the whole report on the
clipboard, to paste to whoever is helping.

- **LOADING**: milliseconds since the page started. `downloaded` vs `unpacked`
  shows whether the files were compressed. Reset keeps these.
- **ACTIONS**: the first number is the call itself, the second includes
  fetching the new data back.
- **SERVER CALLS**: `server` is time spent in the server and `outside` is
  everything else. If `outside` dwarfs `server`, the server isn't the problem.
- **refetches … found nothing new**: fetches the screen didn't need.
- **DRAWING**: `build` is the app's own work, `raster` is drawing.

In a browser console, `window.checklistPerf()` returns the same as JSON and
`window.checklistPerfReset()` clears it.

## The benchmark

A rough guide while working on a change, or on a pull request: CI runs it
against the published image and the new one and puts both in the job summary.
It never fails the run. The pull request also gets a **performance** check,
which turns grey (neutral, blocking nothing) if a count of calls or a download
size is over 5% worse, or the benchmark didn't run. Times don't affect it.

```sh
flutter build web --release --wasm --no-web-resources-cdn
(cd tool/perf && npm ci && npx playwright install chromium)
node tool/perf/bench.js --label baseline
# change something, rebuild
node tool/perf/bench.js --label after --compare build/perf/baseline.json
```

It starts the real server on a fresh database holding 31 lists (one with 300
items), loads the app in headless Chromium behind a throttled phone-like
network (`--profile wifi|4g|3g|none`) and a slowed CPU (`--cpu 4`), and
measures page loads, tapping, scrolling and how soon someone else's change
shows. Results go to `build/perf/<label>.json`.

Compare runs from the same machine only. It can't tell you about Safari, real
GPU drawing speed (headless Chromium draws in software) or the cost of the
login check; the figures from real use cover those.
