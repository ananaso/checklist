import 'package:checklist/edit_checklist.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class _Store implements ChecklistStore {
  _Store(this.titles);

  final List<String> titles;
  List<String>? saved;

  /// The items list 2, which list 1 inherits from, has; none means no link.
  List<String> inherited = [];

  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) =>
      Stream.value([
        if (id == 1 && inherited.isNotEmpty)
          ChecklistSection(
            Checklist(
              id: 2,
              createdAt: DateTime(2026),
              title: 'Toiletries',
              isFavorite: false,
            ),
            _items(2, inherited),
          ),
      ]);

  @override
  Future<List<ChecklistItem>> getChecklistItems(int checklistId) async =>
      _items(checklistId, checklistId == 1 ? titles : inherited);

  List<ChecklistItem> _items(int checklistId, List<String> titles) => [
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
  ) async {
    final titles = [for (final item in items) item.title];
    if (checklistId == 1) {
      saved = titles;
    } else {
      inherited = titles;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Store store;

  Future<void> start(
    WidgetTester tester, [
    List<String> titles = const ['Tent', 'Stove'],
  ]) async {
    store = _Store(titles);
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

  group('text typed to insert but not submitted', () {
    Future<void> typeOnly(WidgetTester tester, String text) async {
      tester.testTextInput.enterText(text);
      await tester.pump();
    }

    testWidgets('is saved where its field is', (tester) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      expect(await save(tester), ['Tent', 'Pegs', 'Stove']);
    });

    testWidgets('stays put when a row above is deleted', (tester) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 0, 'Delete');
      expect(find.text('Pegs'), findsOneWidget);
      expect(await save(tester), ['Pegs', 'Stove']);
    });

    testWidgets('stays put when the row below is deleted', (tester) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 1, 'Delete');
      expect(find.text('Pegs'), findsOneWidget);
      expect(await save(tester), ['Tent', 'Pegs']);
    });

    testWidgets('is added when inserting somewhere else', (tester) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 0, 'Insert above');
      await type(tester, 'Mallet');
      expect(await save(tester), ['Mallet', 'Tent', 'Pegs', 'Stove']);
    });

    testWidgets('is added when inserting below the last row', (tester) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 1, 'Insert below');
      await type(tester, 'Mallet');
      expect(await save(tester), ['Tent', 'Pegs', 'Stove', 'Mallet']);
    });

    testWidgets('stays when its own place is chosen again', (tester) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 0, 'Insert below');
      await type(tester, 'Pegs and poles');
      expect(await save(tester), ['Tent', 'Pegs and poles', 'Stove']);
    });

    testWidgets('survives undo', (tester) async {
      await start(tester);
      await choose(tester, 0, 'Delete');
      await choose(tester, 0, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await tester.tap(find.byTooltip('Undo'));
      await tester.pumpAndSettle();
      expect(await save(tester), ['Tent', 'Pegs', 'Stove']);
    });

    testWidgets('returns to its place when undoing and redoing', (
      tester,
    ) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 1, 'Delete');
      for (final button in ['Undo', 'Redo', 'Undo']) {
        await tester.tap(find.byTooltip(button));
        await tester.pumpAndSettle();
      }
      expect(await save(tester), ['Tent', 'Pegs', 'Stove']);
    });

    testWidgets('leaves focus alone when scrolled back to', (tester) async {
      await start(tester, [for (var i = 0; i < 60; i++) 'Item $i']);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      final list = find.byType(Scrollable).first;
      await tester.drag(list, const Offset(0, -3000));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextField, 'New item'));
      await tester.pumpAndSettle();
      await tester.drag(list, const Offset(0, 3000));
      await tester.pumpAndSettle();
      await type(tester, 'Mallet');
      expect((await save(tester))!.last, 'Mallet');
    });

    /// Moves a row as dragging its handle would.
    Future<void> move(WidgetTester tester, int from, int to) async {
      tester
          .widget<ReorderableListView>(find.byType(ReorderableListView))
          .onReorderItem!(from, to);
      await tester.pumpAndSettle();
    }

    for (final (action, row, moved, to, expected) in [
      ('Insert below', 0, 0, 2, ['Stove', 'Lamp', 'Tent', 'Pegs']),
      ('Insert below', 0, 1, 2, ['Tent', 'Pegs', 'Lamp', 'Stove']),
      ('Insert above', 1, 1, 0, ['Pegs', 'Stove', 'Tent', 'Lamp']),
      ('Insert above', 1, 0, 2, ['Pegs', 'Stove', 'Lamp', 'Tent']),
    ]) {
      testWidgets('$action row $row follows it when row $moved moves', (
        tester,
      ) async {
        await start(tester, ['Tent', 'Stove', 'Lamp']);
        await choose(tester, row, action);
        await typeOnly(tester, 'Pegs');
        await move(tester, moved, to);
        expect(await save(tester), expected);
      });
    }

    testWidgets('below a deleted row moves below the one above', (
      tester,
    ) async {
      await start(tester, ['Tent', 'Stove', 'Lamp']);
      await choose(tester, 1, 'Insert below');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 1, 'Delete');
      await move(tester, 0, 1);
      expect(await save(tester), ['Lamp', 'Tent', 'Pegs']);
    });

    testWidgets('below the only row above stays at the top', (tester) async {
      await start(tester);
      await choose(tester, 0, 'Insert below');
      await typeOnly(tester, 'Pegs');
      await choose(tester, 0, 'Delete');
      expect(await save(tester), ['Pegs', 'Stove']);
    });

    testWidgets('keeps its place through a run below a row and undo', (
      tester,
    ) async {
      await start(tester, ['Tent', 'Stove', 'Lamp']);
      await choose(tester, 0, 'Insert below');
      await type(tester, 'Pegs');
      await type(tester, 'Mallet');
      await typeOnly(tester, 'Rope');
      await tester.tap(find.byTooltip('Undo'));
      await tester.pumpAndSettle();
      expect(await save(tester), ['Tent', 'Pegs', 'Rope', 'Stove', 'Lamp']);
    });

    testWidgets('asks before being discarded', (tester) async {
      await start(tester);
      await choose(tester, 1, 'Insert above');
      await typeOnly(tester, 'Pegs');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
    });
  });

  testWidgets('tap targets are big enough', (tester) async {
    final semantics = tester.ensureSemantics();
    await start(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('shows inherited items, collapsed at first', (tester) async {
    await start(tester);
    expect(find.text('This list'), findsNothing);

    store.inherited = ['Soap'];
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(
        value: store,
        child: const MaterialApp(home: EditChecklist(checklistId: 1)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('From Toiletries'), findsOneWidget);
    expect(find.text('1 item'), findsOneWidget);
    expect(find.text('Soap'), findsNothing);
    await tester.tap(find.text('From Toiletries'));
    await tester.pumpAndSettle();
    expect(find.text('Soap'), findsOneWidget);
    // Only the list's own rows can be changed here.
    expect(find.byTooltip('Item options'), findsNWidgets(2));
    expect(await save(tester), ['Tent', 'Stove']);
  });

  testWidgets('keeps the draft while a source list is edited', (tester) async {
    store = _Store(['Tent'])..inherited = ['Soap'];
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(
        value: store,
        child: const MaterialApp(home: EditChecklist(checklistId: 1)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Pegs');

    await tester.tap(find.byTooltip('Edit Toiletries'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Changes to Toiletries show in every list that inherits from it.',
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), 'Razor');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.inherited, ['Soap', 'Razor']);
    expect(store.saved, isNull);
    expect(find.text('2 items'), findsOneWidget);
    expect(await save(tester), ['Tent', 'Pegs']);
  });
}
