import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_core/protocol.dart';
import 'package:test/test.dart';

void main() {
  group('histogram', () {
    test('knows percentiles to within 5%', () {
      final histogram = Histogram();
      for (var i = 1; i <= 1000; i++) {
        histogram.add(i.toDouble());
      }
      expect(histogram.count, 1000);
      expect(histogram.percentile(50), closeTo(500, 25));
      expect(histogram.percentile(75), closeTo(750, 38));
      expect(histogram.percentile(95), closeTo(950, 48));
    });

    test('adds up, and survives JSON', () {
      final a = Histogram()..add(10);
      final b = Histogram()
        ..add(1000)
        ..add(1000);
      a.merge(Histogram.fromJson(b.toJson()));
      expect(a.count, 3);
      expect(a.percentile(50), closeTo(1000, 50));
    });

    test('rejects other JSON', () {
      for (final bad in [
        [1],
        {'x': 1},
        {'-1': 1},
        {'100000': 1},
        {'1': 0},
        {'1': 'two'},
      ]) {
        expect(() => Histogram.fromJson(bad), throwsFormatException);
      }
    });
  });

  var now = 0.0;
  late PerfRecorder perf;
  setUp(() {
    now = 0;
    perf = PerfRecorder(now: () => now);
  });

  Map<String, Object?> metrics() =>
      (perf.summary.take()?['metrics'] as Map<String, Object?>?) ?? const {};
  int settles() => (perf.toJson()['settle'] as Map)['count'] as int;

  group('tap to screen', () {
    late SettleTracker tracker;
    final watch = Object();
    setUp(() {
      tracker = SettleTracker(perf)..watching(watch, 'checkedItemIds');
    });

    void tap(double start, double end) =>
        tracker.changed('setItemChecked', startMs: start, endMs: end);

    void fetched(double start, double end, {required bool isNew}) {
      now = end;
      tracker.fetched(watch, startMs: start, isNew: isNew);
    }

    test('quick taps are each timed', () {
      tap(0, 100);
      tap(50, 150);
      fetched(100, 200, isNew: true);
      expect(settles(), 2);
    });

    test('a change seen before the tap is someone else\'s', () {
      tap(100, 200);
      fetched(90, 150, isNew: true);
      expect(settles(), 0);
      fetched(200, 300, isNew: true);
      expect(settles(), 1);
    });

    test('a fetch during the call can show the change', () {
      tap(0, 100);
      fetched(60, 90, isNew: true);
      expect(settles(), 1);
    });

    test('gives up when a fetch after the call finds nothing new', () {
      tap(0, 100);
      fetched(100, 200, isNew: false);
      fetched(300, 400, isNew: true);
      expect(settles(), 0);
    });

    test('ignores screens the change can\'t alter', () {
      final other = Object();
      tracker.watching(other, 'groups');
      tap(0, 100);
      now = 200;
      tracker.fetched(other, startMs: 100, isNew: true);
      expect(settles(), 0);
    });

    test('every change says what it affects', () {
      expect(changeAffects.keys, containsAll(mutatingMethods));
    });
  });

  group('time out of sight', () {
    RpcSample sample(double start) => RpcSample(
      method: 'checklists',
      kind: 'fetch',
      cause: 'initial',
      startMs: start,
      totalMs: 5000,
      requestBytes: 1,
      responseBytes: 1,
      status: 200,
    );

    test('is not measured', () {
      perf.addSample(sample(0));
      expect(metrics().keys, ['open.checklists']);
      now = 10;
      perf.suspended();
      perf.addSample(sample(5));
      now = 5000;
      perf.resumed();
      perf.addSample(sample(5));
      perf.addSettle('setItemChecked', 1, 5000, startMs: 5);
      expect(metrics(), isEmpty);
      now = 6000;
      perf.addSample(sample(5500));
      expect(metrics().keys, ['open.checklists']);
    });

    test('spoils the startup time', () {
      perf
        ..suspended()
        ..resumed()
        ..mark('firstData');
      expect(metrics(), isEmpty);
    });
  });

  test('startup is timed unless the user had to act', () {
    now = 700;
    perf.mark('firstData');
    expect(metrics().keys, ['startup.cold']);

    final other = PerfRecorder(now: () => 700)
      ..spoilStartup()
      ..mark('firstData');
    expect(other.summary.take(), isNull);
  });

  test('a slow frame takes longer than one refresh', () {
    perf.addFrame(10, 2, 14);
    perf.refreshRate = 120;
    perf.addFrame(10, 2, 14);
    perf.addFrame(2, 2, 20);
    final frames = perf.toJson()['frames'] as Map;
    expect(frames['slow'], 1);
    expect(frames['over16ms'], 1);
    final batch = perf.summary.take()!;
    expect((batch['counters'] as Map)['slowFrames'], 1);
    expect(((batch['metrics'] as Map)['frames'] as Map)['n'], 3);
  });

  test('reset leaves what is waiting to be sent', () {
    perf
      ..addFrame(1, 1, 2)
      ..reset();
    expect(metrics().keys, ['frames']);
    expect(perf.summary.take(), isNull);
  });
}
