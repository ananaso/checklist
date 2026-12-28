import 'dart:convert';

import 'package:checklist/layout.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'history.dart';
import 'perf.dart';
import 'trends_view.dart';

/// Shows what the server has worked out from everyone's timings (slowdowns,
/// then trends), and below that what this app has measured since it started
/// (or since Reset), in the order of what's usually slow: loading, then calls,
/// then drawing. Reachable from the home screen's menu.
class PerfScreen extends StatefulWidget {
  const PerfScreen({super.key});

  @override
  State<PerfScreen> createState() => _PerfScreenState();
}

class _PerfScreenState extends State<PerfScreen> {
  late Map<String, Object?> _report = _collect();

  @override
  void initState() {
    super.initState();
    context.read<PerfHistory?>()?.refresh(force: true);
  }

  static Map<String, Object?> _collect() =>
      jsonDecode(reportJson()) as Map<String, Object?>;

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _accept(PerfHistory history, int id) async {
    try {
      await history.acknowledge(id);
    } catch (error) {
      if (mounted) _message('Failed: $error');
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: reportJson(pretty: true)));
    if (!mounted) return;
    _message('Copied report');
  }

  @override
  Widget build(BuildContext context) {
    final history = context.watch<PerfHistory?>();
    final heading = Theme.of(context).textTheme.titleLarge;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Performance'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              history?.refresh(force: true);
              setState(() => _report = _collect());
            },
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) => ListView(
          padding: contentPadding(
            constraints.maxWidth,
            const EdgeInsets.all(16),
          ),
          children: [
            if (history != null) ...[
              for (final slowdown in history.slowdowns)
                SlowdownCard(
                  slowdown: slowdown,
                  onAccept: () => _accept(history, slowdown.id),
                ),
              Text('Trends', style: heading),
              if (history.error != null)
                Text('${history.error}')
              else if (history.trends.isEmpty)
                const Text('Nothing from the server yet.'),
              TrendList(trends: history.trends),
              const Divider(height: 32),
            ],
            Text('This session', style: heading),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(onPressed: _copy, child: const Text('Copy')),
                OutlinedButton(
                  onPressed: () {
                    perf.reset();
                    setState(() => _report = _collect());
                  },
                  child: const Text('Reset'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Reset, do the thing that feels slow, then Refresh.',
              style: TextStyle(fontStyle: FontStyle.italic),
            ),
            const SizedBox(height: 16),
            SelectableText(
              summarize(_report),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

String _ms(Object? value) =>
    value is num ? '${value.toStringAsFixed(0)}ms' : '-';

String _dist(Object? value) {
  final d = value as Map<String, Object?>? ?? const {};
  if ((d['count'] as int? ?? 0) == 0) return 'none';
  return 'n=${d['count']}  p50 ${_ms(d['p50'])}  p95 ${_ms(d['p95'])}  '
      'max ${_ms(d['max'])}';
}

String _kb(Object? bytes) {
  if (bytes is! num) return '-';
  final kb = bytes / 1024;
  return kb < 10 ? '${kb.toStringAsFixed(1)}KB' : '${kb.toStringAsFixed(0)}KB';
}

/// A short plain-text version of a report (as from [reportJson]).
String summarize(Map<String, Object?> report) {
  final marks = report['marks'] as Map<String, Object?>? ?? const {};
  final browser = report['browser'] as Map<String, Object?>? ?? const {};
  final navigation = browser['navigation'] as Map<String, Object?>? ?? const {};
  final paint = browser['paint'] as Map<String, Object?>? ?? const {};
  final download = browser['download'] as Map<String, Object?>? ?? const {};
  final frames = report['frames'] as Map<String, Object?>? ?? const {};
  final fetches = report['fetches'] as Map<String, Object?>? ?? const {};
  final counters = report['counters'] as Map<String, Object?>? ?? const {};
  final rpc = report['rpc'] as Map<String, Object?>? ?? const {};
  final settle = report['settle'] as Map<String, Object?>? ?? const {};
  final b = StringBuffer();

  b.writeln('LOADING (ms since the page started)');
  b.writeln('  first paint        ${_ms(paint['first-contentful-paint'])}');
  b.writeln('  main() started     ${_ms(marks['main'])}');
  b.writeln('  first frame        ${_ms(marks['firstFrame'])}');
  b.writeln('  first data shown   ${_ms(marks['firstData'])}');
  b.writeln(
    '  downloaded         ${_kb(download['transferBytes'])} '
    '(${_kb(download['decodedBytes'])} unpacked, '
    '${download['resources'] ?? '-'} files)',
  );
  b.writeln('  page load event    ${_ms(navigation['loadEventMs'])}');

  b.writeln('\nACTIONS (tap -> change on screen)');
  b.writeln('  ${_dist(settle)}');
  final recent = settle['recent'] as List? ?? const [];
  for (final s in recent.reversed.take(5)) {
    s as Map;
    b.writeln(
      '  ${s['method']}: call ${_ms(s['callMs'])}, '
      'on screen after ${_ms(s['totalMs'])}',
    );
  }

  b.writeln('\nSERVER CALLS (round trip; "outside" = network + proxies)');
  final methods = rpc.entries.toList()
    ..sort(
      (x, y) => ((y.value as Map)['count'] as int).compareTo(
        (x.value as Map)['count'] as int,
      ),
    );
  for (final entry in methods) {
    final m = entry.value as Map<String, Object?>;
    b.writeln('  ${entry.key}');
    b.writeln('    ${_dist(m)}');
    b.writeln(
      '    server ${_ms(m['serverMeanMs'])}  '
      'outside ${_ms(m['overheadMeanMs'])}  down ${_kb(m['bytesDown'])}',
    );
  }
  b.writeln(
    '  refetches: ${fetches['count'] ?? 0}, '
    '${fetches['unchanged'] ?? 0} found nothing new, '
    '${_kb(fetches['bytesDown'])} downloaded',
  );
  b.writeln(
    '  live connection: ${counters['ws.connect'] ?? 0} connects, '
    '${counters['ws.disconnect'] ?? 0} drops, '
    '${counters['ws.changed'] ?? 0} change notices',
  );

  b.writeln('\nDRAWING (per frame; 16ms = 60fps)');
  b.writeln(
    '  frames ${frames['count']}, over 16ms ${frames['over16ms']}, '
    'over 33ms ${frames['over33ms']}',
  );
  b.writeln(
    '  slow ${frames['slow']} (longer than one refresh at '
    '${frames['refreshRate']}Hz)',
  );
  b.writeln('  total   ${_dist(frames['total'])}');
  b.writeln('  build   ${_dist(frames['build'])}');
  b.writeln('  raster  ${_dist(frames['raster'])}');

  b.writeln('\nDEVICE');
  b.writeln('  ${browser['userAgent'] ?? 'not a browser'}');
  b.writeln(
    '  ${browser['viewport']} @${browser['devicePixelRatio']}x, '
    '${browser['cores']} cores',
  );
  return b.toString();
}
