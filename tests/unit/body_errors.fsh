// Multi-error recovery within a single function body: independent statement errors are all
// reported, failed bindings take a poison sentinel type that suppresses cascading noise,
// follow-on errors fold behind --all-errors, and move/borrow checking stays skipped on bodies
// that already failed typechecking.
import { analyze } from "../../src/analysis.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function collectErrors(src: string): CompileError[] {
  try {
    analyze(cachedSession(), src, "test.fsh");
    return [];
  } catch (e) {
    if (!(e instanceof CompileError))
      assert(false, `unexpected error: ${e.message}`);
    const err = e as CompileError;
    return err.errors.length > 0 ? err.errors : [err];
  }
}

function formatted(src: string, all: boolean): string {
  try {
    analyze(cachedSession(), src, "test.fsh");
    return "";
  } catch (e) {
    if (!(e instanceof CompileError))
      assert(false, `unexpected error: ${e.message}`);
    return formatError(e as CompileError, "test.fsh", src, "error", false, all);
  }
}

test("reports all independent errors in one function body", () => {
  const src = `
function f(): void {
  const a: string = 1;
  const b: i64 = "two";
  const c: boolean = 3;
  console.log(a, b, c);
}
function main(): void {
  f();
}
`;
  const errs = collectErrors(src);
  same(errs.length, 3, "three independent statement errors");
  same(errs[0]!.code, "E0101", "first error code");
  same(errs[1]!.code, "E0101", "second error code");
  same(errs[2]!.code, "E0101", "third error code");
});

test("failed binding takes poison type without cascading errors while later errors still report", () => {
  const src = `
function takesInt(n: i64): i64 {
  return n + 1;
}
function f(): i64 {
  const x = missingHelper();
  const y = x.prop + 1;
  const z = x[0];
  const w = x(1, 2);
  const k = takesInt(x);
  console.log(x, y, z, w, k);
  const bad: string = 99;
  console.log(bad);
  return x;
}
function main(): void {
  console.log(f());
}
`;
  const errs = collectErrors(src);
  same(
    errs.length,
    2,
    "only root initializer error and independent later error",
  );
  same(errs[0]!.code, "E0401", "missingHelper error");
  same(errs[1]!.code, "E0101", "independent later error");
});

test("failed destructured binding suppresses cascading errors on its names", () => {
  const src = `
function f(): void {
  const { a, b } = missingSource();
  console.log(a + 1, b.length);
  const n: i64 = "nope";
  console.log(n);
}
function main(): void {
  f();
}
`;
  const errs = collectErrors(src);
  same(errs.length, 2, "destructuring failure plus independent later error");
  same(errs[0]!.code, "E0401", "missingSource error");
  same(errs[1]!.code, "E0101", "later type error");
});

test("reports errors in both if and else branches", () => {
  const src = `
function f(flag: boolean): void {
  if (flag) {
    const a: string = 1;
    console.log(a);
  } else {
    const b: i64 = "two";
    console.log(b);
  }
}
function main(): void {
  f(true);
}
`;
  const errs = collectErrors(src);
  same(errs.length, 2, "both then and else branch errors reported");
  same(errs[0]!.code, "E0101", "then branch error");
  same(errs[1]!.code, "E0101", "else branch error");
});

test("reports errors in try and catch blocks and folds follow-on E0603 behind --all-errors", () => {
  const src = `
function f(): void {
  try {
    const a: string = 1;
    console.log(a);
  } catch (e) {
    console.log(e);
    const b: i64 = "two";
    console.log(b);
  }
}
function main(): void {
  f();
}
`;
  const errs = collectErrors(src);
  same(errs.length, 3, "try error, catch error, and follow-on E0603");
  const roots = errs.filter((e) => e.causedBy === undefined);
  const caused = errs.filter((e) => e.causedBy !== undefined);
  same(roots.length, 2, "two root errors in try and catch");
  same(caused.length, 1, "one follow-on error");
  same(caused[0]!.code, "E0603", "follow-on error is E0603");

  const folded = formatted(src, false);
  assert(
    folded.includes("1 more error follows from the errors above"),
    `default output should fold follow-on E0603, got:\n${folded}`,
  );
  assert(
    !folded.includes("error[E0603]"),
    `default output should not show folded E0603, got:\n${folded}`,
  );

  const all = formatted(src, true);
  assert(
    all.includes("error[E0603]"),
    `--all-errors output should show E0603, got:\n${all}`,
  );
  assert(
    all.includes("reported because this error came first"),
    `--all-errors output should link to cause, got:\n${all}`,
  );
});

test("skips moves and borrows in a body that already has a type error", () => {
  const src = `
function f(): void {
  const a: string = 1;
  console.log(a);
  const v = [1, 2, 3];
  const w = v;
  console.log(v.length, w.length);
}
function main(): void {
  f();
}
`;
  const errs = collectErrors(src);
  same(errs.length, 1, "move error not reported when body has type error");
  same(errs[0]!.code, "E0101", "only the type error is reported");
});

test("skips outer moves and preserves errors when an inner closure fails typechecking", () => {
  const src = `
function f(): void {
  const fn = () => {
    const a: string = 1;
    const b: i64 = "two";
    console.log(a, b);
  };
  fn();
  const v = [1, 2, 3];
  const w = v;
  console.log(v.length, w.length);
}
function main(): void {
  f();
}
`;
  const errs = collectErrors(src);
  same(
    errs.length,
    2,
    "both inner closure type errors reported and outer move check skipped",
  );
  same(errs[0]!.code, "E0101", "first inner closure error");
  same(errs[1]!.code, "E0101", "second inner closure error");
});

test("flattens compound errors when a caller invokes a callee with multiple body errors", () => {
  const src = `
function broken() {
  const a: string = 1;
  const b: i64 = "two";
  console.log(a, b);
  return 1;
}
function caller(): void {
  const x = broken();
  console.log(x);
  const c: boolean = 3;
  console.log(c);
}
function main(): void {
  caller();
}
`;
  const errs = collectErrors(src);
  same(
    errs.length,
    3,
    "all callee body errors flattened alongside caller error",
  );
  for (const e of errs) {
    same(e.errors.length, 0, "flattened error has no nested errors");
    same(e.code, "E0101", "error code");
  }
});

test("clean functions still pass with zero errors", () => {
  const src = `
function f(flag: boolean): i64 {
  const x: i64 = flag ? 1 : 2;
  if (flag) {
    return x + 10;
  } else {
    return x + 20;
  }
}
function main(): void {
  console.log(f(true));
}
`;
  const errs = collectErrors(src);
  same(errs.length, 0, "clean function has zero errors");
});
