import 'package:checklist/inheritance.dart';
import 'package:checklist/layout.dart';
import 'package:material_ui/material_ui.dart';

import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/foundation.dart';

/// What the parent picker ends with: every chosen parent in order, and the ones
/// it said saving would drop.
typedef _ParentChoice = ({List<int> order, Set<int> redundant});

/// How to treat lists that inherit from a list being deleted.
enum _ChildHandling { unlink, copy }

/// Asks before deleting [checklist] and deletes it if confirmed; resolves true
/// only if it was deleted. If other lists inherit from it, also asks whether
/// they keep its items as their own or just lose them.
Future<bool> deleteChecklistWithConfirmation(
  BuildContext context,
  ChecklistStore database,
  Checklist checklist,
) async {
  final children = await database.getChildren(checklist.id);
  if (!context.mounted) return false;

  final _ChildHandling? handling;
  if (children.isEmpty) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete checklist?'),
        content: Text(
          '"${checklist.title}" and all of its items will be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: destructiveStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    handling = confirmed == true ? _ChildHandling.unlink : null;
  } else {
    final names = children.map((c) => '"${c.title}"').join(', ');
    handling = await showDialog<_ChildHandling>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete checklist?'),
        content: Text(
          '"${checklist.title}" and all of its items will be deleted.\n\n'
          '$names inherit from it. They can keep its items as their own, '
          'or lose them.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: destructiveStyle(context),
            onPressed: () => Navigator.of(context).pop(_ChildHandling.unlink),
            child: const Text('Delete, remove items'),
          ),
          TextButton(
            style: destructiveStyle(context),
            onPressed: () => Navigator.of(context).pop(_ChildHandling.copy),
            child: const Text('Delete, keep items'),
          ),
        ],
      ),
    );
  }
  if (handling == null) return false;
  await database.deleteChecklist(
    checklist.id,
    copyToChildren: handling == _ChildHandling.copy,
  );
  return true;
}

/// Lets the user choose which lists [checklist] inherits from, and saves what
/// they changed, keeping changes made elsewhere in the meantime. Lists that
/// inherit from [checklist] aren't offered, which keeps inheritance free of
/// cycles, and lists another choice already brings in can't be added.
Future<void> editChecklistParents(
  BuildContext context,
  ChecklistStore database,
  Checklist checklist,
) async {
  final all = await database.watchChecklists().first;
  final descendants = await database.getDescendantIds(checklist.id);
  final links = await database.getParentLinks();
  final groups = await database.watchGroups().first;
  if (!context.mounted) return;

  final initial = links[checklist.id] ?? const <int>[];
  final choice = await _pickParents(
    context,
    candidates: [
      for (final c in all)
        if (c.id != checklist.id && !descendants.contains(c.id)) c,
    ],
    initial: initial,
    links: links,
    groups: groups,
    groupId: checklist.groupId,
    confirmLabel: 'Save',
  );
  if (choice == null) return;
  final latest = await database.getParentLinks();
  final existing = {
    for (final c in await database.watchChecklists().first) c.id,
  };
  final merged = mergeParents(
    checklist.id,
    before: initial,
    // A list deleted since the dialog opened can't be linked.
    after: choice.order.where(existing.contains).toList(),
    links: latest,
  );
  final parents = _withoutRedundant(merged, choice.redundant, latest);
  if (listEquals(parents, latest[checklist.id] ?? const <int>[])) return;
  await database.setChecklistParents(checklist.id, parents);
}

/// Shows the parent picker for a list in group [groupId]. Resolves to null if
/// cancelled.
Future<_ParentChoice?> _pickParents(
  BuildContext context, {
  required List<Checklist> candidates,
  required List<int> initial,
  required Map<int, List<int>> links,
  required List<ChecklistGroup> groups,
  required int? groupId,
  required String confirmLabel,
}) {
  // Lists in the same group are the likeliest picks, so they come first.
  final sameGroup = [
    if (groupId != null)
      for (final c in candidates)
        if (c.groupId == groupId) c,
  ];
  final groupTitles = {for (final g in groups) g.id: g.title};
  return showDialog<_ParentChoice>(
    context: context,
    builder: (context) => _ParentPickerDialog(
      candidates: [
        ...sameGroup,
        for (final c in candidates)
          if (groupId == null || c.groupId != groupId) c,
      ],
      initial: initial,
      links: links,
      groupTitle: groupId == null ? null : groupTitles[groupId],
      groupTitles: groupTitles,
      sameGroupCount: sameGroup.length,
      confirmLabel: confirmLabel,
    ),
  );
}

/// [parents] without the ones in [redundant], which the picker said would be
/// dropped. [links] are the latest ones: they may have changed elsewhere since
/// the picker opened, and dropping a link that is now needed would lose items
/// and their checks.
List<int> _withoutRedundant(
  List<int> parents,
  Set<int> redundant,
  Map<int, List<int>> links,
) {
  final stillIncluded = includedVia(parents, links);
  return [
    for (final id in parents)
      if (!redundant.contains(id) || !stillIncluded.containsKey(id)) id,
  ];
}

/// Multi-select of lists to inherit from, with the chosen ones shown first
/// and draggable into order; pops with a [_ParentChoice], or null if cancelled.
/// Each list says which others it includes. One that a chosen list includes
/// can't be picked, and if it is chosen anyway, the dialog says that saving
/// drops it, since it is inherited without a link of its own. The first
/// [sameGroupCount] candidates are in the group titled [groupTitle]; when the
/// rest are shown too, the two parts get headings.
class _ParentPickerDialog extends StatefulWidget {
  const _ParentPickerDialog({
    required this.candidates,
    required this.initial,
    required this.links,
    required this.confirmLabel,
    this.groupTitle,
    this.groupTitles = const {},
    this.sameGroupCount = 0,
  });

  final List<Checklist> candidates;
  final List<int> initial;

  /// The direct parents of every list that has any.
  final Map<int, List<int>> links;
  final String confirmLabel;
  final String? groupTitle;

  /// Group titles by group id, shown under each list so same-named lists in
  /// different groups can be told apart.
  final Map<int, String> groupTitles;
  final int sameGroupCount;

  @override
  State<_ParentPickerDialog> createState() => _ParentPickerDialogState();
}

class _ParentPickerDialogState extends State<_ParentPickerDialog> {
  /// The chosen parents' ids, in the order they'll be saved.
  late final List<int> _order = [...widget.initial];

  late final Map<int, Checklist> _byId = {
    for (final c in widget.candidates) c.id: c,
  };

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: Text(text, style: Theme.of(context).textTheme.labelLarge),
  );

  /// A list's title, with its group if another list has the same title.
  String _name(int id) {
    final list = _byId[id]!;
    final group = widget.groupTitles[list.groupId];
    final shared = widget.candidates.any(
      (c) => c.id != id && c.title == list.title,
    );
    return shared && group != null ? '${list.title} ($group)' : list.title;
  }

  String _names(Iterable<int> ids) => ids.map(_name).join(', ');

  /// The group [c] is in, what it includes, and which chosen list [via]
  /// already brings it in; null if there's nothing to say.
  Widget? _details(Checklist c, {int? via}) {
    final group = c.groupId == null ? null : widget.groupTitles[c.groupId];
    final included = inheritedIds(
      widget.links[c.id] ?? const [],
      widget.links,
    ).where(_byId.containsKey);
    final lines = [
      ?group,
      if (included.isNotEmpty) 'Includes ${_names(included)}',
      if (via != null) 'Included via ${_name(via)}',
    ];
    return lines.isEmpty ? null : Text(lines.join('\n'));
  }

  /// Says which chosen lists Save will leave out, as another brings them in.
  /// Since sections follow the order of the links, this also says how that
  /// reorders the sections.
  Widget _redundantNotice(Set<int> redundant, List<int> kept) {
    final before = inheritedIds(_order, widget.links);
    final after = inheritedIds(kept, widget.links);
    final single = redundant.length == 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_names(redundant)} ${single ? 'is' : 'are'} already included '
            'through another list, so saving drops the direct '
            '${single ? 'link' : 'links'}.',
          ),
          if (!listEquals(before, after))
            Text(
              'That changes the order of sections to: '
              '${_names(after.where(_byId.containsKey))}.',
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The chosen lists are listed on their own above, so the group split only
    // concerns the ones still to pick.
    final chosen = [
      for (final id in _order)
        if (_byId[id] != null) _byId[id]!,
    ];
    final unchosen = [
      for (final c in widget.candidates)
        if (!_order.contains(c.id)) c,
    ];
    final unchosenInGroup = widget.candidates
        .take(widget.sameGroupCount)
        .where((c) => !_order.contains(c.id))
        .length;
    // Only lists shown here: one linked while this opened has no name to show.
    final via = includedVia([for (final c in chosen) c.id], widget.links);
    final redundant = {
      for (final c in chosen)
        if (via.containsKey(c.id)) c.id,
    };
    final kept = [
      for (final id in _order)
        if (!redundant.contains(id)) id,
    ];
    final split =
        widget.groupTitle != null &&
        unchosenInGroup > 0 &&
        unchosenInGroup < unchosen.length;
    return AlertDialog(
      title: const Text('Inherit items from'),
      content: widget.candidates.isEmpty
          ? const Text('There are no other checklists to inherit from.')
          : SizedBox(
              width: double.maxFinite,
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (chosen.isNotEmpty) ...[
                    _heading('Inheriting from, in order'),
                    ReorderableListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      buildDefaultDragHandles: false,
                      itemCount: chosen.length,
                      onReorderItem: (oldIndex, newIndex) => setState(
                        () =>
                            _order.insert(newIndex, _order.removeAt(oldIndex)),
                      ),
                      itemBuilder: (context, index) => ListTile(
                        key: ValueKey(chosen[index].id),
                        leading: ReorderableDragStartListener(
                          index: index,
                          child: const Icon(Icons.drag_handle),
                        ),
                        title: Text(chosen[index].title),
                        subtitle: _details(
                          chosen[index],
                          via: via[chosen[index].id],
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          tooltip: 'Stop inheriting',
                          onPressed: () =>
                              setState(() => _order.remove(chosen[index].id)),
                        ),
                      ),
                    ),
                    if (redundant.isNotEmpty) _redundantNotice(redundant, kept),
                  ],
                  for (final (i, c) in unchosen.indexed) ...[
                    if (split && i == 0) _heading('In ${widget.groupTitle}'),
                    if (split && i == unchosenInGroup) _heading('Other lists'),
                    CheckboxListTile(
                      title: Text(c.title),
                      subtitle: _details(c, via: via[c.id]),
                      value: false,
                      controlAffinity: ListTileControlAffinity.leading,
                      onChanged: via.containsKey(c.id)
                          ? null
                          : (_) => setState(() => _order.add(c.id)),
                    ),
                  ],
                ],
              ),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop((order: _order, redundant: redundant)),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Asks before deleting [group] and deletes it if confirmed. Its checklists
/// aren't deleted; they just become ungrouped.
Future<void> deleteGroupWithConfirmation(
  BuildContext context,
  ChecklistStore database,
  ChecklistGroup group,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete group?'),
      content: Text(
        '"${group.title}" will be deleted. Its checklists are kept and '
        'become ungrouped.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          style: destructiveStyle(context),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (confirmed == true) await database.deleteGroup(group.id);
}

/// A group picked for a list: an existing one, a new one still to be created
/// as [newTitle], or with both null, none.
typedef _GroupChoice = ({int? id, String? newTitle});

/// Lets the user pick a group, no group, or name a new one. [current] is
/// ticked. Resolves to null if cancelled.
Future<_GroupChoice?> _pickGroup(
  BuildContext context, {
  required String heading,
  required List<ChecklistGroup> groups,
  required _GroupChoice current,
}) async {
  const check = Icon(Icons.check);
  final choice = await showDialog<({_GroupChoice group, bool createNew})>(
    context: context,
    builder: (context) {
      void pick(_GroupChoice group, {bool createNew = false}) =>
          Navigator.of(context).pop((group: group, createNew: createNew));
      return AlertDialog(
        title: Text(heading),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: current.id == null && current.newTitle == null
                    ? check
                    : null,
                title: const Text('No group'),
                onTap: () => pick((id: null, newTitle: null)),
              ),
              for (final group in groups)
                ListTile(
                  leading: current.id == group.id ? check : null,
                  title: Text(group.title),
                  onTap: () => pick((id: group.id, newTitle: null)),
                ),
              if (current.newTitle case final title?)
                ListTile(
                  leading: check,
                  title: Text(title),
                  onTap: () => pick(current),
                ),
              ListTile(
                leading: const Icon(Icons.add),
                title: const Text('New group'),
                onTap: () => pick(current, createNew: true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
        ],
      );
    },
  );
  if (choice == null) return null;
  if (!choice.createNew) return choice.group;
  if (!context.mounted) return null;
  final title = await showDialog<String>(
    context: context,
    builder: (context) =>
        const ChecklistNameDialog(heading: 'New group', confirmLabel: 'Create'),
  );
  return title == null ? null : (id: null, newTitle: title);
}

/// The id of the group in [choice], creating it first if it is new.
Future<int?> _groupIdFor(ChecklistStore database, _GroupChoice choice) async {
  final title = choice.newTitle;
  return title == null ? choice.id : (await database.createGroup(title)).id;
}

/// Lets the user file [checklist] under a group, no group, or a new group,
/// and saves the choice.
Future<void> moveChecklistToGroup(
  BuildContext context,
  ChecklistStore database,
  Checklist checklist,
) async {
  final groups = await database.watchGroups().first;
  if (!context.mounted) return;

  final choice = await _pickGroup(
    context,
    heading: 'Move to group',
    groups: groups,
    current: (id: checklist.groupId, newTitle: null),
  );
  if (choice == null) return;
  await database.setChecklistGroup(
    checklist.id,
    await _groupIdFor(database, choice),
  );
}

typedef _NewChecklist = ({
  String title,
  _GroupChoice group,
  _ParentChoice? parents,
});

/// Asks for a new checklist's name, and optionally the lists it inherits from
/// and its group, then creates it. The inheritance row is left out unless
/// [canInherit], that is, there are lists to inherit from. Resolves to null if
/// cancelled.
Future<({Checklist checklist, bool inherits})?> createChecklistWithDialog(
  BuildContext context,
  ChecklistStore database, {
  required bool canInherit,
}) async {
  final choice = await showDialog<_NewChecklist>(
    context: context,
    builder: (context) =>
        _NewChecklistDialog(database: database, canInherit: canInherit),
  );
  if (choice == null) return null;
  final parentChoice = choice.parents;
  final parents = parentChoice == null
      ? const <int>[]
      : parentChoice.redundant.isEmpty
      ? parentChoice.order
      : _withoutRedundant(
          parentChoice.order,
          parentChoice.redundant,
          await database.getParentLinks(),
        );
  final checklist = await database.createChecklist(
    choice.title,
    groupId: choice.group.id,
    newGroupTitle: choice.group.newTitle,
    parentIds: parents,
  );
  return (checklist: checklist, inherits: parents.isNotEmpty);
}

/// The name of a new checklist, with rows that open the parent and group
/// pickers. Only what's picked is fetched, so that just naming a list is
/// immediate.
class _NewChecklistDialog extends StatefulWidget {
  const _NewChecklistDialog({required this.database, required this.canInherit});

  final ChecklistStore database;
  final bool canInherit;

  @override
  State<_NewChecklistDialog> createState() => _NewChecklistDialogState();
}

class _NewChecklistDialogState extends State<_NewChecklistDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  _GroupChoice _group = (id: null, newTitle: null);
  String? _groupTitle;
  _ParentChoice? _parents;

  /// The titles of the lists the parent picker offered, by id.
  Map<int, String> _titles = {};

  /// Whether a picker is being opened, so that a second tap can't open two.
  bool _opening = false;

  Future<void> _open(Future<void> Function() picker) async {
    if (_opening) return;
    _opening = true;
    try {
      await picker();
    } finally {
      _opening = false;
    }
  }

  Future<void> _chooseParents() => _open(() async {
    final all = await widget.database.watchChecklists().first;
    final links = await widget.database.getParentLinks();
    final groups = await widget.database.watchGroups().first;
    if (!mounted) return;
    final choice = await _pickParents(
      context,
      candidates: all,
      initial: _parents?.order ?? const [],
      links: links,
      groups: groups,
      groupId: _group.id,
      confirmLabel: 'Done',
    );
    if (choice == null || !mounted) return;
    setState(() {
      _parents = choice;
      _titles = {for (final c in all) c.id: c.title};
    });
  });

  Future<void> _chooseGroup() => _open(() async {
    final groups = await widget.database.watchGroups().first;
    if (!mounted) return;
    final choice = await _pickGroup(
      context,
      heading: 'Group',
      groups: groups,
      current: _group,
    );
    if (choice == null || !mounted) return;
    setState(() {
      _group = choice;
      _groupTitle =
          choice.newTitle ??
          groups.where((g) => g.id == choice.id).firstOrNull?.title;
    });
  });

  void _submit() {
    final title = _controller.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Name can\'t be empty');
      return;
    }
    Navigator.of(context).pop((title: title, group: _group, parents: _parents));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _row(IconData icon, String label, String value, VoidCallback onTap) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(label),
        subtitle: Text(value),
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) {
    final parents = [
      for (final id in _parents?.order ?? const <int>[])
        if (!_parents!.redundant.contains(id)) ?_titles[id],
    ];
    return AlertDialog(
      title: const Text('New checklist'),
      // A phone's keyboard leaves little room for the rows.
      scrollable: true,
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(labelText: 'Name', errorText: _error),
            ),
            const SizedBox(height: 8),
            if (widget.canInherit)
              _row(
                Icons.account_tree_outlined,
                'Inherits from',
                parents.isEmpty ? 'Nothing' : parents.join(', '),
                _chooseParents,
              ),
            _row(
              Icons.folder_outlined,
              'Group',
              _groupTitle ?? 'No group',
              _chooseGroup,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(onPressed: _submit, child: const Text('Create')),
      ],
    );
  }
}

/// Lets the user pick the list to move or, with [copy], copy [itemIds] of
/// [checklist] to, warns before a move that takes them off [checklist], and
/// does it. Resolves to what was done, or null if cancelled.
Future<({ItemTransfer transfer, String message})?> transferItemsWithDialog(
  BuildContext context,
  ChecklistStore database,
  Checklist checklist,
  Set<int> itemIds, {
  required bool copy,
}) async {
  final all = await database.watchChecklists().first;
  final links = await database.getParentLinks();
  final groups = await database.watchGroups().first;
  if (!context.mounted) return null;

  final groupTitles = {for (final g in groups) g.id: g.title};
  final inherited = inheritedIds(links[checklist.id] ?? const [], links);
  // Lists in the same group are the likeliest picks, so they come first.
  bool near(Checklist c) =>
      checklist.groupId != null && c.groupId == checklist.groupId;
  final others = [
    for (final c in all)
      if (c.id != checklist.id && near(c)) c,
    for (final c in all)
      if (c.id != checklist.id && !near(c)) c,
  ];
  final target = await showDialog<Checklist>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(copy ? 'Copy to' : 'Move to'),
      content: others.isEmpty
          ? const Text('There are no other checklists.')
          : SizedBox(
              width: double.maxFinite,
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final c in others)
                    ListTile(
                      title: Text(c.title),
                      subtitle: switch ([
                        ?groupTitles[c.groupId],
                        if (inherited.contains(c.id))
                          copy
                              ? 'Copies will show twice here'
                              : 'Items still show here',
                      ]) {
                        [] => null,
                        final lines => Text(lines.join('\n')),
                      },
                      onTap: () => Navigator.of(context).pop(c),
                    ),
                ],
              ),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
  if (target == null || !context.mounted) return null;

  if (!copy && !inherited.contains(target.id)) {
    // Lists below show these items through this one, and keep them only if
    // they inherit from the new list too.
    final losing = [
      for (final c in all)
        if (c.id != target.id &&
            inheritedIds(
              links[c.id] ?? const [],
              links,
            ).contains(checklist.id) &&
            !inheritedIds(links[c.id] ?? const [], links).contains(target.id))
          '"${c.title}"',
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Move to "${target.title}"?'),
        content: Text(
          '"${checklist.title}" doesn\'t inherit from "${target.title}", so '
          '${itemIds.length == 1 ? 'the item' : 'the items'} will no longer '
          'show here.'
          '${losing.isEmpty ? '' : '\n\nAlso no longer shown in '
                    '${losing.join(', ')}.'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Move'),
          ),
        ],
      ),
    );
    if (confirmed != true) return null;
  }

  final items = await database.getChecklistItems(checklist.id);
  final transfer = await database.transferItems(
    checklist.id,
    target.id,
    itemIds,
    copy: copy,
  );
  // The selected items may all have been deleted elsewhere meanwhile.
  final chosen = [
    for (final item in items)
      if (itemIds.contains(item.id)) item,
  ];
  if (transfer.items.isEmpty || chosen.isEmpty) return null;
  final what = transfer.items.length == 1
      ? '"${chosen.first.title}"'
      : '${transfer.items.length} items';
  return (
    transfer: transfer,
    message: '${copy ? 'Copied' : 'Moved'} $what to "${target.title}"',
  );
}

typedef _SplitChoice = ({
  SplitDirection direction,
  String title,
  Set<int> itemIds,
});

/// Lets the user move some of [checklist]'s own items into a new parent or
/// child list, and does so. Resolves to the new list's title, or null if
/// nothing was split.
Future<String?> splitChecklistWithDialog(
  BuildContext context,
  ChecklistStore database,
  Checklist checklist,
) async {
  final items = await database.getChecklistItems(checklist.id);
  if (!context.mounted) return null;

  if (items.isEmpty) {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Split list'),
        content: const Text('This list has no items of its own to split.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    return null;
  }

  final choice = await showDialog<_SplitChoice>(
    context: context,
    builder: (context) => _SplitDialog(items: items),
  );
  if (choice == null) return null;
  await database.splitChecklist(
    checklist.id,
    choice.itemIds,
    title: choice.title,
    direction: choice.direction,
  );
  return choice.title;
}

/// Picks items, a direction and a name for a split; pops with a
/// [_SplitChoice], or null if cancelled.
class _SplitDialog extends StatefulWidget {
  const _SplitDialog({required this.items});

  final List<ChecklistItem> items;

  @override
  State<_SplitDialog> createState() => _SplitDialogState();
}

class _SplitDialogState extends State<_SplitDialog> {
  final TextEditingController _controller = TextEditingController();
  final Set<int> _chosen = {};
  SplitDirection _direction = SplitDirection.parent;
  String? _error;

  void _submit() {
    final title = _controller.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Name can\'t be empty');
      return;
    }
    Navigator.of(
      context,
    ).pop((direction: _direction, title: title, itemIds: _chosen));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Split list'),
      // Everything but the buttons scrolls, so a phone's keyboard can't squeeze
      // the items out of sight.
      scrollable: true,
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SegmentedButton<SplitDirection>(
              segments: const [
                ButtonSegment(
                  value: SplitDirection.parent,
                  label: Text('New parent'),
                ),
                ButtonSegment(
                  value: SplitDirection.child,
                  label: Text('New child'),
                ),
              ],
              selected: {_direction},
              onSelectionChanged: (selection) =>
                  setState(() => _direction = selection.single),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _direction == SplitDirection.parent
                    ? 'The chosen items move to a new list that this one '
                          'inherits from.'
                    : 'The chosen items move to a new list that inherits '
                          'from this one.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            TextField(
              controller: _controller,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: 'New list name',
                errorText: _error,
              ),
            ),
            for (final item in widget.items)
              CheckboxListTile(
                title: Text(item.title),
                value: _chosen.contains(item.id),
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (value) => setState(() {
                  if (value!) {
                    _chosen.add(item.id);
                  } else {
                    _chosen.remove(item.id);
                  }
                }),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _chosen.isEmpty ? null : _submit,
          child: const Text('Split'),
        ),
      ],
    );
  }
}

/// Asks for a name; pops with the trimmed title, or null if cancelled.
class ChecklistNameDialog extends StatefulWidget {
  const ChecklistNameDialog({
    super.key,
    required this.heading,
    required this.confirmLabel,
    this.initialTitle = '',
  });

  final String heading;
  final String confirmLabel;
  final String initialTitle;

  @override
  State<ChecklistNameDialog> createState() => _ChecklistNameDialogState();
}

class _ChecklistNameDialogState extends State<ChecklistNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialTitle,
  );

  String? _error;

  void _submit() {
    final title = _controller.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Name can\'t be empty');
      return;
    }
    Navigator.of(context).pop(title);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.heading),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(labelText: 'Name', errorText: _error),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}
