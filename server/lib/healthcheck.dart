/// The `server healthcheck` command, for container images that have no curl
/// or wget.
library;

import 'dart:async';
import 'dart:io';

/// Where `server healthcheck` looks by default: the container's own server.
final defaultHealthUrl = Uri.parse('http://127.0.0.1:8080/healthz');

/// GETs [url] and returns the process exit code: 0 if it answered 200,
/// otherwise 1 after writing the reason to [errors] (standard error by
/// default) on one line.
Future<int> runHealthcheck(
  Uri url, {
  Duration timeout = const Duration(seconds: 3),
  IOSink? errors,
}) async {
  errors ??= stderr;
  // A new client never uses a proxy unless told to, which suits a check of
  // our own address.
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final status = await () async {
      final request = await client.getUrl(url);
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    }().timeout(timeout);
    if (status == HttpStatus.ok) return 0;
    errors.writeln('Unhealthy: $url answered $status');
  } on TimeoutException {
    errors.writeln('Unhealthy: $url did not answer within $timeout');
  } catch (e) {
    errors.writeln('Unhealthy: $url: ${'$e'.replaceAll('\n', ' ')}');
  } finally {
    client.close(force: true);
  }
  return 1;
}
