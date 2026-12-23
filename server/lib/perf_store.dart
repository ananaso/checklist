/// Keeps the timings the apps send, in a database of their own: they are
/// disposable, and must never put the checklists at risk.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:checklist_core/checklist_core.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import 'perf_analysis.dart';

/// Timings older than this are deleted.
const perfRetention = Duration(days: 90);

/// How many weeks each trend covers.
const _trendWeeks = 8;

final _metricName = RegExp(
  r'^(startup\.(cold|warm)|frames|(action|open)\.[A-Za-z]{1,40})$',
);
final _idPattern = RegExp(r'^[A-Za-z0-9-]{1,64}$');
final _versionPattern = RegExp(r'^[A-Za-z0-9.+-]{1,32}$');
final _counterName = RegExp(r'^[A-Za-z]{1,24}$');

/// A batch as `PerfUploader` sends it, checked.
class PerfBatch {
  PerfBatch._(
    this.id,
    this.device,
    this.platform,
    this.version,
    this.build,
    this.refreshRate,
    this.data,
  );

  /// Throws a [FormatException] on anything unexpected. Only what's checked
  /// here gets stored.
  factory PerfBatch.fromJson(Object? json) {
    if (json
        case {
          'batchId': final String id,
          'deviceId': final String device,
          'platform': final String platform,
          'version': final String version,
          'refreshRate': final int refreshRate,
          'metrics': final Map<String, Object?> metrics,
          'counters': final Map<String, Object?> counters,
        }
        when _idPattern.hasMatch(id) &&
            _idPattern.hasMatch(device) &&
            (platform == 'web' || platform == 'android') &&
            _versionPattern.hasMatch(version) &&
            refreshRate >= 30 &&
            refreshRate <= 480 &&
            metrics.length <= 64 &&
            counters.length <= 16) {
      final build = json['build'];
      if (build != null && build is! int) _reject();
      final checkedMetrics = <String, Object?>{};
      for (final MapEntry(:key, :value) in metrics.entries) {
        if (!_metricName.hasMatch(key)) _reject();
        if (value case {
          'n': final int n,
          'total': final Object total,
        } when n > 0) {
          checkedMetrics[key] = {
            'n': n,
            'total': Histogram.fromJson(total).toJson(),
            if (value['server'] case final Object server)
              'server': Histogram.fromJson(server).toJson(),
            if (value['network'] case final Object network)
              'network': Histogram.fromJson(network).toJson(),
          };
        } else {
          _reject();
        }
      }
      for (final MapEntry(:key, :value) in counters.entries) {
        if (!_counterName.hasMatch(key) || value is! int || value < 0) {
          _reject();
        }
      }
      return PerfBatch._(
        id,
        device,
        platform,
        version,
        build as int?,
        refreshRate,
        {'metrics': checkedMetrics, 'counters': counters},
      );
    }
    _reject();
  }

  static Never _reject() => throw const FormatException('Not a timing batch');

  final String id;
  final String device;
  final String platform;
  final String version;
  final int? build;
  final int refreshRate;
  final Map<String, Object?> data;
}

class _PerfDatabase extends GeneratedDatabase {
  _PerfDatabase(super.executor);

  @override
  int get schemaVersion => 1;

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement('''
        CREATE TABLE batches (
          id TEXT NOT NULL PRIMARY KEY,
          received INTEGER NOT NULL,
          device TEXT NOT NULL,
          platform TEXT NOT NULL,
          version TEXT NOT NULL,
          build INTEGER,
          server_build TEXT NOT NULL,
          refresh_rate INTEGER NOT NULL,
          data TEXT NOT NULL
        )''');
      await customStatement(
        'CREATE INDEX batches_received ON batches (received)',
      );
      await customStatement('''
        CREATE TABLE slowdowns (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          device TEXT NOT NULL,
          platform TEXT NOT NULL,
          metric TEXT NOT NULL,
          opened INTEGER NOT NULL,
          closed INTEGER,
          baseline REAL NOT NULL,
          current REAL NOT NULL,
          version TEXT NOT NULL,
          server_build TEXT NOT NULL,
          cause TEXT
        )''');
      await customStatement('''
        CREATE TABLE accepted (
          device TEXT NOT NULL,
          metric TEXT NOT NULL,
          value REAL NOT NULL,
          at INTEGER NOT NULL,
          PRIMARY KEY (device, metric)
        )''');
    },
  );
}

class PerfStore {
  PerfStore._(this._db, this.serverBuild, this._now);

  final _PerfDatabase _db;

  /// Which build of the server is running, stamped on what arrives.
  final String serverBuild;

  final DateTime Function() _now;
  Timer? _pruning;

  /// Opens the database on [executor], failing if it can't be used.
  static Future<PerfStore> open(
    QueryExecutor executor, {
    String serverBuild = 'dev',
    DateTime Function()? clock,
  }) async {
    final db = _PerfDatabase(executor);
    final store = PerfStore._(db, serverBuild, clock ?? DateTime.now);
    try {
      await store.prune();
    } catch (_) {
      await db.close();
      rethrow;
    }
    store._pruning = Timer.periodic(const Duration(days: 1), (_) async {
      try {
        await store.prune();
      } catch (error) {
        print('Pruning timings failed: $error');
      }
    });
    return store;
  }

  /// Opens the file at [path], or returns null after logging why it can't:
  /// the server runs fine without timings.
  static Future<PerfStore?> openFile(
    String path, {
    String serverBuild = 'dev',
  }) async {
    try {
      return await open(
        NativeDatabase.createInBackground(
          File(path),
          setup: (db) {
            db.execute('PRAGMA journal_mode = WAL');
            db.execute('PRAGMA busy_timeout = 5000');
          },
        ),
        serverBuild: serverBuild,
      );
    } catch (error) {
      print('Not keeping timings, can\'t open $path: $error');
      return null;
    }
  }

  Future<void> close() async {
    _pruning?.cancel();
    await _db.close();
  }

  Future<void> prune() async {
    final cutoff = _now().subtract(perfRetention).millisecondsSinceEpoch;
    await _db.customStatement('DELETE FROM batches WHERE received < ?', [
      cutoff,
    ]);
    await _db.customStatement('DELETE FROM slowdowns WHERE closed < ?', [
      cutoff,
    ]);
  }

  /// Stores [batch]; sending it again changes nothing.
  Future<void> add(PerfBatch batch) => _db.customStatement(
    'INSERT OR IGNORE INTO batches VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      batch.id,
      _now().millisecondsSinceEpoch,
      batch.device,
      batch.platform,
      batch.version,
      batch.build,
      serverBuild,
      batch.refreshRate,
      jsonEncode(batch.data),
    ],
  );

  /// Brings the open slowdowns up to date, then returns them with the trends.
  Future<Map<String, Object?>> report() => _db.transaction(() async {
    final now = _now();
    final observations = await _observations();
    final findings = analyze(
      observations,
      now: now,
      open: await _openSlowdowns(),
      accepted: await _accepted(),
    );
    for (final s in findings.opened) {
      await _db.customStatement(
        'INSERT INTO slowdowns (device, platform, metric, opened, baseline, '
        'current, version, server_build, cause) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          s.device,
          s.platform,
          s.metric,
          s.opened.millisecondsSinceEpoch,
          s.baseline,
          s.current,
          s.version,
          s.serverBuild,
          s.cause,
        ],
      );
    }
    for (final s in findings.ongoing) {
      await _db.customStatement(
        'UPDATE slowdowns SET current = ? WHERE id = ?',
        [s.current, s.id],
      );
    }
    for (final s in findings.closed) {
      await _close(s.id!);
    }
    return {
      'slowdowns': [
        for (final s in await _openSlowdowns())
          {
            'id': s.id,
            'platform': s.platform,
            // Enough to tell two phones apart.
            'device': s.device.substring(0, s.device.length.clamp(0, 4)),
            'metric': s.metric,
            'baseline': s.baseline,
            'current': s.current,
            'version': s.version,
            'serverBuild': s.serverBuild,
            'cause': s.cause,
          },
      ],
      'trends': _trends(observations, now),
    };
  });

  /// "Got it": closes the slowdown [id] and takes its speed as normal. False
  /// if there is no such open slowdown.
  Future<bool> acknowledge(int id) => _db.transaction(() async {
    final slowdown = (await _openSlowdowns())
        .where((s) => s.id == id)
        .firstOrNull;
    if (slowdown == null) return false;
    await _db.customStatement(
      'INSERT OR REPLACE INTO accepted VALUES (?, ?, ?, ?)',
      [
        slowdown.device,
        slowdown.metric,
        slowdown.current,
        _now().millisecondsSinceEpoch,
      ],
    );
    await _close(id);
    return true;
  });

  Future<void> _close(int id) => _db.customStatement(
    'UPDATE slowdowns SET closed = ? WHERE id = ?',
    [_now().millisecondsSinceEpoch, id],
  );

  Future<List<Slowdown>> _openSlowdowns() async => [
    for (final row
        in await _db
            .customSelect(
              'SELECT * FROM slowdowns WHERE closed IS NULL ORDER BY opened, id',
            )
            .get())
      Slowdown(
        id: row.read<int>('id'),
        device: row.read<String>('device'),
        platform: row.read<String>('platform'),
        metric: row.read<String>('metric'),
        opened: _time(row.read<int>('opened')),
        baseline: row.read<double>('baseline'),
        current: row.read<double>('current'),
        version: row.read<String>('version'),
        serverBuild: row.read<String>('server_build'),
        cause: row.readNullable<String>('cause'),
      ),
  ];

  Future<Map<(String, String), Accepted>> _accepted() async => {
    for (final row in await _db.customSelect('SELECT * FROM accepted').get())
      (row.read<String>('device'), row.read<String>('metric')): Accepted(
        row.read<double>('value'),
        _time(row.read<int>('at')),
      ),
  };

  static DateTime _time(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

  Future<List<Observation>> _observations() async {
    final observations = <Observation>[];
    for (final row
        in await _db
            .customSelect('SELECT * FROM batches ORDER BY received')
            .get()) {
      final data = jsonDecode(row.read<String>('data')) as Map<String, Object?>;
      final metrics = data['metrics'] as Map<String, Object?>;
      final counters = data['counters'] as Map<String, Object?>;
      for (final MapEntry(:key, :value) in metrics.entries) {
        final metric = value as Map<String, Object?>;
        final frames = key == 'frames';
        observations.add(
          Observation(
            device: row.read<String>('device'),
            platform: row.read<String>('platform'),
            metric: frames ? '$key@${row.read<int>('refresh_rate')}' : key,
            at: _time(row.read<int>('received')),
            version: row.read<String>('version'),
            serverBuild: row.read<String>('server_build'),
            count: metric['n'] as int,
            total: Histogram.fromJson(metric['total']),
            server: metric['server'] == null
                ? null
                : Histogram.fromJson(metric['server']),
            network: metric['network'] == null
                ? null
                : Histogram.fromJson(metric['network']),
            slow: frames ? counters['slowFrames'] as int? ?? 0 : 0,
          ),
        );
      }
    }
    return observations;
  }

  /// Per platform and metric: this week, the time before it, and each of the
  /// last weeks, oldest first.
  static List<Map<String, Object?>> _trends(
    List<Observation> observations,
    DateTime now,
  ) {
    final series = <(String, String), List<Observation>>{};
    for (final o in observations) {
      series.putIfAbsent((o.platform, o.metric), () => []).add(o);
    }
    final keys = series.keys.toList()
      ..sort((a, b) => '${a.$1} ${a.$2}'.compareTo('${b.$1} ${b.$2}'));
    final recentFrom = now.subtract(Rules.recent);
    return [
      for (final key in keys)
        () {
          final (platform, metric) = key;
          final all = series[key]!;
          Totals between(DateTime from, DateTime to) => Totals(
            all.where((o) => !o.at.isBefore(from) && o.at.isBefore(to)),
          );
          Map<String, Object?> figures(Totals t) => {
            'n': t.count,
            if (t.count > 0 && isFrames(metric)) 'share': t.value(metric),
            if (t.count > 0 && !isFrames(metric)) ...{
              'p50': t.total.percentile(50),
              'p75': t.total.percentile(75),
              'p95': t.total.percentile(95),
            },
          };
          final end = now.add(const Duration(seconds: 1));
          return {
            'platform': platform,
            'metric': metric,
            'recent': figures(between(recentFrom, end)),
            'before': figures(
              between(recentFrom.subtract(Rules.baseline), recentFrom),
            ),
            'weeks': [
              for (var week = _trendWeeks - 1; week >= 0; week--)
                () {
                  final to = end.subtract(Duration(days: 7 * week));
                  final t = between(to.subtract(const Duration(days: 7)), to);
                  return t.count == 0 ? null : t.value(metric);
                }(),
            ],
          };
        }(),
    ];
  }
}
