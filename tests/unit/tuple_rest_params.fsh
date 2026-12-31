// Tuple-typed rest parameters on functions, arrows, methods, interfaces, and function types.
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
  const dir = scratch(`fish-tuple-rest-${name}-`);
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

function expectError(
  name: string,
  src: string,
  code: string,
  contains: string,
): void {
  const dir = scratch(`fish-tuple-rest-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let gotCode = "";
    let gotMsg = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) {
        gotCode = e.code;
        gotMsg = e.message;
      } else {
        gotMsg = e.message;
      }
    }
    assert(
      gotMsg !== "",
      `${name}: expected compile error ${code} containing ${JSON.stringify(contains)}, but succeeded`,
    );
    same(gotCode, code, `${name} error code`);
    assert(
      gotMsg.includes(contains),
      `${name}: expected error containing ${JSON.stringify(contains)}, got:\n${gotMsg}`,
    );
  } finally {
    removed(dir);
  }
}

test("functions, methods, constructors, empty/optional/variadic tuples, and literal adaptation", () => {
  const out = runProgram(
    "functions_methods",
    `
function takePair(...args: [string, i64]): string {
  const [s, n] = args;
  return \`\${s}:\${n}\`;
}

function takeEmpty(...args: []): usize {
  return args.length;
}

function withLead(prefix: string, ...args: [i64, boolean]): string {
  return \`\${prefix}:\${args[0]}:\${args[1]}\`;
}

function takeOpt(...args: [string, i64?]): string {
  return \`\${args[0]}:\${args[1] ?? 0}\`;
}

function takeVar(...args: [string, ...i64[]]): string {
  return \`\${args[0]}:\${args.length}\`;
}

function takeReadonly(...args: readonly [string, i64]): string {
  return \`\${args[0]}:\${args[1]}\`;
}

function adapt(...args: [i32, f32, "a" | "b"]): string {
  return \`\${args[0]}:\${args[1]}:\${args[2]}\`;
}

class Box {
  val: string;
  constructor(...args: [string, i64]) {
    this.val = \`\${args[0]}:\${args[1]}\`;
  }
  fmt(tag: string, ...args: [i64, boolean]): string {
    return \`\${this.val}:\${tag}:\${args[0]}:\${args[1]}\`;
  }
}

function main() {
  console.log(takePair("a", 1));
  console.log(takeEmpty());
  console.log(withLead("p", 2, true));
  console.log(takeOpt("x"), takeOpt("x", 9));
  console.log(takeVar("v", 1, 2, 3));
  console.log(takeReadonly("r", 3));
  console.log(adapt(10, 1.5, "a"));
  const b = new Box("B", 4);
  console.log(b.fmt("m", 5, false));
}
`,
  );
  same(
    out,
    "a:1\n0\np:2:true\nx:0 x:9\nv:4\nr:3\n10:1.5:a\nB:4:m:5:false\n",
    "functions_methods stdout",
  );
});

test("arrows, function types, function values, and contextual typing", () => {
  const out = runProgram(
    "arrows_fn_types",
    `
type PairFn = (...args: [string, i64]) => string;

function takePair(...args: [string, i64]): string {
  const [s, n] = args;
  return \`\${s}:\${n}\`;
}

function takePos(s: string, n: i64): string {
  return \`\${s}:\${n}\`;
}

const topRest: PairFn = (...args) => \`\${args[0]}:\${args[1]}\`;
const topPos: PairFn = (s, n) => \`\${s}:\${n}\`;
const topToPos: (s: string, n: i64) => string = (...args: [string, i64]) =>
  \`\${args[0]}:\${args[1]}\`;

function apply(f: PairFn, s: string, n: i64): string {
  return f(s, n);
}

function applyPos(f: (s: string, n: i64) => string, s: string, n: i64): string {
  return f(s, n);
}

function main() {
  const arrow = (...args: [string, i64]): string => \`\${args[0]}:\${args[1]}\`;
  const fn1: PairFn = takePair;
  const fn2: PairFn = takePos;
  const fn3: (s: string, n: i64) => string = takePair;
  const fn4: PairFn = arrow;
  const fn5: PairFn = (s, n) => \`\${s}:\${n}\`;
  const fn6: (s: string, n: i64) => string = (...args: [string, i64]) =>
    \`\${args[0]}:\${args[1]}\`;

  console.log(arrow("a", 1), fn1("b", 2), fn2("c", 3), fn3("d", 4));
  console.log(fn4("e", 5), fn5("f", 6), fn6("g", 7));
  console.log(topRest("h", 8), topPos("i", 9), topToPos("j", 10));
  console.log(
    apply((...args: [string, i64]) => \`\${args[0]}:\${args[1]}\`, "k", 11),
    apply(takePair, "l", 12),
    applyPos(takePair, "m", 13),
  );

  const prefix = "cap";
  const cap = (...args: [string, i64]): string => \`\${prefix}:\${args[0]}:\${args[1]}\`;
  const leadArrow = (p: string, ...args: [i64, boolean]): string =>
    \`\${p}:\${args[0]}:\${args[1]}\`;
  const emptyArrow = (...args: []): usize => args.length;
  const varArrow = (...args: [string, ...i64[]]): string =>
    \`\${args[0]}:\${args.length}\`;
  console.log(cap("z", 9), leadArrow("L", 7, true), emptyArrow(), varArrow("v", 1, 2));
}
`,
  );
  same(
    out,
    "a:1 b:2 c:3 d:4\ne:5 f:6 g:7\nh:8 i:9 j:10\nk:11 l:12 m:13\ncap:z:9 L:7:true 0 v:3\n",
    "arrows_fn_types stdout",
  );
});

test("interface methods, generic bounds, Dyn, owned values, and tuple spreads without leaks", () => {
  const out = runProgram(
    "interfaces_owned_spreads",
    `
interface Formatter {
  fmt(...args: [string, i64]): string;
}

class MyFmt implements Formatter {
  fmt(...args: [string, i64]): string {
    return \`\${args[0]}=\${args[1]}\`;
  }
}

function useFmt<F extends Formatter>(f: F): string {
  return f.fmt("g", 1);
}

function useDyn(f: Dyn<Formatter>): string {
  return f.fmt("d", 2);
}

function takeOwned(...args: [string, i64[]]): string {
  const [s, xs] = args;
  return \`\${s}:\${xs.length}:\${xs[0]}\`;
}

function withLead(prefix: string, ...args: [string, i64[]]): string {
  return \`\${prefix}:\${args[0]}:\${args[1].length}\`;
}

function main() {
  console.log(useFmt(new MyFmt()), useDyn(new MyFmt()));

  const ownedPair: [string, i64[]] = ["hi" + "!", [10, 20, 30]];
  console.log(takeOwned(...ownedPair));

  const ownedTail: [string, i64[]] = ["t" + "ail", [7, 8]];
  console.log(withLead("pre", ...ownedTail));

  const fnVal: (...args: [string, i64[]]) => string = takeOwned;
  const p2: [string, i64[]] = ["val" + "ue", [99]];
  console.log(fnVal(...p2));

  const arrowOwned = (...args: [string, i64[]]): string => {
    const [s, xs] = args;
    return \`\${s}:\${xs.length}\`;
  };
  const p3: [string, i64[]] = ["arr" + "ow", [1, 2, 3, 4]];
  console.log(arrowOwned(...p3));
}
`,
  );
  same(
    out,
    "g=1 d=2\nhi!:3:10\npre:tail:2\nvalue:1:99\narrow:4\n",
    "interfaces_owned_spreads stdout",
  );
});

test("compile errors: wrong count, wrong element type, non-tuple rest E0408, and positional rest arrow E0506", () => {
  expectError(
    "too_few",
    `
function takePair(...args: [string, i64]): string { return \`\${args[0]}:\${args[1]}\`; }
function main() { takePair("a"); }
`,
    "E0117",
    "has 2 elements, but this literal has 1",
  );

  expectError(
    "too_many",
    `
function takePair(...args: [string, i64]): string { return \`\${args[0]}:\${args[1]}\`; }
function main() { takePair("a", 1, true); }
`,
    "E0117",
    "has 2 elements, but this literal has 3",
  );

  expectError(
    "wrong_element_type",
    `
function takePair(...args: [string, i64]): string { return \`\${args[0]}:\${args[1]}\`; }
function main() { takePair(1, "a"); }
`,
    "E0101",
    "not assignable to type 'string'",
  );

  expectError(
    "non_tuple_int_e0408",
    `
function bad(...args: i64): void {}
function main() {}
`,
    "E0408",
    "rest parameter takes an array",
  );

  expectError(
    "non_tuple_string_e0408",
    `
function bad(...args: string): void {}
function main() {}
`,
    "E0408",
    "rest parameter takes an array",
  );

  expectError(
    "non_tuple_fn_type_e0408",
    `
type Bad = (...args: i64) => void;
function main() {}
`,
    "E0408",
    "rest parameter takes an array",
  );

  expectError(
    "non_tuple_arrow_e0408",
    `
function main() {
  const bad = (...args: i64) => {};
}
`,
    "E0408",
    "rest parameter takes an array",
  );

  expectError(
    "positional_rest_arrow_e0506",
    `
function apply(f: (x: i64) => usize): usize { return f(1); }
function main() { apply((...xs) => xs.length); }
`,
    "E0506",
    "passes its arguments one by one",
  );
});
