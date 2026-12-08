import 'dart:convert';

import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/scheduler.dart';

import 'platform.dart';

/// The app's performance recorder. The remote store, the frame timer and the
/// Performance screen all share it.
final perf = PerfRecorder(now: perfClock);

/// Starts recording frame timings, and notes when the first frame appears.
void startPerfRecording() {
  perf.mark('main');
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

/// The whole report (recorder plus browser facts) as JSON text.
String reportJson({bool pretty = false}) {
  final report = perf.toJson({'browser': browserInfo()});
  return pretty
      ? const JsonEncoder.withIndent('  ').convert(report)
      : jsonEncode(report);
}
