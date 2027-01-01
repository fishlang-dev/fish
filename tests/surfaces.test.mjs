import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import test from "node:test";

import {
  buildAddonArgs,
  compileAddon,
  resolveFishc,
} from "../bun/dist/core.js";
import {
  countErrors,
  diagnosticSelection,
  formatMissingShare,
  formatOutput as formatPlaygroundOutput,
  formatStatus,
  isValidShareId,
  keyAction,
  renderAnswer,
  sampleProgram,
  textOffset,
} from "../playground/public/playground.core.js";
import {
  checkCompilerOutput,
  encodeRequest,
  formatFailure,
  isStackOverflow,
  stackOverflowAnswer,
} from "../playground/public/worker.core.js";
import {
  encodeEvent,
  evaluateVerdict,
  extractErrorCodes,
  formatDiagnostic,
  formatOutput as formatStudyOutput,
  isRunShortcut,
  renderStudyAnswer,
} from "../study/public/study.core.js";
import {
  CODELLDB,
  CPPTOOLS,
  buildDebugArgs,
  buildTestDebugArgs,
  cppdbgMiMode,
  debugBinaryName,
  debugFileCommandName,
  debugTestCommandName,
  defaultLaunchConfig,
  findTestIndex,
  formatBuildFailure,
  formatMissingPackage,
  formatMissingTest,
  nativeDebuggerKind,
  substituteVariables,
  validateDebugProgram,
  validateDebuggerInstalled,
} from "../editors/vscode/dist/debug.core.mjs";
import {
  BORROWS_SCHEME,
  EXPLAIN_SCHEME,
  borrowsUriPath,
  buildTaskSpec,
  configKeysToWatch,
  defaultTaskCommands,
  documentSelectors,
  explainUriPath,
  findPackageDir,
  makeServerOptions,
  resolveFishcPath,
  shouldKeepCodeLens,
} from "../editors/vscode/dist/extension.core.mjs";

test("bun core resolves fishc, builds args, and handles compile success and failure", () => {
  assert.equal(resolveFishc("/custom/fishc", "/env/fishc"), "/custom/fishc");
  assert.equal(resolveFishc("", "/env/fishc"), "/env/fishc");
  assert.equal(resolveFishc("", ""), "fishc");
  assert.deepEqual(buildAddonArgs("/bin/fishc", "a.fsh", false), [
    "/bin/fishc",
    "build",
    "--addon",
    "a.fsh",
    "--cache",
  ]);
  assert.deepEqual(buildAddonArgs("/bin/fishc", "a.fsh", true), [
    "/bin/fishc",
    "build",
    "--addon",
    "a.fsh",
    "--cache",
    "--release",
  ]);

  const missingHost = {
    env: () => "",
    which: () => "",
    spawnSync: () => ({ exitCode: 0, stdout: "", stderr: "" }),
    writeStderr: () => {},
  };
  const missing = compileAddon(missingHost, "mod.fsh", "", false);
  assert.equal(missing.ok, false);
  assert.match(missing.error, /importing mod\.fsh needs fishc/);

  const warnings = [];
  const okHost = {
    env: (name) => (name === "FISHC" ? "/opt/fishc" : ""),
    which: (cmd) => cmd,
    spawnSync: (args) => {
      assert.deepEqual(args, [
        "/opt/fishc",
        "build",
        "--addon",
        "mod.fsh",
        "--cache",
        "--release",
      ]);
      return {
        exitCode: 0,
        stdout: "/cache/mod.node\n",
        stderr: "warning: unused\n",
      };
    },
    writeStderr: (t) => warnings.push(t),
  };
  const ok = compileAddon(okHost, "mod.fsh", "", true);
  assert.equal(ok.ok, true);
  assert.equal(ok.addonPath, "/cache/mod.node");
  assert.deepEqual(warnings, ["warning: unused\n"]);

  const failHost = {
    ...okHost,
    spawnSync: () => ({ exitCode: 1, stdout: "", stderr: "  syntax error  \n" }),
  };
  const failed = compileAddon(failHost, "mod.fsh", "", false);
  assert.equal(failed.ok, false);
  assert.equal(failed.error, "syntax error");
});

test("playground worker core encodes requests, validates output, and detects stack overflow", () => {
  assert.equal(encodeRequest("function main() {}"), '{"source":"function main() {}"}');

  const ok = checkCompilerOutput(0, ['{"ran":true}'], []);
  assert.equal(ok.ok, true);
  assert.equal(ok.text, '{"ran":true}');

  const emptyWithErr = checkCompilerOutput(1, [], ["boom"]);
  assert.equal(emptyWithErr.ok, false);
  assert.equal(emptyWithErr.error, "boom");

  const emptyNoErr = checkCompilerOutput(2, ["  "], []);
  assert.equal(emptyNoErr.ok, false);
  assert.equal(emptyNoErr.error, "the compiler exited with 2 and gave no answer");

  assert.equal(isStackOverflow("RangeError", "Maximum call stack size exceeded", true, false), true);
  assert.equal(isStackOverflow("RangeError", "too much recursion", true, false), true);
  assert.equal(isStackOverflow("InternalError", "something", false, false), true);
  assert.equal(isStackOverflow("RuntimeError", "call stack exhausted", false, true), true);
  assert.equal(isStackOverflow("TypeError", "cannot read property", false, false), false);

  const overflow = stackOverflowAnswer();
  assert.equal(overflow.ran, false);
  assert.match(overflow.note, /ran out of call stack/);

  assert.equal(formatFailure("boom", []), "boom");
  assert.equal(formatFailure("boom", ["line 1", "line 2"]), "boom\nline 1\nline 2");
});

test("playground core computes offsets, formats answers, validates share ids, and renders via host", () => {
  assert.match(sampleProgram(), /function longest/);
  assert.equal(textOffset("abc\ndef\nghi", 2, 3), 6);
  assert.deepEqual(diagnosticSelection("abc\ndef", 2, 2, 2, 4), { start: 5, end: 7 });
  assert.deepEqual(diagnosticSelection("abc\ndef", 2, 2, 2, 2), { start: 5, end: 6 });

  const answer = {
    diagnostics: [
      { line: 1, col: 2, endLine: 1, endCol: 5, severity: "error", code: "E0100", message: "bad" },
    ],
    explain: "move x",
    ran: false,
    output: ["hi"],
    note: "",
  };
  assert.equal(countErrors(answer.diagnostics), 1);
  assert.equal(formatStatus(answer), "1 error");
  assert.equal(formatPlaygroundOutput(answer), "hi");

  const noted = { diagnostics: [], explain: "", ran: false, output: [], note: "checked only" };
  assert.equal(formatStatus(noted), "checked only");
  assert.equal(formatPlaygroundOutput(noted), "(checked only)");

  const recorded = { cleared: 0, problems: [], explain: "", output: "", status: "" };
  const host = {
    clearProblems: () => { recorded.cleared += 1; },
    addProblem: (severity, placeLabel, detail, start, end) => {
      recorded.problems.push({ severity, placeLabel, detail, start, end });
    },
    getSource: () => "const x = 1;\n",
    setExplain: (t) => { recorded.explain = t; },
    setOutput: (t) => { recorded.output = t; },
    setStatus: (t) => { recorded.status = t; },
  };
  renderAnswer(host, answer);
  assert.equal(recorded.cleared, 1);
  assert.equal(recorded.problems.length, 1);
  assert.equal(recorded.problems[0].placeLabel, "1:2");
  assert.equal(recorded.problems[0].detail, " error[E0100]: bad");
  assert.equal(recorded.explain, "move x");
  assert.equal(recorded.status, "1 error");

  assert.equal(isValidShareId("0123456789ab"), true);
  assert.equal(isValidShareId("0123456789AB"), false);
  assert.equal(isValidShareId("short"), false);
  assert.equal(formatMissingShare("not found"), "// not found");
  assert.equal(keyAction("Enter", true, false), "run");
  assert.equal(keyAction("Enter", false, true), "run");
  assert.equal(keyAction("Tab", false, false), "indent");
  assert.equal(keyAction("a", false, false), "");
});

test("study core evaluates verdicts, bounds error codes, encodes events, and renders via host", () => {
  const diag = { line: 3, col: 4, severity: "error", code: "E0201", message: "moved" };
  assert.equal(formatDiagnostic(diag), "3:4 error[E0201]: moved");
  assert.equal(formatStudyOutput({ diagnostics: [], ran: false, output: ["a"], note: "stopped" }), "a\n(stopped)");

  const many = Array.from({ length: 25 }, (_, i) => ({
    line: 1,
    col: 1,
    severity: i % 2 === 0 ? "error" : "warning",
    code: `E${i}`,
    message: "m",
  }));
  const codes = extractErrorCodes(many);
  assert.equal(codes.length, 13);

  const over20 = Array.from({ length: 25 }, (_, i) => ({
    line: 1,
    col: 1,
    severity: "error",
    code: `E${i}`,
    message: "m",
  }));
  assert.equal(extractErrorCodes(over20).length, 20);

  assert.equal(
    evaluateVerdict(0, true, "hello\n", "hello"),
    "Solved: it prints what the Rust program prints.",
  );
  assert.equal(
    evaluateVerdict(0, true, "wrong", "hello"),
    "It runs, but the Rust program prints: hello",
  );
  assert.equal(evaluateVerdict(1, false, "", "hello"), "");

  const events = [];
  let verdict = "";
  let output = "";
  const host = {
    clearProblems: () => {},
    addProblem: () => {},
    setOutput: (t) => { output = t; },
    setVerdict: (t) => { verdict = t; },
    recordEvent: (kind, c) => { events.push({ kind, codes: c }); },
  };
  renderStudyAnswer(host, { diagnostics: [], ran: true, output: ["42"], note: "" }, "42");
  assert.equal(output, "42");
  assert.equal(verdict, "Solved: it prints what the Rust program prints.");
  assert.deepEqual(events, [
    { kind: "compile", codes: [] },
    { kind: "solved", codes: [] },
  ]);

  const encoded = JSON.parse(encodeEvent("sess1", "task1", "compile", ["E0201"], 1234));
  assert.deepEqual(encoded, {
    session: "sess1",
    task: "task1",
    kind: "compile",
    codes: ["E0201"],
    ms: 1234,
  });
  assert.equal(isRunShortcut("Enter", true, false), true);
  assert.equal(isRunShortcut("Enter", false, false), false);
});

test("vscode debug core handles variables, debugger selection, and test index parsing", () => {
  assert.equal(CODELLDB, "vadimcn.vscode-lldb");
  assert.equal(CPPTOOLS, "ms-vscode.cpptools");
  assert.deepEqual(defaultLaunchConfig(), {
    type: "fsh",
    request: "launch",
    name: "Debug the open .fsh file",
    program: "${file}",
  });
  assert.equal(
    substituteVariables("${workspaceFolder}/src/${file}", "/a/main.fsh", "/a"),
    "/a/src//a/main.fsh",
  );
  assert.equal(debugBinaryName("/ws/src/main.fsh", ""), "main");
  assert.equal(debugBinaryName("/ws/src/main.fsh", "-tests"), "main-tests");
  assert.equal(validateDebugProgram("/ws/main.fsh"), "");
  assert.match(validateDebugProgram("/ws/main.ts"), /as "program"/);
  assert.equal(validateDebuggerInstalled(true, false), "");
  assert.match(validateDebuggerInstalled(false, false), /CodeLLDB/);
  assert.equal(nativeDebuggerKind(true, true), "lldb");
  assert.equal(nativeDebuggerKind(false, true), "cppdbg");
  assert.equal(nativeDebuggerKind(false, false), "");
  assert.equal(cppdbgMiMode("darwin"), "lldb");
  assert.equal(cppdbgMiMode("linux"), "gdb");
  assert.equal(findTestIndex("0 adds numbers\n1 subtracts numbers\n", "subtracts numbers"), "1");
  assert.equal(findTestIndex("0 adds numbers\n", "missing"), "");
  assert.deepEqual(buildDebugArgs("a.fsh", "/tmp/a"), ["build", "a.fsh", "-g", "-o", "/tmp/a"]);
  assert.deepEqual(buildTestDebugArgs("adds", "/tmp/a-tests"), ["test", "adds", "-g", "-o", "/tmp/a-tests"]);
  assert.equal(formatBuildFailure("  err  "), "fishc couldn't build the program to debug: err");
  assert.match(formatMissingPackage("/a/b.fsh"), /No fish\.toml above/);
  assert.equal(formatMissingTest("foo"), "no test is named 'foo'");
  assert.equal(debugFileCommandName("/a/main.fsh"), "Debug main.fsh");
  assert.equal(debugTestCommandName("adds"), "Debug test adds");
});

test("vscode extension core resolves package dirs, tasks, URIs, lenses, and selectors", () => {
  assert.equal(BORROWS_SCHEME, "fsh-borrows");
  assert.equal(EXPLAIN_SCHEME, "fsh-explain");
  assert.equal(resolveFishcPath(""), "fishc");
  assert.equal(resolveFishcPath("/custom/fishc"), "/custom/fishc");

  const pkg = findPackageDir("/ws/pkg/src/main.fsh", (p) => p === "/ws/pkg/fish.toml");
  assert.equal(pkg, "/ws/pkg");
  assert.equal(findPackageDir("/ws/pkg/src/main.fsh", () => false), "");

  const buildSpec = buildTaskSpec("build", "/ws/main.fsh", "main.fsh", "/ws", "", false, "");
  assert.deepEqual(buildSpec.args, ["build", "/ws/main.fsh"]);
  assert.equal(buildSpec.cwd, "/ws");
  assert.equal(buildSpec.label, "build main.fsh");
  assert.equal(buildSpec.isBuildGroup, true);

  const testSpec = buildTaskSpec("test", "/ws/pkg/src/a.fsh", "pkg/src/a.fsh", "/ws", "/ws/pkg", true, "adds");
  assert.deepEqual(testSpec.args, ["test", "adds"]);
  assert.equal(testSpec.cwd, "/ws/pkg");
  assert.equal(testSpec.label, "test adds");
  assert.equal(testSpec.isBuildGroup, false);

  assert.deepEqual(defaultTaskCommands(), ["build", "run", "check"]);
  assert.equal(borrowsUriPath("/ws/main.fsh", false, ""), "/main.fsh borrows");
  assert.equal(borrowsUriPath("/ws/main.fsh", true, "foo"), "/main.fsh foo borrows");
  assert.equal(explainUriPath("E0201"), "/E0201");
  assert.equal(shouldKeepCodeLens("fsh.explainBorrows", false), false);
  assert.equal(shouldKeepCodeLens("fsh.explainBorrows", true), true);
  assert.equal(shouldKeepCodeLens("fsh.run", false), true);
  assert.equal(configKeysToWatch().length, 3);
  assert.deepEqual(makeServerOptions(true, false, "/tmp/lsp.log"), {
    inlayHints: true,
    codeLens: false,
    logPath: "/tmp/lsp.log",
  });
  assert.equal(documentSelectors(true).length, 3);
  assert.equal(documentSelectors(false).length, 2);
});

test("vscode extension.js and debug.js load under --no-experimental-require-module and activate asynchronously", () => {
  const probe = `
    const Module = require('node:module');
    const origLoad = Module._load;
    const registered = [];
    const vscodeStub = {
      EventEmitter: class { constructor() { this.event = () => {}; } fire() {} },
      Uri: { file: (p) => ({ fsPath: p, toString: () => 'file://' + p }), from: (o) => ({ ...o, toString: () => o.scheme + ':' + o.path }) },
      ViewColumn: { Beside: 2 },
      TaskGroup: { Build: 'build' },
      TestRunProfileKind: { Run: 1 },
      RelativePattern: class {},
      Position: class {},
      Range: class {},
      Location: class {},
      TestMessage: class {},
      ProcessExecution: class {},
      Task: class {},
      workspace: {
        workspaceFolders: [],
        getConfiguration: () => ({ get: (_k, d) => d ?? '' }),
        onDidChangeConfiguration: () => ({ dispose() {} }),
        registerTextDocumentContentProvider: (s) => { registered.push('provider:' + s); return { dispose() {} }; },
        createFileSystemWatcher: () => ({ onDidCreate: () => ({ dispose() {} }), onDidDelete: () => ({ dispose() {} }), onDidChange: () => ({ dispose() {} }), dispose() {} }),
        onDidSaveTextDocument: () => ({ dispose() {} }),
        onDidChangeWorkspaceFolders: () => ({ dispose() {} }),
        findFiles: async () => [],
      },
      tasks: { registerTaskProvider: () => ({ dispose() {} }) },
      commands: { registerCommand: (id) => { registered.push('cmd:' + id); return { dispose() {} }; } },
      debug: { registerDebugConfigurationProvider: (t) => { registered.push('dbg:' + t); return { dispose() {} }; } },
      tests: {
        createTestController: () => ({
          items: { replace() {}, forEach() {}, get() {}, add() {}, delete() {}, size: 0 },
          createRunProfile: () => ({ dispose() {} }),
          dispose() {},
        }),
      },
    };
    const lspStub = {
      LanguageClient: class {
        constructor(_id, _name, _server, clientOpts) { this.clientOpts = clientOpts; }
        async start() { registered.push('lsp:started:' + this.clientOpts.documentSelector.length); }
        async stop() {}
      },
    };
    Module._load = function (request, parent, isMain) {
      if (request === 'vscode') return vscodeStub;
      if (request === 'vscode-languageclient/node') return lspStub;
      return origLoad.call(this, request, parent, isMain);
    };
    const debugMod = require('./editors/vscode/debug.js');
    const extMod = require('./editors/vscode/extension.js');
    if (typeof debugMod.debugging !== 'function') throw new Error('missing debugging');
    if (typeof extMod.activate !== 'function') throw new Error('missing activate');
    const ctx = { subscriptions: [] };
    extMod.activate(ctx).then(() => {
      console.log(JSON.stringify({ subs: ctx.subscriptions.length, registered }));
    }).catch((err) => {
      console.error(err);
      process.exit(1);
    });
  `;
  const res = spawnSync(
    process.execPath,
    ["--no-experimental-require-module", "-e", probe],
    { encoding: "utf8" },
  );
  assert.equal(res.status, 0, `stderr: ${res.stderr}`);
  const parsed = JSON.parse(res.stdout.trim());
  assert.ok(parsed.subs > 0);
  assert.ok(parsed.registered.includes("provider:fsh-borrows"));
  assert.ok(parsed.registered.includes("provider:fsh-explain"));
  assert.ok(parsed.registered.includes("dbg:fsh"));
  assert.ok(parsed.registered.includes("cmd:fsh.debug"));
  assert.ok(parsed.registered.includes("cmd:fsh.debugTest"));
  assert.ok(parsed.registered.includes("lsp:started:3"));
});
