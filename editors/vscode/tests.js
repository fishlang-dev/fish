// Fish tests in VS Code's Test Explorer: discovers a package's tests with `fishc test --list`,
// runs them with `fishc test --reporter json`, and places each failure at the line it happened.
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const ANSI = /\x1b\[[0-?]*[ -/]*[@-~]/g;
const EXCLUDE_GLOB = '**/{node_modules,.git,build,target,.fish}/**';

function stripAnsi(text) {
  return String(text ?? '').replace(ANSI, '');
}

// Parses `fishc test --list` stdout, where each test is `<file> > <name>` on its own line.
function parseTestList(stdout) {
  const entries = [];
  for (const raw of String(stdout ?? '').split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line === 'no tests found' || /^shard \d+\/\d+ has no test files$/.test(line)) continue;
    const sep = line.indexOf(' > ');
    if (sep <= 0) continue;
    const file = line.slice(0, sep);
    const name = line.slice(sep + 3);
    if (file && name) entries.push({ file, name });
  }
  return entries;
}

// Parses `fishc test --reporter json` stdout into its report object, or undefined if none.
function parseTestReport(stdout) {
  const trimmed = String(stdout ?? '').trim();
  if (!trimmed) return undefined;
  try {
    const parsed = JSON.parse(trimmed);
    if (parsed && Array.isArray(parsed.tests)) return parsed;
  } catch {}
  const lines = trimmed.split(/\r?\n/);
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i].trim();
    if (!line.startsWith('{')) continue;
    try {
      const parsed = JSON.parse(line);
      if (parsed && Array.isArray(parsed.tests)) return parsed;
    } catch {}
  }
  return undefined;
}

function parseSite(place) {
  const withCol = /^(.+):([0-9]+):([0-9]+)$/.exec(place);
  if (withCol) {
    const line = Number.parseInt(withCol[2], 10);
    const col = Number.parseInt(withCol[3], 10);
    if (line > 0) return { file: withCol[1], line, col: col > 0 ? col : undefined };
  }
  const withLine = /^(.+):([0-9]+)$/.exec(place);
  if (withLine) {
    const line = Number.parseInt(withLine[2], 10);
    if (line > 0) return { file: withLine[1], line, col: undefined };
  }
  return undefined;
}

function findBacktraceSite(lines) {
  const btAt = lines.findIndex((l) => l.trim() === 'stack backtrace:');
  if (btAt < 0) return undefined;
  for (let i = btAt + 1; i < lines.length; i++) {
    const idx = lines[i].lastIndexOf(' at ');
    if (idx < 0) continue;
    const site = parseSite(lines[i].slice(idx + 4).trim());
    if (!site || site.file.startsWith('std:') || site.file.startsWith('<')) continue;
    return site;
  }
  return undefined;
}

// Extracts the inner assertion or panic file, 1-based line/col, and message from a failing test's
// output, falling back to the test's own file and line when no `panicked at` site is present.
function parseFailureLocation(output, fallbackFile, fallbackLine, fallbackMessage) {
  const plain = stripAnsi(output).replace(/\r\n?/g, '\n');
  const lines = plain.split('\n');
  const panicAt = lines.findIndex((l) => l.startsWith('panicked at '));
  if (panicAt >= 0) {
    let place = lines[panicAt].slice('panicked at '.length);
    if (place.endsWith(':')) place = place.slice(0, -1);
    let file = fallbackFile;
    let line = fallbackLine;
    let col;
    const direct = parseSite(place);
    if (direct) {
      const userSite = direct.file.startsWith('std:') ? findBacktraceSite(lines) : undefined;
      const chosen = userSite ?? direct;
      file = chosen.file;
      line = chosen.line;
      col = chosen.col;
    }
    const reasonLines = [];
    for (let i = panicAt + 1; i < lines.length; i++) {
      if (lines[i] === 'stack backtrace:') break;
      reasonLines.push(lines[i]);
    }
    const reason = reasonLines.join('\n').trim();
    const message = reason || plain.trim() || fallbackMessage;
    return { file, line, col, message };
  }
  const trimmed = plain.trim();
  return { file: fallbackFile, line: fallbackLine, col: undefined, message: trimmed || fallbackMessage };
}

// Parses the first compiler diagnostic location (`file:line:col: error: ...`) from stderr, if any.
function parseDiagnosticLocation(stderr) {
  for (const raw of stripAnsi(stderr).split(/\r?\n/)) {
    const m = /^(.+?):(\d+):(\d+): (?:error|warning)(?:\[\w+\])?: (.*)$/.exec(raw);
    if (m) return { file: m[1], line: Number.parseInt(m[2], 10), col: Number.parseInt(m[3], 10), message: m[4] };
  }
  return undefined;
}

function unescapeString(raw) {
  return raw.replace(/\\(.)/g, (_, ch) => {
    if (ch === 'n') return '\n';
    if (ch === 'r') return '\r';
    if (ch === 't') return '\t';
    return ch;
  });
}

// Returns the 0-based line number declaring `name` in `source`, or undefined if not found.
function findTestLine(source, name) {
  const doc = /^doc example at .+:(\d+)$/.exec(name);
  if (doc) {
    const line = Number.parseInt(doc[1], 10);
    return line > 0 ? line - 1 : undefined;
  }
  const lines = String(source ?? '').split(/\r?\n/);
  const pattern = /^\s*(?:test|it|property)(?:\.[a-zA-Z_]\w*)?\s*\(\s*(['"`])((?:\\.|(?!\1).)*)\1/;
  for (let i = 0; i < lines.length; i++) {
    const m = pattern.exec(lines[i]);
    if (m && unescapeString(m[2]) === name) return i;
  }
  return undefined;
}

// Chooses the smallest set of `fishc test --reporter json` invocations for `selected` within a
// package whose total discovered tests count is `totalInPkg`.
function planPackageRuns(selected, totalInPkg) {
  if (selected.length === 0) return [];
  if (selected.length === totalInPkg) {
    return [{ args: ['test', '--reporter', 'json'], targets: selected }];
  }
  if (selected.length === 1) {
    return [{ args: ['test', '--reporter', 'json', '--', selected[0].name], targets: selected }];
  }
  const byFile = new Map();
  for (const t of selected) {
    let list = byFile.get(t.file);
    if (!list) {
      list = [];
      byFile.set(t.file, list);
    }
    list.push(t);
  }
  const plans = [];
  for (const [file, targets] of byFile) {
    plans.push({ args: ['test', '--reporter', 'json', '--', file], targets });
  }
  return plans;
}

function crlf(text) {
  return String(text ?? '').replace(/\r?\n/g, '\r\n');
}

function defaultSpawn(command, args, cwd, token) {
  return new Promise((resolve) => {
    let settled = false;
    let stdout = '';
    let stderr = '';
    let child;
    try {
      child = spawn(command, args, { cwd });
    } catch (err) {
      resolve({ code: null, stdout: '', stderr: '', error: err, cancelled: false });
      return;
    }
    const finish = (result) => {
      if (settled) return;
      settled = true;
      cancelSub?.dispose?.();
      resolve(result);
    };
    const cancelSub = token?.onCancellationRequested(() => {
      try {
        child.kill('SIGTERM');
      } catch {}
      finish({ code: null, stdout, stderr, error: undefined, cancelled: true });
    });
    if (token?.isCancellationRequested) {
      try {
        child.kill('SIGTERM');
      } catch {}
      finish({ code: null, stdout, stderr, error: undefined, cancelled: true });
      return;
    }
    child.stdout?.on('data', (chunk) => { stdout += chunk.toString(); });
    child.stderr?.on('data', (chunk) => { stderr += chunk.toString(); });
    child.on('error', (error) => finish({ code: null, stdout, stderr, error, cancelled: false }));
    child.on('close', (code) => finish({ code, stdout, stderr, error: undefined, cancelled: false }));
  });
}

function createTesting(vscodeApi, deps) {
  const fishc = deps.fishc;
  const runProcess = deps.runProcess ?? defaultSpawn;
  const readFile = deps.readFile ?? ((p) => fs.readFileSync(p, 'utf8'));
  const exists = deps.exists ?? ((p) => fs.existsSync(p));

  const controller = vscodeApi.tests.createTestController('fishTests', 'Fish Tests');
  const meta = new Map();
  let refreshTimer;
  let refreshSeq = 0;
  let activeRefreshCancel;
  let disposed = false;

  function makeCancelToken(outer) {
    let cancelled = Boolean(outer?.isCancellationRequested);
    const listeners = new Set();
    const cancel = () => {
      if (cancelled) return;
      cancelled = true;
      for (const fn of listeners) {
        try { fn(); } catch {}
      }
      listeners.clear();
    };
    const outerSub = outer?.onCancellationRequested?.(cancel);
    const token = {
      get isCancellationRequested() { return cancelled; },
      onCancellationRequested(fn) {
        if (cancelled) {
          fn();
          return { dispose() {} };
        }
        listeners.add(fn);
        return { dispose() { listeners.delete(fn); } };
      },
    };
    return {
      token,
      cancel,
      dispose() {
        outerSub?.dispose?.();
        listeners.clear();
      },
    };
  }

  function itemLocation(pkgDir, file, line, col) {
    const abs = path.isAbsolute(file) ? file : path.join(pkgDir, file);
    const l = Math.max(0, (line ?? 1) - 1);
    const c = Math.max(0, (col ?? 1) - 1);
    return new vscodeApi.Location(vscodeApi.Uri.file(abs), new vscodeApi.Position(l, c));
  }

  async function discoverPackages() {
    const folders = vscodeApi.workspace.workspaceFolders ?? [];
    const seen = new Set();
    const dirs = [];
    for (const folder of folders) {
      if (typeof vscodeApi.workspace.findFiles === 'function' && typeof vscodeApi.RelativePattern === 'function') {
        const manifests = await vscodeApi.workspace.findFiles(
          new vscodeApi.RelativePattern(folder, '**/fish.toml'),
          EXCLUDE_GLOB,
        );
        for (const uri of manifests) {
          const dir = path.dirname(uri.fsPath);
          if (!seen.has(dir)) {
            seen.add(dir);
            dirs.push({ dir, folder });
          }
        }
      } else {
        const rootManifest = path.join(folder.uri.fsPath, 'fish.toml');
        if (exists(rootManifest) && !seen.has(folder.uri.fsPath)) {
          seen.add(folder.uri.fsPath);
          dirs.push({ dir: folder.uri.fsPath, folder });
        }
      }
    }
    dirs.sort((a, b) => a.dir.localeCompare(b.dir));
    return dirs;
  }

  async function refresh(token) {
    if (disposed || token?.isCancellationRequested) return;
    activeRefreshCancel?.();
    const seq = ++refreshSeq;
    const combined = makeCancelToken(token);
    activeRefreshCancel = combined.cancel;
    const stale = () => disposed || seq !== refreshSeq || combined.token.isCancellationRequested;

    try {
      const packages = await discoverPackages();
      if (stale()) return;
      const multi = packages.length > 1;
      const nextRoot = [];
      const nextMeta = new Map();

      for (const { dir, folder } of packages) {
        if (stale()) return;
        const res = await runProcess(fishc(), ['test', '--list'], dir, combined.token);
        if (res.cancelled || stale()) return;

        let parentCollection = nextRoot;
        let pkgItem;
        if (multi) {
          const rel = path.relative(folder.uri.fsPath, dir) || path.basename(dir);
          pkgItem = controller.createTestItem(`pkg:${dir}`, rel, vscodeApi.Uri.file(dir));
          nextMeta.set(pkgItem.id, { kind: 'package', pkgDir: dir });
          nextRoot.push(pkgItem);
          parentCollection = pkgItem.children;
        }

        if (res.error || res.code !== 0) {
          const detail = res.error
            ? `Could not run ${fishc()}: ${res.error.message}`
            : (res.stderr || res.stdout || `fishc test --list exited with code ${res.code}`).trim();
          if (pkgItem) {
            pkgItem.error = detail;
          } else {
            const errItem = controller.createTestItem(`pkg:${dir}`, path.basename(dir), vscodeApi.Uri.file(dir));
            errItem.error = detail;
            nextMeta.set(errItem.id, { kind: 'package', pkgDir: dir });
            nextRoot.push(errItem);
          }
          continue;
        }

        const listed = parseTestList(res.stdout);
        const byFile = new Map();
        for (const entry of listed) {
          let list = byFile.get(entry.file);
          if (!list) {
            list = [];
            byFile.set(entry.file, list);
          }
          list.push(entry.name);
        }

        for (const [relFile, names] of byFile) {
          const absFile = path.join(dir, relFile);
          const fileUri = vscodeApi.Uri.file(absFile);
          const fileItem = controller.createTestItem(`file:${dir}::${relFile}`, relFile, fileUri);
          nextMeta.set(fileItem.id, { kind: 'file', pkgDir: dir, file: relFile });

          let source = '';
          try {
            source = readFile(absFile);
          } catch {}

          const counts = new Map();
          for (const name of names) {
            const seenCount = (counts.get(name) ?? 0) + 1;
            counts.set(name, seenCount);
            const suffix = seenCount === 1 ? '' : `::#${seenCount}`;
            const testItem = controller.createTestItem(`test:${dir}::${relFile}::${name}${suffix}`, name, fileUri);
            const line = findTestLine(source, name);
            if (line !== undefined) {
              testItem.range = new vscodeApi.Range(line, 0, line, 0);
            }
            nextMeta.set(testItem.id, { kind: 'test', pkgDir: dir, file: relFile, name });
            fileItem.children.add(testItem);
          }

          if (Array.isArray(parentCollection)) parentCollection.push(fileItem);
          else parentCollection.add(fileItem);
        }
      }

      if (stale()) return;
      meta.clear();
      for (const [k, v] of nextMeta) meta.set(k, v);
      controller.items.replace(nextRoot);
    } finally {
      combined.dispose();
      if (activeRefreshCancel === combined.cancel) activeRefreshCancel = undefined;
    }
  }

  function scheduleRefresh() {
    if (disposed) return;
    clearTimeout(refreshTimer);
    refreshTimer = setTimeout(() => {
      if (!disposed) refresh().catch(() => {});
    }, 150);
  }

  function collectLeaves(items, excluded, out) {
    items.forEach((item) => {
      if (excluded.has(item)) return;
      const info = meta.get(item.id);
      if (info?.kind === 'test') {
        out.push({ item, ...info });
      } else {
        collectLeaves(item.children, excluded, out);
      }
    });
  }

  function countPackageTests(pkgDir) {
    let count = 0;
    for (const info of meta.values()) {
      if (info.kind === 'test' && info.pkgDir === pkgDir) count++;
    }
    return count;
  }

  async function runHandler(request, token) {
    const run = controller.createTestRun(request);
    try {
      if (controller.items.size === 0 && !token.isCancellationRequested) {
        await refresh(token);
      }
      if (token.isCancellationRequested) return;

      const excluded = new Set(request.exclude ?? []);
      const roots = request.include ? request.include : controller.items;
      const targets = [];
      collectLeaves(roots, excluded, targets);
      if (targets.length === 0) return;

      for (const t of targets) run.enqueued?.(t.item);

      const byPkg = new Map();
      for (const t of targets) {
        let list = byPkg.get(t.pkgDir);
        if (!list) {
          list = [];
          byPkg.set(t.pkgDir, list);
        }
        list.push(t);
      }

      for (const [pkgDir, pkgTargets] of byPkg) {
        if (token.isCancellationRequested) break;
        const plans = planPackageRuns(pkgTargets, countPackageTests(pkgDir));
        for (const plan of plans) {
          if (token.isCancellationRequested) break;
          for (const t of plan.targets) run.started(t.item);

          const res = await runProcess(fishc(), plan.args, pkgDir, token);
          if (res.cancelled || token.isCancellationRequested) break;

          if (res.error) {
            const text = `Could not run ${fishc()}: ${res.error.message}`;
            run.appendOutput(`${crlf(text)}\r\n`);
            const msg = new vscodeApi.TestMessage(text);
            for (const t of plan.targets) run.errored(t.item, msg);
            continue;
          }

          if (res.stderr) run.appendOutput(crlf(res.stderr));

          const report = parseTestReport(res.stdout);
          if (!report) {
            const text = (res.stderr || res.stdout || `fishc test failed (exit ${res.code})`).trim();
            if (!res.stderr && text) run.appendOutput(`${crlf(text)}\r\n`);
            const diag = parseDiagnosticLocation(res.stderr || res.stdout);
            const msg = new vscodeApi.TestMessage(diag ? diag.message : text);
            if (diag) msg.location = itemLocation(pkgDir, diag.file, diag.line, diag.col);
            for (const t of plan.targets) run.errored(t.item, msg);
            continue;
          }

          const recordsByKey = new Map();
          for (const rec of report.tests) {
            const key = `${rec.file}::${rec.name}`;
            if (!recordsByKey.has(key)) recordsByKey.set(key, rec);
          }

          for (const t of plan.targets) {
            const rec = recordsByKey.get(`${t.file}::${t.name}`);
            if (!rec) {
              run.skipped(t.item);
              continue;
            }
            if (rec.status === 'passed') {
              run.passed(t.item, rec.durationMs);
            } else if (rec.status === 'skipped' || rec.status === 'todo') {
              run.skipped(t.item);
            } else {
              const fallbackLine = t.item.range ? t.item.range.start.line + 1 : undefined;
              const fallbackMsg = rec.status === 'flaky' ? (rec.reason || 'flaky') : 'test failed';
              const loc = parseFailureLocation(rec.output, rec.file, fallbackLine, fallbackMsg);
              const msg = new vscodeApi.TestMessage(loc.message);
              msg.location = itemLocation(pkgDir, loc.file, loc.line, loc.col);
              if (rec.output) run.appendOutput(`${crlf(rec.output)}\r\n`, msg.location, t.item);
              run.failed(t.item, msg, rec.durationMs);
            }
          }
        }
      }
    } finally {
      run.end();
    }
  }

  controller.refreshHandler = (token) => refresh(token);
  controller.resolveHandler = async (item) => {
    if (!item) await refresh();
  };

  const profile = controller.createRunProfile('Run', vscodeApi.TestRunProfileKind.Run, runHandler, true);

  const disposables = [controller, profile];
  if (typeof vscodeApi.workspace.createFileSystemWatcher === 'function') {
    const fshWatcher = vscodeApi.workspace.createFileSystemWatcher('**/*.fsh');
    const manifestWatcher = vscodeApi.workspace.createFileSystemWatcher('**/fish.toml');
    disposables.push(
      fshWatcher,
      manifestWatcher,
      fshWatcher.onDidCreate(scheduleRefresh),
      fshWatcher.onDidDelete(scheduleRefresh),
      fshWatcher.onDidChange(scheduleRefresh),
      manifestWatcher.onDidCreate(scheduleRefresh),
      manifestWatcher.onDidDelete(scheduleRefresh),
      manifestWatcher.onDidChange(scheduleRefresh),
    );
  }
  if (typeof vscodeApi.workspace.onDidSaveTextDocument === 'function') {
    disposables.push(vscodeApi.workspace.onDidSaveTextDocument((doc) => {
      if (doc.uri.fsPath.endsWith('.fsh') || path.basename(doc.uri.fsPath) === 'fish.toml') {
        scheduleRefresh();
      }
    }));
  }
  if (typeof vscodeApi.workspace.onDidChangeWorkspaceFolders === 'function') {
    disposables.push(vscodeApi.workspace.onDidChangeWorkspaceFolders(scheduleRefresh));
  }
  disposables.push({
    dispose: () => {
      disposed = true;
      clearTimeout(refreshTimer);
      activeRefreshCancel?.();
    },
  });

  return { controller, profile, refresh, runHandler, disposables };
}

function testing(fishc) {
  const vscode = require('vscode');
  return createTesting(vscode, { fishc }).disposables;
}

module.exports = {
  testing,
  createTesting,
  parseTestList,
  parseTestReport,
  parseFailureLocation,
  parseDiagnosticLocation,
  findTestLine,
  planPackageRuns,
};
