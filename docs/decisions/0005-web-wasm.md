# 0005 Web app: WebAssembly for Chromium browsers and Firefox

**Status.** Accepted.

**Decision.** The image builds the web app with `--wasm`. Chromium browsers and Firefox 147 or newer run the
WebAssembly build; Safari, every iOS browser and older Firefox run the JavaScript build. Flutter leaves Firefox on
JavaScript by default; `web/flutter_bootstrap.js` opts it in, because Firefox on Android is what the app is used in
most. The server sends
`Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp` with the web app's files,
so that the WebAssembly build can draw on a second thread.

**Why.** In `tool/perf/bench.js` (headless Chromium, 4g, 4x slower CPU, medians of three runs), against the
JavaScript build it replaces: 15% less to download on a first visit, the first data on screen 27% sooner (46% sooner
on a reload), a tap showing in 171 ms instead of 413 ms, and the median frame while scrolling taking 21 ms instead of
63 ms. Without the two headers the download is the same but a tap took 284 ms. The image grows by 2.5 MB.

Firefox was compared separately: desktop Firefox 162 with an Android user agent, software drawing, a throttled network
but no slowed CPU. With Wasm the first load took 3.7 s instead of 4.4 s, a reload 0.67 s instead of 0.86 s, the
download was 3.3 MB instead of 3.9 MB, and a tap took the same time. It has not been measured on a phone.

**Rejected.**

- **Opting WebKit in (`wasmAllowList`).** Flutter leaves it off by default, and nothing here can run Safari on an
  iPhone to show that it works or is faster. Measure it on an iPhone before turning it on.
- **Keeping only JavaScript.** Simpler, but slower wherever the WebAssembly build runs.

**Consequences.** There are two builds of the app to break: the benchmark and the tests in CI only cover what headless
Chromium loads (WebAssembly) and the Dart VM, not Firefox and not the JavaScript build iPhones get. If Firefox
misbehaves, remove `gecko` from `wasmAllowList`. Because of the headers, the web
app can't load files from another origin unless that origin allows it.
