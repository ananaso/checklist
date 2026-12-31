import 'dart:async';

import 'package:checklist/app.dart';
import 'package:checklist/checked_items.dart';
import 'package:checklist/layout.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class ChecklistView extends StatefulWidget {
  const ChecklistView({
    super.key,
    required this.checklistId,
    required this.selection,
    this.onEdit,
  });

  final int checklistId;

  /// The ids of the selected items, or null when not selecting. A long press
  /// on one of the list's own items starts selecting.
  final ValueNotifier<Set<int>?> selection;

  /// Offered when there are no items to show.
  final VoidCallback? onEdit;

  @override
  State<ChecklistView> createState() => _ChecklistViewState();
}

/// A row of the list: a section header or an item.
sealed class _Row {}

class _HeaderRow extends _Row {
  _HeaderRow(this.text);

  final String text;
}

class _ItemRow extends _Row {
  _ItemRow(this.item);

  final ChecklistItem item;
}

class _ChecklistViewState extends State<ChecklistView> {
  /// Last scroll offset per checklist, so reopening a list resumes where it
  /// was left. Kept in memory only; it resets when the app restarts.
  static final Map<int, double> _offsets = {};

  /// Last loaded sections and checks per checklist, so reopening a list paints
  /// immediately instead of waiting on the database. The streams below still
  /// refresh it right after.
  static final Map<int, List<ChecklistSection>> _sectionsCache = {};
  static final Map<int, Set<int>> _checkedCache = {};

  late final ChecklistStore _database;
  late final ScrollController _scrollController;
  final List<StreamSubscription<void>> _subscriptions = [];

  List<ChecklistSection>? _sections;
  Set<int>? _checked;

  /// The "Not saved" message, while it shows.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _failure;

  /// Why loading failed, if it did before both had arrived.
  Object? _error;
  List<_Row> _rows = const [];

  @override
  void initState() {
    super.initState();
    final id = widget.checklistId;
    _database = Provider.of<ChecklistStore>(context, listen: false);
    _sections = _sectionsCache[id];
    _checked = _checkedCache[id];
    _rows = _buildRows();
    checkedItems.addListener(_rebuildRows);
    widget.selection.addListener(_showSelection);
    _scrollController = ScrollController(initialScrollOffset: _offsets[id] ?? 0)
      ..addListener(_rememberOffset);
    _subscriptions.add(
      _database.watchChecklistSections(id).listen((sections) {
        // A refresh that matches what is already shown needs no rebuild.
        if (listEquals(sections, _sections)) return;
        _sectionsCache[id] = sections;
        if (!mounted) return;
        _pruneSelection(sections);
        setState(() {
          _sections = sections;
          _rows = _buildRows();
        });
      }, onError: _showError),
    );
    _subscriptions.add(
      _database.watchCheckedItemIds(id).listen((checked) {
        if (setEquals(checked, _checked)) return;
        _checkedCache[id] = checked;
        if (!mounted) return;
        setState(() {
          _checked = checked;
          // In place, checks only change the boxes, not the rows.
          if (checkedItems.value != CheckedItems.inPlace) _rows = _buildRows();
        });
      }, onError: _showError),
    );
  }

  void _rebuildRows() {
    setState(() => _rows = _buildRows());
  }

  void _showSelection() => _rebuildRows();

  /// Unselects items that have left the list, say by being deleted elsewhere.
  void _pruneSelection(List<ChecklistSection> sections) {
    final selected = widget.selection.value;
    if (selected == null) return;
    final own = {
      for (final section in sections)
        if (section.source.id == widget.checklistId)
          for (final item in section.items) item.id,
    };
    final kept = selected.intersection(own);
    if (kept.length == selected.length) return;
    widget.selection.value = kept.isEmpty ? null : kept;
  }

  void _toggleSelected(int itemId) {
    final selected = widget.selection.value ?? const <int>{};
    widget.selection.value = selected.contains(itemId)
        ? selected.difference({itemId})
        : {...selected, itemId};
  }

  /// A row while selecting. Inherited items can't be picked: they are another
  /// list's to move.
  Widget _selectableRow(ChecklistItem item, Set<int> selected) {
    final own = item.checklistId == widget.checklistId;
    final isSelected = selected.contains(item.id);
    return Semantics(
      key: ValueKey(item.id),
      checked: own ? isSelected : null,
      child: ListTile(
        enabled: own,
        selected: isSelected,
        // As wide as a checkbox, so the titles don't shift.
        leading: SizedBox(
          width: 40,
          child: own
              ? Icon(isSelected ? Icons.check_circle : Icons.circle_outlined)
              : null,
        ),
        title: Text(item.title),
        onTap: own ? () => _toggleSelected(item.id) : null,
      ),
    );
  }

  /// The box changes right away; if saving fails, the store puts it back.
  /// Offers Undo when the tap moves or hides the item.
  Future<void> _setChecked(ChecklistItem item, bool checked) async {
    // Undo can be pressed after this list is closed.
    final database = _database;
    final checklistId = widget.checklistId;
    final messenger = ScaffoldMessenger.of(context);
    Future<void> save(bool value) async {
      try {
        await database.setItemChecked(checklistId, item.id, value);
      } on RemoteStoreException catch (error) {
        // Removed at once: a message still waiting its turn can be dropped
        // without ever closing.
        messenger
          ..clearSnackBars()
          ..removeCurrentSnackBar();
        final failure = messenger.showSnackBar(
          SnackBar(content: Text('Not saved: "${item.title}". $error')),
        );
        _failure = failure;
        failure.closed.whenComplete(() {
          if (_failure == failure) _failure = null;
        });
      }
    }

    final moves = checkedItems.value != CheckedItems.inPlace;
    // Before the snack bar, so that a failure's message replaces it.
    final saved = save(checked);
    // A failure's message matters more than the chance to undo.
    if (moves && _failure == null) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '${checked ? 'Checked' : 'Unchecked'} "${item.title}"',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            // Snackbars with an action otherwise stay until dismissed.
            persist: false,
            action: SnackBarAction(
              label: 'Undo',
              // Sent after the save it undoes, or the two could cross.
              onPressed: () => saved.then((_) => save(!checked)),
            ),
          ),
        );
    }
    await saved;
  }

  void _showError(Object error) {
    if (mounted) setState(() => _error = error);
  }

  void _rememberOffset() {
    _offsets[widget.checklistId] = _scrollController.offset;
  }

  List<_Row> _buildRows() {
    final data = _sections;
    if (data == null) return const [];
    final sections = data.where((s) => s.items.isNotEmpty).toList();
    // Headers only matter once items come from more than this list. Checked
    // items count too, so the headers don't come and go while ticking.
    final showHeaders = sections.any((s) => s.source.id != widget.checklistId);
    final choice = checkedItems.value;
    final checked = choice == CheckedItems.inPlace
        ? const <int>{}
        : _checked ?? const <int>{};
    // A selected item stays in sight even if it gets checked elsewhere, so
    // that nothing hidden is moved.
    final selected = choice == CheckedItems.hidden
        ? widget.selection.value ?? const <int>{}
        : const <int>{};
    final rows = <_Row>[];
    for (final section in sections) {
      final items = section.items.where(
        (i) => !checked.contains(i.id) || selected.contains(i.id),
      );
      if (items.isEmpty) continue;
      if (showHeaders) {
        rows.add(
          _HeaderRow(
            section.source.id == widget.checklistId
                ? 'This list'
                : 'From ${section.label}',
          ),
        );
      }
      rows.addAll(items.map(_ItemRow.new));
    }
    if (choice == CheckedItems.atBottom) {
      final done = [
        for (final section in sections)
          for (final item in section.items)
            if (checked.contains(item.id)) _ItemRow(item),
      ];
      if (done.isNotEmpty) rows.addAll([_HeaderRow('Checked'), ...done]);
    }
    return rows;
  }

  @override
  void dispose() {
    checkedItems.removeListener(_rebuildRows);
    widget.selection.removeListener(_showSelection);
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Wait for both, so items never flash unchecked before the checks arrive.
    final checked = _checked;
    if (_sections == null || checked == null) {
      if (_error case final error?) return LoadError(error: error);
      return const Center(child: CircularProgressIndicator());
    }
    if (_rows.isEmpty) {
      if (_sections!.any((s) => s.items.isNotEmpty)) {
        return StatusMessage(
          icon: Icons.task_alt,
          title: 'All done',
          detail: 'Checked items are hidden.',
          actions: [
            TextButton(
              onPressed: () => showCheckedItemsDialog(context),
              child: const Text('Checked items'),
            ),
          ],
        );
      }
      return StatusMessage(
        icon: Icons.checklist,
        title: 'No items yet',
        actions: [
          if (widget.onEdit case final onEdit?)
            FilledButton(onPressed: onEdit, child: const Text('Edit list')),
        ],
      );
    }
    // The bottom inset keeps the last item clear of the system navigation bar,
    // and where ticks show a message, there's room to scroll clear of that too.
    final message = checkedItems.value == CheckedItems.inPlace ? 0 : 80;
    final padding = EdgeInsets.fromLTRB(
      8,
      8,
      8,
      8 + message + MediaQuery.paddingOf(context).bottom,
    );
    return LayoutBuilder(
      builder: (context, constraints) =>
          _list(checked, contentPadding(constraints.maxWidth, padding)),
    );
  }

  Widget _list(Set<int> checked, EdgeInsets padding) {
    return ListView.builder(
      controller: _scrollController,
      // Padding inside the list scrolls with it, so items are visible right up
      // to the app bar and the screen's bottom edge.
      padding: padding,
      itemCount: _rows.length,
      // Lets a row that moves keep its state, keyboard focus included.
      findChildIndexCallback: (key) {
        final index = _rows.indexWhere(
          (row) => row is _ItemRow && ValueKey(row.item.id) == key,
        );
        return index < 0 ? null : index;
      },
      itemBuilder: (context, index) {
        switch (_rows[index]) {
          case _HeaderRow(:final text):
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                text,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            );
          case _ItemRow(:final item):
            if (widget.selection.value case final selected?) {
              return _selectableRow(item, selected);
            }
            return GestureDetector(
              key: ValueKey(item.id),
              onLongPress: item.checklistId == widget.checklistId
                  ? () {
                      Feedback.forLongPress(context);
                      _toggleSelected(item.id);
                    }
                  : null,
              child: CheckboxListTile(
                key: ValueKey(item.id),
                title: Text(item.title),
                value: checked.contains(item.id),
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (value) => _setChecked(item, value!),
              ),
            );
        }
      },
    );
  }
}
