import 'package:checklist/checked_items.dart';
import 'package:checklist/checklist_dialogs.dart';
import 'package:checklist/checklist_view.dart';
import 'package:checklist/edit_checklist.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'package:checklist_core/checklist_core.dart';

/// One checklist: its items, with buttons to uncheck them all and edit the
/// list, and a menu for the rest.
class ChecklistScreen extends StatefulWidget {
  const ChecklistScreen({
    super.key,
    required this.checklist,
    required this.onDeleted,
  });

  final Checklist checklist;

  /// Closes this screen once the checklist is deleted from it.
  final VoidCallback onDeleted;

  @override
  State<ChecklistScreen> createState() => _ChecklistScreenState();
}

class _ChecklistScreenState extends State<ChecklistScreen> {
  /// Ids of the checked items, to disable "Uncheck all" when there are none.
  late final Stream<Set<int>> _checked = Provider.of<ChecklistStore>(
    context,
    listen: false,
  ).watchCheckedItemIds(widget.checklist.id);

  Future<void> _rename() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final checklist = widget.checklist;
    final title = await showDialog<String>(
      context: context,
      builder: (context) => ChecklistNameDialog(
        heading: 'Rename checklist',
        confirmLabel: 'Rename',
        initialTitle: checklist.title,
      ),
    );
    if (title == null || title == checklist.title) return;
    await database.renameChecklist(checklist.id, title);
  }

  Future<void> _delete() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    // A change from the store may close this screen before the dialog returns.
    final onDeleted = widget.onDeleted;
    final deleted = await deleteChecklistWithConfirmation(
      context,
      database,
      widget.checklist,
    );
    if (deleted) onDeleted();
  }

  /// Unchecks every item, offering to put the checks back.
  Future<void> _uncheckAll() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final id = widget.checklist.id;
    final previous = await database.getCheckedItemIds(id);
    if (previous.isEmpty) return;
    await database.setCheckedItemIds(id, {});
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: const Text('Unchecked all items'),
          // Snackbars with an action otherwise stay until dismissed.
          persist: false,
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => database.setCheckedItemIds(id, previous),
          ),
        ),
      );
  }

  Future<void> _editParents() {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    return editChecklistParents(context, database, widget.checklist);
  }

  Future<void> _split() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final title = await splitChecklistWithDialog(
      context,
      database,
      widget.checklist,
    );
    if (title == null) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text('Created "$title"')));
  }

  void _edit() {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (context) => EditChecklist(checklistId: widget.checklist.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.checklist.title),
        actions: [
          StreamBuilder(
            stream: _checked,
            builder: (context, snapshot) => IconButton(
              icon: const Icon(Icons.restart_alt),
              tooltip: 'Uncheck all',
              onPressed: snapshot.data?.isNotEmpty == true ? _uncheckAll : null,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.edit),
            tooltip: 'Edit list',
            onPressed: _edit,
          ),
          PopupMenuButton<void>(
            tooltip: 'More',
            itemBuilder: (context) => [
              PopupMenuItem(onTap: _rename, child: const Text('Rename')),
              PopupMenuItem(
                onTap: _editParents,
                child: const Text('Inherits from…'),
              ),
              PopupMenuItem(onTap: _split, child: const Text('Split…')),
              PopupMenuItem(
                onTap: () => showCheckedItemsDialog(context),
                child: const Text('Checked items…'),
              ),
              PopupMenuItem(onTap: _delete, child: const Text('Delete')),
            ],
          ),
        ],
      ),
      body: ChecklistView(checklistId: widget.checklist.id, onEdit: _edit),
    );
  }
}
