import 'recorder.dart';

/// The watched queries whose results each change can alter. Watches skip
/// fetching after other changes, so a query missing here would go stale.
const changeAffects = <String, Set<String>>{
  'createChecklist': {'checklists', 'groups'},
  'renameChecklist': {'checklists', 'checklistSections'},
  'setChecklistFavorite': {'checklists', 'checklistSections'},
  'setChecklistGroup': {'checklists', 'checklistSections'},
  'deleteChecklist': {'checklists', 'checklistSections', 'checkedItemIds'},
  'splitChecklist': {'checklists', 'checklistSections', 'checkedItemIds'},
  'transferItems': {'checklistSections', 'checkedItemIds'},
  'undoTransfer': {'checklistSections', 'checkedItemIds'},
  'createGroup': {'groups'},
  'renameGroup': {'groups', 'checklistSections'},
  'setGroupCollapsed': {'groups'},
  'deleteGroup': {'groups', 'checklists', 'checklistSections'},
  'setChecklistParents': {'checklistSections', 'checkedItemIds'},
  'saveChecklistItems': {'checklistSections', 'checkedItemIds'},
  'setItemChecked': {'checkedItemIds'},
  'setCheckedItemIds': {'checkedItemIds'},
  'importBackup': {
    'checklists',
    'groups',
    'checklistSections',
    'checkedItemIds',
  },
};

class _Pending {
  _Pending(this.method, this.startMs, this.endMs, this.serverMs, this.waiting);

  final String method;
  final double startMs;
  final double endMs;
  final double? serverMs;

  /// The watches that could still show this change.
  final Set<Object> waiting;
}

/// Times how long each of this client's changes takes to show on screen.
class SettleTracker {
  SettleTracker(this.perf);

  /// A change that hasn't shown by now never will.
  static const _expireMs = 30000.0;

  final PerfRecorder perf;
  final _watches = <Object, String>{};
  final _pending = <_Pending>[];

  /// [watch] is now showing the results of [query].
  void watching(Object watch, String query) => _watches[watch] = query;

  void stopped(Object watch) {
    _watches.remove(watch);
    for (final pending in _pending) {
      pending.waiting.remove(watch);
    }
    _pending.removeWhere((p) => p.waiting.isEmpty);
  }

  /// This client's [method] call, made from [startMs] to [endMs], succeeded.
  void changed(
    String method, {
    required double startMs,
    required double endMs,
    double? serverMs,
  }) {
    final affected = changeAffects[method] ?? const {};
    final waiting = {
      for (final MapEntry(:key, :value) in _watches.entries)
        if (affected.contains(value)) key,
    };
    if (waiting.isEmpty) return;
    _pending.add(_Pending(method, startMs, endMs, serverMs, waiting));
  }

  /// [watch] got the answer to a fetch it began at [startMs]; [isNew] says
  /// whether it differs from what was shown.
  void fetched(
    Object watch, {
    required double startMs,
    required bool isNew,
    double? serverMs,
  }) {
    final now = perf.now();
    _pending.removeWhere((pending) {
      if (now - pending.startMs > _expireMs) return true;
      // A fetch sent before the change was asked for can't include it.
      if (startMs < pending.startMs || !pending.waiting.contains(watch)) {
        return false;
      }
      if (isNew) {
        perf.addSettle(
          pending.method,
          pending.endMs - pending.startMs,
          now - pending.startMs,
          startMs: pending.startMs,
          serverMs: pending.serverMs == null || serverMs == null
              ? null
              : pending.serverMs! + serverMs,
        );
        return true;
      }
      // Nothing new here. If the fetch went out before the call finished, a
      // later one may still differ.
      if (startMs >= pending.endMs) pending.waiting.remove(watch);
      return pending.waiting.isEmpty;
    });
  }
}
