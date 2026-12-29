import 'package:checklist/app.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

Checklist _checklist(int id, {bool favorite = false}) => Checklist(
  id: id,
  createdAt: DateTime(2026),
  title: 'List $id',
  isFavorite: favorite,
  groupId: 1,
);

/// "Travel" holds five lists, two of them favorites.
class _Store implements ChecklistStore {
  @override
  Stream<List<Checklist>> watchChecklists() => Stream.value([
    for (var id = 1; id <= 5; id++) _checklist(id, favorite: id <= 2),
  ]);

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([
    ChecklistGroup(
      id: 1,
      createdAt: DateTime(2026),
      title: 'Travel',
      isCollapsed: false,
    ),
  ]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a group counts the lists shown under it, not favorites', (
    tester,
  ) async {
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(
        value: _Store(),
        child: const ChecklistApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Travel (3)'), findsOneWidget);
  });
}
