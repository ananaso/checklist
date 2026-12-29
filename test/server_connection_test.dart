import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:checklist/server/login_screen.dart';
import 'package:checklist/server/oauth.dart';
import 'package:checklist/server/server_address.dart';
import 'package:checklist/server/session.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

/// Stands in for the checklist server with its login proxy, and for Authelia,
/// on one local port.
class _Server {
  late final HttpServer _http;
  late final Uri url;

  /// The access token the proxy lets through; none while null.
  String? valid;
  var _issued = 0;
  var refreshToken = '';

  /// How the token endpoint refuses refreshes, or null if it doesn't.
  (int, String)? refuse;

  var refreshes = 0;

  /// While set, refreshes wait for it; [held] completes when one arrives.
  Completer<void>? hold;
  final held = Completer<void>();
  final revoked = <String>[];
  Map<String, String> pushed = {};
  final authorizations = <String, String?>{};
  Completer<void> socketOpened = Completer();

  Future<void> start() async {
    _http = await HttpServer.bind('localhost', 0);
    url = Uri.parse('http://localhost:${_http.port}/');
    _http.listen(_handle);
  }

  Future<void> stop() => _http.close(force: true);

  Map<String, Object> _tokens() {
    _issued++;
    valid = 'access$_issued';
    refreshToken = 'refresh$_issued';
    return {
      'access_token': valid!,
      'refresh_token': refreshToken,
      'expires_in': 3600,
    };
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final body = await utf8.decodeStream(
      path == '/api/events' ? const Stream<List<int>>.empty() : request,
    );
    Future<void> reply(int status, [Object? json]) async {
      request.response.statusCode = status;
      if (json != null) request.response.write(jsonEncode(json));
      await request.response.close();
    }

    switch (path) {
      case '/':
        request.response.headers.set(
          'location',
          '${url.resolve('auth/')}?rd=back',
        );
        return reply(302);
      case '/auth/.well-known/openid-configuration':
        return reply(200, {
          'issuer': '${url}auth',
          'authorization_endpoint': '${url}authorize',
          'pushed_authorization_request_endpoint': '${url}par',
          'token_endpoint': '${url}token',
          'revocation_endpoint': '${url}revoke',
        });
      case '/par':
        pushed = Uri.splitQueryString(body);
        return reply(201, {'request_uri': 'urn:request:1'});
      case '/token':
        final form = Uri.splitQueryString(body);
        if (form['grant_type'] == 'authorization_code') {
          final challenge = base64Url
              .encode(
                sha256.convert(ascii.encode(form['code_verifier']!)).bytes,
              )
              .replaceAll('=', '');
          if (challenge != pushed['code_challenge']) {
            return reply(400, {'error': 'invalid_grant'});
          }
          return reply(200, _tokens());
        }
        refreshes++;
        if (hold case final wait?) {
          held.complete();
          await wait.future;
        }
        if (refuse case (final status, final error)) {
          return reply(status, {'error': error});
        }
        if (form['refresh_token'] != refreshToken) {
          return reply(400, {'error': 'invalid_grant'});
        }
        return reply(200, _tokens());
      case '/revoke':
        revoked.add(Uri.splitQueryString(body)['token']!);
        return reply(200);
    }
    final authorization = request.headers.value('authorization');
    authorizations[path] = authorization;
    if (valid == null || authorization != 'Bearer $valid') return reply(401);
    if (path == '/api/events') {
      await WebSocketTransformer.upgrade(request);
      if (!socketOpened.isCompleted) socketOpened.complete();
      return;
    }
    return reply(200, {'result': []});
  }
}

/// Fails as closing the browser tab does.
class _FailingClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw PlatformException(code: 'CANCELED');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Server server;
  final stores = <RemoteChecklistStore>[];

  /// What the browser tab answers with, given the request the app pushed.
  Map<String, String> answer() => {
    'code': 'the-code',
    'state': server.pushed['state']!,
    'iss': '${server.url}auth',
  };

  Session session({Map<String, String> Function()? browser}) => Session(
    server.url,
    browser: (url, scheme) async {
      expect(url.path, '/authorize');
      expect(url.queryParameters['request_uri'], 'urn:request:1');
      expect(scheme, 'us.adavidson.checklist.debug');
      return '$scheme:/oauth?${Uri(queryParameters: (browser ?? answer)()).query}';
    },
  );

  RemoteChecklistStore open(
    Session session, {
    void Function()? onUnauthorized,
    PerfRecorder? perf,
  }) {
    final store = session.open(onUnauthorized: onUnauthorized, perf: perf);
    stores.add(store);
    return store;
  }

  Future<String?> saved() => const FlutterSecureStorage().read(key: 'login');

  setUp(() async {
    // The test binding fakes HTTP; these tests talk to a real local server.
    HttpOverrides.global = null;
    FlutterSecureStorage.setMockInitialValues({});
    server = _Server();
    await server.start();
  });

  tearDown(() async {
    for (final store in stores) {
      await store.close();
    }
    stores.clear();
    await server.stop();
  });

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

  test('logging in asks for a token for this server, with PKCE', () async {
    await session().logIn();

    expect(server.pushed, containsPair('client_id', 'checklist-android'));
    expect(server.pushed, containsPair('response_mode', 'form_post'));
    expect(server.pushed, containsPair('code_challenge_method', 'S256'));
    expect(server.pushed, containsPair('resource', server.url.origin));
    expect(
      server.pushed,
      containsPair('scope', 'offline_access authelia.bearer.authz'),
    );
    expect(
      server.pushed,
      containsPair('redirect_uri', '${server.url}oauth/callback/debug'),
    );
    expect(await saved(), contains('refresh1'));
  });

  test('an answer to another login is refused', () async {
    for (final change in [
      {'state': 'other'},
      {'iss': 'https://evil.example'},
    ]) {
      await expectLater(
        session(browser: () => {...answer(), ...change}).logIn(),
        throwsA(isA<LoginException>()),
      );
    }
    await expectLater(
      session(
        browser: () => {
          'state': server.pushed['state']!,
          'iss': '${server.url}auth',
          'error_description': 'No consent',
        },
      ).logIn(),
      throwsA(
        isA<LoginException>().having((e) => e.message, 'message', 'No consent'),
      ),
    );
    expect(await saved(), isNull);
  });

  test('calls and live updates carry the token, after a restart too', () async {
    await session().logIn();
    final restored = session();
    await restored.load();
    final perf = PerfRecorder();
    var loginAsked = false;
    final store = open(
      restored,
      onUnauthorized: () => loginAsked = true,
      perf: perf,
    );

    expect(await store.watchChecklists().first, isEmpty);
    expect(perf.toJson()['rpc'], contains('checklists'));
    await server.socketOpened.future.timeout(const Duration(seconds: 5));
    expect(server.authorizations['/api/rpc'], 'Bearer access1');
    expect(server.authorizations['/api/events'], 'Bearer access1');
    expect(server.refreshes, 0);
    expect(loginAsked, isFalse);
  });

  test('a saved login is only for its own server', () async {
    await session().logIn();
    final other = Session(server.url.resolve('other/'));
    await other.load();
    await expectLater(
      open(other).serverVersion(),
      throwsA(isA<RemoteStoreException>()),
    );
    expect(server.authorizations['/other/api/rpc'], isNull);
  });

  test('a refused token is renewed once for all the calls waiting', () async {
    final login = session();
    await login.logIn();
    final store = open(login);
    server.valid = 'something newer';

    await Future.wait([store.serverVersion(), store.serverVersion()]);
    expect(server.refreshes, 1);
    expect(server.authorizations['/api/rpc'], 'Bearer access2');
    // The new refresh token replaced the used one.
    expect(await saved(), contains('refresh2'));
  });

  test('a login that has ended is forgotten', () async {
    final login = session();
    await login.logIn();
    var loginAsked = false;
    final store = open(login, onUnauthorized: () => loginAsked = true);
    server
      ..valid = null
      ..refuse = (400, 'invalid_grant');

    await expectLater(
      store.serverVersion(),
      throwsA(isA<RemoteStoreException>()),
    );
    expect(loginAsked, isTrue);
    expect(await saved(), isNull);
  });

  test('server_error asks for a login but keeps the token', () async {
    final login = session();
    await login.logIn();
    var loginAsked = false;
    final store = open(login, onUnauthorized: () => loginAsked = true);
    server
      ..valid = null
      ..refuse = (500, 'server_error');

    await expectLater(
      store.serverVersion(),
      throwsA(isA<RemoteStoreException>()),
    );
    expect(loginAsked, isTrue);
    expect(await saved(), contains('refresh1'));
  });

  test('a login server that is down does not log out', () async {
    final login = session();
    await login.logIn();
    var loginAsked = false;
    final store = open(login, onUnauthorized: () => loginAsked = true);
    server
      ..valid = null
      ..refuse = (502, 'bad gateway');

    await expectLater(
      store.serverVersion(),
      throwsA(
        isA<RemoteStoreException>().having(
          (e) => e.message,
          'message',
          startsWith('Can\'t reach the server'),
        ),
      ),
    );
    expect(loginAsked, isFalse);
    expect(await saved(), contains('refresh1'));
  });

  test('a slow renewal of an old login leaves a new one alone', () async {
    final login = session();
    await login.logIn();
    final store = open(login);
    server
      ..valid = null
      ..refuse = (400, 'invalid_grant')
      ..hold = Completer();

    final call = store.serverVersion();
    await server.held.future;
    await login.logIn();
    server.hold!.complete();

    // The call goes again with the new login's token.
    await call;
    expect(server.authorizations['/api/rpc'], 'Bearer access2');
    expect(await saved(), contains('refresh2'));
  });

  test('logging out revokes the token and forgets it', () async {
    final login = session();
    await login.logIn();
    await login.clear();

    expect(server.revoked, ['refresh1']);
    expect(await saved(), isNull);
  });

  testWidgets('the login screen says why a login failed', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LoginScreen(
          session: Session(
            Uri.parse('https://checklist.example.com/'),
            client: _FailingClient(),
          ),
          onChangeServer: () {},
        ),
      ),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Log in'));
    await tester.pumpAndSettle();
    expect(find.text('Login cancelled'), findsOneWidget);
  });
}
