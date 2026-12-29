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
    ".#secret$fsh_Sub",
    "a subclass's own private name",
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
  const over = memberOf("Box<() => N.i64>.f overload 1");
  assert(
    over !== undefined && over!.name === "f overload 1" && !over!.static,
    "an overload's signature",
  );
  const quoted = memberOf("C.static get a-b");
  assert(
    quoted !== undefined &&
      quoted!.name === "a-b" &&
      quoted!.static &&
      quoted!.accessor === "get",
    "a quoted name",
  );
  const dotted = memberOf("C.get e.f");
  assert(
    dotted !== undefined &&
      dotted!.name === "e.f" &&
      dotted!.accessor === "get",
    "a quoted getter whose name holds a dot",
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
    [
      'let m = new Map<string, i64[]>();\n  m.get("a")!.push(1);',
      "called `Option::unwrap()` on a `None` value",
    ],
    [
      "console.log([1, 2].with(-3, 0).join());",
      "index out of bounds: the len is 2 but the index is -3",
    ],
    [
      "const xs: i64[] = [];\n  console.log(xs.reduce((a, b) => a + b));",
      "reduce of empty array with no initial value",
    ],
    ["let xs = [1];\n  xs.reserve(-1);", "capacity overflow"],
    [
      "const n = -1;\n  console.log(new Array<i64>(n).fill(0).length);",
      "invalid array length",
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

test("casting a union to a refinement checks the union member before the refinement", () => {
  if (!nodeReady()) return;
  const source = [
    "type Digit = i64 & Range<0, 9>;",
    "export function fromStr(x: Digit | string): Digit { return x as Digit; }",
    "export function fromU64(x: Digit | u64): Digit { return x as Digit; }",
  ].join("\n");
  const okDir = builtJs(
    `${source}\nfunction main() {\n  const d: Digit | string = 5 as Digit;\n  console.log(fromStr(d));\n}\n`,
    [],
  );
  const js = contents(join(okDir, "main.js"));
  assert(
    js.includes("$fsh.refined($fsh.narrow("),
    `expected union check inside refinement check:\n${js}`,
  );
  const ok = node(okDir, "main.js");
  same(ok.out, "5\n", "valid Digit member passes");
  same(ok.err, "", "valid Digit member does not panic");
  assert(ok.code === 0, `valid Digit exited with ${ok.code}`);
  removed(okDir);

  const cases: [string, string, string][] = [
    [
      'fromStr("5")',
      "2:60",
      "'as i64 & Range<0, 9>' failed: union held another member",
    ],
    [
      "fromU64(5 as u64)",
      "3:57",
      "'as i64 & Range<0, 9>' failed: union held another member",
    ],
  ];
  for (const [call, at, reason] of cases) {
    const dir = builtJs(
      `${source}\nfunction main() {\n  console.log(${call});\n}\n`,
      [],
    );
    const ran = node(dir, "main.js");
    same(ran.out, "", `${call} prints nothing`);
    same(ran.err, `panicked at main.fsh:${at}:\n${reason}\n`, `${call}'s panic`);
    assert(ran.code === 101, `${call} exited with ${ran.code}`);
    removed(dir);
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
  console.log(aged(40), aged("a"), aged(200), small(5), small(200), whole(7));
  console.log(called(0), called(1), called(2));
}
class Named {
  n: string = "fits";
  k: i64 = 3;
}
function named(i: i64): { n: string } | i64 | Named | null {
  return i === 0 ? { n: "own" } : i === 1 ? new Named() : i === 2 ? i : null;
}
function called(i: i64): string {
  const x = named(i) as { n: string } | i64;
  return typeof x === "object" ? x.n : \`\${x}\`;
}
function isAge(v: Ref<unknown>): v is number {
  return typeof v === "number" && v < 150;
}
function isByte(v: Ref<unknown>): v is u8 {
  return typeof v === "number" && v < 100;
}
function isWhole(v: Ref<unknown>): v is i32 | f32 {
  return typeof v === "number";
}
function half(v: number): number {
  return v / 2;
}
function next(v: u8): u8 {
  return v + 1;
}
function either2(v: i32 | f32): string {
  return \`w\${v}\`;
}
function aged(v: i64 | string): number {
  return isAge(v) ? half(v) : -1;
}
function small(v: i64 | string): string {
  return isByte(v) ? \`b\${next(v)}\` : \`no\${v}\`;
}
function whole(v: i64 | string): string {
  return isWhole(v) ? either2(v) : "no";
}
`,
    [],
  );
  const fine = node(good, "main.js");
  same(fine.err, "", "node's stderr");
  same(
    fine.out,
    "s s\n4 4\nc 97 none b\n[ 's' ]\n20 -1 -1 b6 no200 w7\nown fits 2\n",
    "answers that hold",
  );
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

const TOLD_BY_VALUE = `export type Low = i64 & Range<0, 100>;
export type High = i64 & Range<200, 300>;
export type Pixels = \`\${i64}px\`;
export type Ems = \`\${i64}em\`;
export type Small = i64 & Range<0, 10>;
export type Lows = Low[];
export type Highs = High[];
function isLow(x: Low | High, lies: boolean): x is Low {
  return x <= 100 !== lies;
}
function isPixels(s: Pixels | Ems, lies: boolean): s is Pixels {
  return s.endsWith("px") !== lies;
}
export function low(x: Low | High, lies: boolean) {
  console.log(isLow(x, lies) ? \`low \${x}\` : \`high \${x}\`);
}
export function pixels(s: Pixels | Ems, lies: boolean) {
  console.log(isPixels(s, lies) ? \`px \${s}\` : \`em \${s}\`);
}
function isSmall(x: i64): x is Low | Small {
  return x <= 100;
}
export function small(x: 5 | High) {
  console.log(isSmall(x) ? \`small \${x}\` : \`high \${x}\`);
}
function areLow(x: Ref<i64[]>, lies: boolean): x is Lows {
  return x.every((n) => n <= 100) !== lies;
}
export function lows(x: Lows | Highs, lies: boolean) {
  if (areLow(x, lies)) console.log(\`low \${x.length}\`);
  else console.log("high");
}
export function made(n: i64): i64 {
  return n + 0;
}
`;

test("a wrong predicate between refinements or template literal types panics under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const right = `low(made(5) as Low, false); low(made(250) as High, false); pixels("-1px", false); pixels("2em", false); small(5); small(made(250) as High); const few: Lows = [made(5) as Low]; lows(few, false);`;
  const good = builtJs(
    `${TOLD_BY_VALUE}function main() {\n  ${right}\n}\n`,
    [],
  );
  const fine = node(good, "main.js");
  same(fine.err, "", "node's stderr");
  same(
    fine.out,
    "low 5\nhigh 250\npx -1px\nem 2em\nsmall 5\nhigh 250\nlow 1\n",
    "answers that hold",
  );
  removed(good);
  const cases: [string, string][] = [
    [
      "low(made(250) as High, true);",
      "the type predicate 'isLow' said 'x' is 'i64 & Range<0, 100>', but it holds a 'i64'",
    ],
    [
      "low(made(5) as Low, true);",
      "the type predicate 'isLow' said 'x' is not 'i64 & Range<0, 100>', but it holds a 'i64'",
    ],
    [
      'pixels("2em", true);',
      "the type predicate 'isPixels' said 's' is '`${i64}px`', but it holds a 'string'",
    ],
    [
      'pixels("1px", true);',
      "the type predicate 'isPixels' said 's' is not '`${i64}px`', but it holds a 'string'",
    ],
    [
      "const many: Highs = [made(250) as High]; lows(many, true);",
      "the type predicate 'areLow' said 'x' is 'i64 & Range<0, 100>[]', but it holds a 'i64[]'",
    ],
    [
      "const both: (Low | High)[] = [made(250) as High]; console.log(both.filter((_x): _x is Low => true));",
      "the type predicate given to 'filter' said an element is a 'i64 & Range<0, 100>', but it is a 'i64'",
    ],
  ];
  for (const [code, reason] of cases) {
    const dir = builtJs(
      `${TOLD_BY_VALUE}function main() {\n  ${code}\n}\n`,
      [],
    );
    const ran = node(dir, "main.js");
    assert(ran.err.includes(`\n${reason}\n`), `${code} gave ${ran.err}`);
    assert(ran.code === 101, `${code} exited with ${ran.code}`);
    removed(dir);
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

// `source` as the js build runs it under Node: nothing on stderr, and `wanted` on stdout.
function runs(source: string, wanted: string, what: string): void {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  for (const release of [false, true]) {
    const dir = builtJs(source, release ? ["--release"] : []);
    const ran = node(dir, "main.js");
    same(ran.err, "", `${what}: node's stderr`);
    same(ran.out, wanted, what);
    assert(ran.code === 0, `${what}: node exited with ${ran.code}`);
    removed(dir);
  }
}

test("a rest parameter takes each argument once under Node", () => {
  runs(
    `class Bag {
  xs: i64[];
  constructor(...xs: i64[]) {
    this.xs = xs;
  }
  add(this: Mut<this>, ...more: i64[]): usize {
    for (const x of more) this.xs.push(x);
    return this.xs.length;
  }
}

class Sub extends Bag {
  constructor(a: i64) {
    super(a, a + 1);
  }
}

interface Joins {
  join(...parts: string[]): string;
}

class Comma {
  join(...parts: string[]): string {
    return parts.join(",");
  }
}

function sum(first: i64, ...xs: i64[]): i64 {
  let t = first;
  for (const x of xs) t += x;
  return t;
}

function through(f: (...xs: string[]) => usize): usize {
  return f("a", "b", "c");
}

function tag(strings: string[], ...values: string[]): string {
  return \`\${strings.length} \${values.join("+")}\`;
}

function main() {
  const xs = [4, 5];
  console.log(sum(1), sum(1, 2, 3), sum(1, ...xs), sum(1, 2, ...xs, 3));
  let bag = new Bag(1, 2);
  console.log(bag.add(), bag.add(3, 4), new Sub(7).xs.join());
  console.log(through((...ys: string[]) => ys.length));
  const joins: Dyn<Joins> = new Comma();
  console.log(joins.join("x", "y"), tag\`a\${"p"}b\${"q"}c\`);
}
`,
    "1 6 10 15\n2 4 7,8\n3\nx,y 3 p+q\n",
    "rest arguments",
  );
});

test("numbers sort by size with no comparator under Node", () => {
  runs(
    `function main() {
  let xs = [10, 9, -1, 100];
  xs.sort();
  const wide: u64[] = [10, 9, 100];
  const words = ["b10", "b9", "a"];
  const pairs: [i64, string][] = [[10, "a"], [9, "b"]];
  console.log(xs.join(), wide.toSorted().join(), [2.5, -1.0, 10.0].toSorted().join());
  console.log(words.toSorted().join(), [30, 4].sort((a, b) => b - a).join());
  console.log(xs.toSorted().join(), pairs.length);
}
`,
    "-1,9,10,100 9,10,100 -1,2.5,10\na,b10,b9 30,4\n-1,9,10,100 2\n",
    "each order",
  );
});

test("a private member changes and is read where Fish lets it under Node", () => {
  runs(
    `class Base {
  #n: i64 = 0;
  #tag: string = "base";
  up(this: Mut<this>): i64 {
    this.#n += 2;
    this.#n--;
    return this.#n++;
  }
  static peek(b: Ref<Base>): i64 {
    return b.#n;
  }
  #name(): string {
    return this.#tag;
  }
  both(): string {
    return \`\${this.#name()} \${this.#tag}\`;
  }
  raise(other: Mut<Base>): void {
    other.#n += 10;
  }
}

class Sub extends Base {
  #tag: i64 = 3;
  #name(): i64 {
    return this.#tag;
  }
  kind(): string {
    return \`sub \${this.#name()}\`;
  }
}

abstract class Named {
  #label: string;
  constructor(label: string) {
    this.#label = label;
  }
  abstract size(): i64;
  told(): string {
    return \`\${this.#label} \${this.size()}\`;
  }
}

class Dot extends Named {
  constructor() {
    super("dot");
  }
  size(): i64 {
    return 1;
  }
}

function main() {
  let b = new Base();
  let s = new Sub();
  console.log(new Dot().told());
  console.log(b.up(), Base.peek(b), s.up(), s.up());
  let other = new Base();
  b.raise(other);
  console.log(Base.peek(other), b.both(), "/", s.both(), s.kind());
  console.log(b, Object.keys(b).length);
}
`,
    "dot 1\n1 2 1 3\n10 base base / base base sub 3\nBase {} 0\n",
    "private members",
  );
});

test("overloaded, quoted and symbol-named methods are called by name under Node", () => {
  runs(
    `class C {
  n: i64 = 1;
  f(x: i64): i64;
  f(x: string): string;
  f(x: i64 | string): i64 | string {
    return x;
  }
  get(): i64;
  get(n: i64): i64;
  get(n: i64 = 4): i64 {
    return n;
  }
  "a-b"(): i64 {
    return this.n;
  }
  *[Symbol.iterator](): Generator<i64> {
    yield 1;
    yield 2;
  }
}

class D extends C {
  f(x: i64): i64;
  f(x: string): string;
  f(x: i64 | string): i64 | string {
    const n: i64 = super.f(5);
    return n + 1;
  }
}

function main() {
  const c = new C();
  console.log(new D().f(0), c.get(), c.get(9));
  console.log(c.f(1), c.f("a"), c["a-b"]());
  for (const x of c) console.log(x);
  console.log([...c].length);
}
`,
    "6 4 9\n1 a 1\n1\n2\n2\n",
    "each method",
  );
});

test("a class is made by each of its constructors, a literal and an inherited copy under Node", () => {
  runs(
    `class Held {
  f: () => i64;
  constructor(f: () => i64) {
    this.f = f;
  }
}

abstract class Shape {
  abstract area(): i64;
  twice(): i64 {
    return this.area() * 2;
  }
}

class Square extends Shape {
  side: i64 = 3;
  area(): i64 {
    return this.side * this.side;
  }
  twice(): i64 {
    return super.twice() + 1;
  }
}

class User {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  label(): string {
    return \`user \${this.id}\`;
  }
}

function main() {
  console.log(new Held(() => 1).f(), new Held(() => 5).f());
  console.log(new Square().twice());
  const u: User = { id: 7 };
  console.log(u.label(), u);
}
`,
    "1 5\n19\nuser 7 User { id: 7 }\n",
    "each instance",
  );
});

test("numbers' methods, raw text, comma heads and changed loop variables run under Node", () => {
  runs(
    `import { replace, swap, take } from "std:mem";

function main() {
  console.log((2).toString(), (35).toString(36), (2.0).toFixed(1));
  const who = "w";
  console.log(String.raw\`\\x \${who} \\u{zz}\`, \`a\\tb\`);
  let i = 5;
  let j = i;
  for (i = i - 5, j = j - 2; i < j; i++, j--) {}
  console.log(i, j);
  for (let x of ["a"]) {
    x = x + "!";
    console.log(x);
  }
  let xs = [1, 2, 3];
  xs[1]! = 20;
  xs[2]! += 5;
  xs[0]!++;
  console.log(xs.join());
  let o = { a: [1, 2], b: "old" };
  const was = take(o.a);
  const old = replace(o.b, "new");
  console.log(was.length, o.a.length, old, o.b);
  let p = "p";
  let q = "q";
  swap(p, q);
  console.log(p, q);
}
`,
    "2 z 2.0\n\\x w \\u{zz} a\tb\n2 1\na!\n2,20,8\n2 0 old new\nq p\n",
    "each form",
  );
});

test("a js module exports a function by the name its file gives it", () => {
  const dir = scratch("fish-js-");
  write(
    join(dir, "nap.fsh"),
    "export async function nap(): Promise<void> {\n  await sleep(1);\n}\n",
  );
  write(
    join(dir, "main.fsh"),
    'import { nap } from "./nap";\nexport function sleep(n: i64): i64 {\n  return n;\n}\nasync function main() {\n  await nap();\n  console.log(sleep(1));\n}\n',
  );
  const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  same(run.err, "", "the js build's stderr");
  const js = contents(join(dir, "main.js"));
  assert(js.includes(" as sleep }"), "sleep is exported as sleep");
  removed(dir);
});

test("private names stay apart and overloads of private methods run under Node", () => {
  runs(
    `class A {
  #名: string = "a";
  #姓: string = "b";
  go(): string {
    return \`\${this.#姓}\${this.#名}\`;
  }
}

class Base {
  #x: i64 = 1;
  $fsh_Base_x: i64 = 50;
  static p(b: Ref<Base>): i64 {
    return b.#x;
  }
  b(): i64 {
    return this.#x;
  }
}

class Sub extends Base {
  #x: i64 = 2;
  #x$Sub: i64 = 3;
  s(): i64 {
    return this.#x * 10 + this.#x$Sub;
  }
}

class Over {
  #f(x: i64): i64;
  #f(x: string): string;
  #f(x: i64 | string): i64 | string {
    return x;
  }
  get "e.f"(): i64 {
    return 9;
  }
  go(): string {
    return \`\${this.#f(1)} \${this.#f("a")}\`;
  }
}

function main() {
  const base = new Base();
  const sub = new Sub();
  const over = new Over();
  console.log(new A().go(), Base.p(base), base.$fsh_Base_x);
  console.log(sub.s(), sub.b(), over.go(), over["e.f"]);
}
`,
    "ba 1 50\n23 1 1 a 9\n",
    "each name",
  );
});

test("take, replace and swap evaluate each place once, in order, under Node", () => {
  runs(
    `import { replace, swap, take } from "std:mem";

class P {
  #v: i64[] = [1];
  other(this: Mut<this>): i64[] {
    return replace(this.#v, [2, 3]);
  }
  size(): usize {
    return this.#v.length;
  }
}

function ix(n: usize): usize {
  console.log("ix", n);
  return n;
}

function v(): i64 {
  console.log("v");
  return 5;
}

function main() {
  let a = [1, 2, 3, 4];
  let b = [5, 6, 7, 8];
  let i: usize = 0;
  let j: usize = 0;
  swap(a[i++], b[j++]);
  console.log(a.join(), b.join(), i, j);
  console.log(replace(a[ix(1)], v()), a.join());
  console.log(take(a[i++]), a.join(), i);
  let p = new P();
  console.log(p.other().length, p.size());
}
`,
    "5,2,3,4 1,6,7,8 1 1\nix 1\nv\n2 5,5,3,4\n5 5,0,3,4 2\n1 2\n",
    "each place",
  );
});

test("a loop that lends numbers as Mut is refused only where it changes one", () => {
  runs(
    `function main() {
  let xs = [1, 2];
  let t = 0;
  for (const x of mut xs) {
    t += x;
  }
  console.log(t);
}
`,
    "3\n",
    "a loop that reads",
  );
  for (const change of ["x = 0", "x += 1", "x++"]) {
    const dir = scratch("fish-js-");
    write(
      join(dir, "main.fsh"),
      `function main() {
  let xs = [1, 2];
  for (const x of mut xs) ${change};
  console.log(xs.length);
}
`,
    );
    const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
    assert(
      run.code === 1 && run.err.includes("mutable borrows of numbers"),
      `${change}: ${run.err}`,
    );
    removed(dir);
  }
});

test("a tuple a JavaScript caller gives an exported function is told from an array", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = scratch("fish-js-lib-");
  write(
    join(dir, "main.fsh"),
    `type U = [i64, i64] | i64[];
type Named = [string, i64] | string[];
type Held = { at: [i64, i64]; all: U[] };
function told(u: U): string {
  return Array.isArray(u) ? "array" : "tuple";
}
export function second(p: [i64, i64]): i64 {
  const u: U = p;
  const q = u as [i64, i64];
  return q[1];
}
export function each(ps: [i64, i64][]): string {
  return ps.map((p) => told(p)).join();
}
export function inside(hs: Held[]): string {
  return hs.map((h) => told(h.at) + " " + h.all.map((u) => told(u.clone())).join()).join();
}
export function rest(...ps: [i64, i64][]): string {
  return ps.map((p) => told(p)).join();
}
export function some(p: [i64, i64] | null = null): string {
  return p === null ? "none" : told(p);
}
export function named(n: Named): string {
  return Array.isArray(n) ? "array" : "tuple";
}
export function mapped(m: Map<string, [i64, i64]>): string {
  return [...m.values()].map((p) => told(p)).join();
}
export function plain(xs: i64[]): string {
  return told(xs);
}
function main(): void {}
`,
  );
  const built = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  same(built.err, "", "the js build's stderr");
  write(join(dir, "package.json"), '{ "type": "module" }\n');
  write(
    join(dir, "use.js"),
    `import * as m from "./main.js";
console.log(m.second([1, 2]), m.each([[1, 2], [3, 4]]), m.rest([1, 2], [3, 4]));
console.log(m.inside([{ at: [1, 2], all: [[1, 2], [1, 2, 3]] }]));
console.log(m.some(), m.some(null), m.some([1, 2]));
console.log(m.named(["a", 1]), m.named(["a", "b"]), m.mapped(new Map([["a", [1, 2]]])), m.plain([1, 2]));
`,
  );
  const ran = node(dir, "use.js");
  same(ran.err, "", "node's stderr");
  same(
    ran.out,
    "2 tuple,tuple tuple,tuple\ntuple array,array\nnone none tuple\ntuple array tuple array\n",
    "what each export makes of its tuples",
  );
  removed(dir);
});

test("a js module has the helpers for tuples only where it tells them from arrays", () => {
  const dir = builtJs(
    "function main() {\n  const p: [i64, i64] = [1, 2];\n  let q = p;\n  q[0] = 3;\n  console.log(p[0], q[0]);\n}\n",
    [],
  );
  assert(!contents(join(dir, "main.js")).includes("TUPLES"), "TUPLES");
  removed(dir);
});

test("JSON read as a tuple works where no union tells tuples from arrays, under Node", () => {
  runs(
    `function main(): void throws JsonError {
  const p = JSON.parse<[i64, string]>('[1,"a"]');
  const o = JSON.parse<{ at: [i64, i64] }>('{"at":[2,3]}');
  console.log(p[0], p[1], o.at[0] + o.at[1]);
}
`,
    "1 a 5\n",
    "the tuples read",
  );
});

// What the module of `source` prints under Node.
function printed(source: string): string {
  const dir = builtJs(source, []);
  const ran = node(dir, "main.js");
  same(ran.err, "", "node's stderr");
  removed(dir);
  return ran.out;
}

test("a value Fish copies is its own under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const out = printed(`type O = { v: i64; tags: string[] };
@derive(Copy)
class P {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
class Kept {
  #n: i64 = 1;
  add(this: Mut<this>): void {
    this.#n = this.#n + 1;
  }
  get n(): i64 {
    return this.#n;
  }
}

function reset(ns: Mut<i64[]>): void {
  ns = [7, 8];
}

async function main() {
  let xs: O[] = [{ v: 1, tags: ["a"] }];
  let some = [
    xs.slice()[0]!.clone(),
    xs.filter((o) => o.v > 0)[0]!.clone(),
    [...xs][0]!.clone(),
    xs.at(0)!,
    { ...xs[0]! },
  ];
  for (const o of mut some) {
    o.v = 9;
    o.tags.push("b");
  }
  let part = xs.slice();
  part[0]!.v = 9;
  let kept = xs.filter((o) => o.v > 0);
  kept[0]!.tags.push("c");
  let all = [...xs];
  all[0]!.v = 9;
  console.log(xs[0]!.v, xs[0]!.tags);
  let m = new Map<string, O>([["a", { v: 1, tags: [] }]]);
  let got = [m.get("a")!];
  got[0]!.v = 9;
  let values = [...m.values()];
  values[0]!.v = 9;
  console.log(m.get("a")!.v);
  let p = new P(1);
  let q = p;
  q.x = 9;
  let ps = [p, q];
  ps[0]!.x = 5;
  console.log(p.x, q.x, ps[0]!.x);
  let filled = xs.concat(xs);
  filled.fill({ v: 1, tags: ["f"] });
  filled[0]!.v = 9;
  console.log(filled[1]!.v);
  let n = 1;
  const f = move () => n + 1;
  const fs = [1].map(() => async () => n);
  // fish-ignore-next-line stale-copy
  n += 5;
  console.log(f(), n);
  for (const g of fs) console.log(await g());
  let ns = [1];
  reset(ns);
  console.log(ns);
  let held = [new Kept()];
  let copy = held.slice();
  copy[0]!.add();
  console.log(held[0]!.n, copy[0]!.n);
}
`);
  same(
    out,
    "1 [ 'a' ]\n1\n1 9 5\n1\n2 6\n1\n[ 7, 8 ]\n1 2\n",
    "each copy changed alone",
  );
});

test("this, a chained assignment and a cloned promise give a copy of their own under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const out = printed(`type T = [i64, i64];
@derive(Copy)
class P {
  x: i64 = 1;
  me(): P {
    return this;
  }
  pair(): P[] {
    return [this, this];
  }
  local(this: Mut<this>): i64 {
    let p = this;
    p.x = 9;
    return this.x;
  }
  up(this: Mut<this>): Mut<this> {
    this.x += 1;
    return this;
  }
}

function grow(t: Mut<T>): i64 {
  t[0] = 9;
  return t[1];
}

async function make(): Promise<i64[]> {
  return [1];
}

async function main() {
  let p = new P();
  let q = p.me();
  q.x = 5;
  let both = p.pair();
  both[0]!.x = 6;
  console.log(p.x, q.x, both[1]!.x, p.local());
  p.up().up();
  console.log(p.x);
  const c: T = [1, 2];
  let a: T;
  let b: T;
  a = b = c;
  b[1] = 8;
  console.log(a, b, c);
  let o: { s: T; e: T } = { s: c, e: c };
  o.s = o.e = [3, 3];
  o.s[0] = 7;
  console.log(o.s, o.e);
  console.log(a, grow(a));
  let first = make();
  let second = first.clone();
  let xs = await first;
  xs.push(2);
  console.log(xs, await second);
}
`);
  same(
    out,
    "1 5 1 1\n3\n[ 1, 2 ] [ 1, 8 ] [ 1, 2 ]\n[ 7, 3 ] [ 3, 3 ]\n[ 1, 2 ] 2\n[ 1, 2 ] [ 1 ]\n",
    "each copy changed alone",
  );
});

test("a copy of a class whose base has no private field, and sorted numbers, run under Node", () => {
  runs(
    `type P = { x: i64 };

class Holds {
  p: P;
  constructor(p: P) {
    this.p = { x: p.x + 1 };
  }
}

class Sub extends Holds {
  #n: P;
  constructor(p: P) {
    super({ x: p.x });
    this.#n = { x: p.x * 2 };
  }
  grow(this: Mut<this>): void {
    this.#n.x += 1;
    this.p.x += 10;
  }
  shown(): string {
    return \`\${this.#n.x} \${this.p.x}\`;
  }
}

function main() {
  let a = new Sub({ x: 3 });
  a.grow();
  let xs = [a, new Sub({ x: 5 })];
  let part = xs.slice();
  part[0]!.grow();
  console.log(xs[0]!.shown(), part[0]!.shown());
  let ns = [10, 9, 100];
  let sorted = ns.toSorted();
  sorted[0] = 1;
  ns.sort();
  console.log(ns.join(), sorted.join(), (2).toString());
}
`,
    "7 14 8 24\n9,10,100 1,10,100 2\n",
    "a subclass's private fields",
  );
});

test("a copy of a class with private methods or accessors and no private field runs under Node", () => {
  runs(
    `class Item {
  price: i64;
  constructor(price: i64) {
    this.price = price;
  }
  #tax(): i64 {
    return this.price / 10;
  }
  get #whole(): i64 {
    return this.price + this.#tax();
  }
  static #made(price: i64): Item {
    return new Item(price);
  }
  static of(price: i64): Item {
    return Item.#made(price);
  }
  total(): i64 {
    return this.#whole;
  }
  raise(this: Mut<this>): void {
    this.price += 10;
  }
}

class Sale extends Item {
  off: i64 = 1;
  net(): i64 {
    return this.total() - this.off;
  }
}

function main() {
  let items = [Item.of(100), new Item(50)];
  items[0]!.raise();
  let dear = items.filter((i) => i.price > 60);
  dear[0]!.raise();
  console.log(items[0]!.total(), dear[0]!.total());
  const sale = new Sale(20);
  let copy = sale.clone();
  copy.off = 5;
  copy.raise();
  console.log(sale.net(), copy.net());
}
`,
    "121 132\n21 28\n",
    "private methods",
  );
});

test("take, replace and swap leave a copy made before them as it was under Node", () => {
  runs(
    `import { replace, swap, take } from "std:mem";

type P = { x: i64 };

function main() {
  let xs: P[] = [{ x: 1 }, { x: 2 }];
  const kept = xs.slice();
  let other: P = { x: 3 };
  swap(xs[1]!, other);
  other.x = 8;
  const old = replace(xs[0]!, { x: 7 });
  xs[1]!.x = 9;
  console.log(kept[0]!.x, kept[1]!.x, old.x, other.x, xs[0]!.x, xs[1]!.x);
  let held = { list: [{ x: 1 }] };
  const copy = held.list.slice();
  let taken = take(held.list);
  taken[0]!.x = 5;
  console.log(copy[0]!.x, taken[0]!.x, held.list.length);
  let a: P = { x: 1 };
  let b: P = { x: 2 };
  swap(a, b);
  a.x = 4;
  console.log(a.x, b.x);
}
`,
    "1 2 1 8 7 9\n1 5 0\n4 1\n",
    "std:mem's calls",
  );
});

test("a method that takes over a value that copies leaves its place as it was under Node", () => {
  runs(
    `@derive(Copy)
class V {
  n: i64;
  #p: i64;
  constructor(n: i64) { this.n = n; this.#p = n; }
  spent(this: Own<this>): i64 { this.n += 1; this.#p += 1; return this.n * 100 + this.#p; }
  #hid(this: Own<this>): i64 { this.#p += 5; return this.#p; }
  both(this: Own<this>): string { const a = this.#hid(); const b = this.spent(); return \`\${a} \${b} \${this.#p} \${this.n}\`; }
  twice(this: Own<this>): i64 { const a = this.spent(); return a + this.spent(); }
  self(this: Own<this>): V { return this; }
  size(this: Own<this>, k: i64 = this.n): i64 { this.n += k; return this.n; }
}
class H { v: V = new V(3); at(): Ref<V> { return this.v; } mut(this: Mut<this>): Mut<V> { return this.v; } }
function ix(): i64 { console.log("ix"); return 0; }
function pick(a: V, b: V, c: boolean): i64 { return (c ? a : b).spent(); }
function main() {
  let v = new V(1);
  const w = new V(2);
  console.log(v.both(), v.twice(), v.n);
  let h = new H();
  console.log(h.v.spent(), h.v.n, h.at().clone().spent(), h["v"].spent(), h.v["spent"](), h.v.n);
  console.log(pick(v, w, false), v.n, w.n);
  let xs = [v, w];
  console.log(xs[ix() as usize]!.spent(), xs[0]!.n);
  xs[0]!.n += 1; for (const x of xs) console.log(x.spent(), x.n);
  let s = v.self(); s.n = 50; console.log(v.n, s.n);
  console.log(v.size(), v.size(4), v.n);
  let o: V | null = v; console.log(o?.spent(), o?.n, (o ?? w).spent(), o?.n);
  console.log((v |> %.spent()), v.n);
  const g = [v, w].map((x) => x.spent()); console.log(g.join(), v.n);
  xs.forEach((x) => { x.spent(); }); console.log(xs[0]!.n);
  const f = () => v.spent(); console.log(f(), f(), v.n);
  const t: [V, i64] = [v, 1]; console.log(t[0].spent(), t[0].n);
  const { v: dv } = { v }; console.log(dv.spent(), dv.n);
  console.log((v = w).spent(), v.n, w.n);
}
`,
    "6 202 1 1 404 1\n404 3 404 404 404 3\n303 1 2\nix\n202 1\n302 2\n303 2\n1 50\n2 5 1\n202 1 202 1\n202 1\n202,303 1\n2\n202 202 1\n202 1\n202 1\n303 2 2\n",
    "each receiver",
  );
});

test("a base's and an inherited method that take over a copy, and one that throws, under Node", () => {
  runs(
    `@derive(Copy)
class V {
  n: i64;
  s: string;
  constructor(n: i64) {
    this.n = n;
    this.s = \`v\${n}\`;
  }
  spent(this: Own<this>, by: i64): string throws Error {
    this.n += by;
    this.s += "!";
    if (this.n > 5) throw new Error(this.s);
    return \`\${this.n}\${this.s}\`;
  }
}
@derive(Copy)
class W extends V {
  t: string;
  constructor(n: i64) {
    super(n);
    this.t = \`t\${n}\`;
  }
  own(this: Own<this>): string throws Error {
    const base = super.spent(1);
    this.t += "?";
    return \`\${base} \${this.n}\${this.s} \${this.t}\`;
  }
}
@derive(Copy)
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  put(this: Own<this>, v: T): T {
    this.v = v;
    return this.v;
  }
}
function main() {
  const w = new W(1);
  let v = new V(1);
  const b = new Box<string>(\`a\${v.n}\`);
  console.log(b.put("b"), b.v);
  try {
    console.log(w.spent(1), w.n, w.s, w.t);
    console.log(w.own(), w.n, w.s, w.t);
    console.log(v.spent((v.n = 3)), v.n);
    console.log(v.spent(9));
  } catch (e) {
    console.log(e.message, v.n, v.s);
  }
}
`,
    "b a1\n2v1! 1 v1 t1\n2v1! 1v1 t1? 1 v1 t1\n4v1! 3\nv1! 3 v1\n",
    "bases and errors",
  );
});

test("async and generator methods take over a copy under Node", () => {
  runs(
    `@derive(Copy)
class V { n: i64; constructor(n: i64) { this.n = n; }
  async up(this: Own<this>): Promise<i64> { this.n += 1; return this.n; }
  async *steps(this: Own<this>): AsyncGenerator<i64> { this.n += 1; yield this.n; } }
async function mk(): Promise<V> { return new V(9); }
async function main(): Promise<void> { const v = new V(1); console.log(await v.up(), v.n, await (await mk()).up()); for await (const x of v.steps()) console.log(x, v.n);
  const p = v.up(); console.log(v.n, await p, v.n); }
`,
    "2 1 10\n2 1\n1 2 1\n",
    "later runs",
  );
});

test("objects print their fields by name under Node", () => {
  runs(
    `type Q = { v: i64; up: Q | null };
type In = { z: string; a: i64; opt?: i64 };
type S = { kind: "sq"; side: f64 } | { kind: "c"; r: f64; b: boolean };
class C { zed: i64 = 1; at: In = { z: "q", a: 1 }; }
function main() {
  const q: Q = { v: 1, up: { v: 2, up: null } };
  console.log(q, [q.clone()], q.up);
  const i: In = { z: "x", a: 5 };
  console.log(i, [i.clone(), { a: 2, z: "b", opt: 3 }], { z: i.clone(), b: [i.clone()] });
  const m = new Map<string, In>([["k", i.clone()]]);
  console.log(m, new Set(["b", "a"]), new C());
  const s: S[] = [{ kind: "sq", side: 1.5 }, { r: 2.5, kind: "c", b: true }];
  console.log(s, s[0]!);
  const t: [In, i64] = [i.clone(), 1];
  console.log(t, "text", i);
  let o: In | null = i.clone(); console.log(o); o = null; console.log(o);
}
`,
    "{ up: { up: null, v: 2 }, v: 1 } [ { up: { up: null, v: 2 }, v: 1 } ] { up: null, v: 2 }\n{ a: 5, z: 'x' } [ { a: 5, z: 'x' }, { a: 2, opt: 3, z: 'b' } ] { b: [ { a: 5, z: 'x' } ], z: { a: 5, z: 'x' } }\nMap(1) { 'k' => { a: 5, z: 'x' } } Set(2) { 'b', 'a' } C { zed: 1, at: { a: 1, z: 'q' } }\n[ { kind: 'sq', side: 1.5 }, { b: true, kind: 'c', r: 2.5 } ] { kind: 'sq', side: 1.5 }\n[ { a: 5, z: 'x' }, 1 ] text { a: 5, z: 'x' }\n{ a: 5, z: 'x' }\nnull\n",
    "each object",
  );
});

test("a Map's entries change in place and group under Node", () => {
  runs(
    `type Item = { n: i64 };

function main() {
  let m = new Map<string, Item>([["a", { n: 1 }]]);
  const before = m.get("a")!;
  m.get("a")!.n = 4;
  m.update("a", (v) => {
    v.n += 1;
  });
  console.log(before.n, m.get("a")!.n, m.update("b", (v) => {
    v.n = 0;
  }));
  let lists = new Map<[i64, i64], i64[]>();
  lists.getOrInsert([1, 2], []).push(3);
  lists.getOrInsert([1, 2], [9]).push(4);
  lists.getOrInsertComputed([0, 0], (k) => [k[0] + 7]).push(8);
  console.log(lists.get([1, 2])!.join(), lists.get([0, 0])!.join(), lists.size);
  const groups = Map.groupBy([1, 2, 3, 4], (x) => (x % 2 === 0 ? "even" : "odd"));
  console.log(groups.get("even")!.join(), [...groups.keys()].join());
  console.log(Object.groupBy([1, 2, 3], (x) => (x > 1 ? "big" : "small"))["big"]!.join());
}
`,
    "1 5 false\n3,4 7,8 2\n2,4 odd,even\n2,3\n",
    "a Map's own methods",
  );
});

test("arrays and typed arrays are made with a length under Node", () => {
  runs(
    `function main() {
  const n = 3;
  let bytes = new Uint8Array(n);
  bytes[1] = 255;
  console.log(bytes, bytes.length, bytes.byteLength);
  console.log(new Float64Array(2).join(), new Int16Array([-1, 2]));
  console.log(Array.from({ length: 2 }, (_, i) => i * 2).join());
  console.log(Array.from({ length: -1 }, (_, i) => i).length);
  console.log(new Array<string>(n).fill("ab").join());
  let xs = [1];
  xs.reserve(10);
  xs.push(2);
  xs.shrinkToFit();
  console.log(xs.with(-1, 5).join(), xs.reduce((a, b) => a + b));
  const none: i64[] | undefined = undefined;
  console.log(none?.with(0, 1)?.length ?? 0, none?.reduce((a, b) => a + b) ?? 0);
}
`,
    "Uint8Array(3) [ 0, 255, 0 ] 3 3\n0,0 Int16Array(2) [ -1, 2 ]\n0,2\n0\nab,ab,ab\n1,5 3\n0 0\n",
    "arrays by length",
  );
});

test("a Record prints and lists its keys as an object does under Node", () => {
  runs(
    `type O = { b: i64; a: i64 };

class Duck {
  name = "duck";
  quack(): string {
    return "quack";
  }
}

function main() {
  let d: Record<string, O> = { z: { b: 1, a: 2 } };
  d["7"] = { b: 3, a: 4 };
  console.log(d, Object.keys(d).join(), Object.entries(d).length);
  for (const [k, v] of Object.entries(d)) console.log(k, v.a);
  for (const k in d) console.log(k);
  const e: Record<string, Record<string, i64>> = { q: { w: 1, "3": 2 } };
  console.log(e, Object.keys(e["q"]!).join());
  console.log(Object.groupBy([1, 2, 3], (x) => (x > 1 ? "big" : "small")));
  const s: Record<string, i64> = { a: 1, ...e["q"]! };
  console.log(s, Object.hasOwn(s, "w"));
  const duck = new Duck();
  console.log(Object.hasOwn(duck, "name"), Object.hasOwn(duck, "quack"));
}
`,
    "{ '7': { a: 4, b: 3 }, z: { a: 2, b: 1 } } 7,z 2\n7 4\nz 2\n7\nz\n{ q: { '3': 2, w: 1 } } 3,w\n{ small: [ 1 ], big: [ 2, 3 ] }\n{ '3': 2, a: 1, w: 1 } true\ntrue false\n",
    "a Record",
  );
});

test("a spread of an instance leaves out its private fields under Node", () => {
  runs(
    `class B { private z: i64 = 9; w: i64 = 8; zed(): i64 { return this.z; } }
class C extends B { private x: i64 = 42; y: i64 = 2; sum(): i64 { return this.x; } }
class D { #p: i64 = 1; protected q: i64 = 5; r: i64 = 3; sum(): i64 { return this.#p + this.q; } }
function pick(o: { x: i64; y: i64 }): string { return \`\${o.x} \${o.y}\`; }
function main() {
  const r = { x: 1, z: 2, ...new C() };
  console.log(r.x, r.y, r.z, pick(r));
  console.log({ ...new C() }, JSON.stringify({ ...new C() }));
  const c = new C();
  const { y, ...rest } = c;
  console.log(y, rest);
  console.log({ ...new D() });
}
`,
    '1 2 2 1 2\n{ w: 8, y: 2 } {"w":8,"y":2}\n2 { w: 8 }\n{ r: 3 }\n',
    "a spread of an instance",
  );
});

test("what a js module can't say of an array is refused", () => {
  const cases: [string, string][] = [
    [
      "const xs = [1]; console.log(xs.capacity);",
      "'capacity' is not supported",
    ],
    [
      "const r: Record<string, i64> = { a: 1 }; console.log([r]);",
      "it holds a 'Record', which is a Map there",
    ],
    [
      "console.log([new Uint8Array([1])]);",
      "it holds a typed array, which is an ordinary array there",
    ],
  ];
  for (const [body, reason] of cases) {
    const dir = scratch("fish-js-refused-");
    write(join(dir, "main.fsh"), `function main() { ${body} }\n`);
    const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
    assert(run.code === 1 && run.err.includes(reason), `stderr:\n${run.err}`);
    removed(dir);
  }
});

test("a Map keyed by a class of private fields finds each key quickly under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const out = printed(`@derive(Eq, Hash)
class K {
  #n: i64;
  constructor(n: i64) {
    this.#n = n;
  }
}

function main() {
  const start = Date.now();
  let m = new Map<K, i64>();
  for (let i = 0; i < 40000; i++) m.set(new K(i), i);
  console.log(m.size, m.get(new K(39999)) ?? -1, m.has(new K(40000)));
  console.log(Date.now() - start < 6000);
}
`);
  same(out, "40000 39999 false\ntrue\n", "each key found");
});

test("a value that is only read is not copied in a js module", () => {
  const dir = builtJs(
    `type O = { v: i64 };
function main() {
  const xs: O[] = [{ v: 1 }, { v: 2 }];
  const some = xs.filter((o) => o.v > 1);
  const m = new Map<string, O>([["a", { v: 1 }]]);
  console.log(some.length, xs.at(0)!.v, [...xs].length, m.get("a")!.v);
}
`,
    [],
  );
  const js = contents(join(dir, "main.js"));
  const body = js.slice(js.indexOf("function main("));
  assert(!body.includes("$fsh.clone"), body);
  removed(dir);
});

test("values compare and key by what they hold under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const out = printed(`@derive(Eq, Hash)
class P {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
type U = { k: "a"; at: i64[] } | string | null;

function is(a: U, b: U): boolean {
  return a === b;
}

function narrow(a: { x: i64 }, b: { x: i64 }): boolean {
  return a === b;
}

function across(a: { q: i64; r?: i64 } | null, b: { q: f64 } | null): boolean {
  return a === b;
}

function main() {
  console.log(is({ k: "a", at: [1] }, { k: "a", at: [1] }), is({ k: "a", at: [1] }, { k: "a", at: [2] }), is("a", null), is(null, null));
  const p: P | string = new P(1);
  const q: P | string = new P(1);
  console.log(p === q, p !== q);
  const wide = { x: 1, y: 2 };
  console.log(narrow(wide.clone(), { x: 1 }), narrow(wide, { x: 2 }));
  console.log(across({ q: 1 }, { q: 1.0 }), across({ q: 1, r: 3 }, { q: 1.0 }));
  const nan: f64 = 0.0 / 0.0;
  const ns: { n: f64 }[] = [{ n: nan }];
  console.log(ns.includes({ n: nan }), ns.indexOf({ n: nan }));
  let m = new Map<[i64, string], i64>([[[1, "a"], 3]]);
  m.set([1, "a"], 4);
  console.log(m.size, m.get([1, "a"]) ?? -1, m.get([2, "a"]) ?? -1, m.delete([1, "a"]), m.size);
  let s = new Set<P>();
  s.add(new P(1));
  s.add(new P(1));
  console.log(s.size, s.has(new P(1)), s.has(new P(2)));
}
`);
  same(
    out,
    "true false false true\ntrue false\ntrue false\ntrue false\ntrue -1\n1 4 -1 true 0\n1 true false\n",
    "each comparison",
  );
});

test("a missing value is held as null under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const out = printed(`type O = { a?: i64; b: string | null };
function name(v: i64 | string | null): string {
  switch (v) {
    case null:
      return "none";
    default:
      return typeof v;
  }
}

function opt(a?: i64): i64 | null {
  return a;
}

function* some(): Generator<i64 | null> {
  yield null;
}

function main() {
  const xs = [1, 2];
  const x = xs.at(5);
  const same: i64 | null = null;
  console.log(x === same, x, typeof x, name(xs.at(5)), name(xs.at(0)));
  const m = new Map<string, i64>();
  console.log(m.get("a") === same, opt() === same, xs.find((v) => v > 5) === same);
  let o: O = { a: undefined, b: null };
  console.log(o, o.a === same, JSON.stringify(o));
  let u: i64 | null;
  u = null;
  console.log(u, [u, xs.at(9)], "abc".at(9));
  for (const v of some()) console.log(v === same);
}
`);
  same(
    out,
    'true null undefined none number\ntrue true true\n{ b: null } true {"b":null}\nnull [ null, null ] null\ntrue\n',
    "each missing value",
  );
});

// What a js build of `source` says as it refuses it.
function refusal(source: string): string {
  const dir = scratch("fish-js-refused-");
  write(join(dir, "main.fsh"), source);
  const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  assert(run.code === 1, `built:\n${source}`);
  assert(!existsSync(join(dir, "main.js")), "nothing is written");
  removed(dir);
  return run.err;
}

test("a js build refuses a value whose drop runs its code", () => {
  const cases: [string, string][] = [
    [
      `class R { [Symbol.dispose]() { console.log("closed"); } }
function main() {
  const r = new R();
}
`,
      "main.fsh:3:13: error[E0803]: 'R' instances are not supported on the js target: JavaScript wouldn't run their '[Symbol.dispose]' when one goes out of scope; leave '[Symbol.dispose]' out, and call a method that cleans up",
    ],
    [
      `class B { [Symbol.dispose]() { console.log("closed"); } }
class C extends B { n = 1 }
function main() {
  console.log(new C().n);
}
`,
      "main.fsh:4:15: error[E0803]: 'B' instances are not supported on the js target",
    ],
    [
      `function* f(): Generator<i64> { try { yield 1; } finally { console.log("cleanup"); } }
function main() {
  let g = f();
  g.next();
}
`,
      "main.fsh:4:3: error[E0803]: generators with a 'finally' that are stepped with 'next()' and may be left unfinished are not supported on the js target",
    ],
    // One lent an array changes it, and one that indexes may panic.
    [
      `class A {
  constructor(public m: Mut<i64[]>) {}
  [Symbol.dispose](this: Mut<this>) { this.m = [9]; }
}
function main() {
  let xs = [1];
  { const a = new A(xs); }
  console.log(xs);
}
`,
      "main.fsh:7:15: error[E0803]: 'A' instances are not supported",
    ],
    [
      `class A {
  n = 0; xs: i64[] = [];
  [Symbol.dispose](this: Mut<this>) { this.n = this.xs[3]; }
}
function main() { const a = new A(); }
`,
      "main.fsh:5:29: error[E0803]: 'A' instances are not supported",
    ],
  ];
  for (const [source, wanted] of cases) {
    const said = refusal(source);
    assert(said.includes(wanted), `wanted ${wanted}\nin ${said}`);
  }
});

const closing = `function* g(n: i64): Generator<i64> {
  try { yield n; yield n + 1; } finally { console.log("closed", n); }
}
function fails(n: i64): void throws Error { if (n > 0) throw new Error("no"); }
`;

test("a js build refuses a generator that a way out of its scope leaves unclosed", () => {
  const cases = [
    "function f(k: i64) { let a = g(1); a.next(); if (k > 0) return; a.return(); }",
    "function f(k: i64) { let a = g(1); a.next(); if (k > 0) { a.return(); } }",
    "function f(k: i64) throws Error { let a = g(1); a.next(); fails(k); a.return(); }",
    "function f(k: i64) { let a = g(1); a.return(); a = g(k); a.next(); }",
    "function f(k: i64) { let a = g(1); a.return(); if (k > 0) a = g(k); a.next(); }",
    "function f(k: i64) { let a = g(1); a.next(); a = g(k); a.return(); }",
    "function f(k: i64) { for (let i: i64 = 0; i < 2; i++) { let a = g(i); a.next(); if (i === k) continue; a.return(); } }",
    "function f(k: i64) { { let a = g(k); a.next(); } let a = g(2); a.next(); a.return(); }",
    "function f(k: i64) throws Error { let a = g(1); a.next(); fails(k); try { a.next(); } finally { a.return(); } }",
    "function f(k: i64) { let a = g(k); const s = () => { a.next(); }; s(); }",
  ];
  for (const source of cases) {
    const said = refusal(
      source.includes("throws")
        ? `${closing}${source}\nfunction main() { try { f(1); } catch (e) {} }\n`
        : `${closing}${source}\nfunction main() { f(1); }\n`,
    );
    assert(
      said.includes("generators with a 'finally' that are stepped"),
      `${source}\nin ${said}`,
    );
  }
});

test("a js build closes generators and ends Promises early as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `${closing}function plain() { let a = g(1); a.next(); for (const x of [1, 2]) { if (x === 2) break; } a.return(); a.next(); if (a.next().done === true) return; }
function tried(k: i64): void throws Error { let a = g(k); try { a.next(); fails(k); } finally { a.return(); } }
function looped() { let a = g(4); a.next(); for (const x of a) console.log(x); }
async function one(n: i64): Promise<i64> throws Error {
  if (n === 1) throw new Error("one");
  console.log("ran", n);
  return n;
}
async function logged(n: i64): Promise<i64> { console.log("logged", n); return n; }
async function slow(): Promise<i64> { await sleep(30); return 7; }
async function late(): Promise<i64> throws Error { await sleep(1); throw new Error("late"); }
async function main() {
  plain();
  try { tried(3); } catch (e) { console.log(e.message); }
  looped();
  try { await Promise.all([one(0), one(1), one(2)]); } catch (e) { console.log(e.message); }
  try { await Promise.all([late(), slow()]); } catch (e) { console.log(e.message); }
  console.log(await Promise.race([logged(1), logged(2)]));
  const first = logged(5);
  const again = first.clone();
  console.log(await first, await again);
  console.log(await Promise.any([one(1), logged(3), logged(4)]));
  try { await Promise.any([one(1), one(1)]); } catch (e) { console.log(e instanceof AggregateError, e.errors.length); }
  console.log((255).toString(16), parseInt("9007199254740992") ?? 0, parseInt("0x20000000000000") ?? 0);
  console.log(parseInt("9223372036854775808") ?? "none", parseInt("-10000000000000000") ?? "none");
  console.log(parseInt("9007199254740993") ?? "none");
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(
    ran.out,
    "closed 1\nclosed 3\nno\n5\nclosed 4\nran 0\none\nlate\nlogged 1\n1\nlogged 5\nlogged 5\n5 5\nlogged 3\n3\ntrue 2\nff 9007199254740992 9007199254740992\nnone -10000000000000000\n",
    `node's output, with stderr ${ran.err}`,
  );
  assert(
    ran.code === 101 && ran.err.includes("past 2^53 - 1"),
    `a rounded integer: ${ran.code} ${ran.err}`,
  );
  removed(dir);
});

test("a js build refuses a name only the native runtime has", () => {
  const cases: [string, string][] = [
    [
      `async function f(): Promise<i64> { return 1; }
async function main() {
  console.log(await spawn(f()));
}
`,
      "main.fsh:3:21: error[E0803]: uses of 'spawn', which JavaScript has no match for, are not supported on the js target yet",
    ],
    [
      `function main() {
  const s = shared({ n: 1 });
  console.log(s.n);
}
`,
      "error[E0803]: uses of 'shared'",
    ],
    [
      `import { format } from "std:util";
function main() {
  console.log(format("%s is %d", "a", 3));
}
`,
      "main.fsh:3:15: error[E0803]: uses of 'format'",
    ],
  ];
  for (const [source, wanted] of cases) {
    const said = refusal(source);
    assert(said.includes(wanted), `wanted ${wanted}\nin ${said}`);
  }
});

const LEAVING = `import { TimeoutError, withTimeout } from "std:async";
async function a(n: i64): Promise<i64> throws Error {
  await sleep(1);
  if (n > 1) throw new Error("a failed");
  return n;
}
async function b(ms: i64): Promise<i64> throws Error {
  try {
    await sleep(ms);
    console.log("b goes on");
    throw new Error("b failed late");
  } finally {
    console.log("b ends");
  }
}
async function first<T>(x: Promise<T>, y: Promise<T>): Promise<T> {
  return await Promise.race([same<T>(x), same<T>(y)]);
}
async function same<T>(x: Promise<T>): Promise<T> { return await x; }
async function say(s: string, ms: i64): Promise<string> { await sleep(ms); return s; }
async function num(n: i64, ms: i64): Promise<i64> { await sleep(ms); return n; }
async function main(): Promise<void> throws TimeoutError {
  try { await Promise.all([a(2), b(20)]); } catch (e) { console.log("caught", e.message); }
  try { await withTimeout(num(1, 30), 2); } catch (e) { console.log(e.message); }
  // fish-ignore-next-line unstopped
  console.log(await withTimeout(num(5, 1), 50));
  console.log(await first(num(1, 1), num(2, 5)), await first(say("x", 5), say("y", 1)));
  console.log(await Promise.race([num(3, 1), sleep(100)]) !== undefined);
  const [p, q] = await Promise.all([num(6, 2), num(7, 1)]); console.log(p, q);
  await Promise.allSettled([num(8, 2)]);
  console.log("done");
}
`;

// The places and codes of the warnings a build printed.
function warnedAt(said: string): string {
  return [...said.matchAll(/main\.fsh:(\d+:\d+): warning\[(W\d+)\]/g)]
    .map((m) => `${m[1]!} ${m[2]!}`)
    .join("\n");
}

test("a js build warns once at each call that leaves functions running", () => {
  const dir = scratch("fish-js-");
  write(join(dir, "main.fsh"), LEAVING);
  const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  assert(run.code === 0, run.err);
  same(
    warnedAt(run.err),
    "17:16 W0023\n23:15 W0023\n24:15 W0023",
    `the warnings of ${run.err}`,
  );
  assert(
    run.err.includes(
      "once 'withTimeout' stops waiting for a function it was given, JavaScript lets that function run to its end",
    ),
    run.err,
  );
  same(
    warnedAt(fishc(dir, ["check", "main.fsh"]).err),
    "",
    "a native check's warnings",
  );
  write(
    join(dir, "main.fsh"),
    `async function f(): Promise<i64> { await sleep(1); console.log("f"); return 1; }
@allow("W0023") async function race(): Promise<i64> { return await Promise.race([f(), f()]); }
async function main() {
  // fish-ignore-next-line unstopped
  console.log(await race());
}
`,
  );
  const quiet = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  same(warnedAt(quiet.err), "4:3 W0009", `the warnings of ${quiet.err}`);
  removed(dir);
});

test("a function a js module leaves running ends quietly, its finally run, under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = scratch("fish-js-");
  write(join(dir, "main.fsh"), LEAVING.replace("b(20)", "b(300)"));
  const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  assert(run.code === 0, run.err);
  const ran = node(dir, "main.js");
  same(
    ran.out,
    "caught a failed\nPromise timed out after 2 milliseconds\n5\n1 y\ntrue\n6 7\ndone\nb goes on\nb ends\n",
    `node's output, with stderr ${ran.err}`,
  );
  same(ran.err, "", "node's stderr");
  assert(ran.code === 0, `exited with ${ran.code}`);
  removed(dir);
});

test("a js module runs generators, async calls and errors as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `class Low { constructor(public code: i64) {} }
class High implements From<Low> {
  constructor(public status: i64) {}
  static from(e: Low): High { return new High(e.code + 1); }
}
function* ask(): Generator<string, void, string> {
  const said = yield "1";
  console.log("got", said);
}
function* outer(): Generator<string, void, string> { yield* ask(); }
async function body(): Promise<i64> { console.log("body"); await yieldNow(); return 1; }
async function never(): Promise<void> { console.log("never"); }
function low(): i64 throws Low { throw new Low(7); }
function high(): i64 throws High { return low(); }
async function late(): Promise<i64> throws Low { await sleep(1); throw new Low(1); }
async function later(): Promise<i64> throws High { return await late(); }
async function counted(): Promise<i64> { console.log("made"); await sleep(1); return 2; }
const start = await counted();
async function main(): Promise<i32> {
  let g = outer();
  g.next();
  g.next("x");
  const p = body();
  const _q = never();
  console.log("main");
  console.log(await p, start);
  try { high(); } catch (e) { console.log(e.status); }
  try { await later(); } catch (e) { console.log(e.status); }
  return 3;
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(
    ran.out,
    "made\ngot x\nmain\nbody\n1 2\n8\n2\n",
    `node's output, with stderr ${ran.err}`,
  );
  assert(ran.code === 3, `exited with ${ran.code}, not main's result`);
  removed(dir);
});

const converting = `class Low { constructor(public n: i64) {} }
class High extends Error implements From<Low> {
  constructor(m: string) { super(m); }
  static from(l: Low): High { return new High(\`high \${l.n}\`); }
}
function low(n: i64): i64 throws Low { if (n > 1) throw new Low(n); return n; }
`;

test("a js module converts an error with from wherever native does, under Node", () => {
  runs(
    `${converting}class Box {
  v: i64 = 0;
  get g(): i64 throws Low { return low(this.v); }
  set g(n: i64) throws Low { this.v = low(n); }
  get next(): Box throws Low { low(this.v); return new Box(); }
  *[Symbol.iterator](): Generator<i64> throws Low { yield 4; low(5); }
}
function* gen(): Generator<i64> throws Low { yield 1; low(6); }
async function* later(): AsyncGenerator<i64> throws Low { yield 1; await sleep(1); low(7); }
function read(b: Ref<Box>): i64 throws High { return b.g; }
function chain(b: Ref<Box>): i64 throws High { return b.next.g; }
function write(b: Mut<Box>): void throws High { b.g = 3; }
function add(b: Mut<Box>): void throws High { b.g += 9; }
function step(b: Mut<Box>): void throws High { b.g++; }
function loop(): void throws High { for (const x of gen()) console.log(x); }
function own(b: Ref<Box>): void throws High { for (const x of b) console.log(x); }
function body(): void throws High { for (const x of gen()) throw new High(\`body \${x}\`); }
function* deleg(): Generator<i64> throws High { yield* gen(); }
function nested(n: i64): i64 throws High { return low(low(n) * 8); }
function thrown(n: i64 | null): i64 throws High { return low(n ?? throw new High("direct")); }
function* asks(): Generator<i64, void, i64> throws High { console.log(low(yield 1)); low(yield 2); }
async function each(): Promise<void> throws High { for await (const x of later()) console.log(x); }
function told(b: Mut<Box>, f: (b: Mut<Box>) => void throws High): void {
  try { f(b); console.log("ran"); } catch (e) { console.log(e.message); }
}
async function main() {
  let b = new Box();
  told(b, (b) => { console.log(read(b), chain(b)); });
  told(b, (b) => write(b));
  told(b, (b) => add(b));
  b.v = 1;
  told(b, (b) => step(b));
  b.v = 2;
  told(b, (b) => { read(b); });
  told(b, (b) => { chain(b); });
  told(b, (_) => loop());
  told(b, (b) => own(b));
  told(b, (_) => body());
  told(b, (_) => { for (const x of deleg()) console.log(x); });
  told(b, (_) => { nested(1); });
  told(b, (_) => { nested(3); });
  told(b, (_) => { thrown(null); });
  told(b, (_) => { let a = asks(); a.next(0); a.next(1); a.next(8); });
  try { await each(); } catch (e) { console.log(e.message); }
}
`,
    "0 0\nran\nhigh 3\nhigh 9\nhigh 2\nhigh 2\nhigh 2\n1\nhigh 6\n4\nhigh 5\nbody 1\n1\nhigh 6\nhigh 8\nhigh 3\ndirect\n1\nhigh 8\n1\nhigh 7\n",
    "where from converts",
  );
  const said = refusal(
    `${converting}class Box { get g(): i64 throws Low { return 1; } set g(n: i64) throws High { throw new High("set"); } }
function add(b: Mut<Box>): void throws High { b.g += 1; }
function main() { let b = new Box(); try { add(b); } catch (e) { console.log(e.message); } }
`,
  );
  assert(said.includes("getter and setter throw different errors"), said);
});

test("a panic in a js module runs no finally and nothing keeps it, under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const cases: [string, string][] = [
    [
      `function f(i: usize): i64 { try { return [1][i]; } finally { console.log("ran"); return 5; } }
function main() { console.log(f(1)); }`,
      "",
    ],
    [
      `function main() { const xs = [1]; for (let i: usize = 0; i < 3; i++) { try { console.log(xs[i]); } finally { continue; } } console.log("end"); }`,
      "1\n",
    ],
    [
      `function* g(): Generator<usize> { try { yield 1; } finally { console.log("closed"); } }
function main() { const xs = [1]; for (const i of g()) console.log(xs[i]); }`,
      "closed\n",
    ],
    [
      `async function at(xs: i64[], i: usize): Promise<i64> { await sleep(1); return xs[i]; }
async function ok(): Promise<i64> { await sleep(20); return 7; }
// fish-ignore-next-line unstopped
async function main() { console.log(await Promise.any([at([1], 3), ok()])); }`,
      "",
    ],
    [
      `async function at(xs: i64[], i: usize): Promise<i64> { await sleep(1); return xs[i]; }
async function main() { await Promise.allSettled([at([1], 3)]); console.log("settled"); }`,
      "",
    ],
  ];
  for (const [source, wanted] of cases) {
    const dir = builtJs(`${source}\n`, []);
    const ran = node(dir, "main.js");
    same(ran.out, wanted, source);
    assert(
      ran.code === 101 && ran.err.includes("index out of bounds"),
      `${source}\nended with ${ran.code}: ${ran.err}`,
    );
    removed(dir);
  }
  // A library's caller may catch a panic and go on, and later calls run each `finally`.
  const dir = scratch("fish-js-lib-");
  write(
    join(dir, "lib.fsh"),
    'export function share(n: i64, by: i64): i64 { try { return n / by; } finally { console.log("read"); } }\n',
  );
  const run = fishc(dir, ["build", "lib.fsh", "--target", "js", "--lib"]);
  same(run.err, "", "the library build's stderr");
  write(join(dir, "package.json"), '{ "type": "module" }\n');
  write(
    join(dir, "use.js"),
    'import { share } from "./lib.js";\ntry { share(1, 0); } catch (e) { console.log("caught"); }\nconsole.log(share(1, 1));\n',
  );
  same(node(dir, "use.js").out, "caught\nread\n1\n", "a library's finally");
  removed(dir);
});

test("a js module has only the runtime helpers it uses", () => {
  const dir = builtJs(`function main() { console.log("hello"); }\n`, []);
  const js = contents(join(dir, "main.js"));
  for (const name of ["viaAsync", "lent", "Inner", "panic("])
    assert(!js.includes(name), `${name} in ${js}`);
  assert(js.length < 3500, `${js.length} bytes`);
  removed(dir);
});

test("a js build takes a generator with a finally that a while loop steps to its end", () => {
  runs(
    `${closing.split("function fails")[0]!}function main() {
  let a = g(1);
  let r = a.next();
  while (r.done === false) { console.log(r.value); r = a.next(); }
  let b = g(5);
  let n = 0;
  for (let s = b.next(); !s.done; s = b.next()) n++;
  console.log(n);
  console.log(parseInt("-0"));
}
`,
    "1\n2\nclosed 1\nclosed 5\n2\n0\n",
    "generators stepped to their end",
  );
  for (const body of [
    "if (r.value === 1) break; r = a.next();",
    "r = c.next();",
    "if (r.value === 1) return; r = a.next();",
  ]) {
    const said = refusal(
      `${closing}function main() { let c = g(3); let a = g(1); let r = a.next(); while (r.done === false) { ${body} } c.return(); }\n`,
    );
    assert(
      said.includes("generators with a 'finally' that are stepped"),
      `${body}\nin ${said}`,
    );
  }
});

test("a js build gives no warning where a failing call ends before the next starts", () => {
  const dir = scratch("fish-js-");
  write(
    join(dir, "main.fsh"),
    `async function valid(n: i64): Promise<void> throws string { if (n < 0) throw "negative"; }
async function save(n: i64): Promise<void> { await sleep(1); console.log("saved", n); }
async function main() {
  try { await Promise.all([valid(-1), save(1)]); } catch (e) { console.log(e); }
  try { await Promise.all([save(2), valid(-1)]); } catch (e) { console.log(e); }
}
`,
  );
  const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  same(warnedAt(run.err), "5:15 W0023", `the warnings of ${run.err}`);
  removed(dir);
});

test("a js module ends on an error nothing catches as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const cases: [string, i64, string][] = [
    [
      `async function late(): Promise<void> throws Error { await sleep(1); throw new Error("no"); }
async function main(): Promise<void> throws Error { await late(); }
`,
      1,
      "Error: [Error: no]",
    ],
    [`function main() throws i64 { throw 7; }\n`, 1, "Error: 7"],
    [
      `async function port(): Promise<i64> throws Error { await sleep(1); throw new Error("no port"); }
const at = await port();
function main() { console.log(at); }
`,
      101,
      "uncaught error at start-up: [Error: no port]",
    ],
  ];
  for (const [source, code, wanted] of cases) {
    const dir = builtJs(source, []);
    const ran = node(dir, "main.js");
    assert(ran.code === code, `exited with ${ran.code}, not ${code}`);
    assert(ran.err.includes(wanted), `wanted ${wanted}\nin ${ran.err}`);
    removed(dir);
  }
});

test("a js module compares, counts and parses as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `class Quiet { n = 1; [Symbol.dispose](this: Mut<this>) { this.n = 0; } }
class Point { x = 1; get y(): i64 { return 2; } }
function id<T>(x: T): T { return x; }
function isB(v: "a" | "b"): v is "b" { return v === "b"; }
function told(v: "b"): string { return "only " + v; }
function only<T extends "a" | "b">(v: T): string { return isB(v) ? told(v) : "o"; }
type Held = { a: i64; b: string | null };
function main() {
  const f = id;
  const held: Held = { a: f(1), b: null };
  console.log(f("f"), "b" in held);
  function down(n: i64): i64 { return n > 0 ? down(n - 1) : n; }
  console.log(down(3), Error.isError(new AggregateError([1])));
  console.log(only<"a">("a"), only<"b">("b"));
  const nan = 0.0 / 0.0;
  console.log(Object.is(nan, nan), Object.is(0.0, -0.0));
  console.log(Object.hasOwn(new Point(), "x"), Object.hasOwn(new Point(), "y"));
  let xs = new Array<i64>(3).fill(2);
  xs.reserve(4);
  console.log(xs.join(), new Map([["a", 1]]).keys().join());
  console.log(parseInt("99999999999999999999") ?? "none");
  console.log(new Quiet().n);
  const none: i64[] = [];
  console.log(Math.max(...none));
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(
    ran.out,
    "f true\n0 true\no only b\ntrue false\ntrue false\n2,2,2 a\nnone\n1\n",
    `node's output, with stderr ${ran.err}`,
  );
  assert(
    ran.code === 101 && ran.err.includes("'Math.max' of no numbers"),
    `an empty maximum: ${ran.code} ${ran.err}`,
  );
  removed(dir);
});

test("a js module prints each argument as it is before the next one runs under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `class C { n: i64; constructor(n: i64) { this.n = n; } }
type O = { c: C };
type U = { u: C | null };
function one(o: Mut<O>): i64 { o.c.n = 50; return 0; }
function many(o: Mut<{ cs: C[] }>): i64 { o.cs[0]!.n = 50; return 0; }
function maybe(o: Mut<U>): i64 { if (o.u !== null) o.u.n = 50; return 0; }
function keyed(m: Mut<Map<string, O>>): i64 { m.update("a", (o) => { o.c.n = 50; }); return 0; }
function listed(xs: Mut<C[]>): i64 { xs[0]!.n = 50; return 0; }
function named(r: Mut<Record<string, C>>): i64 { r["a"] = new C(50); return 0; }
class Log { n: i64 = 1; next(this: Mut<this>): i64 { this.n++; return this.n; } }
class S { log: Log = new Log(); n: i64 = 1; }
function main() {
  let o: O = { c: new C(1) };
  console.log(o, one(o), o);
  let cs = { cs: [new C(1)] };
  console.log(cs, many(cs), cs);
  let u: U = { u: new C(1) };
  console.log(u, maybe(u), u);
  let m = new Map<string, O>([["a", { c: new C(1) }]]);
  console.log(m, keyed(m), m);
  let xs = [new C(1)];
  console.log(...xs, xs, listed(xs), xs);
  let r: Record<string, C> = { a: new C(1) };
  console.log(r, named(r), r);
  let s = new S();
  console.log(s, s.log.next(), s);
  const long = { xs: Array.from({ length: 103 }, (_, i) => i) };
  console.log(long);
  const json = "%j";
  type Unsorted = { z: i64; a: i64 };
  const unsorted: Unsorted = { z: 1, a: 2 };
  const record: Record<string, Unsorted> = { b: { z: 3, a: 4 } };
  console.log("%s %j %d", "x", [unsorted.clone()], 3);
  console.log("%j", record);
  console.log(json, unsorted);
  console.log(json, long);
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  const [before, after] = ["C { n: 1 }", "C { n: 50 }"];
  const lines = [
    `{ c: ${before} } 0 { c: ${after} }`,
    `{ cs: [ ${before} ] } 0 { cs: [ ${after} ] }`,
    `{ u: ${before} } 0 { u: ${after} }`,
    `Map(1) { 'a' => { c: ${before} } } 0 Map(1) { 'a' => { c: ${after} } }`,
    `${before} [ ${before} ] 0 [ ${after} ]`,
    `{ a: ${before} } 0 { a: ${after} }`,
    "S { log: Log { n: 1 }, n: 1 } 2 S { log: Log { n: 2 }, n: 1 }",
  ];
  assert(
    ran.out.startsWith(`${lines.join("\n")}\n`),
    `each value as it was: ${ran.out}${ran.err}`,
  );
  assert(ran.out.includes("\n     0,  1,  2,"), `numbers lined up: ${ran.out}`);
  assert(ran.out.includes("... 3 more items"), `the end of ${ran.out}`);
  assert(
    ran.out.includes(
      '\nx [{"z":1,"a":2}] 3\n{"b":{"z":3,"a":4}}\n{"z":1,"a":2}\n',
    ),
    `JSON in the order written: ${ran.out}`,
  );
  assert(ran.out.endsWith(",101,102]}\n"), `the JSON at the end of ${ran.out}`);
  removed(dir);
});

test("a js module prints a 'Record' that may be missing under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `function main() {
  const m = new Map<string, Record<string, i64>>([["a", { x: 1 }]]);
  console.log(m.get("a"), m.get("b"));
  const none: Record<string, i64> | null = null;
  console.log(none);
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(ran.out, "{ x: 1 } null\nnull\n", `node's output, with ${ran.err}`);
  removed(dir);
});

test("a js module names, makes and prints values as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `class Lead { id: i64 = 0; label(): string { return \`lead \${this.id}\`; } }
class Team { size: i64 = 0; lead: Lead = new Lead(); }
class Coded extends Error { code: i64; constructor(m: string, code: i64) { super(m); this.code = code; } }
class Box<T> { v: T; constructor(v: T) { this.v = v; } }
class Item { id: i64; count: i64 = 0; hint?: string; constructor(id: i64) { this.id = id; } }
type Part = { a?: i64; b: i64 | null };
class Held { a: { k: \`a\${string}\`; o?: i64 } = { k: "abc" }; }
class Kept extends Held { b: { r: string & MinLength<2>; o?: i64 } = { r: "de" as string & MinLength<2> }; }
function hides(k: i64): void {
  function Item(n: i64): i64 { return n <= 0 ? 0 : Item(n - 1) + 1; }
  function Lead(n: i64): i64 { return n + k; }
  console.log(Item(4), [1, 2].map((x) => Item(x)), Lead(1));
}
interface Named { label(): string; }
class Tag { n: string; constructor(n: string) { this.n = n; } label(): string { return this.n; } clone(): Tag { return new Tag(\`copy of \${this.n}\`); } }
function small(v: u8 | u64): v is u8 { return typeof v === "number"; }
function sized(v: u8 | u64): string { return small(v) ? \`small \${v + 1}\` : "big"; }
function later(f?: () => void): void { f?.(); }
function coded(): void throws Coded { throw new Coded("no", 404); }
async function main() {
  const team: Team = { lead: { id: 9 }, size: 2 };
  console.log(team.lead.label(), team);
  const teams: Team[] = [{ size: 1, lead: { id: 3 } }];
  console.log(teams[0]!.lead.label());
  try { coded(); } catch ({ message, code }) { console.log(message, code); }
  const x = [5, 6];
  for (const [i, x] of x.entries()) console.log(i, x);
  { const x = [7].map((x) => x + 1); console.log(x); }
  const Map = 3; const Object = "o";
  console.log(Map, Object, Array.from([1, 2]));
  try { throw new Error("w"); } catch (Error) { console.log(Error.message); }
  console.log(new Error(""), { e: new Coded("m", 1) });
  console.log(new Error("w", { cause: new Coded("root", 2) }));
  console.log(new Box(1), new Box("a"), new Item(1));
  const part: Part = { b: null };
  const most: u64 = 18446744073709551615;
  const wide: { w: u64 | string; n: bigint } = { w: most, n: 5n };
  console.log(part, wide);
  console.log(sized(2 as u64), sized(2 as u8));
  const t: Dyn<Named> = new Tag("a");
  console.log(t.clone().label());
  console.log(new Held(), new Kept());
  hides(3);
  later(async () => { console.log("started"); });
  later();
  await sleep(1);
  const sorted = [3, 1, 2].sort((a, b) => { console.log(a, b); return a - b; });
  console.log(sorted);
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  const lines = [
    "lead 9 Team { size: 2, lead: Lead { id: 9 } }",
    "lead 3",
    "no 404",
    "0 5",
    "1 6",
    "[ 8 ]",
    "3 o [ 1, 2 ]",
    "w",
    "[Error] { e: [Coded [Error]: m] { code: 1 } }",
    "[Error: w] { [cause]: [Coded [Error]: root] { code: 2 } }",
    "Box { v: 1 } Box { v: 'a' } Item { id: 1, count: 0 }",
    "{ b: null } { n: 5n, w: 18446744073709551615 }",
    "small 3 small 3",
    "copy of a",
    "Held { a: { k: 'abc' } } Kept { a: { k: 'abc' }, b: { r: 'de' } }",
    "4 [ 1, 2 ] 4",
    "started",
    "1 3",
    "2 3",
    "2 1",
    "[ 1, 2, 3 ]",
  ];
  same(
    ran.out,
    `${lines.join("\n")}\n`,
    `node's output, with stderr ${ran.err}`,
  );
  removed(dir);
});

test("a js module rounds and prints an f32 as one under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `function third(x: f32): f32 { return x / 3; }
function main() {
  let s: f32 = 0;
  for (let i = 0; i < 10; i++) { s += 0.1; }
  console.log(s, \`\${s}\`, "s" + third(2), String(third(1)), third(1).toString());
  let xs: f32[] = [0.1, 0.7];
  xs[0]! += 0.2;
  let o: { f: f32; g: f64 } = { f: 0.1, g: 0.1 };
  o.f *= 3; o.f++; o.g *= 3;
  console.log(xs, xs.join("|"), o, new Map<f32, f32[]>([[0.1, [0.2]]]));
  const big: f32 = 16777216;
  console.log(big + 1, (0.1 as f32) === 0.1, s as f64);
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  const lines = [
    "1.0000001 1.0000001 s0.6666667 0.33333334 0.33333334",
    "[ 0.3, 0.7 ] 0.3|0.7 { f: 1.3, g: 0.30000000000000004 } Map(1) { 0.1 => [ 0.2 ] }",
    "16777216 true 1.0000001192092896",
  ];
  same(
    ran.out,
    `${lines.join("\n")}\n`,
    `node's output, with stderr ${ran.err}`,
  );
  removed(dir);
});

test("a js module tells a u64 from a bigint with typeof as the native build does under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const cases: [string, string][] = [
    [
      `function isNum(v: Ref<unknown>): v is number { return typeof v === "number"; }
function kind(v: u64 | string): string { return typeof v === "number" ? \`number \${v}\` : "string"; }
function told(v: u64 | string): string { return isNum(v) ? \`\${v} \${v / 2}\` : "no"; }
function main() {
  console.log(kind(5 as u64), kind("a"), told(5 as u64), told("a"));
  const x: unknown = 7 as u64;
  console.log(typeof x);
}
`,
      "number 5 string 5 2 no\nnumber\n",
    ],
    [
      `function kind(v: bigint | string): string { return typeof v; }
function main() { console.log(kind(5n), kind("a")); }
`,
      "bigint string\n",
    ],
  ];
  for (const [source, wanted] of cases) {
    const dir = builtJs(source, []);
    const ran = node(dir, "main.js");
    same(ran.out, wanted, `node's output, with stderr ${ran.err}`);
    removed(dir);
  }
  const both =
    refusal(`function kind(v: Ref<unknown>): string { return typeof v; }
function main() { console.log(kind(5n), kind(5 as u64)); }
`);
  assert(both.includes("may be a 'bigint' or an integer"), both);
  const dir = builtJs(
    `function known(v: Ref<unknown>): v is number | string { return typeof v === "number" || typeof v === "string"; }
function over(v: i64 | string, m: i64) { if (known(v)) return () => typeof v === "number" && v > m; return () => false; }
function main() { console.log(over(3, 4)()); }
`,
    [],
  );
  const ran = node(dir, "main.js");
  assert(
    ran.out === "false\n" ||
      (ran.code === 101 && ran.err.includes("it holds a 'i64'")),
    `3 > 4 under Node: ${ran.out}${ran.err}`,
  );
  removed(dir);
});

test("a js build clones an optional closure or Dyn that is null", () => {
  const dir = builtJs(
    `interface Sized { size(): i64; }
class Text {
  n: i64;
  constructor(n: i64) { this.n = n; }
  size(): i64 { return this.n; }
  clone(): Text { console.log("own"); return new Text(this.n); }
}
function made(n: i64): () => i64 { return () => n; }
function add(n: i64): (() => i64) | null { return n > 0 ? made(n) : null; }
function text(n: i64): Dyn<Sized> | null { return n > 0 ? new Text(n) : null; }
function main() {
  const f = add(0)?.clone() ?? made(9);
  const g = add(4)?.clone() ?? made(9);
  console.log(f(), g());
  console.log(text(0)?.clone()?.size() ?? 0, text(5)?.clone()?.size() ?? 0);
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(ran.out, "9 4\nown\n0 5\n", `node's output, with stderr ${ran.err}`);
  removed(dir);
});

// `source` built as a library, with what `use` prints of it, imported as `m`, under Node, and the
// `.d.ts` lines `lines` among its declarations.
function exportsAs(
  source: string,
  lines: string[],
  use: string,
  out: string,
): void {
  const dir = builtJs(source, ["--lib"]);
  const dts = contents(join(dir, "main.d.ts"));
  for (const line of lines)
    assert(dts.includes(line), `'${line}' in the declarations:\n${dts}`);
  if (nodeReady()) {
    write(join(dir, "package.json"), '{ "type": "module" }\n');
    write(join(dir, "use.js"), `import * as m from "./main.js";\n${use}\n`);
    const ran = node(dir, "use.js");
    same(ran.err, "", "node's stderr");
    same(ran.out, out, "what the module's exports give");
  }
  removed(dir);
}

test("a js module exports functions taking objects and callbacks, typed in its .d.ts", () => {
  exportsAs(
    `type P = { x: i64; y: i64 };
type Options = { name: string; loud?: boolean };
export function sum(p: P): i64 { return p.x + p.y; }
export function twice(n: i64): i64 { return n * 2; }
export function greet(o: Options): string { return o.name + (o.loud ?? false ? "!" : "."); }
export function move(p: Mut<P>, by: i64 = 1): void { p.x += by; }
export function area({ x, y }: P): i64 { return x * y; }
export function each(p: Ref<P>, f: (n: i64) => i64): i64[] { return [f(p.x), f(p.y)]; }
export async function later(p: P): Promise<i64> { return p.x; }
export function* parts(p: P): Generator<i64> { yield p.x; yield p.y; }
export function wide(): i64 {
  const w = { x: 1, y: 2, z: 3 };
  return sum(w) + sum({ x: 1, y: 1 });
}
`,
    [
      "export declare function sum(p: { x: number; y: number }): number;",
      "export declare function greet(o: { loud?: ",
      "export declare function move(p: { x: number; y: number }, by?: ",
      "export declare function area(arg0: { x: number; y: number }): number;",
      "f: ((arg0: number) => number)): number[];",
      "export declare function later(p: { x: number; y: number }): Promise<number>;",
      "): Generator<number, void, unknown>;",
    ],
    `const p = { x: 3, y: 4 };
m.move(p);
m.move(p, 2);
console.log(m.sum(p), m.twice(2), m.greet({ name: "a" }), m.greet({ name: "b", loud: true }), m.area(p));
console.log(m.each(p, (n) => n + 1), await m.later(p), [...m.parts(p)], m.wide());`,
    "10 4 a. b! 24\n[ 7, 5 ] 6 [ 6, 4 ] 5\n",
  );
});

test("a js module exports classes, with their static members and the overrides below them", () => {
  exportsAs(
    `type P = { x: i64; y: i64 };
type W = { x: i64; y: i64; z: i64 };
export class A {
  base: i64;
  static readonly LIMIT: i64 = 7;
  constructor(p: P) { this.base = p.x; }
  static of(n: i64, by?: i64): A { return new A({ x: n * (by ?? 1), y: 0 }); }
  name(p: P): string { return "a" + p.x; }
  get double(): i64 { return this.base * 2; }
  set double(v: i64) { this.base = v / 2; }
}
class B extends A {
  constructor(p: P) { super(p); }
  override name(p: P): string { return "b" + p.x; }
  only(p: P): i64 { return p.x + this.base; }
}
export function made(): B { return new B({ x: 4, y: 1 }); }
export function wide(b: Ref<B>): i64 {
  const w: W = { x: 5, y: 1, z: 2 };
  return b.only(w);
}
export function named(a: Ref<A>): string {
  const p: P = { x: 5, y: 1 };
  return a.name(p);
}
`,
    [
      "export declare class A {",
      "  base: number;",
      "  static readonly LIMIT: number;",
      "  constructor(p: { x: number; y: number });",
      "  static of(n: number, by?: ",
      "  name(p: { x: number; y: number }): string;",
      "  get double(): number;",
      "  set double(v: number);",
      "declare class B extends A {",
      "  only(p: { x: number; y: number }): number;",
    ],
    `const a = new m.A({ x: 3, y: 1 });
a.double = 10;
console.log(a.base, a.double, a.name({ x: 1, y: 2 }), m.A.LIMIT, m.A.of(3).base, m.A.of(3, 2).base);
class Mine extends m.A {}
const p = { x: 2, y: 0 };
console.log(m.made().name(p), m.named(m.made()), m.named(a), m.made().only(p), m.wide(m.made()), m.made() instanceof m.A, new Mine(p).base);`,
    "5 10 a1 7 3 6\nb2 b5 a5 6 9 true 2\n",
  );
});

test("a js module exports consts, enums, namespaces, defaults and renamed exports", () => {
  exportsAs(
    `export type Tree = { v: i64; kids: Tree[] };
type Loop = { n: i64; next: Loop | null; all: Loop[] };
type Deep = { v: i64; under: Deep[] };
export const LIMIT: i64 = 3;
export const add = (a: i64, b: i64): i64 => a + b;
export enum Color { Red, Green }
export enum Mode { Fast = "fast" }
export namespace Geo {
  export const ORIGIN: i64 = 0;
  export namespace Deep { export function up(t: { n: i64 }): i64 { return t.n + 1; } }
}
export function total(t: Tree): i64 {
  return t.v + t.kids.map((k) => total(k.clone())).reduce((a, b) => a + b, 0);
}
export function deep(d: Ref<Deep>): i64 {
  return d.v + d.under.map((k) => deep(k)).reduce((a, b) => a + b, 0);
}
export function loop(l: Loop): i64 { return l.n + (l.next?.n ?? 0); }
function plain(n: i64): i64 { return n; }
export { plain as delete };
export default function (n: i64): i64 { return n + LIMIT; }
`,
    [
      "export declare const LIMIT: number;",
      "export declare function add(a: number, b: number): number;",
      "export declare enum Color { Red = 0, Green = 1 }",
      'export declare enum Mode { Fast = "fast" }',
      "export declare namespace Geo {",
      "export type Tree = { kids: Tree[]; v: number };",
      "export declare function total(t: Tree): number;",
      "type Deep = { under: Deep[]; v: number };",
      "type Loop = { all: Loop[]; n: number; next?: ",
      " as delete",
      " as default",
    ],
    `console.log(m.LIMIT, m.add(1, 2), m.Color.Green, m.Color[0], m.Mode.Fast, m.Geo.ORIGIN, m.Geo.Deep.up({ n: 1 }));
console.log(m.total({ v: 1, kids: [{ v: 2, kids: [] }] }), m.delete(4), m.default(1), m.deep({ v: 1, under: [{ v: 1, under: [] }] }), m.loop({ n: 1, next: null, all: [] }));`,
    "3 3 1 Red fast 0 2\n3 4 4 2 1\n",
  );
});

test("an export no JavaScript caller could use is refused where it is written", () => {
  const cases: [string, string][] = [
    ["export function f<T>(x: T): T { return x; }", "a generic function can't"],
    [
      "interface S { area(): i64 }\nexport function f(s: S): i64 { return s.area(); }",
      "can't take a 'S'",
    ],
    [
      'export function f(r: RegExp): boolean { return r.test("a"); }',
      "can't take a 'RegExp'",
    ],
    [
      "export async function f(p: Promise<i64>): Promise<i64> { return await p; }",
      "awaited before the call",
    ],
    [
      "export class C<T> { v: T; constructor(v: T) { this.v = v; } }",
      "a generic class can't",
    ],
    [
      "export abstract class C { abstract f(): i64; }",
      "an abstract class can't",
    ],
    ["export const n = lazy(() => 3);", "a lazy const can't"],
    [
      "async function two(): Promise<i64> { return 2; }\nexport const n: i64 = await two();",
      "a const that awaits is not supported in a js library",
    ],
    ["export enum E { A(i64), B }", "data-carrying enum variants"],
    ["function f(): i64 { return 1; }", "nothing for JavaScript to import"],
    [
      "export class C { [Symbol.dispose](this: Mut<this>) { console.log(1); } }",
      "'C' instances are not supported",
    ],
    [
      "export async function f(): Promise<i64> { return 1; }\nconst n = await f();\nexport function g(): i64 { return n; }",
      "a const that awaits is not supported in a js library",
    ],
  ];
  for (const [source, said] of cases) {
    const dir = scratch("fish-js-refused-");
    write(join(dir, "main.fsh"), `${source}\n`);
    const run = fishc(dir, ["build", "main.fsh", "--target", "js", "--lib"]);
    assert(run.code === 1, `exited with ${run.code} for:\n${source}`);
    assert(
      run.err.includes("error[E0803]") && run.err.includes(said),
      `stderr for:\n${source}\n${run.err}`,
    );
    removed(dir);
  }
});

test("a base's method that an override calls through super keeps to itself, inside the program and out", () => {
  exportsAs(
    `export class Base {
  n: i64 = 0;
  bump(this: Mut<this>): Mut<this> { this.n += 1; return this; }
}
export class Leaf extends Base {
  bump(this: Mut<this>): Mut<this> { this.n += 10; return super.bump(); }
}
export function twice(): i64 {
  let t = new Leaf();
  t.bump().bump();
  return t.n;
}
`,
    [
      "export declare class Leaf extends Base {\n  constructor();\n  bump(): Leaf;\n}",
    ],
    "console.log(m.twice(), new m.Leaf().bump().bump().n, new m.Base().bump().n);",
    "22 22 1\n",
  );
});

test("a call leaving out a static method's last argument, and optional calls of overloaded and private methods, run under Node", () => {
  runs(
    `class P {
  n: i64;
  constructor(n: i64) { this.n = n; }
  static of(n: i64, by?: i64): P { return new P(n * (by ?? 1)); }
  #own(x: i64): i64 { return x + this.n; }
  static on(p: P | null): i64 { return p?.#own(3) ?? 0; }
  f(x: i64): i64;
  f(x: string): i64;
  f(x: i64 | string): i64 { return typeof x === "string" ? 1 : 2; }
}
function some(n: i64): P | null { return n > 0 ? new P(n) : null; }
function main() {
  console.log(P.of(5, 2).n, P.of(5).n, P.on(some(1)), P.on(null));
  console.log(some(1)?.f("s") ?? 0, some(0)?.f(4) ?? 9);
}
`,
    "10 5 4 0\n1 9\n",
    "the calls",
  );
});

test("a tuple given to an exported class's members or to a returned closure is told from an array", () => {
  exportsAs(
    `type U = [i64, i64] | i64[];
function told(u: U): string { return Array.isArray(u) ? "array" : "tuple"; }
export class Box {
  first: string;
  constructor(q: [i64, i64]) { this.first = told(q); }
  give(q: [i64, i64]): string { return told(q); }
  static give(q: [i64, i64]): string { return told(q); }
}
class Inner {
  n: i64 = 0;
  give(q: [i64, i64]): string { return told(q); }
}
export function inner(): Inner { return new Inner(); }
export function giver(): (q: [i64, i64]) => string { return (q) => told(q); }
`,
    ["  constructor(q: [number, number]);"],
    `console.log(new m.Box([1, 2]).first, new m.Box([1, 2]).give([1, 2]), m.Box.give([1, 2]), m.inner().give([1, 2]), m.giver()([1, 2]));`,
    "tuple tuple tuple tuple tuple\n",
  );
});

test("a program's own main runs without an export the js target can't give, which a warning names", () => {
  const cases: [string, string, string][] = [
    [
      "export function f<T>(x: T): T { return x; }",
      "f(1)",
      "'f' isn't exported to JavaScript: a generic function",
    ],
    [
      "interface S { area(): i64 }\nclass Q { area(): i64 { return 1; } }\nexport function f(s: S): i64 { return s.area(); }",
      "f(new Q())",
      "'f' isn't exported to JavaScript: an exported function can't take a 'S'",
    ],
    [
      "export class C<T> { v: T; constructor(v: T) { this.v = v; } }",
      "new C(1).v",
      "'C' isn't exported to JavaScript: a generic class",
    ],
    [
      "export abstract class C { abstract f(): i64; }\nclass D extends C { override f(): i64 { return 1; } }",
      "new D().f()",
      "'C' isn't exported to JavaScript: an abstract class",
    ],
    [
      "export class C { n: i64 = 1; pick<T>(x: T): T { return x; } }",
      "new C().pick(1)",
      "'C.pick' isn't exported to JavaScript: a generic function",
    ],
    [
      "type Made<T = {}> = new (...args: any[]) => T;\nexport function Named<B extends Made>(Base: B) { return class extends Base { n(): i64 { return 1; } }; }\nclass Thing {}\nexport class Item extends Named(Thing) {}",
      "new Item().n()",
      "'Named' isn't exported to JavaScript: ",
    ],
    [
      `class Held { [Symbol.dispose](this: Mut<this>) { console.log("gone"); } }
export class Named extends Held {}
export namespace N { export function pick(): i64 { const h = new Held(); return 1; } }`,
      "1",
      "'Named' isn't exported to JavaScript: 'Held' instances are not",
    ],
    [
      `class Held { [Symbol.dispose](this: Mut<this>) { console.log("gone"); } }
function make(): i64 { const h = new Held(); return 1; }
export namespace N { export const n = 3; export function pick(): i64 { return make(); } }`,
      "N.n - 2",
      "'N.pick' isn't exported to JavaScript: 'Held' instances are not",
    ],
    [
      "export function pick(): i64 { const m = new Atomic(1); return m.load(); }",
      "1",
      "'pick' isn't exported to JavaScript: ",
    ],
    [
      `async function one(): Promise<i64> { await sleep(1); return 1; }
export const early = 5;
const pick = await one();
export const pickAfter = pick + 1;`,
      "pick",
      "'pickAfter' isn't exported to JavaScript: start-up waits",
    ],
  ];
  for (const [source, use, said] of cases) {
    const dir = scratch("fish-js-left-");
    write(
      join(dir, "main.fsh"),
      `${source}\nexport function kept(): i64 { return 2; }\nfunction main() { console.log(${use}); }\n`,
    );
    const run = fishc(dir, ["build", "main.fsh", "--target", "js"]);
    assert(
      run.code === 0 && run.err.includes(`warning[W0024]: ${said}`),
      `exited with ${run.code} for:\n${source}\n${run.err}`,
    );
    const dts = contents(join(dir, "main.d.ts"));
    assert(
      dts.includes("export declare function kept(): number;") &&
        !dts.includes("Named(") &&
        !dts.includes("class Named ") &&
        !dts.includes("pick"),
      `the declarations for:\n${source}\n${dts}`,
    );
    if (nodeReady()) {
      write(join(dir, "package.json"), '{ "type": "module" }\n');
      write(
        join(dir, "use.js"),
        'import { kept } from "./main.js";\nawait new Promise((done) => setTimeout(done, 50));\nconsole.log(kept());\n',
      );
      const ran = node(dir, "use.js");
      same(ran.err, "", "node's stderr");
      same(ran.out, "1\n2\n", `what main and an import print for:\n${source}`);
    }
    removed(dir);
  }
});

test("a comment turns off the warning of an export left out, and one turning off nothing is warned of", () => {
  const dir = scratch("fish-js-off-");
  const write1 = (above: string) =>
    write(
      join(dir, "main.fsh"),
      `class Held { [Symbol.dispose](this: Mut<this>) { console.log("gone"); } }
${above}
export function id<T>(x: T): T { return x; }
export function f(): i64 {
${above}
  const _h = new Held();
  return 1;
}
${above}
function main() { console.log(id(1)); }
`,
    );
  write1("");
  const loud = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  same(`${loud.err.split("W0024").length - 1}`, "2", loud.err);
  write1("// fish-ignore-next-line js-export");
  const off = fishc(dir, ["build", "main.fsh", "--target", "js"]);
  assert(
    off.code === 0 &&
      !off.err.includes("W0024") &&
      off.err.split("W0009").length === 2 &&
      off.err.includes("main.fsh:9:"),
    off.err,
  );
  const native = fishc(dir, ["check", "main.fsh"]);
  same(native.err, "", "a native check");
  removed(dir);
});

test("an exported async function starts when JavaScript calls it, its arguments copied then", () => {
  exportsAs(
    `async function tick(): Promise<void> { await sleep(1); }
export async function size(xs: i64[]): Promise<usize> { console.log("in"); await tick(); return xs.length; }
export function later(xs: i64[]): Promise<usize> { return size(xs); }
export async function fails(): Promise<i64> throws Error { await tick(); throw new Error("no"); }
export async function* each(n: i64): AsyncGenerator<i64> { for (let i = 0; i < n; i++) { await tick(); yield i; } }
export class Box {
  n: i64 = 2;
  static async all(): Promise<i64> { console.log("all"); await tick(); return 7; }
  async size(xs: i64[]): Promise<usize> { await tick(); return xs.length; }
}
export function sizer(): (xs: i64[]) => Promise<usize> { return async (xs) => { await tick(); return xs.length; }; }
`,
    [
      "export declare function size(xs: number[]): Promise<number>;",
      "  static all(): Promise<number>;",
    ],
    `const xs = [1];
const all = [m.size(xs), m.later(xs), m.Box.all(), new m.Box().size(xs), m.sizer()(xs)];
console.log("called");
xs.push(2);
console.log((await Promise.all(all)).join());
await m.fails().catch((e) => console.log(e.message));
for await (const x of m.each(2)) console.log(x);`,
    "in\nall\ncalled\nin\n1,1,7,1,1\nno\n0\n1\n",
  );
});

test("what JavaScript passes to an export and gets from it is copied as a Fish call copies or moves it", () => {
  exportsAs(
    `type P = { xs: i64[] };
export const XS: i64[] = [1, 2];
const PAIR: [i64, i64] = [1, 2];
export namespace N { export const M = new Map<string, i64[]>([["a", [1]]]); }
export function held(): string { return XS.join() + "/" + PAIR[0] + "/" + N.M.get("a")!.length; }
export function pair(): [i64, i64] { return PAIR; }
export function first(ps: Ref<P[]>): Ref<P> { return ps[0]!; }
export class Box {
  #n: usize = 1;
  xs: i64[];
  static readonly ALL: i64[] = [7];
  static all(): usize { return Box.ALL.length; }
  constructor(xs: i64[]) { this.xs = xs; }
  set(this: Mut<this>, xs: i64[]): void { this.xs = xs; }
  bump(this: Mut<this>): void { this.#n += 1; }
  count(): usize { return this.xs.length * 10 + this.#n; }
}
export function keep(p: P): () => usize { return () => p.xs.length; }
export function inner({ xs }: P): () => usize { return () => xs.length; }
export function rest(...ps: P[]): () => usize { return () => ps[0]!.xs.length; }
export function box(b: Box): () => usize { return () => b.count(); }
export function grow(xs: Mut<i64[]>): void { xs.push(9); }
export function own(xs: i64[]): usize { let ys = xs; ys.push(9); return ys.length; }
export function made(f: () => i64[]): () => usize { const xs = f(); return () => xs.length; }
export function taker(): (xs: i64[]) => () => usize { return (xs) => () => xs.length; }
export function later(xs: i64[]): Promise<usize> { return wait(xs); }
async function wait(xs: i64[]): Promise<usize> { await tick(); return xs.length; }
async function tick(): Promise<void> {}
`,
    ["export declare const XS: number[];"],
    `m.XS.push(3); m.pair()[0] = 9; m.N.M.get("a").push(2); m.Box.ALL.push(8);
console.log(m.held(), m.XS.length, m.Box.all());
const xs = [1], p = { xs }, b = new m.Box(xs);
const kept = [m.keep(p), m.inner(p), m.rest(p), m.box(b), m.made(() => xs), m.taker()(xs)];
const later = m.later(xs);
xs.push(2); b.bump(); b.xs.push(3);
console.log(kept.map((f) => f()).join(), b.count(), await later);
b.set(xs); xs.push(3);
console.log(b.count(), m.own(xs), xs.length);
m.grow(xs); m.first([p]).xs.push(5);
console.log(xs.length, m.first([p]) === p);`,
    "1,2/1/1 3 1\n1,1,1,11,1,1 22 1\n22 4 3\n5 true\n",
  );
});

test("a local of std's that shares a name with one of its functions runs under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `import { parseToml, TomlError } from "std:toml";
type Conf = { name: string; port: u16 };
function port(n: i64): u16 throws TomlError {
  return parseToml<Conf>(\`name = "a"\\nport = \${n}\`).port;
}
function main() {
  try {
    console.log(port(80));
    console.log(port(70000));
  } catch (e) {
    console.log(e.message);
  }
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(
    ran.out,
    "80\nport: expected an integer from 0 to 65535, got 70000\n",
    `node's output, with stderr ${ran.err}`,
  );
  removed(dir);
});

test("a number in a union is cast as its own type under Node", () => {
  if (!nodeReady()) {
    skip("running js modules needs FISH_TEST_NODE=1 and node");
  }
  const dir = builtJs(
    `function a(x: i32 | f64): i32 { return x as i32; }
function b(x: u8 | f64 | string): u8 { return x as u8; }
function c(x: f32 | bigint): u8 { return x as u8; }
function d(x: i32 | i64): u8 { return x as u8; }
function e(x: i32 | i64 | string | null): i64 | string | null { return x as i64 | string | null; }
function f(x: u64 | f64): u8 { return x as u8; }
function g(x: i32 | f64): f64 { return x as f64; }
function main() {
  console.log(a(1e10), a(2.9), a(-3 as i32), b(-5.0), b(300.0), b(7 as u8));
  console.log(c(300.0 as f32), c(300n), d(300), e(4 as i32), e("s"), e(null));
  console.log(f(300 as u64), f(300.0), 1.0 / g(-0.0));
}
`,
    [],
  );
  const ran = node(dir, "main.js");
  same(
    ran.out,
    "2147483647 2 -3 0 255 7\n255 44 44 4 s null\n44 255 -Infinity\n",
    `node's output, with stderr ${ran.err}`,
  );
  removed(dir);
});

test("a js build refuses a cast that would differ for an integer and a float it can't tell apart", () => {
  const err = refusal(
    `function byte(x: i64 | f64): u8 { return x as u8; }
function main() {
  console.log(byte(300), byte(300.0));
}
`,
  );
  assert(
    err.includes(
      "main.fsh:1:42: error[E0803]: 'as' can't convert this value on the js target",
    ),
    `stderr:\n${err}`,
  );
});

test("each side of a choice inside a literal is written as JSON with its own fields under Node", () => {
  runs(
    `type P = { v: string };
type Q = { v: string; w: string };
type A = { n: i32; p: P };
type N = { o: { a: i32; b: { c: u8 } }; l: { z: i32 }[] };
@derive(Json)
class B {
  x: i64 = 1;
}
@derive(Json)
class C extends B {
  y: i64 = 2;
}
function p(): P {
  return { v: "p" };
}
function q(): Q {
  return { v: "q", w: "kept" };
}
function a(k: i64): A | null {
  return k > 0 ? { n: 1, p: p() } : null;
}
function ps(k: i64): P[] | null {
  return k > 0 ? [p()] : null;
}
function n(k: i64): N | null {
  return k > 0 ? { o: { a: 1, b: { c: 2 } }, l: [{ z: 1 }] } : null;
}
function main(): void {
  for (const k of [0, 1] as i64[]) {
    const x = a(k) ?? { n: 3, p: k === 0 ? q() : p() };
    console.log(JSON.stringify(x), JSON.stringify(x.clone(), ["p", "w"]));
    console.log(JSON.stringify(ps(k) ?? [p(), q()]));
    console.log(JSON.stringify(n(k) ?? { o: { a: 4, b: { c: 500 } }, l: [] }));
    const w = n(k) ?? { o: { a: 4, b: { c: 5 }, extra: "e" }, l: [{ z: 1, more: true }] };
    console.log(JSON.stringify(w));
    console.log(JSON.stringify(k > 0 ? { m: new Map([["k", [p()]]]) } : { m: new Map([["k", [q()]]]) }));
    console.log(JSON.stringify(k > 0 ? [[]] : [[p()]]));
    console.log(JSON.stringify(k > 0 ? { c: new B() } : { c: new C() }));
  }
}
`,
    `{"n":3,"p":{"v":"q","w":"kept"}} {"p":{"w":"kept"}}
[{"v":"p"},{"v":"q","w":"kept"}]
{"o":{"a":4,"b":{"c":500}},"l":[]}
{"o":{"a":4,"b":{"c":5},"extra":"e"},"l":[{"z":1,"more":true}]}
{"m":{"k":[{"v":"q","w":"kept"}]}}
[[{"v":"p"}]]
{"c":{"x":1,"y":2}}
{"n":1,"p":{"v":"p"}} {"p":{}}
[{"v":"p"}]
{"o":{"a":1,"b":{"c":2}},"l":[{"z":1}]}
{"o":{"a":1,"b":{"c":2}},"l":[{"z":1}]}
{"m":{"k":[{"v":"p"}]}}
[[]]
{"c":{"x":1}}
`,
    "each choice as JSON",
  );
});

test("each side of a choice inside a literal prints its numbers as its own type has them under Node", () => {
  runs(
    `function main(): void {
  for (const k of [0, 1] as i64[]) {
    console.log(k > 0 ? { p: { a: 5 as u64 } } : { p: { b: 0.1 as f32 } });
    console.log(k > 0 ? { p: [6 as u64] } : { p: { b: 7 as i128 } });
    console.log(k > 0 ? [{ a: 8 as u64 }] : [{ b: { a: 0.2 as f32 } }]);
    console.log(k > 0 ? { m: new Map([["a", 9 as u64]]) } : { m: new Map([["a", { u: 1 as u64 }]]) });
  }
}
`,
    `{ p: { b: 0.1 } }
{ p: { b: 7 } }
[ { b: { a: 0.2 } } ]
{ m: Map(1) { 'a' => { u: 1 } } }
{ p: { a: 5 } }
{ p: [ 6 ] }
[ { a: 8 } ]
{ m: Map(1) { 'a' => 9 } }
`,
    "each choice printed",
  );
});

test("numbers held as unknown print as their own type has them under Node", () => {
  runs(
    `type G = { v: unknown[] };
type I = { v: { a: f32 }[] };
function f(k: i64): G | I {
  const g: G = { v: [1 as u64, 0.1 as f32, "s"] };
  const i: I = { v: [{ a: 0.2 as f32 }] };
  return k === 0 ? g : i;
}
function main(): void {
  const n: u64 = 5;
  const x: f32 = 0.1;
  const xs: unknown[] = [n, x];
  const field: { data: unknown } = { data: n };
  const r: Record<string, unknown> = { a: x };
  console.log(xs, field, new Map<string, unknown>([["a", x]]), r);
  console.log(f(0), f(1));
}
`,
    `[ 5, 0.1 ] { data: 5 } Map(1) { 'a' => 0.1 } { a: 0.1 }
{ v: [ 1, 0.1, 's' ] } { v: [ { a: 0.2 } ] }
`,
    "each unknown printed",
  );
});

test("a deep value of a recursive union is written as JSON in time that grows with its size under Node", () => {
  runs(
    `type L = { s: string };
type L2 = { s: string; h: string };
type A = { v: i32; next: T | null; tag: L };
type B = { v: i32; next: T | null; tag: L; w?: string };
type T = A | B;
type C = { v: i32; next: U | null };
type D = { v: i32; next: U | null; w: string };
type U = C | D;
function hidden(): L {
  const l: L2 = { s: "s", h: "h" };
  return l;
}
function main(): void {
  const last: A = { v: 0, next: null, tag: hidden() };
  let t: T = last;
  const end: C = { v: 0, next: null };
  let u: U = end;
  for (let i: i32 = 1; i < 300; i++) {
    const a: A = { v: i, next: t, tag: { s: "x" } };
    t = a;
    if (i % 2 === 0) {
      const c: C = { v: i, next: u };
      u = c;
    } else {
      const d: D = { v: i, next: u, w: "w" };
      u = d;
    }
  }
  console.log(JSON.stringify(t).length > 300, JSON.stringify(u).split("w").length);
}
`,
    "true 301\n",
    "deep values as JSON",
  );
});

test("JSON.stringify on a union of object types omits a missing required nullable field of another member under Node", () => {
  runs(
    `type A = { v: i64; o?: i64 };
type B = { v: i64; w: i64 | null; o?: i64 };
type U = A | B;
type Wrap = { a: A } | { a: B };
function makeU(k: i64): U {
  if (k === 0) return { v: 1 };
  if (k === 1) return { v: 1, o: 2 };
  if (k === 2) return { v: 1, w: null };
  return { v: 1, w: 3 };
}
function makeW(k: i64): Wrap {
  if (k === 0) {
    const a: A = { v: 1 };
    return { a };
  }
  const b: B = { v: 1, w: null };
  return { a: b };
}
function main(): void {
  for (let k: i64 = 0; k < 4; k++) console.log(JSON.stringify(makeU(k)));
  console.log(JSON.stringify(makeW(0)), JSON.stringify(makeW(1)));
}
`,
    `{"v":1}
{"v":1,"o":2}
{"v":1,"w":null}
{"v":1,"w":3}
{"a":{"v":1}} {"a":{"v":1,"w":null}}
`,
    "union with optional vs required nullable field as JSON",
  );
});

test("printing or JSON.stringify refuses unions of indistinguishable JS number types and allows distinguishable ones", () => {
  const bigPrint = refusal(
    `function main(): void {
  const x: bigint | u64 = 5n;
  console.log(x);
}
`,
  );
  assert(
    bigPrint.includes("error[E0803]") &&
      bigPrint.includes("'bigint'") &&
      bigPrint.includes("'u64'"),
    `printing bigint | u64: ${bigPrint}`,
  );
  const floatPrint = refusal(
    `function main(): void {
  const x: f32 | f64 = 0.1 as f32;
  console.log(x);
}
`,
  );
  assert(
    floatPrint.includes("error[E0803]") &&
      floatPrint.includes("'f32'") &&
      floatPrint.includes("'number'"),
    `printing f32 | f64: ${floatPrint}`,
  );
  const floatJson = refusal(
    `function main(): void {
  const xs: (f64 | u64 | f32)[] = [0.1 as f32];
  console.log(JSON.stringify(xs));
}
`,
  );
  assert(
    floatJson.includes("error[E0803]") &&
      floatJson.includes("'f32'") &&
      floatJson.includes("'number'"),
    `JSON.stringify (f64 | u64 | f32)[]: ${floatJson}`,
  );
  runs(
    `function main(): void {
  const a: f32 | u64 = 0.1 as f32;
  const b: bigint | i64 = 5n;
  console.log(a, b, JSON.stringify([a]));
}
`,
    "0.1 5n [0.1]\n",
    "distinguishable numeric unions",
  );
});


test("js target: Error subclass with stack field defines own property", () => {
  runs(
    `class MyErr extends Error {
  stack: string;
  constructor(msg: string, s: string) {
    super(msg);
    this.stack = s;
  }
}
function main(): void {
  const e = new MyErr("boom", "custom-stack");
  console.log(e.message, e.stack);
}
`,
    "boom custom-stack\n",
    "Error subclass with stack field",
  );
});

test("js target: unbound global before local shadow and numeric panics", () => {
  runs(
    `function main(): void {
  const y = -5;
  const a = Math.abs(y);
  const Math = 3;
  console.log(a, Math);
}
`,
    "5 3\n",
    "Math before local Math shadow",
  );
});
