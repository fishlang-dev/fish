// node:tty: isatty, WriteStream, ReadStream, process.stdout/stderr TTY members,
// and std:cli terminalSize, compiled with this tree's compiler and C runtime and
// run with FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { stdModule } from "../../src/std.fsh";
import { findingsIn } from "../../src/survey.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-node-tty-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), file, out))
      warnings.push(formatError(w, file, src, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  if (warnings.length > 0) {
    removed(dir);
    same(warnings.join("\n"), "", `${name} build warnings`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

test("node:tty registration, capabilities, and survey", () => {
  same(stdModule("node:tty") ?? "", "tty", "node:tty resolves to tty");
  same(stdModule("std:tty") ?? "", "tty", "std:tty resolves to tty");
  same(stdModule("tty") ?? "", "tty", "bare tty resolves to tty");

  const isattyCaps = moduleNeeds("tty", "isatty");
  assert(
    isattyCaps !== undefined && isattyCaps.length === 0,
    "tty.isatty requires no capabilities",
  );
  const readCaps = moduleNeeds("tty", "ReadStream");
  assert(
    readCaps !== undefined && readCaps.length === 0,
    "tty.ReadStream requires no capabilities",
  );
  const writeCaps = moduleNeeds("tty", "WriteStream");
  same(
    JSON.stringify(writeCaps ?? []),
    '["fs","net"]',
    "tty.WriteStream requires fs and net capabilities",
  );
  const allCaps = moduleNeeds("tty", "*");
  same(
    JSON.stringify(allCaps ?? []),
    '["fs","net"]',
    "tty.* requires fs and net capabilities",
  );

  const cliSizeCaps = moduleNeeds("cli", "terminalSize");
  assert(
    cliSizeCaps !== undefined && cliSizeCaps.length === 0,
    "cli.terminalSize requires no capabilities",
  );

  let ttyFindings = "";
  try {
    ttyFindings = JSON.stringify(
      findingsIn(
        "app.ts",
        `import { isatty, WriteStream, ReadStream } from "node:tty";
const a = process.stdout.isTTY;
const b = process.stdout.columns;
const c = process.stdout.rows;
const d = process.stdout.getColorDepth();
const e = process.stdout.hasColors();
const f = process.stdout.getWindowSize();
const g = process.stderr.getColorDepth();
`,
      ),
    );
  } catch (e) {
    assert(false, `findingsIn threw: ${e.message}`);
  }
  same(
    ttyFindings,
    "[]",
    "survey reports no findings for node:tty and process stream TTY members",
  );
});

test(
  "node:tty isatty bounds and descriptor checks",
  () => {
    const out = runProgram(
      "isatty",
      `import { isatty as isattyNode } from "node:tty";
import { isatty as isattyStd } from "std:tty";
import { isatty as isattyBare } from "tty";

function main(): void {
  assert(!isattyNode(-1), "negative fd is not a tty");
  assert(!isattyStd(-100), "large negative fd is not a tty");
  assert(!isattyBare(9999999999), "out-of-range fd is not a tty");
  assert(!isattyNode(2147483648), "i32 max + 1 is not a tty");

  // Standard descriptors return booleans without crashing (piped in spawnSync -> false).
  const t0: boolean = isattyNode(0);
  const t1: boolean = isattyStd(1);
  const t2: boolean = isattyBare(2);
  assert(!t0 && !t1 && !t2, "piped stdio descriptors are not ttys");
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "isatty stdout");
  },
  { timeout: 120_000 },
);

test(
  "WriteStream getColorDepth and hasColors across environment variables",
  () => {
    const out = runProgram(
      "colors",
      `import { WriteStream } from "node:tty";

function main(): void {
  const ws = new WriteStream(1);

  // FORCE_COLOR precedence
  assert(ws.getColorDepth({ FORCE_COLOR: "0", COLORTERM: "truecolor" }) === 1, "FORCE_COLOR=0");
  assert(ws.getColorDepth({ FORCE_COLOR: "false", TERM: "xterm-256color" }) === 1, "FORCE_COLOR=false");
  assert(ws.getColorDepth({ FORCE_COLOR: "1", NO_COLOR: "1", TERM: "dumb" }) === 4, "FORCE_COLOR=1 overrides NO_COLOR and dumb");
  assert(ws.getColorDepth({ FORCE_COLOR: "", NO_COLOR: "1" }) === 4, "FORCE_COLOR empty gives 4");
  assert(ws.getColorDepth({ FORCE_COLOR: "true" }) === 4, "FORCE_COLOR=true gives 4");
  assert(ws.getColorDepth({ FORCE_COLOR: "2", NO_COLOR: "1" }) === 8, "FORCE_COLOR=2 gives 8");
  assert(ws.getColorDepth({ FORCE_COLOR: "3", NO_COLOR: "1" }) === 24, "FORCE_COLOR=3 gives 24");

  // NO_COLOR and NODE_DISABLE_COLORS
  assert(ws.getColorDepth({ NO_COLOR: "1", COLORTERM: "truecolor" }) === 1, "NO_COLOR=1 disables color");
  assert(ws.getColorDepth({ NO_COLOR: "", COLORTERM: "truecolor" }) === 24, "empty NO_COLOR does not disable color");
  assert(ws.getColorDepth({ NODE_DISABLE_COLORS: "1", TERM: "xterm-256color" }) === 1, "NODE_DISABLE_COLORS=1");

  // TERM and COLORTERM
  assert(ws.getColorDepth({ TERM: "dumb", COLORTERM: "truecolor" }) === 1, "TERM=dumb");
  assert(ws.getColorDepth({ COLORTERM: "truecolor" }) === 24, "COLORTERM=truecolor");
  assert(ws.getColorDepth({ COLORTERM: "24bit" }) === 24, "COLORTERM=24bit");
  assert(ws.getColorDepth({ TERM: "xterm-256color" }) === 8, "TERM=xterm-256color");
  assert(ws.getColorDepth({ TERM: "screen-256color" }) === 8, "TERM=screen-256color");
  assert(ws.getColorDepth({ TERM: "xterm" }) === 4, "TERM=xterm");
  assert(ws.getColorDepth({ TERM: "vt100" }) === 4, "TERM=vt100");
  assert(ws.getColorDepth({ TERM: "alacritty" }) === 24, "TERM=alacritty");
  assert(ws.getColorDepth({}) === 1, "empty env gives 1");

  // CI environments
  assert(ws.getColorDepth({ CI: "true", GITHUB_ACTIONS: "true" }) === 24, "GITHUB_ACTIONS");
  assert(ws.getColorDepth({ CI: "true", GITLAB_CI: "true" }) === 8, "GITLAB_CI");
  assert(ws.getColorDepth({ CI: "true" }) === 1, "generic CI");

  // hasColors
  assert(ws.hasColors(2, { TERM: "dumb" }), "2 colors always true");
  assert(!ws.hasColors(16, { TERM: "dumb" }), "16 colors false on dumb");
  assert(!ws.hasColors({ TERM: "dumb" }), "hasColors(env) false on dumb");
  assert(ws.hasColors({ TERM: "xterm" }), "hasColors(env) true on xterm");
  assert(ws.hasColors(16, { TERM: "xterm" }), "16 colors on xterm");
  assert(!ws.hasColors(256, { TERM: "xterm" }), "256 colors false on xterm");
  assert(ws.hasColors(256, { TERM: "xterm-256color" }), "256 colors on xterm-256color");
  assert(!ws.hasColors(16777216, { TERM: "xterm-256color" }), "16m false on 256color");
  assert(ws.hasColors(16777216, { COLORTERM: "truecolor" }), "16m true on truecolor");
  assert(!ws.hasColors(16777217, { COLORTERM: "truecolor" }), ">16m false");

  console.log("ok");
}
`,
    );
    same(out, "ok\n", "colors stdout");
  },
  { timeout: 120_000 },
);

test(
  "process.stdout, process.stderr, WriteStream, and ReadStream",
  () => {
    const out = runProgram(
      "streams",
      `import { ReadStream, WriteStream } from "node:tty";

function main(): void {
  // process.stdout and process.stderr expose TTY members and share WriteStream
  assert(process.stdout instanceof WriteStream, "stdout is tty.WriteStream");
  assert(process.stderr instanceof WriteStream, "stderr is tty.WriteStream");
  assert(process.stdout.fd === 1, "stdout fd is 1");
  assert(process.stderr.fd === 2, "stderr fd is 2");
  assert(!process.stdout.isTTY, "piped stdout isTTY is false");
  assert(!process.stderr.isTTY, "piped stderr isTTY is false");
  assert(process.stdout.columns === undefined, "piped stdout columns is undefined");
  assert(process.stdout.rows === undefined, "piped stdout rows is undefined");
  assert(process.stderr.columns === undefined, "piped stderr columns is undefined");
  assert(process.stderr.rows === undefined, "piped stderr rows is undefined");

  const [sc, sr] = process.stdout.getWindowSize();
  assert(sc === 0 && sr === 0, "piped stdout window size is [0, 0]");
  const [ec, er] = process.stderr.getWindowSize();
  assert(ec === 0 && er === 0, "piped stderr window size is [0, 0]");

  assert(process.stdout.getColorDepth({ FORCE_COLOR: "3" }) === 24, "stdout getColorDepth");
  assert(process.stderr.getColorDepth({ FORCE_COLOR: "2" }) === 8, "stderr getColorDepth");
  assert(process.stdout.hasColors(256, { FORCE_COLOR: "2" }), "stdout hasColors");
  assert(!process.stderr.hasColors(16, { FORCE_COLOR: "0" }), "stderr hasColors");

  // Invalid fd WriteStream does not crash
  const badWs = new WriteStream(-1);
  assert(!badWs.isTTY, "bad WriteStream isTTY false");
  assert(badWs.columns === undefined && badWs.rows === undefined, "bad WriteStream dims undefined");
  assert(!badWs.write("ignored"), "bad WriteStream write returns false");
  const badWsHi = new WriteStream(9999999999);
  assert(!badWsHi.isTTY, "overflow WriteStream isTTY false");

  // Cursor control callbacks run cleanly on WriteStream (tested with invalid fd so stdout stays clean)
  const calls = shared({ n: new Atomic<i64>(0) });
  const c1 = calls.clone();
  const c2 = calls.clone();
  const c3 = calls.clone();
  const c4 = calls.clone();
  const c5 = calls.clone();
  const c6 = calls.clone();
  badWs.clearLine(0, () => { c1.n.add(1); });
  badWs.clearScreenDown(() => { c2.n.add(1); });
  badWs.cursorTo(4, () => { c3.n.add(1); });
  badWs.cursorTo(4, 2, () => { c4.n.add(1); });
  badWs.moveCursor(0, 0, () => { c5.n.add(1); });
  badWs.moveCursor(2, -1, () => { c6.n.add(1); });
  // Extreme i64 values clamp safely without signed overflow
  badWs.cursorTo(9223372036854775807, 9223372036854775807);
  badWs.moveCursor(-9223372036854775807 - 1, -9223372036854775807 - 1);
  assert(calls.n.load() === 6, "all cursor control callbacks ran");

  // ReadStream construction, isTTY, isRaw, setRawMode, and RAII disposal
  using rs = new ReadStream(0);
  assert(rs.fd === 0, "ReadStream fd 0");
  assert(!rs.isTTY, "piped ReadStream isTTY false");
  assert(!rs.isRaw, "ReadStream starts non-raw");
  rs.setRawMode(true);
  assert(!rs.isRaw, "setRawMode(true) on non-tty keeps isRaw false");
  rs.setRawMode(false);
  assert(!rs.isRaw, "setRawMode(false) keeps isRaw false");

  const badRs = new ReadStream(9999999999);
  assert(badRs.fd === -1 && !badRs.isTTY && !badRs.isRaw, "overflow ReadStream safe");

  // Process stdout cursor control writes exact ANSI sequences
  const cbRan = shared({ v: new Atomic<i64>(0) });
  const cbRef = cbRan.clone();
  process.stdout.clearLine(0, () => { cbRef.v.store(1); });
  process.stdout.cursorTo(0);
  process.stdout.moveCursor(0, 0);
  assert(cbRan.v.load() === 1, "stdout cursor callback ran");
}
`,
    );
    same(out, "\x1b[2K\x1b[1G", "cursor control ANSI output");
  },
  { timeout: 120_000 },
);
