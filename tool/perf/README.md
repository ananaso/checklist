# Measuring performance

Three tools, from "what does a real phone see" to "did my change help":

| Tool | Answers | Where |
| --- | --- | --- |
| **Performance screen** | What is slow for real, on a real phone, over the real network and login? | In the app: ⋮ → **Performance…** |
| **Server timing** | How much of each call is the server, and how much is everything else? | Built in; shown on the screen, and `journalctl -u checklist-server` |
| **`bench.js`** | Did a change make things faster or slower? Repeatable, on one machine. | `node tool/perf/bench.js` |

## 1. On a phone (the real numbers)

1. Open the app, ⋮ → **Performance…** → **Reset**.
2. Do the thing that feels slow (open a list, tick some items, scroll).
3. Back on the Performance screen, tap the refresh icon.
4. Either read it off the screen, or **Copy** it and paste it to whoever is
   helping, or **Send to server**; it lands in the server log:
   `journalctl -u checklist-server | grep perf-report`.

For the **page load** figures, reload the app first and *don't* press Reset:
Reset clears calls and frames but keeps the startup timings.

How to read it:

- **LOADING**: milliseconds since the page started. `first data shown` is
  when the lists appeared. `downloaded` vs `unpacked` shows whether Caddy
  compressed the files (a big gap = yes; equal = it isn't).
- **ACTIONS**: from tapping to the change being on screen. The first number
  is the call itself; the second includes fetching the new data back.
- **SERVER CALLS**: per call type, `server` is time spent in the server and
  `outside` is everything else (network, Caddy, the login check). If
  `outside` dwarfs `server`, the server isn't the problem.
- **refetches … found nothing new**: fetches the screen didn't need.
- **DRAWING**: per-frame cost. Over 16ms is a dropped frame at 60fps;
  `build` is the app's own work, `raster` is drawing.

`window.checklistPerf()` in a browser console returns the same report as
JSON, and `window.checklistPerfReset()` clears it. On a Mac, Safari can
inspect an iPhone (Develop menu) to run these on the phone itself.

## 2. The benchmark (did it help?)

```sh
flutter build web --release --no-web-resources-cdn
node tool/perf/bench.js --label baseline
# change something, rebuild
node tool/perf/bench.js --label after --compare build/perf/baseline.json
```

Needs `node`, the `playwright` package (`NODE_PATH=$(npm root -g)` if it is
installed globally) and the Dart SDK. It starts the real server on a fresh
database holding 31 lists (one with 300 items), loads the app in headless
Chromium behind a throttled phone-like network (`--profile wifi|4g|3g|none`)
and a slowed CPU (`--cpu 4`), and measures:

- **loads**: cold (nothing cached) and warm (reload) page loads
- **tap**: ticking items, tap to on-screen, and how many calls and
  refetches each tap causes
- **scroll**: frame times while scrolling the 300-item list
- **remoteChange**: how long until a change made by someone else shows

Results go to `build/perf/<label>.json`. Compare runs from the same machine
only, and run the baseline again if the machine is busy: numbers move 10-20%
between runs. What it can't tell you: Safari behaviour (it's Chromium), real
GPU drawing speed (headless Chromium draws in software, so the `scroll`
numbers are only good for before/after), or the cost of the login check
(there's no Authelia locally). The phone report covers those.
