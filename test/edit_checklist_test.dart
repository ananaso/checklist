import 'package:checklist/edit_checklist.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class _Store implements ChecklistStore {
  _Store(this.titles);

  final List<String> titles;
  List<String>? saved;

  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) =>
      Stream.value([]);

  @override
  Future<List<ChecklistItem>> getChecklistItems(int checklistId) async => [
    for (final (i, title) in titles.indexed)
      ChecklistItem(
        id: i,
        createdAt: DateTime(2026),
        checklistId: checklistId,
        title: title,
        position: i,
      ),
  ];

  @override
  Future<void> saveChecklistItems(
    int checklistId,
    List<({int? id, String title})> items,
  ) async => saved = [for (final item in items) item.title];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Store store;

  Future<void> start(WidgetTester tester) async {
    store = _Store(['Tent', 'Stove']);
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(
        value: store,
        child: const MaterialApp(home: EditChecklist(checklistId: 1)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, int row, String action) async {
    await tester.tap(find.byTooltip('Item options').at(row));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  /// Types into whichever field has focus, as a keyboard would.
  Future<void> type(WidgetTester tester, String text) async {
    tester.testTextInput.enterText(text);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  Future<List<String>?> save(WidgetTester tester) async {
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    return store.saved;
  }

  testWidgets('inserts a run of items above a row', (tester) async {
    await start(tester);
    await choose(tester, 1, 'Insert above');
    await type(tester, 'Pegs');
    await type(tester, 'Mallet');
    expect(await save(tester), ['Tent', 'Pegs', 'Mallet', 'Stove']);
  });

  testWidgets('inserts below a row', (tester) async {
    await start(tester);
    await choose(tester, 0, 'Insert below');
    await type(tester, 'Pegs');
    expect(await save(tester), ['Tent', 'Pegs', 'Stove']);
  });

  testWidgets('inserting below the last row uses New item', (tester) async {
    await start(tester);
    await choose(tester, 1, 'Insert below');
    await type(tester, 'Pegs');
    expect(await save(tester), ['Tent', 'Stove', 'Pegs']);
  });

  testWidgets('takes focus from the New item field', (tester) async {
    await start(tester);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await choose(tester, 0, 'Insert above');
    await type(tester, 'Pegs');
    expect(await save(tester), ['Pegs', 'Tent', 'Stove']);
  });

  testWidgets('deletes a row, which can be undone', (tester) async {
    await start(tester);
    await choose(tester, 0, 'Delete');
    expect(find.text('Tent'), findsNothing);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Tent'), findsOneWidget);
  });

  testWidgets('tap targets are big enough', (tester) async {
    final semantics = tester.ensureSemantics();
    await start(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  });
}
