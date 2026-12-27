// `--target js`: the module and `.d.ts` a build writes, the forms it refuses, and, with
// FISH_TEST_NODE=1 and node, what the module does under Node: its output, a panic's lines and its
// exit code. Without them the runs are skipped.
import { spawnSync, which } from "std:child_process";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { heldAs, jsName, memberOf, memberText } from "../../src/jsgen.fsh";
import { fishc, removed, same, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function contents(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return "";
  }
}

// `source` built as `main.fsh` in a fresh directory with `--target js` and `flags`, giving the directory.
function builtJs(source: string, flags: string[]): string {
  const dir = scratch("fish-js-");
  write(join(dir, "main.fsh"), source);
  const run = fishc(dir, ["build", "main.fsh", "--target", "js", ...flags]);
  same(run.err, "", "the js build's stderr");
  assert(run.code === 0, `the js build exited with ${run.code}`);
  return dir;
}

function nodeReady(): boolean {
  return process.env.FISH_TEST_NODE === "1" && which("node") !== null;
}

type NodeRun = { code: i64; out: string; err: string };

function node(dir: string, file: string): NodeRun {
  const run = spawnSync("node", [file], { cwd: dir });
  return {
    code: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

const PROGRAM = `class Counter {
  n: i64 = 0;
  bump(this: Mut<this>): void {
    this.n += 1;
  }
}

function add<T>(a: T, b: T, f: (x: T, y: T) => T): T {
  return f(a, b);
}

function main() {
  let c = new Counter();
  c.bump();
  c.bump();
  const big: u64 = 18446744073709551615;
  const xs = [1, 2, 3];
  console.log(add(2, 3, (x: i64, y: i64) => x + y), c.n);
  console.log(big, 7 / 2, -7 % 3, 1.5 * 2);
  console.log(xs.map((x) => x * 2).join(","), \`\${xs.length} items\`);
}
`;

test("an integer type is held as a number or a BigInt", () => {
  same(heldAs("i64"), "number", "i64");
  same(heldAs("usize"), "number", "usize");
  same(heldAs("u32"), "number", "u32");
  same(heldAs("u64"), "big", "u64");
  same(heldAs("i128"), "big", "i128");
  same(heldAs("bigint"), "big", "bigint");
});

test("names and members as the module writes them", () => {
  same(jsName("count", "$v1"), "count", "an identifier");
  same(jsName("[a, b]", "$v1"), "$v1", "a pattern's made-up name");
  same(jsName("$fshTaken", "$v2"), "$v2", "a name the helpers keep");
  same(memberText("x", false), ".x", "a field");
  same(
    memberText("#secret@Sub", false),
    ".#secret",
    "a subclass's copy of a private name",
  );
  same(memberText("0", true), '?.["0"]', "a tuple's field, optionally");
  const m = memberOf("Shape.static get unit");
  assert(
    m !== undefined && m!.name === "unit" && m!.static && m!.accessor === "get",
    "a static getter",
  );
  const it = memberOf("List.[Symbol.iterator]");
  assert(
    it !== undefined &&
      it!.name === "[Symbol.iterator]" &&
      !it!.static &&
      it!.accessor === undefined,
    "a computed method name",
  );
  assert(memberOf("main") === undefined, "a function's name is no member");
});

test("a js build writes a module that runs main, with its integers checked", () => {
  const dir = builtJs(PROGRAM, []);
  assert(existsSync(join(dir, "main.d.ts")), "the .d.ts is written");
  const js = contents(join(dir, "main.js"));
  assert(
    js.startsWith("const $fsh = (() => {"),
    "the module starts with its helpers",
  );
  assert(js.includes("class Counter {"), "the class");
  assert(js.includes("function main() {"), "main");
  assert(js.includes('$fsh.ar("+", '), "checked addition");
  assert(js.includes("18446744073709551615n"), "a u64 as a BigInt");
  assert(js.endsWith("$fsh.main(main);\n"), "main runs last");
  same(
    contents(join(dir, "main.d.ts")),
    "export {};\n",
    "a program exporting nothing",
  );
  removed(dir);
});

test("a js library exports its functions, typed in its .d.ts", () => {
  const dir = scratch("fish-js-lib-");
  write(
    join(dir, "lib.fsh"),
    `export function scale(x: f64, by: i64): f64 {
  return x * (by as f64);
}

export function half(n: u64): u64 {
  return n / 2;
}
`,
  );
  const run = fishc(dir, ["build", "lib.fsh", "--target", "js", "--lib"]);
  same(run.err, "", "the library build's stderr");
  const js = contents(join(dir, "lib.js"));
  assert(js.includes("export { "), "an export list");
  assert(!js.includes("$fsh.main("), "a library runs nothing");
  const dts = contents(join(dir, "lib.d.ts"));
  assert(
    dts.includes(
      "export declare function scale(x: number, by: number): number;",
    ),
    `scale's declaration in:\n${dts}`,
  );
  assert(
    dts.includes("export declare function half(n: bigint): bigint;"),
    `half's declaration in:\n${dts}`,
  );
  if (nodeReady()) {
    write(join(dir, "package.json"), '{ "type": "module" }\n');
    write(
      join(dir, "use.js"),
      'import { scale, half } from "./lib.js";\nconsole.log(scale(1.5, 2), half(9n));\n',
    );
    const ran = node(dir, "use.js");
    same(ran.out, "3 4n\n", `node's output, with stderr ${ran.err}`);
  }
  removed(dir);
});

test("a form the js target can't compile is refused at its span", () => {
  const dir = scratch("fish-js-refused-");
  write(
    join(dir, "main.fsh"),
    `function main() {
  const n: i64 = 2;
  const s = match (n) {
    case 1 => "one",
    case _ => "many",
  };
  console.log(s);
}
`,
  );
  const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  assert(run.code === 1, `exited with ${run.code}`);
  assert(
    run.err.includes(
      "main.fsh:3:13: error[E0803]: 'match' expressions are not supported on the js target yet",
    ),
    `stderr:\n${run.err}`,
  );
  assert(!existsSync(join(dir, "main.js")), "nothing is written");
  const flags = fishc(dir, [
    "build",
    "main.fsh",
    "--target",
    "js",
    "--emit-llvm",
  ]);
  assert(
    flags.code === 2 && flags.err.includes("a js build is a JavaScript module"),
    `--emit-llvm: ${flags.err}`,
  );
  removed(dir);
});

test("a js module prints as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(PROGRAM, []);
  const ran = node(dir, "main.js");
  same(ran.err, "", "node's stderr");
  same(
    ran.out,
    "5 2\n18446744073709551615 3 -1 3\n2,4,6 3 items\n",
    "node's output",
  );
  removed(dir);
});

test("an assignment's calls run once under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `class W {
  xs: string[] = ["a", "b"];
  ns: i64[] = [1, 2];
  all(this: Mut<this>): Mut<string[]> {
    console.log("all");
    return this.xs;
  }
  nums(this: Mut<this>): Mut<i64[]> {
    console.log("nums");
    return this.ns;
  }
}

function at(i: usize): usize {
  console.log("at", i);
  return i;
}

function main() {
  let w = new W();
  w.all()[at(1)] += "c";
  w.xs[at(0)] = "d";
  w.nums()[at(1)] += 3;
  w.nums()[at(0)]++;
  console.log(w.xs.join(","), w.ns.join(","));
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(ran.err, "", "node's stderr");
  same(
    ran.out,
    "all\nat 1\nat 0\nnums\nat 1\nnums\nat 0\nd,bc 2,5\n",
    "node's output",
  );
  removed(dir);
});

test("an element's change hides no name of the program's under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `function main() {
  let $o = ["q"];
  let $k: usize = 0;
  let $old: i64 = 5;
  let xs = ["a", "b"];
  let ns: i64[] = [1, 2];
  let fs: number[] = [1.5];
  xs[1] += $o[0];
  xs[$k] += $o[$k];
  ns[1] += $old;
  $old++;
  console.log(xs.join(","), ns.join(","), $old);
  console.log(fs[0]++, --fs[0], fs[0]);
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(ran.err, "", "node's stderr");
  same(ran.out, "aq,bq 1,7 6\n1.5 1.5 1.5\n", "node's output");
  removed(dir);
});

test("an i64 past the safe-integer range panics as an overflow under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `function next(n: i64): i64 {
  return n + 1;
}

function main() {
  console.log(next(9007199254740990));
  console.log(next(9007199254740991));
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(ran.out, "9007199254740991\n", "what printed before the panic");
  same(
    ran.err,
    "panicked at main.fsh:2:10:\nattempt to add with overflow\n",
    "the panic's lines",
  );
  assert(ran.code === 101, `exited with ${ran.code}`);
  removed(dir);
});

test("division by zero, an index past the end and an empty unwrap panic under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const cases: [string, string][] = [
    ["console.log(div(10, 0));", "attempt to divide by zero"],
    [
      "console.log(pick([1, 2, 3], 5));",
      "index out of bounds: the len is 3 but the index is 5",
    ],
    [
      'const m = new Map<string, i64>();\n  console.log(m.get("a")!);',
      "called `Option::unwrap()` on a `None` value",
    ],
  ];
  const helpers =
    "export function div(a: i64, b: i64): i64 {\n  return a / b;\n}\n\nexport function pick(xs: i64[], i: usize): i64 {\n  return xs[i];\n}\n\n";
  for (const [body, reason] of cases) {
    const dir = builtJs(`${helpers}function main() {\n  ${body}\n}\n`, []);
    const ran = node(dir, "main.js");
    assert(
      ran.code === 101 &&
        ran.err.startsWith("panicked at main.fsh:") &&
        ran.err.endsWith(`:\n${reason}\n`),
      `${reason}: exited with ${ran.code}, stderr:\n${ran.err}`,
    );
    removed(dir);
  }
});

test("a panic passes a catch the program wrote under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `class Oops {
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

function risky(n: i64): i64 throws Oops {
  if (n < 0) throw new Oops("negative");
  return n * 1000000000;
}

function main() {
  try {
    console.log(risky(-1));
  } catch (e) {
    console.log("caught", e.message);
  }
  try {
    console.log(risky(10000000000));
  } catch (e) {
    console.log("not this", e.message);
  }
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(ran.out, "caught negative\n", "what printed");
  assert(
    ran.code === 101 &&
      ran.err.endsWith(":\nattempt to multiply with overflow\n"),
    `exited with ${ran.code}, stderr:\n${ran.err}`,
  );
  removed(dir);
});

const REFINED = `export type Code = string & MinLength<1> & MaxLength<3>;
export type Digit = i64 & Range<0, 9>;
export type Big = u64 & Range<1, 9>;
export type Unit = f64 & Range<0, 1>;

export function code(s: string): Code {
  return s as Code;
}

export function digit(n: i64): Digit {
  return n as Digit;
}

export function big(n: i64): Big {
  return n as Big;
}

export function unit(x: f64): Unit {
  return x as Unit;
}

export function read(): string {
  console.log("read");
  return "ab";
}
`;

test("a js module checks an 'as' to a refinement where it stands, in every build", () => {
  for (const release of [false, true]) {
    const dir = builtJs(
      `${REFINED}\nfunction main() {\n  const known: Digit = 4;\n  console.log(code("a"), digit(1), known as Digit, 5 as Digit);\n}\n`,
      release ? ["--release"] : [],
    );
    const js = contents(join(dir, "main.js"));
    assert(
      js.includes(
        `return $fsh.refined(s, "string", "string", 1n, 3n, "'as string & MinLength<1> & MaxLength<3>' failed: the value is not a string of 1 to 3 characters", "main.fsh:7:10");`,
      ),
      `the string's check in:\n${js}`,
    );
    assert(
      js.split("$fsh.refined(").length === 5,
      "a literal, or a value of the type already, isn't checked",
    );
    removed(dir);
  }
});

test("a value outside its refinement panics as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const good = builtJs(
    `${REFINED}
function main() {
  console.log(code("a"), code("\\u{1F389}b"), digit(0), digit(9), big(9), unit(0.0), unit(1.0));
  console.log(read() as Code);
}
`,
    [],
  );
  const fine = node(good, "main.js");
  same(fine.err, "", "node's stderr");
  same(
    fine.out,
    "a \u{1F389}b 0 9 9 0 1\nread\nab\n",
    "values that hold, each made once",
  );
  removed(good);
  const string =
    "'as string & MinLength<1> & MaxLength<3>' failed: the value is not a string of 1 to 3 characters";
  const cases: [string, string, string][] = [
    ['code("")', "7:10", string],
    ['code("abcd")', "7:10", string],
    ['code("\\u{1F389}\\u{1F389}")', "7:10", string],
    [
      "digit(-1)",
      "11:10",
      "'as i64 & Range<0, 9>' failed: the value is not an integer from 0 to 9",
    ],
    [
      "digit(10)",
      "11:10",
      "'as i64 & Range<0, 9>' failed: the value is not an integer from 0 to 9",
    ],
    [
      "big(-1)",
      "15:10",
      "'as u64 & Range<1, 9>' failed: the value is not an integer from 1 to 9",
    ],
    [
      "unit(1.5)",
      "19:10",
      "'as number & Range<0, 1>' failed: the value is not a number from 0 to 1",
    ],
    [
      "unit(0.0 / 0.0)",
      "19:10",
      "'as number & Range<0, 1>' failed: the value is not a number from 0 to 1",
    ],
  ];
  for (const release of [false, true]) {
    for (const [call, at, reason] of cases) {
      const dir = builtJs(
        `${REFINED}\nfunction main() {\n  const v = ${call};\n  console.log("got", v);\n}\n`,
        release ? ["--release"] : [],
      );
      const ran = node(dir, "main.js");
      same(ran.out, "", `${call} prints nothing`);
      same(
        ran.err,
        `panicked at main.fsh:${at}:\n${reason}\n`,
        `${call}'s panic`,
      );
      assert(ran.code === 101, `${call} exited with ${ran.code}`);
      removed(dir);
    }
  }
});

test("a js module holds the checks of what a value is held as only where it asks", () => {
  const plain = builtJs('function main() {\n  console.log("hi");\n}\n', []);
  const small = contents(join(plain, "main.js"));
  for (const part of ["$fsh.types(", "function holds(", "function json("])
    assert(!small.includes(part), `no '${part}' in:\n${small}`);
  removed(plain);
  const dir = builtJs(
    'function pick(v: string | i64): string {\n  return v as string;\n}\n\nfunction main() {\n  console.log(pick("a"));\n}\n',
    [],
  );
  const js = contents(join(dir, "main.js"));
  assert(
    js.includes(
      `return $fsh.narrow(v, 0, ["01", []], "'as string' failed: union held another member", "main.fsh:2:10");`,
    ),
    `the union's check in:\n${js}`,
  );
  assert(!js.includes("function json("), "nothing reads JSON");
  removed(dir);
});

const HELD = `type Pair = { f: string | i64 };

export function text(v: Ref<unknown>): v is string {
  return typeof v !== "boolean";
}

export function never(_v: Ref<string | i64>): _v is string {
  return false;
}

export function sure(_v: Ref<string | i64>): asserts _v is string {}

export function either(n: i64): string | i64 {
  return n > 0 ? n : "s";
}

export function pair(n: i64): Pair {
  return { f: either(n) };
}

export function maybe(s: string): string | null {
  return s === "" ? null : s;
}
`;

test("a wrong predicate, a cast to a member not held and an index past a string's end panic under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const good = builtJs(
    `${HELD}
function main() {
  const v = either(0);
  if (text(v)) console.log(v, v as string);
  const n = either(4);
  if (!never(n)) console.log(n, n as i64);
  console.log("abc"[2], "abc".charCodeAt(0), maybe("")?.[9] ?? "none", maybe("ab")?.[1] ?? "none");
  console.log([either(0), either(1)].filter((x): x is string => typeof x === "string"));
}
`,
    [],
  );
  const fine = node(good, "main.js");
  same(fine.err, "", "node's stderr");
  same(fine.out, "s s\n4 4\nc 97 none b\n[ 's' ]\n", "answers that hold");
  removed(good);
  const cases: [string, string, string][] = [
    [
      "const v = either(1); if (text(v)) console.log(v);",
      "29:28",
      "the type predicate 'text' said 'v' is 'string', but it holds a 'i64'",
    ],
    [
      "const v = either(0); if (!never(v)) console.log(v);",
      "29:29",
      "the type predicate 'never' said 'v' is not 'string', but it holds a 'string'",
    ],
    [
      "const p = pair(1); if (text(p.f)) console.log(p.f);",
      "29:26",
      "the type predicate 'text' said 'p.f' is 'string', but it holds a 'i64'",
    ],
    [
      "const v = either(1); sure(v); console.log(v);",
      "29:24",
      "the type predicate 'sure' said 'v' is 'string', but it holds a 'i64'",
    ],
    [
      "console.log([either(1)].filter((_x): _x is string => true));",
      "29:15",
      "the type predicate given to 'filter' said an element is a 'string', but it is a 'i64'",
    ],
    [
      "console.log(either(1) as string);",
      "29:15",
      "'as string' failed: union held another member",
    ],
    [
      'console.log(maybe("") as string);',
      "29:15",
      "'as string' failed: union held another member",
    ],
    [
      'console.log("abc"[5]);',
      "29:15",
      "index out of bounds: the len is 3 but the index is 5",
    ],
    [
      'console.log(maybe("ab")?.[5] ?? "none");',
      "29:15",
      "index out of bounds: the len is 2 but the index is 5",
    ],
    [
      'console.log("abc".charCodeAt(3));',
      "29:15",
      "index out of bounds: the len is 3 but the index is 3",
    ],
  ];
  for (const release of [false, true]) {
    for (const [code, at, reason] of cases) {
      const dir = builtJs(
        `${HELD}\n\n\n\nfunction main() {\n  ${code}\n}\n`,
        release ? ["--release"] : [],
      );
      const ran = node(dir, "main.js");
      same(ran.out, "", `${code} prints nothing`);
      same(
        ran.err,
        `panicked at main.fsh:${at}:\n${reason}\n`,
        `${code}'s panic`,
      );
      assert(ran.code === 101, `${code} exited with ${ran.code}`);
      removed(dir);
    }
  }
});

test("what holds is told apart whatever the program names and however a tuple is made, under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const source = `class A {
  x: i64 = 1;
}
class B {
  y: string = "bee";
}
@derive(Json)
class T {
  n: i64 = 3;
}
class G {
  n: i64 = 4;
}
class Panic {
  n: i64 = 5;
}
type Pair = [i64, string];
type Some = [i64, string?];
type Many = [i64, ...string[]];
type Ends = [string, ...i64[], boolean];

function isA(v: Ref<A | B>): v is A {
  return v instanceof A;
}

function seen(v: Ref<A | B>): string {
  if (v instanceof A || isA(v)) return \`\${v.x}\`;
  return v.y.clone();
}

function own(i: i64): T | G | Panic | string {
  return i === 0 ? new T() : i === 1 ? new G() : i === 2 ? new Panic() : "s";
}

function pair(i: i64): Pair | null {
  return i === 0 ? [1, "a"] : null;
}

function mixed(i: i64): Pair | string {
  return i === 0 ? [2, "b"] : "s";
}

function bump(p: Mut<Pair>): void {
  p[0] += 1;
}

function wide(text: string): string {
  try {
    const v = JSON.parse<i64[] | string[]>(text);
    return JSON.stringify(v);
  } catch (e) {
    return e.message;
  }
}

function main() {
  console.log(seen(new A()), seen(new B()));
  console.log((own(0) as T).n, (own(1) as G).n, (own(2) as Panic).n);
  const p = pair(0);
  if (p !== null) console.log(JSON.stringify(p), p.length, p[1]);
  console.log((mixed(0) as Pair)[1], (pair(0) as Pair).length);
  const [a, b]: [Some, Some] = [[1], [1, "b"]];
  console.log(JSON.stringify(a), a.length, a[1] === null, JSON.stringify(b), b.length);
  const more = ["x", "y"];
  const m: Many = [1, ...more];
  console.log(JSON.stringify(m), m.length, m[2]);
  const e: Ends = ["s", 1, 2, true];
  console.log(JSON.stringify(e), e.length, e.at(-1));
  let c: Pair = [1, "c"];
  const d = c;
  c[0] = 9;
  bump(c);
  console.log(c[0], d[0]);
  try {
    console.log(JSON.parse<T>('{"n":6}').n);
    const o = JSON.parse<{ __proto__: { evil: i64 }; a: i64 }>('{"__proto__":{"evil":1},"a":2}');
    console.log(JSON.stringify(o.clone()));
  } catch (x) {
    console.log(x.message);
  }
  console.log(wide("[1]"), wide('["a"]'), wide("[9007199254740993]"));
}
`;
  for (const release of [false, true]) {
    const dir = builtJs(source, release ? ["--release"] : []);
    const ran = node(dir, "main.js");
    same(ran.err, "", "node's stderr");
    same(
      ran.out,
      `1 bee
3 4 5
[1,"a"] 2 a
b 2
[1] 1 true [1,"b"] 2
[1,"x","y"] 3 y
["s",1,2,true] 4 true
10 1
6
{"__proto__":{"evil":1},"a":2}
[1] ["a"] 9007199254740993 doesn't fit i64 at $[0]
`,
      "what each holds",
    );
    removed(dir);
  }
});

test("a js module reads JSON as the type it is given under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const cases: [string, string, string][] = [
    ["P", '{"b":"x","a":1,"z":[{}]}', '{"a":1,"b":"x"}'],
    ["P", '{"a":1,"b":"x","c":["y"]}', '{"a":1,"b":"x","c":["y"]}'],
    ["P", '{"a":"1","b":"x"}', "expected i64 at $.a"],
    ["P", '{"a":1}', "missing field 'b' at $"],
    ["P", '{"a":1,"b":"x","c":[1]}', "expected string at $.c[0]"],
    ["P", "[]", "expected object at $"],
    ["P", '{"a":1,', "Unexpected end of JSON input"],
    ["P", '{"a":1 2}', "Unexpected token 2 in JSON at position 7"],
    ["{ b: string; a: i64 }", "{}", "missing field 'a' at $"],
    ["u8", "300", "300 doesn't fit u8 at $"],
    ["i64", "1.5", "1.5 doesn't fit i64 at $"],
    [
      "i64",
      "1 2",
      "Unexpected non-whitespace character after JSON at position 2",
    ],
    ["i64 | string", "true", "expected i64 | string at $"],
    ["S[]", '[{"k":"sq","s":2},{"k":"ci"}]', "missing field 'r' at $[1]"],
    ["S", '{"k":"sq","s":2}', '{"k":"sq","s":2}'],
    ["E", "2", "2"],
    ["E", "1", "expected E at $"],
    ["[string, i64]", '["a"]', "expected an array of 2 at $"],
    ["Map<string, i64>", '{"a":1}', '{"a":1}'],
    ["Map<string, i64>", '{"a":null}', "expected i64 at $.a"],
    ["Digit", "9", "expected an integer from 0 to 5 at $"],
    ["Q", '{"full":"x"}', "x 7"],
    ["Q", '{"name":"x"}', "missing field 'full' at $"],
  ];
  let calls = "";
  let wanted = "";
  for (const [type, text, out] of cases) {
    const shown = type === "Q" ? "`${v.name} ${v.n}`" : "JSON.stringify(v)";
    calls += `  try {\n    const v = JSON.parse<${type}>(${JSON.stringify(text)});\n    console.log(${shown});\n  } catch (e) {\n    console.log(e.message);\n  }\n`;
    wanted += `${out}\n`;
  }
  const source = `type P = { a: i64; b: string; c?: string[] };
type S = { k: "sq"; s: i64 } | { k: "ci"; r: f64 };
type Digit = i64 & Range<0, 5>;
enum E {
  A,
  B = 2,
}

@derive(Json)
class Q {
  @json.rename("full") name: string;
  @json.default(7) n: i64;
  constructor(name: string, n: i64) {
    this.name = name;
    this.n = n;
  }
}

function main() {
${calls}}
`;
  for (const release of [false, true]) {
    const dir = builtJs(source, release ? ["--release"] : []);
    const ran = node(dir, "main.js");
    same(ran.err, "", "node's stderr");
    same(ran.out, wanted, "each text as its type reads it");
    removed(dir);
  }
});

test("a numeric literal or enum member converts to the kind it is cast to under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `type D = 1 | 2 | 9;
type Unit = f32 & Range<0, 1>;
enum E {
  A = 1,
  B = 2,
}

function wide(d: D): u64 {
  return d as u64;
}

function unit(n: f32): Unit {
  return n as Unit;
}

function main() {
  const d: D = wide(1) === 1 ? 2 : 9;
  const e: E = wide(1) === 1 ? E.B : E.A;
  console.log(wide(d) === 2, (d as i128) + 1, (e as u128) === 2, e as u64);
  console.log(unit(1.00000001));
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(ran.err, "", "node's stderr");
  same(ran.out, "true 3 true 2\n1\n", "each cast");
  removed(dir);
});

test("a tuple is told from an array it shares a union with under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const source = `type U = [i64, i64] | i64[] | string;
type T = [i64, string?];

function pair(): [i64, i64] {
  return [1, 2];
}

function tuple(): U {
  return pair();
}

function array(): U {
  const xs: i64[] = [1, 2];
  return xs;
}

function isList(u: Ref<U>): u is i64[] {
  return Array.isArray(u);
}

function kinds(us: Ref<U[]>): string {
  return us.map((u) => kind(u)).join(" ");
}

function kind(u: Ref<U>): string {
  if (Array.isArray(u)) return "array";
  return typeof u === "string" ? "string" : "tuple";
}

function main() {
  console.log(kind(tuple()), kind(array()), kind("s"), kind(tuple().clone()));
  console.log([tuple(), array()].filter(isList).length);
  const pairs: [i64, i64][] = [[3, 4]];
  let all: U[] = [];
  for (const p of pairs) all.push(p);
  const copied = all[0]!.clone();
  console.log(kind(copied), all, JSON.stringify(all));
  try {
    console.log(kind(JSON.parse<U>("[1,2]")), kind(JSON.parse<U>("[1]")));
  } catch (e) {
    console.log(e.message);
  }
  const made: () => U = pair;
  const m = new Map<i64, i64>([[5, 6]]);
  console.log(kinds([...pairs, ...m]), kinds([tuple(), array()]), kind(made()));
  for (const n of new Set<i64>([3])) console.log(n);
  const plain: [i64, i64] = [1, 2];
  console.log(Array.isArray(plain));
  let t: T = [1, "a"];
  t[1] = null;
  console.log(t, t.length);
}
`;
  for (const release of [false, true]) {
    const dir = builtJs(source, release ? ["--release"] : []);
    const ran = node(dir, "main.js");
    same(ran.err, "", "node's stderr");
    same(
      ran.out,
      "tuple array string tuple\n1\ntuple [ [ 3, 4 ] ] [[3,4]]\narray array\ntuple tuple tuple array tuple\n3\nfalse\n[ 1 ] 1\n",
      "each value by what it is",
    );
    removed(dir);
  }
});

test("a js module checks a refinement wherever JSON holds one, and writes JSON as native code does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const source = `type Age = i64 & Range<0, 150>;
type Name = string & MinLength<2>;
type Tree = { v: Age; kids: Tree[] };
type All = { age: Age | null; ages?: Map<string, Age>; names?: Map<Name, i64>; pair?: [Age, string]; tree?: Tree };

@derive(Json)
class P {
  @json.rename("user id") id: u64 = 18446744073709551615;
  @json.skip @json.default("x") secret: string = "s";
  note?: string;
}

@derive(Json)
class Q extends P {
  @json.rename("list") tags: string[] = ["a"];
  m: Map<string, i64> = new Map<string, i64>([["z", 1], ["1", 2]]);
}

type U = { k: "a"; v: i128 } | { k: "b"; v: Q | null };

function of(i: i64): P | Q {
  return i === 0 ? new P() : new Q();
}

function read(text: string) {
  try {
    const v = JSON.parse<All>(text);
    console.log(JSON.stringify(v));
  } catch (e) {
    console.log(e.message);
  }
}

function main(): void throws JsonError {
  read('{"age":5,"ages":{"a":1},"names":{"abc":1},"pair":[1,"a"],"tree":{"v":1,"kids":[]}}');
  read('{"age":900}');
  read('{"ages":{"a":900}}');
  read('{"names":{"a":1}}');
  read('{"pair":[900,"a"]}');
  read('{"tree":{"v":1,"kids":[{"v":900,"kids":[]}]}}');
  console.log(JSON.stringify(of(0)), JSON.stringify(of(1)));
  const u: U[] = [{ k: "a", v: -5 }, { k: "b", v: null }];
  console.log(JSON.stringify(u, null, 1));
  const counts: Record<string, u64> = { b: 1, "10": 2, "2": 3 };
  console.log(JSON.stringify(counts), JSON.stringify(counts, ["b", "2"]));
  const single: f32 = 0.1;
  console.log(JSON.stringify({ single, nan: 0.0 / 0.0, raw: JSON.rawJSON("1e1000") }), JSON.isRawJSON(JSON.rawJSON("1")));
  const big: u64 = 9;
  const less: i128 = -7;
  console.log(\`\${Math.max(big, 3)} \${Math.min(big, 3)} \${Math.abs(less)} \${Math.sign(less)}\`);
}
`;
  const wanted = `{"age":5,"ages":{"a":1},"names":{"abc":1},"pair":[1,"a"],"tree":{"v":1,"kids":[]}}
expected null | i64 & Range<0, 150> at $.age
expected an integer from 0 to 150 at $.ages.a
expected a key that is a string of at least 2 characters at $.names.a
expected an integer from 0 to 150 at $.pair[0]
expected an integer from 0 to 150 at $.tree.kids[0].v
{"user id":18446744073709551615} {"user id":18446744073709551615,"list":["a"],"m":{"z":1,"1":2}}
[
 {
  "k": "a",
  "v": -5
 },
 {
  "k": "b",
  "v": null
 }
]
{"2":3,"10":2,"b":1} {"b":1,"2":3}
{"single":0.1,"nan":null,"raw":1e1000} true
9 3 7 -1
`;
  for (const release of [false, true]) {
    const dir = builtJs(source, release ? ["--release"] : []);
    const ran = node(dir, "main.js");
    same(ran.err, "", "node's stderr");
    same(ran.out, wanted, "each line as the native build prints it");
    removed(dir);
  }
});
