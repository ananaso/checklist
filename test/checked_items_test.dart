import 'dart:async';

import 'package:checklist/app.dart';
import 'package:checklist/checked_items.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

Checklist _checklist(int id, String title) => Checklist(
  id: id,
  createdAt: DateTime(2026),
  title: title,
  isFavorite: false,
);

ChecklistItem _item(int id, int checklistId, String title) => ChecklistItem(
  id: id,
  createdAt: DateTime(2026),
  checklistId: checklistId,
  title: title,
  position: id,
);

/// "Camping" inherits from "Basics"; "Chores" is empty.
class _Store implements ChecklistStore {
  final camping = _checklist(1, 'Camping');
  final chores = _checklist(2, 'Chores');
  final basics = _checklist(3, 'Basics');
  final checked = <int>{};
  final _changes = StreamController<Set<int>>.broadcast();
  var failSaves = false;

  @override
  Stream<List<Checklist>> watchChecklists() => Stream.value([camping, chores]);

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) => Stream.value(
    id == 1
        ? [
            ChecklistSection(basics, [_item(30, 3, 'Keys')]),
            ChecklistSection(camping, [
              _item(10, 1, 'Tent'),
              _item(11, 1, 'Stove'),
            ]),
          ]
        : [],
  );

  @override
  Stream<Set<int>> watchCheckedItemIds(int checklistId) async* {
    yield {...checked};
    yield* _changes.stream;
  }

  /// A change made here or on another device.
  void setChecked(int itemId, bool value) {
    value ? checked.add(itemId) : checked.remove(itemId);
    _changes.add({...checked});
  }

  @override
  Future<void> setItemChecked(int checklistId, int itemId, bool value) async {
    if (!failSaves) return setChecked(itemId, value);
    // As the remote store does: shown at once, put back when saving fails.
    setChecked(itemId, value);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    setChecked(itemId, !value);
    throw const RemoteStoreException('Offline');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Store store;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    checkedItems.value = CheckedItems.inPlace;
    store = _Store();
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, [
    CheckedItems choice = CheckedItems.inPlace,
    String list = 'Camping',
  ]) async {
    checkedItems.value = choice;
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(value: store, child: const ChecklistApp()),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text(list));
  }

  /// The headers and items shown, top to bottom.
  List<String> rows(WidgetTester tester) {
    const names = [
      'From Basics',
      'This list',
      'Checked',
      'Keys',
      'Tent',
      'Stove',
    ];
    final shown = [
      for (final name in names)
        if (find.text(name).evaluate().isNotEmpty)
          (tester.getTopLeft(find.text(name)).dy, name),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final (_, name) in shown) name];
  }

  const all = ['From Basics', 'Keys', 'This list', 'Tent', 'Stove'];

  testWidgets('left in place by default, with nothing to undo', (tester) async {
    await open(tester);
    await tap(tester, find.text('Tent'));
    expect(store.checked, {10});
    expect(rows(tester), all);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a checked item moves to the bottom, and back', (tester) async {
    await open(tester, CheckedItems.atBottom);
    await tap(tester, find.text('Keys'));
    expect(rows(tester), ['This list', 'Tent', 'Stove', 'Checked', 'Keys']);
    expect(find.text('Checked "Keys"'), findsOneWidget);

    await tap(tester, find.text('Undo'));
    expect(store.checked, isEmpty);
    expect(rows(tester), all);
  });

  testWidgets('unchecking at the bottom can be undone', (tester) async {
    store.checked.add(10);
    await open(tester, CheckedItems.atBottom);
    await tap(tester, find.text('Tent'));
    expect(rows(tester), all);
    expect(find.text('Unchecked "Tent"'), findsOneWidget);
    await tap(tester, find.text('Undo'));
    expect(store.checked, {10});
  });

  testWidgets('a checked item is hidden, until Undo', (tester) async {
    await open(tester, CheckedItems.hidden);
    await tap(tester, find.text('Stove'));
    expect(rows(tester), ['From Basics', 'Keys', 'This list', 'Tent']);
    await tap(tester, find.text('Undo'));
    expect(rows(tester), all);
  });

  testWidgets('everything hidden says so', (tester) async {
    store.checked.addAll([30, 10]);
    await open(tester, CheckedItems.hidden);
    await tap(tester, find.text('Stove'));
    expect(find.text('All done'), findsOneWidget);
    expect(find.text('No items yet'), findsNothing);

    await tap(tester, find.text('Checked items…'));
    await tap(tester, find.text('Leave in place'));
    expect(rows(tester), all);
  });

  testWidgets('an empty list is not all done', (tester) async {
    await open(tester, CheckedItems.hidden, 'Chores');
    expect(find.text('No items yet'), findsOneWidget);
    expect(find.text('All done'), findsNothing);
  });

  testWidgets('a change from elsewhere moves the item quietly', (tester) async {
    await open(tester, CheckedItems.hidden);
    store.setChecked(10, true);
    await tester.pumpAndSettle();
    expect(find.text('Tent'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('Undo works after leaving the list', (tester) async {
    await open(tester, CheckedItems.hidden);
    await tap(tester, find.text('Tent'));
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('Undo'));
    expect(store.checked, isEmpty);
  });

  testWidgets('a failed save puts the item back and says so', (tester) async {
    store.failSaves = true;
    await open(tester, CheckedItems.hidden);
    await tester.tap(find.text('Tent'));
    await tester.pumpAndSettle(const Duration(milliseconds: 20));
    expect(rows(tester), all);
    expect(find.text('Not saved. Offline'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('the choice is saved and applies to every list', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Checked items…'));
    await tap(tester, find.text('Hide'));
    expect(find.byType(SimpleDialog), findsNothing);
    expect(await SharedPreferencesAsync().getString('checkedItems'), 'hidden');

    checkedItems.value = CheckedItems.inPlace;
    await loadCheckedItems();
    expect(checkedItems.value, CheckedItems.hidden);

    // Tapping the current choice closes the dialog too.
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Checked items…'));
    await tap(tester, find.text('Hide'));
    expect(find.byType(SimpleDialog), findsNothing);
    expect(checkedItems.value, CheckedItems.hidden);
  });

  test('an unknown saved choice is ignored', () async {
    await SharedPreferencesAsync().setString('checkedItems', 'sideways');
    await loadCheckedItems();
    expect(checkedItems.value, CheckedItems.inPlace);
  });
}
