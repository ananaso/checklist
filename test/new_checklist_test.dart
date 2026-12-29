import 'package:checklist/checklist_dialogs.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _titles = {1: 'Base cycling', 2: 'Outdoor cycling'};

Checklist _checklist(int id, String title) => Checklist(
  id: id,
  createdAt: DateTime(2026),
  title: title,
  isFavorite: false,
);

typedef _Created = ({String title, int? groupId, List<int> parentIds});

/// "Outdoor cycling" inherits from "Base cycling".
class _Store implements ChecklistStore {
  _Created? created;
  String? createdGroup;
  var fetches = 0;

  @override
  Stream<List<Checklist>> watchChecklists() {
    fetches++;
    return Stream.value([
      for (final e in _titles.entries) _checklist(e.key, e.value),
    ]);
  }

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  Future<Map<int, List<int>>> getParentLinks() async => {
    2: [1],
  };

  @override
  Future<ChecklistGroup> createGroup(String title) async {
    createdGroup = title;
    return ChecklistGroup(
      id: 7,
      createdAt: DateTime(2026),
      title: title,
      isCollapsed: false,
    );
  }

  @override
  Future<Checklist> createChecklist(
    String title, {
    int? groupId,
    List<int> parentIds = const [],
  }) async {
    created = (title: title, groupId: groupId, parentIds: parentIds);
    return _checklist(3, title);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Store store;
  bool? inherits;

  Future<void> open(WidgetTester tester, {bool canInherit = true}) async {
    store = _Store();
    inherits = null;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final result = await createChecklistWithDialog(
                  context,
                  store,
                  canInherit: canInherit,
                );
                inherits = result?.inherits;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> name(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
  }

  testWidgets('a plain list needs only a name', (tester) async {
    await open(tester);
    await name(tester, ' Trip ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(store.created?.title, 'Trip');
    expect(store.created?.groupId, isNull);
    expect(store.created?.parentIds, isEmpty);
    expect(inherits, isFalse);
    expect(store.fetches, 0);
  });

  testWidgets('parents are picked, leaving out redundant ones', (tester) async {
    await open(tester);
    await name(tester, 'Ride');
    await tap(tester, 'Inherits from');
    await tap(tester, 'Base cycling');
    await tap(tester, 'Outdoor cycling');
    await tap(tester, 'Done');
    expect(find.text('Outdoor cycling'), findsOneWidget);
    expect(store.created, isNull);

    await tap(tester, 'Create');
    expect(store.created?.parentIds, [2]);
    expect(inherits, isTrue);
  });

  testWidgets('a new group is made only once the list is', (tester) async {
    await open(tester);
    await name(tester, 'Ride');
    await tap(tester, 'Group');
    await tap(tester, 'New group');
    await tester.enterText(find.byType(TextField).last, 'Sport');
    await tester.tap(find.text('Create').last);
    await tester.pumpAndSettle();
    expect(find.text('Sport'), findsOneWidget);
    expect(store.createdGroup, isNull);

    await tap(tester, 'Create');
    expect(store.createdGroup, 'Sport');
    expect(store.created?.groupId, 7);
  });

  testWidgets('cancelling creates nothing', (tester) async {
    await open(tester);
    await tap(tester, 'Cancel');
    expect(store.created, isNull);
    expect(inherits, isNull);
  });

  testWidgets('with no lists yet there is nothing to inherit', (tester) async {
    await open(tester, canInherit: false);
    expect(find.text('Inherits from'), findsNothing);
    expect(find.text('Group'), findsOneWidget);
  });
}
