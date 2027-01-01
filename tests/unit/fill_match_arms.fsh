// Unit tests for filling in missing match arms via LSP code actions and `fishc fix`.
import { spawnSync } from "std:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { pathToFileURL } from "std:url";
import { fixBuffers } from "../../src/fix.fsh";
import { Server, type Params } from "../../src/lsp.fsh";
import { checkFileInProcess } from "./inprocess.fsh";
import { fishc, removed, scratch, text } from "./support.fsh";

type Position = { line: usize; character: usize };
type Range = { start: Position; end: Position };
type TextEdit = { range: Range; newText: string };
type CodeAction = {
  title: string;
  kind?: string;
  isPreferred?: boolean;
  diagnostics?: { code?: string; message: string; range: Range }[];
  edit?: { changes?: Map<string, TextEdit[]> };
};

function write(dir: string, rel: string, content: string): string {
  const path = join(dir, rel);
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, content);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
  return path;
}

function offsetAt(src: string, pos: Ref<Position>): usize {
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

function applyEdits(src: string, edits: Ref<TextEdit[]>): string {
  let sorted = edits.map((e) => ({
    start: offsetAt(src, e.range.start),
    end: offsetAt(src, e.range.end),
    text: e.newText,
  }));
  sorted.sort((a, b) => (b.start as i64) - (a.start as i64));
  let out = src;
  for (const e of sorted)
    out = out.slice(0, e.start as i64) + e.text + out.slice(e.end as i64);
  return out;
}

function lspFillArms(dir: string, name: string, src: string, matchLine: usize): {
  updated: string;
  path: string;
} {
  const path = write(dir, name, src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  server.notifications = [];
  server.documents.set(uri, src);
  const params: Params = {
    textDocument: { uri },
    range: {
      start: { line: matchLine, character: 0 },
      end: { line: matchLine, character: 40 },
    },
  };
  const reply = server.actions(params);
  assert("result" in reply, "codeAction returned an error reply");
  const rawResult = "result" in reply ? reply.result : "[]";
  let actions: CodeAction[] = [];
  try {
    actions = JSON.parse<CodeAction[]>(rawResult);
  } catch (e) {
    assert(false, `invalid codeAction JSON: ${e.message}\n${rawResult}`);
  }
  const found = actions.find(
    (a) => a.title === "Fill in missing match arms" && a.kind === "quickfix",
  );
  assert(
    found !== undefined,
    `expected "Fill in missing match arms" quickfix, got: ${rawResult}`,
  );
  assert(found!.isPreferred === true, "expected quickfix to be isPreferred");
  assert(
    found!.diagnostics !== undefined &&
      found!.diagnostics!.length === 1 &&
      found!.diagnostics![0]!.code === "E0607",
    `expected E0607 diagnostic attached, got: ${rawResult}`,
  );
  const changes = found!.edit?.changes;
  assert(changes !== undefined, "expected workspace edit changes");
  const edits = changes!.get(uri);
  assert(edits !== undefined && edits!.length === 1, "expected 1 text edit");
  const updated = applyEdits(src, edits!);
  return { updated, path };
}

function fixInMemory(dir: string, name: string, src: string): {
  updated: string;
  appliedCount: usize;
  remainingCount: usize;
  path: string;
} {
  const path = write(dir, name, src);
  let open = new Map<string, string>();
  open.set(path, src);
  try {
    const report = fixBuffers(path, undefined, dir, open, false, 16);
    const updated = report.edited.get(path) ?? src;
    return {
      updated,
      appliedCount: report.applied.length,
      remainingCount: report.remaining.length,
      path,
    };
  } catch (e) {
    assert(false, `fixBuffers failed: ${e.message}`);
    return { updated: src, appliedCount: 0, remainingCount: 1, path };
  }
}

test("fills missing arms for C-like enum and data-carrying enum via LSP and fixBuffers, compiling cleanly and panicking on todo()", () => {
  const dir = scratch("fish-fill-match-enums-");
  try {
    const src = `enum Color {
  Red,
  Green,
  Blue,
}

enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Empty,
}

function colorCode(c: Color): i64 {
  return match (c) {
    case Color.Red => 1,
  };
}

function area(s: Shape): f64 {
  return match (s) {
    case Circle(r) => r * r,
  };
}

function main() {
  console.log(colorCode(Color.Red));
  console.log(area(Shape.Circle(3.0)));
}
`;
    // LSP quickfix on Color match (line 13, 0-based).
    const lspColor = lspFillArms(dir, "enums_lsp.fsh", src, 13);
    assert(
      lspColor.updated.includes("    case Color.Green => todo(),"),
      `expected Color.Green arm, got:\n${lspColor.updated}`,
    );
    assert(
      lspColor.updated.includes("    case Color.Blue => todo(),"),
      `expected Color.Blue arm, got:\n${lspColor.updated}`,
    );

    // fixBuffers fixes BOTH non-exhaustive matches in two rounds.
    const fixed = fixInMemory(dir, "enums_fix.fsh", src);
    assert(
      fixed.remainingCount === 0,
      `expected 0 remaining errors, got ${fixed.remainingCount}`,
    );
    assert(
      fixed.appliedCount === 2,
      `expected 2 applied fixes, got ${fixed.appliedCount}`,
    );
    assert(
      fixed.updated.includes("    case Color.Green => todo(),") &&
        fixed.updated.includes("    case Color.Blue => todo(),"),
      `missing Color arms:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes("    case Rect(v0, v1) => todo(),") &&
        fixed.updated.includes("    case Empty => todo(),"),
      `missing Shape arms:\n${fixed.updated}`,
    );

    // Write fixed file, verify in-process check passes with 0 errors.
    const fixedPath = write(dir, "enums_checked.fsh", fixed.updated);
    const chk = checkFileInProcess(fixedPath);
    assert(chk.ok, `check failed:\n${chk.errorText}\n${fixed.updated}`);

    // Build and verify reaching a generated `todo()` arm panics at runtime.
    const panicSrc = fixed.updated.replace(
      "console.log(colorCode(Color.Red));",
      "console.log(colorCode(Color.Blue));",
    );
    const panicPath = write(dir, "enums_panic.fsh", panicSrc);
    const bin = join(dir, "enums_panic");
    const built = fishc(dir, ["build", panicPath, "-o", bin]);
    assert(built.code === 0, `fishc build failed:\n${built.err}`);
    const ran = spawnSync(bin, [], { cwd: dir });
    assert(
      ran.status !== 0,
      `expected todo() arm to panic with non-zero exit, got 0 (stdout: ${text(ran.stdout)})`,
    );
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("fills missing arms for tagged unions, avoiding binding name collisions with outer scope", () => {
  const dir = scratch("fish-fill-match-tagged-");
  try {
    const src = `type Event =
  | { kind: "click"; x: i64; y: i64 }
  | { kind: "key"; code: string }
  | { kind: "quit" };

function handle(ev: Event): i64 {
  const code = "outer";
  return match (ev) {
    case { kind: "click", x, y } => x + y + (code.length as i64),
  };
}

function main() {
  console.log(handle({ kind: "click", x: 1, y: 2 }));
}
`;
    const fixed = fixInMemory(dir, "tagged.fsh", src);
    assert(
      fixed.remainingCount === 0,
      `expected 0 remaining errors, got ${fixed.remainingCount}:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes('    case { kind: "key", code: code1 } => todo(),'),
      `expected collision-free code1 binding, got:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes('    case { kind: "quit" } => todo(),'),
      `expected quit arm, got:\n${fixed.updated}`,
    );
    const checkedPath = write(dir, "tagged_checked.fsh", fixed.updated);
    const chk = checkFileInProcess(checkedPath);
    assert(chk.ok, `check failed:\n${chk.errorText}\n${fixed.updated}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("fills missing arms for booleans, literal unions, Option, class unions, and primitive catch-alls", () => {
  const dir = scratch("fish-fill-match-misc-");
  try {
    const src = `type Dir = "north" | "south" | "east";

class Dog {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}

class Cat {
  lives: i64;
  constructor(lives: i64) {
    this.lives = lives;
  }
}

function testBool(b: boolean): i64 {
  return match (b) {
    case true => 1,
  };
}

function testDir(d: Dir): i64 {
  return match (d) {
    case "north" => 1,
  };
}

function testOpt(o: Option<i64>): i64 {
  return match (o) {
    case None => 0,
  };
}

function testPet(p: Dog | Cat): i64 {
  return match (p) {
    case Dog({ name }) => name.length as i64,
  };
}

function testInt(n: i64): i64 {
  return match (n) {
    case 0 => 0,
  };
}

function testUnion(u: string | i64): i64 {
  return match (u) {
    case s: string => s.length as i64,
  };
}

function main() {
  console.log(testBool(true), testDir("north"), testOpt(null), testPet(new Dog("a")), testInt(0), testUnion("hi"));
}
`;
    const fixed = fixInMemory(dir, "misc.fsh", src);
    assert(
      fixed.remainingCount === 0,
      `expected 0 remaining errors, got ${fixed.remainingCount}:\n${fixed.updated}`,
    );
    assert(
      fixed.appliedCount === 6,
      `expected 6 applied fixes, got ${fixed.appliedCount}`,
    );
    assert(
      fixed.updated.includes("    case false => todo(),"),
      `missing false arm:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes('    case "south" => todo(),') &&
        fixed.updated.includes('    case "east" => todo(),'),
      `missing Dir arms:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes("    case Some(value) => todo(),"),
      `missing Option Some arm:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes("    case Cat({ lives }) => todo(),"),
      `missing Cat class arm:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes("    case _ => todo(),"),
      `missing catch-all arm:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes("    case v: i64 => todo(),"),
      `missing typed i64 arm:\n${fixed.updated}`,
    );

    const checkedPath = write(dir, "misc_checked.fsh", fixed.updated);
    const chk = checkFileInProcess(checkedPath);
    assert(chk.ok, `check failed:\n${chk.errorText}\n${fixed.updated}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("preserves 4-space indentation, handles empty match and single-line match", () => {
  const dir = scratch("fish-fill-match-indent-");
  try {
    const src4 = `enum Flag {
    On,
    Off,
}

function check4(f: Flag): i64 {
    return match (f) {
        case Flag.On => 1
    };
}

function emptyMatch(f: Flag): i64 {
    return match (f) {};
}

function singleLine(f: Flag): i64 {
    return match (f) { case Flag.On => 1 };
}

function main() {
    console.log(check4(Flag.On), emptyMatch(Flag.On), singleLine(Flag.On));
}
`;
    const fixed = fixInMemory(dir, "indent4.fsh", src4);
    assert(
      fixed.remainingCount === 0,
      `expected 0 remaining errors, got ${fixed.remainingCount}:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes("        case Flag.On => 1,\n        case Flag.Off => todo(),\n    };"),
      `expected 4-space indent preserved with comma added, got:\n${fixed.updated}`,
    );
    assert(
      fixed.updated.includes("    return match (f) {\n        case Flag.On => todo(),\n        case Flag.Off => todo(),\n    };"),
      `expected empty match expanded with 4-space indent, got:\n${fixed.updated}`,
    );
    const checkedPath = write(dir, "indent4_checked.fsh", fixed.updated);
    const chk = checkFileInProcess(checkedPath);
    assert(chk.ok, `check failed:\n${chk.errorText}\n${fixed.updated}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("avoids duplicate binding names across nested partial object and tuple patterns", () => {
  const dir = scratch("fish-fill-match-nested-");
  try {
    const src = `type S = { opt: Option<i64>; value: i64 };
type T = [[Option<i64>, i64], i64];
type W = { inner: { x: i64; y: i64 } | null; x: i64 };
type W2 = { inner: { x: i64; y: i64 }; x: i64 };

function checkS(s: S): i64 {
  return match (s) {
    case { opt: None, value: 0 } => 0,
  };
}

function checkT(t: T): i64 {
  return match (t) {
    case [[None, 0], 0] => 0,
  };
}

function checkW(w: W): i64 {
  return match (w) {
    case { inner: null, x: 0 } => 0,
  };
}

function checkW2(w: W2): i64 {
  return match (w) {
    case { inner: { x: 0, y: 0 }, x: 0 } => 0,
  };
}

function main() {
  console.log(
    checkS({ opt: null, value: 0 }),
    checkT([[null, 0], 0]),
    checkW({ inner: null, x: 0 }),
    checkW2({ inner: { x: 0, y: 0 }, x: 0 }),
  );
}
`;
    const fixed = fixInMemory(dir, "nested.fsh", src);
    assert(
      fixed.remainingCount === 0,
      `expected 0 remaining errors, got ${fixed.remainingCount}:\n${fixed.updated}`,
    );
    assert(
      fixed.appliedCount === 4,
      `expected 4 applied fixes, got ${fixed.appliedCount}`,
    );
    assert(
      !fixed.updated.includes("case { opt: Some(value), value }"),
      `must not duplicate 'value' binding:\n${fixed.updated}`,
    );
    assert(
      !fixed.updated.includes("case [[Some(value), v1], v1]"),
      `must not duplicate 'v1' binding:\n${fixed.updated}`,
    );
    const checkedPath = write(dir, "nested_checked.fsh", fixed.updated);
    const chk = checkFileInProcess(checkedPath);
    assert(chk.ok, `check failed:\n${chk.errorText}\n${fixed.updated}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

