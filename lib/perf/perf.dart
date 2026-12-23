import 'dart:convert';

import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'platform.dart';

/// The app's performance recorder. The remote store, the frame timer and the
/// Performance screen all share it.
final perf = PerfRecorder(now: perfClock);

/// Starts recording frame timings, and notes when the first frame appears.
void startPerfRecording() {
  perf
    ..mark('main')
    ..startupKind = _startupKind;
  _watchVisibility();
  _readRefreshRate();
  SchedulerBinding.instance.addTimingsCallback((List<FrameTiming> timings) {
    for (final timing in timings) {
      perf.addFrame(
        timing.buildDuration.inMicroseconds / 1000,
        timing.rasterDuration.inMicroseconds / 1000,
        timing.totalSpan.inMicroseconds / 1000,
      );
    }
  });
  SchedulerBinding.instance.addPostFrameCallback(
    (_) => perf.mark('firstFrame'),
  );
  exposePerfHooks(reportJson, perf.reset);
}

/// A page that fetched little came from the browser's cache. The Android app
/// only ever times a fresh start.
String _startupKind() {
  final download = browserInfo()['download'] as Map<String, Object?>?;
  final bytes = download?['transferBytes'] as int?;
  return bytes != null && bytes < 200 * 1024 ? 'warm' : 'cold';
}

/// Kept for as long as the app runs.
AppLifecycleListener? _visibility;

void _watchVisibility() {
  void apply(AppLifecycleState? state) {
    switch (state) {
      case AppLifecycleState.hidden ||
          AppLifecycleState.paused ||
          AppLifecycleState.detached:
        perf.suspended();
      case AppLifecycleState.resumed || AppLifecycleState.inactive:
        perf.resumed();
      case null:
        break;
    }
  }

  apply(SchedulerBinding.instance.lifecycleState);
  _visibility ??= AppLifecycleListener(
    onStateChange: apply,
    // Coming back can also mean another screen.
    onResume: _readRefreshRate,
  );
}

Future<void> _readRefreshRate() async {
  final rate = await measureRefreshRate();
  if (rate != null) perf.refreshRate = standardRefreshRate(rate);
}

/// The common refresh rate that [measured] is within a tenth of, else 60.
double standardRefreshRate(double measured) => const [
  60.0,
  90.0,
  120.0,
  144.0,
  165.0,
  240.0,
].firstWhere((r) => (measured - r).abs() <= r / 10, orElse: () => 60);

/// The whole report (recorder plus browser facts) as JSON text.
String reportJson({bool pretty = false}) {
  final report = perf.toJson({'browser': browserInfo()});
  return pretty
      ? const JsonEncoder.withIndent('  ').convert(report)
      : jsonEncode(report);
}
