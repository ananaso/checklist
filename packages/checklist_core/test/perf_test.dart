import 'package:checklist_core/checklist_core.dart';
import 'package:test/test.dart';

void main() {
  test('percentile uses nearest rank', () {
    final values = [for (var i = 1; i <= 100; i++) i.toDouble()];
    expect(percentile(values, 50), 50);
    expect(percentile(values, 95), 95);
    expect(percentile(values.reversed, 100), 100);
    expect(percentile(const [], 95), 0);
    expect(percentile(const [7], 1), 7);
  });

  RpcSample sample(String method, double total, {double? server}) => RpcSample(
    method: method,
    kind: 'call',
    startMs: 0,
    totalMs: total,
    serverMs: server,
    requestBytes: 10,
    responseBytes: 20,
    status: 200,
  );

  test('summarizes calls per method, with time spent outside the server', () {
    final perf = PerfRecorder();
    perf.addSample(sample('a', 100, server: 10));
    perf.addSample(sample('a', 300, server: 30));
    perf.addSample(sample('b', 50));
    final rpc = perf.toJson()['rpc'] as Map<String, Object?>;
    final a = rpc['a'] as Map<String, Object?>;
    expect(a['count'], 2);
    expect(a['max'], 300);
    expect(a['serverMeanMs'], 20);
    expect(a['overheadMeanMs'], 180);
    expect(a['bytesDown'], 40);
    expect((rpc['b'] as Map)['serverMeanMs'], isNull);
  });

  test('counts slow frames and keeps marks across a reset', () {
    final perf = PerfRecorder()
      ..mark('main')
      ..count('x')
      ..addFrame(2, 3, 5)
      ..addFrame(10, 30, 40)
      ..addFrame(5, 15, 20);
    var frames = perf.toJson()['frames'] as Map<String, Object?>;
    expect(frames['count'], 3);
    expect(frames['over16ms'], 2);
    expect(frames['over33ms'], 1);

    perf.reset();
    final json = perf.toJson();
    frames = json['frames'] as Map<String, Object?>;
    expect(frames['count'], 0);
    expect(json['counters'], isEmpty);
    expect((json['marks'] as Map).keys, ['main']);
  });

  test('mark records only the first time', () {
    var now = 1.0;
    final perf = PerfRecorder(now: () => now);
    perf.mark('firstData');
    now = 99;
    perf.mark('firstData');
    expect(perf.marks['firstData'], 1);
  });

  test('keeps only recent samples', () {
    final perf = PerfRecorder();
    for (var i = 0; i < 700; i++) {
      perf.addSample(sample('a', i.toDouble()));
    }
    expect(perf.toJson()['samples'] as List, hasLength(500));
  });
}
