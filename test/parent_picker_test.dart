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

  /// What "Ride" inherits from; another device can change it.
  List<int> parents;
  List<int>? saved;

  /// What "Outdoor cycling" inherits from; another device can change it.
  var outdoorParents = [2];

  /// The lists that exist; another device can delete some.
  Iterable<int> ids = _titles.keys;

  @override
  Stream<List<Checklist>> watchChecklists() =>
      Stream.value([for (final id in ids) _checklist(id)]);

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  Future<Set<int>> getDescendantIds(int id) async => {};

  @override
  Future<Map<int, List<int>>> getParentLinks() async => {
    1: parents,
    3: outdoorParents,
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

  test('lists in a cycle do not make each other redundant', () {
    final links = {
      1: [2],
      2: [1],
    };
    expect(inheritedIds([1], links), [2, 1]);
    expect(includedVia([1, 2], links), isEmpty);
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
    expect(find.textContaining('saving drops'), findsNothing);
    await tap(tester, 'Save');
    expect(store.saved, [3]);
  });

  testWidgets('saving drops the first pick when the second includes it', (
    tester,
  ) async {
    final store = await open(tester, []);
    await tap(tester, 'Base cycling');
    await tap(tester, 'Outdoor cycling');

    expect(
      find.text(
        'Base cycling is already included through another list, so saving '
        'drops the direct link.',
      ),
      findsOneWidget,
    );
    // Base cycling comes first either way.
    expect(find.textContaining('changes the order'), findsNothing);
    await tap(tester, 'Save');
    expect(store.saved, [3]);
  });

  testWidgets('says how dropping an existing link reorders sections', (
    tester,
  ) async {
    final store = await open(tester, [2, 4, 3]);

    expect(
      find.text(
        'That changes the order of sections to: '
        'Lights, Base cycling, Outdoor cycling.',
      ),
      findsOneWidget,
    );
    await tap(tester, 'Save');
    expect(store.saved, [4, 3]);
  });

  testWidgets('a link needed again by the time of saving is kept', (
    tester,
  ) async {
    final store = await open(tester, [2, 3]);
    store.outdoorParents = [];
    await tap(tester, 'Save');
    expect(store.saved, isNull);
    expect(store.parents, [2, 3]);
  });

  testWidgets('saving without changes saves nothing', (tester) async {
    final store = await open(tester, [2]);
    // Another device splits "Ride", which links it to a new list.
    store.parents = [2, 5];
    await tap(tester, 'Save');
    expect(store.saved, isNull);
  });

  testWidgets('saving a change keeps links added elsewhere', (tester) async {
    final store = await open(tester, [2]);
    store.parents = [2, 5];
    await tap(tester, 'Lights');
    await tap(tester, 'Save');
    expect(store.saved, unorderedEquals([2, 4, 5]));
  });

  testWidgets('an added list deleted elsewhere is left out', (tester) async {
    final store = await open(tester, []);
    await tap(tester, 'Base cycling');
    await tap(tester, 'Lights');
    store.ids = [1, 2, 3];
    await tap(tester, 'Save');
    expect(store.saved, [2]);
  });

  group('mergeParents', () {
    List<int> merge(
      List<int> before,
      List<int> after,
      List<int> current, [
      Map<int, List<int>> links = const {},
    ]) => mergeParents(
      1,
      before: before,
      after: after,
      links: {...links, 1: current},
    );

    test('gives the choice if nothing changed elsewhere', () {
      expect(merge([2, 3], [4, 3, 2], [2, 3]), [4, 3, 2]);
      expect(merge([2, 3], [2, 4, 3], [2, 3]), [2, 4, 3]);
      expect(merge([2, 3], [], [2, 3]), isEmpty);
    });

    test('gives the current links if the user changed nothing', () {
      expect(merge([2, 3], [2, 3], [5, 3]), [5, 3]);
      expect(merge([2, 3], [2, 3], [3, 2]), [3, 2]);
      expect(merge([2, 3], [2, 3], []), isEmpty);
    });

    test('combines changes', () {
      // Removed here, added there.
      expect(merge([2, 3], [3], [2, 3, 5]), [3, 5]);
      // Added here, removed there.
      expect(merge([2, 3], [2, 3, 4], [2]), [2, 4]);
      // Reordered here, added there.
      expect(merge([2, 3], [3, 2], [2, 5, 3]), [3, 2, 5]);
      // Added here, reordered there.
      expect(merge([2, 3], [2, 3, 4], [3, 2]), [3, 4, 2]);
      // Moved here, but removed there, where the others were reordered.
      expect(merge([2, 3, 4], [4, 2, 3], [3, 2]), [3, 2]);
      // Added in both.
      expect(merge([2], [2, 4], [4, 2]), [4, 2]);
    });

    test('leaves out an added list that now inherits from this one', () {
      expect(
        merge(
          [2],
          [2, 4],
          [2],
          {
            4: [3],
            3: [1],
          },
        ),
        [2],
      );
    });
  });

  testWidgets('saving drops no link the dialog did not mention', (
    tester,
  ) async {
    final store = await open(tester, [2, 3]);
    // Another device makes "Outdoor cycling" include "Lights" too, which the
    // open dialog knows nothing about.
    store.outdoorParents = [2, 4];
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Lights'));
    await tester.pumpAndSettle();
    await tap(tester, 'Save');
    expect(store.saved, [3, 4]);
  });

  testWidgets('a link stays if the list including it is removed', (
    tester,
  ) async {
    final store = await open(tester, [2, 3]);
    await tester.tap(find.byTooltip('Stop inheriting').last);
    await tester.pumpAndSettle();
    await tap(tester, 'Save');
    expect(store.saved, [2]);
  });
}
