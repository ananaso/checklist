import 'histogram.dart';

/// One kind of timing, e.g. `action.setItemChecked`: how long it took in all,
/// and how that splits between the server and everything else.
class Metric {
  final total = Histogram();
  final server = Histogram();
  final network = Histogram();
  var count = 0;

  /// Adds one timing. [serverMs] is null when the server didn't say.
  void add(double totalMs, [double? serverMs]) {
    count++;
    total.add(totalMs);
    if (serverMs != null) {
      server.add(serverMs);
      network.add(totalMs - serverMs);
    }
  }

  Map<String, Object?> toJson() => {
    'n': count,
    'total': total.toJson(),
    if (!server.isEmpty) 'server': server.toJson(),
    if (!network.isEmpty) 'network': network.toJson(),
  };
}

/// What gets sent to the server: compact totals since the last [take], with
/// nothing that names a user, a list or an item.
///
/// The metrics are `startup.cold` and `startup.warm` (page or app start until
/// the lists show), `action.<method>` (tap until the change shows),
/// `open.<method>` (a screen's first fetch of its data) and `frames` (each
/// frame's build or raster time, whichever was longer).
class PerfSummary {
  final _metrics = <String, Metric>{};
  final _counters = <String, int>{};

  void add(String name, double totalMs, [double? serverMs]) =>
      (_metrics[name] ??= Metric()).add(totalMs, serverMs);

  void count(String name, [int by = 1]) =>
      _counters[name] = (_counters[name] ?? 0) + by;

  bool get isEmpty => _metrics.isEmpty && _counters.isEmpty;

  /// Everything since the last call, or null if there's nothing.
  Map<String, Object?>? take() {
    if (isEmpty) return null;
    final batch = <String, Object?>{
      'metrics': {
        for (final MapEntry(:key, :value) in _metrics.entries)
          key: value.toJson(),
      },
      'counters': Map.of(_counters),
    };
    _metrics.clear();
    _counters.clear();
    return batch;
  }
}
