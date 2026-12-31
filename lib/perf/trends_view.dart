/// The server's side of the Performance screen: what got slower, and how each
/// timing has moved.
library;

import 'package:material_ui/material_ui.dart';

import 'history.dart';

const _names = {
  'startup.cold': 'Starting up, nothing cached',
  'startup.warm': 'Starting up, cached',
  'open.checklists': 'Loading the lists',
  'open.groups': 'Loading the groups',
  'open.checklistSections': 'Opening a list',
  'open.checkedItemIds': 'Loading a list\'s ticks',
  'action.setItemChecked': 'Ticking an item',
  'action.setCheckedItemIds': 'Ticking or clearing many items',
  'action.saveChecklistItems': 'Saving a list\'s items',
  'action.createChecklist': 'Creating a list',
  'action.renameChecklist': 'Renaming a list',
  'action.deleteChecklist': 'Deleting a list',
  'action.splitChecklist': 'Splitting a list',
  'action.transferItems': 'Moving or copying items',
  'action.undoTransfer': 'Undoing a move or copy',
  'action.setChecklistFavorite': 'Changing a favorite',
  'action.setChecklistGroup': 'Moving a list to a group',
  'action.setChecklistParents': 'Changing what a list inherits',
  'action.createGroup': 'Creating a group',
  'action.renameGroup': 'Renaming a group',
  'action.setGroupCollapsed': 'Opening or closing a group',
  'action.deleteGroup': 'Deleting a group',
  'action.importBackup': 'Importing',
};

/// What a metric measures, in words.
String metricName(String metric) {
  if (metric.startsWith('frames@')) {
    return 'Slow frames at ${metric.substring(7)} Hz';
  }
  return _names[metric] ?? metric;
}

String platformName(String platform) =>
    platform == 'android' ? 'Android' : 'Web';

/// A value of [metric]: milliseconds, or a share for frames.
String metricValue(String metric, num? value) {
  if (value == null) return '-';
  if (metric.startsWith('frames')) {
    return '${(value * 100).toStringAsFixed(1)}%';
  }
  return value < 1000
      ? '${value.round()} ms'
      : '${(value / 1000).toStringAsFixed(1)} s';
}

String _since(SlowdownInfo s) {
  final build = s.serverBuild == 'dev'
      ? ''
      : ', server ${s.serverBuild.substring(0, s.serverBuild.length.clamp(0, 7))}';
  return 'since version ${s.version}$build';
}

class SlowdownCard extends StatelessWidget {
  const SlowdownCard({
    super.key,
    required this.slowdown,
    required this.onAccept,
  });

  final SlowdownInfo slowdown;
  final VoidCallback onAccept;

  @override
  Widget build(BuildContext context) {
    final s = slowdown;
    final theme = Theme.of(context);
    final title = s.metric.startsWith('frames')
        ? 'Drawing is less smooth'
        : '${metricName(s.metric)} is slower';
    final colors = theme.colorScheme;
    return Card(
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: colors.onErrorContainer),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.onErrorContainer,
                ),
              ),
              Text(
                '${platformName(s.platform)} (device ${s.device}): '
                '${metricValue(s.metric, s.baseline)} → '
                '${metricValue(s.metric, s.current)}',
              ),
              Text(_since(s)),
              if (s.cause case final cause?) Text('Mostly $cause time'),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onErrorContainer,
                  ),
                  onPressed: onAccept,
                  child: const Text('Got it'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Every metric the server has, by platform.
class TrendList extends StatelessWidget {
  const TrendList({super.key, required this.trends});

  final List<TrendInfo> trends;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, trend) in trends.indexed) ...[
          if (i == 0 || trends[i - 1].platform != trend.platform)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                platformName(trend.platform),
                style: theme.textTheme.titleSmall,
              ),
            ),
          _TrendRow(trend),
        ],
      ],
    );
  }
}

class _TrendRow extends StatelessWidget {
  const _TrendRow(this.trend);

  final TrendInfo trend;

  String _figures(Map<String, num> figures) {
    final metric = trend.metric;
    if ((figures['n'] ?? 0) == 0) return 'nothing';
    if (metric.startsWith('frames')) {
      return metricValue(metric, figures['share']);
    }
    return 'p50 ${metricValue(metric, figures['p50'])} · '
        'p75 ${metricValue(metric, figures['p75'])} · '
        'p95 ${metricValue(metric, figures['p95'])}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(metricName(trend.metric)),
                Text(
                  '7 days (n=${trend.recent['n']}): ${_figures(trend.recent)}',
                  style: theme.textTheme.bodySmall,
                ),
                Text(
                  'Before: ${_figures(trend.before)}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            label:
                'Weekly: ${[for (final w in trend.weeks) metricValue(trend.metric, w)].join(', ')}',
            child: CustomPaint(
              size: const Size(64, 28),
              painter: _Sparkline(trend.weeks, theme.colorScheme.primary),
            ),
          ),
        ],
      ),
    );
  }
}

/// A small line through the weekly values, from zero, with gaps left out.
class _Sparkline extends CustomPainter {
  _Sparkline(this.values, this.color);

  final List<double?> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final highest = values.nonNulls.fold(0.0, (a, b) => a > b ? a : b);
    Offset point(int i, double value) => Offset(
      values.length < 2 ? size.width : i * size.width / (values.length - 1),
      size.height - (highest == 0 ? 0 : value / highest * size.height),
    );
    final line = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    Offset? last;
    for (final (i, value) in values.indexed) {
      if (value == null) continue;
      final next = point(i, value);
      if (last != null) canvas.drawLine(last, next, line);
      canvas.drawCircle(next, 1.5, line);
      last = next;
    }
  }

  @override
  bool shouldRepaint(_Sparkline old) =>
      old.values != values || old.color != color;
}
