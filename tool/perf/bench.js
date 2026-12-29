#!/usr/bin/env node
// Measures the web app in headless Chromium against the real server, on a
// throttled "phone-like" network and CPU, and writes the numbers to
// build/perf/<label>.json so a later run can be compared against them.
//
//   flutter build web --release --wasm --no-web-resources-cdn
//   node tool/perf/bench.js --label baseline
//   ... make a change, rebuild ...
//   node tool/perf/bench.js --label after --compare build/perf/baseline.json
//
// CI does the same with the published image and a pull request's, on one
// runner, and puts the comparison in the job summary (.github/bench-compare.sh).
//
// Needs: node, the `playwright` package (`npm ci` in this folder, or
// NODE_PATH=$(npm root -g) if it's installed globally), and, without --url, the
// Dart SDK (it runs the server from source).
//
// Options:
//   --label NAME      name of the result file (default: run)
//   --profile NAME    wifi | 4g | 3g | none   (default 4g)
//   --cpu N           CPU slowdown factor; phones are ~4x a laptop (default 4)
//   --runs N          page loads per kind (default 5)
//   --compare FILE    print the change against an earlier result
//   --markdown FILE   also append the results (and change) to FILE as Markdown
//   --regressions FILE  with --compare, write the counts and sizes that got
//                     worse to FILE, one a line (empty if none did)
//   --url URL         use a server that is already running instead of
//                     starting one (must run with --no-auth)
//
// What the numbers mean, and what they leave out: it's Chromium, not Safari,
// and a software-rendered one, so absolute drawing times are meaningless;
// use them to compare before/after. The network profile adds delay but there
// is no Authelia here, so each call in production costs more than in this
// benchmark. The app's own Performance screen measures the real thing.
'use strict';
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

const root = path.resolve(__dirname, '..', '..');
const args = Object.fromEntries(
  process.argv.slice(2).reduce((acc, a, i, all) => {
    if (a.startsWith('--')) acc.push([a.slice(2), all[i + 1] && !all[i + 1].startsWith('--') ? all[i + 1] : 'true']);
    return acc;
  }, []),
);
const label = args.label || 'run';
const profileName = args.profile || '4g';
const cpu = Number(args.cpu || 4);
const runs = Number(args.runs || 5);

// latency in ms (round trip), throughput in bytes/s.
const profiles = {
  none: null,
  wifi: { latency: 20, down: (30 * 1e6) / 8, up: (10 * 1e6) / 8 },
  '4g': { latency: 70, down: (9 * 1e6) / 8, up: (3 * 1e6) / 8 },
  '3g': { latency: 300, down: (1.6 * 1e6) / 8, up: (0.75 * 1e6) / 8 },
};
if (!(profileName in profiles)) throw new Error(`unknown profile ${profileName}`);

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const median = (xs) => {
  if (!xs.length) return null;
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};
const round = (x) => (x == null ? null : Math.round(x * 10) / 10);

// Server.

async function startServer() {
  if (args.url) return { url: args.url.replace(/\/$/, ''), stop: async () => {} };
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'checklist-bench-'));
  const port = 18000 + Math.floor(Math.random() * 1000);
  const child = spawn(
    'dart',
    ['run', 'bin/server.dart', '--database', path.join(dir, 'bench.sqlite'),
      '--web-root', path.join(root, 'build', 'web'), '--no-auth', '--listen', `127.0.0.1:${port}`],
    { cwd: path.join(root, 'server'), stdio: ['ignore', 'pipe', 'inherit'] },
  );
  await new Promise((resolve, reject) => {
    child.on('exit', (code) => reject(new Error(`server exited (${code})`)));
    child.stdout.on('data', (d) => /listening/.test(String(d)) && resolve());
  });
  return {
    url: `http://127.0.0.1:${port}`,
    stop: async () => { child.kill('SIGTERM'); fs.rmSync(dir, { recursive: true, force: true }); },
  };
}

async function rpc(url, method, params = {}) {
  const res = await fetch(`${url}/api/rpc`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ method, args: params }),
  });
  const body = await res.json();
  if (body.error) throw new Error(`${method}: ${body.error.message}`);
  return body.result;
}

// A household-sized data set plus one long list, which is a favourite so it's
// the first row so interactions have something to scroll.
async function seed(url) {
  const items = (n, prefix) => Array.from({ length: n }, (_, i) => ({ id: null, title: `${prefix} item ${i + 1}` }));
  const big = await rpc(url, 'createChecklist', { title: 'A big list' });
  await rpc(url, 'saveChecklistItems', { checklistId: big.id, items: items(300, 'Big') });
  await rpc(url, 'setChecklistFavorite', { id: big.id, isFavorite: true });
  const lists = [];
  for (let i = 1; i <= 30; i++) {
    const c = await rpc(url, 'createChecklist', { title: `List ${String(i).padStart(2, '0')}` });
    await rpc(url, 'saveChecklistItems', { checklistId: c.id, items: items(20, `L${i}`) });
    lists.push(c);
  }
  for (let i = 5; i < 10; i++) await rpc(url, 'setChecklistParents', { childId: lists[i].id, parentIds: [lists[i - 5].id] });
  for (const name of ['Home', 'Trips', 'Work']) {
    const g = await rpc(url, 'createGroup', { title: name });
    for (const c of lists.splice(10, 4)) await rpc(url, 'setChecklistGroup', { id: c.id, groupId: g.id });
  }
  const bigItems = await rpc(url, 'getChecklistItems', { checklistId: big.id });
  return { bigId: big.id, bigItemIds: bigItems.map((i) => i.id) };
}

// Browser.

async function newPage(browser, serverUrl) {
  const context = await browser.newContext({
    viewport: { width: 390, height: 844 },
    deviceScaleFactor: 2,
    isMobile: true,
    hasTouch: true,
  });
  const page = await context.newPage();
  const cdp = await context.newCDPSession(page);
  await cdp.send('Network.enable');
  await cdp.send('Network.setCacheDisabled', { cacheDisabled: false });
  const profile = profiles[profileName];
  if (profile) {
    await cdp.send('Network.emulateNetworkConditions', {
      offline: false, latency: profile.latency, downloadThroughput: profile.down, uploadThroughput: profile.up,
    });
  }
  if (cpu > 1) await cdp.send('Emulation.setCPUThrottlingRate', { rate: cpu });
  page.serverUrl = serverUrl;
  return page;
}

const report = async (page) => JSON.parse(await page.evaluate(() => window.checklistPerf()));
const hasHooks = (page) => page.waitForFunction(() => !!window.checklistPerf, null, { timeout: 60000 });

async function waitFor(page, predicate, what, timeout = 30000) {
  const start = Date.now();
  for (;;) {
    const r = await report(page);
    if (predicate(r)) return r;
    if (Date.now() - start > timeout) {
      fs.mkdirSync(path.join(root, 'build', 'perf'), { recursive: true });
      await page.screenshot({ path: path.join(root, 'build', 'perf', 'failure.png') });
      throw new Error(`timed out waiting for ${what} (see build/perf/failure.png)`);
    }
    await sleep(50);
  }
}

// One page load; [reloadFrom] reloads an existing page to use the HTTP cache.
async function load(page, reload) {
  if (reload) await page.reload(); else await page.goto(page.serverUrl + '/');
  await hasHooks(page);
  await waitFor(page, (r) => r.marks.firstData !== undefined, 'first data');
  await sleep(2000); // let the follow-up fetches and the socket settle
  const r = await report(page);
  const b = r.browser;
  return {
    firstPaintMs: b.paint['first-contentful-paint'],
    mainMs: r.marks.main,
    firstFrameMs: r.marks.firstFrame,
    firstDataMs: r.marks.firstData,
    downloadedKB: b.download.transferBytes / 1024,
    unpackedKB: b.download.decodedBytes / 1024,
    fetches: r.fetches.count,
    fetchesFoundNothing: r.fetches.unchanged,
  };
}

async function scenarioLoads(browser, url) {
  const cold = [];
  for (let i = 0; i < runs; i++) {
    const page = await newPage(browser, url);
    cold.push(await load(page, false));
    await page.context().close();
  }
  const page = await newPage(browser, url);
  await load(page, false);
  const warm = [];
  for (let i = 0; i < runs; i++) warm.push(await load(page, true));
  await page.context().close();
  const agg = (rows) => Object.fromEntries(Object.keys(rows[0]).map((k) => [k, round(median(rows.map((r) => r[k])))]));
  return { cold: agg(cold), warm: agg(warm) };
}

// Opens the big list and taps items, timing how long until each change shows.
async function scenarioList(browser, url, seeded) {
  const page = await newPage(browser, url);
  await load(page, false);
  await page.touchscreen.tap(195, 80); // first row: the big list
  await waitFor(page, (r) => r.rpc.checkedItemIds && r.rpc.checklistSections, 'list to open');
  await sleep(1500);

  const out = {};
  // Tapping: time from tap to the new check mark's data being on screen.
  await page.evaluate(() => window.checklistPerfReset());
  const taps = 10;
  for (let i = 0; i < taps; i++) {
    await page.touchscreen.tap(195, 92 + 56 * (i % 6));
    await waitFor(page, (r) => r.settle.count >= i + 1, `tap ${i + 1} to show`);
    await sleep(150);
  }
  await sleep(1000);
  let r = await report(page);
  out.tap = {
    onScreenP50Ms: r.settle.p50,
    onScreenMaxMs: r.settle.max,
    callP50Ms: round(median(r.settle.recent.map((s) => s.callMs))),
    callsPerTap: round(Object.values(r.rpc).reduce((a, m) => a + m.count, 0) / taps),
    refetchesPerTap: round(r.fetches.count / taps),
    refetchesFoundNothing: r.fetches.unchanged,
    downloadedPerTapKB: round(r.fetches.bytesDown / taps / 1024),
  };

  // Scrolling the 300-item list.
  await page.evaluate(() => window.checklistPerfReset());
  await page.mouse.move(195, 400);
  for (let i = 0; i < 25; i++) {
    await page.mouse.wheel(0, 350);
    await sleep(60);
  }
  await sleep(800);
  r = await report(page);
  out.scroll = {
    frames: r.frames.count,
    over16ms: r.frames.over16ms,
    over33ms: r.frames.over33ms,
    frameP50Ms: r.frames.total.p50,
    frameP95Ms: r.frames.total.p95,
    buildP95Ms: r.frames.build.p95,
    rasterP95Ms: r.frames.raster.p95,
  };

  // Someone else changes an item: time until this screen shows it.
  await page.mouse.wheel(0, -100000);
  await sleep(500);
  await page.evaluate(() => window.checklistPerfReset());
  const arrive = [];
  const notice = [];
  for (let i = 0; i < 8; i++) {
    const t0 = Date.now();
    await rpc(url, 'setItemChecked', { checklistId: seeded.bigId, itemId: seeded.bigItemIds[10 + i], checked: true });
    const rr = await waitFor(page, (x) => x.events.some((e) => e.name === 'data' && e.epochMs >= t0), 'remote change');
    arrive.push(rr.events.find((e) => e.name === 'data' && e.epochMs >= t0).epochMs - t0);
    notice.push(rr.events.find((e) => e.name === 'ws.changed' && e.epochMs >= t0).epochMs - t0);
    await sleep(300);
  }
  out.remoteChange = { noticeP50Ms: round(median(notice)), onScreenP50Ms: round(median(arrive)) };
  await page.context().close();
  return out;
}

// Output.

function flatten(obj, prefix = '') {
  return Object.entries(obj).flatMap(([k, v]) =>
    v && typeof v === 'object' ? flatten(v, `${prefix}${k}.`) : [[`${prefix}${k}`, v]]);
}

function printResults(result, baseline) {
  const old = baseline ? new Map(flatten(baseline.results)) : null;
  console.log(`\n${result.label}: profile ${result.profile}, cpu ${result.cpu}x, ${result.runs} runs, ${result.when}`);
  if (baseline) console.log(`compared with ${baseline.label} (${baseline.when})`);
  for (const [key, value] of flatten(result.results)) {
    let line = `  ${key.padEnd(34)} ${String(value).padStart(9)}`;
    const before = old?.get(key);
    if (typeof before === 'number' && typeof value === 'number') {
      const pct = before === 0 ? 0 : ((value - before) / before) * 100;
      line += `   was ${String(before).padStart(9)}  ${pct >= 0 ? '+' : ''}${pct.toFixed(0)}%`;
    }
    console.log(line);
  }
}

// Counts barely move between runs, so a change in one means something; times do.
const isCount = (key) => /(callsPerTap|refetches\w*|fetches\w*|KB)$/.test(key);

// More than 5% up, and by at least half a call or 1 KB so that tiny figures
// don't trip it.
function regressions(result, baseline) {
  const old = new Map(flatten(baseline.results));
  return flatten(result.results)
    .filter(([key, value]) => {
      const before = old.get(key);
      return isCount(key) && typeof before === 'number' && typeof value === 'number' &&
        value > before * 1.05 && value - before >= (key.endsWith('KB') ? 1 : 0.5);
    })
    .map(([key, value]) => `${key} ${old.get(key)} -> ${value}`);
}

function markdown(result, baseline) {
  const old = new Map(baseline ? flatten(baseline.results) : []);
  const table = (title, rows) => {
    const lines = [`### ${title}`, ''];
    lines.push(baseline ? `| | ${baseline.label} | ${result.label} | change |` : `| | ${result.label} |`);
    lines.push(baseline ? '| --- | ---: | ---: | ---: |' : '| --- | ---: |');
    for (const [key, value] of rows) {
      if (!baseline) {
        lines.push(`| ${key} | ${value} |`);
        continue;
      }
      const before = old.get(key);
      const pct = typeof before === 'number' && typeof value === 'number' && before !== 0
        ? `${value >= before ? '+' : ''}${(((value - before) / before) * 100).toFixed(0)}%`
        : '';
      lines.push(`| ${key} | ${before ?? '-'} | ${value} | ${pct} |`);
    }
    return lines.join('\n');
  };
  const rows = flatten(result.results);
  return [
    `## Benchmark: ${result.profile} network, ${result.cpu}x slower CPU`,
    'A rough guide only: headless Chromium, no login. What people see is on the app\'s Performance screen.',
    table('Counts and sizes', rows.filter(([k]) => isCount(k))),
    table('Times (rough: they move 10-20% between runs)', rows.filter(([k]) => !isCount(k))),
  ].join('\n\n') + '\n';
}

(async () => {
  const server = await startServer();
  let browser;
  try {
    const seeded = await seed(server.url);
    browser = await chromium.launch();
    const results = { loads: await scenarioLoads(browser, server.url) };
    Object.assign(results, await scenarioList(browser, server.url, seeded));
    const result = { label, when: new Date().toISOString(), profile: profileName, cpu, runs, results };
    fs.mkdirSync(path.join(root, 'build', 'perf'), { recursive: true });
    const file = path.join(root, 'build', 'perf', `${label}.json`);
    fs.writeFileSync(file, JSON.stringify(result, null, 2));
    const baseline = args.compare ? JSON.parse(fs.readFileSync(args.compare, 'utf8')) : null;
    printResults(result, baseline);
    if (args.markdown) fs.appendFileSync(args.markdown, markdown(result, baseline));
    if (args.regressions && baseline) {
      fs.writeFileSync(args.regressions, regressions(result, baseline).map((line) => `${line}\n`).join(''));
    }
    console.log(`\nSaved ${path.relative(root, file)}`);
  } finally {
    await browser?.close();
    await server.stop();
  }
})().catch((e) => { console.error(e); process.exit(1); });
