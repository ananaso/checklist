import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import 'checklist_store.dart';
import 'database.dart';
import 'perf/recorder.dart';
import 'perf/settle.dart';
import 'protocol.dart';

/// A call to the server failed, other than with a [FormatException].
class RemoteStoreException implements Exception {
  const RemoteStoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A [ChecklistStore] that runs every call on the checklist server.
///
/// Streams fetch their data when listened to, and again after a change that
/// can alter it: this client's once the call returns, anyone else's when the
/// server reports it over its events WebSocket, so everyone sees the same
/// lists live. Ticks show in [watchCheckedItemIds] before they're saved.
class RemoteChecklistStore implements ChecklistStore {
  /// How long a call may take before it counts as failed, so a bad connection
  /// shows an error rather than waiting forever.
  static const _callTimeout = Duration(seconds: 30);

  /// Talks to the server's API at [apiBase], e.g. `https://host/api/`.
  ///
  /// [onUnauthorized] runs when the server (or the login proxy in front of
  /// it) rejects a call because the login expired; the web app reloads the
  /// page there, which leads to the login page. [client] and [connect] let
  /// tests send their own headers. Timings go to [perf] when given.
  RemoteChecklistStore(
    Uri apiBase, {
    http.Client? client,
    WebSocketChannel Function(Uri uri)? connect,
    void Function()? onUnauthorized,
    this.perf,
  }) : _rpcUri = apiBase.resolve('rpc'),
       _eventsUri = _webSocketUri(apiBase.resolve('events')),
       _client = client ?? http.Client(),
       _connect = connect ?? WebSocketChannel.connect,
       _onUnauthorized = onUnauthorized;

  final Uri _rpcUri;
  final Uri _eventsUri;
  final http.Client _client;
  final WebSocketChannel Function(Uri uri) _connect;
  final void Function()? _onUnauthorized;
  final PerfRecorder? perf;

  /// Measures how long this client's changes take to show up on screen.
  late final SettleTracker? _settle = perf == null
      ? null
      : SettleTracker(perf!);

  /// Fires whenever data may have changed and streams should fetch again, with
  /// the method that changed it, or null if anything may have changed.
  final _changes = StreamController<String?>.broadcast();

  /// How many times [_changes] has fired. Watches share a fetch only if it
  /// began since the last time.
  var _generation = 0;

  /// The fetches under way, by method and arguments.
  final _fetches = <String, ({int generation, Future<_Fetched> result})>{};

  /// Tells this client's changes apart from others' in the server's notices.
  final _clientId = Random().nextInt(0x7fffffff).toRadixString(36);
  var _changesSent = 0;

  /// The ids of this client's latest changes. Their notices are ignored: the
  /// answer to the call already says to fetch again.
  final _ownChanges = <String>{};

  /// Ticks still being saved, and the watches showing each list's checks.
  final _savingTicks = <_Tick>{};
  final _checkWatches = <_CheckWatch>{};

  var _closed = false;
  bool _eventsStarted = false;
  WebSocketChannel? _channel;

  /// Completes to cut a reconnect delay short.
  Completer<void> _wakeUp = Completer();

  static Uri _webSocketUri(Uri uri) =>
      uri.replace(scheme: uri.scheme == 'https' ? 'wss' : 'ws');

  /// The server's version, or null if it's too old to report one. Also a
  /// cheap way to find out whether the server is reachable and lets us in.
  Future<String?> serverVersion() async => switch (await _call('ping')) {
    {'version': final String version} => version,
    _ => null,
  };

  /// Fetches everything being watched again, and reconnects the events
  /// socket right away if it's down. The app calls this when it comes back
  /// to the foreground, since phones drop sockets of backgrounded apps.
  void refresh() {
    if (_closed) return;
    perf?.event('refresh');
    _notify();
    if (!_wakeUp.isCompleted) _wakeUp.complete();
  }

  @override
  Future<void> close() async {
    _closed = true;
    if (!_wakeUp.isCompleted) _wakeUp.complete();
    await _channel?.sink.close();
    _client.close();
    await _changes.close();
  }

  void _notify([String? method]) {
    _generation++;
    if (!_changes.isClosed) _changes.add(method);
  }

  // Calls.

  Future<Json> _call(
    String method, [
    Map<String, Json> args = const {},
    String? fetchCause,
    void Function(RpcSample sample)? onSample,
  ]) async {
    if (!mutatingMethods.contains(method)) {
      return _send(method, args, fetchCause: fetchCause, onSample: onSample);
    }
    final change = '$_clientId-${_changesSent++}';
    _ownChanges.add(change);
    if (_ownChanges.length > 100) _ownChanges.remove(_ownChanges.first);
    var succeeded = false;
    try {
      final result = await _send(method, args, change: change);
      succeeded = true;
      return result;
    } finally {
      // A call that seemed to fail may still have changed the data, so listen
      // for its notice, and look now too.
      if (!succeeded) _ownChanges.remove(change);
      _notify(method);
    }
  }

  Future<Json> _send(
    String method,
    Map<String, Json> args, {
    String? change,
    String? fetchCause,
    void Function(RpcSample sample)? onSample,
  }) async {
    final requestBody = jsonEncode({
      'method': method,
      'args': args,
      'change': ?change,
    });
    final startMs = perf?.now() ?? 0;
    final http.Response response;
    try {
      response = await _client
          .post(
            _rpcUri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              // Makes the login proxy answer 401 rather than redirect to its
              // login page, which a script can't follow.
              'X-Requested-With': 'XMLHttpRequest',
            },
            body: requestBody,
          )
          .timeout(_callTimeout);
    } on http.ClientException catch (error) {
      _record(method, fetchCause, startMs, requestBody, null, onSample);
      throw RemoteStoreException('Can\'t reach the server: ${error.message}');
    } on TimeoutException {
      _record(method, fetchCause, startMs, requestBody, null, onSample);
      throw const RemoteStoreException('The server took too long to answer');
    }
    final sample = _record(
      method,
      fetchCause,
      startMs,
      requestBody,
      response,
      onSample,
    );
    if (response.statusCode == 401 || response.statusCode == 403) {
      _onUnauthorized?.call();
      throw const RemoteStoreException('Not logged in');
    }

    final Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      // Most likely a login page served in place of the API.
      _onUnauthorized?.call();
      throw RemoteStoreException(
        'Unexpected response from the server (${response.statusCode})',
      );
    }
    if (response.statusCode == 200 &&
        body is Map &&
        body.containsKey('result')) {
      if (mutatingMethods.contains(method)) {
        if (sample != null) {
          _settle?.changed(
            method,
            startMs: sample.startMs,
            endMs: sample.startMs + sample.totalMs,
            serverMs: sample.serverMs,
          );
        }
      }
      return body['result'];
    }
    final error = body is Map ? body['error'] : null;
    final type = error is Map ? error['type'] : null;
    final message = error is Map ? '${error['message']}' : 'Server error';
    if (type == RpcErrorType.format) throw FormatException(message);
    throw RemoteStoreException(message);
  }

  /// Notes a finished call in [perf]; null without one.
  RpcSample? _record(
    String method,
    String? fetchCause,
    double startMs,
    String requestBody,
    http.Response? response,
    void Function(RpcSample sample)? onSample,
  ) {
    final perf = this.perf;
    if (perf == null) return null;
    final serverTiming = response?.headers['server-timing'];
    final serverMs = serverTiming == null
        ? null
        : double.tryParse(
            RegExp(r'app;dur=([\d.]+)').firstMatch(serverTiming)?.group(1) ??
                '',
          );
    final sample = RpcSample(
      method: method,
      kind: fetchCause == null ? 'call' : 'fetch',
      cause: fetchCause,
      startMs: startMs,
      totalMs: perf.now() - startMs,
      serverMs: serverMs,
      requestBytes: utf8.encode(requestBody).length,
      responseBytes: response?.bodyBytes.length ?? 0,
      status: response?.statusCode ?? 0,
    );
    perf.addSample(sample);
    onSample?.call(sample);
    return sample;
  }

  // Performance. None of these are calls to measure, and a refusal mustn't
  // send the user to log in: they happen behind their back.

  static const _perfHeaders = {
    'Content-Type': 'application/json',
    'X-Requested-With': 'XMLHttpRequest',
  };

  /// Where [sendPerfBatch] sends, for callers that must send it themselves (a
  /// page being closed can only send a beacon).
  Uri get perfUri => _rpcUri.resolve('perf');

  /// Sends a batch of timings and returns the HTTP status.
  Future<int> sendPerfBatch(String json) async =>
      (await _client
              .post(perfUri, headers: _perfHeaders, body: json)
              .timeout(_callTimeout))
          .statusCode;

  /// The server's trends and open slowdowns, or null if it keeps none.
  Future<Map<String, Object?>?> perfHistory() async {
    final response = await _client
        .get(perfUri, headers: _perfHeaders)
        .timeout(_callTimeout);
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw RemoteStoreException(
        'Couldn\'t load performance history (${response.statusCode})',
      );
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, Object?>;
  }

  /// Accepts the slowdown [id] as the new normal.
  Future<void> acknowledgeSlowdown(int id) async {
    final response = await _client
        .post(
          _rpcUri.resolve('perf/ack'),
          headers: _perfHeaders,
          body: jsonEncode({'id': id}),
        )
        .timeout(_callTimeout);
    if (response.statusCode != 204) {
      throw RemoteStoreException('Failed (${response.statusCode})');
    }
  }

  // Live updates.

  /// Fetches [method]'s result, joining a fetch already under way if nothing
  /// has changed since it began.
  Future<_Fetched> _fetch(String method, Map<String, Json> args, String cause) {
    final key = jsonEncode([method, args]);
    final generation = _generation;
    if (_fetches[key] case final fetch? when fetch.generation == generation) {
      return fetch.result;
    }
    Future<_Fetched> run() async {
      RpcSample? sample;
      try {
        final result = await _call(method, args, cause, (s) => sample = s);
        return (result: result, sample: sample, generation: generation);
      } finally {
        if (_fetches[key]?.generation == generation) _fetches.remove(key);
      }
    }

    final result = run();
    _fetches[key] = (generation: generation, result: result);
    return result;
  }

  /// A stream of [method]'s result, fetched on listen and after every change
  /// that can alter it. Results equal to the previous one aren't emitted
  /// again. With [checks], ticks not yet in the fetched result are added to it.
  Stream<T> _watch<T>(
    String method,
    Map<String, Json> args,
    T Function(Json result) decode, {
    _CheckWatch? checks,
  }) {
    late final StreamController<T> controller;
    StreamSubscription<String?>? changes;
    ({Json result, int generation})? fetched;
    String? lastFetched;
    String? shown;
    var loading = false;
    var stale = false;
    final watch = Object();

    void show() {
      final current = fetched;
      if (current == null || controller.isClosed) return;
      final value = checks == null
          ? current.result
          : checks.apply(current.result, current.generation);
      final encoded = jsonEncode(value);
      if (encoded == shown) return;
      shown = encoded;
      controller.add(decode(value));
      _noteShown(method);
    }

    Future<void> load(String cause) async {
      // Changes during a fetch trigger one more fetch once it's done, so the
      // stream ends on the latest data without fetches piling up.
      if (loading) {
        stale = true;
        return;
      }
      loading = true;
      var why = cause;
      try {
        do {
          stale = false;
          final (:result, :sample, :generation) = await _fetch(
            method,
            args,
            why,
          );
          // Only the first fetch is the screen opening.
          why = 'change';
          final encoded = jsonEncode(result);
          final isNew = !controller.isClosed && encoded != lastFetched;
          if (sample case final s?) {
            // A shared fetch is one fetch, however many watches it serves.
            if (s.changed == null) perf?.fetched(s, changed: isNew);
            _settle?.fetched(
              watch,
              startMs: s.startMs,
              isNew: isNew,
              serverMs: s.serverMs,
            );
          }
          if (controller.isClosed) break;
          lastFetched = encoded;
          fetched = (result: result, generation: generation);
          show();
        } while (stale && !controller.isClosed);
      } catch (error, stackTrace) {
        // Before the first value there's nothing to show, so report it (this
        // also fails `.first`). After that, keep showing the last data; the
        // next change or reconnect fetches again.
        if (fetched == null && !controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      } finally {
        loading = false;
      }
    }

    controller = StreamController<T>(
      onListen: () {
        _startEvents();
        _settle?.watching(watch, method);
        if (checks != null) {
          checks.onChanged = show;
          checks.ticks.addAll(
            _savingTicks.where((t) => t.checklistId == checks.checklistId),
          );
          _checkWatches.add(checks);
        }
        changes = _changes.stream.listen((changed) {
          if (changeAffects[changed]?.contains(method) ?? true) load('change');
        });
        load('initial');
      },
      onCancel: () {
        _settle?.stopped(watch);
        _checkWatches.remove(checks);
        return changes?.cancel();
      },
    );
    return controller.stream;
  }

  /// Called when a watch has new data.
  void _noteShown(String method) {
    perf?.mark('firstData');
    perf?.event('data', {'method': method});
  }

  /// Keeps a connection to the server's change events open until [close],
  /// reconnecting with growing delays when it drops.
  void _startEvents() {
    if (_eventsStarted || _closed) return;
    _eventsStarted = true;
    unawaited(_runEvents());
  }

  Future<void> _runEvents() async {
    const minDelay = Duration(seconds: 1);
    const maxDelay = Duration(seconds: 30);
    var delay = minDelay;
    while (!_closed) {
      try {
        final channel = _channel = _connect(_eventsUri);
        await channel.ready;
        delay = minDelay;
        perf?.count('ws.connect');
        // Catch up on anything that changed while disconnected.
        _notify();
        await for (final message in channel.stream) {
          if (message is String && message.contains('"changed"')) {
            perf?.count('ws.changed');
            perf?.event('ws.changed');
            _onNotice(message);
          }
        }
      } catch (_) {
        // Reconnect below.
      }
      _channel = null;
      if (_closed) break;
      perf?.count('ws.disconnect');
      perf?.event('ws.disconnect');
      // The socket may have been refused because the login expired; a call
      // finds out, and reports it to [_onUnauthorized].
      try {
        await _call('ping');
      } catch (_) {}
      _wakeUp = Completer();
      await Future.any([Future<void>.delayed(delay), _wakeUp.future]);
      delay = Duration(
        milliseconds: min(delay.inMilliseconds * 2, maxDelay.inMilliseconds),
      );
    }
  }

  /// The server says something changed. Older servers don't say what.
  void _onNotice(String message) {
    Object? notice;
    try {
      notice = jsonDecode(message);
    } on FormatException {
      // Fetch everything, to be safe.
    }
    if (notice case {
      'change': final String change,
    } when _ownChanges.contains(change)) {
      return;
    }
    _notify(switch (notice) {
      {'method': final String method} => method,
      _ => null,
    });
  }

  // ChecklistStore.

  @override
  Stream<List<Checklist>> watchChecklists() =>
      _watch('checklists', const {}, decodeChecklists);

  @override
  Future<Checklist> createChecklist(
    String title, {
    int? groupId,
    String? newGroupTitle,
    List<int> parentIds = const [],
  }) async => Checklist.fromJson(
    await _call('createChecklist', {
          'title': title,
          'groupId': groupId,
          'newGroupTitle': newGroupTitle,
          'parentIds': parentIds,
        })
        as Map<String, dynamic>,
  );

  @override
  Future<void> renameChecklist(int id, String title) =>
      _call('renameChecklist', {'id': id, 'title': title});

  @override
  Future<void> setChecklistFavorite(int id, bool isFavorite) =>
      _call('setChecklistFavorite', {'id': id, 'isFavorite': isFavorite});

  @override
  Future<void> setChecklistGroup(int id, int? groupId) =>
      _call('setChecklistGroup', {'id': id, 'groupId': groupId});

  @override
  Future<void> deleteChecklist(int id, {bool copyToChildren = false}) =>
      _call('deleteChecklist', {'id': id, 'copyToChildren': copyToChildren});

  @override
  Future<Checklist> splitChecklist(
    int id,
    Set<int> itemIds, {
    required String title,
    required SplitDirection direction,
  }) async => Checklist.fromJson(
    await _call('splitChecklist', {
          'id': id,
          'itemIds': itemIds.toList(),
          'title': title,
          'direction': direction.name,
        })
        as Map<String, dynamic>,
  );

  @override
  Future<ItemTransfer> transferItems(
    int fromId,
    int toId,
    Set<int> itemIds, {
    required bool copy,
  }) async => ItemTransfer.fromJson(
    await _call('transferItems', {
          'fromId': fromId,
          'toId': toId,
          'itemIds': itemIds.toList(),
          'copy': copy,
        })
        as Map<String, dynamic>,
  );

  @override
  Future<void> undoTransfer(ItemTransfer transfer) =>
      _call('undoTransfer', {'transfer': transfer.toJson()});

  @override
  Stream<List<ChecklistGroup>> watchGroups() => _watch(
    'groups',
    const {},
    (json) => [
      for (final g in json as List)
        ChecklistGroup.fromJson(g as Map<String, dynamic>),
    ],
  );

  @override
  Future<ChecklistGroup> createGroup(String title) async =>
      ChecklistGroup.fromJson(
        await _call('createGroup', {'title': title}) as Map<String, dynamic>,
      );

  @override
  Future<void> renameGroup(int id, String title) =>
      _call('renameGroup', {'id': id, 'title': title});

  @override
  Future<void> setGroupCollapsed(int id, bool isCollapsed) =>
      _call('setGroupCollapsed', {'id': id, 'isCollapsed': isCollapsed});

  @override
  Future<void> deleteGroup(int id) => _call('deleteGroup', {'id': id});

  @override
  Future<List<int>> getChecklistParentIds(int id) async =>
      (await _call('getChecklistParentIds', {'id': id}) as List).cast<int>();

  @override
  Future<Map<int, List<int>>> getParentLinks() async => {
    for (final entry
        in (await _call('getParentLinks') as Map<String, dynamic>).entries)
      int.parse(entry.key): (entry.value as List).cast<int>(),
  };

  @override
  Future<void> setChecklistParents(int childId, List<int> parentIds) => _call(
    'setChecklistParents',
    {'childId': childId, 'parentIds': parentIds},
  );

  @override
  Future<List<Checklist>> getChildren(int id) async =>
      decodeChecklists(await _call('getChildren', {'id': id}));

  @override
  Future<Set<int>> getDescendantIds(int id) async =>
      (await _call('getDescendantIds', {'id': id}) as List).cast<int>().toSet();

  @override
  Stream<List<ChecklistSection>> watchChecklistSections(int id) => _watch(
    'checklistSections',
    {'id': id},
    (json) => [for (final s in json as List) decodeSection(s)],
  );

  @override
  Future<List<ChecklistItem>> getChecklistItems(int checklistId) async => [
    for (final i
        in await _call('getChecklistItems', {'checklistId': checklistId})
            as List)
      ChecklistItem.fromJson(i as Map<String, dynamic>),
  ];

  @override
  Future<void> saveChecklistItems(
    int checklistId,
    List<({int? id, String title})> items,
  ) => _call('saveChecklistItems', {
    'checklistId': checklistId,
    'items': [
      for (final item in items) {'id': item.id, 'title': item.title},
    ],
  });

  @override
  Future<Set<int>> getCheckedItemIds(int checklistId) async =>
      (await _call('checkedItemIds', {'checklistId': checklistId}) as List)
          .cast<int>()
          .toSet();

  @override
  Stream<Set<int>> watchCheckedItemIds(int checklistId) => _watch(
    'checkedItemIds',
    {'checklistId': checklistId},
    (json) => (json as List).cast<int>().toSet(),
    checks: _CheckWatch(checklistId),
  );

  @override
  Future<void> setItemChecked(int checklistId, int itemId, bool checked) async {
    final tick = _Tick(checklistId, itemId, checked);
    final watches = [
      for (final w in _checkWatches)
        if (w.checklistId == checklistId) w,
    ];
    _savingTicks.add(tick);
    for (final watch in watches) {
      watch.ticks.add(tick);
      watch.onChanged();
    }
    try {
      await _call('setItemChecked', {
        'checklistId': checklistId,
        'itemId': itemId,
        'checked': checked,
      });
      tick.savedAt = _generation;
    } catch (_) {
      for (final watch in _checkWatches) {
        if (watch.ticks.remove(tick)) watch.onChanged();
      }
      rethrow;
    } finally {
      _savingTicks.remove(tick);
    }
  }

  @override
  Future<void> setCheckedItemIds(int checklistId, Set<int> itemIds) => _call(
    'setCheckedItemIds',
    {'checklistId': checklistId, 'itemIds': itemIds.toList()},
  );

  @override
  Future<String> exportBackup() async => await _call('exportBackup') as String;

  @override
  Future<void> importBackup(String json) =>
      _call('importBackup', {'json': json});
}

/// The answer to a watch's fetch, with [RemoteChecklistStore._generation] as
/// it was when the fetch began.
typedef _Fetched = ({Json result, RpcSample? sample, int generation});

/// A tick or untick this client asked for.
class _Tick {
  _Tick(this.checklistId, this.itemId, this.checked);

  final int checklistId;
  final int itemId;
  final bool checked;

  /// The generation from which fetches include it, once it's saved.
  int? savedAt;
}

/// One watch of a list's checks.
class _CheckWatch {
  _CheckWatch(this.checklistId);

  final int checklistId;

  /// Ticks to show over the fetched checks, oldest first.
  final ticks = <_Tick>[];

  /// Shows the checks again, after [ticks] changed.
  late void Function() onChanged;

  /// The fetched checks with [ticks] applied, forgetting those that a fetch
  /// begun at [generation] already includes.
  Json apply(Json fetched, int generation) {
    ticks.removeWhere((t) => (t.savedAt ?? generation + 1) <= generation);
    final ids = (fetched as List).cast<int>().toSet();
    for (final tick in ticks) {
      tick.checked ? ids.add(tick.itemId) : ids.remove(tick.itemId);
    }
    return ids.toList()..sort();
  }
}
