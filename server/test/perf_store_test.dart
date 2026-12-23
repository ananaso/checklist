import 'dart:convert';
import 'dart:io';

import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_server/checklist_server.dart';
import 'package:checklist_server/perf_store.dart';
import 'package:drift/native.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

Map<String, Object?> batch(
  String id, {
  double ms = 200,
  int count = 10,
  String metric = 'action.setItemChecked',
}) {
  final histogram = Histogram();
  for (var i = 0; i < count; i++) {
    histogram.add(ms);
  }
  return {
    'batchId': id,
    'deviceId': 'phone123',
    'platform': 'android',
    'version': '2.1.0',
    'refreshRate': 120,
    'metrics': {
      metric: {'n': count, 'total': histogram.toJson()},
    },
    'counters': {'calls': 1},
  };
}

void main() {
  late DateTime now;
  late PerfStore perf;
  late ChecklistServer server;
  late AppDatabase db;

  setUp(() async {
    now = DateTime.utc(2026, 1, 1);
    db = AppDatabase(NativeDatabase.memory());
    perf = await PerfStore.open(NativeDatabase.memory(), clock: () => now);
    server = ChecklistServer(db, perf: perf);
  });

  tearDown(() async {
    await perf.close();
    await db.close();
  });

  Future<Response> send(
    String method,
    String path, {
    Object? body,
    String? user = 'you',
    ChecklistServer? to,
  }) async => (to ?? server).handler(
    Request(
      method,
      Uri.parse('http://localhost/$path'),
      headers: {
        'remote-user': ?user,
        if (body != null) 'content-type': 'application/json',
      },
      body: body == null ? null : jsonEncode(body),
    ),
  );

  Future<Map<String, dynamic>> report() async =>
      jsonDecode(await (await send('GET', 'api/perf')).readAsString())
          as Map<String, dynamic>;

  test('stores a batch once and reports its trend', () async {
    for (var i = 0; i < 2; i++) {
      expect(
        (await send('POST', 'api/perf', body: batch('a'))).statusCode,
        204,
      );
    }
    final trend = (await report())['trends'].single as Map;
    expect(trend['platform'], 'android');
    expect(trend['recent']['n'], 10);
    expect(trend['recent']['p75'], closeTo(200, 15));
    expect((trend['weeks'] as List).last, closeTo(200, 15));
  });

  test('refuses what it shouldn\'t store', () async {
    for (final bad in <Object>[
      [1],
      {...batch('a'), 'platform': 'toaster'},
      {...batch('a'), 'deviceId': 'x' * 100},
      {
        ...batch('a'),
        'counters': {'calls': 'many'},
      },
      batch('a', metric: 'action.drop table'),
      {
        ...batch('a'),
        'metrics': {
          'frames': {'n': 1, 'total': 'x'},
        },
      },
    ]) {
      expect((await send('POST', 'api/perf', body: bad)).statusCode, 400);
    }
    expect(
      (await send('POST', 'api/perf', body: {'x': 'y' * 70000})).statusCode,
      413,
    );
    expect(
      (await send('POST', 'api/perf', body: batch('a'), user: null)).statusCode,
      401,
    );
    expect((await send('GET', 'api/perf', user: null)).statusCode, 401);
    expect((await report())['trends'], isEmpty);
  });

  test('finds a slowdown, and "Got it" clears it', () async {
    Future<void> week(int days, double ms) async {
      for (var day = 0; day < days; day++) {
        now = now.add(const Duration(days: 1));
        await perf.add(
          PerfBatch.fromJson(batch('${now.millisecondsSinceEpoch}', ms: ms)),
        );
      }
    }

    await week(10, 200);
    await week(7, 600);
    final slowdown = (await report())['slowdowns'].single as Map;
    expect(slowdown['metric'], 'action.setItemChecked');
    expect(slowdown['device'], 'phon');
    // Asking again doesn't open a second one.
    expect((await report())['slowdowns'], hasLength(1));

    final id = slowdown['id'] as int;
    expect(
      (await send('POST', 'api/perf/ack', body: {'id': id})).statusCode,
      204,
    );
    expect((await report())['slowdowns'], isEmpty);
    expect(
      (await send('POST', 'api/perf/ack', body: {'id': id})).statusCode,
      404,
    );
  });

  test('deletes old timings', () async {
    await perf.add(PerfBatch.fromJson(batch('a')));
    now = now.add(perfRetention + const Duration(days: 1));
    await perf.prune();
    expect((await report())['trends'], isEmpty);
  });

  test('a file that is no database leaves the server running', () async {
    final dir = Directory.systemTemp.createTempSync('perf');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/perf.sqlite')
      ..writeAsStringSync('not a database ' * 100);
    final broken = await PerfStore.openFile(file.path);
    expect(broken, isNull);
    final without = ChecklistServer(db, perf: broken);
    expect((await send('GET', 'healthz', to: without)).statusCode, 200);
    expect((await send('GET', 'api/perf', to: without)).statusCode, 404);
  });

  test('keeps timings in a file', () async {
    final dir = Directory.systemTemp.createTempSync('perf');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/perf.sqlite';
    var file = (await PerfStore.openFile(path))!;
    await file.add(PerfBatch.fromJson(batch('a')));
    await file.close();
    file = (await PerfStore.openFile(path))!;
    expect((await file.report())['trends'], hasLength(1));
    await file.close();
  });
}
