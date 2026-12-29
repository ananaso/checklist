import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_core/protocol.dart';
import 'package:checklist_server/checklist_server.dart';
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';
import 'package:web_socket_channel/io.dart';

/// Adds the header the login proxy would, as user [user] (none if null).
class _ProxyClient extends http.BaseClient {
  _ProxyClient(this.user);

  final String? user;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (user != null) request.headers['Remote-User'] = user!;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// Waits for [stream] to emit a value matching [matcher].
Future<T> until<T>(Stream<T> stream, bool Function(T) matcher) =>
    stream.firstWhere(matcher).timeout(const Duration(seconds: 5));

void main() {
  late AppDatabase db;
  late ChecklistServer server;
  late HttpServer http_;
  late Uri api;
  final stores = <RemoteChecklistStore>[];

  RemoteChecklistStore connect(
    String? user, {
    void Function()? onUnauthorized,
    PerfRecorder? perf,
  }) {
    final store = RemoteChecklistStore(
      api,
      client: _ProxyClient(user),
      connect: (uri) =>
          IOWebSocketChannel.connect(uri, headers: {'Remote-User': ?user}),
      onUnauthorized: onUnauthorized,
      perf: perf,
    );
    stores.add(store);
    return store;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    server = ChecklistServer(db);
    http_ = await shelf_io.serve(server.handler, 'localhost', 0);
    api = Uri.parse('http://localhost:${http_.port}/api/');
  });

  tearDown(() async {
    for (final store in stores) {
      await store.close();
    }
    stores.clear();
    await server.close();
    await http_.close(force: true);
    await db.close();
  });

  test('the server reports its version', () async {
    expect(await connect('you').serverVersion(), appVersion);
  });

  test('a refused call reports that the login is needed', () async {
    var asked = 0;
    final store = connect(null, onUnauthorized: () => asked++);
    await expectLater(
      store.serverVersion(),
      throwsA(isA<RemoteStoreException>()),
    );
    expect(asked, 1);
  });

  test(
    'a checklist created by one person shows up live for the other',
    () async {
      final you = connect('you');
      final partner = connect('partner');

      final lists = partner.watchChecklists().asBroadcastStream();
      expect(await lists.first, isEmpty);

      await you.createChecklist('Groceries');
      final seen = await until(lists, (l) => l.isNotEmpty);
      expect(seen.map((c) => c.title), ['Groceries']);
    },
  );

  test('checks sync between people', () async {
    final you = connect('you');
    final partner = connect('partner');
    final list = await you.createChecklist('Groceries');
    await you.saveChecklistItems(list.id, [
      (id: null, title: 'Milk'),
      (id: null, title: 'Eggs'),
    ]);
    final items = await you.getChecklistItems(list.id);

    final checked = partner.watchCheckedItemIds(list.id).asBroadcastStream();
    expect(await checked.first, isEmpty);

    await you.setItemChecked(list.id, items.first.id, true);
    expect(await until(checked, (c) => c.isNotEmpty), {items.first.id});

    await you.setCheckedItemIds(list.id, {});
    expect(await until(checked, (c) => c.isEmpty), isEmpty);
  });

  test('inheritance, groups and splitting work through the server', () async {
    final store = connect('you');
    final cycling = await store.createChecklist('Cycling');
    await store.saveChecklistItems(cycling.id, [
      (id: null, title: 'Bib shorts'),
    ]);
    final outdoor = await store.createChecklist('Outdoor cycling');
    await store.saveChecklistItems(outdoor.id, [
      (id: null, title: 'Helmet'),
      (id: null, title: 'Lights'),
    ]);
    await store.setChecklistParents(outdoor.id, [cycling.id]);
    final group = await store.createGroup('Sport');
    await store.setChecklistGroup(cycling.id, group.id);

    final sections = await store.watchChecklistSections(outdoor.id).first;
    expect(
      [for (final s in sections) s.label],
      ['Cycling (Sport)', 'Outdoor cycling'],
    );
    expect(sections.last.items.map((i) => i.title), ['Helmet', 'Lights']);
    expect(await store.getChecklistParentIds(outdoor.id), [cycling.id]);
    expect(await store.getDescendantIds(cycling.id), {outdoor.id});
    expect(await store.getParentLinks(), {
      outdoor.id: [cycling.id],
    });
    expect((await store.getChildren(cycling.id)).single.id, outdoor.id);

    final lights = sections.last.items.last;
    final night = await store.splitChecklist(
      outdoor.id,
      {lights.id},
      title: 'Night riding',
      direction: SplitDirection.parent,
    );
    final after = await store.watchChecklistSections(outdoor.id).first;
    expect(
      [for (final s in after) s.source.title],
      ['Cycling', 'Night riding', 'Outdoor cycling'],
    );
    expect(night.title, 'Night riding');
  });

  test('a checklist is created with its group and parents', () async {
    final store = connect('you');
    final base = await store.createChecklist('Base');
    final group = await store.createGroup('Sport');

    final ride = await store.createChecklist(
      'Ride',
      groupId: group.id,
      parentIds: [base.id],
    );

    expect(ride.groupId, group.id);
    expect(await store.getChecklistParentIds(ride.id), [base.id]);
    final first = await store.createChecklist('Run', newGroupTitle: 'Fitness');
    final groups = await store.watchGroups().first;
    expect(groups.singleWhere((g) => g.id == first.groupId).title, 'Fitness');
    // Older apps send only the title.
    final old = await dispatchRpc(db, 'createChecklist', {'title': 'Old'});
    expect((old as Map)['title'], 'Old');
  });

  test('backups round-trip, and bad files are a FormatException', () async {
    final store = connect('you');
    await store.createChecklist('Packing');
    final backup = await store.exportBackup();

    await expectLater(
      store.importBackup('not a backup'),
      throwsA(isA<FormatException>()),
    );
    await store.createChecklist('Extra');
    await store.importBackup(backup);
    final lists = await store.watchChecklists().first;
    expect(lists.map((c) => c.title), ['Packing']);
  });

  test('text survives the round trip unchanged', () async {
    final store = connect('you');
    const title = 'Épicerie 🛒 — ½ kg';
    await store.createChecklist(title);
    expect((await store.watchChecklists().first).single.title, title);
  });

  test('timings are recorded: calls, server time, wasted fetches', () async {
    final perf = PerfRecorder();
    final store = connect('you', perf: perf);
    final lists = store.watchChecklists().asBroadcastStream();
    await lists.first;
    // Connecting the socket fetches once more, to catch up.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    int fetched(String key) => (perf.toJson()['fetches'] as Map)[key] as int;
    final count = fetched('count');
    final unchanged = fetched('unchanged');

    await store.createChecklist('Groceries');
    await until(lists, (l) => l.length == 1);

    final json = perf.toJson();
    final rpc = json['rpc'] as Map<String, Object?>;
    expect(rpc.keys, containsAll(['checklists', 'createChecklist']));
    final create = rpc['createChecklist'] as Map<String, Object?>;
    expect(create['count'], 1);
    // The server's Server-Timing header made it through.
    expect(create['serverMeanMs'], greaterThan(0));
    // The change reached the screen, and was timed from our call.
    expect((json['settle'] as Map)['count'], 1);
    expect((json['marks'] as Map).keys, contains('firstData'));
    expect((json['counters'] as Map)['ws.connect'], 1);
    // One fetch for our change: its notice is ignored.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(fetched('count'), count + 1);
    expect(fetched('unchanged'), unchanged);
  });

  test('a tick shows at once and fetches the checks once', () async {
    final perf = PerfRecorder();
    final store = connect('you', perf: perf);
    final list = await store.createChecklist('Groceries');
    await store.saveChecklistItems(list.id, [(id: null, title: 'Milk')]);
    final item = (await store.getChecklistItems(list.id)).single;

    // As on a list's screen: two watches of the checks, and the rest.
    final seen = <Set<int>>[];
    final also = <Set<int>>[];
    final subscriptions = [
      store.watchCheckedItemIds(list.id).listen(seen.add),
      store.watchCheckedItemIds(list.id).listen(also.add),
      store.watchChecklistSections(list.id).listen((_) {}),
      store.watchChecklists().listen((_) {}),
      store.watchGroups().listen((_) {}),
    ];
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 200));
    await settle();
    perf.reset();

    final saved = store.setItemChecked(list.id, item.id, true);
    await Future<void>.delayed(Duration.zero);
    expect(seen.last, {item.id});
    expect(perf.toJson()['rpc'], isEmpty, reason: 'not saved yet');
    await saved;
    await settle();

    expect(seen, [
      <int>{},
      {item.id},
    ]);
    expect(also, seen);
    expect((perf.toJson()['fetches'] as Map)['count'], 1);
    expect((perf.toJson()['settle'] as Map)['count'], 1);
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  });

  test('a tick that can\'t be saved is taken back', () async {
    final store = connect('you');
    final list = await store.createChecklist('Groceries');
    final seen = <Set<int>>[];
    final subscription = store.watchCheckedItemIds(list.id).listen(seen.add);
    await until(
      Stream.periodic(const Duration(milliseconds: 10), (_) => seen.length),
      (n) => n == 1,
    );

    // No such item, so the database refuses it.
    await expectLater(
      store.setItemChecked(list.id, 999, true),
      throwsA(isA<RemoteStoreException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(seen, [
      <int>{},
      {999},
      <int>{},
    ]);
    await subscription.cancel();
  });

  test('others fetch only what a change can alter', () async {
    final perf = PerfRecorder();
    final you = connect('you');
    final partner = connect('partner', perf: perf);
    final list = await you.createChecklist('Groceries');
    await you.saveChecklistItems(list.id, [(id: null, title: 'Milk')]);
    final item = (await you.getChecklistItems(list.id)).single;

    final checked = partner.watchCheckedItemIds(list.id).asBroadcastStream();
    final subscriptions = [
      checked.listen((_) {}),
      partner.watchChecklists().listen((_) {}),
      partner.watchGroups().listen((_) {}),
    ];
    await Future<void>.delayed(const Duration(milliseconds: 200));
    perf.reset();

    await you.setItemChecked(list.id, item.id, true);
    await until(checked, (c) => c.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect((perf.toJson()['fetches'] as Map)['count'], 1);
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  });

  test('requests without the login proxy\'s header are refused', () async {
    var unauthorized = 0;
    final store = connect(null, onUnauthorized: () => unauthorized++);
    await expectLater(
      store.createChecklist('Sneaky'),
      throwsA(isA<RemoteStoreException>()),
    );
    expect(unauthorized, 1);
    expect(await db.watchChecklists().first, isEmpty);
  });

  test('requests from another site are refused', () async {
    final response = await http.post(
      api.resolve('rpc'),
      headers: {
        'Remote-User': 'you',
        'Content-Type': 'application/json',
        'Origin': 'https://evil.example',
      },
      body: jsonEncode({
        'method': 'createChecklist',
        'args': {'title': 'Sneaky'},
      }),
    );
    expect(response.statusCode, 403);
    expect(await db.watchChecklists().first, isEmpty);
  });

  group('the app\'s login callback', () {
    Future<http.Response> post(String path, String body) => http.post(
      api.resolve('../$path'),
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Origin': 'https://auth.example.com',
      },
      body: body,
    );

    test('opens the app with the result of the login', () async {
      for (final (path, scheme) in [
        ('oauth/callback', 'us.adavidson.checklist'),
        ('oauth/callback/debug', 'us.adavidson.checklist.debug'),
      ]) {
        final response = await post(
          path,
          'code=authelia_ac_1.2&state=abc&extra=dropped',
        );
        expect(response.statusCode, 200);
        expect(response.headers['cache-control'], 'no-store');
        expect(
          response.body,
          contains(
            'href="$scheme:&#47;oauth?code=authelia_ac_1.2&amp;state=abc"',
          ),
        );
        expect(response.body, isNot(contains('dropped')));
      }
    });

    test('keeps what it was sent out of the page\'s markup', () async {
      final response = await post(
        'oauth/callback',
        Uri(
          queryParameters: {'error_description': '"><script>alert(1)</script>'},
        ).query,
      );
      expect(response.statusCode, 200);
      expect(response.body, isNot(contains('<script>')));
    });

    test('refuses anything but a small form', () async {
      final url = api.resolve('../oauth/callback');
      expect((await http.get(url)).statusCode, 405);
      expect((await http.post(url, body: 'code=1')).statusCode, 415);
      expect((await post('oauth/callback', 'code=%')).statusCode, 400);
      expect(
        (await post('oauth/callback', 'code=${'a' * 20000}')).statusCode,
        413,
      );
    });
  });

  test('malformed calls are rejected without touching data', () async {
    Future<http.Response> call(Object body) => http.post(
      api.resolve('rpc'),
      headers: {'Remote-User': 'you', 'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );

    expect(
      (await call({
        'method': 'createChecklist',
        'args': {'title': 42},
      })).statusCode,
      400,
    );
    expect(
      (await call({
        'method': 'createChecklist',
        'args': {'title': ''},
      })).statusCode,
      400,
    );
    expect(
      (await call({'method': 'dropAllTables', 'args': {}})).statusCode,
      404,
    );
    expect((await call(['nonsense'])).statusCode, 400);
    expect(await db.watchChecklists().first, isEmpty);
  });

  for (final viaRefresh in [false, true]) {
    test(
      'a client catches up after its connection drops'
      '${viaRefresh ? ' (app resumed)' : ' (automatic reconnect)'}',
      () async {
        final you = connect('you');
        final partner = connect('partner');
        final lists = partner.watchChecklists().asBroadcastStream();
        await lists.first;
        await until(
          Stream.periodic(
            const Duration(milliseconds: 20),
            (_) => server.clientCount,
          ),
          (n) => n == 1,
        );

        // The server drops everyone, then a change happens while they're away.
        await server.close();
        await you.createChecklist('While you were out');

        // Reconnecting fetches again: on its own after a delay, or right away
        // when the app comes back to the foreground.
        if (viaRefresh) partner.refresh();
        final seen = await until(lists, (l) => l.isNotEmpty);
        expect(seen.single.title, 'While you were out');
      },
    );
  }
}
