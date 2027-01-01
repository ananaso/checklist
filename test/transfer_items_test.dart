import 'dart:async';

import 'package:checklist/checked_items.dart';
import 'package:checklist/checklist_screen.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

Checklist _checklist(int id, String title) => Checklist(
  id: id,
  createdAt: DateTime(2026),
  title: title,
  isFavorite: false,
);

ChecklistItem _item(int id, int listId, String title) => ChecklistItem(
  id: id,
  createdAt: DateTime(2026),
  checklistId: listId,
  title: title,
  position: id,
);

final _base = _checklist(1, 'Base');
final _ride = _checklist(2, 'Ride');
final _other = _checklist(3, 'Other');

/// "Ride" inherits "Bib" from "Base" and has two items of its own.
class _Store implements ChecklistStore {
  final _own = [_item(2, 2, 'Helmet'), _item(3, 2, 'Pump')];

  ({int toId, Set<int> itemIds, bool copy})? transferred;
  ItemTransfer? undone;

  @override
  Stream<List<Checklist>> watchChecklists() =>
      Stream.value([_base, _ride, _other]);

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  Future<Map<int, List<int>>> getParentLinks() async => {
    2: [1],
  };

  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) =>
      Stream.value([
        ChecklistSection(_base, [_item(1, 1, 'Bib')]),
        ChecklistSection(_ride, _own),
      ]);

  final _checkWatches = <MultiStreamController<Set<int>>>[];

  /// Checks [itemIds], as another device would.
  void check(Set<int> itemIds) {
    for (final watch in _checkWatches) {
      watch.add(itemIds);
    }
  }

  @override
  Stream<Set<int>> watchCheckedItemIds(int checklistId) =>
      Stream.multi((watch) {
        _checkWatches.add(watch);
        watch.add({});
      });

  @override
  Future<void> setItemChecked(
    int checklistId,
    int itemId,
    bool checked,
  ) async {}

  @override
  Future<List<ChecklistItem>> getChecklistItems(int checklistId) async => _own;

  @override
  Future<ItemTransfer> transferItems(
    int fromId,
    int toId,
    Set<int> itemIds, {
    required bool copy,
  }) async {
    transferred = (toId: toId, itemIds: itemIds, copy: copy);
    return ItemTransfer(
      fromId: fromId,
      toId: toId,
      copy: copy,
      items: [for (final id in itemIds) (id: id, index: 0)],
    );
  }

  @override
  Future<void> undoTransfer(ItemTransfer transfer) async => undone = transfer;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Store store;

  Future<void> open(WidgetTester tester) async {
    store = _Store();
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(
        value: store,
        child: MaterialApp(
          home: ChecklistScreen(checklist: _ride, onDeleted: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String item) async {
    await tester.longPress(find.text(item));
    await tester.pumpAndSettle();
  }

  testWidgets('a long press selects, and only own items', (tester) async {
    await open(tester);
    await select(tester, 'Bib');
    expect(find.byTooltip('Move to list'), findsNothing);

    await select(tester, 'Helmet');
    expect(find.text('1 selected'), findsOneWidget);
    await tap(tester, find.text('Bib'));
    await tap(tester, find.text('Pump'));
    expect(find.text('2 selected'), findsOneWidget);

    await tap(tester, find.byTooltip('Stop selecting'));
    expect(find.byType(Checkbox), findsNWidgets(3));
  });

  testWidgets('a selected item stays shown when checked elsewhere', (
    tester,
  ) async {
    checkedItems.value = CheckedItems.hidden;
    addTearDown(() => checkedItems.value = CheckedItems.inPlace);
    await open(tester);
    await select(tester, 'Helmet');
    store.check({2, 3});
    await tester.pumpAndSettle();
    expect(find.text('Helmet'), findsOneWidget);
    expect(find.text('Pump'), findsNothing);

    await tap(tester, find.text('Helmet'));
    expect(find.text('Helmet'), findsNothing);
  });

  testWidgets('back ends selecting', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Select items'));
    expect(find.text('0 selected'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNWidgets(3));
  });

  testWidgets('a move off the list warns first, and can be undone', (
    tester,
  ) async {
    await open(tester);
    await select(tester, 'Helmet');
    await tap(tester, find.byTooltip('Move to list'));
    await tap(tester, find.text('Other'));
    expect(find.textContaining('no longer show here'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(store.transferred, isNull);
    expect(find.text('1 selected'), findsOneWidget);

    await tap(tester, find.byTooltip('Move to list'));
    await tap(tester, find.text('Other'));
    await tap(tester, find.text('Move'));
    expect(store.transferred!.toId, 3);
    expect(store.transferred!.itemIds, {2});
    expect(find.text('Moved "Helmet" to "Other"'), findsOneWidget);
    expect(find.text('1 selected'), findsNothing);

    await tap(tester, find.text('Undo'));
    expect(store.undone!.toId, 3);
  });

  testWidgets('a move to an inherited list, or a copy, does not warn', (
    tester,
  ) async {
    await open(tester);
    await select(tester, 'Helmet');
    await tap(tester, find.byTooltip('Move to list'));
    expect(find.text('Items still show here'), findsOneWidget);
    await tap(tester, find.text('Base').last);
    expect(store.transferred!.toId, 1);

    await select(tester, 'Pump');
    await tap(tester, find.byTooltip('Copy to list'));
    expect(find.text('Copies will show twice here'), findsOneWidget);
    await tap(tester, find.text('Other'));
    expect(store.transferred!.copy, isTrue);
    expect(find.text('Copied "Pump" to "Other"'), findsOneWidget);
  });
}
