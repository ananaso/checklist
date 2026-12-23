import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'package:checklist_core/checklist_core.dart';

/// The login cookies for the server at [url], shared with the WebView the user
/// logs in with.
class Session {
  Session(this.url);

  static const _channel = MethodChannel('us.adavidson.checklist/cookies');

  /// The server's address, ending in `/`.
  final Uri url;

  /// The `Cookie` header, as of the last [load].
  String? _cookie;

  /// Reads the WebView's cookies. The session cookie is HttpOnly, so only
  /// native code can see it.
  Future<void> load() async {
    _cookie = await _channel.invokeMethod<String>('get', '$url');
  }

  Future<void> clear() async {
    _cookie = null;
    await WebViewCookieManager().clearCookies();
  }

  Map<String, String> get _headers => {'Cookie': ?_cookie};

  /// A store that talks to the server as the logged-in user.
  RemoteChecklistStore open({
    void Function()? onUnauthorized,
    PerfRecorder? perf,
  }) {
    return RemoteChecklistStore(
      url.resolve('api/'),
      client: _CookieClient(this),
      connect: (uri) =>
          IOWebSocketChannel.connect(uri, headers: _headers)
              as WebSocketChannel,
      onUnauthorized: onUnauthorized,
      perf: perf,
    );
  }
}

class _CookieClient extends http.BaseClient {
  _CookieClient(this._session);

  final Session _session;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers.addAll(_session._headers);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
