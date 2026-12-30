// What the container image relies on: the health check, and serving the web
// app's files the way Caddy used to.
import 'dart:convert';
import 'dart:io';

import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_server/checklist_server.dart';
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  late Directory webRoot;
  late HttpServer http_;
  late Uri base;
  var healthy = true;

  setUp(() async {
    healthy = true;
    db = AppDatabase(NativeDatabase.memory());
    webRoot = await Directory.systemTemp.createTemp('checklist_web');
    // Long enough to be worth compressing.
    final script = 'console.log("hello");\n' * 200;
    await File(
      '${webRoot.path}/index.html',
    ).writeAsString('<!DOCTYPE html><title>Checklist</title>${' ' * 2000}');
    await File('${webRoot.path}/main.dart.js').writeAsString(script);
    final server = ChecklistServer(
      db,
      webRoot: webRoot.path,
      healthCheck: () async {
        if (!healthy) throw StateError('database is gone');
        await db.customSelect('SELECT 1').get();
      },
    );
    http_ = await shelf_io.serve(server.handler, 'localhost', 0);
    base = Uri.parse('http://localhost:${http_.port}/');
  });

  tearDown(() async {
    await http_.close(force: true);
    await db.close();
    await webRoot.delete(recursive: true);
  });

  group('/healthz', () {
    test('answers without a login', () async {
      final response = await http.get(base.resolve('healthz'));
      expect(response.statusCode, 200);
      expect(response.body, 'ok');
      expect(response.headers['cache-control'], 'no-store');
      expect((await http.head(base.resolve('healthz'))).statusCode, 200);
    });

    test('is 503 when the database does not answer', () async {
      healthy = false;
      final response = await http.get(base.resolve('healthz'));
      expect(response.statusCode, 503);
    });

    test('only answers GET and HEAD', () async {
      final response = await http.post(base.resolve('healthz'));
      expect(response.statusCode, 405);
    });

    test('checks the database by default', () async {
      final other = AppDatabase(NativeDatabase.memory());
      final server = ChecklistServer(other);
      final serving = await shelf_io.serve(server.handler, 'localhost', 0);
      addTearDown(() => serving.close(force: true));
      final url = Uri.parse('http://localhost:${serving.port}/healthz');
      expect((await http.get(url)).statusCode, 200);
      await other.close();
      expect((await http.get(url)).statusCode, 503);
    });
  });

  group('server healthcheck', () {
    Future<int> healthcheck(Uri url) async {
      final result = await Process.run(Platform.resolvedExecutable, [
        'run',
        'bin/server.dart',
        'healthcheck',
        '--url',
        '$url',
      ]);
      return result.exitCode;
    }

    test('exits 0 when the server is healthy, 1 when not', () async {
      expect(await healthcheck(base.resolve('healthz')), 0);
      healthy = false;
      expect(await healthcheck(base.resolve('healthz')), 1);
    });

    test('exits 1 when nothing is listening', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      expect(await healthcheck(Uri.parse('http://127.0.0.1:$port/healthz')), 1);
    });
  });

  group('web files', () {
    for (final gzip in [false, true]) {
      final headers = {'accept-encoding': gzip ? 'gzip' : 'identity'};
      final label = gzip ? ' (gzip)' : '';

      test('are revalidated on every load$label', () async {
        for (final path in ['', 'index.html', 'main.dart.js']) {
          final client = HttpClient()..autoUncompress = false;
          addTearDown(client.close);
          final request = await client.getUrl(base.resolve(path));
          headers.forEach(request.headers.set);
          final response = await request.close();
          await response.drain<void>();
          expect(response.statusCode, 200, reason: path);
          expect(
            response.headers.value('cache-control'),
            'no-cache',
            reason: path,
          );
          expect(
            response.headers.value('content-encoding'),
            gzip ? 'gzip' : isNull,
            reason: path,
          );
        }
      });
    }

    test('are isolated from other origins', () async {
      for (final path in ['', 'main.dart.js']) {
        final response = await http.get(base.resolve(path));
        expect(
          response.headers['cross-origin-opener-policy'],
          'same-origin',
          reason: path,
        );
        expect(
          response.headers['cross-origin-embedder-policy'],
          'require-corp',
          reason: path,
        );
      }
    });

    test('a HEAD request does not empty the compressed copy', () async {
      final client = HttpClient()..autoUncompress = false;
      addTearDown(client.close);
      final head = await client.headUrl(base.resolve('main.dart.js'));
      head.headers.set('accept-encoding', 'gzip');
      await (await head.close()).drain<void>();

      final get = await client.getUrl(base.resolve('main.dart.js'));
      get.headers.set('accept-encoding', 'gzip');
      final response = await get.close();
      final body = await response.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(response.headers.value('content-encoding'), 'gzip');
      expect(utf8.decode(gzip.decode(body)), 'console.log("hello");\n' * 200);
    });

    test('API responses keep their own caching rules', () async {
      final response = await http.post(
        base.resolve('api/rpc'),
        headers: {'Content-Type': 'application/json'},
        body: '{}',
      );
      expect(response.statusCode, 401);
      expect(response.headers['cache-control'], 'no-store');
      final missing = await http.get(base.resolve('api/nothing'));
      expect(missing.headers['cache-control'], 'no-store');
    });
  });
}
