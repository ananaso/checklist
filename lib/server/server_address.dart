import 'package:shared_preferences/shared_preferences.dart';

const _key = 'serverUrl';

/// The server's URL from what the user typed, or null if it isn't a usable
/// address. Only HTTPS, since the login goes over it.
Uri? parseServerAddress(String input) {
  var text = input.trim();
  if (text.isEmpty) return null;
  if (!text.contains('://')) text = 'https://$text';
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.isScheme('https') || uri.host.isEmpty) return null;
  final path = uri.path.endsWith('/') ? uri.path : '${uri.path}/';
  return Uri(
    scheme: 'https',
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: path,
  );
}

/// The saved server, if the user has named one.
Future<Uri?> loadServerAddress() async {
  final saved = await SharedPreferencesAsync().getString(_key);
  return saved == null ? null : parseServerAddress(saved);
}

Future<void> saveServerAddress(Uri? url) async {
  final preferences = SharedPreferencesAsync();
  if (url == null) {
    await preferences.remove(_key);
  } else {
    await preferences.setString(_key, '$url');
  }
}
