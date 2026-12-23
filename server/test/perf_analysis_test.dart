import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_server/perf_analysis.dart';
import 'package:test/test.dart';

final now = DateTime.utc(2026, 6, 30, 12);

/// [perDay] timings of [ms] on each of the days [from]..[to] days ago.
List<Observation> days(
  int from,
  int to,
  double ms, {
  int perDay = 10,
  String metric = 'action.setItemChecked',
  String device = 'phone',
  String version = '1.0.0',
  double? server,
  int slow = 0,
}) => [
  for (var day = from; day >= to; day--)
    Observation(
      device: device,
      platform: 'android',
      metric: metric,
      at: now.subtract(Duration(days: day, hours: 1)),
      version: version,
      serverBuild: 'b',
      count: perDay,
      total: _histogram(ms, perDay),
      server: server == null ? null : _histogram(server, perDay),
      network: server == null ? null : _histogram(ms - server, perDay),
      slow: slow,
    ),
];

Histogram _histogram(double ms, int count) {
  final histogram = Histogram();
  for (var i = 0; i < count; i++) {
    histogram.add(ms);
  }
  return histogram;
}

void main() {
  final normal = days(30, 8, 200, server: 50);

  List<Slowdown> opened(List<Observation> observations) =>
      analyze(observations, now: now).opened;

  test('a clear slowdown opens, saying since when and where', () {
    final slowdown = opened([
      ...normal,
      ...days(6, 0, 500, server: 350, version: '1.1.0'),
    ]).single;
    expect(slowdown.baseline, closeTo(200, 15));
    expect(slowdown.current, closeTo(500, 30));
    expect(slowdown.version, '1.1.0');
    expect(slowdown.cause, 'server');
  });

  test('noise and small changes don\'t', () {
    expect(opened([...normal, ...days(6, 0, 230)]), isEmpty);
    // 50% worse, but only 20 ms.
    expect(opened([...days(30, 8, 40), ...days(6, 0, 60)]), isEmpty);
  });

  test('too little data doesn\'t', () {
    expect(opened([...normal, ...days(6, 0, 500, perDay: 4)]), isEmpty);
    // Enough samples, but from too few days.
    expect(opened([...normal, ...days(1, 0, 500, perDay: 50)]), isEmpty);
    expect(opened([...days(9, 8, 200), ...days(6, 0, 500)]), isEmpty);
  });

  test('a slower device is only compared with itself', () {
    expect(
      opened([...normal, ...days(6, 0, 500, device: 'old phone')]),
      isEmpty,
    );
  });

  test('startup needs less data', () {
    expect(
      opened([
        ...days(30, 8, 1000, perDay: 1, metric: 'startup.cold'),
        ...days(6, 0, 2000, perDay: 2, metric: 'startup.cold'),
      ]),
      hasLength(1),
    );
  });

  test('frames compare by the share that are slow', () {
    List<Observation> frames(int from, int to, int slow) =>
        days(from, to, 10, perDay: 100, metric: 'frames@60', slow: slow);
    expect(opened([...frames(30, 8, 3), ...frames(6, 0, 4)]), isEmpty);
    expect(
      opened([...frames(30, 8, 3), ...frames(6, 0, 12)]).single.current,
      closeTo(0.12, 0.001),
    );
  });

  Slowdown open(double baseline) => Slowdown(
    id: 1,
    device: 'phone',
    platform: 'android',
    metric: 'action.setItemChecked',
    opened: now,
    baseline: baseline,
    current: 500,
    version: '1.1.0',
    serverBuild: 'b',
  );

  test('a lasting slowdown stays open against the old normal', () {
    // Weeks later the slow times are the only ones left to compare with.
    final findings = analyze(days(35, 0, 500), now: now, open: [open(200)]);
    expect(findings.ongoing, hasLength(1));
    expect(findings.closed, isEmpty);
    expect(findings.opened, isEmpty);
  });

  test('recovery closes it', () {
    final findings = analyze(days(6, 0, 210), now: now, open: [open(200)]);
    expect(findings.closed, hasLength(1));
  });

  test('it stays open through a break, until its timings are gone', () {
    expect(
      analyze(days(80, 60, 500), now: now, open: [open(200)]).ongoing,
      hasLength(1),
    );
    expect(analyze([], now: now, open: [open(200)]).closed, hasLength(1));
  });

  test('a break from the app leaves the old normal to compare with', () {
    for (final gap in [14, 35, 70]) {
      expect(
        opened([...days(gap + 20, gap, 200), ...days(3, 0, 600)]),
        hasLength(1),
        reason: 'after $gap days',
      );
    }
  });

  test('normal is the last 28 days of use, not everything kept', () {
    // Slow long ago, then quick for 28 days of use, then slow again.
    final slowdown = opened([
      ...days(80, 60, 600, version: '0.9.0'),
      ...days(40, 13, 200),
      ...days(6, 0, 600, version: '1.1.0'),
    ]).single;
    expect(slowdown.baseline, closeTo(200, 15));
    expect(slowdown.version, '1.1.0');
  });

  test('an accepted speed becomes the normal one', () {
    final observations = [...normal, ...days(6, 0, 500)];
    final accepted = {('phone', 'action.setItemChecked'): Accepted(500, now)};
    expect(analyze(observations, now: now, accepted: accepted).opened, isEmpty);
    // Slower again than what was accepted.
    final later = now.add(const Duration(days: 7));
    final findings = analyze(
      [...observations, ...days(-1, -7, 900)],
      now: later,
      accepted: accepted,
    );
    expect(findings.opened.single.baseline, 500);
  });
}
