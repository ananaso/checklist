/// The mark that says something has got slower.
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'history.dart';

bool hasSlowdowns(BuildContext context) =>
    context.watch<PerfHistory?>()?.slowdowns.isNotEmpty ?? false;

/// [child] with a dot on it while [show].
class SlowdownDot extends StatelessWidget {
  const SlowdownDot({super.key, required this.show, required this.child});

  final bool show;
  final Widget child;

  @override
  Widget build(BuildContext context) => Badge(
    isLabelVisible: show,
    smallSize: 8,
    child: Semantics(label: show ? 'Slowdown found' : null, child: child),
  );
}
