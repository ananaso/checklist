/// What inheriting brings in, worked out from `links`: the direct parents of
/// every list that has any, in order.
library;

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
