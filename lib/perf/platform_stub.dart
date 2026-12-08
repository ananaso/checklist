/// Browser-only measurement helpers; nothing to measure outside the browser.
library;

/// The clock for [PerfRecorder]: null uses its own stopwatch.
double Function()? get perfClock => null;

/// Facts about the browser and how the page loaded.
Map<String, Object?> browserInfo() => const {};

/// Makes `window.checklistPerf()` return the report and
/// `window.checklistPerfReset()` clear it, for tools and the browser console.
void exposePerfHooks(String Function() report, void Function() reset) {}

/// Puts [text] on the clipboard.
Future<void> copyToClipboard(String text) async {}
