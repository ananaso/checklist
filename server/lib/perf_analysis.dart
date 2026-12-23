/// Decides, from the timings devices have sent, what has got slower. Pure: the
/// database is `perf_store.dart`'s business.
library;

import 'package:checklist_core/checklist_core.dart';

/// The numbers the rules turn on. These are first guesses, to tune once there
/// are a few weeks of real data.
abstract final class Rules {
  /// What "now" means, and how many days before it count as normal. These are
  /// days the app was used, however long ago, so that a break from it doesn't
  /// leave nothing to compare with.
  static const recent = Duration(days: 7);
  static const baselineDays = 28;

  /// A timing is slower when its 75th percentile is this much worse, in both
  /// ratio and milliseconds.
  static const percentile = 75.0;
  static const ratio = 1.3;
  static const minMs = 50.0;

  /// Frames are worse when the share of slow ones grows this much and passes
  /// this level.
  static const shareRatio = 2.0;
  static const minShare = 0.05;

  /// A slowdown is over once within this ratio of what was normal.
  static const recoveredRatio = 1.15;

  /// The fewest samples, now and before, worth judging, over at least this
  /// many days each.
  static const minRecent = 30;
  static const minBaseline = 50;
  static const minStartupRecent = 10;
  static const minStartupBaseline = 15;
  static const minDays = 3;

  /// The fewest samples that can date a slowdown to one version.
  static const minForVersion = 5;
}

/// One metric of one batch: what one device measured over a few minutes.
class Observation {
  Observation({
    required this.device,
    required this.platform,
    required this.metric,
    required this.at,
    required this.version,
    required this.serverBuild,
    required this.count,
    required this.total,
    Histogram? server,
    Histogram? network,
    this.slow = 0,
  }) : server = server ?? Histogram(),
       network = network ?? Histogram();

  final String device;
  final String platform;

  /// For frames, includes the refresh rate (`frames@120`), since only frames
  /// at the same rate compare.
  final String metric;

  final DateTime at;

  /// The app's version and the server's build.
  final String version;
  final String serverBuild;

  final int count;
  final Histogram total;
  final Histogram server;
  final Histogram network;

  /// For frames, how many were slow.
  final int slow;
}

bool isFrames(String metric) => metric.startsWith('frames');

int _day(Observation o) =>
    o.at.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

/// What was normal before [end]: everything from the last [Rules.baselineDays]
/// days with any of [observations].
List<Observation> baselineOf(Iterable<Observation> observations, DateTime end) {
  final earlier = observations.where((o) => o.at.isBefore(end)).toList();
  final days = earlier.map(_day).toSet().toList()..sort();
  if (days.length <= Rules.baselineDays) return earlier;
  final first = days[days.length - Rules.baselineDays];
  return earlier.where((o) => _day(o) >= first).toList();
}

/// Observations added together.
class Totals {
  Totals(Iterable<Observation> observations) {
    for (final o in observations) {
      count += o.count;
      slow += o.slow;
      total.merge(o.total);
      server.merge(o.server);
      network.merge(o.network);
      days.add(_day(o));
    }
  }

  var count = 0;
  var slow = 0;
  final total = Histogram();
  final server = Histogram();
  final network = Histogram();
  final days = <int>{};

  /// What gets compared: the share of slow frames, or else a percentile in ms.
  double value(String metric) => isFrames(metric)
      ? (count == 0 ? 0 : slow / count)
      : total.percentile(Rules.percentile);
}

bool isSlower(String metric, double now, double before) => isFrames(metric)
    ? now > Rules.minShare && now >= before * Rules.shareRatio
    : now >= before * Rules.ratio && now - before >= Rules.minMs;

bool hasRecovered(String metric, double now, double before) =>
    now <= before * Rules.recoveredRatio ||
    (isFrames(metric) && now <= Rules.minShare);

/// A speed the user accepted as normal ("Got it"), and when.
class Accepted {
  const Accepted(this.value, this.at);

  final double value;
  final DateTime at;
}

class Slowdown {
  Slowdown({
    this.id,
    required this.device,
    required this.platform,
    required this.metric,
    required this.opened,
    required this.baseline,
    required this.current,
    required this.version,
    required this.serverBuild,
    this.cause,
  });

  /// Null until stored.
  final int? id;

  final String device;
  final String platform;
  final String metric;
  final DateTime opened;

  /// What was normal when it opened, which it's judged against until over.
  final double baseline;
  double current;

  /// Where it first appeared.
  final String version;
  final String serverBuild;

  /// `server` or `network`, whichever grew more, if known.
  final String? cause;
}

/// What [analyze] found.
class Findings {
  final opened = <Slowdown>[];

  /// Still open, with [Slowdown.current] brought up to date.
  final ongoing = <Slowdown>[];
  final closed = <Slowdown>[];
}

/// Compares each device with itself: the last [Rules.recent] against the
/// [Rules.baselineDays] days of use before it. [open] are the slowdowns found earlier and
/// still going, and [accepted] is keyed by device and metric.
Findings analyze(
  Iterable<Observation> observations, {
  required DateTime now,
  List<Slowdown> open = const [],
  Map<(String, String), Accepted> accepted = const {},
}) {
  final series = <(String, String), List<Observation>>{};
  for (final o in observations) {
    series.putIfAbsent((o.device, o.metric), () => []).add(o);
  }
  final stillOpen = {for (final s in open) (s.device, s.metric): s};
  final recentFrom = now.subtract(Rules.recent);
  final findings = Findings();

  for (final key in {...series.keys, ...stillOpen.keys}) {
    final (_, metric) = key;
    final all = (series[key] ?? [])..sort((a, b) => a.at.compareTo(b.at));
    final startup = metric.startsWith('startup');
    final minRecent = startup ? Rules.minStartupRecent : Rules.minRecent;
    final minBaseline = startup ? Rules.minStartupBaseline : Rules.minBaseline;
    final recent = Totals(all.where((o) => !o.at.isBefore(recentFrom)));

    if (stillOpen[key] case final slowdown?) {
      if (all.isEmpty) {
        // Unused for so long that its timings are gone.
        findings.closed.add(slowdown);
        continue;
      }
      if (recent.count >= minRecent) slowdown.current = recent.value(metric);
      (recent.count >= minRecent &&
                  hasRecovered(metric, slowdown.current, slowdown.baseline)
              ? findings.closed
              : findings.ongoing)
          .add(slowdown);
      continue;
    }

    if (recent.count < minRecent || recent.days.length < Rules.minDays) {
      continue;
    }
    final acceptance = accepted[key];
    final normal = baselineOf(
      all.where((o) => acceptance == null || o.at.isAfter(acceptance.at)),
      recentFrom,
    );
    final earlier = Totals(normal);
    final double before;
    if (earlier.count >= minBaseline && earlier.days.length >= Rules.minDays) {
      before = earlier.value(metric);
    } else if (acceptance != null) {
      before = acceptance.value;
    } else {
      continue;
    }
    final current = recent.value(metric);
    if (!isSlower(metric, current, before)) continue;

    // Not from further back than what it's compared with.
    final from = normal.isEmpty ? recentFrom : normal.first.at;
    final (version, serverBuild) = _firstSlowVersion(
      metric,
      all.where((o) => !o.at.isBefore(from)).toList(),
      before,
    );
    findings.opened.add(
      Slowdown(
        device: all.last.device,
        platform: all.last.platform,
        metric: metric,
        opened: now,
        baseline: before,
        current: current,
        version: version,
        serverBuild: serverBuild,
        cause: _cause(recent, earlier),
      ),
    );
  }
  return findings;
}

(String, String) _firstSlowVersion(
  String metric,
  List<Observation> all,
  double before,
) {
  // In order of first use.
  final byVersion = <(String, String), List<Observation>>{};
  for (final o in all) {
    byVersion.putIfAbsent((o.version, o.serverBuild), () => []).add(o);
  }
  for (final MapEntry(:key, :value) in byVersion.entries) {
    final totals = Totals(value);
    if (totals.count >= Rules.minForVersion &&
        isSlower(metric, totals.value(metric), before)) {
      return key;
    }
  }
  return (all.last.version, all.last.serverBuild);
}

String? _cause(Totals now, Totals before) {
  if (now.server.isEmpty || before.server.isEmpty) return null;
  double growth(Histogram Function(Totals t) of) =>
      of(now).percentile(Rules.percentile) -
      of(before).percentile(Rules.percentile);
  return growth((t) => t.server) >= growth((t) => t.network)
      ? 'server'
      : 'network';
}
