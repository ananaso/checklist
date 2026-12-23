# 0003 Performance timings are kept by the app itself

**Status.** Accepted.

**Decision.** The apps time themselves and send summaries to the checklist server, which keeps them for 90 days in a
second SQLite file, compares each device with its own past, and shows what got slower in the app.

**Why.** Real use is what matters, and it was only measured when someone remembered to. Keeping it in the app needs
nothing new to run, and nothing on the server changes: the file is on the volume the database already has.

**Rejected.**

- **Prometheus and Grafana.** Better charts and alerting, but two more services to run and a way through the isolated
  network ([0001](0001-isolated-container-network.md)), for one household's app.
- **JSON lines in the server log.** Little code, but no history to compare with, and nothing says when to look.
- **Failing CI on the benchmark.** It runs a browser that isn't the one people use, without the login, on a shared
  runner. It reports, and marks a pull request neutral when calls or download sizes grow; it blocks nothing.
- **Push notifications.** The server makes no outbound connections, and a dot in the app is enough.

**What is not collected.** No user names, list or item titles or ids, addresses or browser names. A device is a random
number made on first use. Summaries are histograms of timings per kind of action, with the app's version, the server's
build, the platform and the screen's refresh rate.

**Consequences.** `perf.sqlite` is not backed up: losing it only loses history. A slowdown can only be seen once a
device has about two weeks of use. The thresholds (`server/lib/perf_analysis.dart`) are first guesses.
