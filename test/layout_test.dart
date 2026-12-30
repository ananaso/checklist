import 'dart:async';

import 'package:checklist/app.dart';
import 'package:checklist/checklist_screen.dart';
import 'package:checklist/edit_checklist.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/services.dart';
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
  var itemsPerList = 1;

  void change(List<Checklist> next) => _changes.add(lists = next);

  @override
  Stream<List<Checklist>> watchChecklists() async* {
    yield lists;
    yield* _changes.stream;
  }

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  var failCreate = false;

  @override
  Future<Map<int, List<int>>> getParentLinks() async => {};

  @override
  Future<Checklist> createChecklist(
    String title, {
    int? groupId,
    String? newGroupTitle,
    List<int> parentIds = const [],
  }) async {
    if (failCreate) throw const RemoteStoreException('Offline');
    final created = _checklist(3, title);
    change([...lists, created]);
    return created;
  }

  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) =>
      Stream.value([
        ChecklistSection(lists.firstWhere((c) => c.id == id), [
          for (var i = 0; i < itemsPerList; i++)
            ChecklistItem(
              id: id * 10 + i,
              createdAt: DateTime(2026),
              checklistId: id,
              title: i == 0 ? 'Item of $id' : 'Item $i of $id',
              position: i,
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

  /// Android's predictive back gesture, from the screen's edge to letting go.
  Future<void> swipeBack(WidgetTester tester) async {
    Future<void> send(String method, [double? progress]) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.backGesture.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, {
            if (progress != null) ...{
              'touchOffset': <double>[5, 300],
              'progress': progress,
              'swipeEdge': 0,
            },
          }),
        ),
        (_) {},
      );
      await tester.pump();
    }

    await send('startBackGesture', 0);
    await send('updateBackGestureProgress', 0.5);
    await send('commitBackGesture');
    await tester.pumpAndSettle();
  }

  final lists = find.text('Checklists');
  final button = find.byType(FloatingActionButton);

  /// Makes a list named "Trip", inheriting from "Camping" if [inherit].
  Future<void> create(WidgetTester tester, {bool inherit = false}) async {
    await tester.tap(find.byTooltip('New checklist'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Trip');
    if (inherit) {
      await tester.tap(find.text('Inherits from'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Camping'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
  }

  for (final (name, size) in [('narrow', _phone), ('wide', _desktop)]) {
    testWidgets('a new list with parents opens as it is ($name)', (
      tester,
    ) async {
      await start(tester, size);
      await create(tester, inherit: true);

      expect(find.byType(EditChecklist), findsNothing);
      expect(
        tester
            .widget<ChecklistScreen>(find.byType(ChecklistScreen))
            .checklist
            .title,
        'Trip',
      );
    });

    testWidgets('a new empty list opens for typing items ($name)', (
      tester,
    ) async {
      await start(tester, size);
      store.itemsPerList = 0;
      await create(tester);

      expect(find.byType(EditChecklist), findsOneWidget);
    });
  }

  testWidgets('says so when a list cannot be created', (tester) async {
    await start(tester, _phone);
    store.failCreate = true;
    await create(tester);

    expect(find.textContaining('Couldn\'t create the checklist'), findsOne);
    expect(find.byType(EditChecklist), findsNothing);
  });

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
    for (final action in [
      'Rename',
      'Inherits from',
      'Split',
      'Checked items',
      'Delete',
    ]) {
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
      await tap(tester, find.text('Performance'));
      expect(find.text('This session'), findsOneWidget);
      expect(button, findsNothing);
      expect(lists, findsNothing);
    });
  }

  testWidgets('the split dialog stays usable above a keyboard', (tester) async {
    await start(tester, const Size(640, 360));
    await tap(tester, find.text('Camping'));
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Split'));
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

  testWidgets('the back gesture closes only what is on top', (tester) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));

    await tap(tester, find.byTooltip('Edit list'));
    await swipeBack(tester);
    expect(find.byType(EditChecklist), findsNothing);
    expect(find.byType(ChecklistScreen), findsOneWidget);

    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Rename'));
    await swipeBack(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(ChecklistScreen), findsOneWidget);

    await swipeBack(tester);
    expect(find.byType(ChecklistScreen), findsNothing);
    expect(lists, findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final (name, size) in [('narrow', _phone), ('wide', _desktop)]) {
    testWidgets('an open menu covers the + button ($name)', (tester) async {
      await start(tester, size);
      await tap(tester, find.byTooltip('More').first);
      expect(button.hitTestable(), findsNothing);
    });
  }

  testWidgets('a snack bar shows once, clear of the + button', (tester) async {
    await start(tester, _desktop);
    await tap(tester, find.text('Camping'));
    await tap(tester, find.byTooltip('Uncheck all'));
    expect(find.byType(SnackBar), findsOneWidget);
    expect(
      tester.getRect(find.byType(SnackBar)).overlaps(tester.getRect(button)),
      isFalse,
    );
  });

  testWidgets('resizing keeps the open list\'s state', (tester) async {
    await start(tester, _phone);
    store.itemsPerList = 40;
    await tap(tester, find.text('Camping'));
    await tester.drag(find.text('Item 5 of 1'), const Offset(0, -500));
    await tester.pumpAndSettle();
    double offset() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(ChecklistScreen),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;
    final before = offset();
    expect(before, greaterThan(0));
    final state = tester.state(find.byType(ChecklistScreen));
    for (final size in [_desktop, _phone]) {
      await resize(tester, size);
      expect(tester.state(find.byType(ChecklistScreen)), same(state));
      expect(offset(), before);
    }
  });

  testWidgets('no item can be typed before the others load', (tester) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));
    store.failItems = true;
    await tap(tester, find.byTooltip('Edit list'));
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    store.failItems = false;
    await tap(tester, find.text('Retry'));
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
  });

  testWidgets('an empty list is ready for typing', (tester) async {
    await start(tester, _phone);
    store.itemsPerList = 0;
    await tap(tester, find.text('Camping'));
    await tap(tester, find.byTooltip('Edit list'));
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('Edit closes with an X, which asks before discarding', (
    tester,
  ) async {
    await start(tester, _phone);
    await tap(tester, find.text('Camping'));
    await tap(tester, find.byTooltip('Edit list'));
    await tester.enterText(find.byType(TextField), 'Unsaved');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tap(tester, find.byType(CloseButton));
    expect(find.text('Discard changes?'), findsOneWidget);
    await tap(tester, find.text('Discard'));
    expect(find.byType(EditChecklist), findsNothing);
    expect(find.byType(ChecklistScreen), findsOneWidget);
  });
}
