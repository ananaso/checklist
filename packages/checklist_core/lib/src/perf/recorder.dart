/// Collects timings from [RemoteChecklistStore] and the app so slow spots can
/// be found and fixes measured. Pure Dart; the app adds frame timings and
/// browser startup data, and shows the result on its Performance screen.
library;

import 'dart:math';

import 'summary.dart';

/// One call to the server.
class RpcSample {
  RpcSample({
    required this.method,
    required this.kind,
    required this.startMs,
    required this.totalMs,
    required this.requestBytes,
    required this.responseBytes,
    required this.status,
    this.serverMs,
    this.cause,
  });

  final String method;

  /// `call` for a direct call, `fetch` for a watch refetching its data.
  final String kind;

  /// Why a fetch happened: `initial`, `change` or `refresh`.
  final String? cause;

  /// When the call started, in ms on the recorder's clock.
  final double startMs;

  /// Time from sending to having the whole response.
  final double totalMs;

  /// Time the server reports spending (its `Server-Timing` header), if sent.
  final double? serverMs;

  final int requestBytes;
  final int responseBytes;

  /// The HTTP status, or 0 if the server couldn't be reached.
  final int status;

  /// For fetches: whether the result differed from what was already shown.
  /// A `false` is a fetch that changed nothing.
  bool? changed;

  Map<String, Object?> toJson() => {
    'method': method,
    'kind': kind,
    if (cause != null) 'cause': cause,
    'startMs': _round(startMs),
    'totalMs': _round(totalMs),
    if (serverMs != null) 'serverMs': _round(serverMs!),
    'requestBytes': requestBytes,
    'responseBytes': responseBytes,
    'status': status,
    if (changed != null) 'changed': changed,
  };
}

double _round(double ms) => (ms * 10).roundToDouble() / 10;

/// Nearest-rank percentile of [values] (any order); 0 when empty.
double percentile(Iterable<double> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = values.toList()..sort();
  final rank = (p / 100 * sorted.length).ceil().clamp(1, sorted.length);
  return sorted[rank - 1];
}

Map<String, Object?> _distribution(List<double> values) => {
  'count': values.length,
  'p50': _round(percentile(values, 50)),
  'p95': _round(percentile(values, 95)),
  'max': _round(values.isEmpty ? 0 : values.reduce(max)),
};

class PerfRecorder {
  /// [now] is the clock in ms; marks and call start times are relative to it.
  /// The web app passes the browser's `performance.now()`, which counts from
  /// the start of the page load.
  PerfRecorder({double Function()? now}) : _now = now ?? _stopwatchClock();

  static double Function() _stopwatchClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsedMicroseconds / 1000;
  }

  final double Function() _now;

  /// Totals to send to the server. [reset] leaves them alone.
  final summary = PerfSummary();

  /// The screen's refresh rate in Hz. A frame whose build or raster takes
  /// longer than one refresh is slow.
  double refreshRate = 60;

  /// Says whether this start was `cold` or `warm` (mostly from cache).
  String Function() startupKind = () => 'cold';

  var _startupSpoiled = false;
  var _suspended = false;
  var _resumedMs = -1.0;

  /// The app went out of sight. Timers and the network may stall, so whatever
  /// is being timed isn't worth keeping.
  void suspended() => _suspended = true;

  void resumed() {
    if (!_suspended) return;
    _suspended = false;
    _resumedMs = _now();
  }

  /// Whether the app was out of sight at any time since [startMs].
  bool interrupted(double startMs) => _suspended || _resumedMs >= startMs;

  /// Something the user had to do (log in, name a server) held up the start.
  void spoilStartup() => _startupSpoiled = true;

  /// Milliseconds on the recorder's clock.
  double now() => _now();

  static const _maxSamples = 500;
  static const _maxFrames = 3000;
  static const _maxEvents = 200;

  final Map<String, double> marks = {};
  final Map<String, int> counters = {};
  final List<RpcSample> _samples = [];
  final List<Map<String, Object?>> _events = [];
  final List<Map<String, Object?>> _settles = [];
  final List<double> _frameTotal = [];
  final List<double> _frameBuild = [];
  final List<double> _frameRaster = [];
  var _frames = 0;
  var _over16ms = 0;
  var _over33ms = 0;
  var _slowFrames = 0;

  /// Records when something happened, once (e.g. `firstData`).
  void mark(String name) {
    if (marks.containsKey(name)) return;
    final at = marks[name] = _now();
    if (name == 'firstData' && !_startupSpoiled && !interrupted(0)) {
      summary.add('startup.${startupKind()}', at);
    }
  }

  void count(String name, [int by = 1]) {
    counters[name] = (counters[name] ?? 0) + by;
    // Phones drop the socket of an app in the background; that isn't news.
    if (name == 'ws.disconnect' && !_suspended) {
      summary.count('disconnects', by);
    }
  }

  void addSample(RpcSample sample) {
    if (interrupted(sample.startMs)) return;
    _samples.add(sample);
    if (_samples.length > _maxSamples) _samples.removeAt(0);
    summary.count(sample.kind == 'fetch' ? 'fetches' : 'calls');
    if (sample.status == 0 || sample.status >= 500) {
      summary.count('failedCalls');
    } else if (sample.status == 200 && sample.cause == 'initial') {
      summary.add('open.${sample.method}', sample.totalMs, sample.serverMs);
    }
  }

  /// Notes whether a fetch found anything new.
  void fetched(RpcSample sample, {required bool changed}) {
    sample.changed = changed;
    if (!changed && !interrupted(sample.startMs)) {
      summary.count('wastedFetches');
    }
  }

  /// A timestamped note, e.g. a change notice arriving. Its epoch time lets a
  /// separate process line it up with its own clock.
  void event(String name, [Map<String, Object?> detail = const {}]) {
    _events.add({
      'name': name,
      'atMs': _round(_now()),
      'epochMs': DateTime.now().millisecondsSinceEpoch,
      ...detail,
    });
    if (_events.length > _maxEvents) _events.removeAt(0);
  }

  /// How long a change took to show on screen: [callMs] for the call itself
  /// and [totalMs] until the refetched data arrived. [serverMs] is what the
  /// server spent on both.
  void addSettle(
    String method,
    double callMs,
    double totalMs, {
    required double startMs,
    double? serverMs,
  }) {
    if (interrupted(startMs)) return;
    summary.add('action.$method', totalMs, serverMs);
    _settles.add({
      'method': method,
      'callMs': _round(callMs),
      'totalMs': _round(totalMs),
    });
    if (_settles.length > _maxSamples) _settles.removeAt(0);
  }

  /// One rendered frame; durations in ms.
  void addFrame(double buildMs, double rasterMs, double totalMs) {
    _frames++;
    if (totalMs > 16.7) _over16ms++;
    if (totalMs > 33.4) _over33ms++;
    final work = max(buildMs, rasterMs);
    summary.add('frames', work);
    if (work > 1000 / refreshRate) {
      _slowFrames++;
      summary.count('slowFrames');
    }
    for (final (list, value) in [
      (_frameTotal, totalMs),
      (_frameBuild, buildMs),
      (_frameRaster, rasterMs),
    ]) {
      list.add(value);
      if (list.length > _maxFrames) list.removeAt(0);
    }
  }

  /// Forgets samples, frames and events (not startup marks), to measure one
  /// action from a clean slate.
  void reset() {
    counters.clear();
    _samples.clear();
    _events.clear();
    _settles.clear();
    _frameTotal.clear();
    _frameBuild.clear();
    _frameRaster.clear();
    _frames = 0;
    _over16ms = 0;
    _over33ms = 0;
    _slowFrames = 0;
  }

  /// Everything collected, JSON-encodable. [extra] is merged in (the app adds
  /// browser information).
  Map<String, Object?> toJson([Map<String, Object?> extra = const {}]) {
    final byMethod = <String, List<RpcSample>>{};
    for (final sample in _samples) {
      byMethod.putIfAbsent(sample.method, () => []).add(sample);
    }
    final fetches = _samples.where((s) => s.kind == 'fetch').toList();
    return {
      'nowMs': _round(_now()),
      'marks': {for (final e in marks.entries) e.key: _round(e.value)},
      'counters': Map.of(counters),
      'rpc': {
        for (final entry in byMethod.entries)
          entry.key: {
            ..._distribution([for (final s in entry.value) s.totalMs]),
            ..._serverSplit(entry.value),
            'bytesDown': entry.value.fold(0, (a, s) => a + s.responseBytes),
          },
      },
      'fetches': {
        'count': fetches.length,
        'unchanged': fetches.where((s) => s.changed == false).length,
        'bytesDown': fetches.fold(0, (a, s) => a + s.responseBytes),
      },
      'settle': {
        ..._distribution([for (final s in _settles) s['totalMs'] as double]),
        'recent': _settles.reversed.take(20).toList().reversed.toList(),
      },
      'frames': {
        'count': _frames,
        'over16ms': _over16ms,
        'over33ms': _over33ms,
        'slow': _slowFrames,
        'refreshRate': _round(refreshRate),
        'total': _distribution(_frameTotal),
        'build': _distribution(_frameBuild),
        'raster': _distribution(_frameRaster),
      },
      'events': List.of(_events),
      'samples': [for (final s in _samples) s.toJson()],
      ...extra,
    };
  }

  /// The mean time in the server and, in `overheadMeanMs`, outside it
  /// (network, Caddy, the login check); null if the server never said.
  static Map<String, Object?> _serverSplit(List<RpcSample> samples) {
    final timed = samples.where((s) => s.serverMs != null).toList();
    double? mean(double Function(RpcSample s) of) => timed.isEmpty
        ? null
        : _round(timed.fold(0.0, (a, s) => a + of(s)) / timed.length);
    return {
      'serverMeanMs': mean((s) => s.serverMs!),
      'overheadMeanMs': mean((s) => s.totalMs - s.serverMs!),
    };
  }
}
