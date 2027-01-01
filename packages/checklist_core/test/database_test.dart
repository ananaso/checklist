import 'dart:convert';

import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_core/protocol.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Renders sections as "List: item, item" strings, in order.
List<String> shape(List<ChecklistSection> sections) => [
  for (final s in sections)
    '${s.source.title}: ${s.items.map((i) => i.title).join(', ')}',
];

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<Checklist> list(String title, [List<String> items = const []]) async {
    final checklist = await db.createChecklist(title);
    await db.replaceChecklistItems(checklist.id, items);
    return checklist;
  }

  Future<List<String>> view(Checklist checklist) async =>
      shape(await db.watchChecklistSections(checklist.id).first);

  test(
    'a checklist is created in a group and inheriting from others',
    () async {
      final group = await db.createGroup('Sport');
      final base = await list('Base', ['Bib shorts']);
      final lights = await list('Lights', ['Rear light']);

      final ride = await db.createChecklist(
        'Ride',
        groupId: group.id,
        parentIds: [lights.id, base.id],
      );

      expect(ride.groupId, group.id);
      expect(await view(ride), [
        'Lights: Rear light',
        'Base: Bib shorts',
        'Ride: ',
      ]);
    },
  );

  test('nothing is created if a parent or the group is gone', () async {
    final base = await list('Base');
    await expectLater(
      db.createChecklist('Ride', parentIds: [base.id, 99]),
      throwsA(anything),
    );
    await expectLater(
      db.createChecklist('Ride', groupId: 99),
      throwsA(anything),
    );
    expect((await db.watchChecklists().first).map((c) => c.title), ['Base']);
    expect(await db.getParentLinks(), isEmpty);
  });

  test('a new group is created along with its first checklist', () async {
    final ride = await db.createChecklist('Ride', newGroupTitle: 'Sport');

    final group = (await db.watchGroups().first).single;
    expect(group.title, 'Sport');
    expect(ride.groupId, group.id);
  });

  test('a failed create leaves no new group behind', () async {
    await expectLater(
      db.createChecklist('Ride', newGroupTitle: 'Sport', parentIds: [99]),
      throwsA(anything),
    );
    expect(await db.watchGroups().first, isEmpty);
    expect(await db.watchChecklists().first, isEmpty);
  });

  test('changes alter only the queries they say they affect', () async {
    final group = await db.createGroup('Sport');
    final base = await list('Base', ['Bib shorts', 'Bottles']);
    final child = await list('Child', ['Helmet', 'Lights']);
    final grandchild = await list('Grandchild', ['Gloves']);
    await db.setChecklistGroup(base.id, group.id);
    await db.setChecklistParents(child.id, [base.id]);
    await db.setChecklistParents(grandchild.id, [child.id]);
    final items = await db.getChecklistItems(child.id);
    await db.setItemChecked(child.id, items.first.id, true);
    final backup = await db.exportBackup();

    // What watches of the lists [ids] and of the home screen show, by query.
    Future<Map<String, String>> snapshot(List<int> ids) async {
      Future<String> each(String method, String argument) async => jsonEncode([
        for (final id in ids)
          [
            id,
            await dispatchRpc(db, method, {argument: id}),
          ],
      ]);
      return {
        'checklists': jsonEncode(await dispatchRpc(db, 'checklists', {})),
        'groups': jsonEncode(await dispatchRpc(db, 'groups', {})),
        'checklistSections': await each('checklistSections', 'id'),
        'checkedItemIds': await each('checkedItemIds', 'checklistId'),
      };
    }

    late ItemTransfer transfer;
    final changes = <(String, Future<Object?> Function())>[
      ('createChecklist', () => db.createChecklist('New')),
      (
        'createChecklist',
        () => db.createChecklist('Newer', newGroupTitle: 'Hobbies'),
      ),
      ('renameChecklist', () => db.renameChecklist(base.id, 'Renamed')),
      ('setChecklistFavorite', () => db.setChecklistFavorite(base.id, true)),
      ('setChecklistGroup', () => db.setChecklistGroup(child.id, group.id)),
      ('createGroup', () => db.createGroup('Travel')),
      ('renameGroup', () => db.renameGroup(group.id, 'Outdoors')),
      ('setGroupCollapsed', () => db.setGroupCollapsed(group.id, true)),
      (
        'setItemChecked',
        () => db.setItemChecked(child.id, items.last.id, true),
      ),
      ('setCheckedItemIds', () => db.setCheckedItemIds(child.id, {})),
      (
        'saveChecklistItems',
        () => db.saveChecklistItems(base.id, [(id: null, title: 'Socks')]),
      ),
      ('setChecklistParents', () => db.setChecklistParents(grandchild.id, [])),
      (
        'splitChecklist',
        () => db.splitChecklist(
          child.id,
          {items.first.id},
          title: 'Split',
          direction: SplitDirection.child,
        ),
      ),
      (
        'transferItems',
        () async => transfer = await db.transferItems(base.id, child.id, {
          (await db.getChecklistItems(base.id)).single.id,
        }, copy: false),
      ),
      ('undoTransfer', () => db.undoTransfer(transfer)),
      ('deleteGroup', () => db.deleteGroup(group.id)),
      (
        'deleteChecklist',
        () => db.deleteChecklist(base.id, copyToChildren: true),
      ),
      ('importBackup', () => db.importBackup(backup)),
    ];
    expect({for (final (method, _) in changes) method}, mutatingMethods);

    for (final (method, change) in changes) {
      final ids = [for (final c in await db.watchChecklists().first) c.id];
      final before = await snapshot(ids);
      await change();
      final after = await snapshot(ids);
      final altered = {
        for (final query in after.keys)
          if (after[query] != before[query]) query,
      };
      expect(
        changeAffects[method],
        containsAll(altered),
        reason: '$method altered $altered',
      );
    }
  });

  test('a child shows its parent\'s items, then its own', () async {
    final cycling = await list('Cycling', ['Bib shorts', 'Water bottles']);
    final outdoor = await list('Outdoor cycling', ['Helmet']);
    await db.setChecklistParents(outdoor.id, [cycling.id]);

    expect(await view(outdoor), [
      'Cycling: Bib shorts, Water bottles',
      'Outdoor cycling: Helmet',
    ]);
  });

  test('edits to the base list show up in the child stream', () async {
    final cycling = await list('Cycling', ['Bib shorts']);
    final indoor = await list('Indoor cycling', ['Sweatband']);
    await db.setChecklistParents(indoor.id, [cycling.id]);

    final emissions = <List<String>>[];
    final sub = db
        .watchChecklistSections(indoor.id)
        .listen((sections) => emissions.add(shape(sections)));
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await db.replaceChecklistItems(cycling.id, ['Bib shorts', 'Water bottles']);
    await pumpEventQueue();

    expect(emissions.last, [
      'Cycling: Bib shorts, Water bottles',
      'Indoor cycling: Sweatband',
    ]);
  });

  test('parents keep their order', () async {
    final a = await list('A', ['a']);
    final b = await list('B', ['b']);
    final child = await list('Child', ['c']);

    await db.setChecklistParents(child.id, [b.id, a.id]);
    expect(await view(child), ['B: b', 'A: a', 'Child: c']);
    expect(await db.getChecklistParentIds(child.id), [b.id, a.id]);
  });

  test('grandparents come first and a shared one appears once', () async {
    final base = await list('Base', ['x']);
    final left = await list('Left', ['l']);
    final right = await list('Right', ['r']);
    final child = await list('Child', ['c']);
    await db.setChecklistParents(left.id, [base.id]);
    await db.setChecklistParents(right.id, [base.id]);
    await db.setChecklistParents(child.id, [left.id, right.id]);

    expect(await view(child), ['Base: x', 'Left: l', 'Right: r', 'Child: c']);
  });

  test('getParentLinks lists each list\'s direct parents in order', () async {
    final a = await list('A');
    final b = await list('B');
    final c = await list('C');
    await db.setChecklistParents(c.id, [b.id, a.id]);
    await db.setChecklistParents(b.id, [a.id]);

    expect(await db.getParentLinks(), {
      c.id: [b.id, a.id],
      b.id: [a.id],
    });
  });

  test('getDescendantIds finds children at every depth', () async {
    final a = await list('A');
    final b = await list('B');
    final c = await list('C');
    final other = await list('Other');
    await db.setChecklistParents(b.id, [a.id]);
    await db.setChecklistParents(c.id, [b.id]);

    expect(await db.getDescendantIds(a.id), {b.id, c.id});
    expect(await db.getDescendantIds(other.id), isEmpty);
    expect((await db.getChildren(a.id)).map((c) => c.title), ['B']);
  });

  test('deleting a base list unlinks its children by default', () async {
    final base = await list('Base', ['x']);
    final child = await list('Child', ['c']);
    await db.setChecklistParents(child.id, [base.id]);

    await db.deleteChecklist(base.id);

    expect(await view(child), ['Child: c']);
    expect(await db.getChecklistParentIds(child.id), isEmpty);
  });

  test(
    'deleting with copyToChildren keeps the items and the grandparents',
    () async {
      final root = await list('Root', ['r']);
      final base = await list('Base', ['x', 'y']);
      final child = await list('Child', ['c']);
      await db.setChecklistParents(base.id, [root.id]);
      await db.setChecklistParents(child.id, [base.id]);

      await db.deleteChecklist(base.id, copyToChildren: true);

      expect(await view(child), ['Root: r', 'Child: c, x, y']);
      expect(await db.getChecklistParentIds(child.id), [root.id]);
    },
  );

  group('checks', () {
    Future<List<ChecklistItem>> items(Checklist checklist) =>
        db.getChecklistItems(checklist.id);

    test('are kept per viewing list, even for inherited items', () async {
      final base = await list('Base', ['x']);
      final a = await list('A');
      final b = await list('B');
      await db.setChecklistParents(a.id, [base.id]);
      await db.setChecklistParents(b.id, [base.id]);
      final x = (await items(base)).single;

      await db.setItemChecked(a.id, x.id, true);

      expect(await db.getCheckedItemIds(a.id), {x.id});
      expect(await db.getCheckedItemIds(b.id), isEmpty);
      expect(await db.getCheckedItemIds(base.id), isEmpty);
    });

    test('survive reordering the parents', () async {
      final a = await list('A', ['a']);
      final b = await list('B', ['b']);
      final child = await list('Child', ['c']);
      await db.setChecklistParents(child.id, [a.id, b.id]);
      final checked = {
        (await items(a)).single.id,
        (await items(b)).single.id,
        (await items(child)).single.id,
      };
      await db.setCheckedItemIds(child.id, checked);

      await db.setChecklistParents(child.id, [b.id, a.id]);

      expect(await view(child), ['B: b', 'A: a', 'Child: c']);
      expect(await db.getCheckedItemIds(child.id), checked);
    });

    test('can be unchecked and reset for one list only', () async {
      final a = await list('A', ['x', 'y']);
      final b = await list('B', ['z']);
      final [x, y] = await items(a);
      final [z] = await items(b);
      await db.setItemChecked(a.id, x.id, true);
      await db.setItemChecked(a.id, y.id, true);
      await db.setItemChecked(b.id, z.id, true);

      await db.setItemChecked(a.id, x.id, false);
      expect(await db.getCheckedItemIds(a.id), {y.id});

      await db.setCheckedItemIds(a.id, {});
      expect(await db.getCheckedItemIds(a.id), isEmpty);
      expect(await db.getCheckedItemIds(b.id), {z.id});
    });

    test('survive saving, and removed items lose theirs', () async {
      final a = await list('A', ['x', 'y']);
      final [x, y] = await items(a);
      await db.setItemChecked(a.id, x.id, true);
      await db.setItemChecked(a.id, y.id, true);

      await db.saveChecklistItems(a.id, [
        (id: null, title: 'new'),
        (id: x.id, title: 'x renamed'),
      ]);

      expect((await items(a)).map((i) => i.title), ['new', 'x renamed']);
      expect(await db.getCheckedItemIds(a.id), {x.id});
    });

    test('on a base item disappear from its children when deleted', () async {
      final base = await list('Base', ['x']);
      final child = await list('Child');
      await db.setChecklistParents(child.id, [base.id]);
      final x = (await items(base)).single;
      await db.setItemChecked(child.id, x.id, true);

      await db.replaceChecklistItems(base.id, []);

      expect(await db.getCheckedItemIds(child.id), isEmpty);
    });

    test('on an unlinked parent\'s items are removed, down the tree', () async {
      final root = await list('Root', ['r']);
      final base = await list('Base', ['b']);
      final child = await list('Child', ['c']);
      await db.setChecklistParents(base.id, [root.id]);
      await db.setChecklistParents(child.id, [base.id]);
      final [r] = await items(root);
      final [b] = await items(base);
      final [c] = await items(child);
      for (final item in [r, b, c]) {
        await db.setItemChecked(child.id, item.id, true);
      }

      await db.setChecklistParents(base.id, []);
      expect(await db.getCheckedItemIds(child.id), {b.id, c.id});

      await db.setChecklistParents(child.id, []);
      expect(await db.getCheckedItemIds(child.id), {c.id});
    });

    test('on grandparent items are removed when the base is deleted', () async {
      final root = await list('Root', ['r']);
      final base = await list('Base', ['b']);
      final child = await list('Child', ['c']);
      await db.setChecklistParents(base.id, [root.id]);
      await db.setChecklistParents(child.id, [base.id]);
      final [r] = await items(root);
      final [c] = await items(child);
      await db.setItemChecked(child.id, r.id, true);
      await db.setItemChecked(child.id, c.id, true);

      await db.deleteChecklist(base.id);

      expect(await db.getCheckedItemIds(child.id), {c.id});
    });

    test('of grandchildren carry over to the copies too', () async {
      final base = await list('Base', ['x', 'y']);
      final child = await list('Child', ['c']);
      final grandchild = await list('Grandchild', ['g']);
      await db.setChecklistParents(child.id, [base.id]);
      await db.setChecklistParents(grandchild.id, [child.id]);
      final [x, _] = await items(base);
      await db.setItemChecked(grandchild.id, x.id, true);

      await db.deleteChecklist(base.id, copyToChildren: true);

      final copies = await items(child);
      final checked = await db.getCheckedItemIds(grandchild.id);
      expect(
        [
          for (final i in copies)
            if (checked.contains(i.id)) i.title,
        ],
        ['x'],
      );
      expect(await db.getCheckedItemIds(child.id), isEmpty);
    });

    test('carry over to the copies when a base list is deleted', () async {
      final base = await list('Base', ['x', 'y']);
      final child = await list('Child', ['c']);
      await db.setChecklistParents(child.id, [base.id]);
      final [x, _] = await items(base);
      await db.setItemChecked(child.id, x.id, true);

      await db.deleteChecklist(base.id, copyToChildren: true);

      final own = await items(child);
      final checked = await db.getCheckedItemIds(child.id);
      expect(
        [
          for (final i in own)
            if (checked.contains(i.id)) i.title,
        ],
        ['x'],
      );
    });
  });

  group('split', () {
    Future<Set<int>> ids(Checklist checklist, List<String> titles) async => {
      for (final item in await db.getChecklistItems(checklist.id))
        if (titles.contains(item.title)) item.id,
    };

    test('into a parent keeps what the list shows and its checks', () async {
      final l = await list('L', ['a', 'b', 'c', 'd']);
      final [_, b, ..._] = await db.getChecklistItems(l.id);
      await db.setItemChecked(l.id, b.id, true);

      final p = await db.splitChecklist(
        l.id,
        await ids(l, ['b', 'd']),
        title: 'P',
        direction: SplitDirection.parent,
      );

      expect(await view(l), ['P: b, d', 'L: a, c']);
      expect(await db.getChecklistParentIds(l.id), [p.id]);
      expect(await db.getCheckedItemIds(l.id), {b.id});
    });

    test(
      'into a child moves the items and prunes the list\'s checks',
      () async {
        final l = await list('L', ['a', 'b', 'c']);
        final [a, b, _] = await db.getChecklistItems(l.id);
        await db.setItemChecked(l.id, a.id, true);
        await db.setItemChecked(l.id, b.id, true);

        final c = await db.splitChecklist(
          l.id,
          await ids(l, ['b']),
          title: 'C',
          direction: SplitDirection.child,
        );

        expect(await view(l), ['L: a, c']);
        expect(await view(c), ['L: a, c', 'C: b']);
        expect(await db.getCheckedItemIds(l.id), {a.id});
        expect(await db.getCheckedItemIds(c.id), isEmpty);
      },
    );

    test('into a child re-points existing children to it', () async {
      final l = await list('L', ['a', 'b']);
      final x = await list('X', ['x']);
      await db.setChecklistParents(x.id, [l.id]);
      final [_, b] = await db.getChecklistItems(l.id);
      await db.setItemChecked(x.id, b.id, true);

      final c = await db.splitChecklist(
        l.id,
        {b.id},
        title: 'C',
        direction: SplitDirection.child,
      );

      expect(await db.getChecklistParentIds(x.id), [c.id]);
      expect(await view(x), ['L: a', 'C: b', 'X: x']);
      expect(await db.getCheckedItemIds(x.id), {b.id});
    });
  });

  group('groups', () {
    test('lists can be filed, moved and ungrouped', () async {
      final packing = await db.createGroup('Packing');
      final a = await list('A');
      await db.setChecklistGroup(a.id, packing.id);
      expect((await db.watchChecklists().first).single.groupId, packing.id);

      await db.setChecklistGroup(a.id, null);
      expect((await db.watchChecklists().first).single.groupId, isNull);
    });

    test('groups are sorted by title ignoring case', () async {
      await db.createGroup('work');
      await db.createGroup('Packing');
      expect((await db.watchGroups().first).map((g) => g.title), [
        'Packing',
        'work',
      ]);
    });

    test('renaming and collapsing a group', () async {
      final g = await db.createGroup('Pack');
      await db.renameGroup(g.id, 'Packing');
      await db.setGroupCollapsed(g.id, true);
      final saved = (await db.watchGroups().first).single;
      expect((saved.title, saved.isCollapsed), ('Packing', true));
    });

    test('deleting a group keeps its lists, ungrouped', () async {
      final g = await db.createGroup('Packing');
      final a = await list('A', ['x']);
      await db.setChecklistGroup(a.id, g.id);

      await db.deleteGroup(g.id);

      final lists = await db.watchChecklists().first;
      expect(lists.map((c) => (c.title, c.groupId)), [('A', null)]);
      expect(await view(a), ['A: x']);
    });

    test('sections label their source with its group', () async {
      final packing = await db.createGroup('Packing');
      final base = await list('Base', ['x']);
      final child = await list('Child', ['c']);
      await db.setChecklistGroup(base.id, packing.id);
      await db.setChecklistParents(child.id, [base.id]);

      Future<List<String>> labels() async => [
        for (final s in await db.watchChecklistSections(child.id).first)
          s.label,
      ];
      expect(await labels(), ['Base (Packing)', 'Child']);

      await db.renameGroup(packing.id, 'Trips');
      expect(await labels(), ['Base (Trips)', 'Child']);
    });

    test('lists in different groups can still inherit', () async {
      final packing = await db.createGroup('Packing');
      final base = await list('Base', ['x']);
      final child = await list('Child', ['c']);
      await db.setChecklistGroup(base.id, packing.id);
      await db.setChecklistParents(child.id, [base.id]);

      expect(await view(child), ['Base: x', 'Child: c']);
    });
  });

  group('backup', () {
    test('groups round-trip through a backup', () async {
      final g = await db.createGroup('Packing');
      await db.setGroupCollapsed(g.id, true);
      final a = await list('A');
      await db.setChecklistGroup(a.id, g.id);
      final json = await db.exportBackup();

      final other = AppDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      await other.importBackup(json);

      expect((await other.watchGroups().first).single.isCollapsed, isTrue);
      expect((await other.watchChecklists().first).single.groupId, g.id);
      expect(await other.exportBackup(), json);
    });

    test('imports backups made before groups existed', () async {
      await db.importBackup(
        '{"format":"checklist-backup","version":1,'
        '"checklists":[{"id":1,"title":"Old","createdAt":0}],'
        '"items":[],"parents":[],"checks":[]}',
      );
      final lists = await db.watchChecklists().first;
      expect(lists.map((c) => (c.title, c.groupId)), [('Old', null)]);
      expect(await db.watchGroups().first, isEmpty);
    });

    test('export then import into a fresh database round-trips', () async {
      final base = await list('Base', ['x', 'y']);
      final child = await list('Child', ['c']);
      await db.setChecklistParents(child.id, [base.id]);
      final [x, _] = await db.getChecklistItems(base.id);
      await db.setItemChecked(child.id, x.id, true);
      final json = await db.exportBackup();

      final other = AppDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      await other.createChecklist('Stale');
      await other.importBackup(json);

      expect(shape(await other.watchChecklistSections(child.id).first), [
        'Base: x, y',
        'Child: c',
      ]);
      expect(await other.getCheckedItemIds(child.id), {x.id});
      expect(await other.exportBackup(), json);
    });

    test('rejects bad files without touching existing data', () async {
      await list('Keep', ['a']);
      for (final bad in [
        'nope',
        '{}',
        '{"format":"checklist-backup","version":99}',
      ]) {
        await expectLater(db.importBackup(bad), throwsFormatException);
      }
      expect((await db.watchChecklists().first).map((c) => c.title), ['Keep']);
    });
  });

  group('moving and copying items', () {
    late Checklist base, ride, night, other;

    /// "Night ride" inherits from "Ride", which inherits from "Base".
    setUp(() async {
      base = await list('Base', ['Bib']);
      ride = await list('Ride', ['Helmet', 'Pump', 'Lights']);
      night = await list('Night ride', []);
      other = await list('Other', ['Map']);
      await db.setChecklistParents(ride.id, [base.id]);
      await db.setChecklistParents(night.id, [ride.id]);
    });

    Future<int> id(Checklist c, String title) async =>
        (await db.getChecklistItems(
          c.id,
        )).singleWhere((i) => i.title == title).id;

    Future<List<String>> own(Checklist c) async => [
      for (final i in await db.getChecklistItems(c.id)) i.title,
    ];

    test('a move to an inherited list keeps the item and its checks', () async {
      final helmet = await id(ride, 'Helmet');
      await db.setItemChecked(ride.id, helmet, true);
      await db.setItemChecked(night.id, helmet, true);

      final transfer = await db.transferItems(ride.id, base.id, {
        helmet,
      }, copy: false);

      expect(await own(base), ['Bib', 'Helmet']);
      expect(await own(ride), ['Pump', 'Lights']);
      expect(await db.getCheckedItemIds(ride.id), {helmet});
      expect(await db.getCheckedItemIds(night.id), {helmet});
      expect(transfer.checks, isEmpty);
    });

    test('a move elsewhere clears checks, and undo restores all', () async {
      final helmet = await id(ride, 'Helmet');
      final lights = await id(ride, 'Lights');
      await db.setItemChecked(ride.id, helmet, true);
      await db.setItemChecked(night.id, lights, true);

      final transfer = await db.transferItems(ride.id, other.id, {
        lights,
        helmet,
      }, copy: false);
      expect(await own(other), ['Map', 'Helmet', 'Lights']);
      expect(await own(ride), ['Pump']);
      expect(await db.getCheckedItemIds(ride.id), isEmpty);
      expect(await db.getCheckedItemIds(night.id), isEmpty);
      // A check made there since is dropped with the item.
      await db.setItemChecked(other.id, helmet, true);

      await db.undoTransfer(ItemTransfer.fromJson(transfer.toJson()));

      expect(await own(ride), ['Helmet', 'Pump', 'Lights']);
      expect(await own(other), ['Map']);
      expect(await db.getCheckedItemIds(ride.id), {helmet});
      expect(await db.getCheckedItemIds(night.id), {lights});
      // Back in "Ride", which "Other" doesn't show.
      expect(await db.getCheckedItemIds(other.id), isEmpty);
    });

    test('a copy is new and unchecked, and undo deletes only it', () async {
      final helmet = await id(ride, 'Helmet');
      await db.setItemChecked(ride.id, helmet, true);

      final transfer = await db.transferItems(ride.id, other.id, {
        helmet,
      }, copy: true);
      expect(await own(ride), ['Helmet', 'Pump', 'Lights']);
      expect(await own(other), ['Map', 'Helmet']);
      expect(await id(other, 'Helmet'), isNot(helmet));
      expect(await db.getCheckedItemIds(other.id), isEmpty);

      await db.undoTransfer(transfer);
      expect(await own(other), ['Map']);
      expect(await db.getCheckedItemIds(ride.id), {helmet});
    });

    test('copied items follow those left after a move', () async {
      await db.transferItems(ride.id, other.id, {
        await id(ride, 'Helmet'),
        await id(ride, 'Pump'),
      }, copy: false);
      await db.saveChecklistItems(base.id, [
        (id: await id(base, 'Bib'), title: 'Bib'),
        (id: null, title: 'Gloves'),
      ]);

      await db.deleteChecklist(base.id, copyToChildren: true);

      expect(await own(ride), ['Lights', 'Bib', 'Gloves']);
    });

    test("another list's items are ignored", () async {
      final transfer = await db.transferItems(ride.id, other.id, {
        await id(base, 'Bib'),
      }, copy: false);
      expect(transfer.items, isEmpty);
      expect(await own(base), ['Bib']);
    });

    test('undo leaves alone what has changed since', () async {
      final helmet = await id(ride, 'Helmet');
      final pump = await id(ride, 'Pump');
      final transfer = await db.transferItems(ride.id, other.id, {
        helmet,
        pump,
      }, copy: false);
      await db.saveChecklistItems(other.id, [(id: pump, title: 'Pump')]);

      await db.undoTransfer(transfer);
      expect(await own(ride), ['Pump', 'Lights']);

      final again = await db.transferItems(ride.id, other.id, {
        pump,
      }, copy: false);
      await db.deleteChecklist(ride.id);
      await db.undoTransfer(again);
      expect(await own(other), ['Pump']);
    });

    test('the server refuses a bad request', () async {
      for (final (method, args) in [
        (
          'transferItems',
          {'fromId': ride.id, 'toId': ride.id, 'itemIds': [], 'copy': false},
        ),
        ('undoTransfer', {'transfer': <String, dynamic>{}}),
      ]) {
        await expectLater(
          dispatchRpc(db, method, args),
          throwsA(isA<RpcException>()),
        );
      }
    });
  });
}
