import 'dart:async';
import 'dart:convert';

import 'package:checklist/app.dart';
import 'package:checklist/checklist_dialogs.dart';
import 'package:checklist/checklist_screen.dart';
import 'package:checklist/edit_checklist.dart';
import 'package:checklist/layout.dart';
import 'package:checklist/perf/dot.dart';
import 'package:checklist/perf/perf_screen.dart';
import 'package:checklist/server/log_out.dart';
import 'package:checklist/theme_color.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'package:checklist_core/checklist_core.dart';

/// Home screen: every checklist in the app, and the open one. A narrow window
/// shows the open checklist on top of the lists, a wide one beside them.
class ChecklistsScreen extends StatefulWidget {
  const ChecklistsScreen({super.key});

  @override
  State<ChecklistsScreen> createState() => _ChecklistsScreenState();
}

class _ChecklistsScreenState extends State<ChecklistsScreen> {
  final _navigator = GlobalKey<NavigatorState>();

  /// Keeps the lists' scroll position when the layout changes.
  final _listsKey = GlobalKey();
  final List<StreamSubscription<void>> _subscriptions = [];

  List<Checklist>? _checklists;
  List<ChecklistGroup>? _groups;
  Object? _checklistsError;
  Object? _groupsError;

  /// The open checklist, if any.
  Checklist? _selected;

  /// Keeps the open checklist's state when the layout changes. New for each
  /// opening, as the one opened before may still be animating out.
  GlobalKey _openKey = GlobalKey();

  /// Whether [_checklists] has held [_selected], so that missing from it means
  /// deleted rather than not fetched yet.
  bool _selectedListed = false;

  /// Whether the window was wide at the last build.
  bool? _wide;

  @override
  void initState() {
    super.initState();
    final database = Provider.of<ChecklistStore>(context, listen: false);
    _subscriptions.add(
      database.watchChecklists().listen(
        (checklists) => setState(() {
          _checklists = checklists;
          _checklistsError = null;
          _followSelected(checklists);
        }),
        onError: (Object error) => setState(() => _checklistsError = error),
      ),
    );
    _subscriptions.add(
      database.watchGroups().listen(
        (groups) => setState(() {
          _groups = groups;
          _groupsError = null;
        }),
        onError: (Object error) => setState(() => _groupsError = error),
      ),
    );
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  /// Picks up a new name for the open checklist, and closes it once deleted.
  void _followSelected(List<Checklist> checklists) {
    final selected = _selected;
    if (selected == null) return;
    final current = checklists.where((c) => c.id == selected.id).firstOrNull;
    if (current != null) {
      _selected = current;
      _selectedListed = true;
    } else if (_selectedListed) {
      _selected = null;
    }
  }

  void _select(Checklist? checklist) {
    setState(() {
      if (checklist?.id != _selected?.id) _openKey = GlobalKey();
      _selected = checklist;
      _selectedListed = _checklists?.any((c) => c.id == checklist?.id) ?? false;
    });
  }

  /// Closes checklist [id], unless another has been opened since.
  void _close(int id) {
    if (mounted && _selected?.id == id) _select(null);
  }

  Future<void> _createGroup() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final title = await showDialog<String>(
      context: context,
      builder: (context) => const ChecklistNameDialog(
        heading: 'New group',
        confirmLabel: 'Create',
      ),
    );
    if (title == null) return;
    await database.createGroup(title);
  }

  Future<void> _renameGroup(ChecklistGroup group) async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final title = await showDialog<String>(
      context: context,
      builder: (context) => ChecklistNameDialog(
        heading: 'Rename group',
        confirmLabel: 'Rename',
        initialTitle: group.title,
      ),
    );
    if (title == null || title == group.title) return;
    await database.renameGroup(group.id, title);
  }

  Future<void> _deleteGroup(ChecklistGroup group) {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    return deleteGroupWithConfirmation(context, database, group);
  }

  Future<void> _moveToGroup(Checklist checklist) {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    return moveChecklistToGroup(context, database, checklist);
  }

  Widget _groupHeader(ChecklistGroup group, int count) {
    return ListTile(
      leading: Icon(
        group.isCollapsed ? Icons.chevron_right : Icons.expand_more,
      ),
      title: Text(
        '${group.title} ($count)',
        style: Theme.of(context).textTheme.titleSmall,
      ),
      shape: _tileShape,
      trailing: PopupMenuButton<void>(
        tooltip: 'More',
        itemBuilder: (context) => [
          PopupMenuItem(
            onTap: () => _renameGroup(group),
            child: const Text('Rename'),
          ),
          PopupMenuItem(
            onTap: () => _deleteGroup(group),
            child: const Text('Delete'),
          ),
        ],
      ),
      onTap: () => Provider.of<ChecklistStore>(
        context,
        listen: false,
      ).setGroupCollapsed(group.id, !group.isCollapsed),
    );
  }

  /// [group]'s header, counting [lists], and unless collapsed, their tiles.
  List<Widget> _groupRows(ChecklistGroup group, List<Checklist> lists) => [
    _groupHeader(group, lists.length),
    if (!group.isCollapsed)
      for (final c in lists) _checklistTile(c, indented: true),
  ];

  /// Beside the open checklist the lists are a navigation drawer, whose rows
  /// are pills.
  ShapeBorder? get _tileShape => _wide == true ? const StadiumBorder() : null;

  Widget _checklistTile(
    Checklist checklist, {
    bool indented = false,
    String? groupTitle,
  }) {
    return ListTile(
      selected: _wide == true && _selected?.id == checklist.id,
      shape: _tileShape,
      contentPadding: indented
          ? const EdgeInsetsDirectional.only(start: 32, end: 16)
          : null,
      leading: checklist.isFavorite ? const Icon(Icons.star) : null,
      title: Text(checklist.title),
      subtitle: groupTitle == null ? null : Text(groupTitle),
      trailing: PopupMenuButton<void>(
        tooltip: 'More',
        itemBuilder: (context) => [
          PopupMenuItem(
            onTap: () => Provider.of<ChecklistStore>(
              context,
              listen: false,
            ).setChecklistFavorite(checklist.id, !checklist.isFavorite),
            child: Text(checklist.isFavorite ? 'Unfavorite' : 'Favorite'),
          ),
          PopupMenuItem(
            onTap: () => _rename(checklist),
            child: const Text('Rename'),
          ),
          PopupMenuItem(
            onTap: () => _moveToGroup(checklist),
            child: const Text('Move to group'),
          ),
          PopupMenuItem(
            onTap: () => _editParents(checklist),
            child: const Text('Inherits from'),
          ),
          PopupMenuItem(
            onTap: () => _delete(checklist),
            child: const Text('Delete'),
          ),
        ],
      ),
      onTap: () => _select(checklist),
    );
  }

  Future<void> _create() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    final navigator = Navigator.of(context);
    final ({Checklist checklist, bool inherits})? created;
    try {
      created = await createChecklistWithDialog(
        context,
        database,
        canInherit: _checklists?.isNotEmpty == true,
      );
    } catch (error) {
      // A list or group picked in the dialog may since have been deleted.
      if (mounted) _showMessage('Couldn\'t create the checklist: $error');
      return;
    }
    if (created == null) return;
    final (:checklist, :inherits) = created;
    // A list that inherits has items already, so it opens as it is. An empty
    // one opens for typing them in.
    if (inherits) {
      if (mounted) _select(checklist);
      return;
    }
    // Beside the lists, the new one is also what's open once it has items.
    if (mounted && _wide == true) _select(checklist);
    navigator.push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => EditChecklist(checklistId: checklist.id),
      ),
    );
  }

  Future<void> _rename(Checklist checklist) async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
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

  Future<void> _delete(Checklist checklist) async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    await deleteChecklistWithConfirmation(context, database, checklist);
  }

  Future<void> _editParents(Checklist checklist) {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    return editChecklistParents(context, database, checklist);
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _export() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    try {
      final json = await database.exportBackup();
      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final saved = await FilePicker.saveFile(
        fileName:
            'checklists-${now.year}-${two(now.month)}-${two(now.day)}.json',
        bytes: utf8.encode(json),
        mimeType: 'application/json',
        dialogTitle: 'Export checklists',
      );
      if (saved != null) _showMessage('Exported checklists');
    } catch (error) {
      _showMessage('Export failed: $error');
    }
  }

  Future<void> _import() async {
    final database = Provider.of<ChecklistStore>(context, listen: false);
    try {
      final file = await FilePicker.pickFile(dialogTitle: 'Import checklists');
      if (file == null) return;
      final json = utf8.decode(await file.readAsBytes());
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Replace all checklists?'),
          content: const Text(
            'Importing replaces every checklist currently in the app with '
            'the contents of the file.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              style: destructiveStyle(context),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await database.importBackup(json);
      // Another list may have the open one's id now.
      if (mounted) _select(null);
      _showMessage('Imported checklists');
    } on FormatException catch (error) {
      _showMessage('Import failed: ${error.message}');
    } catch (error) {
      _showMessage('Import failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= twoPaneWidth;
    final layoutChanged = _wide != null && _wide != wide;
    _wide = wide;
    final selected = _selected;
    final lists = KeyedSubtree(key: _listsKey, child: _listsPane(context));
    final open = selected == null
        ? null
        : ChecklistScreen(
            key: _openKey,
            checklist: selected,
            onDeleted: () => _close(selected.id),
          );
    return NavigatorPopHandler<Object?>(
      onPopWithResult: (_) => _navigator.currentState?.maybePop(),
      child: Navigator(
        key: _navigator,
        // Resizing rearranges what's there; only opening and closing a
        // checklist is animated.
        transitionDelegate: layoutChanged
            ? const _InstantTransitionDelegate()
            : const DefaultTransitionDelegate<Object?>(),
        pages: [
          MaterialPage(
            key: const ValueKey('lists'),
            child: wide ? _twoPanes(context, lists, open) : lists,
          ),
          if (!wide && open != null)
            MaterialPage(
              key: ValueKey(selected!.id),
              // Under a dialog or another screen, Android's back gesture must
              // not reach the checklist.
              child: PopScope(
                canPop: ModalRoute.isCurrentOf(context) ?? true,
                child: open,
              ),
            ),
        ],
        // Called for the back button, not for the changes to pages above.
        onDidRemovePage: (page) {
          final id = _selected?.id;
          if (id != null && page.key == ValueKey(id)) _close(id);
        },
      ),
    );
  }

  Widget _twoPanes(BuildContext context, Widget lists, Widget? open) {
    // The Material is what shows behind the divider.
    return Material(
      child: Row(
        children: [
          SizedBox(
            width: 360,
            child: MediaQuery.removePadding(
              context: context,
              removeRight: true,
              // A messenger of its own, which nothing posts to: snack bars
              // show once, in the other pane, and never over the button.
              child: ScaffoldMessenger(child: lists),
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeLeft: true,
              child:
                  open ??
                  const Scaffold(
                    body: StatusMessage(
                      icon: Icons.checklist,
                      title: 'Select a checklist',
                    ),
                  ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _listsPane(BuildContext context) {
    final slow = hasSlowdowns(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Checklists'),
        actions: [
          PopupMenuButton<void>(
            tooltip: slow ? 'More (slowdown found)' : 'More',
            icon: SlowdownDot(show: slow, child: const Icon(Icons.more_vert)),
            itemBuilder: (context) => [
              PopupMenuItem(
                onTap: _createGroup,
                child: const Text('New group'),
              ),
              PopupMenuItem(onTap: _export, child: const Text('Export')),
              PopupMenuItem(onTap: _import, child: const Text('Import')),
              PopupMenuItem(
                onTap: () => showThemeColorDialog(this.context),
                child: const Text('Color'),
              ),
              if (context.read<LogOut?>() case final logOut?)
                PopupMenuItem(onTap: logOut.call, child: const Text('Log out')),
              PopupMenuItem(
                // The menu's context is inside the panes' navigator, and this
                // screen takes the whole window.
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const PerfScreen(),
                  ),
                ),
                child: SlowdownDot(
                  show: slow,
                  child: const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: Text('Performance'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      body: _lists(),
      // In this scaffold, so that menus and their barriers cover it.
      floatingActionButton: FloatingActionButton(
        onPressed: _create,
        tooltip: 'New checklist',
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _lists() {
    final groups = _groups;
    final checklists = _checklists;
    final error = _groupsError ?? _checklistsError;
    if (error != null) return LoadError(error: error);
    if (groups == null || checklists == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (checklists.isEmpty && groups.isEmpty) {
      return const StatusMessage(
        icon: Icons.checklist,
        title: 'No checklists yet',
        detail: 'Tap + to make one.',
      );
    }
    // Favorites lead, from any group; then each group's other lists under its
    // header, then the ungrouped ones.
    final groupTitles = {for (final g in groups) g.id: g.title};
    final rows = <Widget>[
      for (final c in checklists)
        if (c.isFavorite) _checklistTile(c, groupTitle: groupTitles[c.groupId]),
      for (final group in groups)
        ..._groupRows(group, [
          for (final c in checklists)
            if (c.groupId == group.id && !c.isFavorite) c,
        ]),
      for (final c in checklists)
        if (!c.isFavorite && c.groupId == null) _checklistTile(c),
    ];
    return LayoutBuilder(
      builder: (context, constraints) => ListView(
        // Room below, so the button never covers the last row's menu.
        padding:
            contentPadding(
              constraints.maxWidth,
              EdgeInsets.only(
                bottom: 88 + MediaQuery.paddingOf(context).bottom,
              ),
            ) +
            EdgeInsets.symmetric(horizontal: _wide == true ? 12 : 0),
        children: rows,
      ),
    );
  }
}

/// Shows the new pages and drops the old ones at once.
class _InstantTransitionDelegate extends TransitionDelegate<Object?> {
  const _InstantTransitionDelegate();

  @override
  Iterable<RouteTransitionRecord> resolve({
    required List<RouteTransitionRecord> newPageRouteHistory,
    required Map<RouteTransitionRecord?, RouteTransitionRecord>
    locationToExitingPageRoute,
    required Map<RouteTransitionRecord?, List<RouteTransitionRecord>>
    pageRouteToPagelessRoutes,
  }) {
    final results = <RouteTransitionRecord>[];
    // Exiting routes are keyed by the route they were above.
    void exit(RouteTransitionRecord? below) {
      final route = locationToExitingPageRoute[below];
      if (route == null) return;
      for (final record in [route, ...?pageRouteToPagelessRoutes[route]]) {
        if (record.isWaitingForExitingDecision) {
          record.markForComplete(record.route.currentResult);
        }
      }
      results.add(route);
      exit(route);
    }

    exit(null);
    for (final route in newPageRouteHistory) {
      if (route.isWaitingForEnteringDecision) route.markForAdd();
      results.add(route);
      exit(route);
    }
    return results;
  }
}
