/// The checklist server: runs [ChecklistStore] calls from the web app on the
/// shared database, and tells every connected client when data changes.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;

import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_core/protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'perf_store.dart';

/// Requests larger than this are refused. Backups are the largest bodies;
/// this leaves room for many thousands of items.
const maxBodyBytes = 20 * 1024 * 1024;

/// A batch of timings is a few kilobytes.
const maxPerfBatchBytes = 64 * 1024;

/// A login's result is an authorization code and little else.
const maxCallbackBytes = 16 * 1024;

/// Where Authelia sends the result of the Android app's login, and the URL
/// scheme of the app that gets it: its application id.
const _oauthCallbacks = {
  'oauth/callback': 'us.adavidson.checklist',
  'oauth/callback/debug': 'us.adavidson.checklist.debug',
};

/// The parts of a login's result the app reads.
const _oauthResult = ['code', 'state', 'iss', 'error', 'error_description'];

class ChecklistServer {
  /// Serves [store]. With [requireUser], every request must carry the
  /// `Remote-User` header the login proxy adds; turn it off only for local
  /// development. With [webRoot], also serves the web app's files from that
  /// directory (the container image serves the web build this way).
  ///
  /// With [perf], keeps the timings apps send to `api/perf`.
  ///
  /// `POST /oauth/callback` hands the result of the Android app's login on to
  /// the app.
  ///
  /// `GET /healthz` answers `ok` without a login once [healthCheck] completes,
  /// or 503 if it throws or takes too long. By default it runs `SELECT 1` when
  /// [store] is an [AppDatabase].
  ChecklistServer(
    this.store, {
    this.requireUser = true,
    this.webRoot,
    this.perf,
    Future<void> Function()? healthCheck,
  }) : healthCheck = healthCheck ?? _defaultHealthCheck(store);

  final ChecklistStore store;
  final bool requireUser;
  final String? webRoot;
  final PerfStore? perf;
  final Future<void> Function() healthCheck;

  static Future<void> Function() _defaultHealthCheck(ChecklistStore store) =>
      store is AppDatabase
      ? () => store.customSelect('SELECT 1').get()
      : () async {};

  final _clients = <WebSocketChannel>{};

  /// The number of clients connected to the events socket.
  int get clientCount => _clients.length;

  late final Handler handler = _buildHandler();

  Handler _buildHandler() {
    final events = webSocketHandler((WebSocketChannel channel, String? _) {
      _clients.add(channel);
      // Clients only listen; the stream ends when they disconnect.
      channel.stream.listen(
        (_) {},
        onDone: () => _clients.remove(channel),
        onError: (_) => _clients.remove(channel),
      );
    }, pingInterval: const Duration(seconds: 25));
    final files = webRoot == null
        ? null
        : const Pipeline()
              .addMiddleware(_noCache)
              .addMiddleware(_crossOriginIsolation)
              .addMiddleware(_gzip())
              .addHandler(
                createStaticHandler(webRoot!, defaultDocument: 'index.html'),
              );

    return (Request request) async {
      final path = request.url.path;
      if (path == 'healthz') return _health(request);
      if (_oauthCallbacks[path] case final scheme?) {
        return _oauthCallback(request, scheme);
      }
      if (const {
        'api/rpc',
        'api/events',
        'api/perf',
        'api/perf/ack',
      }.contains(path)) {
        final refusal = _checkAccess(request);
        if (refusal != null) return refusal;
        if (path == 'api/events') return events(request);
        if (path.startsWith('api/perf')) return _perf(request);
        return _timed(request);
      }
      if (path.startsWith('api/')) return _error(404, 'notFound', 'Not found');
      if (files != null) return files(request);
      return Response.notFound('Not found');
    };
  }

  /// Tells a container health check whether the server and its database
  /// answer. Needs no login: it reveals nothing, and the login proxy doesn't
  /// pass it through from outside.
  Future<Response> _health(Request request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      return Response(
        405,
        body: 'Use GET',
        headers: {'allow': 'GET, HEAD', 'cache-control': 'no-store'},
      );
    }
    const headers = {
      'content-type': 'text/plain; charset=utf-8',
      'cache-control': 'no-store',
    };
    try {
      await healthCheck().timeout(const Duration(seconds: 2));
    } catch (e) {
      print('Health check failed: $e');
      return Response(503, body: 'database unavailable', headers: headers);
    }
    return Response.ok('ok', headers: headers);
  }

  /// Authelia posts the result of a login (the `form_post` response mode it
  /// requires for tokens that open a site), and a form can't be posted to an
  /// app, so this answers with a page that opens the app with the same values.
  /// It reads and changes nothing, and the code is useless without the secret
  /// only the app that started the login holds (PKCE).
  Future<Response> _oauthCallback(Request request, String scheme) async {
    if (request.method != 'POST') {
      return _error(405, RpcErrorType.badRequest, 'Use POST');
    }
    if (request.mimeType != 'application/x-www-form-urlencoded') {
      return _error(415, RpcErrorType.badRequest, 'Send a form');
    }
    final bytes = await _readBody(request, maxCallbackBytes);
    if (bytes == null) {
      return _error(413, RpcErrorType.badRequest, 'Request too large');
    }
    final Map<String, String> form;
    try {
      form = Uri.splitQueryString(utf8.decode(bytes));
    } on Object {
      // Bad UTF-8 or a bad % escape.
      return _error(400, RpcErrorType.badRequest, 'Not a form');
    }
    final url = Uri(
      scheme: scheme,
      path: '/oauth',
      queryParameters: {for (final name in _oauthResult) name: ?form[name]},
    );
    final link = const HtmlEscape().convert('$url');
    // The link is for a browser that won't open an app by itself.
    return Response.ok(
      '<!DOCTYPE html>\n'
      '<meta charset="utf-8">\n'
      '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
      '<meta http-equiv="refresh" content="0;url=$link">\n'
      '<title>Checklist</title>\n'
      '<p><a href="$link">Return to the app</a></p>\n',
      headers: {
        'content-type': 'text/html; charset=utf-8',
        'cache-control': 'no-store',
        'content-security-policy': "default-src 'none'",
        'referrer-policy': 'no-referrer',
      },
    );
  }

  /// Rejects requests that didn't come through the login proxy, or that a
  /// page on another site made.
  Response? _checkAccess(Request request) {
    if (requireUser && (request.headers['remote-user'] ?? '').isEmpty) {
      return _error(401, 'unauthorized', 'Not logged in');
    }
    // Browsers send Origin with POSTs and WebSocket handshakes; refuse ones
    // from other sites so they can't act with our login cookie.
    final origin = request.headers['origin'];
    final host = request.headers['host'];
    if (origin != null && Uri.tryParse(origin)?.authority != host) {
      return _error(403, 'forbidden', 'Cross-site request refused');
    }
    return null;
  }

  /// Runs a call and reports how long the server spent on it in the
  /// `Server-Timing` header, which the app compares with its own timing of the
  /// whole round trip to see what the network and login proxy cost.
  Future<Response> _timed(Request request) async {
    final stopwatch = Stopwatch()..start();
    final response = await _rpc(request, stopwatch);
    final ms = stopwatch.elapsedMicroseconds / 1000;
    return response.change(
      headers: {'server-timing': 'app;dur=${ms.toStringAsFixed(1)}'},
    );
  }

  /// Takes batches of timings (`POST api/perf`), returns the trends and
  /// slowdowns (`GET api/perf`) and accepts one (`POST api/perf/ack`).
  Future<Response> _perf(Request request) async {
    final perf = this.perf;
    if (perf == null) {
      return _error(404, 'notFound', 'Timings are not kept');
    }
    final ack = request.url.path == 'api/perf/ack';
    try {
      if (!ack && request.method == 'GET') {
        return _json(200, await perf.report());
      }
      final refusal = _checkPost(request);
      if (refusal != null) return refusal;
      final bytes = await _readBody(request, maxPerfBatchBytes);
      if (bytes == null) {
        return _error(413, RpcErrorType.badRequest, 'Too large');
      }
      final body = _tryDecode(bytes);
      if (!ack) {
        await perf.add(PerfBatch.fromJson(body));
      } else if (body case {'id': final int id}) {
        if (!await perf.acknowledge(id)) {
          return _error(404, 'notFound', 'No such slowdown');
        }
      } else {
        return _error(400, RpcErrorType.badRequest, 'Expected {id}');
      }
      return Response(204);
    } on FormatException catch (e) {
      return _error(400, RpcErrorType.badRequest, e.message);
    } catch (e, stackTrace) {
      print('Error in ${request.url.path}: $e\n$stackTrace');
      return _error(500, RpcErrorType.internal, 'Server error');
    }
  }

  Response? _checkPost(Request request) {
    if (request.method != 'POST') {
      return _error(405, RpcErrorType.badRequest, 'Use POST');
    }
    if (request.mimeType != 'application/json') {
      return _error(415, RpcErrorType.badRequest, 'Send JSON');
    }
    return null;
  }

  /// The request body, or null if it's longer than [limit] bytes.
  static Future<List<int>?> _readBody(Request request, int limit) async {
    final bytes = <int>[];
    await for (final chunk in request.read()) {
      bytes.addAll(chunk);
      if (bytes.length > limit) return null;
    }
    return bytes;
  }

  Future<Response> _rpc(Request request, Stopwatch stopwatch) async {
    final refusal = _checkPost(request);
    if (refusal != null) return refusal;
    final bytes = await _readBody(request, maxBodyBytes);
    if (bytes == null) {
      return _error(413, RpcErrorType.badRequest, 'Request too large');
    }

    final String method;
    final Map<String, Object?> args;
    final call = _tryDecode(bytes);
    switch (call) {
      case {'method': final String m, 'args': final Map<String, Object?> a}:
        method = m;
        args = a;
      default:
        return _error(400, RpcErrorType.badRequest, 'Expected {method, args}');
    }

    final Object? result;
    try {
      result = await dispatchRpc(store, method, args);
    } on RpcException catch (e) {
      final status = e.type == RpcErrorType.unknownMethod ? 404 : 400;
      return _error(status, e.type, e.message);
    } on FormatException catch (e) {
      return _error(400, RpcErrorType.format, e.message);
    } catch (e, stackTrace) {
      print('Error in $method: $e\n$stackTrace');
      return _error(500, RpcErrorType.internal, 'Server error');
    }

    if (mutatingMethods.contains(method)) {
      final user = request.headers['remote-user'] ?? '-';
      print(
        '$user: $method '
        '(${(stopwatch.elapsedMicroseconds / 1000).toStringAsFixed(1)} ms)',
      );
      _broadcastChange(method, switch (call) {
        {'change': final String id} when id.length <= 64 => id,
        _ => null,
      });
    }
    return _json(200, {'result': result});
  }

  /// [change] is the caller's own id for it, so it can ignore the notice.
  void _broadcastChange(String method, String? change) {
    final message = jsonEncode({
      'type': 'changed',
      'method': method,
      'change': ?change,
    });
    for (final client in _clients.toList()) {
      try {
        client.sink.add(message);
      } catch (_) {
        _clients.remove(client);
      }
    }
  }

  /// Disconnects every client.
  Future<void> close() async {
    for (final client in _clients.toList()) {
      await client.sink.close();
    }
    _clients.clear();
  }

  static Object? _tryDecode(List<int> bytes) {
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
  }

  static Response _json(int status, Object? body) => Response(
    status,
    body: jsonEncode(body),
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
    },
  );

  static Response _error(int status, String type, String message) =>
      _json(status, {
        'error': {'type': type, 'message': message},
      });
}

/// Makes browsers check for a newer copy of the web app's files on every
/// load: Flutter's file names don't change between builds.
Handler _noCache(Handler inner) => (request) async {
  final response = await inner(request);
  if (response.headers.containsKey('cache-control')) return response;
  return response.change(headers: {'cache-control': 'no-cache'});
};

/// Isolates the web app from other origins, without which browsers don't let
/// its WebAssembly build draw on a second thread. It may then load only files
/// from this server (or ones that allow it), so keep fonts and the like here.
final Middleware _crossOriginIsolation = createMiddleware(
  responseHandler: (response) => response.change(
    headers: {
      'cross-origin-opener-policy': 'same-origin',
      'cross-origin-embedder-policy': 'require-corp',
    },
  ),
);

/// Compresses the web app's files, as Caddy's `encode` would. Compressed
/// copies are kept in memory, one per file path (the web build is a fixed
/// set of files), and redone when a file's modification time changes.
Middleware _gzip() {
  final cache = <String, ({String? modified, List<int> bytes})>{};
  return (inner) => (request) async {
    final response = await inner(request);
    final type = response.mimeType ?? '';
    // GET only: a HEAD response has no body, and caching its gzip would
    // serve every later GET of that file empty.
    if (request.method != 'GET' ||
        response.statusCode != 200 ||
        !(request.headers['accept-encoding'] ?? '').contains('gzip') ||
        response.headers.containsKey('content-encoding') ||
        !(type.startsWith('text/') ||
            type.contains('javascript') ||
            type.contains('json') ||
            type.contains('wasm') ||
            type.contains('svg') ||
            type.contains('font') ||
            type.contains('opentype'))) {
      return response;
    }
    final key = request.url.path;
    final modified = response.headers['last-modified'];
    var entry = cache[key];
    if (entry == null || entry.modified != modified) {
      final body = [await for (final chunk in response.read()) ...chunk];
      entry = (modified: modified, bytes: gzip.encode(body));
      cache[key] = entry;
    }
    return response.change(
      body: entry.bytes,
      headers: {
        'content-encoding': 'gzip',
        'content-length': '${entry.bytes.length}',
        'vary': 'Accept-Encoding',
      },
    );
  };
}
