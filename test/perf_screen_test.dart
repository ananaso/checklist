import 'package:checklist/checklists_screen.dart';
import 'package:checklist/perf/history.dart';
import 'package:checklist/perf/perf_screen.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class _EmptyStore implements ChecklistStore {
  @override
  Stream<List<Checklist>> watchChecklists() => Stream.value([]);

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final accepted = <int>[];
  late PerfHistory history;

  setUp(() {
    accepted.clear();
    history = PerfHistory(
      load: () async => {
        'slowdowns': [
          if (accepted.isEmpty)
            {
              'id': 7,
              'platform': 'android',
              'device': 'ab12',
              'metric': 'action.setItemChecked',
              'baseline': 180.0,
              'current': 420.0,
              'version': '2.1.0',
              'serverBuild': 'dev',
              'cause': 'server',
            },
        ],
        'trends': [
          {
            'platform': 'android',
            'metric': 'frames@120',
            'recent': {'n': 100, 'share': 0.031},
            'before': {'n': 0},
            'weeks': [null, 0.02, null, 0.031],
          },
        ],
      },
      accept: (id) async => accepted.add(id),
    );
  });

  Widget app(Widget home) => MultiProvider(
    providers: [
      Provider<ChecklistStore>.value(value: _EmptyStore()),
      ChangeNotifierProvider.value(value: history),
    ],
    child: MaterialApp(home: home),
  );

  bool dotShown(WidgetTester tester) => tester
      .widgetList<Badge>(find.byType(Badge))
      .any((badge) => badge.isLabelVisible);

  testWidgets('a dot marks the menu while something is slower', (tester) async {
    await tester.pumpWidget(app(const ChecklistsScreen()));
    await tester.pumpAndSettle();
    expect(dotShown(tester), isFalse);

    await history.refresh();
    await tester.pumpAndSettle();
    expect(dotShown(tester), isTrue);
    expect(find.byTooltip('More (slowdown found)'), findsOneWidget);

    await history.acknowledge(7);
    await tester.pumpAndSettle();
    expect(dotShown(tester), isFalse);
  });

  testWidgets('the screen explains it, and "Got it" clears it', (tester) async {
    await tester.pumpWidget(app(const PerfScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Ticking an item is slower'), findsOneWidget);
    expect(find.text('Android (device ab12): 180 ms → 420 ms'), findsOneWidget);
    expect(find.text('Mostly server time'), findsOneWidget);
    expect(find.text('Slow frames at 120 Hz'), findsOneWidget);
    expect(find.text('7 days (n=100): 3.1%'), findsOneWidget);

    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(accepted, [7]);
    expect(find.text('Ticking an item is slower'), findsNothing);
  });
}
