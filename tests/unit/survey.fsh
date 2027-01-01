// Each project is a fresh directory removed at the test's end, the CLI
// is the native fishc, and an object Bun compares with toEqual is shown here as sorted lines or as
// its JSON, so it prints in full when it differs.
import { spawnSync } from "std:child_process";
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { dependencies, type Dependencies } from "../../src/deps.fsh";
import {
  checkRules,
  formatRanking,
  formatRuleCheck,
  needsOf,
  rank,
  readPlan,
  stepsOf,
  type CheckedRule,
  type Curve,
  type Plan,
  type PlanItem,
  type Ranking,
  type Step,
  type Unit,
} from "../../src/rank.fsh";
import {
  compare,
  featureOf,
  featuresOf,
  formatComparison,
  formatComparisonMarkdown,
  formatProfile,
  formatReadiness,
  formatReport,
  formatReportMarkdown,
  grade,
  profileRanking,
  readiness,
  readReport,
  ruleFeatures,
  scanFiles,
  survey,
  worse,
  type Builtin,
  type Comparison,
  type Report,
  type RuleCount,
} from "../../src/survey.fsh";
import { LINT_RULES, RULES } from "../../src/rules.fsh";
import { formatSketch, sketch, type Sketch } from "../../src/sketch.fsh";
import {
  formatTrial,
  refusalOf,
  trial,
  type Trial,
  type Tried,
} from "../../src/trial.fsh";
import {
  fishc,
  fishcPath,
  read,
  root,
  same,
  text,
  type Ran,
} from "./support.fsh";

function sample(): string {
  return join(root(), "tests", "survey", "sample");
}

function cli(args: string[]): Ran {
  return fishc(root(), args);
}

// Fails the test with both lists shown when they differ.
function list(got: Ref<string[]>, want: Ref<string[]>, what: string): void {
  assert(
    got === want,
    `${what}:\n--- expected\n${want.join("\n")}\n--- got\n${got.join("\n")}`,
  );
}

function sorted(xs: string[]): string[] {
  let out = xs;
  out.sort();
  return out;
}

// A project in a fresh directory, from file paths to their text.
function project(files: Ref<[string, string][]>): string {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "survey-"));
    for (const [path, text] of files) {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), text);
    }
  } catch (e) {
    assert(false, `can't write a project: ${e.message}`);
  }
  return dir;
}

function done(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function readable(path: string): boolean {
  try {
    readdirSync(path);
    return true;
  } catch (_e) {
    return false;
  }
}

// What each rule counts, those above zero, as sorted `id: count` lines.
function nonzero(r: Ref<Report>): string[] {
  let out: string[] = [];
  for (const x of r.rules) if (x.count > 0) out.push(`${x.id}: ${x.count}`);
  for (const x of r.waiting) if (x.count > 0) out.push(`${x.id}: ${x.count}`);
  return sorted(out);
}

// What each rule counts in one snippet of TypeScript.
function counts(src: string): string[] {
  const dir = project([["main.ts", src]]);
  const found = nonzero(survey(dir));
  done(dir);
  return found;
}

function countsAre(src: string, want: string[]): void {
  list(counts(src), sorted(want), src);
}

// The features each file waits on, as JSON.
function features(dir: string): string {
  return JSON.stringify(scanFiles(dir).map((f) => featuresOf(f)));
}

function rule(r: Ref<Report>, id: string, waiting: boolean): usize {
  const all: Ref<RuleCount[]> = waiting ? r.waiting : r.rules;
  for (let i: usize = 0; i < all.length; i++) if (all[i]!.id === id) return i;
  assert(false, `no rule ${id}`);
  return 0;
}

function ranked(
  dirs: Ref<string[]>,
  self?: string,
  plan?: Plan,
  exclude: string[] = [],
): Ranking {
  try {
    return rank(dirs, self, plan, exclude);
  } catch (e) {
    assert(false, `rank throws ${e.message}`);
    return {
      repos: [],
      curve: { start: { files: 0, lines: 0, share: 0 }, steps: [], unread: [] },
    };
  }
}

function planOf(path: string): Plan {
  try {
    return readPlan(path);
  } catch (e) {
    assert(false, `readPlan throws ${e.message}`);
    return new Map<string, PlanItem>();
  }
}

test("each rule counts what the sample shows", () => {
  list(
    nonzero(survey(sample())),
    sorted([
      "parse: 1",
      "R1: 1",
      "R2: 1",
      "R3: 1",
      "decorators: 1",
      "G1: 3",
      "G6: 1",
      "G8: 1",
      "G10: 1",
      "A1: 1",
      "A2: 1",
      "A3: 1",
      "A4: 1",
      "A8: 1",
      "A9: 1",
    ]),
    "counts",
  );
});

test("fetch counts as available", () => {
  countsAre(
    'async function f(): Promise<string> {\n  const res = await fetch("http://localhost/");\n  return await res.text();\n}\n',
    [],
  );
});

test("G12 counts disposal beyond a class's own disposers, which 'using' and 'await using' run", () => {
  countsAre("class C {\n  [Symbol.dispose]() {}\n}\n", []);
  countsAre("class C {\n  async [Symbol.asyncDispose]() {}\n}\n", []);
  countsAre("class C {\n  [Symbol.asyncDispose]() {}\n}\n", ["G12: 1"]);
  countsAre(
    "class C {\n  [Symbol.dispose]() {}\n}\nconst k = Symbol.asyncDispose;\nconst s = new DisposableStack();\n",
    ["G12: 2"],
  );
});

test("using declarations over a class with a disposer parse, so their file isn't counted as unparsed", () => {
  countsAre(
    "class C {\n  [Symbol.dispose]() {}\n}\nfunction f() {\n  using c = new C();\n}\n",
    [],
  );
  countsAre(
    "class C {\n  async [Symbol.asyncDispose]() {}\n}\nasync function f() {\n  await using c = new C();\n}\n",
    [],
  );
});

test("the reject rules are counted through the migration detector, R5 to R7 too", () => {
  countsAre(
    'function f() {\n  eval("1");\n  const g = new Function("x");\n  A.prototype.m = g;\n  Object.defineProperty(o, "k", {});\n  delete o.k;\n}\n',
    ["R1: 2", "R2: 2", "R3: 1"],
  );
  countsAre(
    'function f() {\n  return arguments.length;\n}\nconst s = Symbol("s");\n',
    ["R5: 1", "R6: 1"],
  );
  countsAre(
    "interface I { a: number }\ninterface I { b: number }\nclass C {}\nnamespace C { export const x = 1; }\n",
    ["R7: 2"],
  );
});

test("A1, A3 and A8 are counted through the migration detector, as before, fixable or not", () => {
  countsAre(
    "var a = 1;\nfor (var i = 0; i < 2; i++) {}\ndeclare var d: number;\nconst b = a == 1 || x != y;\nconst u = JSON.parse(s) as U;\nconst v = JSON.parse<U>(s) as U;\n",
    ["A1: 2", "A3: 2", "A8: 2"],
  );
});

test("the lint and the survey share one rule table: every id the lint names, each with the table's action and title in the survey", () => {
  let table: string[] = [];
  for (const r of LINT_RULES) {
    assert(!table.includes(r.id), `${r.id} is in the table twice`);
    table.push(r.id);
  }
  let named: string[] = [];
  for (const file of ["migrate.fsh", "needless.fsh"]) {
    for (const m of read(join(root(), "src", file)).matchAll(
      /"([ACGNOR]\d+)"/g,
    ))
      if (!named.includes(m[1])) named.push(m[1]);
  }
  named.sort();
  let sorted = table.clone();
  sorted.sort();
  list(named, sorted, "the ids the lint's sources name against the table's");
  let ids = RULES.clone();
  ids.sort();
  list(ids, sorted, "fishc lint --rule's ids against the table's");
  const dir = project([["a.ts", "export const x = 1;\n"]]);
  const r = survey(dir);
  for (const want of LINT_RULES) {
    const row = r.rules.find((x) => x.id === want.id);
    if (want.lintOnly === true)
      assert(
        row === undefined,
        `the survey counts ${want.id}, which the table marks lint-only`,
      );
    else
      assert(
        row !== undefined &&
          row.action === want.action &&
          row.title === want.title,
        `the survey's row for ${want.id} isn't the table's`,
      );
  }
  done(dir);
});

test("the survey counts G2, G3 and G11 through the migration detector, with rows for each", () => {
  countsAre(
    "async function save(): Promise<void> {}\nfunction main(xs: number[], i: number) {\n  const a = { n: 1 };\n  const b = a;\n  b.n = 2;\n  save();\n  return xs[i] + a.n;\n}\n",
    ["G2: 1", "G3: 1", "G11: 1"],
  );
  const dir = project([["a.ts", "export const x = 1;\n"]]);
  const r = survey(dir);
  let ids: string[] = [];
  for (const x of r.rules) ids.push(x.id);
  for (const x of r.waiting) ids.push(x.id);
  for (const id of ["G2", "G3", "G11"])
    assert(ids.includes(id), `no row for ${id}`);
  done(dir);
});

test("import.meta is counted unless it reads a member Fish fixes while compiling", () => {
  countsAre(
    "const a = import.meta.dir;\nconst b = join(import.meta.dirname, import.meta.file, import.meta.env.HOME);\nif (import.meta.main) run(import.meta.path, import.meta.url);\n",
    ["importMeta: 1"],
  );
  countsAre(
    'const r = import.meta.resolve("x");\nconst m = import.meta;\nconst t = new.target;\n',
    ["importMeta: 2"],
  );
  countsAre(
    'const { file, dirname } = import.meta;\nconst p = import.meta["filename"];\n',
    [],
  );
});

test("the timer forms Fish doesn't take are counted, and the timers it does aren't", () => {
  countsAre(
    "function main() {\n  setTimeout(f, 1);\n  const t = setInterval(f, 2, a, b);\n  clearTimeout(t);\n}\n",
    [],
  );
  countsAre(
    "function main() {\n  setImmediate(f);\n  setImmediate(f, a, b, c);\n  setTimeout(f, 1).unref();\n  setTimeout(f, 1, a, b, c);\n}\n",
    ["timerForms: 2"],
  );
  countsAre("function main() {\n  auth.refresh();\n  page.hasRef();\n}\n", []);
});

test("a const changed later and a callback taking the array are counted", () => {
  countsAre(
    'function f() {\n  const xs = [1];\n  xs.push(2);\n  const m = new Map<string, i64>();\n  m.set("a", 1);\n  const o = { n: 1 };\n  o.n++;\n  const p: { k: i64[] } = g();\n  p.k[0] = 1;\n  const d = { a: 1 };\n  delete d.a;\n}\n',
    ["R3: 1", "constMutation: 5"],
  );
  countsAre(
    "function f() {\n  const xs = [1];\n  const n = xs.length;\n  const ys = xs.map((x) => x);\n  let zs = [1];\n  zs.push(2);\n  const t = g();\n  t.push(1);\n}\n",
    [],
  );
  countsAre(
    "function f() {\n  const a = xs.map((x, i, all) => all.length);\n  const b = xs.reduce((acc, x, i, all) => acc, 0);\n  const c = xs.filter((x, i) => i > 0);\n  const d = xs.reduce((acc, x, i) => acc + i, 0);\n}\n",
    ["arrayCallbacks: 2"],
  );
});

test("forms that look alike are told apart", () => {
  countsAre(
    "const a = JSON.parse(s) as User;\nconst b = JSON.stringify(a);\n",
    ["A8: 1"],
  );
  countsAre(
    'const a = JSON.parse(s);\nconst b = JSON.stringify(a, null, 2);\nconst c = JSON.stringify(a, ["k"]);\n',
    [],
  );
  countsAre("const b = JSON.stringify(a, (k, v) => v);\n", []);
  countsAre("const b = structuredClone(a);\n", ["structuredClone: 1"]);
  countsAre("const a = JSON.parse(s, revive) as User;\n", ["A8: 1"]);
  countsAre(
    'import os from "node:os";\nimport { hostname } from "os";\nimport { tmpDir } from "os";\n',
    ["nodeBuiltins: 1"],
  );
  countsAre('export { hostname } from "node:os";\nexport * from "os";\n', []);
  countsAre('export * as system from "os";\n', ["nodeBuiltins: 1"]);
  countsAre(
    'export * as shapes from "./shapes";\nexport * as pkg from "left-pad";\n',
    ["moduleForms: 1"],
  );
  countsAre(
    'import { connect } from "node:tls";\nimport * as tls from "tls";\nexport const s = tls.connect(443, "x");\nimport https from "node:https";\n',
    ["nodeBuiltins: 2"],
  );
  same(
    `${featureOf("nodeBuiltins", "tls") ?? "undefined"}, ${featureOf("nodeBuiltins", "https") ?? "undefined"}`,
    "node:tls, Node built-ins",
    "featureOf",
  );
  countsAre(
    'import path from "path";\nimport { sep } from "path";\nexport function f(x: string) {\n  return path.join(x, sep) + path.toNamespacedPath(x);\n}\n',
    ["nodeBuiltins: 1"],
  );
  countsAre(
    'import path from "node:path";\nexport const b = path.isAbsolute(x) ? path.format(path.parse(x)) : x;\n',
    [],
  );
  countsAre(
    "function f() {\n  console.error(1);\n  console.warn(2);\n  console.info(3);\n  console.time();\n  console.group();\n  console.dir(5);\n  console.table(4);\n  console.profile();\n  const t = Date.now() + performance.now();\n}\n",
    ["console: 1"],
  );
  countsAre(
    "function f() {\n  const a = process.argv[2];\n  const h = process.env.HOME;\n  process.exit(1);\n}\n",
    [],
  );
  countsAre(
    'function f() {\n  process.env.X = "y";\n  delete process.env.Y;\n  const p = process.ppid;\n  const c = { ...process.env, Z: "1" };\n  process.env.W += "x";\n}\n',
    ["process: 1"],
  );
  countsAre(
    'function f() {\n  process.stdout.write("a");\n  process.stderr.write("b");\n  const t = process.stdout.isTTY;\n  const o = process.stdout;\n}\n',
    ["process: 1"],
  );
  countsAre(
    "function f() {\n  const { HOME } = process.env;\n  const k = Object.keys(process.env);\n  const e = process.env;\n  const h = process.env?.HOME;\n  process.env.N++;\n}\n",
    ["process: 4"],
  );
  countsAre(
    'async function f() {\n  const t = await Bun.file("a").text();\n  Bun.spawnSync(["ls"], { cwd: Bun.env.HOME });\n  await Bun.sleep(1);\n  return Bun.which("sh") + Bun.version + new Bun.CryptoHasher("sha256").digest("hex");\n}\n',
    [],
  );
  countsAre(
    "function f() {\n  const c = Bun.gc(true);\n  return Bun.build({ entrypoints: [] });\n}\n",
    ["bunGlobals: 2"],
  );
  countsAre(
    "const Bun = { spawn() {} };\nfunction f() {\n  Bun.spawn();\n}\n",
    [],
  );
  countsAre(
    'import { which, sleep, serve, $, password } from "bun";\nimport { plugin } from "bun";\n',
    ["bunModules: 1"],
  );
  countsAre(
    "type F = (x: number) => void;\nconst g = function () { return 1; };\n",
    ["A9: 1"],
  );
  countsAre("const g = function* () { yield 1; };\n", [
    "generatorExpressions: 1",
  ]);
  countsAre(
    "declare const DEV: boolean;\nlet a = 1;\nexport let b = 2;\nfor (const x of [1]) {}\n",
    ["A4: 2"],
  );
  countsAre(
    "export function f(): i64 { return 1; }\nexport const x = 1;\nexport interface I {}\n",
    [],
  );
  countsAre('"use strict";\nsetup();\n', []);
  countsAre(
    "for (const [k, v] of m) {}\nfor (const { x, y: z } of ps) {}\nfor (const [a = 1, [b], ...c] of q) {}\nfor await (const { d: { e } = f, ...g } of r) {}\n",
    [],
  );
  countsAre(
    'const { [K]: a, [E.B]: b, ["c"]: c } = o;\nfor (const { [K]: x } of ps) {}\nconst { [f()]: d } = o;\nconst { [Symbol.iterator]: it } = o;\n',
    ["destructuring: 2"],
  );
  countsAre("function f() { enum E { A } class C {} }\n", []);
  countsAre(
    'type P = { x: number };\nfunction f({ x }: P = { x: 1 }) {}\nclass C { constructor(public n: number = 1, readonly s = "a") {} }\nfunction g({ y } = { y: 1 }) {}\n',
    ["defaults: 1"],
  );
  countsAre(
    "function f(n: number) { class C { m() { return n; } } class D { m(k: number) { return k; } } }\n",
    ["localCaptures: 1"],
  );
  countsAre(
    "const s = f.call(o, 1);\nconst p = Promise.all([]);\nconst q = Promise.any([]);\n",
    [],
  );
  countsAre(
    "class A { #x = 1; get #g() { return 1; } m(o: A) { return this.#x + (#x in o ? 1 : 0); } }\n",
    [],
  );
  countsAre("﻿var y = 2;\n", ["A1: 1"]);
  countsAre("function f(a?: string) { return () => class {}; }\n", ["A2: 1"]);
  countsAre('const a = Number.parseInt(s);\nconst f = Function("x");\n', [
    "R1: 1",
  ]);
  countsAre(
    "const r = Math.random();\nconst n = Math.floor(Math.sqrt(x) * Math.PI);\n",
    [],
  );
  countsAre(
    'const a = /x+/.test(s) && /(y)/.exec(s);\nconst b = new RegExp("z", "i");\nconst c = new RegExp(`w`);\n',
    [],
  );
  countsAre("const a = /x+/g.test(s);\nconst i = re.lastIndex;\n", [
    "regexState: 2",
  ]);
  countsAre("function f() { [a, b] = [b, a]; g([c] = [1]); }\n", [
    "destructuringAssignment: 1",
  ]);
  countsAre("function f() { a ??= 1; g(b ??= 2); }\n", [
    "nullishAssignment: 1",
  ]);
  countsAre(
    "const id = <T>(x: T) => x;\nconst g = f(<T>(x: T) => x);\ntype F = <T>(x: T) => T;\ninterface I { m<T>(x: T): T }\nclass C { m<T>(x: T): T { return x; } }\n",
    [],
  );
  countsAre(
    "class D { f: <T>(x: T) => T = id; }\nconst xs: (<T>(x: T) => T)[] = [];\nconst u: (<T>(x: T) => T) | number = 1;\n",
    ["genericFunctionsHeld: 3"],
  );
  countsAre(
    'const a = s.match("x") && s.search(`y${z}`);\nconst n = s.matchAll(/z/g).next();\nconst r = s.replaceAll("a", "b") + s.replaceAll(/a/g, "b");\n',
    ["regexStrings: 2"],
  );
  countsAre(
    'const r = new RegExp(p);\nconst t = s.replace(/a/g, "b").split(/,/);\nconst u = s.replace("a", "b");\n',
    ["dynamicRegex: 1"],
  );
  countsAre(
    'declare let d: number;\ndeclare global { var g: number; }\ndeclare module "m" { export const x: number; }\n',
    ["namespaces: 2", "R7: 2"],
  );
  countsAre(
    "abstract class A { abstract x: number; abstract m(): void; abstract get g(): number; }\n",
    [],
  );
  countsAre("function main(): void {}\nmain();\nmain().catch(report);\n", []);
  countsAre(
    'const a = String.raw`\\d+${x}`;\nconst b = sql`select ${x}`;\nconst c = String.raw({ raw: ["a"] });\nconst d = db.query`select ${x}`;\n',
    ["tagged: 1"],
  );
});

test("each file names the planned features it waits on", () => {
  const dir = project([
    ["a.ts", "const o = { ...base, port: 1 };\nconst xs = [...ys];\n"],
    ["b.ts", "let a, b;\n[a, b] = [1, 2];\nconst { x } = p;\n"],
    ["c.ts", "const = ;\n"],
    ["d.ts", "function main(): void {}\n"],
  ]);
  list(
    sorted(
      scanFiles(dir).map((f) => `${f.file}: ${JSON.stringify(featuresOf(f))}`),
    ),
    ["a.ts: []", "b.ts: []", 'c.ts: ["parser gaps"]', "d.ts: []"],
    "features",
  );
  done(dir);
});

test("a member call points at its method, and each rule keeps its first three examples", () => {
  const dir = project([
    [
      "main.ts",
      "x.forEach(async () => {}); y.z.forEach(async () => {}); w.v.u.forEach(async () => {}); t.forEach(async () => {});\n",
    ],
  ]);
  const r = survey(dir);
  const g10: Ref<RuleCount> = r.rules[rule(r, "G10", false)]!;
  assert(g10.count === 4, `G10 counts ${g10.count}`);
  same(
    g10.examples.map((e) => `${e.col}`).join(", "),
    "3, 32, 63",
    "the columns",
  );
  done(dir);
});

test("discovery takes .ts, .tsx and .mts, and skips dependencies, hidden directories, declarations and links", () => {
  const dir = project([
    ["a.ts", "var a = 1;\n"],
    ["b.mts", "var b = 1;\n"],
    ["c.tsx", "var c = 1;\n"],
    ["d.d.ts", "var d: number;\n"],
    ["e.d.mts", "var e: number;\n"],
    ["node_modules/dep/index.ts", "var f = 1;\n"],
    [".cache/g.ts", "var g = 1;\n"],
  ]);
  try {
    symlinkSync(join(dir, "a.ts"), join(dir, "link.ts"));
    symlinkSync(dir, join(dir, "loop"));
  } catch (e) {
    assert(false, e.message);
  }
  const r = survey(dir);
  assert(r.files === 3, `${r.files} files`);
  const a1 = r.rules[rule(r, "A1", false)]!.count;
  assert(a1 === 3, `A1 counts ${a1}`);
  done(dir);
});

test("JSX is read, and counted as a rewrite to guide", () => {
  const dir = project([
    [
      "view.tsx",
      "const name = 'a';\nconst v = <div class=\"x\">{name}</div>;\nconst w = <p/>;\n",
    ],
  ]);
  const r = survey(dir);
  same(`${r.lines} ${r.unread.files}`, "3 0", "lines read and files unread");
  const jsx = r.rules[rule(r, "jsx", false)]!.count;
  assert(jsx === 2, `jsx counts ${jsx}`);
  done(dir);
});

test("a spread on an HTML element is read as JSX, not as a spread argument", () => {
  const dir = project([
    [
      "button.tsx",
      "const props = { id: 'a' };\nconst b = <button type=\"button\" {...props} />;\n",
    ],
  ]);
  const r = survey(dir);
  same(`${r.lines} ${r.unread.files}`, "2 0", "lines read and files unread");
  const jsx = r.rules[rule(r, "jsx", false)]!.count;
  assert(jsx === 1, `jsx counts ${jsx}`);
  assert(
    !r.rules.some((x) => x.id === "spread" && x.count > 0) &&
      !r.waiting.some((x) => x.id === "spread" && x.count > 0),
    "no spread argument counted",
  );
  done(dir);
});

test("a file that can't be read adds its own blocker, not its lines", () => {
  const dir = project([
    ["ok.ts", "delete o.k;\n"],
    ["bad.ts", "let x!: number;\nconst = ;\n"],
    ["view.tsx", "const v = <div>;\n"],
  ]);
  const r = survey(dir);
  assert(r.lines === 1, `${r.lines} lines`);
  same(`${r.unread.files} ${r.unread.lines}`, "2 3", "unread files and lines");
  const parse: Ref<RuleCount> = r.waiting[rule(r, "parse", true)]!;
  const note = parse.examples.length > 0 ? (parse.examples[0]!.note ?? "") : "";
  assert(note.includes("expected"), `the note: ${note}`);
  assert(parse.count === 2, `parse counts ${parse.count}`);
  // Graded per 1000 lines at least; with most lines unread, no grade at all.
  assert(r.score === 10, `score ${r.score}`);
  assert(r.grade === null, `grade ${r.grade ?? "none"}`);
  assert(
    formatReport(r).includes("no grade: only 25% of the lines could be read"),
    formatReport(r),
  );
  done(dir);
  const second = project([
    ["a.tsx", "delete globalThis.x;\nconst v = <div>;\n"],
  ]);
  assert(survey(second).grade === null, "a.tsx is graded");
  done(second);
  const third = project([["a.tsx", "let x!: number;\n"]]);
  const t = survey(third);
  const parses = t.waiting[rule(t, "parse", true)]!.count;
  assert(parses === 1, `parse counts ${parses}`);
  done(third);
});

test("an unreadable file or directory is skipped", () => {
  const dir = project([
    ["a.ts", "var a = 1;\n"],
    ["secret/b.ts", "var b = 1;\n"],
  ]);
  try {
    chmodSync(join(dir, "secret"), 0o000);
    const r = survey(dir);
    // As root a mode of 000 doesn't stop reading, so the directory is surveyed after all.
    const files: usize = readable(join(dir, "secret")) ? 2 : 1;
    chmodSync(join(dir, "secret"), 0o755);
    assert(r.files === files, `${r.files} files`);
    assert(r.unread.files === 0, `${r.unread.files} unread`);
  } catch (e) {
    assert(false, e.message);
  }
  done(dir);
});

test("a file too deeply nested to parse is counted unread, not a crash", () => {
  const dir = project([
    ["a.ts", "var a = 1;\n"],
    ["deep.ts", `const x = ${"(".repeat(20000)}1${")".repeat(20000)};\n`],
  ]);
  const r = survey(dir);
  assert(r.files === 2, `${r.files} files`);
  assert(r.unread.files === 1, `${r.unread.files} unread`);
  const parse: Ref<RuleCount> = r.waiting[rule(r, "parse", true)]!;
  same(
    parse.examples.length > 0 ? (parse.examples[0]!.note ?? "") : "",
    "this is nested too deeply to compile; split it into smaller parts",
    "the note",
  );
  done(dir);
});

test("the grade counts rejected constructs and guided rewrites per 1000 lines", () => {
  const scores: f64[] = [0, 5, 5.1, 15, 15.1, 40, 40.1, 100, 100.1];
  same(scores.map((s) => grade(s)).join(""), "AABBCCDDF", "grades");
  const r = survey(sample());
  const weighed = (10 * r.counts.reject + 3 * r.counts.guided) as f64;
  const lines = (r.lines > 1000 ? r.lines : 1000) as f64;
  const want = Math.round(((weighed * 1000) / lines) * 10) / 10;
  assert(r.score === want, `score ${r.score}, not ${want}`);
  const dir = project([
    [
      "main.ts",
      "function main(): void {\n  const x: number = 1;\n  console.log(x.toString());\n}\n",
    ],
  ]);
  const text = formatReport(survey(dir));
  assert(text.includes("grade A (score 0 per 1000 lines)"), text);
  done(dir);
});

test("the JSON lists every rule, with zero counts", () => {
  const run = cli(["survey", sample(), "--json"]);
  try {
    const r = JSON.parse<Report>(run.out);
    same(
      JSON.stringify(r),
      JSON.stringify(survey(sample(), [], r.compile !== undefined)),
      "the report",
    );
    assert(
      r.rules.length + r.waiting.length === 62,
      `${r.rules.length + r.waiting.length} rules`,
    );
  } catch (e) {
    assert(
      false,
      `the JSON doesn't parse as a report: ${e.message}\n${run.out}${run.err}`,
    );
  }
});

test("fishc survey prints the grade, the rewrites and what Fish still needs, with locations", () => {
  const run = cli(["survey", sample()]);
  const out = run.out;
  assert(run.code === 0, `exit code ${run.code}: ${run.err}`);
  assert(out.includes("fishc survey: 3 files"), out);
  assert(
    /grade [A-F] \(score [\d.]+ per 1000 lines, from \d+% of the lines\)/.test(
      out,
    ),
    out,
  );
  assert(out.includes("top rewrites"), out);
  assert(out.includes("waiting on Fish"), out);
  assert(/e\.g\. src\/broken\.ts:1:7 \(expected/.test(out), out);
});

test("the Markdown report has the grade, a counts table and a table per list, its cells escaped", () => {
  const dir = project([
    ["a.ts", "var a = 1;\nconst b = a == 1;\n"],
    ["v.ts", "const v = <div>|</div>;\n"],
    ["w.ts", "const w = (;\n"],
  ]);
  const text = formatReportMarkdown(survey(dir));
  assert(text.startsWith("### fishc survey: 3 files, "), text);
  assert(/\*\*(Grade [A-F]|No grade)\*\*/.test(text), text);
  assert(
    text.includes("| construct | count |\n| --- | ---: |\n| rejected | 0 |"),
    text,
  );
  assert(text.includes("| unread, not in the score | 1 file (1 line) |"), text);
  assert(
    text.includes(
      "#### Top rewrites\n\n| count | rewrite | first seen |\n| ---: | --- | --- |\n",
    ),
    text,
  );
  assert(!text.includes("<div>"), text);
  for (const line of text.split("\n"))
    if (line.startsWith("|"))
      assert(line.endsWith(" |") || line.endsWith("|"), line);
  done(dir);
});

test("the Markdown comparison has a then and now table and the rules that moved", () => {
  const dir = project([["a.ts", "var a = 1;\n"]]);
  const then = survey(dir);
  try {
    writeFileSync(
      join(dir, "a.ts"),
      "var a = 1;\nconsole.profile(a);\nconsole.debug(a);\n",
    );
  } catch (e) {
    assert(false, e.message);
  }
  const text = formatComparisonMarkdown(compare(then, survey(dir)));
  assert(
    text.includes("|  | then | now | change |\n| --- | ---: | ---: | ---: |"),
    text,
  );
  assert(text.includes("| lines | 1 | 3 | +2 |"), text);
  assert(text.includes("#### Waiting on Fish, changed"), text);
  assert(
    formatComparisonMarkdown(compare(then, then)).includes(
      "No rule's count changed.",
    ),
    "unchanged",
  );
  done(dir);
});

test("fishc survey --format md prints Markdown, and refuses unknown or clashing formats", () => {
  const md = cli(["survey", sample(), "--format", "md"]);
  assert(
    md.code === 0 && md.out.startsWith("### fishc survey: 3 files"),
    `${md.code}: ${md.out}${md.err}`,
  );
  same(
    cli(["survey", sample(), "--format", "json"]).out,
    cli(["survey", sample(), "--json"]).out,
    "--format json",
  );
  same(
    cli(["survey", sample(), "--format", "text"]).out,
    cli(["survey", sample()]).out,
    "--format text",
  );
  const unknown = cli(["survey", sample(), "--format", "html"]);
  assert(
    unknown.code !== 0 &&
      unknown.err.includes("'html' isn't a format; give text, md or json"),
    unknown.err,
  );
  const both = cli(["survey", sample(), "--format", "md", "--json"]);
  assert(
    both.code !== 0 && both.err.includes("ask for different formats"),
    both.err,
  );
  const ranked = cli(["survey", "--rank", sample(), "--format", "md"]);
  assert(
    ranked.code !== 0 && ranked.err.includes("rankings print as text or json"),
    ranked.err,
  );
});

test("fishc survey refuses a missing directory, a file, and a directory with no TypeScript", () => {
  const missing = cli(["survey", join(sample(), "missing")]);
  assert(missing.err.includes("doesn't exist"), missing.err);
  const file = cli(["survey", join(sample(), "src", "app.ts")]);
  assert(file.code === 2, `a file: exit code ${file.code}`);
  const dir = project([["readme.md", "hi\n"]]);
  const run = cli(["survey", dir]);
  assert(run.code === 2, `no TypeScript: exit code ${run.code}`);
  assert(run.err.includes("holds no TypeScript files"), run.err);
  done(dir);
});

test("--exclude leaves out a directory, every one a ** glob names, and a file", () => {
  const dir = project([
    ["src/a.ts", "var a = 1;\n"],
    ["src/a.test.ts", "var t = 1;\n"],
    ["dist/b.ts", "var b = 1;\n"],
    ["packages/p/generated/c.ts", "var c = 1;\n"],
    ["packages/p/d.ts", "var d = 1;\n"],
  ]);
  const names = (exclude: string[]): string[] =>
    sorted(scanFiles(dir, false, exclude).map((f) => f.file));
  list(
    names([]),
    [
      "dist/b.ts",
      "packages/p/d.ts",
      "packages/p/generated/c.ts",
      "src/a.test.ts",
      "src/a.ts",
    ],
    "nothing excluded",
  );
  list(
    names(["dist", "**/generated/", "**/*.test.ts"]),
    ["packages/p/d.ts", "src/a.ts"],
    "excluded",
  );
  assert(
    survey(dir, ["dist", "packages"]).files === 2,
    "the report counts what is left",
  );
  assert(readiness(dir, ["src"]).length === 3, "--files lists what is left");
  const r = ranked([dir], undefined, undefined, ["src", "dist"]);
  assert(
    r.repos[0]!.files === 2,
    `the ranking reads ${r.repos[0]!.files} files`,
  );
  const run = cli([
    "survey",
    dir,
    "--exclude",
    "dist",
    "--exclude",
    "packages",
    "--json",
  ]);
  try {
    assert(JSON.parse<Report>(run.out).files === 2, run.out);
  } catch (e) {
    assert(false, `${e.message}\n${run.out}${run.err}`);
  }
  done(dir);
});

test("fishc survey refuses an --exclude reaching outside, and says when it leaves nothing", () => {
  const dir = project([["src/a.ts", "var a = 1;\n"]]);
  for (const g of ["../x", "/abs", ""]) {
    const run = cli(["survey", dir, "--exclude", g]);
    assert(
      run.code === 2 && run.err.includes("reaches outside the project"),
      `${g}: ${run.code} ${run.err}`,
    );
  }
  const none = cli(["survey", dir, "--exclude", "src"]);
  assert(
    none.code === 2 && none.err.includes("and what --exclude leaves out"),
    none.err,
  );
  done(dir);
});

function big(): string {
  return 'declare module "m" {}\n'.repeat(10);
}

function steps(r: Ref<Ranking>): string[] {
  return r.curve.steps.map(
    (s) =>
      `${s.feature} ${s.gained.files} ${s.gained.lines} ${s.portable.share}`,
  );
}

test("the curve picks the feature freeing the most lines first, and frees a file only once all it needs exist", () => {
  const one = project([
    ["a.ts", big()],
    ["b.ts", "for (k in o) {}\n"],
    ["c.ts", "namespace N {}\nfor (k in o) {}\n"],
  ]);
  const two = project([["d.ts", "function main(): void {}\n"]]);
  const r = ranked([one, two]);
  same(
    `${r.curve.start.files} ${r.curve.start.lines} ${r.curve.start.share}`,
    "1 1 7.1",
    "the start",
  );
  list(steps(r), ["Namespaces 1 10 78.5", "for...in 2 3 100"], "the steps");
  const second: Ref<{ rules: string[]; files: usize; lines: usize }> =
    r.curve.steps[1]!;
  same(
    `${second.rules.join(",")} ${second.files} ${second.lines}`,
    "forIn 2 3",
    "the second step",
  );
  same(r.repos.map((x) => `${x.files}`).join(", "), "3, 1", "the repos' files");
  done(one);
  done(two);
});

test("a project using Buffer ports, but for the Buffer members std lacks, found by name", () => {
  const dir = project([
    [
      "a.ts",
      'import { Buffer } from "node:buffer";\nexport function pack(a: Uint8Array): Buffer {\n  const head = Buffer.alloc(4);\n  head.writeUIntBE(a.length, 0, 4);\n  return Buffer.concat([head, Buffer.from(a)]);\n}\n',
    ],
    ["b.ts", "export const one = 1;\n"],
  ]);
  const r = ranked([dir]);
  assert(r.curve.start.share < 100, `start share ${r.curve.start.share}`);
  same(
    r.curve.steps.map((s) => s.feature).join(", "),
    "Node built-ins",
    "the steps",
  );
  same(features(dir), '[["Node built-ins"],[]]', "the features");
  done(dir);
});

function selfSteps(r: Ref<Ranking>): string[] {
  const own: Ref<{ dir: string; curve: Curve } | undefined> = r.self;
  if (own === undefined) return ["no self curve"];
  return own.curve.steps.map((s) => `${s.feature} ${s.portable.share}`);
}

test("unread files are left out of the steps but not the shares, and the self curve stands alone", () => {
  const repo = project([
    ["a.ts", big()],
    ["bad.ts", "const = ;\n"],
    ["v.tsx", "const v = <div>;\nconst w = 1;\n"],
  ]);
  const self = project([["s.ts", "for (k in o) {}\n"]]);
  const r = ranked([repo], self);
  same(
    `${r.repos[0]!.unread.files} ${r.repos[0]!.unread.lines}`,
    "2 3",
    "unread",
  );
  list(
    r.curve.steps.map((s) => `${s.feature} ${s.portable.share}`),
    ["Namespaces 76.9"],
    "the steps",
  );
  list(
    r.curve.unread.map((u) => `${u.feature} ${u.files} ${u.lines}`),
    ["parser gaps 2 3"],
    "unread",
  );
  assert(
    formatRanking(r).includes("also waiting, in files Fish couldn't read"),
    formatRanking(r),
  );
  list(selfSteps(r), ["for...in 100"], "the self steps");
  done(repo);
  done(self);
});

test("imports wait on other files or Node built-ins by how they are written, and npm packages run", () => {
  const first = project([
    ["a.ts", 'import x from "./x";\n'],
    ["b.ts", 'import { z } from "zod";\nimport y from "@s/y";\n'],
    [
      "c.ts",
      'import { connect } from "node:tls";\nimport crypto = require("crypto");\n',
    ],
    ["d.ts", 'import * as m from "./x";\n'],
    [
      "e.ts",
      'async function f() { const m = await import("./x"); const { y } = await import("./y"); }\n',
    ],
  ]);
  same(
    features(first),
    '[[],[],["node:tls"],[],[]]',
    "relative, npm and built-in imports",
  );
  done(first);
  const second = project([
    ["a.ts", 'import w from "ws";\nimport { test } from "bun:test";\n'],
    [
      "b.ts",
      'import x from "~/x";\nimport y from "@/y";\nimport z from "#z";\n',
    ],
    ["c.ts", 'async function f() { return await import("pkg"); }\n'],
  ]);
  same(
    features(second),
    `[[],[],["Dynamic imports and whole-package re-exports"]]`,
    "bun, aliases and dynamic imports",
  );
  const scans = scanFiles(second);
  const rules = scans[0]!.findings.map((x) => x[0]);
  assert(rules.includes("testSuites"), rules.join(", "));
  done(second);
  const third = project([
    ["a.ts", 'import * as w from "ws";\nexport { x } from "ws";\n'],
    ["b.ts", 'import q = require("ws");\nexport = q;\n'],
    ["c.ts", 'export * from "ws";\n'],
    ["d.ts", "import q = Outer.Inner;\n"],
  ]);
  same(
    features(third),
    '[[],[],[],["Dynamic imports and whole-package re-exports"]]',
    "namespace and CommonJS forms, and a package re-exported whole",
  );
  done(third);
});

test("the ranking waits on what replaces each package a file imports, or on the package when nothing does", () => {
  const dir = project([
    [
      "a.ts",
      'import { Command } from "commander";\nimport express from "express";\n',
    ],
    [
      "b.ts",
      'import mongoose from "mongoose";\nimport type { Options } from "yargs";\nimport { type Meow } from "meow";\n',
    ],
    [
      "c.ts",
      'import { left } from "left-pad/lib";\nimport { rpc } from "@acme/rpc/client";\nexport * from "left-pad";\n',
    ],
    [
      "d.ts",
      'import nodemailer from "nodemailer";\nimport cors from "cors";\n',
    ],
    ["plan.md", "- [ ] 4. **Typed CLI arguments**\n"],
  ]);
  same(
    JSON.stringify(
      scanFiles(dir)
        .filter((f) => f.file.endsWith(".ts"))
        .map((f) => f.packages.clone()),
    ),
    '[["commander"],["mongoose"],["left-pad","@acme/rpc"],["nodemailer","cors"]]',
    "the packages",
  );
  const r = ranked([dir], undefined, planOf(join(dir, "plan.md")));
  same(`${r.curve.start.files}`, "3", "files portable at the start");
  list(
    r.curve.steps.map((s) => `${planShown(s)} ${s.rules.join(",")}`),
    [
      "package @acme/rpc: null packages",
      "package left-pad: null packages",
    ],
    "the steps",
  );
  same(
    `${r.curve.steps[1]!.gained.files} ${r.curve.steps[1]!.portable.share}`,
    "1 100",
    "the last step",
  );
  done(dir);
});

test("an installed package with no declarations imports as JsValues, as a typed one imports; a missing one is the dependency report's", () => {
  const dir = project([
    ["a.ts", 'import u from "untyped";\n'],
    ["b.ts", 'import t from "typed";\n'],
    ["c.ts", 'import m from "missing";\n'],
    ["node_modules/untyped/package.json", '{"name":"untyped","main":"i.js"}'],
    ["node_modules/untyped/i.js", "module.exports = 1;\n"],
    [
      "node_modules/typed/package.json",
      '{"name":"typed","main":"i.js","types":"i.d.ts"}',
    ],
    ["node_modules/typed/i.js", "module.exports = 1;\n"],
    [
      "node_modules/typed/i.d.ts",
      "declare const t: number;\nexport default t;\n",
    ],
  ]);
  same(features(dir), "[[],[],[]]", "the features");
  done(dir);
});

test("ties go to the feature carrying most of what waits, then to the name, despite float noise", () => {
  // Ten 1-line files share their line among ten features, so A weighs ten tenths, which floats
  // add to just under 1; B and Z weigh exactly 1, tied with A, which comes first by name.
  let units: Unit[] = [];
  for (let i: i64 = 0; i < 10; i++) {
    let waits = new Set<string>(["A"]);
    for (let k: i64 = 0; k < 9; k++) waits.add(`F${i}-${k}`);
    units.push({ lines: 1, waits, rules: [] });
  }
  units.push({ lines: 2, waits: new Set<string>(["B", "Z"]), rules: [] });
  const made = stepsOf(units, 12, undefined);
  same(
    made.steps
      .slice(0, 2)
      .map((s) => s.feature)
      .join(", "),
    "A, B",
    "the first two steps",
  );
});

function planShown(s: Ref<Step>): string {
  const p: Ref<{ item: string; done: boolean } | null | undefined> = s.plan;
  if (p === null) return `${s.feature}: null`;
  return `${s.feature}: ${p!.item} ${p!.done}`;
}

test("a plan names each feature's item and whether it is done", () => {
  const dir = project([
    ["a.ts", big() + "for (k in o) {}\nnamespace N {}\n"],
    [
      "plan.md",
      "## Plan\n\n- [ ] 7. **Namespaces** - modules\n  - [x] 9b. **for...in** - keys\n",
    ],
  ]);
  const r = ranked([dir], undefined, planOf(join(dir, "plan.md")));
  list(
    sorted(r.curve.steps.map((s) => planShown(s))),
    sorted(["Namespaces: 7 false", "for...in: 9b true"]),
    "the plan items",
  );
  assert(
    formatRanking(r, true).includes("(plan item 9b, done)"),
    formatRanking(r, true),
  );
  done(dir);
  const crlf = project([
    [
      "plan.md",
      "- [ ] 1. **`for...in`** - keys\r\n- [x]  2.  **Regex**\r\n- [ ] 3. **Regex**\r\n",
    ],
  ]);
  const plan = planOf(join(crlf, "plan.md"));
  const shown = (title: string): string => {
    const p = plan.get(title);
    return p === undefined ? "undefined" : `${p.item} ${p.done}`;
  };
  same(
    `${shown("for...in")}, ${shown("regex")}`,
    "1 false, 2 true",
    "the items",
  );
  done(crlf);
  const readme = project([["readme.md", "# Hello\n"]]);
  let thrown = "";
  try {
    readPlan(join(readme, "readme.md"));
  } catch (e) {
    thrown = e.message;
  }
  assert(
    thrown.includes("no '- [ ] N. **Title**' items"),
    `readPlan gives: ${thrown === "" ? "a plan" : thrown}`,
  );
  done(readme);
});

test("--check-rules reports a rule whose feature the plan lacks or has done, and keeps one that says it stays", () => {
  const dir = project([
    [
      "plan.md",
      "- [ ] 1. **Open thing** - x\n- [x] 2. **`Done thing`** - y\n- [x] 3. **Kept thing** - z\n",
    ],
  ]);
  const plan = planOf(join(dir, "plan.md"));
  const c = checkRules(
    [
      { rule: "a", feature: "Open thing" },
      { rule: "b", feature: "done thing" },
      { rule: "c", feature: "Kept thing", stays: "part of it still waits" },
      { rule: "d", feature: "Nowhere" },
    ],
    plan,
  );
  const shown = (rs: Ref<CheckedRule[]>): string =>
    rs
      .map((r) => `${r.rule} ${r.feature} ${r.item ?? "-"} ${r.stays ?? "-"}`)
      .join("; ");
  same(
    `${c.rules} | ${shown(c.missing)} | ${shown(c.done)} | ${shown(c.kept)}`,
    "4 | d Nowhere - - | b done thing 2 - | c Kept thing 3 part of it still waits",
    "the check",
  );
  const text = formatRuleCheck(c);
  assert(
    text.startsWith(
      "fishc survey --check-rules: 4 rules naming a feature; 1 not in the plan, 1 done",
    ),
    text,
  );
  assert(
    text.includes("  b: done thing (plan item 2)") &&
      text.includes("  c: Kept thing (plan item 3): part of it still waits"),
    text,
  );
  done(dir);
});

test("every survey rule naming a feature is checked, Node built-ins' planned equivalents by module", () => {
  const rules = ruleFeatures().map((r) => r.rule);
  assert(
    rules.includes("forIn") && rules.includes("nodeBuiltins (node:tls)"),
    rules.join(", "),
  );
  assert(
    !rules.includes("R1") &&
      !rules.includes("nodeBuiltins (node:fs)") &&
      !rules.includes("nodeBuiltins (node:events)"),
    rules.join(", "),
  );
});

test("fishc survey --check-rules takes a plan, and fails while a rule is reported", () => {
  const dir = project([
    ["plan.md", "- [ ] 1. **Nothing the survey names** - x\n"],
  ]);
  const ran = cli(["survey", "--check-rules", "--plan", join(dir, "plan.md")]);
  assert(
    ran.code === 1 &&
      ran.out.includes("not in the plan") &&
      ran.out.includes("  forIn: for...in"),
    `${ran.code}\n${ran.out}${ran.err}`,
  );
  const json = cli([
    "survey",
    "--check-rules",
    "--plan",
    join(dir, "plan.md"),
    "--json",
  ]);
  assert(json.code === 1 && json.out.includes('"missing"'), json.out);
  const bare = cli(["survey", "--check-rules"]);
  assert(
    bare.code !== 0 && bare.err.includes("--check-rules --plan"),
    bare.err,
  );
  done(dir);
});

test("a plan line's needs are read as item numbers, ranges spelled out", () => {
  same(
    needsOf(
      "- [ ] 9. **X** - y; needs 24, 29, 653 and a `CompileError`; also needs 754",
    ).join(" "),
    "24 29 653 754",
    "a list then another needs",
  );
  same(
    needsOf("- [ ] 9. **X** - needs 178a to 178c, 183 and 873 to 875").join(
      " ",
    ),
    "178a 178b 178c 183 873 874 875",
    "ranges",
  );
  same(
    needsOf(
      "- [ ] 9. **X** - needs 161, since codegen; needs its own plan",
    ).join(" "),
    "161",
    "words after the numbers",
  );
});

function waitShown(s: Ref<Step>): string {
  const w: Ref<string[] | undefined> = s.waits;
  return w === undefined ? s.feature : `${s.feature} waits ${w.join(",")}`;
}

test("a feature whose plan item needs an open item is ranked after what it needs", () => {
  let units: Unit[] = [
    { lines: 10, waits: new Set<string>(["Big"]), rules: [] },
    { lines: 1, waits: new Set<string>(["Small"]), rules: [] },
    { lines: 5, waits: new Set<string>(["Lone"]), rules: [] },
  ];
  let plan: Plan = new Map<string, PlanItem>();
  plan.set("big", { item: "2", done: false, needs: ["1"] });
  plan.set("small", { item: "1", done: false, needs: [] });
  plan.set("lone", { item: "3", done: false, needs: ["4"] });
  plan.set("elsewhere", { item: "4", done: false, needs: [] });
  const made = stepsOf(units, 16, plan);
  same(
    made.steps.map((s) => waitShown(s)).join(", "),
    "Small, Big, Lone waits 4",
    "the order",
  );
  plan.set("elsewhere", { item: "4", done: true, needs: [] });
  same(
    stepsOf(units, 16, plan)
      .steps.map((s) => s.feature)
      .join(", "),
    "Lone, Small, Big",
    "a done prerequisite holds nothing back",
  );
  const r: Ranking = {
    repos: [],
    curve: { start: made.start, steps: made.steps, unread: [] },
  };
  assert(
    formatRanking(r, true).includes("Lone  (plan item 3, needs 4 first)"),
    formatRanking(r, true),
  );
});

test("fishc survey --rank prints and gives JSON, and refuses what it can't read", () => {
  const a = project([["a.ts", big()]]);
  const s = project([["s.ts", "const o = { ...p };\n"]]);
  const text = cli(["survey", "--rank", a, "--self", s]).out;
  assert(text.includes("1. Namespaces"), text);
  assert(text.includes(`self-hosting (${s})`), text);
  const json = cli(["survey", "--rank", a, "--json"]).out;
  try {
    same(
      JSON.stringify(JSON.parse<Ranking>(json)),
      JSON.stringify(ranked([a])),
      "the JSON",
    );
  } catch (e) {
    assert(false, `the JSON doesn't parse as a ranking: ${e.message}\n${json}`);
  }
  const refused: string[][] = [
    ["survey", "--rank", a, "--plan", join(a, "missing.md")],
    ["survey", "--rank", a, join(a, "nope")],
    ["survey", a, s],
    ["survey", a, "--self", s],
    ["survey", "--rank"],
    ["survey", "--rank", a, "--self", ""],
    ["build", "x.fsh", "--rank"],
  ];
  for (const args of refused) {
    const run = cli(args.clone());
    assert(run.code === 2, `${args.join(" ")}: exit code ${run.code}`);
  }
  const noSelf = cli(["survey", "--rank", a, "--self"]);
  assert(noSelf.err.includes("fishc:"), noSelf.err);
  const twice = cli(["survey", "--rank", a, a]);
  assert(twice.err.includes("already surveyed"), twice.err);
  // A ranking made without a plan gives no step a plan.
  assert(!json.includes('"plan"'), json);
  done(a);
  done(s);
});

test("a comparison lists the rules that moved, the furthest first, a new rule from nothing", () => {
  const dir = project([
    ["a.ts", "var a = 1;\nvar b = 2;\nconst xs = console.profile(f, 1);\n"],
  ]);
  try {
    const then = readReport(JSON.stringify(survey(dir)));
    writeFileSync(
      join(dir, "a.ts"),
      "const a = 1;\nconst xs = console.profile(f, 1) && console.profile(g, 2) && console.profile(h, 3);\ndelete o.k;\n",
    );
    const c = compare(then, survey(dir));
    list(
      c.rules.map((m) => `${m.id} ${m.then} ${m.now} ${m.change}`),
      ["A1 2 0 -2", "console 1 3 2", "R3 0 1 1"],
      "the rules",
    );
    assert(c.then.counts.reject === 0, `then rejects ${c.then.counts.reject}`);
    assert(c.now.counts.reject === 1, `now rejects ${c.now.counts.reject}`);
    const text = formatComparison(c);
    assert(text.includes("rejected  0 -> 1 (+1)"), text);
    assert(
      text.includes(
        "      +2  console methods besides log, error, warn, debug, info, time, timeEnd, count, group, groupEnd, assert, trace, table and dir (1 -> 3)",
      ),
      text,
    );
    assert(
      text.indexOf("rewrites that changed") <
        text.indexOf("waiting on Fish, changed"),
      text,
    );
    assert(
      formatComparison(compare(then, then)).includes("no rule's count changed"),
      formatComparison(compare(then, then)),
    );
  } catch (e) {
    assert(false, e.message);
  }
  done(dir);
});

test("a project partway through a port reports its Fish files, and a comparison shows them grow", () => {
  const dir = project([
    ["a.ts", "var a = 1;\n"],
    ["b.fsh", "const b = 1;\n\nconsole.log(b);\n"],
  ]);
  try {
    const r = survey(dir);
    same(`${r.version} ${r.files} ${r.lines}`, "3 1 1", "the TypeScript read");
    same(JSON.stringify(r.ported), '{"files":1,"lines":2}', "ported");
    const text = formatReport(r);
    assert(
      text.includes("  ported:   1 file (2 lines) in Fish, 67% of the lines"),
      text,
    );
    assert(
      formatReportMarkdown(r).includes(
        "| ported | 1 file (2 lines) in Fish, 67% of the lines |",
      ),
      formatReportMarkdown(r),
    );
    const then = readReport(JSON.stringify(r));
    same(
      JSON.stringify(then.ported),
      '{"files":1,"lines":2}',
      "ported read back",
    );
    writeFileSync(join(dir, "c.fsh"), "let c = 2;\n");
    const c = compare(then, survey(dir));
    const shown = formatComparison(c);
    assert(
      shown.includes("  fsh files 1 -> 2 (+1)") &&
        shown.includes("  fsh lines 2 -> 3 (+1)"),
      shown,
    );
    assert(
      formatComparisonMarkdown(c).includes("| Fish lines | 2 | 3 | +1 |"),
      formatComparisonMarkdown(c),
    );
    // A report saved before Fish files were counted had none.
    const old = readReport('{"files":1,"lines":1,"rules":[]}');
    assert(old.ported === undefined, "an old report has nothing ported");
    assert(
      formatComparison(compare(old, survey(dir))).includes(
        "  fsh files 0 -> 2 (+2)",
      ),
      formatComparison(compare(old, survey(dir))),
    );
    assert(
      !formatComparison(compare(old, old)).includes("fsh files"),
      formatComparison(compare(old, old)),
    );
  } catch (e) {
    assert(false, e.message);
  }
  done(dir);
});

// What readReport throws for `text`, or "" when it reads it.
function refusal(text: string): string {
  try {
    readReport(text);
    return "";
  } catch (e) {
    return e.message;
  }
}

function savedRule(fields: string): string {
  return `{"files":1,"lines":3,"rules":[{${fields}}]}`;
}

test("a baseline must be a saved survey report, and is scored again by today's rules", () => {
  assert(refusal("not json").includes("isn't JSON"), refusal("not json"));
  // Bun writes the count 1e999 as JSON.stringify does, null, and leaves an undefined title out.
  const bad = [
    "null",
    "[]",
    "5",
    "{}",
    '{"rules": []}',
    savedRule('"id":"A1","action":"auto","title":"var","count":null'),
    savedRule('"id":"A1","action":"auto","title":"var","count":-2.5'),
    savedRule('"id":"A1","action":"auto","title":"var","count":"4"'),
    savedRule('"id":"A1","action":"auto","count":4'),
    savedRule('"id":"A1","action":"maybe","title":"var","count":4'),
    '{"files":1,"lines":3,"rules":[{"id":"A1","action":"auto","title":"var","count":1},{"id":"A1","action":"auto","title":"var","count":2}]}',
    '{"files":"1","lines":3,"rules":[]}',
    '{"files":1,"lines":3,"unread":1,"rules":[]}',
    '{"files":1,"lines":3,"ported":{"files":1},"rules":[]}',
  ];
  for (const text of bad)
    assert(
      refusal(text).includes("isn't a 'fishc survey --json' report"),
      `${text}: ${refusal(text) === "" ? "read" : refusal(text)}`,
    );
  // A report saved before `waiting` and `unread` existed, with a score made by older rules.
  try {
    const old = readReport(
      '{"files":1,"lines":36,"score":1628.6,"grade":"F","counts":{},"rules":[{"id":"R3","action":"reject","title":"delete","count":1},{"id":"arrayMethods","action":"unsupported","title":"array methods","count":3}]}',
    );
    same(`${old.unread.files} ${old.unread.lines}`, "0 0", "unread");
    same(
      `${old.score} ${old.grade ?? "none"} ${old.counts.unsupported} ${old.waiting.map((r) => r.id).join(",")}`,
      "10 B 3 arrayMethods",
      "the rescored report",
    );
    let bumped = old.clone();
    for (let i: usize = 0; i < bumped.rules.length; i++)
      bumped.rules[i]!.count += 100000;
    const text = formatComparison(compare(old, bumped));
    assert(text.includes("+100000  delete (1 -> 100001)"), text);
  } catch (e) {
    assert(false, e.message);
  }
});

test("fishc survey --compare shows what changed since a saved report, and refuses bad baselines", () => {
  const dir = project([
    ["app/a.ts", "var a = 1;\n"],
    ["old.json", ""],
    ["bad.json", "{}"],
    ["text.txt", "nope"],
  ]);
  const app = join(dir, "app");
  try {
    writeFileSync(join(dir, "old.json"), cli(["survey", app, "--json"]).out);
    writeFileSync(join(app, "a.ts"), "var a = 1;\nvar b = 2;\n");
  } catch (e) {
    assert(false, e.message);
  }
  const run = cli(["survey", app, "--compare", join(dir, "old.json")]);
  assert(run.code === 0, `exit code ${run.code}: ${run.err}`);
  assert(run.out.includes("      +1  var: const or let (1 -> 2)"), run.out);
  // The order of the JSON's keys isn't checked: Fish writes an object's keys sorted by name, where
  // Bun writes them as the type declares them.
  const out = cli([
    "survey",
    app,
    "--compare",
    join(dir, "old.json"),
    "--json",
  ]).out;
  try {
    const json = JSON.parse<Comparison>(out);
    list(
      json.rules.map(
        (m) => `${m.id} ${m.action} ${m.title} ${m.then} ${m.now} ${m.change}`,
      ),
      ["A1 auto var: const or let 1 2 1"],
      "the rules",
    );
  } catch (e) {
    assert(
      false,
      `the JSON doesn't parse as a comparison: ${e.message}\n${out}`,
    );
  }
  const expectations: [string[], string][] = [
    [
      ["survey", app, "--compare", join(dir, "bad.json")],
      "isn't a 'fishc survey --json' report",
    ],
    [["survey", app, "--compare", join(dir, "text.txt")], "isn't JSON"],
    [
      ["survey", app, "--compare", join(dir, "missing.json")],
      "can't be compared: it doesn't exist",
    ],
    [["survey", app, "--compare", dir], "it isn't a file"],
    [
      ["survey", "--rank", app, "--compare", join(dir, "old.json")],
      "rankings can't be compared yet",
    ],
  ];
  for (const [args, said] of expectations) {
    const err = cli(args.clone()).err;
    assert(err.includes(said), `${args.join(" ")}: ${err}`);
  }
  const build = cli(["build", "x.fsh", "--compare", "old.json"]);
  assert(build.code === 2, `build --compare: exit code ${build.code}`);
  done(dir);
});

test("fishc survey --compare old.json new.json compares two saved reports, surveying nothing", () => {
  const dir = project([
    ["app/a.ts", "var a = 1;\n"],
    ["old.json", ""],
    ["new.json", ""],
    ["bad.json", "{}"],
  ]);
  const app = join(dir, "app");
  try {
    writeFileSync(join(dir, "old.json"), cli(["survey", app, "--json"]).out);
    writeFileSync(join(app, "a.ts"), "var a = 1;\nvar b = 2;\n");
    writeFileSync(join(dir, "new.json"), cli(["survey", app, "--json"]).out);
    // Only the saved reports are read, so the project changing again shows nowhere.
    writeFileSync(join(app, "a.ts"), "");
  } catch (e) {
    assert(false, e.message);
  }
  const run = cli([
    "survey",
    "--compare",
    join(dir, "old.json"),
    join(dir, "new.json"),
  ]);
  assert(run.code === 0, `exit code ${run.code}: ${run.err}`);
  assert(run.out.includes("      +1  var: const or let (1 -> 2)"), run.out);
  const back = cli([
    "survey",
    "--compare",
    join(dir, "new.json"),
    join(dir, "old.json"),
    "--json",
  ]);
  assert(
    back.code === 0 && back.out.includes('"change": -1'),
    `${back.code}: ${back.out}${back.err}`,
  );
  const expectations: [string[], string][] = [
    [
      ["survey", "--compare", join(dir, "old.json"), join(dir, "bad.json")],
      `the report '${join(dir, "bad.json")}' can't be compared: it isn't a 'fishc survey --json' report`,
    ],
    [
      ["survey", "--compare", join(dir, "bad.json"), join(dir, "new.json")],
      `the baseline '${join(dir, "bad.json")}' can't be compared`,
    ],
    [["survey", join(dir, "new.json")], "is a file; give the directory"],
  ];
  for (const [args, said] of expectations) {
    const err = cli(args.clone()).err;
    assert(err.includes(said), `${args.join(" ")}: ${err}`);
  }
  done(dir);
});

function depsOf(dir: string): Dependencies {
  const d = dependencies(dir);
  if (d === undefined) {
    assert(false, `${dir} has no dependencies`);
    return {
      counts: { std: 0, planned: 0, native: 0, pure: 0, unknown: 0 },
      list: [],
    };
  }
  return d;
}

function countsOf(d: Ref<Dependencies>): string {
  return `std ${d.counts.std}, planned ${d.counts.planned}, native ${d.counts.native}, pure ${d.counts.pure}, unknown ${d.counts.unknown}`;
}

function pkg(extra: string): string {
  return `{"name":"p","version":"1.0.0"${extra}}`;
}

test("dependencies are sorted into std, planned, native, pure and not installed", () => {
  const dir = project([
    [
      "app/package.json",
      '{"dependencies":{"express":"^4","gyp":"1","flagged":"1","built":"1","prebuilt":"1","compiled":"1","plain":"1","@scope/plain":"1","hoisted":"1","missing":"1"},"devDependencies":{"chokidar":"^3"}}',
    ],
    ["app/a.ts", "const x = 1;\n"],
    ["app/node_modules/express/package.json", pkg("")],
    ["app/node_modules/gyp/package.json", pkg("")],
    ["app/node_modules/gyp/binding.gyp", "{}"],
    ["app/node_modules/flagged/package.json", pkg(',"gypfile":true')],
    [
      "app/node_modules/built/package.json",
      pkg(',"dependencies":{"node-gyp-build":"^4"}'),
    ],
    [
      "app/node_modules/prebuilt/package.json",
      pkg(',"optionalDependencies":{"prebuilt-darwin-arm64":"1"}'),
    ],
    ["app/node_modules/compiled/package.json", pkg("")],
    ["app/node_modules/compiled/build/Release/c.node", ""],
    ["app/node_modules/plain/package.json", pkg("")],
    ["app/node_modules/@scope/plain/package.json", pkg("")],
    ["node_modules/hoisted/package.json", pkg("")],
  ]);
  const app = join(dir, "app");
  const d = depsOf(app);
  list(
    sorted(d.list.map((x) => `${x.name}: ${x.group}`)),
    sorted([
      "express: std",
      "gyp: native",
      "flagged: native",
      "built: native",
      "prebuilt: native",
      "compiled: native",
      "plain: pure",
      "@scope/plain: pure",
      "hoisted: pure",
      "missing: unknown",
      "chokidar: std",
    ]),
    "the groups",
  );
  same(
    countsOf(d),
    "std 2, planned 0, native 5, pure 3, unknown 1",
    "the counts",
  );
  let watcher = "none";
  for (const x of d.list) {
    if (x.name !== "chokidar") continue;
    const e: Ref<{ name: string; planned: boolean } | undefined> = x.equivalent;
    watcher = `${x.dev} ${x.kind} ${e !== undefined ? `${e.name} ${e.planned}` : "none"}`;
  }
  same(watcher, "true unknown std:fs/promises's watch false", "chokidar");
  const r = survey(app);
  same(
    JSON.stringify(r.dependencies),
    JSON.stringify(d),
    "the report's dependencies",
  );
  const text = formatReport(r);
  assert(text.includes("dependencies (11, 1 dev)"), text);
  assert(text.includes("express (serve and Router)"), text);
  assert(
    /native:\s+5  gyp, flagged, built, prebuilt, compiled/.test(text),
    text,
  );
  const out = cli(["survey", app, "--json"]).out;
  try {
    const plain = JSON.parse<Report>(out);
    const native =
      plain.dependencies !== undefined ? plain.dependencies.counts.native : 0;
    assert(native === 5, `${native} native`);
    assert(plain.grade === survey(app).grade, `grade ${plain.grade ?? "none"}`);
  } catch (e) {
    assert(false, `the JSON doesn't parse as a report: ${e.message}\n${out}`);
  }
  done(dir);
});

test("a project without package.json has no dependency section, and a broken one is noted", () => {
  const dir = project([["a.ts", "const x = 1;\n"]]);
  assert(
    dependencies(dir) === undefined,
    "dependencies without a package.json",
  );
  assert(
    !formatReport(survey(dir)).includes("dependencies"),
    formatReport(survey(dir)),
  );
  done(dir);
  const broken = project([
    ["a.ts", "const x = 1;\n"],
    ["package.json", "[1, 2]"],
  ]);
  assert(
    formatReport(survey(broken)).includes(
      "package.json can't be read: it isn't an object",
    ),
    formatReport(survey(broken)),
  );
  done(broken);
});

test("a workspace root's dependencies take in each workspace's package.json from its globs", () => {
  const dir = project([
    [
      "package.json",
      '{"workspaces":["packages/*","./apps/*/","!packages/skipped"],"devDependencies":{"vitest":"^1"}}',
    ],
    [
      "packages/core/package.json",
      '{"name":"@m/core","dependencies":{"express":"^4","plain":"1"}}',
    ],
    ["packages/core/a.ts", "const x = 1;\n"],
    [
      "packages/web/package.json",
      '{"name":"@m/web","dependencies":{"@m/core":"workspace:*","plain":"2","local":"1"},"devDependencies":{"vitest":"^1"}}',
    ],
    ["packages/web/node_modules/local/package.json", pkg("")],
    ["packages/skipped/package.json", '{"dependencies":{"skipped-dep":"1"}}'],
    ["packages/notes/readme.md", "no package here\n"],
    [
      "apps/site/package.json",
      '{"name":"site","dependencies":{"@m/web":"1"},"devDependencies":{"tsx":"4"}}',
    ],
    ["apps/site/nested/package.json", '{"dependencies":{"too-deep":"1"}}'],
    ["node_modules/plain/package.json", pkg("")],
  ]);
  const d = depsOf(dir);
  list(
    described(d),
    sorted([
      "express: std serve and Router false",
      "plain: pure undefined false",
      "local: pure undefined false",
      "vitest: std describe, it and test blocks run by fishc test, with std:test's expect true",
      "tsx: unknown undefined true",
    ]),
    "the dependencies",
  );
  same(`${d.workspaces ?? 0}`, "3", "the workspaces read");
  assert(
    formatReport(survey(dir)).includes("dependencies (5, 2 dev, 3 workspaces)"),
    formatReport(survey(dir)),
  );
  done(dir);
  const yarn = project([
    ["package.json", '{"workspaces":{"packages":["libs/**"]}}'],
    ["libs/a/b/package.json", '{"dependencies":{"deep":"1"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  list(
    described(depsOf(yarn)),
    ["deep: unknown undefined false"],
    "Yarn's workspaces object",
  );
  done(yarn);
  const plain = project([
    ["package.json", '{"workspaces":3,"dependencies":{"lodash":"1"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const p = depsOf(plain);
  assert(
    p.workspaces === undefined && p.list.length === 1,
    `${p.list.length} dependencies`,
  );
  done(plain);
});

// Each dependency as its name, group, equivalent and whether it is a dev dependency.
function described(d: Ref<Dependencies>): string[] {
  return sorted(
    d.list.map((x) => {
      const e: Ref<{ name: string; planned: boolean } | undefined> =
        x.equivalent;
      return `${x.name}: ${x.group} ${e !== undefined ? e.name : "undefined"} ${x.dev}`;
    }),
  );
}

test("dependency classification ignores dev helpers, odd names and odd manifests", () => {
  const dir = project([
    [
      "package.json",
      '﻿{"dependencies":{"constructor":"1","toString":"1","bench":"1","utils":"1","crypto":"1","shared":"1","async-mutex":"1","bcryptjs":"1","query-string":"1","odd":1},"devDependencies":{"shared":"1","socket.io":"1"}}',
    ],
    ["a.ts", "const x = 1;\n"],
    [
      "node_modules/bench/package.json",
      pkg(',"devDependencies":{"bindings":"1","nan":"1"}'),
    ],
    [
      "node_modules/utils/package.json",
      pkg(
        ',"optionalDependencies":{"linux-utils":"1","@capacitor/android":"1"}',
      ),
    ],
    [
      "node_modules/crypto/package.json",
      pkg(',"optionalDependencies":{"nan":"1"}'),
    ],
    ["node_modules/shared/package.json", pkg("")],
    ["node_modules/socket.io/package.json", pkg("")],
  ]);
  list(
    described(depsOf(dir)),
    sorted([
      "constructor: unknown undefined false",
      "toString: unknown undefined false",
      "bench: pure undefined false",
      "utils: pure undefined false",
      "crypto: native undefined false",
      "shared: pure undefined false",
      "async-mutex: std Semaphore false",
      "bcryptjs: std Bun.password (argon2id and bcrypt) and std:auth's hashPassword false",
      "query-string: std URL and URLSearchParams false",
      "socket.io: pure undefined true",
    ]),
    "the dependencies",
  );
  done(dir);
  const listed = project([
    ["package.json", '{"dependencies":["express"]}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  assert(
    depsOf(listed).list.length === 0,
    "an array of dependencies gives some",
  );
  done(listed);
  const pnp = project([
    ["package.json", '{"dependencies":{"lodash":"1"}}'],
    [".pnp.cjs", ""],
    ["a.ts", "const x = 1;\n"],
  ]);
  const text = formatReport(survey(pnp));
  assert(text.includes("Yarn Plug'n'Play"), text);
  assert(text.includes("not installed:    1  lodash"), text);
  done(pnp);
});

function equivalents(d: Ref<Dependencies>): string[] {
  return d.list.map((x) => {
    const e: Ref<{ name: string; planned: boolean } | undefined> = x.equivalent;
    return e !== undefined ? `${e.name} ${e.planned}` : "undefined";
  });
}

test("pg and postgres are replaced by std's postgres module", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"pg":"8","postgres":"3"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 2, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    ["the postgres module's Pool false", "the postgres module's Pool false"],
    "the equivalents",
  );
  done(dir);
});

test("better-sqlite3 and sqlite3 are replaced by std:sqlite", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"better-sqlite3":"11","sqlite3":"5"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 2, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    ["std:sqlite's Database false", "std:sqlite's Database false"],
    "the equivalents",
  );
  done(dir);
});

test("lmdb and level are replaced by std:kv", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"lmdb":"3","level":"8"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 2, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    ["std:kv's KvStore false", "std:kv's KvStore false"],
    "the equivalents",
  );
  done(dir);
});

test("minisearch and lunr are replaced by std:search", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"minisearch":"7","lunr":"2"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 2, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    ["std:search's SearchIndex false", "std:search's SearchIndex false"],
    "the equivalents",
  );
  done(dir);
});

test("the AWS SDK's S3 packages are replaced by std:s3", () => {
  const dir = project([
    [
      "package.json",
      '{"dependencies":{"@aws-sdk/client-s3":"3","@aws-sdk/s3-request-presigner":"3"}}',
    ],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 2, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    ["std:s3's S3Client, as Bun's false", "std:s3's S3Client, as Bun's false"],
    "the equivalents",
  );
  done(dir);
});

test("kysely is replaced by std:query", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"kysely":"0.27"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 1, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    [
      "std:query's Kysely, compiling to SQL for std:postgres and std:sqlite false",
    ],
    "the equivalents",
  );
  done(dir);
});

test("kysely-codegen is replaced by fishc db pull", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"kysely-codegen":"0.17"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 1, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    [
      "fishc db pull, writing a DB type from a live Postgres or SQLite schema false",
    ],
    "the equivalents",
  );
  done(dir);
});

test("drizzle-kit is replaced by fishc db diff", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"drizzle-kit":"0.30"}}'],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 1, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    ["fishc db diff, writing SQL migrations from changed table types false"],
    "the equivalents",
  );
  done(dir);
});

test("the OpenTelemetry packages are replaced by std's std:trace module", () => {
  const dir = project([
    [
      "package.json",
      '{"dependencies":{"@opentelemetry/api":"1","@opentelemetry/sdk-node":"0.57","@opentelemetry/exporter-trace-otlp-http":"0.57","@opentelemetry/instrumentation-http":"0.57","@opentelemetry/instrumentation-pg":"0.50"}}',
    ],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 5, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  const tracing = "the std:trace module false";
  list(
    equivalents(d),
    [tracing, tracing, tracing, tracing, tracing],
    "the equivalents",
  );
  done(dir);
});

// Node's own sqlite is synchronous and names its classes otherwise, so an import of it is found
// as a member std lacks, and the report says where std's is. bun:sqlite's Database is std's, and
// a name it lacks still waits.
test("node:sqlite is answered by std:sqlite, bun:sqlite by its own module", () => {
  const dir = project([
    ["a.ts", 'import { DatabaseSync } from "node:sqlite";\n'],
    [
      "b.ts",
      'import { Database, Statement, SQLiteError } from "bun:sqlite";\n',
    ],
  ]);
  same(features(dir), `[["Node built-ins"],[]]`, "the features");
  list(
    builtinsOf(survey(dir)),
    ["sqlite 1 std:sqlite's Database, each call awaited false"],
    "the built-ins",
  );
  done(dir);
  const lacking = project([
    ["c.ts", 'import { constants } from "bun:sqlite";\n'],
  ]);
  same(features(lacking), `[["Bun's own modules"]]`, "a name bun:sqlite lacks");
  done(lacking);
});

test("ws and the frameworks' WebSocket helpers are replaced by Router.ws and the WebSocket client", () => {
  const dir = project([
    [
      "package.json",
      '{"dependencies":{"ws":"8","express-ws":"5","@hono/node-ws":"1"}}',
    ],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 3, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    [
      "Router.ws for a server, and the WebSocket global for a client false",
      "Router.ws for a server, and the WebSocket global for a client false",
      "Router.ws for a server, and the WebSocket global for a client false",
    ],
    "the equivalents",
  );
  done(dir);
});

test("event stream, IP address, JSON-RPC, OAuth, OpenID Connect and WebAuthn packages are replaced by std", () => {
  const dir = project([
    [
      "package.json",
      '{"dependencies":{"eventsource":"2","ipaddr.js":"2","jayson":"4","arctic":"1","openid-client":"5","@simplewebauthn/server":"13"}}',
    ],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 6, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    [
      "the EventSource global false",
      "std:net's IpAddr, SocketAddr, CidrRange and isIP false",
      "std:jsonrpc's RpcServer and RpcClient false",
      "std:oauth's OAuthClient, with PKCE and GitHub and Google presets false",
      "std:oauth's discover and verifyIdToken, over its OAuthClient false",
      "std:webauthn's registrationOptions, verifyRegistration and verifyAuthentication, with 'none' attestation false",
    ],
    "the equivalents",
  );
  done(dir);
});

test("the MCP SDKs are replaced by std:mcp", () => {
  const dir = project([
    [
      "package.json",
      '{"dependencies":{"@modelcontextprotocol/sdk":"1","fastmcp":"3"}}',
    ],
    ["a.ts", "const x = 1;\n"],
  ]);
  const d = depsOf(dir);
  same(
    countsOf(d),
    "std 2, planned 0, native 0, pure 0, unknown 0",
    "the counts",
  );
  list(
    equivalents(d),
    [
      "std:mcp's McpServer, its tools' schemas written from their types false",
      "std:mcp's McpServer, its tools' schemas written from their types false",
    ],
    "the equivalents",
  );
  done(dir);
});

test("node:readline waits on nothing, as readLine and std:stdin replace it", () => {
  const dir = project([
    ["a.ts", 'import { createInterface } from "node:readline";\n'],
  ]);
  same(features(dir), "[[]]", "the features");
  done(dir);
});

function builtinsOf(r: Ref<Report>): string[] {
  const all: Ref<Builtin[] | undefined> = r.builtins;
  if (all === undefined) return [];
  return all.map((b) => {
    const e: Ref<{ name: string; planned: boolean } | undefined> = b.equivalent;
    return e !== undefined
      ? `${b.module} ${b.files} ${e.name} ${e.planned}`
      : `${b.module} ${b.files}`;
  });
}

test("each process member Fish lacks waits on the plan item that provides it, or on itself", () => {
  const dir = project([
    [
      "a.ts",
      'export function f() {\n  process.exitCode = 1;\n  process.on("exit", () => {});\n  process.once("beforeExit", () => {});\n}\n',
    ],
    [
      "b.ts",
      'export function g() {\n  process.once("SIGINT", () => {});\n  return process.hrtime();\n}\n',
    ],
    ["c.ts", "export const t = process.title;\n"],
    ["plan.md", "- [x] 1. **process.exitCode**\n- [ ] 2. **process.hrtime**\n"],
  ]);
  same(
    features(dir),
    '[[],[],["process.title"]]',
    "the features, process.hrtime being Fish's",
  );
  const r = ranked([dir], undefined, planOf(join(dir, "plan.md")));
  list(
    sorted(r.curve.steps.map((s) => planShown(s))),
    ["process.title: null"],
    "the steps",
  );
  const text = formatReadiness(readiness(dir));
  assert(text.includes("c.ts") && text.includes(": process.title (1)"), text);
  done(dir);
});

test("each Node built-in waits on the feature that replaces it, and the ranking names those features", () => {
  const dir = project([
    [
      "a.ts",
      'import { Console } from "node:console";\nimport { connect } from "node:tls";\n',
    ],
    ["b.ts", 'import { setTimeout } from "node:timers/promises";\n'],
    ["c.ts", 'import vm from "vm";\nimport d = require("console");\n'],
    [
      "plan.md",
      "- [ ] 1. **The rest of console**\n- [ ] 2. **node:tls**\n",
    ],
  ]);
  // `timers/promises` is std's own, so b.ts waits on nothing.
  same(
    JSON.stringify(
      scanFiles(dir)
        .filter((f) => f.file.endsWith(".ts"))
        .map((f) => featuresOf(f)),
    ),
    '[["The rest of console","node:tls"],[],["Node built-ins","The rest of console"]]',
    "the features",
  );
  const r = ranked([dir], undefined, planOf(join(dir, "plan.md")));
  list(
    r.curve.steps.map((s) => `${planShown(s)} ${s.rules.join(",")}`),
    [
      "The rest of console: 1 false nodeBuiltins",
      // Each frees one 2-line file, so the tie goes by name.
      "Node built-ins: null nodeBuiltins",
      "node:tls: 2 false nodeBuiltins",
    ],
    "the steps",
  );
  const s = survey(dir);
  same(
    s.waiting[rule(s, "nodeBuiltins", true)]!.examples.map(
      (e) => e.module ?? "undefined",
    ).join(", "),
    "console, tls, vm",
    "the modules",
  );
  done(dir);
  const second = project([
    ["a.ts", 'export * from "zlib";\nexport { connect } from "node:tls";\n'],
    [
      "b.ts",
      'import { test } from "node:test";\nimport http from "node:http";\nimport { Console } from "console";\n',
    ],
    ["c.ts", "class A { constructor() {} }\n"],
  ]);
  same(
    features(second),
    '[["node:tls"],["Jest-style test API","The rest of console"],[]]',
    "re-exports and other built-ins",
  );
  assert(scanFiles(second)[2]!.findings.length === 0, "c.ts has findings");
  done(second);
  // zlib's whole-buffer calls are std's, brotli's included.
  const zlib = project([
    [
      "a.ts",
      'import { gzipSync, gunzipSync, deflateSync, inflateSync, deflateRawSync, inflateRawSync, unzipSync, gzip, unzip } from "node:zlib";\n',
    ],
    ["b.ts", 'import { gzipSync, brotliCompressSync } from "zlib";\n'],
  ]);
  same(features(zlib), "[[],[]]", "zlib");
  done(zlib);
  // Global URL, URLSearchParams and URLPattern are also exported from node:url; querystring is std's.
  const url = project([
    [
      "a.ts",
      'const u = new URL("http://h/?a=1");\nconst p = new URLSearchParams(u.search);\n',
    ],
    [
      "b.ts",
      'import { URL, URLSearchParams, URLPattern } from "node:url";\nimport qs from "querystring";\n',
    ],
  ]);
  same(features(url), "[[],[]]", "url");
  list(
    builtinsOf(survey(url)),
    [
      "querystring 0 std:querystring, for parse, stringify, escape and unescape false",
      "url 0 std:url, for URL, URLSearchParams, URLPattern, parse, parseWithQuery, format, resolve, Url, fileURLToPath, pathToFileURL, domainToASCII and domainToUnicode false",
    ],
    "the built-ins",
  );
  done(url);
});

test("child_process's sync calls and spawn are std's", () => {
  const dir = project([
    [
      "a.ts",
      'import { spawnSync, execFileSync, execSync } from "node:child_process";\n',
    ],
    ["b.ts", 'import { spawn } from "child_process";\n'],
  ]);
  same(features(dir), "[[],[]]", "the features");
  list(
    builtinsOf(survey(dir)),
    [
      "child_process 0 std:child_process, for spawn, spawnSync, exec, execFile, execFileSync and execSync false",
    ],
    "the built-ins",
  );
  done(dir);
});

test("the report lists each Node built-in with its files and what replaces it", () => {
  const dir = project([
    [
      "a.ts",
      'import { connect } from "node:tls";\nimport { EventEmitter } from "node:events";\n',
    ],
    ["b.ts", 'import { connect } from "node:tls";\nimport http from "node:http";\n'],
    [
      "c.ts",
      'import vm from "vm";\nimport { createServer } from "node:net";\nimport { createSocket } from "node:dgram";\n',
    ],
  ]);
  const r = survey(dir);
  list(
    builtinsOf(r),
    [
      "tls 2 node:tls true",
      "vm 1",
      "dgram 0 std:dgram, for createSocket and Socket over UdpSocket false",
      "events 0 std:events, for EventEmitter with on, once, emit, emitAsync, listenerCount and removeAllListeners false",
      "http 0 std:http, for createServer with writeHead, setHeader, write and end, and listen, close and address false",
      "net 0 std:net, for createServer, Server, connect, createConnection, Socket, BlockList, isIP, isIPv4 and isIPv6, with IpAddr, SocketAddr and CidrRange, and listen; TcpListener, TcpStream with setNoDelay, setKeepAlive and read and write timeouts, UnixListener and UnixStream false",
    ],
    "the built-ins",
  );
  const text = formatReport(r);
  for (const line of [
    "  tls                 2 files  planned: node:tls",
    "  dgram               1 file   in std: std:dgram, for createSocket and Socket over UdpSocket",
    "  http                1 file   in std: std:http, for createServer with writeHead, setHeader, write and end, and listen, close and address",
    "  vm                  1 file   nothing planned",
    "  net                 1 file   in std: std:net, for createServer, Server, connect, createConnection, Socket, BlockList, isIP, isIPv4 and isIPv6, with IpAddr, SocketAddr and CidrRange, and listen; TcpListener, TcpStream with setNoDelay, setKeepAlive and read and write timeouts, UnixListener and UnixStream",
  ])
    assert(text.includes(line), `missing ${line} in:\n${text}`);
  const out = cli(["survey", dir, "--json"]).out;
  try {
    const parsed = JSON.parse<Report>(out);
    const n = parsed.builtins !== undefined ? parsed.builtins.length : 0;
    assert(n === 6, `${n} built-ins in the JSON`);
  } catch (e) {
    assert(false, `the JSON doesn't parse as a report: ${e.message}\n${out}`);
  }
  done(dir);
  const plain = project([["a.ts", 'import x from "./x";\n']]);
  assert(
    survey(plain).builtins === undefined,
    "a report with no built-ins has them",
  );
  assert(
    !formatReport(survey(plain)).includes("Node built-ins"),
    formatReport(survey(plain)),
  );
  done(plain);
});

test("optional and rest tuple elements are portable, wherever the rest is; one beside optional elements waits", () => {
  const dir = project([
    [
      "a.ts",
      'const t: [number, string?] = [1];\nconst u: [string, ...number[]] = ["a", 1];\n',
    ],
    ["b.ts", 'const v: [...number[], string] = ["a"];\n'],
    ["c.ts", "const w: [number, string?, ...number[]] = [1];\n"],
  ]);
  same(
    JSON.stringify(scanFiles(dir).map((f) => f.findings.map((x) => x[0]))),
    '[[],[],["tuples"]]',
    "the findings",
  );
  done(dir);
});

test("node:fs, fs/promises and util are std, and a util member std lacks waits on its own feature", () => {
  const dir = project([
    ["a.ts", 'import { readFileSync } from "node:fs";\n'],
    ["b.ts", 'import { readFile } from "node:fs/promises";\nreadFile("x");\n'],
    ["c.ts", 'import { parseArgs, format } from "node:util";\n'],
    ["d.ts", 'import { callbackify } from "node:util";\n'],
  ]);
  same(features(dir), '[[],[],[],["util.callbackify"]]', "the features");
  done(dir);
});

test("node:dns and node:dns/promises record queries are std; another member waits on Node built-ins", () => {
  const dir = project([
    [
      "a.ts",
      'import { lookup, resolve4, resolveMx, Resolver } from "node:dns/promises";\nlookup("x", { all: true });\n',
    ],
    ["b.ts", 'import { resolveCname, resolveTxt } from "node:dns";\n'],
    ["c.ts", 'import { resolveNaptr } from "dns/promises";\n'],
  ]);
  same(features(dir), '[[],[],["Node built-ins"]]', "the features");
  done(dir);
});

test("generic arrows not held by a const are portable", () => {
  const dir = project([["a.ts", "const o = { run: <T>(x: T): T => x };\n"]]);
  same(features(dir), "[[]]", "the features");
  done(dir);
});

test("node:fs members the std module answers are portable; others wait on themselves", () => {
  const dir = project([
    [
      "a.ts",
      'import { readFileSync, statSync, rmSync, mkdirSync, renameSync, copyFileSync, unlinkSync, accessSync, utimesSync, lutimesSync, chmodSync, symlinkSync, linkSync, readlinkSync, constants, openSync, readSync, writeSync, closeSync, fstatSync, ftruncateSync, fchmodSync, fsyncSync } from "node:fs";\n',
    ],
    [
      "c.ts",
      'import { access, utimes, lutimes, chmod, symlink, link, readlink, realpath, constants, open } from "fs/promises";\n',
    ],
    ["b.ts", 'import { watchFile } from "fs";\n'],
  ]);
  same(features(dir), '[[],["fs.watchFile"],[]]', "the features");
  done(dir);
});

test("each fs, fs/promises, path, util and os member std lacks waits on its own plan item, or on itself", () => {
  const dir = project([
    [
      "a.ts",
      'import { watchFile, readFileSync, unwatchFile } from "node:fs";\nimport { statfs } from "fs/promises";\n',
    ],
    [
      "b.ts",
      'import path from "node:path";\nimport * as os from "os";\nexport const p = path.posix.join("a") + path.join("b") + os.tmpDir();\n',
    ],
    ["c.ts", 'import { callbackify, inspect } from "util";\n'],
  ]);
  same(
    features(dir),
    '[["fs.unwatchFile","fs.watchFile","fs/promises.statfs"],["os.tmpDir","path.posix, sep and delimiter"],["util.callbackify"]]',
    "the features",
  );
  same(
    featureOf("nodeBuiltins", "fs", "watchFile") ?? "undefined",
    "fs.watchFile",
    "featureOf",
  );
  const r = readiness(dir);
  const a = r.find((x) => x.file === "a.ts")!;
  same(
    a.blockers.map((b) => `${b.name} ${b.count}`).join(", "),
    "fs.unwatchFile 1, fs.watchFile 1, fs/promises.statfs 1",
    "the blockers",
  );
  const all = survey(dir).builtins;
  const p =
    all !== undefined ? all.find((b) => b.module === "path") : undefined;
  const e =
    p === undefined
      ? "no path"
      : p.equivalent !== undefined
        ? p.equivalent.name
        : "no equivalent";
  assert(
    e.startsWith("std:path, for ") && e.includes("join") && e.includes(" and "),
    e,
  );
  done(dir);
});

test("generators, async generators, their methods and for await are portable", () => {
  const dir = project([
    [
      "a.ts",
      "async function* ticks(): AsyncGenerator<number> { yield 1; }\nclass Feed { async *each(): AsyncGenerator<number> { yield 1; } *all(): Generator<number> { yield 1; } static *none(): Generator<number> { yield 0; } }\nasync function main() { for await (const t of ticks()) console.log(t); }\n",
    ],
  ]);
  same(features(dir), "[[]]", "the features");
  assert(scanFiles(dir)[0]!.findings.length === 0, "a.ts has findings");
  done(dir);
});

test("for await over an array of promises is portable", () => {
  countsAre(
    [
      "async function f(urls: string[], ps: Promise<number>[]) {",
      "  for await (const x of [Promise.resolve(1)]) {}",
      "  for await (const r of urls.map((u) => fetch(u))) {}",
      "  for await (const p of ps) {}",
      "  for await (const q of ps.toSpliced(0, 1)) {}",
      "  const held = [Promise.resolve(2)];",
      "  for await (const h of held) {}",
      "  for await (const t of ticks()) {}",
      "}",
      "",
    ].join("\n"),
    [],
  );
});

test("std's random functions and hash make Math.random, crypto imports of them, and uuid and nanoid portable", () => {
  const dir = project([
    [
      "a.ts",
      'import { randomUUID, getRandomValues, hash } from "node:crypto";\nexport const id = randomUUID() + Math.random();\n',
    ],
    [
      "b.ts",
      'import { randomUUID, createHash } from "crypto";\nimport { connect } from "node:tls";\n',
    ],
    ["package.json", '{"dependencies":{"uuid":"1","nanoid":"1"}}'],
  ]);
  same(
    JSON.stringify(
      scanFiles(dir)
        .filter((f) => f.file.endsWith(".ts"))
        .map((f) => featuresOf(f)),
    ),
    '[[],["node:tls"]]',
    "the features",
  );
  list(
    described(depsOf(dir)),
    sorted([
      "nanoid: std crypto.getRandomValues, to build IDs from false",
      "uuid: std crypto.randomUUID and crypto.randomUUIDv7, for v4 and v7 false",
    ]),
    "the dependencies",
  );
  done(dir);
});

test("randomUUIDv7, from crypto or Bun, and the ulid package port to std", () => {
  const dir = project([
    [
      "a.ts",
      'import { randomUUIDv7 } from "node:crypto";\nexport const ids = [randomUUIDv7(), Bun.randomUUIDv7()];\n',
    ],
    ["package.json", '{"dependencies":{"ulid":"2"}}'],
  ]);
  same(
    JSON.stringify(
      scanFiles(dir)
        .filter((f) => f.file.endsWith(".ts"))
        .map((f) => featuresOf(f)),
    ),
    "[[]]",
    "the features",
  );
  list(
    described(depsOf(dir)),
    ["ulid: std std:ulid's ulid and decodeTime false"],
    "the dependencies",
  );
  done(dir);
});

test("AsyncLocalStorage and AsyncResource make async_hooks imports of them portable, while createHook stays non-portable", () => {
  const dir = project([
    [
      "a.ts",
      'import { AsyncLocalStorage, AsyncResource, executionAsyncId, triggerAsyncId } from "node:async_hooks";\nexport const als = new AsyncLocalStorage<string>();\nexport const res = new AsyncResource("job");\nexport const ids = [executionAsyncId(), triggerAsyncId()];\n',
    ],
    ["b.ts", 'import { createHook } from "async_hooks";\n'],
  ]);
  same(
    JSON.stringify(
      scanFiles(dir)
        .filter((f) => f.file.endsWith(".ts"))
        .map((f) => featuresOf(f)),
    ),
    '[[],["Node built-ins"]]',
    "the features",
  );
  done(dir);
});

test("cookie and cookie-parser are replaced by std's cookies", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"cookie":"1","cookie-parser":"1"}}'],
  ]);
  list(
    described(depsOf(dir)),
    sorted([
      "cookie: std req.cookies and res.cookies false",
      "cookie-parser: std req.cookies and res.cookies false",
    ]),
    "the dependencies",
  );
  done(dir);
});

test("static file packages are replaced by Router.static", () => {
  const dir = project([
    [
      "package.json",
      '{"dependencies":{"serve-static":"1","@fastify/static":"1","koa-static":"1","sirv":"1"}}',
    ],
  ]);
  list(
    described(depsOf(dir)),
    sorted([
      "@fastify/static: std Router.static false",
      "koa-static: std Router.static false",
      "serve-static: std Router.static false",
      "sirv: std Router.static false",
    ]),
    "the dependencies",
  );
  done(dir);
});

test("randomBytes gives a Buffer, so Buffer methods called on it port", () => {
  const dir = project([
    [
      "a.ts",
      'import { randomBytes } from "node:crypto";\nexport const t = randomBytes(16).toString("hex");\n',
    ],
    [
      "b.ts",
      'import crypto from "crypto";\nexport const b = crypto.randomBytes(8).readUInt32BE(0) + crypto.randomUUID().length;\n',
    ],
    ["c.ts", 'import { randomBytes, createDiffieHellman } from "crypto";\n'],
  ]);
  same(features(dir), '[[],[],["Node built-ins"]]', "the features");
  const all = survey(dir).builtins;
  same(
    all !== undefined ? all.map((b) => b.module).join(", ") : "none",
    "crypto",
    "the built-ins",
  );
  done(dir);
});

test("node:assert ports for its default export, ok and its comparisons, and its other names wait on nothing planned", () => {
  const dir = project([
    [
      "a.ts",
      'import assert from "node:assert";\nassert(1 < 2);\nassert.ok(true, "fine");\n',
    ],
    ["b.ts", 'import { ok } from "assert";\nok(1 < 2);\n'],
    [
      "c.ts",
      'import { ok, strictEqual } from "node:assert";\nok(true);\nstrictEqual(1, 1);\n',
    ],
    [
      "d.ts",
      'import assert from "assert";\nassert.deepStrictEqual([1], [1]);\n',
    ],
    [
      "e.ts",
      'import { notStrictEqual } from "node:assert";\nnotStrictEqual(1, 2);\n',
    ],
  ]);
  same(features(dir), '[[],[],[],[],["Node built-ins"]]', "the features");
  const all = survey(dir).builtins;
  same(
    all !== undefined
      ? all
          .map(
            (x) =>
              `${x.module} ${x.equivalent !== undefined ? x.equivalent.name : "undefined"}`,
          )
          .join(", ")
      : "none",
    "assert std:assert, for the default export, ok, equal, notEqual, strictEqual, deepStrictEqual, throws, doesNotThrow, rejects, doesNotReject, match, doesNotMatch and fail",
    "the built-ins",
  );
  done(dir);
});

test("crypto names std lacks still wait when randomBytes beside them ports", () => {
  const a = project([
    [
      "a.ts",
      'import { randomBytes, createDiffieHellman } from "node:crypto";\nconsole.log(randomBytes(4), createDiffieHellman);\n',
    ],
  ]);
  const b = project([
    [
      "b.ts",
      'import { randomBytes, randomInt, timingSafeEqual } from "crypto";\nconsole.log(randomBytes(4), randomInt(3), timingSafeEqual);\n',
    ],
  ]);
  const c = project([
    [
      "c.ts",
      'import crypto from "crypto";\nconsole.log(crypto.randomBytes(4), crypto.createDiffieHellman, crypto.randomUUID());\n',
    ],
  ]);
  for (const dir of [a, c]) {
    same(features(dir), '[["Node built-ins"]]', `${dir}'s features`);
    list(
      ranked([dir]).curve.steps.map(
        (s) => `${s.gained.files} ${s.portable.share}`,
      ),
      ["1 100"],
      `${dir}'s steps`,
    );
  }
  same(features(b), "[[]]", "randomInt and timingSafeEqual port");
  done(a);
  done(b);
  done(c);
});

test("a spread argument is a guided rewrite unless it spreads a name the file types as a tuple or into a built-in that takes one", () => {
  countsAre(
    [
      "function f(a: number, b: string) {}",
      "function g(t: readonly [number, string], xs: number[]) {",
      "  f(...t);",
      '  const u: [number, string] = [1, "a"];',
      "  f(...u);",
      "  f(...xs);",
      "  Math.max(...xs);",
      "  xs.push(...xs);",
      "  console.log(...xs);",
      "}",
      "",
    ].join("\n"),
    ["spread: 1"],
  );
});

test("the app-directory packages port to std:cli's appDirs", () => {
  const dir = project([
    ["package.json", '{"dependencies":{"env-paths":"3","xdg-basedir":"5"}}'],
  ]);
  list(
    described(depsOf(dir)),
    sorted([
      "env-paths: std std:cli's appDirs false",
      "xdg-basedir: std std:cli's appDirs false",
    ]),
    "the dependencies",
  );
  done(dir);
});

test("--files lists the files waiting on nothing first, then by fewest blockers", () => {
  const dir = project([
    ["d.ts", 'import vm from "vm";\ndeclare global {}\n'],
    ["c.ts", 'import vm from "vm";\n'],
    ["b.ts", "export function f(x: any): void {}\n"],
    ["a.ts", "var a = 1;\n"],
  ]);
  const text = formatReadiness(readiness(dir));
  same(
    text,
    [
      "fishc survey --files: 4 files, 2 waiting on nothing in Fish",
      "",
      "ready to port, fewest rewrites first",
      "  a.ts  (1 line, 0 rewrites)",
      "  b.ts  (1 line, 1 rewrite)",
      "",
      "waiting on Fish, fewest blockers first",
      "  c.ts  (1 line, 0 rewrites): node:vm (1)",
      "  d.ts  (2 lines, 1 rewrite): Namespaces (1), node:vm (1)",
    ].join("\n"),
    "the text",
  );
  same(cli(["survey", dir, "--files"]).out, `${text}\n`, "the command");
  const json = cli(["survey", dir, "--files", "--json"]);
  try {
    const parsed = JSON.parse<{
      files: { file: string; blockers: { name: string; count: usize }[] }[];
    }>(json.out);
    same(
      parsed.files.map((f) => `${f.file} ${f.blockers.length}`).join(", "),
      "a.ts 0, b.ts 0, c.ts 1, d.ts 2",
      "the JSON",
    );
  } catch (e) {
    assert(
      false,
      `the JSON doesn't parse: ${e.message}\n${json.out}${json.err}`,
    );
  }
  const clash = cli(["survey", dir, "--files", "--rank"]);
  assert(
    clash.code === 2 && clash.err.includes("leave out --rank and --compare"),
    clash.err,
  );
  const md = cli(["survey", dir, "--files", "--format", "md"]);
  assert(
    md.code === 2 && md.err.includes("--files prints as text or json"),
    md.err,
  );
  done(dir);
});

test("--profile ranks the sampled files by time per line, ready ones first", () => {
  const dir = project([
    ["a.ts", "export const a = 1;\nexport const b = 2;\n"],
    ["b.ts", "export const c = 3;\n"],
    ["c.ts", 'import vm from "vm";\n'],
    ["d.ts", "export const d = 4;\n"],
  ]);
  let real = dir;
  try {
    real = realpathSync(dir);
  } catch (_e) {}
  // Root, a file:// URL, a plain path, a blocked file and a dependency, sampled 4, 4, 4, 8 and 0 times.
  const nodes = [
    `{"id":1,"callFrame":{"functionName":"(root)","url":""},"children":[2,3,4,5]}`,
    `{"id":2,"callFrame":{"functionName":"f","url":"file://${real}/a.ts"}}`,
    `{"id":3,"callFrame":{"functionName":"g","url":"${real}/b.ts"}}`,
    `{"id":4,"callFrame":{"functionName":"h","url":"file://${real}/c.ts"}}`,
    `{"id":5,"callFrame":{"functionName":"k","url":"file://${real}/node_modules/x/index.js"}}`,
  ];
  const samples = [1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4];
  const profile = `{"nodes":[${nodes.join(",")}],"startTime":1000,"endTime":21000,"samples":[${samples.join(",")}],"timeDeltas":[]}`;
  const path = join(dir, "cpu.cpuprofile");
  try {
    writeFileSync(path, profile);
  } catch (e) {
    assert(false, `can't write the profile: ${e.message}`);
  }
  let text = "";
  try {
    text = formatProfile(profileRanking(dir, profile));
  } catch (e) {
    assert(false, `the profile isn't ranked: ${e.message}`);
  }
  same(
    text,
    [
      "fishc survey --profile: 20 samples over 20 ms, 80.0% in 3 files of the project, 20.0% elsewhere",
      "1 file took no sampled time",
      "",
      "ready to port, most time per line first",
      "  b.ts  20.0% (4 ms), 1 line, 0 rewrites",
      "  a.ts  20.0% (4 ms), 2 lines, 0 rewrites",
      "",
      "waiting on Fish, most time per line first",
      "  c.ts  40.0% (8 ms), 1 line, 0 rewrites: node:vm (1)",
    ].join("\n"),
    "the text",
  );
  same(cli(["survey", dir, "--profile", path]).out, `${text}\n`, "the command");
  const json = cli(["survey", "--profile", path, dir, "--json"]);
  try {
    const parsed = JSON.parse<{
      samples: usize;
      files: { file: string; samples: usize }[];
    }>(json.out);
    same(
      `${parsed.samples}: ${parsed.files.map((f) => `${f.file} ${f.samples}`).join(", ")}`,
      "20: b.ts 4, a.ts 4, c.ts 8",
      "the JSON",
    );
  } catch (e) {
    assert(
      false,
      `the JSON doesn't parse: ${e.message}\n${json.out}${json.err}`,
    );
  }
  const clash = cli(["survey", dir, "--profile", path, "--files"]);
  assert(
    clash.code === 2 &&
      clash.err.includes("leave out --rank, --compare and --files"),
    clash.err,
  );
  const md = cli(["survey", dir, "--profile", path, "--format", "md"]);
  assert(
    md.code === 2 && md.err.includes("--profile prints as text or json"),
    md.err,
  );
  const none = cli(["survey", dir, "--profile"]);
  assert(none.code === 2 && none.err.includes("give its file"), none.err);
  try {
    writeFileSync(path, "[1, 2]");
  } catch (_e) {}
  const bad = cli(["survey", dir, "--profile", path]);
  assert(bad.code === 2 && bad.err.includes("isn't a V8 CPU profile"), bad.err);
  done(dir);
});

test("require calls and the Buffer and process globals count as built-in uses, with what of each is used", () => {
  const dir = project([
    [
      "a.ts",
      'const fs = require("fs");\nexport const t = fs.readFileSync("x", "utf8");\n',
    ],
    [
      "b.ts",
      'const { spawn } = require("child_process");\nexport const p = process.argv.length + process.umask();\nexport const b = Buffer.from("a").length + Buffer.poolSize;\n',
    ],
    ["c.ts", 'import { readFileSync, watchFile } from "node:fs";\n'],
  ]);
  const r = survey(dir);
  const all: Ref<Builtin[] | undefined> = r.builtins;
  list(
    all !== undefined
      ? all.map(
          (b) =>
            `${b.module} ${b.files}/${b.used}: ${b.functions.map((f) => `${f.name} ${f.files}${f.fish ? "" : " (not in Fish)"}`).join(", ")}`,
        )
      : [],
    [
      "fs 2/2: readFileSync 2, watchFile 1 (not in Fish)",
      "buffer 1/1: from 1, poolSize 1 (not in Fish)",
      "child_process 1/1: spawn 1",
      "process 0/1: argv 1, umask 1 (not in Fish)",
    ],
    "the built-ins",
  );
  const text = formatReport(r);
  assert(
    text.includes(
      "                         readFileSync 2, watchFile 1 (not in Fish)",
    ),
    text,
  );
  assert(
    /  process\s+1 file   in std: std:process, .*, none waiting/.test(text),
    text,
  );
  done(dir);
});

test("--fail-on-worse exits 1 when the grade, the score or a rejected construct gets worse", () => {
  const dir = project([["a.ts", "export const a = 1;\n"]]);
  const base = join(dir, "base.json");
  try {
    writeFileSync(base, JSON.stringify(survey(dir)));
  } catch (e) {
    assert(false, e.message);
  }
  const same0 = cli(["survey", dir, "--compare", base, "--fail-on-worse"]);
  assert(same0.code === 0 && same0.err === "", `${same0.code}: ${same0.err}`);
  try {
    writeFileSync(
      join(dir, "a.ts"),
      'export const a = 1;\nexport const b = eval("2");\n',
    );
  } catch (e) {
    assert(false, e.message);
  }
  try {
    const why = worse(compare(readReport(read(base)), survey(dir)));
    assert(
      why.some((w) => w.startsWith("the score rose from 0 to ")),
      why.join("\n"),
    );
    assert(
      why.some(
        (w) => w.startsWith("eval and new Function") && w.endsWith(": 0 -> 1"),
      ),
      why.join("\n"),
    );
  } catch (e) {
    assert(false, e.message);
  }
  const gated = cli(["survey", dir, "--compare", base, "--fail-on-worse"]);
  assert(
    gated.code === 1 &&
      gated.err.includes(
        "fishc survey: worse than the baseline: the score rose",
      ),
    `${gated.code}: ${gated.err}`,
  );
  assert(gated.out.includes("grade "), gated.out);
  const alone = cli(["survey", dir, "--fail-on-worse"]);
  assert(
    alone.code === 2 && alone.err.includes("give the baseline with --compare"),
    alone.err,
  );
  done(dir);
});

test("a Markdown comparison lists the newly blocked lines, with where the head has them", () => {
  const dir = project([["a.ts", "export const a = 1;\n"]]);
  const base = join(dir, "base.json");
  try {
    writeFileSync(base, JSON.stringify(survey(dir)));
  } catch (e) {
    assert(false, e.message);
  }
  const unchanged = cli(["survey", dir, "--compare", base, "--format", "md"]);
  assert(
    unchanged.code === 0 && !unchanged.out.includes("Newly blocked"),
    unchanged.out,
  );
  try {
    writeFileSync(
      join(dir, "a.ts"),
      'export const a = 1;\nexport const b = eval("2");\nexport const c = eval("3");\n',
    );
  } catch (e) {
    assert(false, e.message);
  }
  const md = cli(["survey", dir, "--compare", base, "--format", "md"]).out;
  assert(md.includes("#### Newly blocked lines (2)"), md);
  assert(md.includes("| more | construct | found at, e.g. |"), md);
  assert(
    md.includes("| +2 | eval and new Function") && md.includes("`a.ts:2:"),
    md,
  );
  done(dir);
});

// The survey-fish action's script, run as a pull request's step would be, with no pull request
// to comment on, so the report goes only to the job summary.
test("the survey-fish action compares the head with the base commit in the job summary", () => {
  const dir = project([["repo/app/a.ts", "export const a = 1;\n"]]);
  const repo = join(dir, "repo");
  const git = "git -c user.name=t -c user.email=t@t";
  const step = (path: string, gate: string): string =>
    `FISHC='${fishcPath()}' INPUT_PATH=${path} INPUT_BASE=$(git rev-parse HEAD~1) INPUT_FAIL_ON_WORSE=${gate} RUNNER_TEMP='${dir}' GITHUB_STEP_SUMMARY='${dir}/summary' GITHUB_OUTPUT='${dir}/output' node '${join(root(), "survey-fish", "dist", "index.js")}'`;
  const setup = `git init -q && ${git} add -A && ${git} commit -qm base && printf 'export const a = 1;\\nexport const b = eval("2");\\n' > app/a.ts && ${git} commit -qam head`;
  const shown = spawnSync("sh", ["-c", `${setup} && ${step("app", "false")}`], {
    cwd: repo,
  });
  assert(shown.status === 0, text(shown.stderr));
  const summary = read(join(dir, "summary"));
  assert(
    summary.startsWith(
      "<!-- fishc-survey app -->\n### fishc survey: grade A -> ",
    ),
    summary,
  );
  assert(
    summary.includes("**Worse than the base branch:**") &&
      summary.includes("- the score rose from 0 to "),
    summary,
  );
  assert(
    read(join(dir, "output")).includes("worse=true\n"),
    read(join(dir, "output")),
  );
  const gated = spawnSync("sh", ["-c", step("app", "true")], { cwd: repo });
  assert(
    gated.status === 1 &&
      text(gated.stderr).includes("worse than the base branch"),
    text(gated.stderr),
  );
  const fresh = spawnSync(
    "sh",
    ["-c", `mkdir new && cp app/a.ts new/ && ${step("new", "true")}`],
    { cwd: repo },
  );
  assert(fresh.status === 0, text(fresh.stderr));
  assert(
    read(join(dir, "summary")).includes(
      "The base commit has no project at `new`",
    ),
    read(join(dir, "summary")),
  );
  const worktrees = spawnSync("git", ["worktree", "list"], { cwd: repo });
  same(
    text(worktrees.stdout).trim().split("\n").length.toString(),
    "1",
    "the worktrees left",
  );
  done(dir);
});

test("cluster, util.promisify, v8.serialize and module.createRequire are guided rewrites, not built-ins waiting", () => {
  countsAre(
    'import cluster from "node:cluster";\nif (cluster.isPrimary) cluster.fork();\n',
    ["cluster: 1"],
  );
  countsAre('const cluster = require("cluster");\n', ["cluster: 1"]);
  countsAre(
    'import { promisify } from "util";\nexport const f = promisify(g);\n',
    ["promisify: 1"],
  );
  countsAre(
    'import util from "node:util";\nexport const f = util.promisify(g);\nexport const s = util.format("%s", "x");\n',
    ["promisify: 1"],
  );
  countsAre('import { promisify, callbackify } from "util";\n', [
    "nodeBuiltins: 1",
    "promisify: 1",
  ]);
  countsAre(
    'import { serialize, deserialize } from "v8";\nexport const c = deserialize(serialize(x));\n',
    ["v8Serialize: 2"],
  );
  countsAre('import { serialize, getHeapStatistics } from "node:v8";\n', [
    "nodeBuiltins: 1",
    "v8Serialize: 1",
  ]);
  countsAre(
    'import { createRequire } from "node:module";\nconst require = createRequire(import.meta.url);\n',
    ["createRequire: 1"],
  );
  const dir = project([
    ["a.ts", 'import cluster from "node:cluster";\ncluster.fork();\n'],
    [
      "b.ts",
      'import { promisify } from "node:util";\nexport const f = promisify(g);\n',
    ],
    [
      "c.ts",
      'import { serialize } from "v8";\nexport const b = serialize(1);\n',
    ],
    [
      "d.ts",
      'import { createRequire } from "module";\nexport const r = createRequire("/x");\n',
    ],
  ]);
  same(features(dir), "[[],[],[],[]]", "the features");
  const all = survey(dir).builtins;
  let rows: string[] = [];
  if (all !== undefined)
    for (const b of all)
      rows.push(
        `${b.module} ${b.files} ${b.equivalent !== undefined && b.equivalent.rewrite ? "rewrite" : "other"}`,
      );
  list(
    sorted(
      rows.filter(
        (r) =>
          !r.startsWith("util ") &&
          !r.startsWith("v8 ") &&
          !r.startsWith("module "),
      ),
    ),
    [
      "cluster 0 rewrite",
      "module.createRequire 0 rewrite",
      "util.promisify 0 rewrite",
      "v8.serialize 0 rewrite",
    ],
    "the built-ins",
  );
  const text = formatReport(survey(dir));
  assert(
    text.includes("rewrite: one process, as the runtime uses every core"),
    text,
  );
  done(dir);
});

// A project whose functions compile, are refused, are refused through a callee, and need another file.
function trialProject(): string {
  return project([
    [
      "a.ts",
      'import { helper } from "./b";\n\nexport function add(a: number, b: number): number {\n  return a + b;\n}\n\nfunction truthy(n: number): number {\n  if (n) return 1;\n  return 0;\n}\n\nfunction caller(n: number): number {\n  return truthy(n) + 1;\n}\n\nexport function usesHelper(): number {\n  return helper();\n}\n',
    ],
    ["b.ts", "export function helper(): number {\n  return 1;\n}\n"],
  ]);
}

function triedAs(t: Ref<Trial>, name: string): Tried {
  for (const f of t.tried) if (f.name === name) return f.clone();
  assert(false, `no function ${name} in ${JSON.stringify(t)}`);
  return { file: "", name: "", line: 0, lines: 0, result: "" };
}

test("a refusal leaves out the names it quotes, but keeps a name Fish can't find", () => {
  same(
    refusalOf("E0301", "expected 'boolean', found 'f64'"),
    "E0301 expected '_', found '_'",
    "quoted names",
  );
  same(
    refusalOf("E0401", "cannot find name 'require'; did you mean 'request'?"),
    "E0401 cannot find 'require'",
    "a missing name",
  );
  same(
    refusalOf("E0401", "unknown function 'eval'"),
    "E0401 cannot find 'eval'",
    "a missing function",
  );
});

test("fishc survey --try checks each function alone, through what it calls, leaving other files untried", () => {
  const dir = trialProject();
  const t = trial(dir);
  same(
    `${t.files} ${t.unparsed} ${t.functions}`,
    "2 0 5",
    "files, unparsed and functions",
  );
  same(triedAs(t, "add").result, "compiles", "add");
  same(triedAs(t, "helper").result, "compiles", "helper, in a file of its own");
  const truthy = triedAs(t, "truthy");
  same(truthy.result, "refused", "truthy");
  const caller = triedAs(t, "caller");
  same(caller.result, "refused", "caller");
  same(
    JSON.stringify(caller.refusal),
    JSON.stringify(truthy.refusal),
    "caller waits on truthy's refusal",
  );
  same(JSON.stringify(caller.through), '"truthy"', "through truthy");
  const uses = triedAs(t, "usesHelper");
  same(
    `${uses.result}: ${uses.refusal ?? ""}`,
    "untried: imports another file of the project",
    "usesHelper",
  );
  same(`${t.compiled} ${t.refused} ${t.untried}`, "2 2 1", "the counts");
  same(
    `${t.refusals.length} ${t.refusals[0]!.functions}`,
    "1 2",
    "one refusal blocks both",
  );
  const text = formatTrial(t);
  assert(
    text.startsWith(
      "fishc survey --try: 2 of 4 functions and classes tried compile (50%); 2 refused, 1 untried",
    ),
    text,
  );
  assert(
    text.includes("blocks 2 functions") &&
      text.includes("imports another file of the project: 1 function"),
    text,
  );
  const cliText = cli(["survey", dir, "--try"]);
  same(cliText.out.trimEnd(), text, "the CLI's text");
  const json = cli(["survey", dir, "--try", "--json"]).out;
  try {
    same(
      JSON.stringify(JSON.parse<Trial>(json)),
      JSON.stringify(t),
      "the JSON",
    );
  } catch (e) {
    assert(false, `the JSON doesn't parse as a trial: ${e.message}\n${json}`);
  }
  const mixed = cli(["survey", dir, "--try", "--files"]);
  assert(
    mixed.code === 2 && mixed.err.includes("--try prints as text or json"),
    mixed.err,
  );
  done(dir);
});

test("fishc survey --rank --try ranks the refusals by the functions they free", () => {
  const dir = trialProject();
  const r = ranked2([dir]);
  same(
    `${r.repos[0]!.files} ${r.repos[0]!.lines}`,
    "2 13",
    "the files read and the lines of the functions tried",
  );
  same(
    `${r.curve.steps.length} ${r.curve.steps[0]!.gained.files}`,
    "1 2",
    "one refusal freeing two functions",
  );
  assert(r.curve.start.share === 46.1, `${r.curve.start.share}`);
  const text = cli(["survey", "--rank", dir, "--try"]).out;
  assert(text.includes("  1. E"), text);
  done(dir);
});

function ranked2(dirs: Ref<string[]>): Ranking {
  try {
    return rank(dirs, undefined, undefined, [], true);
  } catch (e) {
    assert(false, `rank throws ${e.message}`);
    return {
      repos: [],
      curve: { start: { files: 0, lines: 0, share: 0 }, steps: [], unread: [] },
    };
  }
}

test("fishc survey --ownership suggests each parameter's mode from writes, mutating calls and stores", () => {
  const dir = project([
    [
      "a.ts",
      "export class Store {\n  items: Item[] = [];\n  count = 0;\n  constructor(private readonly name: string, private log: Log) {}\n  add(item: Item): void {\n    this.items.push(item);\n    this.count++;\n  }\n  size(): number {\n    return this.items.length;\n  }\n}\n\nexport function rename(user: User, name: string): void {\n  user.name = name;\n}\n\nexport function total(order: Order): number {\n  let sum = 0;\n  for (const line of order.lines) sum += line.price;\n  return sum;\n}\n\nexport function index(users: User[], byId: Map<string, User>, extra: User): void {\n  for (const u of users) byId.set(u.id, u);\n  users.push(extra);\n  const pair = { first: extra, second: extra };\n}\n",
    ],
  ]);
  const s = sketch(dir);
  const text = formatSketch(s);
  list(
    text.split("\n"),
    [
      "fishc survey --ownership: 6 functions; 7 parameters: 1 Ref, 3 Mut, 3 owned; 1 value stored twice",
      "suggested from each body's writes, mutating calls and stores, apart from the grade; the checker decides",
      "",
      "a.ts:4 Store.constructor",
      "    log: owned - kept as a field",
      "",
      "a.ts:5 Store.add",
      "    this: Mut<this> - line 6 changes it in place",
      "    item: owned - line 6 stores it",
      "",
      "a.ts:14 rename",
      "    user: Mut - line 15 writes through it",
      "",
      "a.ts:18 total",
      "    order: Ref - only read",
      "",
      "a.ts:24 index",
      "    users: Mut - line 26 changes it in place",
      "    byId: Mut - line 25 changes it in place",
      "    extra: owned - line 26 stores it",
      "    extra stored twice - line 27; one place needs a clone or a shared value",
    ],
    "the sketch",
  );
  same(
    cli(["survey", dir, "--ownership"]).out.trimEnd(),
    text,
    "the CLI's text",
  );
  const json = cli(["survey", dir, "--ownership", "--json"]).out;
  try {
    same(
      JSON.stringify(JSON.parse<Sketch>(json)),
      JSON.stringify(s),
      "the JSON",
    );
  } catch (e) {
    assert(false, `the JSON doesn't parse as a sketch: ${e.message}\n${json}`);
  }
  const graded = cli(["survey", dir]).out;
  assert(!graded.includes("Mut"), graded);
  const mixed = cli(["survey", dir, "--ownership", "--try"]);
  assert(
    mixed.code === 2 &&
      mixed.err.includes("--ownership sketches one project alone"),
    mixed.err,
  );
  done(dir);
});

test("route registrations on Hono, Express and Fastify apps are counted", () => {
  countsAre(
    `import { Hono } from "hono";\nexport function make() {\n  const app = new Hono();\n  app.get("/", (c) => c.text("hi"));\n  app.post("/u", async (c) => c.json({}));\n  return app;\n}\n`,
    ["routes: 2"],
  );
  countsAre(
    `import express from "express";\nfunction make() {\n  const r = express.Router();\n  r.delete("/x", (req, res) => res.end());\n  r.use(log);\n  return r;\n}\n`,
    ["routes: 1"],
  );
  countsAre(
    `import Fastify from "fastify";\nfunction make() {\n  const f = Fastify({ logger: true });\n  f.get("/", async () => ({ ok: true }));\n}\n`,
    ["routes: 1"],
  );
  countsAre(`function make(app: App) {\n  app.get("/", h);\n}\n`, []);
});

test("each file is sorted by role, and the grade and the ranking leave out what a port doesn't target", () => {
  const dir = project([
    ["package.json", `{"dependencies":{"express":"^4.0.0","react":"^18.0.0"}}`],
    ["src/app.ts", "export function main(): void {\n  console.log(1);\n}\n"],
    ["src/view.tsx", "export const v = 1;\n"],
    ["src/app.test.ts", "var t = 1;\n"],
    ["scripts/seed.ts", "var s = 1;\n"],
    ["vite.config.ts", "export const c = 1;\n"],
    ["client/main.ts", "var a = 1;\nvar b = 2;\n"],
    ["web/package.json", `{"dependencies":{"vue":"^3.0.0"}}`],
    ["web/src/page.ts", "var p = 1;\n"],
  ]);
  list(
    scanFiles(dir).map((f) => `${f.file} ${f.role}: ${f.rule}`),
    [
      "client/main.ts frontend: the folder 'client/'",
      "scripts/seed.ts scripts: the folder 'scripts/'",
      "src/app.test.ts tests: the name 'app.test.ts'",
      "src/app.ts backend: package.json depends on 'express'",
      "src/view.tsx frontend: a .tsx file in a package depending on 'react'",
      "vite.config.ts scripts: the name 'vite.config.ts', a tool's configuration",
      "web/src/page.ts frontend: web/package.json depends on 'vue'",
    ],
    "the roles",
  );
  const r = survey(dir);
  same(`${r.version} ${r.files}`, "3 4", "the version and the files graded");
  same(
    `${r.roles.backend.files} ${r.roles.frontend.files} ${r.roles.tests.files} ${r.roles.scripts.files}`,
    "1 3 1 2",
    "the files by role",
  );
  list(
    r.apart.map((a) => `${a.role} ${a.files.join(",")} ${a.lines}: ${a.rule}`),
    [
      "frontend client/main.ts 2: the folder 'client/'",
      "frontend src/view.tsx 1: a .tsx file in a package depending on 'react'",
      "frontend web/src/page.ts 1: web/package.json depends on 'vue'",
    ],
    "the files apart",
  );
  const text = formatReport(r);
  assert(
    text.includes(
      "  roles:    backend 1 file, frontend 3 files, tests 1 file, scripts 2 files",
    ),
    text,
  );
  assert(
    text.includes(
      "not graded, since a port doesn't target them\n  frontend     1 file (2 lines)  the folder 'client/'\n         e.g. client/main.ts",
    ),
    text,
  );
  assert(
    formatReportMarkdown(r).includes(
      "#### Not graded, since a port doesn't target them",
    ),
    formatReportMarkdown(r),
  );
  assert(
    !readiness(dir).some((f) => f.file.startsWith("client/")),
    "--files lists a frontend file",
  );
  try {
    const ranked = rank([dir]);
    same(
      `${ranked.repos[0]!.files} ${ranked.repos[0]!.apart.files} ${ranked.repos[0]!.apart.lines}`,
      "4 3 4",
      "the ranking's files and those apart",
    );
  } catch (e) {
    assert(false, e.message);
  }
  done(dir);
  const browser = project([
    ["tsconfig.json", `{ "compilerOptions": { "lib": ["ES2022", "DOM"] } }`],
    ["a.ts", "var a = 1;\n"],
  ]);
  same(
    scanFiles(browser)[0]!.rule,
    "tsconfig.json gives lib 'dom'",
    "a browser tsconfig",
  );
  same(`${survey(browser).files}`, "0", "the files graded");
  done(browser);
  const node = project([
    ["tsconfig.json", `{ "compilerOptions": { "lib": ["ES2022"] } }`],
    ["a.ts", "var a = 1;\n"],
  ]);
  same(
    `${scanFiles(node)[0]!.role}: ${scanFiles(node)[0]!.rule}`,
    "backend: tsconfig.json gives a lib without 'dom'",
    "a Node tsconfig",
  );
  done(node);
});

test("events and eventemitter3 port to std:events", () => {
  const dir = project([
    ["a.ts", 'import { EventEmitter } from "node:events";\n'],
    ["b.ts", 'import EventEmitter from "events";\n'],
    ["package.json", '{"dependencies":{"eventemitter3":"5"}}'],
  ]);
  same(features(dir), "[[],[]]", "events waits on nothing");
  list(
    builtinsOf(survey(dir)),
    [
      "events 0 std:events, for EventEmitter with on, once, emit, emitAsync, listenerCount and removeAllListeners false",
    ],
    "events builtin",
  );
  list(
    described(depsOf(dir)),
    [
      "eventemitter3: std std:events's EventEmitter, with on, once, emit, emitAsync, listenerCount and removeAllListeners false",
    ],
    "eventemitter3 dependency",
  );
  done(dir);
});
