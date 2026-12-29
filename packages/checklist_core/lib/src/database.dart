import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';

import 'checklist_store.dart';
import 'tables.dart';

part 'database.g.dart';

/// One group of items in a checklist's view: the items of [source], which is
/// either the checklist itself or one of its ancestors.
class ChecklistSection {
  const ChecklistSection(this.source, this.items, [this.groupTitle]);

  final Checklist source;
  final List<ChecklistItem> items;

  /// The title of the group [source] is filed under, if any.
  final String? groupTitle;

  /// [source]'s title, with its group so same-named lists can be told apart.
  String get label =>
      groupTitle == null ? source.title : '${source.title} ($groupTitle)';

  @override
  bool operator ==(Object other) =>
      other is ChecklistSection &&
      other.source == source &&
      other.groupTitle == groupTitle &&
      const ListEquality<ChecklistItem>().equals(other.items, items);

  @override
  int get hashCode => Object.hash(source, groupTitle, Object.hashAll(items));
}

/// Which side of a checklist the list created by [AppDatabase.splitChecklist]
/// goes on.
enum SplitDirection { parent, child }

@DriftDatabase(
  tables: [
    ChecklistGroups,
    Checklists,
    ChecklistItems,
    ChecklistParents,
    ChecklistChecks,
  ],
) // , include: {'triggers.drift'}
class AppDatabase extends _$AppDatabase implements ChecklistStore {
  /// Opens the database on [executor]. With [resetOnOpen], every table is
  /// dropped and recreated when it opens, for debug runs while iterating on
  /// the tables.
  AppDatabase(super.executor, {this.resetOnOpen = false});

  final bool resetOnOpen;

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onUpgrade: (m, from, to) async {
        if (from < 2) {
          await m.addColumn(checklists, checklists.isFavorite);
        }
        if (from < 3) {
          await m.createTable(checklistGroups);
          await m.addColumn(checklists, checklists.groupId);
        }
      },
      beforeOpen: (openingDetails) async {
        await customStatement('PRAGMA foreign_keys = ON');
        if (resetOnOpen) {
          final m = Migrator(this);
          for (final table in allTables) {
            await m.deleteTable(table.actualTableName);
            await m.createTable(table);
          }
        }
      },
    );
  }

  /// Creates a checklist titled [title] with no items of its own, inheriting
  /// from [parentIds] in order. It is filed under [groupId], or under a group
  /// created along with it if [newGroupTitle] is given. Creates nothing, the
  /// group included, if the group or a parent no longer exists.
  @override
  Future<Checklist> createChecklist(
    String title, {
    int? groupId,
    String? newGroupTitle,
    List<int> parentIds = const [],
  }) {
    return transaction(() async {
      final group = newGroupTitle == null
          ? groupId
          : (await createGroup(newGroupTitle)).id;
      final created = await into(checklists).insertReturning(
        ChecklistsCompanion.insert(title: title, groupId: Value(group)),
      );
      if (parentIds.isNotEmpty) {
        await setChecklistParents(created.id, parentIds);
      }
      return created;
    });
  }

  @override
  Future<void> renameChecklist(int id, String title) {
    return (update(checklists)..where((c) => c.id.equals(id))).write(
      ChecklistsCompanion(title: Value(title)),
    );
  }

  @override
  Future<void> setChecklistFavorite(int id, bool isFavorite) {
    return (update(checklists)..where((c) => c.id.equals(id))).write(
      ChecklistsCompanion(isFavorite: Value(isFavorite)),
    );
  }

  /// Files a checklist under [groupId], or under no group if null.
  @override
  Future<void> setChecklistGroup(int id, int? groupId) {
    return (update(checklists)..where((c) => c.id.equals(id))).write(
      ChecklistsCompanion(groupId: Value(groupId)),
    );
  }

  @override
  Future<ChecklistGroup> createGroup(String title) {
    return into(
      checklistGroups,
    ).insertReturning(ChecklistGroupsCompanion.insert(title: title));
  }

  @override
  Future<void> renameGroup(int id, String title) {
    return (update(checklistGroups)..where((g) => g.id.equals(id))).write(
      ChecklistGroupsCompanion(title: Value(title)),
    );
  }

  @override
  Future<void> setGroupCollapsed(int id, bool isCollapsed) {
    return (update(checklistGroups)..where((g) => g.id.equals(id))).write(
      ChecklistGroupsCompanion(isCollapsed: Value(isCollapsed)),
    );
  }

  /// Deletes a group; its checklists become ungrouped.
  @override
  Future<void> deleteGroup(int id) {
    return (delete(checklistGroups)..where((g) => g.id.equals(id))).go();
  }

  /// Streams all groups sorted alphabetically by title (ignoring case),
  /// re-emitting on changes.
  @override
  Stream<List<ChecklistGroup>> watchGroups() {
    return (select(checklistGroups)..orderBy([
          (g) => OrderingTerm.asc(g.title.collate(Collate.noCase)),
          (g) => OrderingTerm.asc(g.id),
        ]))
        .watch();
  }

  /// Deletes a checklist; its items and inheritance links go with it via the
  /// cascading foreign keys.
  ///
  /// Lists that inherit from it lose those items, unless [copyToChildren] is
  /// set: then each child first receives the list's own items as items of its
  /// own, and inherits from the list's parents in its place, so nothing it
  /// showed disappears.
  @override
  Future<void> deleteChecklist(int id, {bool copyToChildren = false}) {
    return transaction(() async {
      if (copyToChildren) {
        final items = await getChecklistItems(id);
        final parentIds = await getChecklistParentIds(id);
        for (final child in await getChildren(id)) {
          final existing = await getChecklistItems(child.id);
          // The child and everything below it saw these items through it.
          final viewers = [child.id, ...await getDescendantIds(child.id)];
          final checkedIds = {
            for (final viewer in viewers)
              viewer: await getCheckedItemIds(viewer),
          };
          for (final (i, item) in items.indexed) {
            final copy = await into(checklistItems).insertReturning(
              ChecklistItemsCompanion.insert(
                checklistId: child.id,
                title: item.title,
                position: existing.length + i,
              ),
            );
            // Keep their progress on items they showed before the copy.
            for (final viewer in viewers) {
              if (checkedIds[viewer]!.contains(item.id)) {
                await setItemChecked(viewer, copy.id, true);
              }
            }
          }
          final merged = <int>{};
          for (final parentId in await getChecklistParentIds(child.id)) {
            if (parentId == id) {
              merged.addAll(parentIds);
            } else {
              merged.add(parentId);
            }
          }
          await setChecklistParents(child.id, merged.toList());
        }
      }
      final descendants = await getDescendantIds(id);
      await (delete(checklists)..where((c) => c.id.equals(id))).go();
      // Lists below may have lost items inherited through this one.
      await _pruneChecks(descendants);
    });
  }

  /// Moves the items [itemIds] out of checklist [id] into a new list titled
  /// [title], and returns that list. Moved items keep their ids, so their
  /// checks survive wherever they are still shown.
  ///
  /// With [SplitDirection.parent], [id] inherits from the new list, so it and
  /// every list below it still show all their items. With
  /// [SplitDirection.child], the new list inherits from [id] and takes over the
  /// moved items; lists that inherited from [id] inherit from the new list
  /// instead, so they look the same as before. [id] itself loses the moved
  /// items.
  @override
  Future<Checklist> splitChecklist(
    int id,
    Set<int> itemIds, {
    required String title,
    required SplitDirection direction,
  }) {
    return transaction(() async {
      final items = await getChecklistItems(id);
      final moved = [
        for (final item in items)
          if (itemIds.contains(item.id)) item,
      ];
      final kept = [
        for (final item in items)
          if (!itemIds.contains(item.id)) item,
      ];
      // Fetched before the new list links in, so it isn't among them.
      final children = await getChildren(id);
      final created = await createChecklist(title);

      Future<void> place(ChecklistItem item, int listId, int position) {
        return (update(
          checklistItems,
        )..where((ci) => ci.id.equals(item.id))).write(
          ChecklistItemsCompanion(
            checklistId: Value(listId),
            position: Value(position),
          ),
        );
      }

      for (final (i, item) in moved.indexed) {
        await place(item, created.id, i);
      }
      for (final (i, item) in kept.indexed) {
        await place(item, id, i);
      }

      switch (direction) {
        case SplitDirection.parent:
          await setChecklistParents(id, [
            ...await getChecklistParentIds(id),
            created.id,
          ]);
        case SplitDirection.child:
          await setChecklistParents(created.id, [id]);
          for (final child in children) {
            // The new list inherits from [id], so linking to it alone shows
            // the same items.
            final parentIds = await getChecklistParentIds(child.id);
            await setChecklistParents(child.id, [
              for (final parentId in parentIds)
                parentId == id ? created.id : parentId,
            ]);
          }
          // The list no longer shows the moved items.
          await _pruneChecks([id]);
      }
      return created;
    });
  }

  /// The ids of the lists [id] inherits from directly, in order.
  @override
  Future<List<int>> getChecklistParentIds(int id) async {
    final rows =
        await (select(checklistParents)
              ..where((p) => p.childId.equals(id))
              ..orderBy([(p) => OrderingTerm.asc(p.position)]))
            .get();
    return [for (final row in rows) row.parentId];
  }

  @override
  Future<Map<int, List<int>>> getParentLinks() async {
    final rows = await (select(
      checklistParents,
    )..orderBy([(p) => OrderingTerm.asc(p.position)])).get();
    final links = <int, List<int>>{};
    for (final row in rows) {
      (links[row.childId] ??= []).add(row.parentId);
    }
    return links;
  }

  /// Makes [childId] inherit from exactly [parentIds], in the given order.
  @override
  Future<void> setChecklistParents(int childId, List<int> parentIds) {
    return transaction(() async {
      await (delete(
        checklistParents,
      )..where((p) => p.childId.equals(childId))).go();
      await batch((b) {
        b.insertAll(checklistParents, [
          for (final (i, parentId) in parentIds.indexed)
            ChecklistParentsCompanion.insert(
              childId: childId,
              parentId: parentId,
              position: i,
            ),
        ]);
      });
      // Dropping a parent also drops its items from every list below.
      await _pruneChecks([childId, ...await getDescendantIds(childId)]);
    });
  }

  /// Removes the checks of each list in [checklistIds] on items that list no
  /// longer shows, such as those of an ancestor it stopped inheriting from.
  Future<void> _pruneChecks(Iterable<int> checklistIds) async {
    for (final id in checklistIds) {
      final visible = {
        for (final section in await _loadSections(id))
          for (final item in section.items) item.id,
      };
      await (delete(
            checklistChecks,
          )..where((c) => c.checklistId.equals(id) & c.itemId.isNotIn(visible)))
          .go();
    }
  }

  /// The lists that inherit directly from [id], sorted by title.
  @override
  Future<List<Checklist>> getChildren(int id) {
    final query =
        select(checklists).join([
            innerJoin(
              checklistParents,
              checklistParents.childId.equalsExp(checklists.id),
            ),
          ])
          ..where(checklistParents.parentId.equals(id))
          ..orderBy([
            OrderingTerm.asc(checklists.title.collate(Collate.noCase)),
          ]);
    return query.map((row) => row.readTable(checklists)).get();
  }

  /// Every list that inherits from [id], directly or through other lists.
  /// Making [id] inherit from one of these would create a cycle.
  @override
  Future<Set<int>> getDescendantIds(int id) async {
    final descendants = <int>{};
    var frontier = [id];
    while (frontier.isNotEmpty) {
      final rows = await (select(
        checklistParents,
      )..where((p) => p.parentId.isIn(frontier))).get();
      frontier = [
        for (final row in rows)
          if (descendants.add(row.childId)) row.childId,
      ];
    }
    return descendants;
  }

  /// Streams the items [id] shows, grouped by the list they come from:
  /// ancestors first (each list's own ancestors before it, parents in order,
  /// every list once), then [id]'s own items. Re-emits when any list, item, or
  /// link changes, since a base list's edits show up in its children.
  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) {
    late final StreamController<List<ChecklistSection>> controller;
    StreamSubscription<void>? subscription;
    var latest = 0;

    // Loads can overlap when changes arrive in quick succession; only the
    // newest one may emit, so a slow stale load can't overwrite fresh data.
    Future<void> emit() async {
      final request = ++latest;
      try {
        final sections = await _loadSections(id);
        if (request == latest && !controller.isClosed) controller.add(sections);
      } catch (error, stackTrace) {
        if (!controller.isClosed) controller.addError(error, stackTrace);
      }
    }

    controller = StreamController(
      onListen: () {
        emit();
        subscription = tableUpdates(
          TableUpdateQuery.onAllTables([
            checklistGroups,
            checklists,
            checklistItems,
            checklistParents,
          ]),
        ).listen((_) => emit());
      },
      onCancel: () => subscription?.cancel(),
    );
    return controller.stream;
  }

  Future<List<ChecklistSection>> _loadSections(int id) async {
    final order = <int>[];
    final visited = <int>{};
    Future<void> visit(int listId) async {
      if (!visited.add(listId)) return;
      for (final parentId in await getChecklistParentIds(listId)) {
        await visit(parentId);
      }
      order.add(listId);
    }

    await visit(id);
    final sections = <ChecklistSection>[];
    for (final listId in order) {
      final list = await (select(
        checklists,
      )..where((c) => c.id.equals(listId))).getSingleOrNull();
      // A list deleted mid-load, or the one being viewed after its deletion.
      if (list == null) continue;
      final groupId = list.groupId;
      final group = groupId == null
          ? null
          : await (select(
              checklistGroups,
            )..where((g) => g.id.equals(groupId))).getSingleOrNull();
      sections.add(
        ChecklistSection(list, await getChecklistItems(listId), group?.title),
      );
    }
    return sections;
  }

  /// Streams all checklists, favorites first, each group sorted alphabetically
  /// by title (ignoring case), re-emitting on changes.
  @override
  Stream<List<Checklist>> watchChecklists() {
    return (select(checklists)..orderBy([
          (c) => OrderingTerm.desc(c.isFavorite),
          (c) => OrderingTerm.asc(c.title.collate(Collate.noCase)),
          (c) => OrderingTerm.asc(c.id),
        ]))
        .watch();
  }

  /// Streams a checklist's items in list order, re-emitting on changes.
  Stream<List<ChecklistItem>> watchChecklistItems(int checklistId) {
    return (select(checklistItems)
          ..where((ci) => ci.checklistId.equals(checklistId))
          ..orderBy([(ci) => OrderingTerm.asc(ci.position)]))
        .watch();
  }

  /// Fetches a checklist's items once, in list order.
  @override
  Future<List<ChecklistItem>> getChecklistItems(int checklistId) {
    return (select(checklistItems)
          ..where((ci) => ci.checklistId.equals(checklistId))
          ..orderBy([(ci) => OrderingTerm.asc(ci.position)]))
        .get();
  }

  /// Replaces a checklist's items with [titles], positioned in the given order.
  /// Every item is new, so any checks on the old ones are lost.
  Future<void> replaceChecklistItems(int checklistId, List<String> titles) {
    return saveChecklistItems(checklistId, [
      for (final title in titles) (id: null, title: title),
    ]);
  }

  /// Makes a checklist's items exactly [items], in the given order. Entries
  /// with an [id] update that existing item in place, so its checks survive;
  /// entries without one are inserted. Items not listed are deleted.
  @override
  Future<void> saveChecklistItems(
    int checklistId,
    List<({int? id, String title})> items,
  ) {
    return transaction(() async {
      final keep = [
        for (final item in items)
          if (item.id != null) item.id!,
      ];
      await (delete(checklistItems)..where(
            (ci) => ci.checklistId.equals(checklistId) & ci.id.isNotIn(keep),
          ))
          .go();
      for (final (i, item) in items.indexed) {
        if (item.id == null) {
          await into(checklistItems).insert(
            ChecklistItemsCompanion.insert(
              checklistId: checklistId,
              title: item.title,
              position: i,
            ),
          );
        } else {
          await (update(checklistItems)..where(
                (ci) =>
                    ci.id.equals(item.id!) & ci.checklistId.equals(checklistId),
              ))
              .write(
                ChecklistItemsCompanion(
                  title: Value(item.title),
                  position: Value(i),
                ),
              );
        }
      }
    });
  }

  /// The ids of the items checked off in [checklistId], once.
  @override
  Future<Set<int>> getCheckedItemIds(int checklistId) async {
    final rows = await (select(
      checklistChecks,
    )..where((c) => c.checklistId.equals(checklistId))).get();
    return {for (final row in rows) row.itemId};
  }

  /// Streams the ids of the items checked off in [checklistId], re-emitting on
  /// changes.
  @override
  Stream<Set<int>> watchCheckedItemIds(int checklistId) {
    return (select(checklistChecks)
          ..where((c) => c.checklistId.equals(checklistId)))
        .watch()
        .map((rows) => {for (final row in rows) row.itemId});
  }

  /// Checks or unchecks [itemId] in [checklistId].
  @override
  Future<void> setItemChecked(int checklistId, int itemId, bool checked) async {
    if (checked) {
      await into(checklistChecks).insertOnConflictUpdate(
        ChecklistChecksCompanion.insert(
          checklistId: checklistId,
          itemId: itemId,
        ),
      );
    } else {
      await (delete(checklistChecks)..where(
            (c) => c.checklistId.equals(checklistId) & c.itemId.equals(itemId),
          ))
          .go();
    }
  }

  /// Checks exactly [itemIds] in [checklistId], unchecking everything else.
  /// With an empty set this resets the list.
  @override
  Future<void> setCheckedItemIds(int checklistId, Set<int> itemIds) {
    return transaction(() async {
      await (delete(
        checklistChecks,
      )..where((c) => c.checklistId.equals(checklistId))).go();
      await batch((b) {
        b.insertAll(checklistChecks, [
          for (final id in itemIds)
            ChecklistChecksCompanion.insert(
              checklistId: checklistId,
              itemId: id,
            ),
        ]);
      });
    });
  }

  /// Serializes every group, checklist, item, inheritance link and check to a
  /// JSON string that [importBackup] can load back.
  @override
  Future<String> exportBackup() async {
    final data = {
      'format': _backupFormat,
      'version': _backupVersion,
      'groups': [
        for (final r in await select(checklistGroups).get()) r.toJson(),
      ],
      'checklists': [
        for (final r in await select(checklists).get()) r.toJson(),
      ],
      'items': [for (final r in await select(checklistItems).get()) r.toJson()],
      'parents': [
        for (final r in await select(checklistParents).get()) r.toJson(),
      ],
      'checks': [
        for (final r in await select(checklistChecks).get()) r.toJson(),
      ],
    };
    return jsonEncode(data);
  }

  /// Replaces all data with the contents of a backup made by [exportBackup].
  /// Ids are kept, so links and checks stay intact. Throws a
  /// [FormatException], leaving the data untouched, if [json] isn't a backup
  /// this version can read.
  @override
  Future<void> importBackup(String json) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException {
      throw const FormatException('Not a checklist backup file');
    }
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != _backupFormat) {
      throw const FormatException('Not a checklist backup file');
    }
    final Map<String, dynamic> data = decoded;
    final version = data['version'];
    if (version is! int || version > _backupVersion) {
      throw FormatException('Unsupported backup version: $version');
    }

    List<T> rows<T>(String key, T Function(Map<String, dynamic>) parse) => [
      for (final row in (data[key] ?? const []) as List)
        parse(row as Map<String, dynamic>),
    ];

    // Backups made before favorites or groups existed lack those fields.
    final groups = rows('groups', ChecklistGroup.fromJson);
    final lists = rows(
      'checklists',
      (row) => Checklist.fromJson({'isFavorite': false, ...row}),
    );
    final items = rows('items', ChecklistItem.fromJson);
    final parents = rows('parents', ChecklistParent.fromJson);
    final checks = rows('checks', ChecklistCheck.fromJson);

    await transaction(() async {
      // Cascades to items, links and checks.
      await delete(checklists).go();
      await delete(checklistGroups).go();
      await batch((b) {
        b.insertAll(checklistGroups, groups);
        b.insertAll(checklists, lists);
        b.insertAll(checklistItems, items);
        b.insertAll(checklistParents, parents);
        b.insertAll(checklistChecks, checks);
      });
    });
  }
}

const _backupFormat = 'checklist-backup';
const _backupVersion = 2;
