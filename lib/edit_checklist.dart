import 'package:checklist/app.dart';
import 'package:checklist/layout.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// A draft item. The key gives each row a stable identity (titles can repeat),
/// which [ReorderableListView] needs to track rows as they move.
class _DraftItem {
  _DraftItem(this.title, {this.id, Key? key}) : key = key ?? UniqueKey();

  final String title;

  /// The stored item this row edits, or null for one not saved yet. Saving
  /// keeps it, so the item's checks survive the edit.
  final int? id;
  final Key key;

  /// A copy with a new title but the same row identity.
  _DraftItem withTitle(String title) => _DraftItem(title, id: id, key: key);
}

/// The draft as it was before a change.
typedef _Snapshot = ({
  List<_DraftItem> items,

  /// The insert field open then, if any, and the key of the item it was before.
  int? opening,
  Key? insertBefore,
});

/// An item title that edits in place. It shows plain text until tapped, since
/// a live text field per row is costly to lay out in a long list. Reports
/// changes on submit or when the field loses focus, so a typing session
/// becomes one undo step.
class _EditableTitle extends StatefulWidget {
  const _EditableTitle({required this.title, required this.onChanged});

  final String title;
  final ValueChanged<String> onChanged;

  @override
  State<_EditableTitle> createState() => _EditableTitleState();
}

class _EditableTitleState extends State<_EditableTitle> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.title,
  );
  late final FocusNode _focusNode = FocusNode()..addListener(_onFocusChange);

  bool _editing = false;

  void _startEditing() {
    setState(() => _editing = true);
    // autofocus is ignored while something else (the New Item field, another
    // row) holds focus, so ask for it once the field exists.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus || !_editing) return;
    _commit();
    if (mounted) setState(() => _editing = false);
  }

  void _commit() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      // Blank titles aren't allowed; fall back to the current title.
      _controller.text = widget.title;
    } else if (text != widget.title) {
      widget.onChanged(text);
    }
  }

  @override
  void didUpdateWidget(_EditableTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The title changed from outside (e.g. undo/redo), so show it.
    if (widget.title != oldWidget.title && _controller.text != widget.title) {
      _controller.text = widget.title;
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_editing) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _startEditing,
        // The same decorator the text field uses, so tapping doesn't shift
        // the row.
        child: InputDecorator(
          decoration: _titleDecoration,
          child: Text(
            widget.title,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
      );
    }
    return TextField(
      controller: _controller,
      focusNode: _focusNode,
      onSubmitted: (_) => _commit(),
      // Wrap long titles instead of scrolling horizontally; the text keyboard
      // keeps Enter as "done" rather than inserting a newline.
      maxLines: null,
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.done,
      decoration: _titleDecoration,
    );
  }
}

const _titleDecoration = InputDecoration(border: InputBorder.none);

/// What a row's menu can do.
enum _RowAction { insertAbove, insertBelow, delete }

/// A text field for typing a new item into the middle of the list. The screen
/// owns [controller], so the typed text outlives this widget when rows around
/// it change or it scrolls out of view.
class _InsertField extends StatefulWidget {
  const _InsertField({
    super.key,
    required this.controller,
    required this.justOpened,
    required this.onOpened,
    required this.onSubmitted,
    required this.onFocusLost,
  });

  final TextEditingController controller;

  /// Whether this is the first time the field is shown, rather than a rebuild
  /// after it scrolled out of view or moved to another row.
  final bool justOpened;
  final VoidCallback onOpened;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onFocusLost;

  @override
  State<_InsertField> createState() => _InsertFieldState();
}

class _InsertFieldState extends State<_InsertField> {
  late final FocusNode _focusNode = FocusNode()..addListener(_onFocusChange);

  void _onFocusChange() {
    if (!_focusNode.hasFocus) widget.onFocusLost();
  }

  @override
  void initState() {
    super.initState();
    // autofocus is ignored while something else (the New Item field, another
    // row) holds focus, so ask for it once the field exists.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A rebuilt field mustn't pull focus from a field being typed in.
      final focused = FocusManager.instance.primaryFocus?.context;
      if (widget.justOpened ||
          focused?.findAncestorStateOfType<EditableTextState>() == null) {
        _focusNode.requestFocus();
      }
      widget.onOpened();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Lined up with the rows' 16 px.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: TextField(
        controller: widget.controller,
        focusNode: _focusNode,
        // Stay focused on submit, ready for the next item.
        onEditingComplete: () {},
        onSubmitted: widget.onSubmitted,
        decoration: const InputDecoration(labelText: 'New item'),
      ),
    );
  }
}

class EditChecklist extends StatefulWidget {
  const EditChecklist({super.key, required this.checklistId});

  final int checklistId;

  @override
  State<EditChecklist> createState() => _EditChecklistState();
}

class _EditChecklistState extends State<EditChecklist> {
  /// Local draft of the list; nothing is persisted yet.
  final List<_DraftItem> _items = [];

  /// Snapshots of [_items] for undo/redo. The items are immutable, so a
  /// shallow copy of the list is a full snapshot.
  final List<_Snapshot> _undoStack = [];
  final List<_Snapshot> _redoStack = [];

  /// Saving is disabled until the existing items have loaded, so an early
  /// Save can't overwrite them with an empty list.
  bool _loaded = false;

  /// Why loading them failed, if it did.
  Object? _error;

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  /// Whether a field for typing an item into the list is open.
  bool _inserting = false;

  /// The key of the item that field sits before, or null when it's after the
  /// last one, which happens when the items below it are removed. A key rather
  /// than an index, so the field stays put as other rows come and go.
  Key? _insertBefore;

  final TextEditingController _insertController = TextEditingController();

  /// Counts openings of the insert field, each of which gets a new field that
  /// takes focus.
  int _insertOpening = 0;

  /// Whether the latest opening has yet to be shown.
  bool _insertJustOpened = false;

  /// Names of the lists this one inherits items from. Their items aren't
  /// editable here, so say why they're missing from the draft.
  List<String> _inheritedFrom = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final List<Object> results;
    try {
      // Load both together so the screen rebuilds once, not once per query.
      results = await Future.wait<Object>([
        database.watchChecklistSections(widget.checklistId).first,
        database.getChecklistItems(widget.checklistId),
      ]);
    } catch (error) {
      if (mounted) setState(() => _error = error);
      return;
    }
    if (!mounted) return;
    final sections = results[0] as List<ChecklistSection>;
    final existing = results[1] as List<ChecklistItem>;
    setState(() {
      _inheritedFrom = [
        for (final s in sections)
          if (s.source.id != widget.checklistId) s.label,
      ];
      _items.addAll(
        existing.map((item) => _DraftItem(item.title, id: item.id)),
      );
      _loaded = true;
    });
    // A new, empty list almost certainly wants items typed in right away.
    // The field takes focus only once it has been built as enabled.
    if (existing.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  void _retry() {
    setState(() => _error = null);
    _load();
  }

  /// Applies [change] to the draft, recording a snapshot first so it can be
  /// undone. Any new change invalidates the redo history.
  void _edit(void Function() change) {
    setState(() {
      final before = _snapshot();
      _undoStack.add(before);
      _redoStack.clear();
      change();
      _keepInsertPlace(before.items);
    });
  }

  void _undo() => _restore(from: _undoStack, to: _redoStack);

  void _redo() => _restore(from: _redoStack, to: _undoStack);

  void _restore({required List<_Snapshot> from, required List<_Snapshot> to}) {
    // An empty insert field isn't worth carrying over.
    if (_insertController.text.trim().isEmpty) _closeInsert();
    setState(() {
      final before = _snapshot();
      final restored = from.removeLast();
      to.add(before);
      _items
        ..clear()
        ..addAll(restored.items);
      // The same field goes back to where it was, say above a restored item.
      if (_inserting && restored.opening == _insertOpening) {
        _insertBefore = restored.insertBefore;
      } else {
        _keepInsertPlace(before.items);
      }
    });
  }

  _Snapshot _snapshot() => (
    items: List.of(_items),
    opening: _inserting ? _insertOpening : null,
    insertBefore: _insertBefore,
  );

  /// After the draft changed from [before], keeps the insert field at the same
  /// place: if the item below it is gone, moves it to the next one that's left.
  void _keepInsertPlace(List<_DraftItem> before) {
    if (_insertBefore == null) return;
    final kept = {for (final item in _items) item.key};
    _insertBefore = before
        .map((item) => item.key)
        .skipWhile((key) => key != _insertBefore)
        .where(kept.contains)
        .firstOrNull;
  }

  void _addItem(String text) {
    final title = text.trim();
    if (title.isNotEmpty) {
      _edit(() => _items.add(_DraftItem(title)));
      _scrollToEnd();
    }
    _controller.clear();
    // Keep the keyboard open so several items can be entered in a row.
    _focusNode.requestFocus();
  }

  /// Brings the end of the list into view once the new item has been laid out.
  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  /// Opens a field for typing an item before item [index]. After the last item
  /// that's what the New Item field does, so use that. Text left in a field
  /// opened elsewhere is added where it was typed.
  void _startInsert(int index) {
    // Looked up before adding that text, which shifts the indexes.
    final before = index < _items.length ? _items[index].key : null;
    final alreadyThere = _inserting && _insertBefore == before;
    if (!alreadyThere) _commitInsert();
    if (before == null && !alreadyThere) {
      _focusNode.requestFocus();
      _scrollToEnd();
      return;
    }
    setState(() {
      _inserting = true;
      _insertBefore = before;
      _insertOpening++;
      _insertJustOpened = true;
    });
  }

  /// Adds the text in the insert field, if any, to the draft where the field is.
  void _addInsertedItem() {
    final title = _insertController.text.trim();
    if (title.isEmpty) return;
    final index = _insertBefore == null
        ? _items.length
        : _items.indexWhere((item) => item.key == _insertBefore);
    _edit(() => _items.insert(index, _DraftItem(title)));
    _insertController.clear();
  }

  void _commitInsert() {
    _addInsertedItem();
    _closeInsert();
  }

  void _closeInsert() {
    if (!_inserting) return;
    _insertController.clear();
    setState(() {
      _inserting = false;
      _insertBefore = null;
    });
  }

  /// Submitting keeps the field open below the new item, so a run of items can
  /// be typed in place.
  void _submitInsert(String text) {
    if (text.trim().isEmpty) {
      _closeInsert();
      return;
    }
    _addInsertedItem();
    if (_insertBefore == null) {
      // At the end, the New Item field carries on.
      _closeInsert();
      _focusNode.requestFocus();
      _scrollToEnd();
    }
  }

  /// Leaving the insert field empty closes it.
  void _onInsertFocusLost() {
    if (_insertController.text.trim().isEmpty) _closeInsert();
  }

  void _reorder(int oldIndex, int newIndex) {
    _edit(() => _items.insert(newIndex, _items.removeAt(oldIndex)));
  }

  /// Whether leaving now would throw anything away. Undoing back to the
  /// original list leaves the undo stack empty, so that counts as clean.
  bool get _hasUnsavedChanges =>
      _undoStack.isNotEmpty ||
      _insertController.text.trim().isNotEmpty ||
      _controller.text.trim().isNotEmpty;

  Future<void> _onPopInvoked(bool didPop, Object? result) async {
    if (didPop) return;
    final navigator = Navigator.of(context);
    await _commitPendingEdit();
    if (!mounted) return;
    if (!_hasUnsavedChanges) {
      navigator.pop();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Your unsaved changes to this list will be lost.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            style: destructiveStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard == true) navigator.pop();
  }

  /// Unfocusing makes a title field being edited commit its text. Focus changes
  /// are applied in a microtask, so yield before reading the draft.
  Future<void> _commitPendingEdit() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _save() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final navigator = Navigator.of(context);
    await _commitPendingEdit();
    // Text typed in either field but never submitted still counts.
    _commitInsert();
    final pending = _controller.text.trim();
    if (pending.isNotEmpty) {
      _edit(() => _items.add(_DraftItem(pending)));
      // It's in the draft now; a failed save mustn't add it again.
      _controller.clear();
    }
    await database.saveChecklistItems(widget.checklistId, [
      for (final item in _items) (id: item.id, title: item.title),
    ]);
    navigator.pop();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    _insertController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Widget _insertField() => _InsertField(
    key: ValueKey(_insertOpening),
    controller: _insertController,
    justOpened: _insertJustOpened,
    onOpened: () => _insertJustOpened = false,
    onSubmitted: _submitInsert,
    onFocusLost: _onInsertFocusLost,
  );

  Widget _rowMenu(int index) {
    return PopupMenuButton<_RowAction>(
      tooltip: 'Item options',
      onSelected: (action) => switch (action) {
        _RowAction.insertAbove => _startInsert(index),
        _RowAction.insertBelow => _startInsert(index + 1),
        _RowAction.delete => _edit(() => _items.removeAt(index)),
      },
      itemBuilder: (context) => const [
        PopupMenuItem(
          value: _RowAction.insertAbove,
          child: Text('Insert above'),
        ),
        PopupMenuItem(
          value: _RowAction.insertBelow,
          child: Text('Insert below'),
        ),
        PopupMenuItem(value: _RowAction.delete, child: Text('Delete')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Always intercept leaving; _onPopInvoked decides whether to ask first.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _onPopInvoked,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Edit list'),
          actions: [
            IconButton(
              icon: const Icon(Icons.undo),
              tooltip: 'Undo',
              onPressed: _undoStack.isEmpty ? null : _undo,
            ),
            IconButton(
              icon: const Icon(Icons.redo),
              tooltip: 'Redo',
              onPressed: _redoStack.isEmpty ? null : _redo,
            ),
            TextButton(
              onPressed: _loaded ? _save : null,
              child: const Text('Save'),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, constraints) => _body(constraints.maxWidth),
          ),
        ),
      ),
    );
  }

  Widget _body(double width) {
    // List tiles bring their own 16 px; the text around them matches it.
    final sides = contentPadding(width);
    final textSides = contentPadding(
      width,
      const EdgeInsets.symmetric(horizontal: 16),
    );
    return Column(
      children: [
        if (_inheritedFrom.isNotEmpty)
          Padding(
            padding: textSides + const EdgeInsets.only(top: 16),
            child: Text(
              'Also includes items from ${_inheritedFrom.join(', ')}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        Expanded(child: _draftList(sides)),
        Padding(
          padding: textSides + const EdgeInsets.only(bottom: 16),
          child: TextField(
            controller: _controller,
            focusNode: _focusNode,
            // Items typed before the others arrive would end up above them.
            enabled: _loaded,
            onSubmitted: _addItem,
            decoration: const InputDecoration(labelText: 'New item'),
          ),
        ),
      ],
    );
  }

  Widget _draftList(EdgeInsets padding) {
    if (_error case final error?) {
      return LoadError(error: error, onRetry: _retry);
    }
    if (!_loaded && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return ReorderableListView.builder(
      scrollController: _scrollController,
      padding: padding + const EdgeInsets.symmetric(vertical: 8),
      buildDefaultDragHandles: false,
      itemCount: _items.length,
      onReorderItem: _reorder,
      // Each row carries the field for inserting before it; after the last row
      // it's the footer.
      footer: _inserting && _insertBefore == null ? _insertField() : null,
      itemBuilder: (context, index) => Column(
        key: _items[index].key,
        children: [
          if (_inserting && _insertBefore == _items[index].key)
            _insertField()
          else
            const SizedBox.shrink(),
          ListTile(
            leading: ReorderableDragStartListener(
              index: index,
              child: const Icon(Icons.drag_handle),
            ),
            title: _EditableTitle(
              title: _items[index].title,
              onChanged: (title) =>
                  _edit(() => _items[index] = _items[index].withTitle(title)),
            ),
            trailing: _rowMenu(index),
          ),
        ],
      ),
    );
  }
}
