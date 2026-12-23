/// Reads the browser's own timings for the page load, and hooks the report
/// up to the page.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

double Function()? get perfClock =>
    () => web.window.performance.now();

Map<String, Object?> browserInfo() {
  final performance = web.window.performance;
  final navigator = web.window.navigator;

  Map<String, Object?> navigation = const {};
  final navEntries = performance.getEntriesByType('navigation').toDart;
  if (navEntries.isNotEmpty) {
    final nav = navEntries.first as web.PerformanceNavigationTiming;
    navigation = {
      'responseStartMs': nav.responseStart,
      'domContentLoadedMs': nav.domContentLoadedEventEnd,
      'loadEventMs': nav.loadEventEnd,
      'transferSize': nav.transferSize,
    };
  }

  final paint = {
    for (final entry in performance.getEntriesByType('paint').toDart)
      entry.name: entry.startTime,
  };

  // Everything the page downloaded except calls to the API, biggest first.
  final resources = <Map<String, Object?>>[];
  var totalTransfer = 0;
  var totalDecoded = 0;
  for (final entry in performance.getEntriesByType('resource').toDart) {
    final resource = entry as web.PerformanceResourceTiming;
    final path = Uri.tryParse(resource.name)?.path ?? resource.name;
    if (path.contains('/api/')) continue;
    totalTransfer += resource.transferSize;
    totalDecoded += resource.decodedBodySize;
    resources.add({
      'path': path,
      'startMs': resource.startTime,
      'durationMs': resource.duration,
      // Zero when the browser served it from its cache.
      'transferSize': resource.transferSize,
      'decodedSize': resource.decodedBodySize,
    });
  }
  resources.sort(
    (a, b) => (b['decodedSize'] as int).compareTo(a['decodedSize'] as int),
  );

  return {
    'userAgent': navigator.userAgent,
    'devicePixelRatio': web.window.devicePixelRatio,
    'cores': navigator.hardwareConcurrency,
    'viewport': '${web.window.innerWidth}x${web.window.innerHeight}',
    'navigation': navigation,
    'paint': paint,
    'download': {
      'resources': resources.length,
      'transferBytes': totalTransfer,
      'decodedBytes': totalDecoded,
    },
    'largestResources': resources.take(12).toList(),
  };
}

void exposePerfHooks(String Function() report, void Function() reset) {
  web.window.setProperty('checklistPerf'.toJS, (() => report().toJS).toJS);
  web.window.setProperty('checklistPerfReset'.toJS, reset.toJS);
}

/// Queues [json] to be posted to [uri] even if the page is closing.
bool sendBeacon(Uri uri, String json) => web.window.navigator.sendBeacon(
  '$uri',
  web.Blob([json.toJS].toJS, web.BlobPropertyBag(type: 'application/json')),
);

/// The screen's refresh rate in Hz.
Future<double?> measureRefreshRate() {
  // Flutter's web engine always says 60, so time some animation frames.
  final done = Completer<double?>();
  final gaps = <double>[];
  double? last;
  void frame(double now) {
    if (last case final previous?) gaps.add(now - previous);
    last = now;
    if (gaps.length < 30) {
      web.window.requestAnimationFrame(frame.toJS);
    } else {
      gaps.sort();
      done.complete(1000 / gaps[gaps.length ~/ 2]);
    }
  }

  web.window.requestAnimationFrame(frame.toJS);
  return done.future;
}
