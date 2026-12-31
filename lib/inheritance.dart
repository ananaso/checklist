/// What inheriting brings in, worked out from `links`: the direct parents of
/// every list that has any, in order.
library;

import 'package:flutter/foundation.dart';

/// Every list that inheriting from [parentIds] brings in, themselves included,
/// in the order their sections show: each list's own ancestors before it,
/// parents in order, every list once.
List<int> inheritedIds(Iterable<int> parentIds, Map<int, List<int>> links) {
  final order = <int>[];
  final visited = <int>{};
  void visit(int id) {
    if (!visited.add(id)) return;
    links[id]?.forEach(visit);
    order.add(id);
  }

  parentIds.forEach(visit);
  return order;
}

/// For each list that one of [parentIds] already inherits from, directly or
/// not, the first of [parentIds] that does. Lists that inherit from each other
/// don't count, so that a cycle can't make each of them redundant.
Map<int, int> includedVia(List<int> parentIds, Map<int, List<int>> links) {
  final via = <int, int>{};
  for (final parentId in parentIds) {
    for (final id in inheritedIds(links[parentId] ?? const [], links)) {
      if (!inheritedIds(links[id] ?? const [], links).contains(parentId)) {
        via.putIfAbsent(id, () => parentId);
      }
    }
  }
  return via;
}

/// The parents [childId] should have in [links], its links as they are now,
/// after the user changed its parents from [before] to [after]. Only what the
/// user changed is applied, so links added, removed or reordered elsewhere in
/// the meantime stay that way. If both reordered the same links, the user's
/// order wins. An added list that has come to inherit from [childId] is left
/// out, since linking it would create a cycle.
List<int> mergeParents(
  int childId, {
  required List<int> before,
  required List<int> after,
  required Map<int, List<int>> links,
}) {
  final current = links[childId] ?? const <int>[];
  final theirs = [
    for (final id in current)
      if (!before.contains(id) || after.contains(id)) id,
  ];
  final ours = [
    for (final id in after)
      if (current.contains(id) ||
          !before.contains(id) && !inheritedIds([id], links).contains(childId))
        id,
  ];
  // Moving a link that was removed elsewhere leaves no reordering to apply.
  final reordered = !listEquals(
    before.where(ours.contains).toList(),
    ours.where(before.contains).toList(),
  );
  return reordered ? _withMissing(ours, theirs) : _withMissing(theirs, ours);
}

/// [order] with the ids only [other] has, each after the one it follows there.
List<int> _withMissing(List<int> order, List<int> other) {
  final result = [...order];
  for (final (i, id) in other.indexed) {
    if (result.contains(id)) continue;
    result.insert(i == 0 ? 0 : result.indexOf(other[i - 1]) + 1, id);
  }
  return result;
}
