/// Sizes and small pieces every screen shares.
library;

import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// From this window width the lists and the open checklist sit side by side.
const twoPaneWidth = 840.0;

/// The widest a column of content gets.
const maxContentWidth = 720.0;

/// [padding], plus what centers content in a space [width] wide. Given to a
/// scroll view, the whole space still scrolls.
EdgeInsets contentPadding(
  double width, [
  EdgeInsets padding = EdgeInsets.zero,
]) {
  final side = max(0.0, (width - maxContentWidth) / 2);
  return padding + EdgeInsets.symmetric(horizontal: side);
}

/// For a button that throws something away.
ButtonStyle destructiveStyle(BuildContext context) =>
    TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error);

/// Fills a space that has nothing else to show: empty, or failed.
class StatusMessage extends StatelessWidget {
  const StatusMessage({
    super.key,
    required this.icon,
    required this.title,
    this.detail,
    this.actions = const [],
  });

  final IconData icon;
  final String title;
  final String? detail;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
              Text(
                title,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              if (detail case final detail?)
                Text(
                  detail,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ...actions,
            ],
          ),
        ),
      ),
    );
  }
}
