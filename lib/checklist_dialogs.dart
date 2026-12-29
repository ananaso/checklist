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

/// Lets the user choose which lists [checklist] inherits from, and saves the
/// choice. Lists that inherit from [checklist] aren't offered, which keeps
/// inheritance free of cycles, and lists another choice already brings in can't
/// be added.
Future<void> editChecklistParents(
  BuildContext context,
  ChecklistStore database,
  Checklist checklist,
) async {
  final all = await database.watchChecklists().first;
  final descendants = await database.getDescendantIds(checklist.id);
  final links = await database.getParentLinks();
  final current = links[checklist.id] ?? const [];
  if (!context.mounted) return;

  final eligible = [
    for (final c in all)
      if (c.id != checklist.id && !descendants.contains(c.id)) c,
  ];
  // Lists in the same group are the likeliest picks, so they come first.
  final groupId = checklist.groupId;
  final sameGroup = [
    if (groupId != null)
      for (final c in eligible)
        if (c.groupId == groupId) c,
  ];
  final candidates = [
    ...sameGroup,
    for (final c in eligible)
      if (groupId == null || c.groupId != groupId) c,
  ];
  final groupTitles = {
    for (final g in await database.watchGroups().first) g.id: g.title,
  };
  final groupTitle = groupId == null ? null : groupTitles[groupId];
  if (!context.mounted) return;
  final choice = await showDialog<_ParentChoice>(
    context: context,
    builder: (context) => _ParentPickerDialog(
      candidates: candidates,
      initial: current,
      links: links,
      groupTitle: groupTitle,
      groupTitles: groupTitles,
      sameGroupCount: sameGroup.length,
    ),
  );
  if (choice == null) return;
  var parents = choice.order;
  if (choice.redundant.isNotEmpty) {
    // The links may have changed elsewhere while the dialog was open, and
    // dropping a link that is now needed would lose items and their checks.
    final stillIncluded = includedVia(parents, await database.getParentLinks());
    parents = [
      for (final id in parents)
        if (!choice.redundant.contains(id) || !stillIncluded.containsKey(id))
          id,
    ];
  }
  await database.setChecklistParents(checklist.id, parents);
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
    this.groupTitle,
    this.groupTitles = const {},
    this.sameGroupCount = 0,
  });

  final List<Checklist> candidates;
  final List<int> initial;

  /// The direct parents of every list that has any.
  final Map<int, List<int>> links;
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
          child: const Text('Save'),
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

typedef _GroupChoice = ({int? groupId, bool createNew});

/// Lets the user file [checklist] under a group, no group, or a new group,
/// and saves the choice.
Future<void> moveChecklistToGroup(
  BuildContext context,
  ChecklistStore database,
  Checklist checklist,
) async {
  final groups = await database.watchGroups().first;
  if (!context.mounted) return;

  final choice = await showDialog<_GroupChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Move to group'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: checklist.groupId == null
                  ? const Icon(Icons.check)
                  : null,
              title: const Text('No group'),
              onTap: () =>
                  Navigator.of(context).pop((groupId: null, createNew: false)),
            ),
            for (final group in groups)
              ListTile(
                leading: checklist.groupId == group.id
                    ? const Icon(Icons.check)
                    : null,
                title: Text(group.title),
                onTap: () => Navigator.of(
                  context,
                ).pop((groupId: group.id, createNew: false)),
              ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('New group'),
              onTap: () =>
                  Navigator.of(context).pop((groupId: null, createNew: true)),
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
  if (choice == null) return;
  if (!choice.createNew) {
    await database.setChecklistGroup(checklist.id, choice.groupId);
    return;
  }
  if (!context.mounted) return;
  final title = await showDialog<String>(
    context: context,
    builder: (context) =>
        const ChecklistNameDialog(heading: 'New group', confirmLabel: 'Create'),
  );
  if (title == null) return;
  final group = await database.createGroup(title);
  await database.setChecklistGroup(checklist.id, group.id);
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
