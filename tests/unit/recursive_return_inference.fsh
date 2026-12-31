// Directly self-recursive functions and methods without a written return type infer void when
// they have no value returns, or infer their return type from their non-recursive base-case
// returns, while mutually recursive functions and purely recursive functions without base cases
// remain rejected with E0104.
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

function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-rec-ret-${name}-`));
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

function fails(name: string, src: string, code: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-rec-ret-err-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let caught: CompileError | undefined = undefined;
    try {
      build(cachedSession(), program, out);
    } catch (e) {
      if (e instanceof CompileError) caught = e;
      else assert(false, `${name} threw non-CompileError: ${e.message}`);
    }
    assert(caught !== undefined, `${name} expected compile error ${code}`);
    same(caught!.code, code, `${name} error code`);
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

test("void direct self-recursion infers void", () => {
  runs(
    "void_walk",
    `
function walk(n: i64, out: Mut<i64[]>) {
  if (n > 0) {
    out.push(n);
    walk(n - 1, out);
  }
}

function walkEarly(n: i64, out: Mut<i64[]>) {
  if (n <= 0) return;
  out.push(n);
  walkEarly(n - 1, out);
}

function main() {
  let a: i64[] = [];
  walk(3, a);
  let b: i64[] = [];
  walkEarly(2, b);
  console.log(a.length, a[0], a[2], b.length, b[0], b[1]);
}
main();
`,
    "3 3 1 2 2 1\n",
  );
});

test("value direct self-recursion infers from base cases", () => {
  runs(
    "value_rec",
    `
function fact(n: i64) {
  if (n <= 1) return 1;
  return n * fact(n - 1);
}

function factRecFirst(n: i64) {
  if (n > 1) return n * factRecFirst(n - 1);
  return 1;
}

function factBlock(n: i64) {
  if (n > 1) {
    const prev = factBlock(n - 1);
    return n * prev;
  }
  return 1;
}

function factTernary(n: i64) {
  return n <= 1 ? 1 : n * factTernary(n - 1);
}

function fib(n: i64) {
  if (n <= 1) return n;
  return fib(n - 1) + fib(n - 2);
}

console.log(fact(5), factRecFirst(5), factBlock(5), factTernary(5), fib(7));
`,
    "120 120 120 120 13\n",
  );
});

test("union base cases, string widening, and generic self-recursion", () => {
  runs(
    "union_and_generic",
    `
function findItem(n: i64) {
  if (n <= 0) return null;
  if (n === 1) return { a: 42 };
  return findItem(n - 1);
}

function bang(n: i64) {
  if (n <= 0) return "go";
  return bang(n - 1) + "!";
}

function repeat<T>(x: T, n: i64) {
  if (n <= 0) return x;
  return repeat(x, n - 1);
}

function main() {
  const found = findItem(3);
  const none = findItem(0);
  console.log(
    found !== null ? found.a : -1,
    none === null,
    bang(3),
    repeat(99, 4),
  );
}
main();
`,
    "42 true go!!! 99\n",
  );
});

test("recursive class instance methods and static methods", () => {
  runs(
    "methods",
    `
class Counter {
  total: i64;
  constructor(start: i64) {
    this.total = start;
  }
  walk(this: Mut<this>, n: i64) {
    if (n > 0) {
      this.total += n;
      this.walk(n - 1);
    }
  }
  sum(n: i64) {
    if (n <= 0) return this.total;
    return n + this.sum(n - 1);
  }
  static fact(n: i64) {
    if (n <= 1) return 1;
    return n * Counter.fact(n - 1);
  }
  static countdown(n: i64, out: Mut<i64[]>) {
    if (n > 0) {
      out.push(n);
      Counter.countdown(n - 1, out);
    }
  }
}

function main() {
  let c = new Counter(10);
  c.walk(4);
  let out: i64[] = [];
  Counter.countdown(3, out);
  console.log(c.total, c.sum(3), Counter.fact(5), out.length);
}
main();
`,
    "20 26 120 3\n",
  );
});

test("local nested recursive functions without return annotations", () => {
  runs(
    "nested",
    `
function main() {
  let total: i64 = 0;
  function walk(n: i64) {
    if (n > 0) {
      total += n;
      walk(n - 1);
    }
  }
  function fact(n: i64) {
    if (n <= 1) return 1;
    return n * fact(n - 1);
  }
  walk(4);
  console.log(total, fact(5));
}
main();
`,
    "10 120\n",
  );
});

test("mutually recursive unannotated functions still fail with E0104", () => {
  fails(
    "mutual",
    `
function even(n: i64) {
  if (n === 0) return true;
  return odd(n - 1);
}
function odd(n: i64) {
  if (n === 0) return false;
  return even(n - 1);
}
console.log(even(4));
`,
    "E0104",
  );

  fails(
    "hybrid_mutual",
    `
function f(n: i64) {
  if (n <= 0) return 1;
  if (n === 1) return f(n - 1);
  return g(n - 1);
}
function g(n: i64) {
  return f(n - 1);
}
console.log(f(3));
`,
    "E0104",
  );
});

test("purely recursive functions without base cases still fail with E0104", () => {
  fails(
    "infinite_fn",
    `
function inf(n: i64) {
  return inf(n);
}
console.log(inf(1));
`,
    "E0104",
  );

  fails(
    "infinite_ternary",
    `
function inf(n: i64) {
  return n > 0 ? inf(n - 1) : inf(n + 1);
}
console.log(inf(1));
`,
    "E0104",
  );

  fails(
    "infinite_method",
    `
class Loop {
  run(n: i64) {
    return this.run(n);
  }
}
const l = new Loop();
console.log(l.run(1));
`,
    "E0104",
  );

  fails(
    "infinite_nested",
    `
function main() {
  function inf(n: i64) {
    return inf(n);
  }
  console.log(inf(1));
}
main();
`,
    "E0104",
  );

  fails(
    "growing_return_type",
    `
function grow(n: i64) {
  if (n <= 0) return 1;
  return [grow(n - 1)];
}
console.log(grow(2));
`,
    "E0104",
  );
});

test("type errors in recursive branches are still caught", () => {
  fails(
    "bad_rec_expr",
    `
function bad(n: i64) {
  if (n <= 1) return 1;
  return bad(n - 1) * "oops";
}
console.log(bad(3));
`,
    "E0103",
  );

  fails(
    "bad_rec_assign",
    `
function badAssign(n: i64) {
  if (n <= 1) return 1;
  const s: string = badAssign(n - 1);
  return s.length;
}
console.log(badAssign(3));
`,
    "E0101",
  );

  fails(
    "bad_void_rec_use",
    `
function badVoid(n: i64) {
  if (n <= 0) return;
  return badVoid(n - 1) + 1;
}
badVoid(3);
`,
    "E0118",
  );
});
