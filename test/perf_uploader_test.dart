import 'dart:convert';

import 'package:checklist/perf/uploader.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late PerfRecorder recorder;
  late List<Map<String, dynamic>> sent;
  late int status;

  setUp(() {
    recorder = PerfRecorder();
    sent = [];
    status = 204;
  });

  PerfUploader uploader({bool Function(String)? beacon}) => PerfUploader(
    recorder: recorder,
    deviceId: () async => 'device',
    beacon: beacon,
    send: (json) async {
      sent.add(jsonDecode(json) as Map<String, dynamic>);
      if (status == 0) throw Exception('offline');
      return status;
    },
  );

  test('sends what was measured, once, with no names', () async {
    final perf = uploader();
    await perf.prepare();
    await perf.flush();
    expect(sent, isEmpty);

    recorder.addFrame(1, 1, 2);
    await perf.flush();
    await perf.flush();
    expect(sent.single.keys, {
      'batchId',
      'deviceId',
      'platform',
      'version',
      'refreshRate',
      'metrics',
      'counters',
    });
  });

  test('tries again with the same batch id', () async {
    final perf = uploader();
    await perf.prepare();
    recorder.addFrame(1, 1, 2);
    status = 0;
    await perf.flush();
    status = 503;
    await perf.flush();
    status = 204;
    await perf.flush();
    await perf.flush();
    expect(sent, hasLength(3));
    expect({for (final batch in sent) batch['batchId']}, hasLength(1));
  });

  test('stops when the server keeps no timings', () async {
    final perf = uploader();
    await perf.prepare();
    status = 404;
    recorder.addFrame(1, 1, 2);
    await perf.flush();
    recorder.addFrame(1, 1, 2);
    await perf.flush();
    expect(sent, hasLength(1));
  });

  test('uses a beacon when leaving', () async {
    final beaconed = <String>[];
    final perf = uploader(
      beacon: (json) {
        beaconed.add(json);
        return true;
      },
    );
    await perf.prepare();
    recorder.addFrame(1, 1, 2);
    await perf.flush(leaving: true);
    expect(beaconed, hasLength(1));
    expect(sent, isEmpty);
  });
}
