// End-to-end tests for runtime `new RegExp(pattern, flags?)`: dynamic patterns and flags,
// untyped captures with test/exec/match/matchAll/replace/replaceAll/split/search,
// SyntaxError on invalid patterns or flags, linear-time PikeVM matching, and zero leaks
// under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-runtime-regexp-"));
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
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr (including leak check)`);
    assert(ran.status === 0, `${name} exit code`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test("dynamic patterns, flags, and properties", () => {
  const out = runCompiled(
    "flags_props",
    `
function make(pat: string, flg: string): RegExp throws SyntaxError {
  return new RegExp(pat, flg);
}
function main(): void throws SyntaxError {
  const r1 = new RegExp("hello" + " world", "i");
  console.log(r1.test("HELLO WORLD"), r1.test("goodbye"), r1.source, r1.flags, r1.ignoreCase, r1.global);

  const r2 = make("^line$", "m");
  console.log(r2.test("a\\nline\\nb"), r2.multiline, r2.dotAll);

  const r3 = make("a.b", "s");
  console.log(r3.test("a\\nb"), r3.dotAll);

  const r4 = make("foo", "y");
  console.log(r4.testAt("xxfoo", 2), r4.testAt("xxfoo", 0), r4.sticky);

  const r5 = make("a/b\\nc", "gmi");
  console.log(r5.source, r5.flags, r5.global, r5.multiline, r5.ignoreCase, r5.hasIndices);

  const empty = new RegExp("" + "");
  console.log(empty.source, empty.flags, empty.test("anything"), empty.test(""));

  const ownedSrc = new RegExp("hello" + " world", "i").source;
  console.log(ownedSrc);

  // Compile-time literal fast path still works alongside runtime RegExp.
  const lit = new RegExp("abc", "i");
  console.log(lit.test("ABC"), lit.source, lit.flags);
}
`,
  );
  same(
    out,
    [
      "true false hello world i true false",
      "true true false",
      "true true",
      "true false true",
      "a\\/b\\nc gim true true true false",
      "(?:)  true true",
      "hello world",
      "true abc i",
      "",
    ].join("\n"),
    "flags and properties output",
  );
});

test("exec, execAt, match, matchAll, replace, replaceAll, split, and search", () => {
  const out = runCompiled(
    "methods",
    `
function dyn(s: string): string { return s; }
function main(): void throws SyntaxError {
  const pat = dyn("([a-z]+)-(\\\\d+)(?:-([a-z]+))?");
  const re = new RegExp(pat);
  const m1 = re.exec("id=foo-42-bar!");
  if (m1 !== null) {
    console.log(m1[0], m1[1] ?? "NONE", m1[2] ?? "NONE", m1[3] ?? "NONE", m1.index, m1.input);
  }
  const m2 = re.exec("id=baz-7!");
  if (m2 !== null) {
    console.log(m2[0], m2[1] ?? "NONE", m2[2] ?? "NONE", m2[3] ?? "NONE", m2.index);
  }
  const m3 = re.execAt("foo-1 bar-2", 5);
  if (m3 !== null) {
    console.log(m3[0], m3[1] ?? "NONE", m3[2] ?? "NONE", m3.index);
  }
  console.log(re.exec("no match") === null);

  const gre = new RegExp(dyn("\\\\d+"), dyn("g"));
  const gm = "a1 b22 c333".match(gre);
  if (gm !== null) {
    let parts: string[] = [];
    for (const p of gm) parts.push(p ?? "null");
    console.log(parts.join(","));
  }

  const ngm = "a1 b22".match(new RegExp(dyn("([a-z])(\\\\d+)")));
  if (ngm !== null) {
    let parts: string[] = [];
    for (const p of ngm) parts.push(p ?? "null");
    console.log(parts.join(","));
  }

  const all = "x10 y20".matchAll(new RegExp(dyn("([a-z])(\\\\d+)"), dyn("g")));
  let allOut: string[] = [];
  for (const item of all) {
    allOut.push(\`\${item.index}:\${item[0]}(\${item[1] ?? ""},\${item[2] ?? ""})\`);
  }
  console.log(allOut.join(" "));

  const rep1 = "foo 12 bar 34".replace(new RegExp(dyn("(\\\\d+)"), dyn("g")), "[$1]");
  const rep2 = "foo 12 bar 34".replace(new RegExp(dyn("(\\\\d+)")), "[$1]");
  const rep3 = "foo 12 bar 34".replaceAll(new RegExp(dyn("\\\\d+"), dyn("g")), "#");
  const rep4 = "a1 b2".replace(new RegExp(dyn("\\\\d+"), dyn("g")), (m) => \`<\${m}>\`);
  console.log(rep1, "|", rep2, "|", rep3, "|", rep4);

  const sp1 = "a,b;c:d".split(new RegExp(dyn("[,;:]")));
  let s1: string[] = [];
  for (const p of sp1) s1.push(p ?? "null");
  const sp2 = "a1b2c".split(new RegExp(dyn("(\\\\d)")));
  let s2: string[] = [];
  for (const p of sp2) s2.push(p ?? "null");
  const sp3 = "a-b-c-d".split(new RegExp(dyn("-")), 2);
  let s3: string[] = [];
  for (const p of sp3) s3.push(p ?? "null");
  console.log(s1.join("/"), "|", s2.join("/"), "|", s3.join("/"));

  console.log("hello 123".search(new RegExp(dyn("\\\\d+"))), "hello".search(new RegExp(dyn("\\\\d+"))));
}
`,
  );
  same(
    out,
    [
      "foo-42-bar foo 42 bar 3 id=foo-42-bar!",
      "baz-7 baz 7 NONE 3",
      "bar-2 bar 2 6",
      "true",
      "1,22,333",
      "a1,a,1",
      "0:x10(x,10) 4:y20(y,20)",
      "foo [12] bar [34] | foo [12] bar 34 | foo # bar # | a<1> b<2>",
      "a/b/c/d | a/1/b/2/c | a/b",
      "6 -1",
      "",
    ].join("\n"),
    "regex methods output",
  );
});

test("unicode, character classes, quantifiers, alternation, backrefs, and lookaround", () => {
  const out = runCompiled(
    "patterns",
    `
function dyn(s: string): string { return s; }
function main(): void throws SyntaxError {
  const greek = new RegExp(dyn("\\\\p{Script=Greek}+"), dyn("u"));
  const gm = greek.exec("abc αβγ def");
  console.log(gm !== null ? gm[0] : "none", gm !== null ? gm.index : -1, greek.unicode);

  const fold = new RegExp(dyn("ß"), dyn("iu"));
  console.log(fold.test("ẞ"), fold.test("ß"), new RegExp(dyn("σ"), dyn("iu")).test("ς"));

  const astral = new RegExp(dyn("^.$"), dyn("u"));
  console.log(astral.test("😀"), astral.test("ab"));

  const vset = new RegExp(dyn("^[\\\\p{ASCII}--[0-9]]+$"), dyn("v"));
  console.log(vset.test("abc"), vset.test("ab3"), vset.unicodeSets);

  const alt = new RegExp(dyn("^(?:cat|dog|bird){2,3}$"));
  console.log(alt.test("catdog"), alt.test("catdogbird"), alt.test("cat"));

  const cls = new RegExp(dyn("^[^aeiou]+[0-9]{2,4}$"));
  console.log(cls.test("str42"), cls.test("ae42"));

  const backref = new RegExp(dyn("(\\\\w+)\\\\s+\\\\1"), dyn("i"));
  console.log(backref.test("the THE"), backref.test("the that"));

  const look = new RegExp(dyn("(?<=\\\\$)\\\\d+(?=\\\\.\\\\d\\\\d)"));
  const lm = look.exec("price: $99.50");
  console.log(lm !== null ? lm[0] : "none");

  const named = new RegExp(dyn("(?<first>\\\\w+)-(?<second>\\\\d+)"));
  console.log("foo-42".replace(named, "$<second>:$<first>"));
}
`,
  );
  same(
    out,
    [
      "αβγ 4 true",
      "true true true",
      "true false",
      "true false true",
      "true true false",
      "true false",
      "true false",
      "99",
      "42:foo",
      "",
    ].join("\n"),
    "unicode and advanced patterns output",
  );
});

test("SyntaxError on invalid patterns and invalid or duplicate flags", () => {
  const out = runCompiled(
    "syntax_errors",
    `
function checkBad(pat: string, flg: string): string {
  try {
    const _r = new RegExp(pat, flg);
    return "OK";
  } catch (e) {
    return e instanceof SyntaxError && e.message.length > 0 ? "SyntaxError" : "Other";
  }
}
function main(): void {
  const cases: [string, string][] = [
    ["[abc", ""],
    ["(abc", ""],
    ["*abc", ""],
    ["a{3,2}", ""],
    ["\\\\p{NotARealProp}", "u"],
    ["(?<a>x)(?<a>y)", ""],
    ["abc", "gg"],
    ["abc", "z"],
    ["abc", "uv"],
  ];
  let results: string[] = [];
  for (const [p, f] of cases) results.push(checkBad(p, f));
  console.log(results.join(" "));
}
`,
  );
  same(
    out,
    "SyntaxError SyntaxError SyntaxError SyntaxError SyntaxError SyntaxError SyntaxError SyntaxError SyntaxError\n",
    "all invalid cases throw SyntaxError",
  );
});

test("linear-time PikeVM matching and zero leaks across repeated allocations", () => {
  const out = runCompiled(
    "linear_and_leaks",
    `
function dyn(s: string): string { return s; }
function main(): void throws SyntaxError {
  // Classic ReDoS pattern runs in linear time on the PikeVM.
  const redos = new RegExp(dyn("(a+)+b"));
  let big = "";
  for (let i = 0; i < 500; i++) big += "a";
  console.log(redos.test(big + "c"), redos.test(big + "b"));

  // Repeated allocation, copying, dropping, and caught SyntaxErrors under FISH_LEAKS=1.
  let matched = 0;
  for (let i = 0; i < 50; i++) {
    const re = new RegExp(\`item-\${i}-(\\\\d+)\`, "i");
    const copy = re;
    if (copy.test(\`ITEM-\${i}-99\`)) matched++;
    try {
      const _bad = new RegExp("[unclosed-" + String(i));
    } catch (_e) {}
  }
  console.log(matched);
}
`,
  );
  same(out, "false true\n50\n", "linear time and repeated allocs output");
});

test("huge quantifiers and deeply nested groups throw SyntaxError cleanly", () => {
  const out = runCompiled(
    "limits",
    `
function checkThrows(pat: string, flg: string): string {
  try {
    const _r = new RegExp(pat, flg);
    return "OK";
  } catch (e) {
    return e instanceof SyntaxError && e.message.length > 0 ? "SyntaxError" : "Other";
  }
}
function main(): void {
  let deepGroups = "";
  for (let i = 0; i < 500; i++) deepGroups += "(";
  deepGroups += "a";
  for (let i = 0; i < 500; i++) deepGroups += ")";

  let deepClass = "";
  for (let i = 0; i < 300; i++) deepClass += "[";
  deepClass += "a";
  for (let i = 0; i < 300; i++) deepClass += "]";

  const r1 = checkThrows("a{10000000}", "");
  const r2 = checkThrows("(?:){10000000}", "");
  const r3 = checkThrows("(a{100}){100}{100}", "");
  const r4 = checkThrows(deepGroups, "");
  const r5 = checkThrows(deepClass, "v");
  console.log(r1, r2, r3, r4, r5);
}
`,
  );
  same(
    out,
    "SyntaxError SyntaxError SyntaxError SyntaxError SyntaxError\n",
    "huge quantifiers and deep nesting throw SyntaxError",
  );
});

test("optional chaining on RegExp | null", () => {
  const out = runCompiled(
    "optional_chain",
    `
function maybe(present: boolean): RegExp | null throws SyntaxError {
  if (!present) return null;
  const p = "hello" + " world";
  return new RegExp(p, "gi");
}
function main(): void throws SyntaxError {
  const some = maybe(true);
  const none = maybe(false);
  console.log(
    some?.source ?? "NULL",
    some?.flags ?? "NULL",
    some?.global === true,
    some?.ignoreCase === true,
    some?.multiline === true,
  );
  console.log(
    none?.source ?? "NULL",
    none?.flags ?? "NULL",
    none?.global === null,
    none?.ignoreCase === null,
  );
}
`,
  );
  same(
    out,
    "hello world gi true true false\nNULL NULL true true\n",
    "optional chaining on RegExp | null output",
  );
});

test("JS target emits native new RegExp for dynamic patterns", () => {
  const src = [
    "function make(pat: string, flg: string): RegExp throws SyntaxError {",
    "  return new RegExp(pat, flg);",
    "}",
    "function makePlain(pat: string): RegExp throws SyntaxError {",
    "  return new RegExp(pat);",
    "}",
    "function main(): void throws SyntaxError {",
    '  const r1 = make("hello" + " world", "i");',
    '  const r2 = makePlain("\\\\d+");',
    '  console.log(r1.test("HELLO WORLD"), r1.source, r1.flags, r2.test("42"));',
    "}",
  ].join("\n");
  let js = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    js = jsModule(checked, {
      src,
      file: "runtime_regexp_js.fsh",
      sources: [],
      release: false,
      library: false,
    }).js;
  } catch (e) {
    assert(false, `jsModule failed: ${e.message}`);
  }
  assert(
    js.includes("new RegExp("),
    `emitted JS missing native new RegExp(...):\n${js}`,
  );
  assert(
    !js.includes("regexp compile"),
    `emitted JS leaked native helper name:\n${js}`,
  );
});
