import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:checklist_core/checklist_core.dart';

import 'oauth.dart' as oauth;

const _key = 'login';

/// The login to the server at [url]: its OAuth tokens, kept encrypted on the
/// phone under a key Android's Keystore holds.
class Session {
  Session(this.url, {http.Client? client, oauth.Browser? browser})
    : _client = client ?? http.Client(),
      _browser = browser ?? oauth.openBrowserTab;

  /// The server's address, ending in `/`.
  final Uri url;

  /// For talking to the login server.
  final http.Client _client;
  final oauth.Browser _browser;
  final _storage = const FlutterSecureStorage();

  oauth.Tokens? _tokens;

  /// The refresh under way. There is only ever one: a refresh token works once.
  Future<String?>? _refreshing;

  /// Reads the saved login, if it is for this server.
  Future<void> load() async {
    final saved = await _storage.read(key: _key);
    if (saved == null) return;
    try {
      final json = jsonDecode(saved) as Map<String, dynamic>;
      if (json['server'] != '$url') return;
      _tokens = oauth.Tokens.fromJson(json);
    } on Object {
      await _storage.delete(key: _key); // Unreadable: log in again.
    }
  }

  Future<void> _save(oauth.Tokens tokens) => _storage.write(
    key: _key,
    value: jsonEncode({'server': '$url', ...tokens.toJson()}),
  );

  /// Logs in with a browser tab. Throws an [oauth.LoginException] if that
  /// doesn't work out.
  Future<void> logIn() async {
    final tokens = await oauth.logIn(url, client: _client, browser: _browser);
    await _save(tokens);
    _tokens = tokens;
  }

  /// Forgets the login, and ends it on the server if that can be reached.
  Future<void> clear() async {
    // A refresh under way would otherwise bring the login back.
    try {
      await _refreshing;
    } on Exception {
      // It failed, so there's nothing it could bring back.
    }
    final tokens = _tokens;
    _tokens = null;
    await _storage.delete(key: _key);
    if (tokens != null) await oauth.revoke(tokens, client: _client);
  }

  /// A token to call the server with, renewed if it's about to expire or if
  /// the server [rejected] it. Null without a login.
  Future<String?> _accessToken({String? rejected}) async {
    final tokens = _tokens;
    if (tokens == null) return null;
    final soon = DateTime.now().add(const Duration(minutes: 1));
    if (tokens.accessToken != rejected && tokens.expiresAt.isAfter(soon)) {
      return tokens.accessToken;
    }
    return _refreshing ??= _refresh(
      tokens,
    ).whenComplete(() => _refreshing = null);
  }

  Future<String?> _refresh(oauth.Tokens tokens) async {
    final oauth.Tokens renewed;
    try {
      renewed = await oauth.refresh(tokens, client: _client);
    } on oauth.LoginEnded {
      // A new login meanwhile is not the one that ended.
      if (!identical(_tokens, tokens)) return _tokens?.accessToken;
      _tokens = null;
      await _storage.delete(key: _key);
      return null;
    } on oauth.LoginRefused {
      return null; // The call goes without a token, which asks for a login.
    }
    if (!identical(_tokens, tokens)) return _tokens?.accessToken;
    // Saved before it's used: the old refresh token no longer works.
    _tokens = renewed;
    await _save(renewed);
    return renewed.accessToken;
  }

  /// A store that talks to the server as the logged-in user.
  RemoteChecklistStore open({
    void Function()? onUnauthorized,
    PerfRecorder? perf,
  }) {
    return RemoteChecklistStore(
      url.resolve('api/'),
      client: _TokenClient(this),
      // The socket takes the token there is. If it has expired, the store's
      // check after a failed connection renews it for the next try.
      connect: (uri) =>
          IOWebSocketChannel.connect(
                uri,
                headers: _headers(_tokens?.accessToken),
              )
              as WebSocketChannel,
      onUnauthorized: onUnauthorized,
      perf: perf,
    );
  }

  static Map<String, String> _headers(String? token) => {
    if (token != null) 'Authorization': 'Bearer $token',
  };
}

/// Sends each request with the login's token, and once more with a new one if
/// the server refuses it.
class _TokenClient extends http.BaseClient {
  _TokenClient(this._session);

  final Session _session;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // A request can only be sent once, so copy it first.
    final original = request as http.Request;
    final again = http.Request(original.method, original.url)
      ..headers.addAll(original.headers)
      ..bodyBytes = original.bodyBytes;

    final token = await _session._accessToken();
    request.headers.addAll(Session._headers(token));
    final response = await _inner.send(request);
    if (response.statusCode != 401 || token == null) return response;

    final renewed = await _session._accessToken(rejected: token);
    if (renewed == null || renewed == token) return response;
    await response.stream.drain<void>();
    again.headers.addAll(Session._headers(renewed));
    return _inner.send(again);
  }

  @override
  void close() => _inner.close();
}
