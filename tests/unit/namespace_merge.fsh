// Declaration merging of a namespace with a function, class, or enum, both within a file
// and across module boundaries, compiled and run with FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

// Compiles a single-file program with the compiler in src/, runs it under FISH_LEAKS=1,
// and asserts zero warnings, zero stderr, exit status 0, and exact stdout.
function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-ns-merge-${name}-`));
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

// Compiles a multi-file program (files[0] is the entry point), runs it under FISH_LEAKS=1,
// and asserts exact stdout.
function runsMulti(
  name: string,
  files: [string, string][],
  expected: string,
): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-ns-merge-${name}-`));
    for (const [rel, content] of files) writeFileSync(join(dir, rel), content);
    const entry = join(dir, files[0]![0]);
    const entrySrc = files[0]![1];
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), entry, out))
        warnings.push(formatError(w, entry, entrySrc, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, entry, entrySrc));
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

// Asserts that compiling `src` fails with a CompileError whose message contains `fragment`.
function refuses(name: string, src: string, fragment: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-ns-merge-err-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let got = "";
    try {
      build(cachedSession(), program, out);
    } catch (e) {
      if (e instanceof CompileError) got = `${e.code}: ${e.message}`;
      else assert(false, `${name}: unexpected error: ${e.message}`);
    }
    assert(
      got !== "",
      `${name}: expected compile error containing '${fragment}', but it compiled`,
    );
    assert(
      got.includes(fragment),
      `${name}: expected error containing '${fragment}', got '${got}'`,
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

// Asserts that compiling a multi-file program fails with a CompileError containing `fragment`.
function refusesMulti(
  name: string,
  files: [string, string][],
  fragment: string,
): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-ns-merge-err-${name}-`));
    for (const [rel, content] of files) writeFileSync(join(dir, rel), content);
    const entry = join(dir, files[0]![0]);
    const out = join(dir, name);
    let got = "";
    try {
      build(cachedSession(), entry, out);
    } catch (e) {
      if (e instanceof CompileError) got = `${e.code}: ${e.message}`;
      else assert(false, `${name}: unexpected error: ${e.message}`);
    }
    assert(
      got !== "",
      `${name}: expected compile error containing '${fragment}', but it compiled`,
    );
    assert(
      got.includes(fragment),
      `${name}: expected error containing '${fragment}', got '${got}'`,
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

test("function merged with namespace in both orders and multiple blocks", () => {
  runs(
    "fn_ns",
    `function greet(name: string): string {
  return \`\${greet.prefix} \${name}\`;
}
namespace greet {
  export const prefix = "hello";
  export type Name = string;
  function shout(s: string): string {
    return s.toUpperCase();
  }
  export function loud(n: Name): string {
    return shout(greet(n));
  }
}
namespace greet {
  export const suffix = "!";
  export function full(n: Name): string {
    return greet(n) + suffix;
  }
}

namespace before {
  export const factor = 3;
  export function scaled(x: i64): i64 {
    return before(x) * factor;
  }
}
function before(x: i64): i64 {
  return x + 1;
}

function main() {
  const who: greet.Name = "world";
  console.log(greet(who));
  console.log(greet.prefix);
  console.log(greet.loud(who));
  console.log(greet.full(who));
  const fn = greet;
  console.log(fn("fish"));
  console.log(before(4));
  console.log(before.factor);
  console.log(before.scaled(4));
}
`,
    "hello world\nhello\nHELLO WORLD\nhello world!\nhello fish\n5\n3\n15\n",
  );
});

test("generic function merged with namespace", () => {
  runs(
    "generic_fn_ns",
    `function id<T>(x: T): T {
  return x;
}
namespace id {
  export const tag = "identity";
  export type Pair<T> = [T, T];
  export function dup<T>(a: T, b: T): Pair<T> {
    return [id(a), id(b)];
  }
}

function main() {
  console.log(id<i64>(42));
  console.log(id.tag);
  const p: id.Pair<i64> = id.dup<i64>(7, 8);
  console.log(p[0] + p[1]);
}
`,
    "42\nidentity\n15\n",
  );
});

test("class merged with namespace", () => {
  runs(
    "class_ns",
    `class Counter {
  value: i64;
  static readonly kind = "counter";
  constructor(value: i64) {
    this.value = value;
  }
  static zero(): Counter {
    return new Counter(0);
  }
  get(): i64 {
    return this.value;
  }
}
namespace Counter {
  const kind = "private-kind";
  export const step = 5;
  export type Opts = { start: i64 };
  export function from(opts: Opts): Counter {
    return new Counter(opts.start + step);
  }
  export function privateKind(): string {
    return kind;
  }
}

namespace Box {
  export const version = 2;
  export function of<T>(v: T): Box<T> {
    return new Box<T>(v);
  }
}
class Box<T> {
  item: T;
  constructor(item: T) {
    this.item = item;
  }
}

function main() {
  const c1: Counter = new Counter(1);
  const c2: Counter = Counter.zero();
  const opts: Counter.Opts = { start: 10 };
  const c3: Counter = Counter.from(opts);
  console.log(c1.get());
  console.log(c2.get());
  console.log(c3.get());
  console.log(Counter.kind);
  console.log(Counter.step);
  console.log(Counter.privateKind());
  const b: Box<i64> = Box.of<i64>(99);
  console.log(b.item);
  console.log(Box.version);
}
`,
    "1\n0\n15\ncounter\n5\nprivate-kind\n99\n2\n",
  );
});

test("enum merged with namespace", () => {
  runs(
    "enum_ns",
    `enum Color {
  Red = "red",
  Blue = "blue",
}
namespace Color {
  export const count = 2;
  export function label(c: Color): string {
    return match (c) {
      case Color.Red => "R",
      case Color.Blue => "B",
    };
  }
}

namespace Shape {
  export const unit = Shape.Circle(2.0);
  export function area(s: Ref<Shape>): f64 {
    return match (s) {
      case Shape.Circle(r) => 3.0 * r * r,
      case Shape.Square(a) => a * a,
    };
  }
}
enum Shape {
  Circle(f64),
  Square(f64),
}

function main() {
  const c: Color = Color.Red;
  console.log(c);
  console.log(Color.label(c));
  console.log(Color.label(Color.Blue));
  console.log(Color.count);
  console.log(Shape.area(Shape.unit));
  console.log(Shape.area(Shape.Square(5.0)));
}
`,
    "red\nR\nB\n2\n12\n25\n",
  );
});

test("nested namespace with merged function", () => {
  runs(
    "nested_merged",
    `namespace Outer {
  export function add(a: i64, b: i64): i64 {
    return a + b;
  }
  export namespace add {
    export const base = 10;
    export function withBase(x: i64): i64 {
      return add(x, base);
    }
  }
}

function main() {
  console.log(Outer.add(2, 3));
  console.log(Outer.add.base);
  console.log(Outer.add.withBase(4));
}
`,
    "5\n10\n14\n",
  );
});

test("cross-module export and import of merged function, class, and enum", () => {
  runsMulti(
    "cross_module",
    [
      [
        "main.fsh",
        `import { make, make as buildVal, Item, Status } from "./lib.fsh";

function main() {
  const v: make.Val = make(3);
  console.log(v);
  console.log(make.offset);
  console.log(make.shifted(3));
  console.log(buildVal(4));
  console.log(buildVal.offset);

  const it: Item = new Item(5);
  const cfg: Item.Config = { initial: 20 };
  const it2: Item = Item.create(cfg);
  console.log(it.n);
  console.log(Item.tag);
  console.log(it2.n);
  console.log(Item.bonus);

  const st: Status = Status.Ok;
  console.log(Status.describe(st));
  console.log(Status.describe(Status.Err));
  console.log(Status.total);
}
`,
      ],
      [
        "lib.fsh",
        `export function make(x: i64): i64 {
  return x * 2;
}
export namespace make {
  export const offset = 10;
  export type Val = i64;
  export function shifted(x: i64): i64 {
    return make(x) + offset;
  }
}

export class Item {
  n: i64;
  static readonly tag = "item";
  constructor(n: i64) {
    this.n = n;
  }
}
export namespace Item {
  export const bonus = 7;
  export type Config = { initial: i64 };
  export function create(c: Config): Item {
    return new Item(c.initial + bonus);
  }
}

export enum Status {
  Ok,
  Err,
}
export namespace Status {
  export const total = 2;
  export function describe(s: Status): string {
    return match (s) {
      case Status.Ok => "ok",
      case Status.Err => "err",
    };
  }
}
`,
      ],
    ],
    "6\n10\n16\n8\n10\n5\nitem\n27\n7\nok\nerr\n2\n",
  );
});

test("compile errors for collisions and invalid merges", () => {
  refuses(
    "class_static_field_collision",
    `class C {
  static x = 1;
}
namespace C {
  export const x = 2;
}
function main() {}
`,
    "namespace 'C' can't export 'x' because class 'C' already has a static member 'x'",
  );

  refuses(
    "class_static_method_collision",
    `class C {
  static make(): i64 { return 1; }
}
namespace C {
  export function make(): i64 { return 2; }
}
function main() {}
`,
    "namespace 'C' can't export 'make' because class 'C' already has a static member 'make'",
  );

  refuses(
    "enum_variant_collision",
    `enum E {
  A,
  B,
}
namespace E {
  export const A = 1;
}
function main() {}
`,
    "namespace 'E' can't export 'A' because enum 'E' already has a member 'A'",
  );

  refuses(
    "unexported_fn_ns_member",
    `function f(): i64 { return 1; }
namespace f {
  const secret = 2;
}
function main() {
  console.log(f.secret);
}
`,
    "'secret' isn't exported from namespace 'f'",
  );

  refuses(
    "const_ns_collision",
    `const f = 1;
namespace f {
  export const x = 2;
}
function main() {}
`,
    "namespace 'f' can only merge with a function, class, or enum",
  );

  refuses(
    "duplicate_fn_with_ns",
    `function f(): i64 { return 1; }
function f(): i64 { return 2; }
namespace f {
  export const x = 3;
}
function main() {}
`,
    "E",
  );

  refusesMulti(
    "unexported_nested_ns_not_leaked_cross_module",
    [
      [
        "main.fsh",
        `import { Outer } from "./lib.fsh";
function main() {
  console.log(Outer.add.base);
}
`,
      ],
      [
        "lib.fsh",
        `export namespace Outer {
  export function add(a: i64, b: i64): i64 {
    return a + b;
  }
  namespace add {
    export const base = 10;
  }
}
`,
      ],
    ],
    "E",
  );

  refuses(
    "unexported_nested_ns_not_leaked_same_file",
    `namespace Outer {
  export function add(a: i64, b: i64): i64 {
    return a + b;
  }
  namespace add {
    export const base = 10;
  }
}
function main() {
  console.log(Outer.add.base);
}
`,
    "E",
  );
});

test("unexported nested namespace with exported function imports cleanly", () => {
  runsMulti(
    "unexported_nested_ns_import",
    [
      [
        "main.fsh",
        `import { Outer } from "./lib.fsh";

function main() {
  console.log(Outer.add(2, 3));
  console.log(Outer.withBase(4));
}
`,
      ],
      [
        "lib.fsh",
        `export namespace Outer {
  export function add(a: i64, b: i64): i64 {
    return a + b;
  }
  namespace add {
    export const base = 10;
  }
  export function withBase(x: i64): i64 {
    return add(x, add.base);
  }
}
`,
      ],
    ],
    "5\n14\n",
  );
});

test("local variable and parameter shadow a top-level merged function", () => {
  runs(
    "shadow_merged_fn",
    `function f(n: i64): i64 {
  return n + 1;
}
namespace f {
  export const x = 100;
}

function withParam(f: { x: i64 }): i64 {
  return f.x;
}

function main() {
  console.log(f(1));
  console.log(f.x);
  console.log(withParam({ x: 7 }));
  {
    const f = { x: 9 };
    console.log(f.x);
  }
}
`,
    "2\n100\n7\n9\n",
  );
});

test("export default function merged with namespace", () => {
  runsMulti(
    "export_default_fn_ns",
    [
      [
        "main.fsh",
        `import f from "./lib.fsh";

function main() {
  console.log(f(5));
}
`,
      ],
      [
        "lib.fsh",
        `export default function f(n: i64): i64 {
  return n + f.bonus;
}
namespace f {
  export const bonus = 3;
}
`,
      ],
    ],
    "8\n",
  );
});
