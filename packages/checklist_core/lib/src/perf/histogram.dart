import 'dart:math';

/// Counts timings in buckets that grow by the same ratio, eight per doubling,
/// so any value is known to within about 5% from a few dozen numbers.
///
/// Unlike percentiles, histograms can be added together: across sessions,
/// days and devices.
class Histogram {
  Histogram();

  /// Reads [toJson]'s output, throwing a [FormatException] on anything else.
  factory Histogram.fromJson(Object? json) {
    if (json is! Map) throw const FormatException('Not a histogram');
    final histogram = Histogram();
    for (final MapEntry(:key, :value) in json.entries) {
      final bucket = key is String ? int.tryParse(key) : null;
      if (bucket == null ||
          bucket < 0 ||
          bucket > _maxBucket ||
          value is! int ||
          value < 1) {
        throw const FormatException('Not a histogram');
      }
      histogram._buckets[bucket] = value;
    }
    return histogram;
  }

  static const _perDoubling = 8;

  /// Everything from about 17 minutes up shares the last bucket.
  static const _maxBucket = 20 * _perDoubling;

  final _buckets = <int, int>{};

  int get count => _buckets.values.fold(0, (a, b) => a + b);

  bool get isEmpty => _buckets.isEmpty;

  /// Adds a timing; anything under 1 ms counts as 1 ms.
  void add(double ms) {
    final bucket = ms <= 1
        ? 0
        : min((log(ms) / ln2 * _perDoubling).floor(), _maxBucket);
    _buckets[bucket] = (_buckets[bucket] ?? 0) + 1;
  }

  void merge(Histogram other) {
    for (final MapEntry(:key, :value) in other._buckets.entries) {
      _buckets[key] = (_buckets[key] ?? 0) + value;
    }
  }

  /// The nearest-rank percentile, as the middle of its bucket; 0 when empty.
  double percentile(double p) {
    if (_buckets.isEmpty) return 0;
    final total = count;
    final rank = (p / 100 * total).ceil().clamp(1, total);
    var seen = 0;
    for (final bucket in _buckets.keys.toList()..sort()) {
      seen += _buckets[bucket]!;
      if (seen >= rank) {
        return pow(2, (bucket + 0.5) / _perDoubling).toDouble();
      }
    }
    throw StateError('unreachable');
  }

  Map<String, int> toJson() => {
    for (final MapEntry(:key, :value) in _buckets.entries) '$key': value,
  };
}
