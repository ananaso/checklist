import 'dart:async';
import 'dart:io';

import 'package:checklist/server/server_address.dart';
import 'package:checklist/server/session.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('only https server addresses are accepted', () {
    expect(
      parseServerAddress(' checklist.example.com '),
      Uri.parse('https://checklist.example.com/'),
    );
    expect(
      parseServerAddress('https://example.com:8443/checklist?x=1'),
      Uri.parse('https://example.com:8443/checklist/'),
    );
    expect(parseServerAddress('http://checklist.example.com'), isNull);
    expect(parseServerAddress(''), isNull);
  });

  test('calls and live updates carry the login cookie', () async {
    // The test binding fakes HTTP; this test talks to a real local server.
    HttpOverrides.global = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('us.adavidson.checklist/cookies'),
      (call) async => 'authelia_session=a=b',
    );

    final cookies = <String, String?>{};
    final socketOpened = Completer<void>();
    var status = HttpStatus.ok;
    final server = await HttpServer.bind('localhost', 0);
    server.listen((request) async {
      cookies[request.uri.path] = request.headers.value('cookie');
      if (request.uri.path == '/api/events') {
        await WebSocketTransformer.upgrade(request);
        if (!socketOpened.isCompleted) socketOpened.complete();
        return;
      }
      request.response
        ..statusCode = status
        ..write('{"result": []}');
      await request.response.close();
    });

    final session = Session(Uri.parse('http://localhost:${server.port}/'));
    await session.load();
    var loginAsked = false;
    final perf = PerfRecorder();
    final store = session.open(
      onUnauthorized: () => loginAsked = true,
      perf: perf,
    );
    addTearDown(() async {
      await store.close();
      await server.close(force: true);
    });

    expect(await store.watchChecklists().first, isEmpty);
    expect(perf.toJson()['rpc'], contains('checklists'));
    await socketOpened.future.timeout(const Duration(seconds: 5));
    expect(cookies['/api/rpc'], 'authelia_session=a=b');
    expect(cookies['/api/events'], 'authelia_session=a=b');
    expect(loginAsked, isFalse);

    status = HttpStatus.unauthorized;
    await expectLater(
      store.serverVersion(),
      throwsA(isA<RemoteStoreException>()),
    );
    expect(loginAsked, isTrue);
  });
}
