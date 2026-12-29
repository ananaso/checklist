import 'package:checklist/checklist_dialogs.dart';
import 'package:checklist/inheritance.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _titles = {
  1: 'Ride',
  2: 'Base cycling',
  3: 'Outdoor cycling',
  4: 'Lights',
};

Checklist _checklist(int id) => Checklist(
  id: id,
  createdAt: DateTime(2026),
  title: _titles[id]!,
  isFavorite: false,
);

/// "Outdoor cycling" inherits from "Base cycling"; "Ride" from [parents].
class _Store implements ChecklistStore {
  _Store(this.parents);

  final List<int> parents;
  List<int>? saved;

  @override
  Stream<List<Checklist>> watchChecklists() =>
      Stream.value([for (final id in _titles.keys) _checklist(id)]);

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  Future<Set<int>> getDescendantIds(int id) async => {};

  @override
  Future<Map<int, List<int>>> getParentLinks() async => {
    1: parents,
    3: [2],
  };

  @override
  Future<void> setChecklistParents(int childId, List<int> parentIds) async {
    saved = parentIds;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_Store> open(WidgetTester tester, List<int> parents) async {
    final store = _Store(parents);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  editChecklistParents(context, store, _checklist(1)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return store;
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  CheckboxListTile box(WidgetTester tester, String title) =>
      tester.widget(find.widgetWithText(CheckboxListTile, title));

  test('inheritedIds follows the order sections show', () {
    final links = {
      3: [2, 1],
      2: [1],
    };
    expect(inheritedIds([4, 3], links), [4, 1, 2, 3]);
    expect(includedVia([3, 2], links), {1: 3, 2: 3});
  });

  test('lists in a cycle are not reported as including themselves', () {
    final links = {
      1: [2],
      2: [1],
    };
    expect(inheritedIds([1], links), [2, 1]);
    expect(includedVia([1], links), {2: 1});
  });

  testWidgets('a list brought in by a chosen one cannot be picked', (
    tester,
  ) async {
    final store = await open(tester, []);
    expect(find.text('Includes Base cycling'), findsOneWidget);
    expect(box(tester, 'Base cycling').onChanged, isNotNull);

    await tap(tester, 'Outdoor cycling');

    expect(find.text('Included via Outdoor cycling'), findsOneWidget);
    expect(box(tester, 'Base cycling').onChanged, isNull);
    expect(find.text('Remove it'), findsNothing);
    await tap(tester, 'Save');
    expect(store.saved, [3]);
  });

  testWidgets('picking the including list second offers to drop the first', (
    tester,
  ) async {
    final store = await open(tester, []);
    await tap(tester, 'Base cycling');
    await tap(tester, 'Outdoor cycling');

    expect(
      find.text('Base cycling is already included through another list.'),
      findsOneWidget,
    );
    // Base cycling comes first either way.
    expect(find.textContaining('changes the order'), findsNothing);
    await tap(tester, 'Remove it');
    await tap(tester, 'Save');
    expect(store.saved, [3]);
  });

  testWidgets('says how removing a redundant link reorders sections', (
    tester,
  ) async {
    final store = await open(tester, [2, 4, 3]);

    expect(
      find.text(
        'Removing it changes the order of sections to: '
        'Lights, Base cycling, Outdoor cycling.',
      ),
      findsOneWidget,
    );
    // Nothing is removed unless asked.
    await tap(tester, 'Save');
    expect(store.saved, [2, 4, 3]);
  });
}
