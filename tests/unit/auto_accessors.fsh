// Auto-accessors: `accessor x = 1` lowered to a private backing field plus getter and setter.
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
  const dir = scratch(`fish-auto-accessor-${name}-`);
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
  const dir = scratch(`fish-auto-accessor-err-${name}-`);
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

test("instance auto-accessors with inferred type, explicit type, constructor init, optional, and readonly", () => {
  const out = runProgram(
    "instance",
    `
class Widget {
  accessor n = 1;
  accessor name: string = "a";
  accessor count: i64;
  accessor items: i64[] = [1, 2];
  accessor opt?: i64;
  readonly accessor ro = 42;

  constructor(c: i64) {
    this.count = c;
  }

  bump(this: Mut<this>): i64 {
    this.n += 5;
    this.count++;
    return this.n + this.count;
  }
}

function main() {
  let w = new Widget(10);
  print(w.n, w.name, w.count, w.items.length, w.opt, w.ro);
  w.n = 3;
  w.name = "hello";
  w.items = [7, 8, 9];
  w.opt = 99;
  const total = w.bump();
  print(w.n, w.name, w.count, w.items.length, w.opt, total);
}
`,
  );
  same(out, "1 a 10 2 null 42\n8 hello 11 3 99 19\n", "instance auto-accessors");
});

test("private, protected, #private, and static auto-accessors", () => {
  const out = runProgram(
    "visibility_static",
    `
class Base {
  private accessor secret = 10;
  protected accessor sharedVal: i64 = 20;
  accessor #hidden = "ok";

  static accessor hits = 0;
  static accessor label: string = "init";
  static readonly accessor version = 3;

  readSecret(): i64 {
    return this.secret;
  }

  bumpSecret(this: Mut<this>, d: i64) {
    this.secret += d;
  }

  readHidden(): string {
    return this.#hidden;
  }

  setHidden(this: Mut<this>, v: string) {
    this.#hidden = v;
  }
}

class Child extends Base {
  bumpShared(this: Mut<this>, d: i64): i64 {
    this.sharedVal += d;
    return this.sharedVal;
  }
}

function main() {
  let c = new Child();
  print(c.readSecret(), c.readHidden());
  c.bumpSecret(5);
  c.setHidden("done");
  print(c.readSecret(), c.readHidden(), c.bumpShared(7));

  print(Base.hits, Base.label, Base.version);
  Base.hits = 4;
  Base.hits += 6;
  Base.label = "updated";
  print(Base.hits, Base.label, Child.hits);
}
`,
  );
  same(
    out,
    "10 ok\n15 done 27\n0 init 3\n10 updated 10\n",
    "visibility and static auto-accessors",
  );
});

test("inheritance, override, abstract, and generic auto-accessors", () => {
  const out = runProgram(
    "inheritance_generic",
    `
abstract class Shape {
  abstract accessor area: i64;
  abstract readonly accessor kind: string;
}

class Square extends Shape {
  override accessor area: i64;
  override readonly accessor kind = "square";

  constructor(side: i64) {
    super();
    this.area = side * side;
  }
}

class Base {
  accessor n = 1;
}

class Derived extends Base {
  override accessor n = 2;
}

class Box<T> {
  accessor value: T;

  constructor(v: T) {
    this.value = v;
  }
}

function main() {
  let sq = new Square(5);
  print(sq.kind, sq.area);
  sq.area = 36;
  print(sq.area);

  let d = new Derived();
  print(d.n);
  d.n += 8;
  print(d.n);

  let b1 = new Box<i64>(11);
  let b2 = new Box<string>("fish");
  print(b1.value, b2.value);
  b1.value = 22;
  b2.value = "lang";
  print(b1.value, b2.value);
}
`,
  );
  same(
    out,
    "square 25\n36\n2\n10\n11 fish\n22 lang\n",
    "inheritance and generic auto-accessors",
  );
});

test("identifier named accessor as variable, field, and method still works", () => {
  const out = runProgram(
    "ident",
    `
class FieldCase {
  accessor = 1;
  public accessor2 = 2;
}

class MethodCase {
  accessor(): i64 {
    return 7;
  }
}

class PublicFieldCase {
  public accessor = 9;
}

function main() {
  const accessor = 3;
  let f = new FieldCase();
  let m = new MethodCase();
  let p = new PublicFieldCase();
  f.accessor += 4;
  print(accessor, f.accessor, m.accessor(), p.accessor);
}
`,
  );
  same(out, "3 5 7 9\n", "accessor as identifier");
});

test("auto-accessor compile errors", () => {
  expectError(
    "readonly_assign",
    `
class A {
  readonly accessor x = 1;
}
function main() {
  let a = new A();
  a.x = 2;
}
`,
    "read-only",
  );
  expectError(
    "private_outside",
    `
class A {
  private accessor x = 1;
}
function main() {
  const a = new A();
  print(a.x);
}
`,
    "private",
  );
  expectError(
    "protected_outside",
    `
class A {
  protected accessor x = 1;
}
function main() {
  const a = new A();
  print(a.x);
}
`,
    "protected",
  );
  expectError(
    "unassigned",
    `
class A {
  accessor count: i64;
  constructor() {}
}
function main() {}
`,
    "count",
  );
  expectError(
    "implicit_any",
    `
class A {
  accessor x;
}
function main() {}
`,
    "x",
  );
});
