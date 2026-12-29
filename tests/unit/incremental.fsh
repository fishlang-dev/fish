// `fishc watch` keeps each build's check for the next: a rebuild of a program whose files all read
// as they did checks nothing again, one after an edit callers can't see checks the edited bodies
// alone, and one after any other checks afresh.
import { spawnSync } from "std:child_process";
import { mkdirSync, rmSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { type Kept } from "../../src/incremental.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { builtKept, cleanDifference, compiledKept } from "../../src/main.fsh";
import { Queries } from "../../src/queries.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { hostTarget } from "../../src/target.fsh";
import { removed, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function output(binary: string): string {
  const r = spawnSync(binary, []);
  return text(r.stdout);
}

// One of watch's builds of `entry` into `out`, from `kept`, giving what it keeps and the files it read.
function rebuild(
  entry: string,
  out: string,
  kept: Kept | undefined,
): [Kept, string[]] throws Error {
  let looked: string[] = [];
  try {
    let made = builtKept(
      cachedSession(),
      entry,
      out,
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      false,
      looked,
      kept,
      undefined,
    );
    return [made.kept, looked];
  } catch (e) {
    throw new Error(`the build failed: ${(e as { message: string }).message}`);
  }
}

const MAIN = `import { twice } from "./lib.fsh";

function main() {
  console.log(twice(21));
}
`;

test(
  "a rebuild with every file as it was checks nothing again, and one after an edit checks the edit",
  () => {
    const dir = scratch("fish-incremental-");
    write(join(dir, "main.fsh"), MAIN);
    write(
      join(dir, "lib.fsh"),
      "export function twice(n: i64): i64 { return n * 2; }\n",
    );
    const entry = join(dir, "main.fsh");
    const out = join(dir, "main");
    let [first, _looked] = rebuild(entry, out, undefined);
    assert(output(out) === "42\n", `the first build printed ${output(out)}`);
    const checks = first.checked.tables.counts.checks;
    assert(checks > 0, "the first build checked nothing");
    let [second, again] = rebuild(entry, out, first);
    assert(
      second.checked.tables.counts.checks === checks,
      `the rebuild checked ${second.checked.tables.counts.checks - checks} instances again`,
    );
    assert(output(out) === "42\n", `the rebuild printed ${output(out)}`);
    assert(
      again.some((f) => f.endsWith("lib.fsh")),
      `the rebuild doesn't say it read lib.fsh: ${again.join(", ")}`,
    );
    write(
      join(dir, "lib.fsh"),
      "export function twice(n: i64): i64 { return n + n + 1; }\n",
    );
    let [third, _edited] = rebuild(entry, out, second);
    assert(
      third.checked.tables.counts.checks > 0,
      "the build after an edit checked nothing",
    );
    assert(
      output(out) === "43\n",
      `the build after an edit printed ${output(out)}`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

// One of the driver's checks of `entry`, with the texts it holds standing in for the disk.
function driven(
  queries: Ref<Queries>,
  looked: Mut<string[]>,
  kept: Kept | undefined,
): Kept throws Error {
  try {
    return queries.checked(cachedSession(), looked, kept);
  } catch (e) {
    throw new Error(`the check failed: ${(e as { message: string }).message}`);
  }
}

// The text a driver is given stands in for the disk, as an editor's unsaved documents do.
test(
  "a driver checks the text it is given, checks nothing again while that text holds, and rechecks one body when it changes",
  () => {
    const dir = scratch("fish-queries-");
    write(join(dir, "main.fsh"), MAIN);
    write(
      join(dir, "lib.fsh"),
      "export function twice(n: i64): i64 { return n * 2; }\n",
    );
    const lib = join(dir, "lib.fsh");
    let open = new Map<string, string>();
    open.set(lib, "export function twice(n: i64): i64 { return n + n; }\n");
    let queries = new Queries(join(dir, "main.fsh"), undefined, open);
    let looked: string[] = [];
    let first = driven(queries, looked, undefined);
    const checks = first.checked.tables.counts.checks;
    assert(checks > 0, "the first check checked nothing");
    assert(
      first.checked.warnings.length === 0,
      `the first check warned: ${first.checked.warnings.length}`,
    );
    let again: string[] = [];
    let second = driven(queries, again, first);
    const over = second.checked.tables.counts.checks;
    assert(
      over === checks,
      `the second check checked ${over - checks} instances again`,
    );
    // An unused local in the text the driver holds is warned about, though the file on disk has
    // none: the check followed the driver's text rather than reading the file.
    queries.open.set(
      lib,
      "export function twice(n: i64): i64 { const spare = n; return n + n; }\n",
    );
    let edited: string[] = [];
    let third = driven(queries, edited, second);
    assert(
      third.checked.tables.counts.checks > checks,
      "the check after an edit to the held text checked nothing again",
    );
    assert(
      third.checked.warnings.some((w) => w.code === "W0001"),
      `the unused local in the held text wasn't warned about: ${third.checked.warnings.length} warning(s)`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

type Made = { ir: string; warnings: CompileError[] };

// What a clean build of `entry` says about `got`, a build from what watch kept, or its error.
function compared(
  entry: string,
  got: Ref<Made | CompileError>,
): string | undefined throws Error {
  try {
    return cleanDifference(
      cachedSession(),
      entry,
      false,
      "unwind",
      false,
      false,
      got,
    );
  } catch (e) {
    throw new Error(`the clean build failed: ${e.message}`);
  }
}

// One of watch's compiles of `entry` from `kept`: what it made, or the error it stopped at, and
// what it keeps.
function compiledFrom(
  entry: string,
  kept: Kept | undefined,
): { made: Made | CompileError; kept: Kept | undefined } throws Error {
  let looked: string[] = [];
  try {
    let c = compiledKept(
      cachedSession(),
      entry,
      false,
      "unwind",
      false,
      false,
      looked,
      kept,
      undefined,
    );
    const made: Made | CompileError = {
      ir: c.ir.join("\n"),
      warnings: c.warnings,
    };
    return { made, kept: c.kept };
  } catch (e) {
    if (e instanceof CompileError) return { made: e, kept: undefined };
    throw new Error(`the build failed: ${e.message}`);
  }
}

test(
  "a build from what watch kept is compared with a clean build's IR, warnings and error",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    write(entry, MAIN);
    write(
      join(dir, "lib.fsh"),
      "export function twice(n: i64): i64 { return n * 2; }\n",
    );
    let first = compiledFrom(entry, undefined);
    assert(
      compared(entry, first.made) === undefined,
      "a first build differs from a clean one",
    );
    write(
      join(dir, "lib.fsh"),
      "export function twice(n: i64): i64 { return n + n + 1; }\n",
    );
    let second = compiledFrom(entry, first.kept);
    assert(
      compared(entry, second.made) === undefined,
      "a build after an edit differs from a clean one",
    );
    // The first build's IR, from before the edit, stands for a build that wrongly kept the old check.
    const stale = compared(entry, first.made) ?? "";
    assert(
      stale.startsWith(
        "the IR differs from a clean build's, first in function @",
      ) && stale.split("\n")[0]!.includes("twice"),
      `a stale build's IR wasn't caught at twice: ${stale}`,
    );
    write(
      join(dir, "lib.fsh"),
      "export function twice(n: i64): i64 { return m * 2; }\n",
    );
    let third = compiledFrom(entry, second.kept);
    assert(
      third.made instanceof CompileError,
      "a build of a body naming nothing gave no error",
    );
    const said = compared(entry, third.made);
    assert(
      said === undefined,
      `the error differs from a clean build's: ${said ?? ""}`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

const USES = `import { twice, pick, apply, Box } from "./lib.fsh";

function main() {
  console.log(twice(21), pick<string>("a"), apply(3), new Box().get());
}
`;

const LIB = `export class Box {
  v: i64 = 4;
  get(): i64 {
    return this.v;
  }
}

export function twice(n: i64): i64 { return n * 2; }

export function pick<T>(x: T): T {
  return x;
}

export function apply(n: i64): i64 {
  const f = (x: i64) => x + n;
  return f(1);
}
`;

// Edits `lib.fsh` in turn from a first build, each build from what the last one kept, and says
// for each whether it was rechecked from what was kept and how it compares with a clean build.
function edited(edits: Ref<[string, string][]>): string[] throws Error {
  return editedIn(USES, LIB, edits);
}

function editedIn(
  uses: string,
  written: string,
  edits: Ref<[string, string][]>,
): string[] throws Error {
  const dir = scratch("fish-incremental-");
  const entry = join(dir, "main.fsh");
  write(entry, uses);
  let lib = written;
  write(join(dir, "lib.fsh"), lib);
  let last = compiledFrom(entry, undefined);
  let said: string[] = [];
  for (const [from, to] of edits) {
    lib = lib.replace(from, to);
    write(join(dir, "lib.fsh"), lib);
    let next = compiledFrom(entry, last.kept);
    const how =
      next.kept === undefined
        ? "error"
        : next.kept!.carried > 0
          ? "kept"
          : "afresh";
    said.push(`${how} ${compared(entry, next.made) ?? "same"}`);
    last = next;
  }
  removed(dir);
  return said;
}

test(
  "a build keeps each function's define by its symbol, as its IR has it",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    write(entry, USES);
    write(join(dir, "lib.fsh"), LIB);
    let looked: string[] = [];
    let made:
      { ir: string[]; warnings: CompileError[]; kept: Kept } | undefined =
      undefined;
    try {
      made = compiledKept(
        cachedSession(),
        entry,
        false,
        "unwind",
        false,
        false,
        looked,
        undefined,
        undefined,
      );
    } catch (e) {
      throw new Error(
        `the build failed: ${(e as { message: string }).message}`,
      );
    }
    const built = made!;
    const emitted = built.kept.emitted!;
    const ir = built.ir.join("\n");
    const defines = ir
      .split("\n")
      .filter((line) => line.startsWith("define ")).length;
    assert(
      emitted.defines.size === defines,
      `${emitted.defines.size} defines kept of ${defines}`,
    );
    for (const [name, text] of emitted.defines)
      assert(ir.includes(`${text}\n`), `the define of ${name} isn't the IR's`);
    assert(
      emitted.defines.has(`@"fsh.main"`),
      "main's define isn't kept by its symbol",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "a build after an edit emits again only the functions it changed or moved, and matches a clean build",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    write(entry, USES);
    let lib = LIB;
    write(join(dir, "lib.fsh"), lib);
    let last = compiledFrom(entry, undefined);
    let said: string[] = [];
    const edits: [string, string][] = [
      ["return this.v;", "return this.v + 1;"],
      ["return n * 2;", "return n * 3;"],
      ["x + n;", "x + n * 2;"],
    ];
    for (const [from, to] of edits) {
      lib = lib.replace(from, to);
      write(join(dir, "lib.fsh"), lib);
      let next = compiledFrom(entry, last.kept);
      const emitted = next.kept?.emitted?.reemitted ?? 0;
      said.push(`${emitted} ${compared(entry, next.made) ?? "same"}`);
      last = next;
    }
    removed(dir);
    assert(said.join(" | ") === "1 same | 1 same | 2 same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a union codegen laid out in another order is checked as written after the build",
  () => {
    const uses = `import { show } from "./lib.fsh";\nfunction main() {\n  show();\n}\n`;
    const lib = `type A = { k: Brand<string, "a">; n: i64 };\ntype Z = { k: Brand<string, "b">; n: i64 };\ntype K = A | Z | i64;\ntype U = { a?: i64; s: string } | { a: string | null };\nfunction made(n: i64): K {\n  if (n === 0) return { k: ("a" + String(n)) as Brand<string, "a">, n };\n  if (n === 1) return { k: ("b" + String(n)) as Brand<string, "b">, n };\n  return n;\n}\nfunction mixed(n: i64): U {\n  return n === 0 ? { a: "x" + String(n) } : { a: 7, s: "s" + String(n) };\n}\nexport function show(): void {\n  console.log(made(0), made(1), made(2), mixed(0), mixed(1));\n}\n`;
    const print = "  console.log(made(0)";
    const said = [
      `const z: K = { k: "b9" as Brand<string, "b">, n: 9 };\n  console.log(z);`,
      "const r: A | i64 = made(1);\n  console.log(r);",
      "const q: boolean = mixed(0);\n  console.log(q);",
    ].flatMap((line) => editedIn(uses, lib, [[print, `  ${line}\n${print}`]]));
    const want = ["kept same", "error same", "error same"];
    assert(said.join(" | ") === want.join(" | "), said.join(" | "));
  },
  { timeout: 300_000 },
);

test(
  "a build with debug info emits every function again, as its lines are all marked",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    write(entry, USES);
    write(join(dir, "lib.fsh"), LIB);
    let looked: string[] = [];
    let first:
      { ir: string[]; warnings: CompileError[]; kept: Kept } | undefined =
      undefined;
    let second:
      { ir: string[]; warnings: CompileError[]; kept: Kept } | undefined =
      undefined;
    try {
      first = compiledKept(
        cachedSession(),
        entry,
        false,
        "unwind",
        false,
        true,
        looked,
        undefined,
        undefined,
      );
      write(
        join(dir, "lib.fsh"),
        LIB.replace("return n * 2;", "return n * 3;"),
      );
      second = compiledKept(
        cachedSession(),
        entry,
        false,
        "unwind",
        false,
        true,
        looked,
        first!.kept,
        undefined,
      );
    } catch (e) {
      throw new Error(
        `the build failed: ${(e as { message: string }).message}`,
      );
    }
    const emitted = second!.kept.emitted!;
    removed(dir);
    assert(
      emitted.reemitted === emitted.made.size,
      `${emitted.reemitted} of ${emitted.made.size} emitted again`,
    );
  },
  { timeout: 120_000 },
);

test(
  "an edit reaching other functions' code emits them again: behind a vtable, raced and cancelled, spawned, shared, and no longer used",
  () => {
    let said: string[] = [];
    const dyn = `import { Circle, Shape, area } from "./lib.fsh";\nfunction main() {\n  const s: Dyn<Shape> = new Circle(2);\n  console.log(area(s));\n}\n`;
    const shapes = `export interface Shape {\n  area(): i64;\n}\n\nexport class Circle {\n  r: i64;\n  constructor(r: i64) {\n    this.r = r;\n  }\n  area(): i64 {\n    return this.r * 3;\n  }\n}\n\nexport function area(s: Ref<Dyn<Shape>>): i64 {\n  return s.area();\n}\n`;
    for (const each of editedIn(dyn, shapes, [
      ["return this.r * 3;", "const k = 5;\n    return this.r * k;"],
    ]))
      said.push(each);
    const raced = `import { outer } from "./lib.fsh";\nasync function main() {\n  const v = await outer();\n  console.log(v);\n}\n`;
    const racing = `export async function inner(n: i64): Promise<i64> {\n  await sleep(1);\n  return n * 2;\n}\n\nexport async function outer(): Promise<i64> {\n  const r = await Promise.race([inner(2), inner(3)]);\n  return r;\n}\n`;
    for (const each of editedIn(raced, racing, [
      ["return n * 2;", "return n * 5;"],
      [
        "  await sleep(1);\n  return n * 5;",
        "  const m = n * 5;\n  await sleep(1);\n  await sleep(1);\n  return m;",
      ],
    ]))
      said.push(each);
    const spawning = `export async function inner(n: i64): Promise<i64> {\n  await sleep(1);\n  return n * 2;\n}\n\nexport async function outer(): Promise<i64> {\n  const h = spawn(inner(2));\n  h.abort();\n  return 1;\n}\n`;
    for (const each of editedIn(raced, spawning, [
      [
        "  await sleep(1);\n  return n * 2;",
        "  const c = new Channel<i64>(1);\n  await sleep(1);\n  await c.receive();\n  return n * 2;",
      ],
      ["  const h = spawn(inner(2));\n  h.abort();\n", ""],
    ]))
      said.push(each);
    const shared = `import { first } from "./lib.fsh";\nfunction main() {\n  console.log(first<i64>([1, 2]), first<u8>([3 as u8]), first<string>(["a"]));\n}\n`;
    for (const each of editedIn(
      shared,
      `export function first<T>(xs: Ref<T[]>): i64 {\n  return xs.length as i64;\n}\n`,
      [["return xs.length as i64;", "return (xs.length as i64) + 1;"]],
    ))
      said.push(each);
    const boxes = `export class Box<T> {\n  v: T;\n  constructor(v: T) {\n    this.v = v;\n  }\n  get(): i64 {\n    return 1;\n  }\n}\n\nexport function use(): i64 {\n  return new Box<i64>(1).get() + new Box<string>("a").get();\n}\n`;
    for (const each of editedIn(
      `import { use } from "./lib.fsh";\nfunction main() {\n  console.log(use());\n}\n`,
      boxes,
      [[` + new Box<string>("a").get()`, ""]],
    ))
      said.push(each);
    // A string holding IR's own words names nothing the module must define.
    const quoting = `import { shout, twice } from "./lib.fsh";\nfunction main() {\n  shout();\n  console.log(twice(2));\n}\n`;
    for (const each of editedIn(
      quoting,
      `export function shout(): void {\n  console.log("define i32 @main(i32 %argc) calls @fsh_rt_args(");\n}\n\nexport function twice(n: i64): i64 {\n  return n * 2;\n}\n`,
      [["return n * 2;", "return n * 3;"]],
    ))
      said.push(each);
    // What an async function's frame holds is part of each frame holding its future.
    const want = said.map((_each, i) =>
      i >= 2 && i <= 4 ? "afresh same" : "kept same",
    );
    assert(said.join(" | ") === want.join(" | "), said.join(" | "));
  },
  { timeout: 300_000 },
);

test(
  "an edit to a function's body is checked again from what watch kept, and matches a clean build",
  () => {
    const said = edited([
      ["return n * 2;", "const k = 2;\n  return n * k;"],
      ["  return x;", "  const y = x;\n  return y;"],
      ["x + n;", "x + n * 2;"],
    ]);
    assert(
      said.join("; ") === "kept same; kept same; kept same",
      said.join("; "),
    );
  },
  { timeout: 120_000 },
);

test(
  "an edit to a body the check lowers, as one destructuring or awaiting within an expression, is compiled as edited",
  () => {
    const uses = `import { split, both, Box, first } from "./lib.fsh";\nasync function main() {\n  console.log(split(1), new Box().get(), first(1), first("a"));\n  await both(1);\n}\n`;
    const lib = `export function split(n: i64): string {\n  const [a, b] = [n, 2];\n  return \`one \${a} \${b}\`;\n}\n\nexport class Box {\n  v: i64 = 4;\n  get(): i64 {\n    const { x } = { x: this.v };\n    return x + 1;\n  }\n}\n\nexport function first<T>(x: T): T {\n  const { a, n } = { a: x, n: 10 };\n  console.log(n);\n  return a;\n}\n\nasync function quick(n: i64): Promise<i64> {\n  await sleep(1);\n  return n * 2;\n}\n\nexport async function both(n: i64): Promise<void> {\n  const [a, b] = await Promise.all([quick(n), quick(3)]);\n  console.log("one", a, b, await quick(4));\n}\n`;
    const said = editedIn(uses, lib, [
      ["`one ", "`two "],
      ["[n, 2]", "[n, 3]"],
      ["const [a, b] = [n, 3]", "const [a, b, c] = [n, 3, 4]"],
      ["return x + 1;", "return x + 5;"],
      ["n: 10", "n: 20"],
      ['"one", a', '"two", a'],
      ["quick(3)]", "quick(30)]"],
      ["split(n: i64): string", "split(n: i64, k = 7): string"],
      ["[n, 3, 4]", "[n, k, 4]"],
      ["k = 7", "k = 8"],
    ]);
    assert(
      said.every((each) => each.endsWith(" same")) &&
        said.slice(0, 7).every((each) => each === "kept same"),
      said.join(" | "),
    );
  },
  { timeout: 300_000 },
);

test(
  "a caller the check lowered is checked as written when its callee's type changes",
  () => {
    const uses = `import { v } from "./lib.fsh";\nasync function w() {\n  await sleep(1);\n  return v();\n}\nfunction pair() {\n  return [v(), v()];\n}\nclass C {\n  m(): string {\n    const { a } = { a: v() };\n    return \`m\${a}\`;\n  }\n}\nasync function main() {\n  const [a, b] = await Promise.all([w(), w()]);\n  const [c, d] = pair();\n  const f = () => {\n    const [e] = [v()];\n    return e;\n  };\n  console.log(await w(), a, b, c, d, f(), new C().m());\n}\n`;
    const lib = `export function v() {\n  return 7;\n}\n`;
    const said = editedIn(uses, lib, [
      ["return 7", "return 2.5"],
      ["return 2.5", 'return "text"'],
      ['return "text"', "return true"],
      ["return true", "return 7"],
      ["return 7", "return 8"],
    ]);
    assert(
      said.every((each) => each.endsWith(" same")),
      said.join(" | "),
    );
  },
  { timeout: 300_000 },
);

test(
  "a check answered from a type, and a '!' it made needless, are read again when the type changes",
  () => {
    const uses = `import { v, H } from "./lib.fsh";\nfunction kind<T>(x: T): string {\n  const s = v();\n  console.log(x);\n  return typeof s;\n}\nfunction narrowed() {\n  const s = v();\n  if (typeof s === "string") console.log(s);\n  else console.log("none", s);\n}\nfunction main() {\n  narrowed();\n  const s = v();\n  console.log(typeof s, s!, new H().f!, kind(1), kind("a"));\n  if (typeof s === "string") console.log("text", s.length);\n}\n`;
    const lib = `export function v(): string {\n  return "text";\n}\n\nexport class H {\n  f = v();\n}\n`;
    const said = editedIn(uses, lib, [
      ['string {\n  return "text"', "i64 | null {\n  return 5"],
      ["i64 | null {\n  return 5", 'string | null {\n  return "five"'],
      ['string | null {\n  return "five"', 'string {\n  return "six"'],
      ['return "six"', 'return "seven"'],
    ]);
    assert(
      said.every((each) => each.endsWith(" same")),
      said.join(" | "),
    );
  },
  { timeout: 300_000 },
);

test(
  "an edit to what comptime, a macro or a type read is checked afresh",
  () => {
    const uses = `import { v, made } from "./lib.fsh";\nmacro function described(input: AstStmt): Ast[] {\n  return [input, made()];\n}\n@described\nfunction own(): void {}\nclass H {\n  static readonly f = v();\n}\nfunction at(comptime n: i64): i64 {\n  return n * 10;\n}\ntype Got = ReturnType<typeof v>;\nfunction same(x: Got): Got {\n  return x;\n}\nfunction main(): void {\n  own();\n  console.log(H.f, at(v()), same(v()), describe());\n}\n`;
    const lib = `export function v() {\n  return 7;\n}\n\nexport function made(): AstStmt {\n  return quote\`function \${ident("describe")}(): string { return "one"; }\`;\n}\n`;
    const said = editedIn(uses, lib, [
      ["return 7", "return 8"],
      ['"one"', '"two"'],
    ]);
    assert(
      said.every((each) => each === "afresh same"),
      said.join(" | "),
    );
  },
  { timeout: 300_000 },
);

test(
  "an edited route reaches the API document and the check of the program's links",
  () => {
    const uses = `import { served } from "./lib.fsh";\nasync function main() {\n  await served();\n}\n`;
    const lib = `function link(): string {\n  return "read";\n}\n\nexport async function served(): Promise<void> {\n  let app = new Router();\n  app.get("/users", async (_req) => new Response("users"));\n  app.openapi("/openapi.json");\n  const res = await app.handle(new Request("http://h/openapi.json"));\n  console.log(await res.text(), link());\n}\n`;
    const said = editedIn(uses, lib, [
      ['get("/users"', 'get("/people"'],
      ['return "read"', 'return <a href="/people">all</a>.toString()'],
      ['get("/people"', 'get("/users"'],
    ]);
    const want = ["afresh same", "afresh same", "error same"];
    assert(said.join(" | ") === want.join(" | "), said.join(" | "));
  },
  { timeout: 300_000 },
);

test(
  "a change to what an async function or a generator gives reaches everything awaiting or reading it",
  () => {
    const uses = `import { v } from "./lib.fsh";\nasync function w() {\n  await sleep(1);\n  return v();\n}\nfunction* g() {\n  yield v();\n}\nasync function main() {\n  const x = await w();\n  console.log(x);\n  for (const y of g()) console.log(y);\n}\n`;
    const lib = `export function v() {\n  return 7;\n}\n`;
    const said = editedIn(uses, lib, [
      ["return 7", "return 8"],
      ["return 8", 'return "text"'],
      ['return "text"', "return 2.5"],
      ["return 2.5", "return 9.5"],
    ]);
    assert(
      said.every((each) => each.endsWith(" same")) &&
        said[0] === "kept same" &&
        said[3] === "kept same",
      said.join(" | "),
    );
  },
  { timeout: 300_000 },
);

test(
  "an edit first naming a part of std, or last naming one, checks the program afresh",
  () => {
    const uses = `import { f } from "./lib.fsh";\nfunction main(): void {\n  console.log(f());\n}\n`;
    const lib = `export function f(): string {\n  return "a";\n}\n`;
    const said = editedIn(uses, lib, [
      ['return "a"', 'return "b"'],
      ['return "b"', "return new Date(0).toISOString()"],
      ["Date(0)", "Date(1)"],
      [
        "return new Date(1).toISOString()",
        'return new TextEncoder().encode("hi").toBase64()',
      ],
      ['return new TextEncoder().encode("hi").toBase64()', 'return "a"'],
    ]);
    const want = [
      "kept same",
      "afresh same",
      "kept same",
      "afresh same",
      "afresh same",
    ];
    assert(said.join(" | ") === want.join(" | "), said.join(" | "));
  },
  { timeout: 300_000 },
);

test(
  "an edit to a method's body, and one moving a class, are checked again from what watch kept",
  () => {
    const said = edited([
      ["return this.v;", "return this.v + 1;"],
      ["return n * 2;", "const k = 2;\n  return n * k;"],
      ["return this.v + 1;", "const w = this.v;\n    return w + 2;"],
    ]);
    assert(
      said.join("; ") === "kept same; kept same; kept same",
      said.join("; "),
    );
  },
  { timeout: 120_000 },
);

test(
  "an error leaves nothing kept, so the build after it checks afresh",
  () => {
    const said = edited([
      ["return n * 2;", "return m * 2;"],
      ["return m * 2;", "return n * 2;"],
    ]);
    assert(said.join("; ") === "error same; afresh same", said.join("; "));
  },
  { timeout: 120_000 },
);

const GENERIC = `export class Holder<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  count(): i64 {
    return 1;
  }
}
`;

test(
  "an edit to a generic class's method is checked again in every instance of the class",
  () => {
    const uses = `import { Holder } from "./lib.fsh";

function main() {
  console.log(new Holder<i64>(3).count(), new Holder<string>("s").count());
}
`;
    const said = editedIn(uses, GENERIC, [
      ["    return 1;", "    const w = 2;\n    return w;"],
    ]);
    assert(said.join("; ") === "kept same", said.join("; "));
  },
  { timeout: 120_000 },
);

const CHAIN = `export function label(n: i64) {
  return n * 2;
}

export function wrap(n: i64) {
  return label(n);
}
`;

const CALLS = `import { label, wrap } from "./lib.fsh";

function main() {
  console.log(wrap(2));
}
`;

test(
  "an edit changing what a function gives, or its signature, is checked afresh",
  () => {
    const said = editedIn(CALLS, CHAIN, [
      ["  return n * 2;", "  return `${n}`;"],
      ["  return `${n}`;", "  return n + 1;"],
      [
        "export function label(n: i64) {",
        "export function label(n: i64): i64 {",
      ],
      [
        "export function label(n: i64): i64 {",
        "export function label(k: i64, j: i64 = 1): i64 {\n  const n = k * j;",
      ],
    ]);
    assert(
      said.every((each) => each === "afresh same"),
      said.join("; "),
    );
  },
  { timeout: 120_000 },
);

test(
  "a changed type reaches a caller by two paths, one of them longer",
  () => {
    const uses = `import { b, c } from "./lib.fsh";\nfunction main() {\n  console.log(b());\n  const x = c();\n  console.log(typeof x, x);\n}\n`;
    const lib = `export function b() {\n  return 2;\n}\n\nexport function a() {\n  return b();\n}\n\nexport function c() {\n  return a();\n}\n`;
    const said = editedIn(uses, lib, [
      ["return 2;", "return 2.5;"],
      ["return 2.5;", 'return "s";'],
    ]);
    assert(
      said.every((each) => each === "afresh same"),
      said.join(" | "),
    );
  },
  { timeout: 120_000 },
);

test(
  "an instance passed as an interface is checked against it again when its method's type changes",
  () => {
    const uses = `import { v } from "./lib.fsh";\nclass A {\n  get() {\n    return v();\n  }\n}\nfunction use(x: { get(): i64 }): i64 {\n  return x.get() + 1;\n}\nfunction main() {\n  console.log(use(new A()));\n}\n`;
    const said = editedIn(uses, `export function v() {\n  return 7;\n}\n`, [
      ["return 7;", 'return "t";'],
    ]);
    assert(said.join(" | ") === "error same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "an edit to a generator another delegates to reaches the one delegating",
  () => {
    const uses = `import { gn } from "./lib.fsh";\nfunction* over(): Generator<i64> {\n  yield* gn(2);\n  yield 100;\n}\nfunction main() {\n  console.log([...over()]);\n}\n`;
    const lib = `export function* gn(n: i64): Generator<i64> {\n  const { a } = { a: n };\n  yield a;\n  yield a + 1;\n}\n`;
    const said = editedIn(uses, lib, [
      ["yield a + 1;", "yield a + 2;"],
      [
        "  const { a } = { a: n };\n  yield a;\n  yield a + 2;",
        "  yield n * 2;",
      ],
      ["yield n * 2;", "for (let i = 0; i < n; i++) yield i;"],
    ]);
    assert(
      said.join(" | ") === "kept same | afresh same | afresh same",
      said.join(" | "),
    );
  },
  { timeout: 120_000 },
);

test(
  "an edit keeps the instance a call through an intersection runs",
  () => {
    const uses = `import { f } from "./lib.fsh";\nfunction main() {\n  console.log(f<{ b: boolean }>({ a: 3, b: true }));\n}\n`;
    const lib = `export function f<T>(t: T & { a: i64 }): i64 {\n  return t.a;\n}\n`;
    const said = editedIn(uses, lib, [["return t.a;", "return t.a + 1;"]]);
    assert(said.join(" | ") === "kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "an edit that keeps a closure its function only called, or only calls one it kept, reaches its callers",
  () => {
    const uses = `import { ap } from "./lib.fsh";\nfunction main() {\n  const k = 3;\n  console.log(ap((x) => x + 1), ap((x) => x * k));\n}\n`;
    const lib = `export function ap(f: (x: i64) => i64): i64 {\n  return f(1);\n}\n`;
    const said = editedIn(uses, lib, [
      ["return f(1);", "const g = f;\n  return g(1) + g(2);"],
      ["const g = f;\n  return g(1) + g(2);", "return f(1);"],
    ]);
    assert(said.join(" | ") === "afresh same | afresh same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "an edit that keeps a closure another function hands on reaches that function's callers",
  () => {
    const uses = `import { ap } from "./lib.fsh";\nfunction main() {\n  const k = 3;\n  console.log(ap((x) => x + 1), ap((x) => x * k));\n}\n`;
    const lib = `function on(f: (x: i64) => i64): i64 {\n  return f(7);\n}\n\nexport function ap(f: (x: i64) => i64): i64 {\n  return on(f);\n}\n`;
    const said = editedIn(uses, lib, [
      ["return f(7);", "const g = f;\n  return g(7) + g(8);"],
      ["const g = f;\n  return g(7) + g(8);", "return f(7);"],
    ]);
    assert(said.join(" | ") === "afresh same | afresh same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a call that makes two instances share code reaches the caller that was there before",
  () => {
    const uses = `import { one, more } from "./lib.fsh";\nfunction main() {\n  console.log(one(), more(2));\n}\n`;
    const lib = `function ap(f: (x: i64) => i64): i64 {\n  return f(1);\n}\n\nexport function one(): i64 {\n  return ap((x) => x + 1);\n}\n\nexport function more(k: i64): i64 {\n  return k;\n}\n`;
    const said = editedIn(uses, lib, [
      ["return k;", "return ap((x) => x * k);"],
      ["return ap((x) => x * k);", "return k;"],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a call that makes two instances share code reaches a caller that borrows a string",
  () => {
    const uses = `import { one, more } from "./lib.fsh";\nfunction main() {\n  console.log(one("abc".repeat(9)), more(2));\n}\n`;
    const lib = `function ap(f: (x: i64) => i64): i64 {\n  return f(1);\n}\n\nexport function one(s: string): i64 {\n  return ap((x) => x + (s.length as i64));\n}\n\nexport function more(k: i64): i64 {\n  return k;\n}\n`;
    const said = editedIn(uses, lib, [
      ["return k;", "return ap((x) => x * k);"],
      ["return ap((x) => x * k);", "return k;"],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "an edit that writes to a string parameter, or stops, reaches callers borrowing that string themselves",
  () => {
    const uses = `import { twice } from "./lib.fsh";\nfunction main() {\n  const t = "ab".repeat(20);\n  console.log(twice(t), t);\n}\n`;
    const lib = `export function twice(s: string): string {\n  return put(s, s) + s;\n}\n\nfunction put(a: string, b: string): string {\n  return a + b;\n}\n`;
    const said = editedIn(uses, lib, [
      ["return a + b;", 'b = "n" + a;\n  return b;'],
      ['b = "n" + a;\n  return b;', "return a + b;"],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "an edit that writes to a string parameter reaches a closure calling the function and a use of it as a value",
  () => {
    const uses = `import { put } from "./lib.fsh";\nfunction on(f: (s: string) => string): string {\n  return f("z".repeat(20));\n}\nfunction main() {\n  const f = (x: string): string => put(x);\n  console.log(f("a"), on(put));\n}\n`;
    const lib = `export function put(s: string): string {\n  return s + "1";\n}\n`;
    const said = editedIn(uses, lib, [
      ['return s + "1";', 's = "n";\n  return s;'],
      ['s = "n";\n  return s;', 'return s + "1";'],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "an edit that writes to a method's string parameter reaches its slot in a Dyn's vtable",
  () => {
    const uses = `import { A, type S } from "./lib.fsh";\nfunction run(d: Dyn<S>, s: string): string {\n  return d.go(s);\n}\nfunction main() {\n  console.log(run(new A(), "a"));\n}\n`;
    const lib = `export interface S {\n  go(s: string): string;\n}\n\nexport class A {\n  go(s: string): string {\n    return s;\n  }\n}\n`;
    const said = editedIn(uses, lib, [
      ["return s;", 's = "g" + s;\n    return s;'],
      ['s = "g" + s;\n    return s;', "return s;"],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a first call of a closure nothing called before reaches the callers giving it",
  () => {
    const uses = `import { ap } from "./lib.fsh";\nfunction main() {\n  const k = 3;\n  console.log(ap((x) => x + 1), ap((x) => x * k));\n}\n`;
    const lib = `export function ap(f: (x: i64) => i64): i64 {\n  return 4;\n}\n`;
    const said = editedIn(uses, lib, [
      ["return 4;", "return f(1);"],
      ["return f(1);", "return 4;"],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "dropping the first closure a function was given leaves its other callers their own",
  () => {
    const uses = `import { one, two } from "./lib.fsh";\nfunction main() {\n  console.log(one(3, 4), two(2));\n}\n`;
    const lib = `function ap(f: (x: i64) => i64, n: i64): i64 {\n  return f(n);\n}\n\nexport function one(k: i64, j: i64): i64 {\n  return ap((x) => x + k + j, 1);\n}\n\nexport function two(k: i64): i64 {\n  return ap((x) => x * k, 5);\n}\n`;
    const said = editedIn(uses, lib, [
      ["return ap((x) => x + k + j, 1);", "return k + j;"],
      ["return k + j;", "return ap((x) => x + k + j, 1);"],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a closure that wrote to a string parameter, edited not to, leaves its function lending it",
  () => {
    const uses = `import { ap } from "./lib.fsh";\nfunction main() {\n  console.log(ap("a".repeat(20)));\n}\n`;
    const lib = `function put(s: string): string {\n  return s + "!";\n}\n\nexport function ap(s: string): string {\n  const h = (): void => {\n    s = "w";\n  };\n  h();\n  return put(s) + s;\n}\n`;
    const said = editedIn(uses, lib, [
      ['s = "w";', "console.log(1);"],
      ["console.log(1);", 's = "w";'],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "an error only an instance nothing asks for any more would give isn't reported",
  () => {
    const uses = `import { run } from "./lib.fsh";\nfunction main() {\n  console.log(run(3));\n}\n`;
    const lib = `const triple = (x: i64): i64 => x * 3;\n\nexport function ap(f: (x: i64) => i64, n: i64): i64 {\n  return [n, 2].reduce((a, x) => a + f(x), 0);\n}\n\nexport function run(k: i64): i64 {\n  return ap((x) => x - k, 1);\n}\n`;
    const said = editedIn(uses, lib, [
      ["return ap((x) => x - k, 1);", "return k;"],
      [
        "return [n, 2].reduce((a, x) => a + f(x), 0);",
        "const g = f;\n  if (n <= 0) return g(0);\n  return ap(triple, 0) + g(1);",
      ],
    ]);
    assert(said.join(" | ") === "kept same | afresh same", said.join(" | "));
  },
  { timeout: 120_000 },
);

const CLAIMED = `export function claim(y: i64): void {
  assert(y > 5);
}

export function quiet(): i64 {
  // fish-ignore-next-line W0001
  const unused = 1;
  return 2;
}
`;

test(
  "an edited body's assertion shows its condition, and a comment in it still turns a warning off",
  () => {
    const said = editedIn(
      `import { claim, quiet } from "./lib.fsh";\nfunction main() {\n  claim(quiet() + 9);\n}\n`,
      CLAIMED,
      [
        ["assert(y > 5)", "assert(y > 6)"],
        ["return 2;", "return 3;"],
        ["assert(y > 6)", "assert(y > 2 + 5)"],
        ["  // fish-ignore-next-line W0001\n", ""],
      ],
    );
    assert(
      said.join(" | ") === "kept same | kept same | kept same | kept same",
      said.join(" | "),
    );
  },
  { timeout: 120_000 },
);

const HELD = `import { one, two } from "./lib.fsh";
function main() {
  one();
  two();
}
`;

const USED = `one(): void {
  // a note
  let m = new WeakMap<Rc<string>, i64[]>();
  m.set(new Rc("k"), [1]);
  console.log(new Box<i64>(3) === new Box<i64>(4), none("s") === undefined);
}`;

const HOLDS = `class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  equals(o: Ref<Box<T>>): boolean {
    return true;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("dropped");
  }
}

function none<T>(_x: T): Box<T> | undefined {
  return undefined;
}

export function one(): void {
  let m = new WeakMap<Rc<string>, i64[]>();
  m.set(new Rc("k"), [1]);
  console.log(new Box<i64>(3) === new Box<i64>(4), none("s") === undefined);
}

export function two(): void {
  let m = new WeakMap<Rc<string>, i64[]>();
  m.set(new Rc("k"), [1]);
  console.log(new Box<i64>(3) === new Box<i64>(4), none("s") === undefined);
}
`;

test(
  "a generic class keeps its disposer and equals whichever function using it is edited",
  () => {
    const said = editedIn(HELD, HOLDS, [
      ["one(): void {", "one(): void {\n  // a note"],
      [USED, 'one(): void {\n  console.log("none");\n}'],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

const STORES = `import { say } from "./lib.fsh";
function main() {
  say();
}
`;

const STORED = `interface Sink {
  write(s: string): void;
}
class Name {
  text = "con";
  [Symbol.dispose](): void {
    console.log("bye", this.text);
  }
}
export class Plain {
  write(s: string): void {
    console.log(s);
  }
}
export class Named {
  name = shared(new Name());
  write(s: string): void {
    console.log(this.name.text, s);
  }
}
function sink(): Dyn<Sink> {
  return new Plain();
}
const log: Lazy<Dyn<Sink>> = lazy(() => sink());
export function say(): void {
  log.write("said");
}
`;

test(
  "a lazy const holding a Dyn is dropped by what the program stores in one now",
  () => {
    const said = editedIn(STORES, STORED, [
      ["return new Plain();", "return new Named();"],
      ["return new Named();", "return new Plain();"],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a generic function storing in a Dyn, left with no call and then called again, still has what its Dyn runs",
  () => {
    const uses = `import { run } from "./lib.fsh";\nfunction main() {\n  run();\n}\n`;
    const lib = `interface Sink {\n  write(s: string): void;\n}\nexport class Plain {\n  write(s: string): void {\n    console.log(s);\n  }\n}\nexport function put<T extends Sink>(v: T): Dyn<Sink> {\n  return v;\n}\nexport function run(): void {\n  put(new Plain()).write("x");\n}\n`;
    const said = editedIn(uses, lib, [
      ['put(new Plain()).write("x");', 'console.log("off");'],
      ['console.log("off");', 'put(new Plain()).write("x");'],
    ]);
    assert(said.join(" | ") === "kept same | kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

const STOWED = `export class Plain {
  n = 1;
}
enum Level {
  Low = "low",
  High = "high",
}
enum Code {
  One = 1,
  Two = 2,
}
function code(v: Ref<unknown>): v is Code {
  return v === 1 || v === 2;
}
function name(v: Ref<unknown>): string {
  if (v === "low") return "is low";
  if (typeof v === "string") return \`string \${v}\`;
  if (v === 1) return "one";
  if (typeof v === "number") return \`number \${v}\`;
  return "other";
}
export function write(): void {
  console.log(JSON.stringify([1]));
}
export function run(): void {
  let all: unknown[] = [];
  all.push(Level.Low);
  all.push(Code.One);
  all.push(Level.High);
  all.push("low".trim());
  for (const v of all) console.log(name(v), code(v));
}
`;

test(
  "what an unknown holds follows each edit, and what a check of one finds doesn't depend on it",
  () => {
    const said = editedIn(
      `import { run, write } from "./lib.fsh";\nfunction main() {\n  run();\n  write();\n}\n`,
      STOWED,
      [
        [
          "  all.push(Level.Low);\n",
          "  all.push(Level.Low);\n  all.push(7);\n",
        ],
        ["  all.push(7);\n", "  all.push(7);\n  all.push([1]);\n"],
        ["  all.push([1]);\n", ""],
        ["  all.push(7);\n", ""],
        [
          "  return v === 1 || v === 2;",
          '  console.log("in");\n  return v === 1 || v === 2;',
        ],
        [
          '  if (v === "low") return "is low";',
          '  console.log("in");\n  if (v === "low") return "is low";',
        ],
        [
          "console.log(JSON.stringify([1]));",
          'const v: unknown = "a";\n  console.log(JSON.stringify(v));',
        ],
        [
          'const v: unknown = "a";\n  console.log(JSON.stringify(v));',
          "console.log(JSON.stringify([1]));",
        ],
        // A `Plain` has no JSON, but nothing writes an `unknown` as it any more.
        [
          "  all.push(Level.Low);\n",
          "  all.push(Level.Low);\n  all.push(new Plain());\n",
        ],
      ],
    );
    assert(
      said.every((each) => each === "kept same"),
      said.join(" | "),
    );
  },
  { timeout: 300_000 },
);

test(
  "a getter an edit gives an object, or takes away, reaches what other bodies destructure",
  () => {
    const uses = `import { made, read } from "./lib.fsh";\nfunction main() {\n  made();\n  read();\n}\n`;
    const lib = `class Inner {\n  a = "a".trim();\n  b = 2;\n}\nclass Outer {\n  inner = new Inner();\n}\nexport function made(): void {\n  const o = { inner: 1 };\n  console.log(o.inner);\n}\nexport function read(): void {\n  const o = new Outer();\n  const { a, b } = o.inner;\n  console.log(a, b);\n}\n`;
    const said = editedIn(uses, lib, [
      ["{ inner: 1 }", "{ get inner() { return 1; } }"],
      ["{ get inner() { return 1; } }", "{ inner: 1 }"],
    ]);
    assert(
      said.every((each) => each.endsWith(" same")),
      said.join(" | "),
    );
  },
  { timeout: 120_000 },
);

test(
  "a value held for a return while a disposer is awaited is named the same wherever the return is",
  () => {
    const uses = `import { run } from "./lib.fsh";\nasync function main() {\n  console.log(await run());\n}\n`;
    const lib = `class Open {\n  async [Symbol.asyncDispose](): Promise<void> {\n    console.log("closed");\n  }\n}\nexport async function run(): Promise<i64> {\n  await using _open = new Open();\n  console.log("x");\n  return 1 + 2;\n}\n`;
    const said = editedIn(uses, lib, [
      ['console.log("x");', 'console.log("x");\n  console.log("y");'],
    ]);
    assert(said.join(" | ") === "kept same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a disposer that may panic, of a class an edit stops using, no longer holds back a '@noPanic' function",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    let text = `export class Risky<T> {\n  v: T;\n  at: usize;\n  constructor(v: T, at: usize) {\n    this.v = v;\n    this.at = at;\n  }\n  [Symbol.dispose](): void {\n    const xs = [1, 2];\n    console.log(xs[this.at]);\n  }\n}\nexport class Job {\n  p: Promise<i64>;\n  constructor(p: Promise<i64>) {\n    this.p = p;\n  }\n}\n@noPanic\nexport function toss(j: Job): Job | null {\n  return j;\n}\nfunction main() {\n  const _r = new Risky<string>("a", 1);\n}\n`;
    write(entry, text);
    let last = compiledFrom(entry, undefined);
    for (const [from, to] of [
      ['  const _r = new Risky<string>("a", 1);', '  console.log("x");'],
      ["  return j;", "  return null;"],
    ]) {
      text = text.replace(from, to);
      write(entry, text);
      last = compiledFrom(entry, last.kept);
      assert(
        last.kept !== undefined && last.kept!.carried > 0,
        `the edit to '${to}' wasn't built from what was kept`,
      );
      const said = compared(entry, last.made);
      assert(said === undefined, said ?? "");
    }
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "an object with a method keeps its name when an edit changes a file loaded before it",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    const uses = `import { run } from "./lib.fsh";\nfunction main() {\n  run();\n}\n`;
    write(entry, uses);
    write(
      join(dir, "lib.fsh"),
      `export function run(): void {\n  const o = { n: 1, twice() { return this.n * 2; } };\n  console.log(o.twice());\n}\n`,
    );
    const first = compiledFrom(entry, undefined);
    write(entry, uses.replace("run();", "run();\n  console.log(1 + 2);"));
    const next = compiledFrom(entry, first.kept);
    assert(
      next.kept !== undefined && next.kept!.carried > 0,
      "the edit was built afresh",
    );
    const said = compared(entry, next.made);
    assert(said === undefined, said ?? "");
    removed(dir);
  },
  { timeout: 120_000 },
);

const FRAMED = `import { run } from "./lib.fsh";
async function main() {
  await run();
}
`;

const FRAMES = `class Seen {
  at: Ref<string>;
  constructor(at: Ref<string>) {
    this.at = at;
  }
  [Symbol.dispose](): void {
    console.log("seen", this.at);
  }
}
async function part(): Promise<i64> {
  const text = "text".trim();
  await sleep(1);
  console.log(text);
  return 1;
}
export async function run(): Promise<void> {
  console.log(await Promise.race([part(), part()]));
}
`;

test(
  "a disposer an edit adds to an async function's frame, or takes away, reaches whatever drops the frame",
  () => {
    const said = editedIn(FRAMED, FRAMES, [
      [".trim();\n", ".trim();\n  const _seen = new Seen(text);\n"],
      ["  const _seen = new Seen(text);\n", ""],
    ]);
    assert(said.join(" | ") === "afresh same | afresh same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a program's first console.group, and its last taken away, reaches the prints of functions it calls",
  () => {
    const uses = `import { shown } from "./lib.fsh";\nfunction main() {\n  shown();\n}\n`;
    const lib = `function inner(): void {\n  console.log("in");\n}\n\nexport function shown(): void {\n  console.log("g");\n  inner();\n}\n`;
    const said = editedIn(uses, lib, [
      ['console.log("g");', 'console.group("g");'],
      ['console.group("g");', 'console.group("h");'],
      ['console.group("h");', 'console.log("g");'],
    ]);
    assert(
      said.join(" | ") === "kept same | kept same | kept same",
      said.join(" | "),
    );
  },
  { timeout: 120_000 },
);

test(
  "a class an edit adds to JSX reaches the stylesheet the program serves",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    write(
      join(dir, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[jsx]\nstylesheet = "styles.css"\n`,
    );
    write(join(dir, "styles.css"), ".card { top: 0; }\n.title { left: 0; }\n");
    const page = (names: string) =>
      `function page(): string {\n  return <p class="${names}">x</p>.toString();\n}\nfunction main() {\n  console.log(page(), Html.stylesheet());\n}\n`;
    write(entry, page("card"));
    let last = compiledFrom(entry, undefined);
    for (const names of ["card title", "title"]) {
      write(entry, page(names));
      const next = compiledFrom(entry, last.kept);
      const differs = compared(entry, next.made);
      assert(differs === undefined, `${names}: ${differs ?? ""}`);
      last = next;
    }
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "a finally an edit adds or takes away is run, or not, by a cancel in another function",
  () => {
    const uses = `import { slow } from "./lib.fsh";\nasync function quick(): Promise<i64> {\n  return 9;\n}\nasync function main() {\n  console.log(await Promise.race([slow(1), quick()]));\n}\n`;
    const plain = "await sleep(20);\n  return n;";
    const guarded =
      'try {\n    await sleep(20);\n    return n;\n  } finally {\n    console.log("fin");\n  }';
    const lib = `export async function slow(n: i64): Promise<i64> {\n  ${plain}\n}\n`;
    const said = editedIn(uses, lib, [
      [plain, guarded],
      [guarded, plain],
    ]);
    assert(said.join(" | ") === "afresh same | afresh same", said.join(" | "));
  },
  { timeout: 120_000 },
);

test(
  "a dependency's edited code is held to its capabilities",
  () => {
    const dir = scratch("fish-incremental-");
    const entry = join(dir, "main.fsh");
    const lib = join(dir, "dep", "src", "lib.fsh");
    write(
      join(dir, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[dependencies]\ndep = { path = "dep" }\n`,
    );
    write(
      join(dir, "dep", "fish.toml"),
      `[package]\nname = "dep"\nversion = "0.1.0"\ncapabilities = []\n`,
    );
    write(
      entry,
      `import { one } from "dep";\nfunction main() {\n  console.log(one());\n}\n`,
    );
    write(lib, `export function one(): i64 {\n  return 1;\n}\n`);
    const first = compiledFrom(entry, undefined);
    assert(first.kept !== undefined, "the first build failed");
    write(lib, `export function one(): i64 {\n  return unsafe { 2 };\n}\n`);
    const next = compiledFrom(entry, first.kept);
    assert(
      next.made instanceof CompileError && next.made.code === "E0910",
      "the edit was built",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "an edit to a body checked again for what a closure in it replaces matches a clean build",
  () => {
    const uses = `import { plain, shown } from "./lib.fsh";

function main() {
  plain();
  shown(1);
  shown("x");
}
`;
    const lib = `function clear(s: Mut<string | null>): void {
  s = null;
}

function word(): string | null {
  return "kept";
}

export function plain(): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    console.log("plain", typeof s, s);
    clear(s);
  };
  c();
  c();
}

export function shown<T>(x: Ref<T>): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    console.log("shown", typeof s, s, x);
    clear(s);
  };
  c();
  c();
}
`;
    const said = editedIn(uses, lib, [
      ['"plain", typeof s, s', '"again", s, typeof s'],
      ['"shown", typeof s, s, x', '"again", x, s, typeof s'],
      [
        '"again", s, typeof s);\n    clear(s);',
        '"last", s);\n    let t = word();\n    clear(t);',
      ],
      [
        '"again", x, s, typeof s);\n    clear(s);',
        '"last", x, s);\n    let t = word();\n    clear(t);',
      ],
    ]);
    assert(
      said.join("; ") === "kept same; kept same; kept same; kept same",
      said.join("; "),
    );
  },
  { timeout: 300_000 },
);

const SHAPED = `import { scale, sum, Box } from "./lib.fsh";

function main() {
  console.log(scale(3), scale(3, 5), sum({ a: 1, b: 2 }), new Box().get(), new Box().get(4));
}
`;

const SHAPES = `export function scale(n: i64, k: i64 = 2): i64 {
  return n * k;
}

export function sum({ a, b }: { a: i64; b: i64 }): i64 {
  return a + b;
}

export class Box {
  v: i64 = 4;
  get(k: i64 = 1): i64 {
    return this.v * k;
  }
}
`;

test(
  "an edit to a body taking a default or destructured parameter is checked afresh and matches a clean build",
  () => {
    const said = editedIn(SHAPED, SHAPES, [
      ["  return n * k;", "  const m = n * k;\n  return m + 1;"],
      ["  const m = n * k;\n  return m + 1;", "  return n;"],
      ["  return a + b;", "  return a * b + 1;"],
      ["  return a * b + 1;", "  return a;"],
      ["    return this.v * k;", "    return this.v + k;"],
      ["    return this.v + k;", "    return this.v;"],
      [
        "export function scale(n: i64, k: i64 = 2): i64 {",
        "export function scale(n: i64, k: i64 = 3): i64 {",
      ],
    ]);
    assert(
      said.every((each) => each === "afresh same"),
      said.join("; "),
    );
  },
  { timeout: 300_000 },
);

const KEYED = `import { Box } from "./lib.fsh";

function main() {
  const b = new Box();
  console.log(b.size(), b.other());
}
`;

const KEYS = `const K = "size";
const L = "other";

export class Box {
  [K](): i64 {
    return 1;
  }
  [L](): i64 {
    return 2;
  }
}
`;

test(
  "an edit to a body under a computed name is checked afresh and matches a clean build",
  () => {
    const said = editedIn(KEYED, KEYS, [
      ["    return 2;", "    return 3;"],
      ["    return 1;", "    return 5;"],
    ]);
    assert(said.join("; ") === "afresh same; afresh same", said.join("; "));
  },
  { timeout: 300_000 },
);

const WAITS = `import { waits } from "./lib.fsh";

async function main() {
  await waits();
}
`;

const WAITING = `type Kept = { xs: string[]; n: i64 };

async function added(r: Rc<Kept>): Promise<string> {
  await sleep(0);
  r.update((k) => {
    k.xs = [...k.xs, "more"];
  });
  return "added";
}

function shown(xs: Ref<string[]>, by: string): void {
  console.log(xs.join(), by);
}

async function plain(r: Rc<Kept>, y: boolean): Promise<void> {
  shown(r.xs, await added(r.clone()));
  console.log(y ? r.xs : [], await added(r.clone()));
}

async function each<T>(x: T, r: Rc<Kept>): Promise<T> {
  shown(r.xs, await added(r.clone()));
  return x;
}

export async function waits(): Promise<void> {
  const r = new Rc<Kept>({ xs: ["a"], n: 1 });
  await plain(r.clone(), true);
  console.log(await each(1, r.clone()), await each("x", r.clone()));
}
`;

test(
  "an edit beside a function that keeps a read across an await builds what a clean build does",
  () => {
    const said = editedIn(WAITS, WAITING, [
      [
        "  console.log(xs.join(), by);",
        "  const s = xs.join();\n  console.log(s, by);",
      ],
      ["  return x;", '  console.log("each");\n  return x;'],
    ]);
    assert(said.join("; ") === "kept same; kept same", said.join("; "));
  },
  { timeout: 300_000 },
);

const TOLD = `import { shown } from "./lib.fsh";

function main() {
  shown(3);
}
`;

// Each `// n` is where an edit puts a body's fault.
const APART = `type Age = i64 & Range<0, 150>;
type Id = Brand<string, "id">;
type Path = \`/\${string}\`;
type Tree = Age | { kids: Tree[] };
type Hi = i64 & Range<200, 300>;

interface Keeper {
  kept: Age | Hi;
  keep(v: Age | Hi): Age | Hi;
}

class Box implements Keeper {
  kept: Age | Hi = 1 as Age;
  keep(v: Age | Hi): Age | Hi {
    return v;
  }
}

function* either(): Generator<Age | Hi, Age | Hi, Age | Hi> {
  return yield 1 as Age;
}

async function soon(): Promise<Age | Hi> {
  return 250 as Hi;
}

class Person {
  age: Age = 1 as Age;
  id: Id = "a" as Id;
  path: Path = "/a";
  ages: Age[] = [];
  of: Map<string, Age> = new Map<string, Age>();
  either: Age | string = "none";
  tree: Tree = 1 as Age;
}

class Holder<T> {
  held: T;
  constructor(held: T) {
    this.held = held;
  }
}

function* counted(): Generator<Age, void, Age> {
  yield 1 as Age;
}

async function aged(): Promise<Age> {
  return 2 as Age;
}

function applied(f: (a: Age) => Age): Age {
  return f(1 as Age);
}

function plain(p: Mut<Person>, x: i64, s: string): void {
  p.age = 2 as Age; // 1
  console.log(p.age, x, s);
}

function held(h: Mut<Holder<Age>>, p: Mut<Person>, x: i64): void {
  h.held = 3 as Age; // 2
  console.log(h.held, p.ages.length, x);
}

function called(x: i64): Age {
  const f = (a: Age): Age => a;
  return applied(f); // 3
}

function drawn(x: i64): void {
  let g = counted();
  console.log(g.next(1 as Age).done, x); // 4
}

async function awaited(x: i64): Promise<void> {
  const a: Age = await aged();
  console.log(a, x); // 5
}

async function carried(x: i64): Promise<void> {
  const c = new Channel<Age | Hi>(2);
  await c.send(250 as Hi);
  let got = await c.receive();
  let all = await Promise.all([soon(), soon()]);
  let k: Dyn<Keeper> = new Box();
  let g = either();
  g.next(1 as Age);
  console.log(got, all[0], k.keep(1 as Age), g.next(250 as Hi).done, x); // 6
}

export function shown(x: i64): void {
  const _carried = carried(x);
  let p = new Person();
  let h = new Holder<Age>(1 as Age);
  plain(p, x, "/s");
  held(h, p, x);
  console.log(called(x));
  drawn(x);
  const _waits = awaited(x);
}
`;

test(
  "an edit that stores a plain value where a refinement, a brand or a pattern goes is refused as a clean build refuses it",
  () => {
    const faults: [string, string][] = [
      ["; // 1", "; p.age = x; // 1"],
      ["; // 1", "; p.id = s; // 1"],
      ["; // 1", "; p.path = s; // 1"],
      ["; // 1", "; p.ages.push(x); // 1"],
      ["; // 1", '; p.of.set("a", x); // 1'],
      ["; // 1", "; p.either = x; // 1"],
      ["; // 1", "; p.tree = x; // 1"],
      ["; // 2", "; h.held = x; // 2"],
      ["return applied(f); // 3", "return f(x); // 3"],
      ["g.next(1 as Age)", "g.next(x)"],
      ["; // 5", "; const b: Age = await aged(); let c = b; c = x; // 5"],
      ["; // 6", "; await c.send(x); // 6"],
      ["; // 6", "; got = x; // 6"],
      ["; // 6", "; all[0] = x; // 6"],
      ["k.keep(1 as Age)", "k.keep(x)"],
      ["; // 6", "; let kept = [k.kept]; kept.push(x); // 6"],
      ["g.next(250 as Hi)", "g.next(x)"],
    ];
    // An edit with no fault first, so the check each fault meets is one codegen has laid out twice.
    const said = faults.map(([from, to]) =>
      editedIn(TOLD, APART, [
        ["console.log(p.age, x, s);", "console.log(p.age, s, x);"],
        [from, to],
      ]).join("; "),
    );
    assert(
      said.every((each) => each === "kept same; error same"),
      said.join("\n"),
    );
  },
  { timeout: 600_000 },
);

test(
  "multi-round line-shifting edits remap diagnostic spans to match a clean check",
  () => {
    const dir = scratch("fish-inc-spans-");
    const entry = join(dir, "main.fsh");
    const lib = join(dir, "lib.fsh");
    write(entry, 'import { f } from "./lib.fsh";\nfunction main() { console.log(f(1)); }\n');
    let src = "export function f(n: i64): i64 {\n  return n + 1;\n}\n";
    write(lib, src);
    let queries = new Queries(entry, undefined, new Map<string, string>());
    let looked: string[] = [];
    let kept = driven(queries, looked, undefined);

    // Round 1: insert blank lines above `f` so spans shift down.
    src = "\n\n\n" + src;
    write(lib, src);
    kept = driven(queries, looked, kept);

    // Round 2: insert more lines inside `f` and introduce a warning (unused local).
    src = src.replace("return n + 1;", "\n  const unused = n;\n  return n + 1;");
    write(lib, src);
    kept = driven(queries, looked, kept);

    const clean = driven(queries, looked, undefined);
    const incFmt = kept.checked.warnings.map((w) => formatError(w, lib, src)).join("\n");
    const cleanFmt = clean.checked.warnings.map((w) => formatError(w, lib, src)).join("\n");
    assert(incFmt.includes("W0001"), `expected W0001, got:\n${incFmt}`);
    assert(incFmt === cleanFmt, `incremental:\n${incFmt}\nclean:\n${cleanFmt}`);
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "simultaneous edits to two modules, deleting an imported file, and constructor/accessor edits match clean builds",
  () => {
    const dir = scratch("fish-inc-multi-");
    const entry = join(dir, "main.fsh");
    const a = join(dir, "a.fsh");
    const b = join(dir, "b.fsh");
    write(
      entry,
      'import { fa } from "./a.fsh";\nimport { Box } from "./b.fsh";\nfunction main() {\n  let box = new Box(fa(2));\n  box.val = box.val + 1;\n  console.log(box.val);\n}\n',
    );
    write(a, "export function fa(n: i64): i64 {\n  return n + 1;\n}\n");
    write(
      b,
      "export class Box {\n  n: i64;\n  constructor(v: i64) {\n    this.n = v;\n  }\n  get val(): i64 {\n    return this.n;\n  }\n  set val(v: i64) {\n    this.n = v;\n  }\n}\n",
    );

    let last = compiledFrom(entry, undefined);
    // Simultaneous edit to a.fsh and b.fsh (including constructor and getter/setter bodies).
    write(a, "export function fa(n: i64): i64 {\n  return n + 10;\n}\n");
    write(
      b,
      "export class Box {\n  n: i64;\n  constructor(v: i64) {\n    this.n = v * 2;\n  }\n  get val(): i64 {\n    return this.n + 1;\n  }\n  set val(v: i64) {\n    this.n = v + 2;\n  }\n}\n",
    );
    const next = compiledFrom(entry, last.kept);
    const diff = compared(entry, next.made);
    assert(diff === undefined, `simultaneous + ctor/accessor mismatch: ${diff ?? ""}`);

    // Deleting an imported file must fail cleanly instead of reusing stale state.
    try {
      rmSync(a);
    } catch (e) {
      assert(false, e.message);
    }
    const deleted = compiledFrom(entry, next.kept);
    assert(deleted.kept === undefined, "expected error after deleting imported file");
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "new Queries(..., true) lifts test and fuzz blocks in a file without main",
  () => {
    const dir = scratch("fish-inc-editing-");
    const file = join(dir, "spec.fsh");
    write(
      file,
      'test("adds", () => {\n  const x: i64 = 1 + 2;\n  assert(x === 3, "ok");\n});\nfuzz("echo", (b: u8[]) => {\n  assert(b.length >= 0, "ok");\n});\n',
    );
    let queries = new Queries(file, undefined, new Map<string, string>(), true);
    let looked: string[] = [];
    const ok = driven(queries, looked, undefined);
    assert(ok.checked.tables.counts.checks > 0, "editing=true checked nothing");

    // Introduce a type error inside the lifted test block and verify editing=true catches it.
    queries.open.set(
      file,
      'test("adds", () => {\n  const x: i64 = "bad";\n  assert(x === 3, "ok");\n});\n',
    );
    let sawError = false;
    try {
      queries.checked(cachedSession(), looked, ok);
    } catch (e) {
      if (e instanceof CompileError) sawError = true;
    }
    assert(sawError, "editing=true did not report type error inside lifted test block");
    removed(dir);
  },
  { timeout: 120_000 },
);
