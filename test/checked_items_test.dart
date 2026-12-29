import 'dart:async';

import 'package:checklist/app.dart';
import 'package:checklist/checked_items.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/services.dart';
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

  /// The ids whose saves fail, when not all of them do.
  final failing = <int>{};

  /// Holds back the next save's reply, as a slow connection would.
  Completer<void>? stall;

  /// What was sent, in the order it was sent.
  final sent = <bool>[];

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
    sent.add(value);
    if (stall case final reply?) {
      stall = null;
      setChecked(itemId, value);
      return reply.future;
    }
    if (!failSaves && !failing.contains(itemId)) {
      return setChecked(itemId, value);
    }
    // As the remote store does: shown at once, put back when saving fails.
    setChecked(itemId, value);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    setChecked(itemId, !value);
    throw const RemoteStoreException('Offline');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

base class _BrokenPreferences extends InMemorySharedPreferencesAsync {
  _BrokenPreferences() : super.empty();

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async => throw Exception('Storage is full');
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

    await tap(tester, find.text('Checked items'));
    await tap(tester, find.text('Leave in place'));
    await tap(tester, find.text('Save'));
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
    expect(find.text('Not saved: "Tent". Offline'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('the choice is saved and applies to every list', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Checked items'));
    await tap(tester, find.text('Hide'));
    expect(checkedItems.value, CheckedItems.inPlace);
    await tap(tester, find.text('Save'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(await SharedPreferencesAsync().getString('checkedItems'), 'hidden');

    checkedItems.value = CheckedItems.inPlace;
    await loadCheckedItems();
    expect(checkedItems.value, CheckedItems.hidden);

    // Cancel leaves the choice as it was.
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Checked items'));
    await tap(tester, find.text('Move to the bottom'));
    await tap(tester, find.text('Cancel'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(checkedItems.value, CheckedItems.hidden);
  });

  testWidgets('arrow keys select without applying', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Checked items'));
    for (final key in [LogicalKeyboardKey.tab, LogicalKeyboardKey.arrowDown]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(checkedItems.value, CheckedItems.inPlace);
    final group = tester.widget<RadioGroup<CheckedItems>>(
      find.byType(RadioGroup<CheckedItems>),
    );
    expect(group.groupValue, isNot(CheckedItems.inPlace));

    await tap(tester, find.text('Save'));
    expect(checkedItems.value, group.groupValue);
  });

  testWidgets('a choice that cannot be saved still applies', (tester) async {
    await open(tester);
    SharedPreferencesAsyncPlatform.instance = _BrokenPreferences();
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Checked items'));
    await tap(tester, find.text('Hide'));
    await tap(tester, find.text('Save'));
    expect(checkedItems.value, CheckedItems.hidden);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Undo is sent after the save it undoes', (tester) async {
    await open(tester, CheckedItems.hidden);
    final reply = store.stall = Completer<void>();
    await tap(tester, find.text('Tent'));
    await tap(tester, find.text('Undo'));
    expect(store.sent, [true]);
    reply.complete();
    await tester.pumpAndSettle();
    expect(store.sent, [true, false]);
    expect(rows(tester), all);
  });

  testWidgets('a failure stays on screen through the next tick', (
    tester,
  ) async {
    store.failing.add(10);
    await open(tester, CheckedItems.hidden);
    await tester.tap(find.text('Tent'));
    await tester.pumpAndSettle(const Duration(milliseconds: 20));
    await tap(tester, find.text('Stove'));
    expect(find.text('Not saved: "Tent". Offline'), findsOneWidget);
    expect(find.text('Checked "Stove"'), findsNothing);

    // Once it has gone, ticks offer Undo again.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Keys'));
    expect(find.text('Checked "Keys"'), findsOneWidget);
  });

  testWidgets('the last item can be scrolled clear of the message', (
    tester,
  ) async {
    await open(tester, CheckedItems.atBottom);
    tester.view.physicalSize = const Size(400, 250);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last, const Offset(0, -1000));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Tent'));
    await tester.drag(find.byType(ListView).last, const Offset(0, -1000));
    await tester.pumpAndSettle();
    final last = find.widgetWithText(CheckboxListTile, 'Tent');
    expect(
      tester.getBottomLeft(last).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(SnackBar)).dy),
    );
  });

  testWidgets('a row that moves keeps the keyboard focus', (tester) async {
    await open(tester, CheckedItems.atBottom);
    bool focused(String title) {
      final context = FocusManager.instance.primaryFocus?.context;
      return context?.findAncestorWidgetOfExactType<CheckboxListTile>()?.key ==
          tester.widget(find.widgetWithText(CheckboxListTile, title)).key;
    }

    for (var i = 0; i < 20 && !focused('Keys'); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(focused('Keys'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(store.checked, {30});
    expect(focused('Keys'), isTrue);
  });

  test('an unknown saved choice is ignored', () async {
    await SharedPreferencesAsync().setString('checkedItems', 'sideways');
    await loadCheckedItems();
    expect(checkedItems.value, CheckedItems.inPlace);
  });
}
