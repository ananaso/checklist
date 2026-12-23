/// What the server has worked out from everyone's timings.
library;

import 'package:flutter/foundation.dart';

/// Something that has got slower.
class SlowdownInfo {
  SlowdownInfo.fromJson(Map<String, Object?> json)
    : id = json['id'] as int,
      platform = json['platform'] as String,
      device = json['device'] as String,
      metric = json['metric'] as String,
      baseline = (json['baseline'] as num).toDouble(),
      current = (json['current'] as num).toDouble(),
      version = json['version'] as String,
      serverBuild = json['serverBuild'] as String,
      cause = json['cause'] as String?;

  final int id;
  final String platform;
  final String device;
  final String metric;

  /// Milliseconds, or for frames the share that are slow.
  final double baseline;
  final double current;

  final String version;
  final String serverBuild;
  final String? cause;
}

/// One metric on one platform, over time. Values are milliseconds, or for
/// frames the share that are slow.
class TrendInfo {
  TrendInfo.fromJson(Map<String, Object?> json)
    : platform = json['platform'] as String,
      metric = json['metric'] as String,
      recent = _figures(json['recent']),
      before = _figures(json['before']),
      weeks = [
        for (final week in json['weeks'] as List) (week as num?)?.toDouble(),
      ];

  static Map<String, num> _figures(Object? json) =>
      (json as Map<String, Object?>).cast<String, num>();

  final String platform;
  final String metric;

  /// `n`, and `p50`, `p75`, `p95` or `share`.
  final Map<String, num> recent;
  final Map<String, num> before;

  /// Oldest first; null for a week with nothing.
  final List<double?> weeks;
}

/// The server's latest trends and slowdowns, shared by the home screen's dot
/// and the Performance screen.
class PerfHistory extends ChangeNotifier {
  PerfHistory({
    required this.load,
    required this.accept,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  static const _staleAfter = Duration(hours: 1);

  /// Fetches the server's report; null if it keeps none.
  final Future<Map<String, Object?>?> Function() load;

  /// Tells the server a slowdown is the new normal.
  final Future<void> Function(int id) accept;

  final DateTime Function() _now;
  DateTime? _loaded;
  var _disposed = false;

  List<SlowdownInfo> slowdowns = const [];
  List<TrendInfo> trends = const [];

  /// Why the last [refresh] failed, if it did.
  Object? error;

  /// Asks the server again, unless that was done lately and not [force]d.
  Future<void> refresh({bool force = false}) async {
    final loaded = _loaded;
    if (!force && loaded != null && _now().difference(loaded) < _staleAfter) {
      return;
    }
    _loaded = _now();
    try {
      final report = await load();
      slowdowns = [
        for (final s in report?['slowdowns'] as List? ?? const [])
          SlowdownInfo.fromJson(s as Map<String, Object?>),
      ];
      trends = [
        for (final t in report?['trends'] as List? ?? const [])
          TrendInfo.fromJson(t as Map<String, Object?>),
      ];
      error = null;
    } catch (failure) {
      // Keep showing what there was, and try again next time.
      error = failure;
      _loaded = null;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> acknowledge(int id) async {
    await accept(id);
    await refresh(force: true);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
