// `new.target` in constructors, compared with a class or read for its name, known while compiling.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-new-target-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    const err = decode(ran.stderr);
    assert(
      ran.status === 0,
      `${name} exited with ${ran.status ?? -1}:\n${err}`,
    );
    same(err, "", `${name} stderr`);
    return decode(ran.stdout);
  } finally {
    removed(dir);
  }
}

function expectError(name: string, src: string, contains: string): void {
  const dir = scratch(`fish-new-target-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let got = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      got = e.message;
    }
    assert(
      got !== "",
      `${name}: expected compile error containing ${JSON.stringify(contains)}, but succeeded`,
    );
    assert(
      got.includes(contains),
      `${name}: expected error containing ${JSON.stringify(contains)}, got:\n${got}`,
    );
  } finally {
    removed(dir);
  }
}

test("direct construction vs subclass and multi-level inheritance", () => {
  const out = runProgram(
    "hierarchy",
    `
class Base {
  isBase: boolean;
  notBase: boolean;
  isSub: boolean;
  isGrand: boolean;
  targetName: string;

  constructor() {
    this.isBase = new.target === Base;
    this.notBase = new.target !== Base;
    this.isSub = Sub === new.target;
    this.isGrand = new.target === GrandSub;
    this.targetName = new.target.name;
  }
}

class Sub extends Base {
  subSawSelf: boolean;
  subSawGrand: boolean;

  constructor() {
    super();
    this.subSawSelf = new.target === Sub;
    this.subSawGrand = GrandSub === new.target;
  }
}

class GrandSub extends Sub {
  grandSawSelf: boolean;

  constructor() {
    super();
    this.grandSawSelf = new.target === GrandSub && new.target !== Sub;
  }
}

function main() {
  const b = new Base();
  print(b.isBase, b.notBase, b.isSub, b.isGrand, b.targetName);
  const s = new Sub();
  print(s.isBase, s.notBase, s.isSub, s.isGrand, s.targetName, s.subSawSelf, s.subSawGrand);
  const g = new GrandSub();
  print(g.isBase, g.notBase, g.isSub, g.isGrand, g.targetName, g.subSawSelf, g.subSawGrand, g.grandSawSelf);
}
`,
  );
  same(
    out,
    "true false false false Base\nfalse true true false Sub true false\nfalse true false true GrandSub false true true\n",
    "hierarchy new.target",
  );
});

test("guard pattern rejecting direct construction while allowing subclasses", () => {
  const out = runProgram(
    "guard",
    `
class Base {
  value: i64;
  kind: string;

  constructor(value: i64) throws Error {
    if (new.target === Base) {
      throw new Error("direct construction forbidden");
    }
    this.value = value;
    this.kind = new.target.name;
  }
}

class Sub extends Base {
  constructor(value: i64) throws Error {
    super(value);
  }
}

class ImplicitSub extends Base {}

function main() {
  try {
    const _b = new Base(1);
    print("unexpected");
  } catch (e) {
    print("caught:", e.message);
  }
  try {
    const s = new Sub(42);
    print("sub:", s.value, s.kind);
    const i = new ImplicitSub(99);
    print("implicit:", i.value, i.kind);
  } catch (e) {
    print("unexpected:", e.message);
  }
}
`,
  );
  same(
    out,
    "caught: direct construction forbidden\nsub: 42 Sub\nimplicit: 99 ImplicitSub\n",
    "guard pattern",
  );
});

test("implicit default subclass constructors across multiple levels", () => {
  const out = runProgram(
    "implicit_default",
    `
class Base {
  label: string;
  direct: boolean;

  constructor(prefix: string) {
    this.direct = new.target === Base;
    this.label = prefix + ":" + new.target.name;
  }
}

class Mid extends Base {}
class Leaf extends Mid {}

function main() {
  const b = new Base("a");
  const m = new Mid("b");
  const l = new Leaf("c");
  print(b.direct, b.label);
  print(m.direct, m.label);
  print(l.direct, l.label);
}
`,
  );
  same(
    out,
    "true a:Base\nfalse b:Mid\nfalse c:Leaf\n",
    "implicit default subclass constructors",
  );
});

test("generic base and subclass constructors", () => {
  const out = runProgram(
    "generics",
    `
class Box<T> {
  item: T;
  isBox: boolean;
  isNamed: boolean;
  isIntBox: boolean;
  targetName: string;

  constructor(item: T) {
    this.item = item;
    this.isBox = new.target === Box;
    this.isNamed = new.target === NamedBox;
    this.isIntBox = new.target === IntBox;
    this.targetName = new.target.name;
  }
}

class NamedBox<T> extends Box<T> {
  tag: string;

  constructor(item: T, tag: string) {
    super(item);
    this.tag = tag;
  }
}

class IntBox extends Box<i64> {
  constructor(item: i64) {
    super(item);
  }
}

function main() {
  const a = new Box<i64>(10);
  print(a.item, a.isBox, a.isNamed, a.isIntBox, a.targetName);
  const b = new NamedBox<string>("hi", "t");
  print(b.item, b.tag, b.isBox, b.isNamed, b.isIntBox, b.targetName);
  const c = new IntBox(7);
  print(c.item, c.isBox, c.isNamed, c.isIntBox, c.targetName);
}
`,
  );
  same(
    out,
    "10 true false false Box\nhi t false true false NamedBox\n7 false false true IntBox\n",
    "generic new.target",
  );
});

test("abstract base class constructor reading new.target", () => {
  const out = runProgram(
    "abstract_base",
    `
abstract class Shape {
  ctorName: string;
  wasShape: boolean;

  constructor() {
    this.wasShape = new.target === Shape;
    this.ctorName = new.target.name;
  }

  abstract area(): i64;
}

class Square extends Shape {
  side: i64;

  constructor(side: i64) {
    super();
    this.side = side;
  }

  area(): i64 {
    return this.side * this.side;
  }
}

function main() {
  const sq = new Square(5);
  print(sq.wasShape, sq.ctorName, sq.area());
}
`,
  );
  same(out, "false Square 25\n", "abstract base new.target");
});

test("arrow function inside constructor inherits new.target", () => {
  const out = runProgram(
    "arrow",
    `
class Base {
  direct: boolean;
  who: string;

  constructor() {
    const check = () => new.target === Base;
    const readName = () => {
      const inner = () => new.target.name;
      return inner();
    };
    this.direct = check();
    this.who = readName();
  }
}

class Sub extends Base {
  constructor() {
    super();
  }
}

function main() {
  const b = new Base();
  const s = new Sub();
  print(b.direct, b.who);
  print(s.direct, s.who);
}
`,
  );
  same(out, "true Base\nfalse Sub\n", "arrow inside constructor");
});

test("compile errors for invalid new.target uses", () => {
  expectError(
    "top_level",
    `
class A {}
const x = new.target === A;
function main() { print(x); }
`,
    "inside a class constructor",
  );

  expectError(
    "plain_function",
    `
class A {}
function f(): boolean {
  return new.target === A;
}
function main() { print(f()); }
`,
    "inside a class constructor",
  );

  expectError(
    "regular_method",
    `
class A {
  check(): boolean {
    return new.target === A;
  }
}
function main() {
  const a = new A();
  print(a.check());
}
`,
    "inside a class constructor",
  );

  expectError(
    "non_class_number",
    `
class A {
  ok: boolean;
  constructor() {
    this.ok = new.target === 42;
  }
}
function main() {
  const a = new A();
  print(a.ok);
}
`,
    "compared with a class",
  );

  expectError(
    "non_class_local",
    `
class A {
  ok: boolean;
  constructor() {
    const B = 1;
    this.ok = new.target === B;
  }
}
function main() {
  const a = new A();
  print(a.ok);
}
`,
    "compared with a class",
  );

  expectError(
    "bare_value",
    `
class A {
  constructor() {
    const x = new.target;
    print(x);
  }
}
function main() {
  const _a = new A();
}
`,
    "compared with a class or read for its 'name'",
  );

  expectError(
    "bad_member",
    `
class A {
  constructor() {
    const x = new.target.other;
    print(x);
  }
}
function main() {
  const _a = new A();
}
`,
    "compared with a class or read for its 'name'",
  );

  expectError(
    "function_expr_in_ctor",
    `
class A {
  ok: boolean;
  constructor() {
    const fn = function () {
      return new.target === A;
    };
    this.ok = fn();
  }
}
function main() {
  const a = new A();
  print(a.ok);
}
`,
    "inside a class constructor",
  );

  expectError(
    "arrow_inside_function_expr_in_ctor",
    `
class A {
  who: string;
  constructor() {
    const fn = function () {
      const inner = () => new.target.name;
      return inner();
    };
    this.who = fn();
  }
}
function main() {
  const a = new A();
  print(a.who);
}
`,
    "inside a class constructor",
  );

  expectError(
    "nested_function_decl_in_ctor",
    `
class A {
  ok: boolean;
  constructor() {
    function f(): boolean {
      return new.target === A;
    }
    this.ok = f();
  }
}
function main() {
  const a = new A();
  print(a.ok);
}
`,
    "inside a class constructor",
  );

  expectError(
    "static_method",
    `
class A {
  static check(): boolean {
    return new.target === A;
  }
}
function main() {
  print(A.check());
}
`,
    "inside a class constructor",
  );

  expectError(
    "getter",
    `
class A {
  get label(): string {
    return new.target.name;
  }
}
function main() {
  const a = new A();
  print(a.label);
}
`,
    "inside a class constructor",
  );
});
