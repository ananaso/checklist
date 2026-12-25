import 'dart:async';

import 'package:checklist/app.dart';
import 'package:checklist/checklist_screen.dart';
import 'package:checklist/edit_checklist.dart';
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

class _Store implements ChecklistStore {
  final _changes = StreamController<List<Checklist>>.broadcast();
  var lists = [_checklist(1, 'Camping'), _checklist(2, 'Chores')];
  var failItems = false;

  void change(List<Checklist> next) => _changes.add(lists = next);

  @override
  Stream<List<Checklist>> watchChecklists() async* {
    yield lists;
    yield* _changes.stream;
  }

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) =>
      Stream.value([
        ChecklistSection(lists.firstWhere((c) => c.id == id), [
          ChecklistItem(
            id: id * 10,
            createdAt: DateTime(2026),
            checklistId: id,
            title: 'Item of $id',
            position: 0,
          ),
        ]),
      ]);

  @override
  Stream<Set<int>> watchCheckedItemIds(int checklistId) =>
      Stream.value({checklistId * 10});

  @override
  Future<List<ChecklistItem>> getChecklistItems(int checklistId) async {
    if (failItems) throw const RemoteStoreException('Offline');
    return (await watchChecklistSections(checklistId).first).single.items;
  }

  @override
  Future<Set<int>> getCheckedItemIds(int checklistId) async => {
    checklistId * 10,
  };

  @override
  Future<void> setCheckedItemIds(int checklistId, Set<int> itemIds) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _phone = Size(400, 800);
const _desktop = Size(1200, 800);

void main() {
  late _Store store;

  Future<void> start(WidgetTester tester, Size size) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    store = _Store();
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(value: store, child: const ChecklistApp()),
    );
    await tester.pumpAndSettle();
  }

  Future<void> resize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  final lists = find.text('Checklists');
  final button = find.byType(FloatingActionButton);

  testWidgets('a narrow window opens a list over the others', (tester) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));
    expect(find.text('Item of 1'), findsOneWidget);
    expect(lists, findsNothing);
    expect(button, findsNothing);

    await tap(tester, find.byType(BackButton));
    expect(find.byType(ChecklistScreen), findsNothing);
    expect(lists, findsOneWidget);
    expect(button, findsOneWidget);
  });

  testWidgets('the system back button closes the list', (tester) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(ChecklistScreen), findsNothing);
    expect(lists, findsOneWidget);
  });

  testWidgets('a wide window opens a list beside the others', (tester) async {
    await start(tester, _desktop);
    expect(find.text('Select a checklist'), findsOneWidget);
    await tap(tester, find.text('Camping'));
    expect(find.text('Item of 1'), findsOneWidget);
    expect(lists, findsOneWidget);
    expect(button, findsOneWidget);
    expect(find.byType(BackButton), findsNothing);

    await tap(tester, find.text('Chores'));
    expect(find.text('Item of 2'), findsOneWidget);
    expect(find.text('Item of 1'), findsNothing);

    await tap(tester, find.byTooltip('Uncheck all'));
    expect(find.text('Unchecked all items'), findsOneWidget);
  });

  testWidgets('resizing keeps the open list', (tester) async {
    await start(tester, _phone);
    await tap(tester, find.text('Chores'));
    for (final size in [_desktop, _phone, _desktop]) {
      await resize(tester, size);
      expect(find.byType(ChecklistScreen), findsOneWidget);
      expect(find.text('Item of 2'), findsOneWidget);
    }
    await resize(tester, _phone);
    await tap(tester, find.byType(BackButton));
    expect(lists, findsOneWidget);
  });

  testWidgets('resizing while editing keeps the draft', (tester) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));
    await tap(tester, find.byTooltip('Edit list'));
    await tester.enterText(find.byType(TextField), 'Unsaved');
    await resize(tester, _desktop);
    await resize(tester, _phone);
    expect(find.byType(EditChecklist), findsOneWidget);
    expect(find.text('Unsaved'), findsOneWidget);
  });

  testWidgets('a rename elsewhere reaches the open list', (tester) async {
    await start(tester, _desktop);
    await tap(tester, find.text('Camping'));
    store.change([_checklist(1, 'Hiking'), _checklist(2, 'Chores')]);
    await tester.pumpAndSettle();
    expect(find.text('Hiking'), findsNWidgets(2));
  });

  for (final (name, size) in [('narrow', _phone), ('wide', _desktop)]) {
    testWidgets('a deleted list closes ($name)', (tester) async {
      await start(tester, size);
      await tap(tester, find.text('Camping'));
      store.change([_checklist(2, 'Chores')]);
      await tester.pumpAndSettle();
      expect(find.byType(ChecklistScreen), findsNothing);
      expect(lists, findsOneWidget);
    });
  }

  testWidgets('the other actions are in a menu', (tester) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));
    await tap(tester, find.byTooltip('More'));
    for (final action in ['Rename', 'Inherits from…', 'Split…', 'Delete']) {
      expect(find.text(action), findsOneWidget);
    }
  });

  for (final (name, size) in [('narrow', _phone), ('wide', _desktop)]) {
    testWidgets('Performance takes the whole window ($name)', (tester) async {
      await start(tester, size);
      final bar = find.widgetWithText(AppBar, 'Checklists');
      await tap(
        tester,
        find.descendant(of: bar, matching: find.byTooltip('More')),
      );
      await tap(tester, find.text('Performance…'));
      expect(find.text('This session'), findsOneWidget);
      expect(button, findsNothing);
      expect(lists, findsNothing);
    });
  }

  testWidgets('the split dialog stays usable above a keyboard', (tester) async {
    await start(tester, const Size(640, 360));
    await tap(tester, find.text('Camping'));
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Split…'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 180);
    await tester.pumpAndSettle();
    final item = find.widgetWithText(CheckboxListTile, 'Item of 1').last;
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    expect(item.hitTestable(), findsOneWidget);
  });

  testWidgets('a failed load of the edit screen can be retried', (
    tester,
  ) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));
    store.failItems = true;
    await tap(tester, find.byTooltip('Edit list'));
    expect(find.text('Offline'), findsOneWidget);
    store.failItems = false;
    await tap(tester, find.text('Retry'));
    expect(find.text('Item of 1'), findsOneWidget);
    expect(find.text('Offline'), findsNothing);
  });
}
