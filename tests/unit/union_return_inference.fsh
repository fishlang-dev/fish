// Unannotated functions, arrows, methods, and async functions infer the union of all their
// return statements, run with zero leaks under FISH_LEAKS=1, preserve explicit return-type
// checks and missing-return errors, and surface the inferred union in LSP hover and inlay hints.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { CompileError, formatError } from "../../src/diag.fsh";
import { Server, type Params } from "../../src/lsp.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type Range = { start: Pos; end: Pos };
type Hint = {
  position: Pos;
  label: string;
  paddingLeft?: boolean;
  paddingRight?: boolean;
  tooltip?: string;
};
type HoverResult = {
  contents: { kind: string; value: string };
  range: Range;
};

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-union-ret-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(
      ran.status === 0,
      `${name} exited with status ${ran.status ?? -1}`,
    );
    same(text(ran.stdout), expected, `${name} stdout`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

function fails(name: string, src: string, code: string, snippet: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-union-ret-err-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let caught: CompileError | undefined = undefined;
    try {
      build(cachedSession(), program, out);
    } catch (e) {
      if (e instanceof CompileError) caught = e;
      else assert(false, `${name} threw non-CompileError: ${e.message}`);
    }
    assert(caught !== undefined, `${name} expected compile error ${code}`);
    same(caught!.code, code, `${name} error code`);
    assert(
      caught!.message.includes(snippet),
      `${name} expected '${snippet}' in '${caught!.message}'`,
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

function spot(src: string, needle: string, shift: usize = 0): Pos {
  const at = src.indexOf(needle);
  assert(at >= 0, `needle not found: ${needle}`);
  const target = (at as usize) + shift;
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

function allRange(): Range {
  return {
    start: { line: 0, character: 0 },
    end: { line: 999, character: 0 },
  };
}

function hintsIn(server: Mut<Server>, uri: string, range: Range): Hint[] {
  const params: Params = { textDocument: { uri }, range };
  const reply = server.request("textDocument/inlayHint", params);
  assert("result" in reply, "textDocument/inlayHint request failed");
  if (!("result" in reply)) return [];
  try {
    return JSON.parse<Hint[]>(reply.result);
  } catch (e) {
    assert(false, `invalid inlayHint JSON: ${e.message}`);
    return [];
  }
}

function hoverAt(server: Mut<Server>, uri: string, pos: Pos): string {
  const params: Params = { textDocument: { uri }, position: pos };
  const reply = server.request("textDocument/hover", params);
  assert("result" in reply, "textDocument/hover request failed");
  if (!("result" in reply) || reply.result === "null") return "";
  try {
    const parsed = JSON.parse<HoverResult>(reply.result);
    return parsed.contents.value;
  } catch (e) {
    assert(false, `invalid hover JSON: ${e.message}`);
    return "";
  }
}

test("unannotated sync functions, arrows, and methods infer union returns with zero leaks", () => {
  runs(
    "sync_unions",
    `
class Box {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  maybe(b: boolean) {
    if (b) return { a: 1, label: this.name + "!" };
    return null;
  }
}

function pick(b: boolean, tag: string) {
  if (b) return { a: 7, tag: tag + "-ok" };
  return null;
}

function strOrNum(b: boolean, s: string) {
  if (b) return s + "!";
  return 42;
}

type Ok = { kind: "ok"; text: string };
type Err = { kind: "err"; code: i64 };

function tagged(b: boolean, msg: string) {
  if (b) {
    const res: Ok = { kind: "ok", text: msg + "-yes" };
    return res;
  }
  const err: Err = { kind: "err", code: 404 };
  return err;
}

function main() {
  const p1 = pick(true, "hi");
  const p2 = pick(false, "hi");
  console.log(p1 !== null ? \`\${p1.a}:\${p1.tag}\` : "none");
  console.log(p2 !== null ? \`\${p2.a}:\${p2.tag}\` : "none");

  const v1 = strOrNum(true, "abc");
  const v2 = strOrNum(false, "abc");
  console.log(typeof v1 === "string" ? \`s:\${v1}\` : \`n:\${v1}\`);
  console.log(typeof v2 === "string" ? \`s:\${v2}\` : \`n:\${v2}\`);

  const t1 = tagged(true, "done");
  const t2 = tagged(false, "done");
  console.log(t1.kind === "ok" ? \`ok:\${t1.text}\` : \`err:\${t1.code}\`);
  console.log(t2.kind === "ok" ? \`ok:\${t2.text}\` : \`err:\${t2.code}\`);

  const arrow = (b: boolean, s: string) => {
    if (b) return { a: 3, s: s + "!" };
    return null;
  };
  const a1 = arrow(true, "ar");
  const a2 = arrow(false, "ar");
  console.log(a1 !== null ? \`\${a1.a}:\${a1.s}\` : "none");
  console.log(a2 !== null ? \`\${a2.a}:\${a2.s}\` : "none");

  const box = new Box("item");
  const m1 = box.maybe(true);
  const m2 = box.maybe(false);
  console.log(m1 !== null ? \`\${m1.a}:\${m1.label}\` : "none");
  console.log(m2 !== null ? \`\${m2.a}:\${m2.label}\` : "none");
}
`,
    "7:hi-ok\nnone\ns:abc!\nn:42\nok:done-yes\nerr:404\n3:ar!\nnone\n1:item!\nnone\n",
  );
});

test("unannotated async functions infer Promise of union return with zero leaks", () => {
  runs(
    "async_unions",
    `
async function fetchObj(b: boolean, name: string) {
  if (b) return { a: 9, name: name + "!" };
  return null;
}

async function fetchVal(b: boolean, s: string) {
  if (b) return s + "!";
  return 99;
}

async function main() {
  const o1 = await fetchObj(true, "ok");
  const o2 = await fetchObj(false, "ok");
  console.log(o1 !== null ? \`\${o1.a}:\${o1.name}\` : "none");
  console.log(o2 !== null ? \`\${o2.a}:\${o2.name}\` : "none");

  const v1 = await fetchVal(true, "async");
  const v2 = await fetchVal(false, "async");
  console.log(typeof v1 === "string" ? \`s:\${v1}\` : \`n:\${v1}\`);
  console.log(typeof v2 === "string" ? \`s:\${v2}\` : \`n:\${v2}\`);
}
`,
    "9:ok!\nnone\ns:async!\nn:99\n",
  );
});

test("annotated functions still reject mismatched returns and missing returns still fail", () => {
  fails(
    "annotated_mismatch",
    `
function pick(b: boolean): { a: i64 } {
  if (b) return { a: 1 };
  return null;
}
function main() {
  console.log(pick(true).a);
}
`,
    "E0101",
    "not assignable to return type",
  );

  fails(
    "missing_return",
    `
function partial(b: boolean) {
  if (b) return { a: 1 };
}
function main() {
  console.log(partial(true).a);
}
`,
    "E0601",
    "not all code paths return a value",
  );

  fails(
    "void_and_value",
    `
function mixed(b: boolean) {
  if (b) return;
  return 1;
}
function main() {
  mixed(true);
}
`,
    "E0101",
    "not assignable to return type",
  );
});

test("LSP hover and inlay hints show inferred union return types", () => {
  const dir = scratch("fish-union-ret-lsp-");
  try {
    const src = [
      "function pick(b: boolean) {",
      "  if (b) return { a: 1 };",
      "  return null;",
      "}",
      "function main() {",
      "  const arrow = (b: boolean, s: string) => {",
      "    if (b) return s;",
      "    return 42;",
      "  };",
      "  const picked = pick(true);",
      "  const chosen = arrow(false, \"x\");",
      "  console.log(picked !== null ? picked.a : 0);",
      "  console.log(typeof chosen === \"string\" ? chosen : `${chosen}`);",
      "}",
      "",
    ].join("\n");
    const path = join(dir, "main.fsh");
    try {
      writeFileSync(path, src);
    } catch (e) {
      assert(false, `write failed: ${e.message}`);
    }
    const uri = pathToFileURL(path).href;
    let server = new Server();
    const openParams: Params = {
      textDocument: { uri, text: src, version: 1 },
    };
    try {
      server.notified("textDocument/didOpen", openParams);
    } catch (e) {
      assert(false, `didOpen failed: ${e.message}`);
    }

    const hints = hintsIn(server, uri, allRange());
    const labels = hints.map((h) => h.label);
    const hasPickedHint = labels.some(
      (l) => l.includes("{ a: i64 }") && l.includes("null"),
    );
    assert(
      hasPickedHint,
      `expected inlay hint with '{ a: i64 }' and 'null', got: ${labels.join(", ")}`,
    );
    const hasChosenHint = labels.some(
      (l) => l.includes("string") && l.includes("i64"),
    );
    assert(
      hasChosenHint,
      `expected inlay hint with 'string' and 'i64', got: ${labels.join(", ")}`,
    );

    const pickedHover = hoverAt(server, uri, spot(src, "picked !== null", 1));
    assert(
      pickedHover.includes("{ a: i64 }") && pickedHover.includes("null"),
      `expected hover on 'picked' to show union, got: ${pickedHover}`,
    );
    const chosenHover = hoverAt(server, uri, spot(src, "typeof chosen", 8));
    assert(
      chosenHover.includes("string") && chosenHover.includes("i64"),
      `expected hover on 'chosen' to show union, got: ${chosenHover}`,
    );
  } finally {
    removed(dir);
  }
});

test("never return sites, reversed null order, numeric adaptation, and nested arrows", () => {
  runs(
    "edge_cases",
    `
class Holder {
  text: string;
  constructor(text: string) {
    this.text = text;
  }
}

function voidWithNever(b: boolean) {
  if (b) return;
  return panic("bad");
}

function neverThenVoid(b: boolean) {
  if (!b) return panic("bad");
  return;
}

function refWithNever(b: boolean, h: Ref<Holder>) {
  if (!b) return panic("bad");
  return h;
}

function textWithNever(k: i64) {
  if (k === 0) return panic("bad");
  if (k === 1) return "a";
  return "b";
}

function valueWithNever(b: boolean, s: string) {
  if (!b) return panic("bad");
  return s + "!";
}

function nullThenObj(b: boolean) {
  if (!b) return null;
  return { a: 8 };
}

function intThenFloat(b: boolean) {
  if (b) return 0;
  return 1.5;
}

function floatThenInt(b: boolean) {
  if (b) return 1.5;
  return 0;
}

function outerWithNestedArrow(b: boolean) {
  const inner = (flag: boolean) => {
    if (flag) return "inner";
    return 5;
  };
  if (b) {
    const v = inner(false);
    return { a: typeof v === "string" ? 0 : v };
  }
  return null;
}

function main() {
  voidWithNever(true);
  neverThenVoid(true);
  console.log("void-ok");

  const h = new Holder("hello");
  const r = refWithNever(true, h);
  console.log(\`ref:\${r.text}\`);

  const s1: string = textWithNever(1);
  const s2: string = textWithNever(2);
  console.log(\`text:\${s1} text:\${s2}\`);

  const v = valueWithNever(true, "ok");
  console.log(\`val:\${v}\`);

  const n1 = nullThenObj(false);
  const n2 = nullThenObj(true);
  console.log(
    n1 !== null ? \`rev:\${n1.a}\` : "rev:none",
    n2 !== null ? \`rev:\${n2.a}\` : "rev:none",
  );

  const f1: f64 = intThenFloat(true);
  const f2: f64 = intThenFloat(false);
  const f3: f64 = floatThenInt(true);
  const f4: f64 = floatThenInt(false);
  console.log(\`num:\${f1} num:\${f2} num:\${f3} num:\${f4}\`);

  const o1 = outerWithNestedArrow(true);
  const o2 = outerWithNestedArrow(false);
  console.log(
    o1 !== null ? \`nested:\${o1.a}\` : "nested:none",
    o2 !== null ? \`nested:\${o2.a}\` : "nested:none",
  );
}
`,
    "void-ok\nref:hello\ntext:a text:b\nval:ok!\nrev:none rev:8\nnum:0 num:1.5 num:1.5 num:0\nnested:5 nested:none\n",
  );
});

