// InstanceType<T> resolves constructor types and `typeof Class` to the class instance type,
// compiled and run with FISH_LEAKS=1, alongside compile-time rejections for invalid arguments.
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
    dir = mkdtempSync(join(tmpdir(), `fish-inst-type-${name}-`));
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
// and asserts zero warnings, zero stderr, exit status 0, and exact stdout.
function runsMulti(
  name: string,
  files: [string, string][],
  expected: string,
): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-inst-type-${name}-`));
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
    dir = mkdtempSync(join(tmpdir(), `fish-inst-type-err-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let failed = "";
    try {
      build(cachedSession(), program, out);
    } catch (e) {
      if (e instanceof CompileError) failed = formatError(e, program, src);
      else failed = e.message;
    }
    assert(failed !== "", `${name}: expected compile error, but build succeeded`);
    assert(
      failed.includes(fragment),
      `${name}: expected error containing "${fragment}", got:\n${failed}`,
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

test("InstanceType<typeof A> for concrete class in vars, params, returns, and object fields", () => {
  runs(
    "concrete",
    `class Point {
  constructor(readonly x: i64, readonly y: i64) {}
  sum(): i64 {
    return this.x + this.y;
  }
}
type PointInst = InstanceType<typeof Point>;
type Holder = {
  point: InstanceType<typeof Point>;
};
function shift(p: Ref<PointInst>, dx: i64): InstanceType<typeof Point> {
  return new Point(p.x + dx, p.y);
}
function main(): void {
  const a: InstanceType<typeof Point> = new Point(2, 5);
  const b: PointInst = shift(a, 10);
  const h: Holder = { point: b };
  console.log(a.sum(), h.point.x, h.point.y);
}
`,
    "7 12 5\n",
  );
});

test("InstanceType<typeof Sub> for concrete subclasses of concrete and abstract bases", () => {
  runs(
    "subclasses",
    `abstract class Shape {
  constructor(readonly tag: string) {}
  abstract area(): i64;
}
class Rect extends Shape {
  constructor(readonly w: i64, readonly h: i64) {
    super("rect");
  }
  override area(): i64 {
    return this.w * this.h;
  }
}
class Square extends Rect {
  constructor(side: i64) {
    super(side, side);
  }
}
function describeRect(r: Ref<InstanceType<typeof Rect>>): string {
  return \`\${r.tag}:\${r.area()}\`;
}
function main(): void {
  const r: InstanceType<typeof Rect> = new Rect(3, 4);
  const s: InstanceType<typeof Square> = new Square(5);
  console.log(describeRect(r), s.area());
}
`,
    "rect:12 25\n",
  );
});

test("InstanceType<typeof AppError> for Error and Error subclasses", () => {
  runs(
    "error_subclass",
    `class AppError extends Error {
  readonly code: i64;
  constructor(message: string, code: i64) {
    super(message);
    this.code = code;
  }
}
function makeErr(msg: string, code: i64): InstanceType<typeof AppError> {
  return new AppError(msg, code);
}
function run(): void throws AppError {
  throw makeErr("boom", 42);
}
function main(): void {
  const base: InstanceType<typeof Error> = new Error("plain");
  try {
    run();
  } catch (e) {
    console.log(base.message, e.message, e.code);
  }
}
`,
    "plain boom 42\n",
  );
});

test("InstanceType<typeof Imported> works for named and namespace-imported classes", () => {
  runsMulti(
    "imported",
    [
      [
        "main.fsh",
        `import { Counter } from "./counter.fsh";
import * as models from "./counter.fsh";
type C1 = InstanceType<typeof Counter>;
type C2 = InstanceType<typeof models.Counter>;
function bump(c: Mut<C1>): i64 {
  c.n += 1;
  return c.n;
}
function main(): void {
  let a: C1 = new Counter(10);
  const b: C2 = new models.Counter(20);
  console.log(bump(a), b.n);
}
`,
      ],
      [
        "counter.fsh",
        `export class Counter {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
}
`,
      ],
    ],
    "11 20\n",
  );
});

test("InstanceType<typeof Ns.Widget> works for namespace-qualified classes", () => {
  runs(
    "namespace",
    `namespace Ui {
  export class Widget {
    constructor(readonly label: string) {}
  }
  export namespace Inner {
    export class Badge {
      constructor(readonly count: i64) {}
    }
  }
}
type W = InstanceType<typeof Ui.Widget>;
type B = InstanceType<typeof Ui.Inner.Badge>;
function render(w: Ref<W>, b: Ref<B>): string {
  return \`\${w.label}(\${b.count})\`;
}
function main(): void {
  const w: InstanceType<typeof Ui.Widget> = new Ui.Widget("ok");
  const b: B = new Ui.Inner.Badge(3);
  console.log(render(w, b));
}
`,
    "ok(3)\n",
  );
});

test("InstanceType combines with ConstructorParameters in a factory helper", () => {
  runs(
    "with_ctor_params",
    `class Pair {
  constructor(readonly left: string, readonly right: i64) {}
}
function buildPair(args: ConstructorParameters<typeof Pair>): InstanceType<typeof Pair> {
  return new Pair(args[0], args[1]);
}
function main(): void {
  const p = buildPair(["age", 7]);
  console.log(p.left, p.right);
}
`,
    "age 7\n",
  );
});

test("InstanceType works on constructor types, generic type aliases, and class values", () => {
  runs(
    "ctor_types_and_generics",
    `class Box<T> {
  constructor(readonly value: T) {}
}
class Tag {
  constructor(readonly name: string) {}
}
type Inst<T> = InstanceType<T>;
type TagCtor = new (name: string) => Tag;
type BoxI64 = InstanceType<new (value: i64) => Box<i64>>;
type BoxStr = Inst<new (value: string) => Box<string>>;
type TagFromAlias = Inst<typeof Tag>;
type TagFromCtor = InstanceType<TagCtor>;
function main(): void {
  const LocalTag = Tag;
  const a: BoxI64 = new Box<i64>(99);
  const b: BoxStr = new Box<string>("hi");
  const c: TagFromAlias = new Tag("t1");
  const d: TagFromCtor = new Tag("t2");
  const e: InstanceType<typeof LocalTag> = new LocalTag("t3");
  console.log(a.value, b.value, c.name, d.name, e.name);
}
`,
    "99 hi t1 t2 t3\n",
  );
});

test("InstanceType works with borrowed constructor parameters and self-referential class", () => {
  runs(
    "borrow_and_self_ref",
    `class Label {
  readonly text: string;
  constructor(src: Ref<string>) {
    this.text = \`[\${src}]\`;
  }
}
class Node {
  constructor(readonly v: i64, readonly next: InstanceType<typeof Node> | null) {}
}
function main(): void {
  const raw = "hello";
  const lbl: InstanceType<typeof Label> = new Label(raw);
  const tail: InstanceType<typeof Node> = new Node(2, null);
  const head = new Node(1, tail);
  console.log(lbl.text, head.v, head.next !== null ? head.next.v : 0);
}
`,
    "[hello] 1 2\n",
  );
});

test("InstanceType refuses wrong arity", () => {
  refuses(
    "arity_zero",
    `type X = InstanceType<>;
function main(): void {}
`,
    "'InstanceType' takes one type argument, like 'InstanceType<typeof Point>'",
  );
  refuses(
    "arity_two",
    `class A {}
class B {}
type X = InstanceType<typeof A, typeof B>;
function main(): void {}
`,
    "'InstanceType' takes one type argument, like 'InstanceType<typeof Point>'",
  );
});

test("InstanceType refuses non-constructor primitives, functions, objects, and interfaces", () => {
  refuses(
    "primitive_i64",
    `type X = InstanceType<i64>;
function main(): void {}
`,
    "'InstanceType' takes a constructor type or a class named with 'typeof', like 'InstanceType<typeof Point>', not 'i64'",
  );
  refuses(
    "plain_fn",
    `function plain(x: i64): i64 { return x; }
type X = InstanceType<typeof plain>;
function main(): void {}
`,
    "'InstanceType' takes a constructor type or a class named with 'typeof', like 'InstanceType<typeof Point>', not '(x: i64) => i64'",
  );
  refuses(
    "fn_type",
    `class Point {}
type X = InstanceType<() => Point>;
function main(): void {}
`,
    "'InstanceType' takes a constructor type or a class named with 'typeof', like 'InstanceType<typeof Point>', not '() => Point'",
  );
  refuses(
    "plain_obj",
    `const obj = { a: 1 };
type X = InstanceType<typeof obj>;
function main(): void {}
`,
    "'InstanceType' takes a constructor type or a class named with 'typeof', like 'InstanceType<typeof Point>', not '{ a: i64 }'",
  );
  refuses(
    "interface_name",
    `interface Named { name: string; }
type X = InstanceType<typeof Named>;
function main(): void {}
`,
    "'typeof' in a type names a top-level function or const, and there is none named 'Named'",
  );
});

test("InstanceType refuses abstract and uninstantiated generic classes", () => {
  refuses(
    "abstract_class",
    `abstract class Shape {
  abstract area(): i64;
}
type X = InstanceType<typeof Shape>;
function main(): void {}
`,
    "'Shape' is an abstract class",
  );
  refuses(
    "generic_class",
    `class Box<T> {
  constructor(readonly v: T) {}
}
type X = InstanceType<typeof Box>;
function main(): void {}
`,
    "'typeof' of the generic class 'Box' isn't supported yet",
  );
});
