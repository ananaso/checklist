# 0005 Web app: WebAssembly for Chromium browsers

**Status.** Accepted.

**Decision.** The image builds the web app with `--wasm`. Chromium browsers run the WebAssembly build; Safari, every
iOS browser and Firefox keep running the JavaScript build, as Flutter does by default. The server sends
`Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp` with the web app's files,
so that the WebAssembly build can draw on a second thread.

**Why.** In `tool/perf/bench.js` (headless Chromium, 4g, 4x slower CPU, medians of three runs), against the
JavaScript build it replaces: 15% less to download on a first visit, the first data on screen 27% sooner (46% sooner
on a reload), a tap showing in 171 ms instead of 413 ms, and the median frame while scrolling taking 21 ms instead of
63 ms. Without the two headers the download is the same but a tap took 284 ms. The image grows by 2.5 MB.

**Rejected.**

- **Opting WebKit in (`wasmAllowList`).** Flutter leaves it off by default, and nothing here can run Safari on an
  iPhone to show that it works or is faster. Measure it on an iPhone before turning it on.
- **Keeping only JavaScript.** Simpler, but slower wherever the WebAssembly build runs.

**Consequences.** There are two builds of the app to break: the benchmark and the tests in CI only cover what headless
Chromium loads (WebAssembly) and the Dart VM, not the JavaScript build iPhones get. Because of the headers, the web
app can't load files from another origin unless that origin allows it.
