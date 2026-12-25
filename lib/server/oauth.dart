/// The app's side of logging in with OAuth: an authorization code with PKCE,
/// pushed to Authelia first (RFC 9126) and answered by way of the checklist
/// server. See docs/decisions/0004-android-oauth-login.md.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;

/// The app's name in Authelia's configuration.
const _clientId = 'checklist-android';

const _timeout = Duration(seconds: 20);

/// Debug and profile builds have their own application id, which is also the
/// URL scheme the login comes back on, and so their own address for it.
const _scheme = kReleaseMode
    ? 'us.adavidson.checklist'
    : 'us.adavidson.checklist.debug';
const _callbackPath = kReleaseMode ? 'oauth/callback' : 'oauth/callback/debug';

/// Shows [url] in a browser tab until it opens [callbackScheme], and returns
/// the URL that did.
typedef Browser = Future<String> Function(Uri url, String callbackScheme);

Future<String> openBrowserTab(Uri url, String callbackScheme) =>
    FlutterWebAuth2.authenticate(
      url: '$url',
      callbackUrlScheme: callbackScheme,
      // Leave no login behind in the browser, so logging out of the app is
      // logging out.
      options: const FlutterWebAuth2Options(preferEphemeral: true),
    );

/// Why logging in didn't work, to show the user.
class LoginException implements Exception {
  const LoginException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The token endpoint refused: the login this refresh token stands for is over.
class LoginEnded implements Exception {
  const LoginEnded();
}

/// Authelia answered `server_error`. It does that for a revoked refresh token,
/// but it may also be a passing fault, so the token is worth keeping.
class LoginRefused implements Exception {
  const LoginRefused();
}

/// What a login gives, and where to renew and end it.
class Tokens {
  const Tokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.tokenEndpoint,
    required this.revocationEndpoint,
  });

  factory Tokens.fromJson(Map<String, dynamic> json) => Tokens(
    accessToken: json['accessToken'] as String,
    refreshToken: json['refreshToken'] as String,
    expiresAt: DateTime.parse(json['expiresAt'] as String),
    tokenEndpoint: Uri.parse(json['tokenEndpoint'] as String),
    revocationEndpoint: Uri.parse(json['revocationEndpoint'] as String),
  );

  final String accessToken;
  final String refreshToken;

  /// When [accessToken] stops working.
  final DateTime expiresAt;
  final Uri tokenEndpoint;
  final Uri revocationEndpoint;

  Map<String, String> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    'tokenEndpoint': '$tokenEndpoint',
    'revocationEndpoint': '$revocationEndpoint',
  };
}

/// Logs the user in to the checklist server at [server].
///
/// Throws a [LoginException] if it doesn't work out.
Future<Tokens> logIn(
  Uri server, {
  required http.Client client,
  required Browser browser,
}) async {
  try {
    return await _logIn(server, client, browser);
  } on http.ClientException catch (e) {
    throw LoginException('Can\'t reach the server: ${e.message}');
  } on TimeoutException {
    throw const LoginException('The server took too long to answer');
  } on FormatException {
    throw const LoginException('The login server sent an unreadable answer');
  } on PlatformException catch (e) {
    throw LoginException(
      e.code == 'CANCELED' ? 'Login cancelled' : 'Login failed: ${e.message}',
    );
  }
}

Future<Tokens> _logIn(Uri server, http.Client client, Browser browser) async {
  final provider = await _discover(server, client);
  Uri endpoint(String name) {
    final uri = Uri.tryParse('${provider[name]}');
    // Tokens and codes go to these: never over less than the server uses.
    if (uri == null || !uri.isScheme(server.scheme) || uri.host.isEmpty) {
      throw const LoginException('The login server doesn\'t support this app');
    }
    return uri;
  }

  final authorization = endpoint('authorization_endpoint');
  final par = endpoint('pushed_authorization_request_endpoint');
  final token = endpoint('token_endpoint');
  final revocation = endpoint('revocation_endpoint');

  final verifier = _random();
  final state = _random();
  final redirect = server.resolve(_callbackPath);
  final pushed = await client
      .post(
        par,
        body: {
          'client_id': _clientId,
          'response_type': 'code',
          'response_mode': 'form_post',
          'redirect_uri': '$redirect',
          'scope': 'offline_access authelia.bearer.authz',
          'state': state,
          'code_challenge': base64Url
              .encode(sha256.convert(ascii.encode(verifier)).bytes)
              .replaceAll('=', ''),
          'code_challenge_method': 'S256',
          // The site the token is for: everything under it.
          'resource': server.origin,
        },
      )
      .timeout(_timeout);
  final request = _object(pushed);
  final requestUri = request['request_uri'];
  if (requestUri is! String) throw LoginException(_describe(request, pushed));

  final answer = Uri.parse(
    await browser(
      authorization.replace(
        queryParameters: {'client_id': _clientId, 'request_uri': requestUri},
      ),
      _scheme,
    ),
  ).queryParameters;
  // Another app can open our scheme; only this login knows the state.
  if (answer['state'] != state || answer['iss'] != provider['issuer']) {
    throw const LoginException('That login didn\'t come from this app');
  }
  final code = answer['code'];
  if (code == null) {
    throw LoginException(
      answer['error_description'] ?? answer['error'] ?? 'Login failed',
    );
  }

  final response = await client
      .post(
        token,
        body: {
          'grant_type': 'authorization_code',
          'client_id': _clientId,
          'code': code,
          'redirect_uri': '$redirect',
          'code_verifier': verifier,
        },
      )
      .timeout(_timeout);
  return _tokens(response, token, revocation) ??
      (throw LoginException(_describe(_object(response), response)));
}

/// Asks the server where to log in, which it answers as it would a browser:
/// with a redirect to the login page. Returns what that site says about itself.
Future<Map<String, Object?>> _discover(Uri server, http.Client client) async {
  final request = http.Request('GET', server)
    ..followRedirects = false
    ..headers['Accept'] = 'text/html';
  final response = await client.send(request).timeout(_timeout);
  await response.stream.drain<void>();
  final location = Uri.tryParse(response.headers['location'] ?? '');
  if (response.statusCode ~/ 100 != 3 ||
      location == null ||
      !location.isScheme(server.scheme) ||
      location.host.isEmpty) {
    throw const LoginException('The server didn\'t say where to log in');
  }
  final path = location.path.endsWith('/')
      ? location.path
      : '${location.path}/';
  final issuer = Uri(
    scheme: location.scheme,
    host: location.host,
    port: location.hasPort ? location.port : null,
    path: path,
  );
  final metadata = await client
      .get(issuer.resolve('.well-known/openid-configuration'))
      .timeout(_timeout);
  final provider = _object(metadata);
  if (metadata.statusCode != 200 || provider['issuer'] is! String) {
    throw const LoginException('The login server doesn\'t support this app');
  }
  return provider;
}

/// Trades [tokens]' refresh token for new ones. The old one stops working, and
/// using it again would end the whole login.
///
/// Throws [LoginEnded], [LoginRefused], or for a failure that's worth another
/// try, an [http.ClientException].
Future<Tokens> refresh(Tokens tokens, {required http.Client client}) async {
  final http.Response response;
  try {
    response = await client
        .post(
          tokens.tokenEndpoint,
          body: {
            'grant_type': 'refresh_token',
            'client_id': _clientId,
            'refresh_token': tokens.refreshToken,
          },
        )
        .timeout(_timeout);
  } on TimeoutException {
    throw http.ClientException('The login server took too long to answer');
  }
  final renewed = _tokens(
    response,
    tokens.tokenEndpoint,
    tokens.revocationEndpoint,
  );
  if (renewed != null) return renewed;
  switch (_object(response)['error']) {
    case 'invalid_grant' || 'invalid_client':
      throw const LoginEnded();
    case 'server_error':
      throw const LoginRefused();
    default:
      throw http.ClientException(
        'The login server answered ${response.statusCode}',
      );
  }
}

/// Ends the login on the server, if it can be reached.
Future<void> revoke(Tokens tokens, {required http.Client client}) async {
  try {
    await client
        .post(
          tokens.revocationEndpoint,
          body: {
            'client_id': _clientId,
            'token': tokens.refreshToken,
            'token_type_hint': 'refresh_token',
          },
        )
        .timeout(const Duration(seconds: 5));
  } on Exception {
    // The token is gone from the phone either way.
  }
}

/// The tokens in a token endpoint's answer, or null if it holds none.
Tokens? _tokens(http.Response response, Uri token, Uri revocation) {
  if (response.statusCode != 200) return null;
  if (_object(response) case {
    'access_token': final String access,
    'refresh_token': final String refresh,
    'expires_in': final int seconds,
  }) {
    return Tokens(
      accessToken: access,
      refreshToken: refresh,
      expiresAt: DateTime.now().add(Duration(seconds: seconds)),
      tokenEndpoint: token,
      revocationEndpoint: revocation,
    );
  }
  return null;
}

/// The JSON object in [response], or an empty one if it isn't one (a proxy's
/// error page, say).
Map<String, Object?> _object(http.Response response) {
  try {
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    if (body is Map<String, Object?>) return body;
  } on FormatException {
    // Not JSON.
  }
  return const {};
}

String _describe(Map<String, Object?> body, http.Response response) =>
    'Login failed: ${body['error_description'] ?? body['error'] ?? response.statusCode}';

/// 32 random bytes, as text that needs no escaping.
String _random() {
  final random = Random.secure();
  return base64Url
      .encode([for (var i = 0; i < 32; i++) random.nextInt(256)])
      .replaceAll('=', '');
}
