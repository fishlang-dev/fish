// TC39 / TypeScript 5 standard decorator functions run at compile time beside macro decorators.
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
  const dir = scratch(`fish-tc39-dec-${name}-`);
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
  const dir = scratch(`fish-tc39-dec-err-${name}-`);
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

test("method decorators: log, doubleResult, factory scale, instance and static", () => {
  const out = runProgram(
    "methods",
    `
function log(
  value: unknown,
  context: { kind: string; name: string; static: boolean; private: boolean },
) {
  return function (this: unknown, ...args: unknown[]) {
    console.log(\`\${context.kind}:\${context.name}:static=\${context.static}:private=\${context.private}\`);
    return value.call(this, ...args);
  };
}

const doubleResult = (
  value: (x: i64) => i64,
  _context: { kind: string; name: string; static: boolean; private: boolean },
) => (x: i64): i64 => value(x) * 2;

function scale(factor: i64) {
  return (
    value: (x: i64) => i64,
    _context: { kind: string; name: string; static: boolean; private: boolean },
  ) => (x: i64): i64 => value(x) * factor;
}

class Calc {
  base: i64;
  constructor(base: i64) {
    this.base = base;
  }

  @log
  add(x: i64): i64 {
    return this.base + x;
  }

  @doubleResult
  inc(x: i64): i64 {
    return x + 1;
  }

  @log
  @scale(3)
  static triplePlus(x: i64): i64 {
    return x + 2;
  }
}

function main(): void {
  const c = new Calc(10);
  console.log(c.add(5));
  console.log(c.inc(4));
  console.log(Calc.triplePlus(3));
}
`,
  );
  same(
    out,
    [
      "method:add:static=false:private=false",
      "15",
      "10",
      "method:triplePlus:static=true:private=false",
      "15",
      "",
    ].join("\n"),
    "method decorators output",
  );
});

test("stacked method decorators compose in TC39 innermost-first order", () => {
  const out = runProgram(
    "stacked-methods",
    `
function addTen(
  value: (x: i64) => i64,
  _context: { kind: string; name: string; static: boolean; private: boolean },
) {
  return (x: i64): i64 => value(x) + 10;
}

function scale(factor: i64) {
  return (
    value: (x: i64) => i64,
    _context: { kind: string; name: string; static: boolean; private: boolean },
  ) => (x: i64): i64 => value(x) * factor;
}

class MathBox {
  @addTen
  @scale(3)
  compute(x: i64): i64 {
    return x;
  }

  @scale(3)
  @addTen
  computeRev(x: i64): i64 {
    return x;
  }
}

function main(): void {
  const m = new MathBox();
  console.log(m.compute(5));
  console.log(m.computeRev(5));
}
`,
  );
  same(out, "25\n45\n", "stacked method decorator order");
});

test("getter decorator wraps accessor", () => {
  const out = runProgram(
    "getter",
    `
function shout(
  value: unknown,
  context: { kind: string; name: string; static: boolean; private: boolean },
) {
  return function (this: unknown) {
    return \`\${context.kind}:\${context.name}=\${value.call(this).toUpperCase()}\`;
  };
}

class Greeter {
  label: string;
  constructor(label: string) {
    this.label = label;
  }

  @shout
  get greeting(): string {
    return this.label;
  }
}

function main(): void {
  const g = new Greeter("hello");
  console.log(g.greeting);
}
`,
  );
  same(out, "getter:greeting=HELLO\n", "getter decorator output");
});

test("field decorators transform instance and static field initializers, including stacking", () => {
  const out = runProgram(
    "fields",
    `
function clamp(min: i64, max: i64) {
  return (
    _value: undefined,
    _context: { kind: string; name: string; static: boolean; private: boolean },
  ) => {
    return (initialValue: i64): i64 => {
      if (initialValue < min) return min;
      if (initialValue > max) return max;
      return initialValue;
    };
  };
}

function trim(
  _value: undefined,
  _context: { kind: string; name: string; static: boolean; private: boolean },
) {
  return (initialValue: string): string => initialValue.trim();
}

const addOne = (
  _value: undefined,
  _context: { kind: string; name: string; static: boolean; private: boolean },
) => (v: i64): i64 => v + 1;

const doubleInit = (
  _value: undefined,
  _context: { kind: string; name: string; static: boolean; private: boolean },
) => (v: i64): i64 => v * 2;

class Meter {
  @clamp(0, 10)
  high: i64 = 25;

  @clamp(0, 10)
  low: i64 = -4;

  @clamp(0, 10)
  static readonly ceiling: i64 = 99;

  @trim
  label: string = "  sensor  ";

  @addOne
  @doubleInit
  stacked: i64 = 5;
}

function main(): void {
  const m = new Meter();
  console.log(m.high);
  console.log(m.low);
  console.log(Meter.ceiling);
  console.log(m.label);
  console.log(m.stacked);
}
`,
  );
  same(out, "10\n0\n10\nsensor\n11\n", "field decorators output");
});

test("class decorators: validation, stacked subclass wrapping, and compile-time rejection", () => {
  const out = runProgram(
    "class-decorators",
    `
function checked(
  value: unknown,
  context: { kind: string; name: string },
) {
  if (context.name === "") panic("unnamed class");
  return value;
}

function withTag(tag: string) {
  return (value: unknown, context: { kind: string; name: string }) => {
    return class extends value {
      tag(): string {
        return \`\${tag}:\${context.kind}:\${context.name}\`;
      }
    };
  };
}

function withVersion(ver: string) {
  return (value: unknown, context: { kind: string; name: string }) => {
    return class extends value {
      version(): string {
        return \`\${context.name}@\${ver}\`;
      }
    };
  };
}

@checked
@withTag("core")
@withVersion("2.0")
class Service {
  ping(): string {
    return "pong";
  }
}

function main(): void {
  const s = new Service();
  console.log(s.ping());
  console.log(s.version());
  console.log(s.tag());
}
`,
  );
  same(
    out,
    "pong\nService@2.0\ncore:class:Service\n",
    "class decorators output",
  );

  expectError(
    "class-validation-fail",
    `
function requireService(
  value: unknown,
  context: { kind: string; name: string },
) {
  if (!context.name.startsWith("Service")) panic("class must start with Service");
  return value;
}

@requireService
class Helper {}
function main(): void { const _h = new Helper(); }
`,
    "class must start with Service",
  );
});

test("TC39 decorators coexist with built-in @derive and user macro decorators", () => {
  const out = runProgram(
    "coexistence",
    `
function clamp(min: i64, max: i64) {
  return (
    _value: undefined,
    _context: { kind: string; name: string; static: boolean; private: boolean },
  ) => (v: i64): i64 => (v < min ? min : v > max ? max : v);
}

function doubleResult(
  value: (x: i64) => i64,
  _context: { kind: string; name: string; static: boolean; private: boolean },
) {
  return (x: i64): i64 => value(x) * 2;
}

macro function passThrough(input: AstStmt): Ast {
  return input;
}

@derive(Eq)
@passThrough
class Point {
  @clamp(0, 100)
  x: i64 = 150;

  @clamp(0, 100)
  y: i64 = -5;

  @doubleResult
  sum(extra: i64): i64 {
    return this.x + this.y + extra;
  }
}

function main(): void {
  const a = new Point();
  const b = new Point();
  console.log(a === b);
  console.log(a.x);
  console.log(a.y);
  console.log(a.sum(5));
}
`,
  );
  same(out, "true\n100\n0\n210\n", "coexistence output");
});

test("refuses runtime reflection: context.access, context.metadata, context.addInitializer, value.prototype, Reflect", () => {
  expectError(
    "context-access",
    `
function bad(value: unknown, context: { access: unknown }) {
  const _a = context.access;
  return value;
}
class C {
  @bad
  x: i64 = 1;
}
function main(): void { const _c = new C(); }
`,
    "context.access",
  );

  expectError(
    "context-metadata",
    `
function bad(value: unknown, context: { metadata: unknown }) {
  const _m = context.metadata;
  return value;
}
@bad
class C {}
function main(): void { const _c = new C(); }
`,
    "context.metadata",
  );

  expectError(
    "context-addInitializer",
    `
function bad(value: unknown, context: { addInitializer: unknown }) {
  context.addInitializer(() => {});
  return value;
}
class C {
  @bad
  m(): void {}
}
function main(): void { const _c = new C(); }
`,
    "context.addInitializer",
  );

  expectError(
    "value-prototype",
    `
function bad(value: unknown, _context: { kind: string; name: string }) {
  const _p = value.prototype;
  return value;
}
@bad
class C {}
function main(): void { const _c = new C(); }
`,
    "value.prototype",
  );

  expectError(
    "reflect-metadata",
    `
function bad(value: unknown, _context: { kind: string; name: string }) {
  Reflect.defineMetadata("k", "v", value);
  return value;
}
@bad
class C {}
function main(): void { const _c = new C(); }
`,
    "Reflect.defineMetadata",
  );
});

test("refuses non-callable decorators, wrong signatures, dynamic expressions, and invalid return values", () => {
  expectError(
    "non-callable",
    `
const notAFn: i64 = 42;
@notAFn
class C {}
function main(): void { const _c = new C(); }
`,
    "isn't a callable decorator function",
  );

  expectError(
    "wrong-signature",
    `
function tooMany(a: i64, b: i64, c: i64): i64 {
  return a + b + c;
}
class C {
  @tooMany
  m(): i64 { return 1; }
}
function main(): void { const _c = new C(); }
`,
    "requires 3 parameters",
  );

  expectError(
    "dynamic-expr",
    `
function a(v: unknown, _c: unknown) { return v; }
function b(v: unknown, _c: unknown) { return v; }
const flag = true;
@(flag ? a : b)
class C {}
function main(): void { const _c = new C(); }
`,
    "dynamic runtime decorator expressions aren't supported",
  );

  expectError(
    "factory-non-fn",
    `
function badFactory(x: i64): i64 {
  return x + 1;
}
class C {
  @badFactory(2)
  m(): i64 { return 1; }
}
function main(): void { const _c = new C(); }
`,
    "must return a decorator function",
  );

  expectError(
    "field-non-fn-return",
    `
function badField(_v: unknown, _c: unknown): i64 {
  return 123;
}
class C {
  @badField
  x: i64 = 1;
}
function main(): void { const _c = new C(); }
`,
    "field decorator 'badField' must return an initializer function",
  );
});

test("regression: no-replacement method decorator with prelude on two methods, multi-declarator const, and lint function exclusion", () => {
  const out = runProgram(
    "regressions",
    `
function traceEnter(tag: string) {
  return (
    _value: unknown,
    context: { kind: string; name: string; static: boolean; private: boolean },
  ) => {
    console.log(\`\${tag}:\${context.name}\`);
  };
}

const doubleDec = (
  value: (x: i64) => i64,
  _context: { kind: string; name: string; static: boolean; private: boolean },
) => (x: i64): i64 => value(x) * 2, keep: i64 = 42;

class Multi {
  @traceEnter("enter")
  first(): i64 {
    return 1;
  }

  @traceEnter("enter")
  second(): i64 {
    return 2;
  }

  @doubleDec
  twice(x: i64): i64 {
    return x;
  }
}

function main(): void {
  const m = new Multi();
  console.log(m.first());
  console.log(m.second());
  console.log(m.twice(3));
  console.log(keep);
}
`,
  );
  same(
    out,
    "enter:first\n1\nenter:second\n2\n6\n42\n",
    "no-replacement prelude on two methods and multi-declarator const",
  );

  expectError(
    "lint-function-not-a-decorator",
    `
lint function checked(_input: AstStmt): AstLint[] {
  return [];
}
@checked
function f(): void {}
function main(): void { f(); }
`,
    "isn't a macro",
  );
});
