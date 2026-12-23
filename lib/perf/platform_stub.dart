/// Measurement helpers outside the browser.
library;

import 'dart:ui';

/// The clock for [PerfRecorder]: null uses its own stopwatch.
double Function()? get perfClock => null;

/// Facts about the browser and how the page loaded.
Map<String, Object?> browserInfo() => const {};

/// Makes `window.checklistPerf()` return the report and
/// `window.checklistPerfReset()` clear it, for tools and the browser console.
void exposePerfHooks(String Function() report, void Function() reset) {}

/// The screen's refresh rate in Hz, as the system reports it.
Future<double?> measureRefreshRate() async =>
    PlatformDispatcher.instance.displays.firstOrNull?.refreshRate;
