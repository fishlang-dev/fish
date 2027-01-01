const assert = require('node:assert/strict');
const path = require('node:path');
const { test } = require('node:test');

const {
  createTesting,
  parseTestList,
  parseTestReport,
  parseFailureLocation,
  parseDiagnosticLocation,
  findTestLine,
  planPackageRuns,
} = require('../tests.js');

// Minimal mock of the VS Code Testing and Workspace APIs.
function mockVscode(workspaceDirs, manifestsByFolder) {
  const watchers = [];
  const saveListeners = [];
  const folderListeners = [];

  function makeCollection() {
    const map = new Map();
    return {
      get size() { return map.size; },
      add(item) { map.set(item.id, item); },
      delete(id) { map.delete(id); },
      get(id) { return map.get(id); },
      replace(items) {
        map.clear();
        for (const item of items) map.set(item.id, item);
      },
      forEach(cb) {
        for (const item of map.values()) cb(item);
      },
      [Symbol.iterator]() { return map.values(); },
    };
  }

  class Position {
    constructor(line, character) {
      this.line = line;
      this.character = character;
    }
  }

  class Range {
    constructor(startLine, startChar, endLine, endChar) {
      this.start = new Position(startLine, startChar);
      this.end = new Position(endLine, endChar);
    }
  }

  class Location {
    constructor(uri, rangeOrPos) {
      this.uri = uri;
      this.range = rangeOrPos;
    }
  }

  class TestMessage {
    constructor(message) {
      this.message = message;
      this.location = undefined;
    }
  }

  class RelativePattern {
    constructor(base, pattern) {
      this.base = base;
      this.pattern = pattern;
    }
  }

  const Uri = {
    file(fsPath) {
      return { fsPath, toString: () => `file://${fsPath}` };
    },
  };

  const runs = [];
  const controllers = [];

  const api = {
    Position,
    Range,
    Location,
    TestMessage,
    RelativePattern,
    Uri,
    TestRunProfileKind: { Run: 1, Debug: 2, Coverage: 3 },
    workspace: {
      workspaceFolders: workspaceDirs.map((dir) => ({ uri: Uri.file(dir), name: path.basename(dir) })),
      async findFiles(pattern) {
        const list = manifestsByFolder.get(pattern.base.uri.fsPath) ?? [];
        return list.map((p) => Uri.file(p));
      },
      createFileSystemWatcher(glob) {
        const w = {
          glob,
          onDidCreate(fn) { w.create = fn; return { dispose() {} }; },
          onDidDelete(fn) { w.delete = fn; return { dispose() {} }; },
          onDidChange(fn) { w.change = fn; return { dispose() {} }; },
          dispose() {},
        };
        watchers.push(w);
        return w;
      },
      onDidSaveTextDocument(fn) {
        saveListeners.push(fn);
        return { dispose() {} };
      },
      onDidChangeWorkspaceFolders(fn) {
        folderListeners.push(fn);
        return { dispose() {} };
      },
    },
    tests: {
      createTestController(id, label) {
        const ctrl = {
          id,
          label,
          items: makeCollection(),
          refreshHandler: undefined,
          resolveHandler: undefined,
          profiles: [],
          createTestItem(itemId, itemLabel, uri) {
            return { id: itemId, label: itemLabel, uri, range: undefined, error: undefined, children: makeCollection() };
          },
          createRunProfile(name, kind, handler, isDefault) {
            const p = { name, kind, handler, isDefault, dispose() {} };
            ctrl.profiles.push(p);
            return p;
          },
          createTestRun(request) {
            const events = [];
            const output = [];
            const run = {
              request,
              events,
              output,
              ended: false,
              enqueued(item) { events.push({ kind: 'enqueued', id: item.id }); },
              started(item) { events.push({ kind: 'started', id: item.id }); },
              passed(item, duration) { events.push({ kind: 'passed', id: item.id, duration }); },
              skipped(item) { events.push({ kind: 'skipped', id: item.id }); },
              failed(item, message, duration) { events.push({ kind: 'failed', id: item.id, message, duration }); },
              errored(item, message, duration) { events.push({ kind: 'errored', id: item.id, message, duration }); },
              appendOutput(text, location, item) { output.push({ text, location, itemId: item?.id }); },
              end() { run.ended = true; },
            };
            runs.push(run);
            return run;
          },
          dispose() {},
        };
        controllers.push(ctrl);
        return ctrl;
      },
    },
  };

  return { api, controllers, runs, watchers, saveListeners, folderListeners };
}

function makeToken() {
  const listeners = [];
  const token = {
    isCancellationRequested: false,
    onCancellationRequested(fn) {
      listeners.push(fn);
      return { dispose() {} };
    },
    cancel() {
      token.isCancellationRequested = true;
      for (const fn of listeners) fn();
    },
  };
  return token;
}

test('parseTestList parses multi-file output and preserves nested separators', () => {
  const out = [
    'src/math.fsh > adds numbers',
    'src/math.fsh > suite > subtracts numbers',
    'tests/extra.fsh > doc example at tests/extra.fsh:12',
    '',
    'no tests found',
  ].join('\r\n');

  assert.deepEqual(parseTestList(out), [
    { file: 'src/math.fsh', name: 'adds numbers' },
    { file: 'src/math.fsh', name: 'suite > subtracts numbers' },
    { file: 'tests/extra.fsh', name: 'doc example at tests/extra.fsh:12' },
  ]);
  assert.deepEqual(parseTestList('no tests found\n'), []);
  assert.deepEqual(parseTestList('shard 1/2 has no test files\n'), []);
});

test('parseTestReport parses JSON reporter output and ignores invalid input', () => {
  const json = JSON.stringify({
    version: 1,
    passed: 1,
    failed: 1,
    flaky: 0,
    skipped: 0,
    todo: 0,
    durationMs: 18,
    tests: [
      { file: 'src/a.fsh', name: 'ok', status: 'passed', durationMs: 3 },
      { file: 'src/a.fsh', name: 'bad', status: 'failed', durationMs: 15, output: 'boom' },
    ],
  });
  const parsed = parseTestReport(json + '\n');
  assert.equal(parsed.passed, 1);
  assert.equal(parsed.tests.length, 2);

  // Tolerates trailing JSON line after stray stdout.
  const withPrefix = 'compiling...\n' + json + '\n';
  assert.equal(parseTestReport(withPrefix).tests.length, 2);

  assert.equal(parseTestReport(''), undefined);
  assert.equal(parseTestReport('not json'), undefined);
});

test('parseFailureLocation extracts direct panic site and resolves std: backtrace frames', () => {
  const direct = [
    '\x1b[1mpanicked at src/math.fsh:14:3:\x1b[0m',
    '  14 |   expect(1).toBe(2);',
    '     |   ^',
    'expected 2, got 1',
    'stack backtrace:',
    '  0: main at src/math.fsh:14:3',
  ].join('\n');
  const loc1 = parseFailureLocation(direct, 'src/math.fsh', 10, 'test failed');
  assert.equal(loc1.file, 'src/math.fsh');
  assert.equal(loc1.line, 14);
  assert.equal(loc1.col, 3);
  assert.match(loc1.message, /expected 2, got 1/);

  const viaStd = [
    'panicked at std:test:88:5:',
    'assertion failed',
    'stack backtrace:',
    '  0: std::test::expect at std:test:88:5',
    '  1: test_add at src/math.fsh:22:7',
  ].join('\n');
  const loc2 = parseFailureLocation(viaStd, 'src/math.fsh', 10, 'test failed');
  assert.equal(loc2.file, 'src/math.fsh');
  assert.equal(loc2.line, 22);
  assert.equal(loc2.col, 7);
  assert.equal(loc2.message, 'assertion failed');

  const fallback = parseFailureLocation('plain error', 'src/math.fsh', 5, 'test failed');
  assert.equal(fallback.file, 'src/math.fsh');
  assert.equal(fallback.line, 5);
  assert.equal(fallback.message, 'plain error');
});

test('parseDiagnosticLocation parses fishc compiler errors', () => {
  const err = "src/math.fsh:8:5: error[E0100]: cannot find value 'x'\n";
  assert.deepEqual(parseDiagnosticLocation(err), {
    file: 'src/math.fsh',
    line: 8,
    col: 5,
    message: "cannot find value 'x'",
  });
  assert.equal(parseDiagnosticLocation('unrelated'), undefined);
});

test('findTestLine locates test, it, property, marked tests, and doc examples', () => {
  const src = [
    'import { expect } from "std:test";',
    '',
    'test("adds numbers", () => {});',
    "  it.skip('skips this', () => {});",
    'property("commutative", (a: i64) => {});',
    'test("has \\"quote\\"", () => {});',
  ].join('\n');

  assert.equal(findTestLine(src, 'adds numbers'), 2);
  assert.equal(findTestLine(src, 'skips this'), 3);
  assert.equal(findTestLine(src, 'commutative'), 4);
  assert.equal(findTestLine(src, 'has "quote"'), 5);
  assert.equal(findTestLine(src, 'doc example at src/lib.fsh:19'), 18);
  assert.equal(findTestLine(src, 'missing'), undefined);
});

test('planPackageRuns chooses whole-package, single-test, or per-file invocations', () => {
  const a1 = { file: 'src/a.fsh', name: 'one' };
  const a2 = { file: 'src/a.fsh', name: 'two' };
  const b1 = { file: 'src/b.fsh', name: 'three' };

  assert.deepEqual(planPackageRuns([a1, a2, b1], 3), [
    { args: ['test', '--reporter', 'json'], targets: [a1, a2, b1] },
  ]);
  assert.deepEqual(planPackageRuns([a1], 3), [
    { args: ['test', '--reporter', 'json', '--', 'one'], targets: [a1] },
  ]);
  assert.deepEqual(planPackageRuns([a1, b1], 3), [
    { args: ['test', '--reporter', 'json', '--', 'src/a.fsh'], targets: [a1] },
    { args: ['test', '--reporter', 'json', '--', 'src/b.fsh'], targets: [b1] },
  ]);

  // Dash-prefixed test and file names stay positional after `--`.
  const dashTest = { file: '-weird.fsh', name: '--update' };
  const dashOther = { file: '-other.fsh', name: '-u' };
  assert.deepEqual(planPackageRuns([dashTest], 2), [
    { args: ['test', '--reporter', 'json', '--', '--update'], targets: [dashTest] },
  ]);
  assert.deepEqual(planPackageRuns([dashTest, dashOther], 3), [
    { args: ['test', '--reporter', 'json', '--', '-weird.fsh'], targets: [dashTest] },
    { args: ['test', '--reporter', 'json', '--', '-other.fsh'], targets: [dashOther] },
  ]);
});

test('controller discovers tests with ranges and reports passed, failed, and skipped results', async () => {
  const pkgDir = '/ws/app';
  const manifests = new Map([[pkgDir, [path.join(pkgDir, 'fish.toml')]]]);
  const { api, controllers, runs } = mockVscode([pkgDir], manifests);

  const calls = [];
  const sources = {
    [path.join(pkgDir, 'src/math.fsh')]: [
      'test("adds", () => {});',
      'test("fails", () => {',
      '  expect(1).toBe(2);',
      '});',
      'test.skip("later", () => {});',
    ].join('\n'),
  };

  const testing = createTesting(api, {
    fishc: () => '/usr/local/bin/fishc',
    readFile: (p) => sources[p] ?? '',
    async runProcess(cmd, args, cwd) {
      calls.push({ cmd, args, cwd });
      if (args.includes('--list')) {
        return {
          code: 0,
          stdout: [
            'src/math.fsh > adds',
            'src/math.fsh > fails',
            'src/math.fsh > later',
          ].join('\n') + '\n',
          stderr: '',
          cancelled: false,
        };
      }
      return {
        code: 1,
        stdout: JSON.stringify({
          version: 1,
          passed: 1,
          failed: 1,
          flaky: 0,
          skipped: 1,
          todo: 0,
          durationMs: 25,
          tests: [
            { file: 'src/math.fsh', name: 'adds', status: 'passed', durationMs: 4 },
            {
              file: 'src/math.fsh',
              name: 'fails',
              status: 'failed',
              durationMs: 12,
              output: 'panicked at src/math.fsh:3:3:\nexpected 2, got 1\n',
            },
            { file: 'src/math.fsh', name: 'later', status: 'skipped', reason: 'wip' },
          ],
        }),
        stderr: '',
        cancelled: false,
      };
    },
  });

  assert.equal(controllers.length, 1);
  assert.equal(controllers[0].id, 'fishTests');
  assert.equal(controllers[0].label, 'Fish Tests');

  await testing.refresh(makeToken());
  const fileItem = controllers[0].items.get(`file:${pkgDir}::src/math.fsh`);
  assert.ok(fileItem, 'file item created');
  assert.equal(fileItem.children.size, 3);

  const addsItem = fileItem.children.get(`test:${pkgDir}::src/math.fsh::adds`);
  const failsItem = fileItem.children.get(`test:${pkgDir}::src/math.fsh::fails`);
  assert.equal(addsItem.range.start.line, 0);
  assert.equal(failsItem.range.start.line, 1);

  await testing.runHandler({ include: undefined, exclude: undefined }, makeToken());
  assert.equal(runs.length, 1);
  const run = runs[0];
  assert.equal(run.ended, true);
  assert.deepEqual(calls[1].args, ['test', '--reporter', 'json']);

  const passed = run.events.find((e) => e.kind === 'passed' && e.id === addsItem.id);
  const failed = run.events.find((e) => e.kind === 'failed' && e.id === failsItem.id);
  const skipped = run.events.find((e) => e.kind === 'skipped');
  assert.ok(passed);
  assert.equal(passed.duration, 4);
  assert.ok(failed);
  assert.equal(failed.message.message, 'expected 2, got 1');
  assert.equal(failed.message.location.uri.fsPath, path.join(pkgDir, 'src/math.fsh'));
  assert.equal(failed.message.location.range.line, 2);
  assert.equal(failed.message.location.range.character, 2);
  assert.ok(skipped);
  assert.equal(run.output.length, 1);

  // Running a single test passes its name as filter after `--`.
  await testing.runHandler({ include: [addsItem], exclude: undefined }, makeToken());
  assert.deepEqual(calls[2].args, ['test', '--reporter', 'json', '--', 'adds']);
});

test('controller reports compile errors, missing fishc, and respects cancellation', async () => {
  const pkgDir = '/ws/app';
  const manifests = new Map([[pkgDir, [path.join(pkgDir, 'fish.toml')]]]);
  const { api, controllers, runs } = mockVscode([pkgDir], manifests);

  let mode = 'compile-err';
  const testing = createTesting(api, {
    fishc: () => 'fishc',
    readFile: () => 'test("a", () => {});\n',
    async runProcess(_cmd, args, _cwd, token) {
      if (args.includes('--list')) {
        return { code: 0, stdout: 'src/a.fsh > a\n', stderr: '', cancelled: false };
      }
      if (mode === 'compile-err') {
        return {
          code: 1,
          stdout: '',
          stderr: "src/a.fsh:4:2: error[E0100]: undefined name 'z'\n",
          cancelled: false,
        };
      }
      if (mode === 'missing') {
        return { code: null, stdout: '', stderr: '', error: new Error('spawn fishc ENOENT'), cancelled: false };
      }
      // Cancelled run
      token.cancel();
      return { code: null, stdout: '', stderr: '', cancelled: true };
    },
  });

  await testing.refresh(makeToken());
  const fileItem = controllers[0].items.get(`file:${pkgDir}::src/a.fsh`);
  const testItem = fileItem.children.get(`test:${pkgDir}::src/a.fsh::a`);

  // Compile error attaches diagnostic location.
  await testing.runHandler({ include: [testItem] }, makeToken());
  const errEvent = runs[0].events.find((e) => e.kind === 'errored');
  assert.ok(errEvent);
  assert.equal(errEvent.message.message, "undefined name 'z'");
  assert.equal(errEvent.message.location.range.line, 3);
  assert.equal(errEvent.message.location.range.character, 1);
  assert.equal(runs[0].ended, true);

  // Missing fishc marks test errored with clear message.
  mode = 'missing';
  await testing.runHandler({ include: [testItem] }, makeToken());
  const missingEvent = runs[1].events.find((e) => e.kind === 'errored');
  assert.ok(missingEvent);
  assert.match(missingEvent.message.message, /Could not run fishc/);
  assert.equal(runs[1].ended, true);

  // Cancellation ends run cleanly without marking failed/errored.
  mode = 'cancel';
  await testing.runHandler({ include: [testItem] }, makeToken());
  assert.equal(runs[2].events.some((e) => e.kind === 'failed' || e.kind === 'errored'), false);
  assert.equal(runs[2].ended, true);
});

test('concurrent refresh preserves newer tree and dispose prevents post-dispose mutations', async () => {
  const pkgDir = '/ws/app';
  const manifests = new Map([[pkgDir, [path.join(pkgDir, 'fish.toml')]]]);
  const { api, controllers } = mockVscode([pkgDir], manifests);

  const resolvers = [];
  const cancelStates = [];
  const testing = createTesting(api, {
    fishc: () => 'fishc',
    readFile: () => '',
    runProcess(_cmd, _args, _cwd, token) {
      const idx = resolvers.length;
      cancelStates.push(false);
      token?.onCancellationRequested?.(() => { cancelStates[idx] = true; });
      return new Promise((resolve) => {
        resolvers.push(resolve);
      });
    },
  });

  // Start refresh 1, then start refresh 2 before refresh 1 finishes.
  const first = testing.refresh();
  await new Promise((r) => setImmediate(r));
  const second = testing.refresh();
  await new Promise((r) => setImmediate(r));

  assert.equal(cancelStates[0], true, 'earlier refresh was cancelled');
  assert.equal(cancelStates[1], false, 'newer refresh stays active');

  // Resolve newer refresh first, then resolve stale earlier refresh afterward.
  resolvers[1]({ code: 0, stdout: 'src/new.fsh > newer\n', stderr: '', cancelled: false });
  await second;
  resolvers[0]({ code: 0, stdout: 'src/old.fsh > older\n', stderr: '', cancelled: false });
  await first;

  assert.ok(controllers[0].items.get(`file:${pkgDir}::src/new.fsh`), 'newer tree preserved');
  assert.equal(controllers[0].items.get(`file:${pkgDir}::src/old.fsh`), undefined, 'stale tree discarded');

  // Start refresh 3, dispose before it resolves, then resolve it: items must not change.
  const third = testing.refresh();
  await new Promise((r) => setImmediate(r));
  for (const d of testing.disposables) d.dispose();
  assert.equal(cancelStates[2], true, 'in-flight refresh cancelled on dispose');
  resolvers[2]({ code: 0, stdout: 'src/after-dispose.fsh > ghost\n', stderr: '', cancelled: false });
  await third;

  assert.equal(controllers[0].items.get(`file:${pkgDir}::src/after-dispose.fsh`), undefined, 'no mutation after dispose');
  assert.ok(controllers[0].items.get(`file:${pkgDir}::src/new.fsh`), 'previous tree untouched');
});
