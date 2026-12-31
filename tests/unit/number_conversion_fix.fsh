// Number conversion quick fixes (E0111 and E0101) in both `fishc fix` and LSP code actions.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { fixProgram, type FixReport } from "../../src/fix.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { diagnose, Server, type Params } from "../../src/lsp.fsh";
import { removed, same, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type Range = { start: Pos; end: Pos };
type TextEditJson = { range: Range; newText: string };
type DiagJson = { code?: string; message?: string; range: Range };
type CodeActionJson = {
  title: string;
  kind?: string;
  isPreferred?: boolean;
  diagnostics?: DiagJson[];
  edit?: { changes?: Record<string, TextEditJson[]> };
};

function writeDoc(dir: string, name: string, src: string): string {
  const path = join(dir, name);
  try {
    writeFileSync(path, src);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
  return path;
}

function posAt(src: string, target: usize): Pos {
  let line: usize = 0;
  let col: usize = 0;
  for (let i: usize = 0; i < target; i++) {
    if (src.charCodeAt(i) === 10) {
      line += 1;
      col = 0;
    } else {
      col += 1;
    }
  }
  return { line, character: col };
}

function spot(src: string, needle: string): Range {
  const at = src.indexOf(needle);
  assert(at >= 0, `needle not found: ${needle}`);
  const startOff = at as usize;
  const endOff = startOff + needle.length;
  return { start: posAt(src, startOff), end: posAt(src, endOff) };
}

function offsetAt(src: string, pos: Ref<Pos>): usize {
  let start: usize = 0;
  for (let line: usize = 0; line < pos.line; line++) {
    const nl = src.indexOf("\n", start as i64);
    if (nl < 0) return src.length;
    start = (nl as usize) + 1;
  }
  const nl = src.indexOf("\n", start as i64);
  const end: usize = nl < 0 ? src.length : (nl as usize);
  return Math.min(start + pos.character, end);
}

function applyEdits(src: string, edits: Ref<TextEditJson[]>): string {
  let out = src;
  for (let i = edits.length; i > 0; i--) {
    const ed: Ref<TextEditJson> = edits[i - 1]!;
    const s = offsetAt(out, ed.range.start);
    const e = offsetAt(out, ed.range.end);
    out = out.slice(0, s as i64) + ed.newText + out.slice(e as i64);
  }
  return out;
}

function openDoc(server: Mut<Server>, uri: string, text: string): void {
  server.notifications = [];
  const params: Params = { textDocument: { uri, text } };
  try {
    server.notified("textDocument/didOpen", params);
  } catch (e) {
    assert(false, `didOpen failed: ${e.message}`);
  }
}

function convertActionsAt(
  server: Mut<Server>,
  uri: string,
  range: Range,
): CodeActionJson[] {
  const params: Params = {
    textDocument: { uri },
    range,
    context: { diagnostics: [] },
  };
  const reply = server.request("textDocument/codeAction", params);
  assert("result" in reply, "textDocument/codeAction request failed");
  if (!("result" in reply)) return [];
  let parsed: CodeActionJson[] = [];
  try {
    parsed = JSON.parse<CodeActionJson[]>(reply.result);
  } catch (e) {
    assert(false, `bad codeAction json: ${e.message}`);
    return [];
  }
  let out: CodeActionJson[] = [];
  for (const a of parsed) {
    if (a.kind === "quickfix" && a.title.startsWith("Convert "))
      out.push(a.clone());
  }
  return out;
}

function editsFor(fix: Ref<CodeActionJson>, uri: string): TextEditJson[] {
  assert(
    fix.edit !== undefined && fix.edit!.changes !== undefined,
    "expected workspace edit",
  );
  const changes: Ref<Record<string, TextEditJson[]>> = fix.edit!.changes!;
  const found = changes[uri];
  assert(found !== undefined, "expected edits for uri");
  return found!.clone();
}

function assertChecksCleanly(dir: string, name: string, src: string): void {
  const path = writeDoc(dir, name, src);
  let open = new Map<string, string>();
  open.set(path, src);
  try {
    const found = diagnose(cachedSession(), path, src, open, undefined);
    const errors = found.diagnostics.filter((d) => d.severity === 1);
    assert(
      errors.length === 0,
      `expected 0 errors after fix, got: ${errors.map((e) => `${e.code}: ${e.message}`).join("; ")}\n--- source ---\n${src}`,
    );
  } catch (e) {
    assert(false, `diagnose threw: ${e.message}`);
  }
}

function runFix(path: string, dir: string): FixReport {
  try {
    return fixProgram(path, undefined, dir);
  } catch (e) {
    assert(false, `fixProgram threw: ${e.message}`);
    return {
      applied: [],
      remaining: [],
      edited: new Map<string, string>(),
      originals: new Map<string, string>(),
      hitLimit: false,
    };
  }
}

test("E0111 lossless binary ops auto-fix towards the wider/f64 type", () => {
  const dir = scratch("fish-numfix-e0111-");
  try {
    const src = [
      "function demo(a: i64, b: f64, c: i32, u: u8, w: u64, f: f32): f64 {",
      "  const s1 = a + b;",
      "  const s2 = b + a;",
      "  const s3 = c + a;",
      "  const s4 = u + w;",
      "  const s5 = f + b;",
      "  const s6 = 1.0 + a * b;",
      "  return s1 + s2 + (s3 as f64) + (s4 as f64) + s5 + s6;",
      "}",
      "",
    ].join("\n");
    const path = writeDoc(dir, "mix.fsh", src);
    const report = runFix(path, dir);
    assert(
      report.remaining.length === 0,
      `expected 0 remaining errors, got: ${report.remaining.map((e) => `${e.code}: ${e.message}`).join("; ")}`,
    );
    assert(report.applied.length === 6, `expected 6 applied fixes, got ${report.applied.length}`);
    for (const a of report.applied) {
      same(a.kind, "convert", "applied fix kind should be convert");
    }
    const edited = report.edited.get(path);
    assert(edited !== undefined, "expected edited buffer");
    assert(edited!.includes("(a as f64) + b"), `expected (a as f64) + b in:\n${edited!}`);
    assert(edited!.includes("b + (a as f64)"), `expected b + (a as f64) in:\n${edited!}`);
    assert(edited!.includes("(c as i64) + a"), `expected (c as i64) + a in:\n${edited!}`);
    assert(edited!.includes("(u as u64) + w"), `expected (u as u64) + w in:\n${edited!}`);
    assert(edited!.includes("(f as f64) + b"), `expected (f as f64) + b in:\n${edited!}`);
    assert(edited!.includes("1.0 + (a as f64) * b"), `expected 1.0 + (a as f64) * b in:\n${edited!}`);
    assertChecksCleanly(dir, "mix_fixed.fsh", edited!);
  } finally {
    removed(dir);
  }
});

test("E0111 ambiguous mixed-sign binary ops offer both LSP quick fixes and no auto-fix", () => {
  const dir = scratch("fish-numfix-ambig-");
  try {
    const src = [
      "function add64(a: i64, b: u64): i64 {",
      "  return (a + b) as i64;",
      "}",
      "function add32(c: i32, d: u32): i32 {",
      "  return (c + d) as i32;",
      "}",
      "",
    ].join("\n");
    const path = writeDoc(dir, "ambig.fsh", src);

    // fishc fix must make NO automatic choice when either direction could lose digits/sign.
    const report = runFix(path, dir);
    assert(
      report.applied.length === 0,
      `ambiguous E0111 must not auto-apply, got ${report.applied.length}`,
    );
    assert(report.remaining.length > 0, "ambiguous E0111 errors should remain");

    // LSP offers both conversion quick fixes, neither marked isPreferred.
    const uri = pathToFileURL(path).href;
    let server = new Server();
    openDoc(server, uri, src);

    const actions1 = convertActionsAt(server, uri, spot(src, "a + b"));
    assert(
      actions1.length === 2,
      `expected 2 manual quick fixes for i64 + u64, got ${actions1.length}`,
    );
    for (const act of actions1) {
      assert(act.isPreferred !== true, `ambiguous fix should not be preferred: ${act.title}`);
    }
    const leftToU64 = applyEdits(src, editsFor(actions1[0]!, uri));
    assert(leftToU64.includes("(a as u64) + b"), `expected (a as u64) + b in:\n${leftToU64}`);
    const rightToI64 = applyEdits(src, editsFor(actions1[1]!, uri));
    assert(rightToI64.includes("a + (b as i64)"), `expected a + (b as i64) in:\n${rightToI64}`);

    const actions2 = convertActionsAt(server, uri, spot(src, "c + d"));
    assert(
      actions2.length === 2,
      `expected 2 manual quick fixes for i32 + u32, got ${actions2.length}`,
    );
    for (const act of actions2) {
      assert(act.isPreferred !== true, `ambiguous fix should not be preferred: ${act.title}`);
    }
    // Applying one choice on each line yields a cleanly checking file.
    const bothFixed = applyEdits(
      leftToU64,
      editsFor(actions2[1]!, uri),
    );
    assert(bothFixed.includes("c + (d as i32)"), `expected c + (d as i32) in:\n${bothFixed}`);
    // Re-check a single-error variant for clean compilation.
    const oneSrc = [
      "function addOne(a: i64, b: u64): u64 {",
      "  return a + b;",
      "}",
      "",
    ].join("\n");
    const onePath = writeDoc(dir, "one.fsh", oneSrc);
    const oneUri = pathToFileURL(onePath).href;
    openDoc(server, oneUri, oneSrc);
    const oneActions = convertActionsAt(server, oneUri, spot(oneSrc, "a + b"));
    assert(
      oneActions.length === 2,
      `expected 2 manual quick fixes for one.fsh, got ${oneActions.length}`,
    );
    const oneFixed = applyEdits(oneSrc, editsFor(oneActions[0]!, oneUri));
    assertChecksCleanly(dir, "one_fixed.fsh", oneFixed);
  } finally {
    removed(dir);
  }
});

test("E0101 widening conversions auto-fix in declarations, calls, returns, and parenthesize complex exprs", () => {
  const dir = scratch("fish-numfix-e0101-widen-");
  try {
    const src = [
      "type Box = { n: i32 };",
      "function getNum(): i32 {",
      "  return 7 as i32;",
      "}",
      "function takeF64(x: f64): f64 {",
      "  return x;",
      "}",
      "function demo(a: i64, b: i64, box: Ref<Box>): f64 {",
      "  const x: f64 = a;",
      "  const y: f64 = box.n;",
      "  const z: f64 = getNum();",
      "  const sum: f64 = a + b;",
      "  const called = takeF64(a);",
      "  if (x > 0.0) return a;",
      "  return x + y + z + sum + called;",
      "}",
      "",
    ].join("\n");
    const path = writeDoc(dir, "widen.fsh", src);
    const report = runFix(path, dir);
    assert(
      report.remaining.length === 0,
      `expected 0 remaining errors, got: ${report.remaining.map((e) => `${e.code}: ${e.message}`).join("; ")}`,
    );
    assert(
      report.applied.length === 6,
      `expected 6 widening E0101 fixes, got ${report.applied.length}`,
    );
    const edited = report.edited.get(path);
    assert(edited !== undefined, "expected edited buffer");
    assert(edited!.includes("const x: f64 = a as f64;"), `expected bare atom fix in:\n${edited!}`);
    assert(edited!.includes("const y: f64 = box.n as f64;"), `expected member fix in:\n${edited!}`);
    assert(edited!.includes("const z: f64 = getNum() as f64;"), `expected call fix in:\n${edited!}`);
    assert(edited!.includes("const sum: f64 = (a + b) as f64;"), `expected parenthesized binary fix in:\n${edited!}`);
    assert(edited!.includes("takeF64(a as f64)"), `expected call arg fix in:\n${edited!}`);
    assert(edited!.includes("return a as f64;"), `expected return fix in:\n${edited!}`);
    assertChecksCleanly(dir, "widen_fixed.fsh", edited!);

    // LSP marks widening E0101 quick fix as preferred (including multi-edit parenthesization).
    const uri = pathToFileURL(path).href;
    let server = new Server();
    openDoc(server, uri, src);
    const actions = convertActionsAt(server, uri, spot(src, "a;"));
    assert(
      actions.length === 1,
      `expected 1 quick fix for widening E0101, got ${actions.length}`,
    );
    assert(actions[0]!.isPreferred === true, "widening E0101 fix should be preferred");

    const parenSrc = [
      "function sumF64(a: i64, b: i64): f64 {",
      "  const total: f64 = a + b;",
      "  return total;",
      "}",
      "",
    ].join("\n");
    const parenPath = writeDoc(dir, "paren.fsh", parenSrc);
    const parenUri = pathToFileURL(parenPath).href;
    openDoc(server, parenUri, parenSrc);
    const parenActions = convertActionsAt(server, parenUri, spot(parenSrc, "a + b"));
    assert(
      parenActions.length === 1,
      `expected 1 quick fix for parenthesized widening E0101, got ${parenActions.length}`,
    );
    assert(parenActions[0]!.isPreferred === true, "parenthesized widening E0101 fix should be preferred");
    const parenFixed = applyEdits(parenSrc, editsFor(parenActions[0]!, parenUri));
    assert(
      parenFixed.includes("const total: f64 = (a + b) as f64;"),
      `expected (a + b) as f64 in:\n${parenFixed}`,
    );
    assertChecksCleanly(dir, "paren_fixed.fsh", parenFixed);
  } finally {
    removed(dir);
  }
});

test("E0101 narrowing and sign-changing conversions offer manual LSP quick fix and do not auto-fix", () => {
  const dir = scratch("fish-numfix-e0101-narrow-");
  try {
    const src = [
      "function demo(bigFloat: f64, bigInt: i64): i32 {",
      "  const a: i32 = bigFloat;",
      "  const b: i32 = bigInt;",
      "  const c: u64 = bigInt;",
      "  return a + b + (c as i32);",
      "}",
      "",
    ].join("\n");
    const path = writeDoc(dir, "narrow.fsh", src);

    // fishc fix must NOT auto-apply lossy narrowing.
    const report = runFix(path, dir);
    assert(
      report.applied.length === 0,
      `narrowing E0101 must not auto-apply, got ${report.applied.length}`,
    );
    assert(report.remaining.length > 0, "narrowing E0101 errors should remain");

    // LSP offers manual quick fixes (not preferred) that compile when explicitly applied.
    const uri = pathToFileURL(path).href;
    let server = new Server();
    openDoc(server, uri, src);

    const aActions = convertActionsAt(server, uri, spot(src, "bigFloat;"));
    assert(
      aActions.length === 1,
      `expected 1 manual quick fix for f64 -> i32, got ${aActions.length}`,
    );
    assert(aActions[0]!.isPreferred !== true, "narrowing fix must not be preferred");

    const oneSrc = [
      "function toI32(big: f64): i32 {",
      "  const x: i32 = big;",
      "  return x;",
      "}",
      "",
    ].join("\n");
    const onePath = writeDoc(dir, "narrow_one.fsh", oneSrc);
    const oneUri = pathToFileURL(onePath).href;
    openDoc(server, oneUri, oneSrc);
    const oneActions = convertActionsAt(server, oneUri, spot(oneSrc, "big;"));
    assert(
      oneActions.length === 1,
      `expected 1 manual quick fix for narrow_one.fsh, got ${oneActions.length}`,
    );
    assert(oneActions[0]!.isPreferred !== true, "narrowing fix must not be preferred");
    const oneFixed = applyEdits(oneSrc, editsFor(oneActions[0]!, oneUri));
    assert(oneFixed.includes("const x: i32 = big as i32;"), `expected big as i32 in:\n${oneFixed}`);
    assertChecksCleanly(dir, "narrow_one_fixed.fsh", oneFixed);
  } finally {
    removed(dir);
  }
});

test("compound assignment converts only the right operand", () => {
  const dir = scratch("fish-numfix-compound-");
  try {
    const widenSrc = [
      "function acc(n: i64): f64 {",
      "  let sum: f64 = 0.0;",
      "  sum += n;",
      "  return sum;",
      "}",
      "",
    ].join("\n");
    const widenPath = writeDoc(dir, "compound_widen.fsh", widenSrc);
    const report = runFix(widenPath, dir);
    assert(
      report.remaining.length === 0,
      `expected 0 remaining errors for compound widen, got ${report.remaining.length}`,
    );
    assert(
      report.applied.length === 1,
      `expected 1 applied fix for compound widen, got ${report.applied.length}`,
    );
    const edited = report.edited.get(widenPath);
    assert(edited !== undefined, "expected edited buffer");
    assert(edited!.includes("sum += n as f64;"), `expected sum += n as f64; in:\n${edited!}`);
    assertChecksCleanly(dir, "compound_widen_fixed.fsh", edited!);

    const narrowSrc = [
      "function accNarrow(x: f64): i64 {",
      "  let sum: i64 = 0;",
      "  sum += x;",
      "  return sum;",
      "}",
      "",
    ].join("\n");
    const narrowPath = writeDoc(dir, "compound_narrow.fsh", narrowSrc);
    const narrowReport = runFix(narrowPath, dir);
    assert(
      narrowReport.applied.length === 0,
      `compound narrowing must not auto-apply, got ${narrowReport.applied.length}`,
    );

    const uri = pathToFileURL(narrowPath).href;
    let server = new Server();
    openDoc(server, uri, narrowSrc);
    const actions = convertActionsAt(server, uri, spot(narrowSrc, "sum += x"));
    assert(
      actions.length === 1,
      `compound assignment must only offer converting the right operand, got ${actions.length}`,
    );
    assert(actions[0]!.isPreferred !== true, "compound narrowing fix must not be preferred");
    const fixed = applyEdits(narrowSrc, editsFor(actions[0]!, uri));
    assert(fixed.includes("sum += x as i64;"), `expected sum += x as i64; in:\n${fixed}`);
    assertChecksCleanly(dir, "compound_narrow_fixed.fsh", fixed);
  } finally {
    removed(dir);
  }
});
