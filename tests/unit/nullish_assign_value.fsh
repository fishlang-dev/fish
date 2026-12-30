// ??= as a value expression: runtime behavior under FISH_LEAKS=1 and compile-time refusals
// for immutable targets and overlapping borrows.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

// Builds `source` with the compiler under test, runs the native binary with FISH_LEAKS=1, and
// asserts clean exit, empty stderr (no leaks or panics), and exact stdout.
function runClean(name: string, source: string, wantStdout: string): void {
  const dir = scratch("fish-nullish-assign-");
  const program = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), program, out))
      warnings.push(formatError(w, program, source, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, `build ${name} failed:\n${formatError(e, program, source)}`);
    assert(false, `build ${name} failed: ${(e as { message: string }).message}`);
  }
  same(warnings.join("\n"), "", `warnings building ${name}`);
  const run = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(run.stdout);
  const stderr = text(run.stderr);
  const status = run.status ?? -1;
  removed(dir);
  same(stderr, "", `${name} stderr (leaks or panics)`);
  assert(status === 0, `${name} exited with ${status}\nstdout:\n${stdout}`);
  same(stdout, wantStdout, `${name} stdout`);
}

// Checks `source` and asserts at least one compile error containing `want`.
function refuses(name: string, source: string, want: string): void {
  const dir = scratch("fish-nullish-assign-err-");
  const program = join(dir, `${name}.fsh`);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  let formatted: string[] = [];
  let count: usize = 0;
  try {
    const errors = checkProgram(cachedSession(), program);
    count = errors.length;
    for (const e of errors) formatted.push(formatError(e, program, source));
  } catch (e) {
    if (e instanceof CompileError) {
      count = 1;
      formatted.push(formatError(e, program, source));
    } else {
      removed(dir);
      assert(false, `${name}: unexpected error: ${(e as { message: string }).message}`);
    }
  }
  const all = formatted.join("\n");
  removed(dir);
  assert(
    count > 0 && all.includes(want),
    `${name}: expected compile error containing:\n${want}\n--- got (${count} errors):\n${all}`,
  );
}

test(
  "dictionary ??= as a value short-circuits, evaluates key once, and mutates in place",
  () => {
    runClean(
      "dict_nullish_assign",
      `class Counter {
  n: i64 = 0;
  inc(this: Mut<this>) {
    this.n += 1;
  }
}

function main() {
  let keyCalls: i64 = 0;
  let rhsCalls: i64 = 0;
  function nextKey(k: string): string {
    keyCalls += 1;
    return k;
  }
  function makeList(): i64[] {
    rhsCalls += 1;
    return [];
  }

  let r: Record<string, i64[]> = {};
  (r[nextKey("a")] ??= makeList()).push(1);
  (r[nextKey("a")] ??= makeList()).push(2);
  (r.b ??= []).push(9);
  console.log(keyCalls, rhsCalls, r["a"]!.join(","), r["b"]!.join(","));

  let nullable: Record<string, i64[] | null> = {};
  nullable["x"] = null;
  (nullable["x"] ??= makeList()).push(7);
  (nullable["x"] ??= makeList()).push(8);
  console.log(rhsCalls, nullable["x"]!!.join(","));

  let counts: Record<string, Counter> = {};
  (counts["c"] ??= new Counter()).inc();
  (counts["c"] ??= new Counter()).inc();
  console.log(counts["c"]!.n);
}
`,
      "2 1 1,2 9\n2 7,8\n2\n",
    );
  },
  { timeout: 120_000 },
);

test(
  "object, class, local, Mut param, and array element ??= as a value",
  () => {
    runClean(
      "places_nullish_assign",
      `class Box {
  items: i64[] | null = null;
  v: i64 | null = null;
  add(this: Mut<this>, n: i64) {
    (this.items ??= []).push(n);
  }
}

function getBox<A extends Lifetime>(b: Mut<Box, A>, calls: Mut<i64>): Mut<Box, A> {
  calls += 1;
  return b;
}

function pushParam(x: Mut<i64[] | null>, n: i64) {
  (x ??= []).push(n);
}

function main() {
  let idxCalls: i64 = 0;
  let boxCalls: i64 = 0;
  let rhsCalls: i64 = 0;
  function nextIdx(i: usize): usize {
    idxCalls += 1;
    return i;
  }
  function makeArr(): i64[] {
    rhsCalls += 1;
    return [];
  }

  let opt: { items?: i64[] } = {};
  (opt.items ??= makeArr()).push(1);
  (opt.items ??= makeArr()).push(2);
  console.log(rhsCalls, opt.items!.join(","));

  let nullable: { items: i64[] | null } = { items: null };
  (nullable.items ??= []).push(3);
  (nullable.items ??= []).push(4);
  console.log(nullable.items!.join(","));

  let x: i64[] | null = null;
  (x ??= makeArr()).push(5);
  (x ??= makeArr()).push(6);
  console.log(rhsCalls, x!.join(","));

  let y: i64[] | null = null;
  pushParam(y, 10);
  pushParam(y, 20);
  console.log(y!.join(","));

  let b = new Box();
  b.add(11);
  b.add(12);
  const bv = (getBox(b, boxCalls).v ??= 42);
  const bv2 = (getBox(b, boxCalls).v ??= 99);
  console.log(boxCalls, bv, bv2, b.items!.join(","));

  let arr: (i64[] | null)[] = [null, null];
  (arr[nextIdx(0)] ??= makeArr()).push(100);
  (arr[nextIdx(0)] ??= makeArr()).push(200);
  console.log(idxCalls, rhsCalls, arr[0]!.join(","));
}
`,
      "1 1,2\n3,4\n2 5,6\n10,20\n2 42 42 11,12\n2 3 100,200\n",
    );
  },
  { timeout: 120_000 },
);

test(
  "Copy values and borrowed non-Copy values from ??=",
  () => {
    runClean(
      "copy_and_borrow_nullish_assign",
      `function takesRef(s: Ref<string>): usize {
  return s.length;
}

function takesMut(xs: Mut<i64[]>): void {
  xs.push(99);
}

function main() {
  let loudCalls: i64 = 0;
  function loud(n: i64): i64 {
    loudCalls += 1;
    return n;
  }

  let x: i64 | null = null;
  const n1 = (x ??= loud(10)) + 5;
  const n2 = (x ??= loud(20)) + 5;
  const copyVal = (x ??= 30);
  x = 77;
  console.log(loudCalls, n1, n2, copyVal, x);

  let r: Record<string, i64> = {};
  const rn1 = (r["k"] ??= loud(4)) + 1;
  const rn2 = (r["k"] ??= loud(8)) + 1;
  console.log(loudCalls, rn1, rn2);

  let o: { name: string | null; items: i64[] | null } = { name: null, items: null };
  const s = (o.name ??= "default".repeat(4));
  o.name = "replaced".repeat(4);
  console.log(s.length, takesRef(s), o.name!.length);
  console.log(takesRef(o.name ??= "unused"));
  takesMut(o.items ??= []);
  takesMut(o.items ??= []);
  console.log(o.items!.join(","));

  let local: i64[] | null = null;
  const lent = (local ??= []);
  lent.push(1);
  lent.push(2);
  console.log(local!.join(","));

  let narrowed: string | null = null;
  narrowed ??= "hello";
  console.log(narrowed.length);
}
`,
      "1 15 15 10 77\n2 5 5\n28 28 32\n32\n99,99\n1,2\n5\n",
    );
  },
  { timeout: 120_000 },
);

test(
  "refuses ??= on const, Ref, readonly, and frozen targets",
  () => {
    refuses(
      "nullish_const",
      `function main() {
  const x: i64 | null = null;
  const v = (x ??= 1);
  console.log(v);
}
`,
      "const",
    );

    refuses(
      "nullish_ref_field",
      `function f(o: Ref<{ x?: i64 }>) {
  const v = (o.x ??= 1);
  console.log(v);
}
function main() {
  const o: { x?: i64 } = {};
  f(o);
}
`,
      "Ref",
    );

    refuses(
      "nullish_ref_dict",
      `function f(r: Ref<Record<string, i64[]>>) {
  (r["a"] ??= []).push(1);
}
function main() {
  const r: Record<string, i64[]> = {};
  f(r);
}
`,
      "Ref",
    );

    refuses(
      "nullish_readonly",
      `interface R { readonly x?: i64; }
function main() {
  let r: R = {};
  const v = (r.x ??= 1);
  console.log(v);
}
`,
      "readonly",
    );

    refuses(
      "nullish_frozen",
      `function main() {
  const o = Object.freeze({ x: null as i64 | null });
  const v = (o.x ??= 1);
  console.log(v);
}
`,
      "frozen",
    );
  },
  { timeout: 120_000 },
);

test(
  "move/borrow checker refuses mutating or moving base while loan from ??= is live",
  () => {
    refuses(
      "nullish_loan_mutate_local",
      `function main() {
  let x: i64[] | null = null;
  const a = (x ??= []);
  x = null;
  a.push(1);
}
`,
      "borrows",
    );

    refuses(
      "nullish_loan_move_local",
      `function main() {
  let x: i64[] | null = null;
  const a = (x ??= []);
  const moved = x;
  a.push(1);
  console.log(moved === null);
}
`,
      "borrows",
    );

    refuses(
      "nullish_loan_mutate_field",
      `function main() {
  let o: { items: i64[] | null } = { items: null };
  const a = (o.items ??= []);
  o.items = null;
  a.push(1);
}
`,
      "borrows",
    );

    refuses(
      "nullish_loan_mutate_dict",
      `function main() {
  let r: Record<string, i64[]> = {};
  const a = (r["a"] ??= []);
  r["b"] = [];
  a.push(1);
}
`,
      "borrows",
    );

    refuses(
      "nullish_dict_replace_in_key",
      `function main() {
  let r: Record<string, i64[]> = {};
  function replaceR(): string {
    r = {};
    return "a";
  }
  (r[replaceR()] ??= []).push(1);
}
`,
      "lent mutably",
    );

    refuses(
      "nullish_dict_replace_in_rhs",
      `function main() {
  let r: Record<string, i64[]> = {};
  function replaceR(): i64[] {
    r = {};
    return [];
  }
  (r["a"] ??= replaceR()).push(1);
}
`,
      "lent mutably",
    );
  },
  { timeout: 120_000 },
);

test(
  "getter/setter ??= preserves refcounts under FISH_LEAKS=1 and refuses setter-only",
  () => {
    runClean(
      "getter_setter_nullish_assign",
      `class Holder {
  _num: i64 | null = null;
  _name: string | null = null;
  sets: i64 = 0;

  get num(): i64 | null {
    return this._num;
  }
  set num(v: i64 | null) {
    this.sets += 1;
    this._num = v;
  }

  get name(): string | null {
    return this._name;
  }
  set name(v: string | null) {
    this.sets += 1;
    this._name = v;
  }
}

function main() {
  let h = new Holder();
  const n1 = (h.num ??= 10);
  const n2 = (h.num ??= 20);
  const s1 = (h.name ??= "alpha".repeat(8));
  const s2 = (h.name ??= "beta".repeat(8));
  h.name = "gamma".repeat(8);
  console.log(h.sets, n1, n2, s1.length, s2.length, h.name!.length);
}
`,
      "3 10 10 40 40 40\n",
    );

    refuses(
      "nullish_setter_only",
      `class WriteOnly {
  _v: i64 | null = null;
  set v(x: i64 | null) {
    this._v = x;
  }
}
function main() {
  let w = new WriteOnly();
  const x = (w.v ??= 1);
  console.log(x);
}
`,
      "setter",
    );

    runClean(
      "noncopy_setter_statement",
      `class ListHolder {
  _items: i64[] | null = null;
  sets: i64 = 0;

  get items(): i64[] | null {
    return this._items === null ? null : this._items.clone();
  }
  set items(v: i64[] | null) {
    this.sets += 1;
    this._items = v;
  }
}

function main() {
  let h = new ListHolder();
  h.items ??= [1, 2];
  h.items ??= [3, 4];
  console.log(h.sets, h._items!.join(","));
}
`,
      "1 1,2\n",
    );

    refuses(
      "noncopy_setter_value_refused",
      `class ListHolder {
  _items: i64[] | null = null;
  get items(): i64[] | null {
    return this._items === null ? null : this._items.clone();
  }
  set items(v: i64[] | null) {
    this._items = v;
  }
}
function main() {
  let h = new ListHolder();
  const a = (h.items ??= [1, 2]);
  console.log(a.length);
}
`,
      "setter",
    );
  },
  { timeout: 120_000 },
);

test(
  "narrowed local and Dyn member ??= under FISH_LEAKS=1",
  () => {
    runClean(
      "narrowed_local_and_dyn_nullish_assign",
      `interface Named {
  name: string | null;
}

class Entry implements Named {
  name: string | null = null;
}

function fillDyn(d: Mut<Dyn<Named>>): void {
  const s1 = (d.name ??= "first".repeat(8));
  const s2 = (d.name ??= "second".repeat(8));
  d.name = "third".repeat(8);
  console.log(s1.length, s2.length, d.name!.length);
}

function main() {
  let x: i64 | null = null;
  if (x === null) {
    const y = (x ??= 5);
    console.log(y, x);
  }
  let entry = new Entry();
  let d: Dyn<Named> = entry;
  fillDyn(d);
}
`,
      "5 5\n40 40 40\n",
    );
  },
  { timeout: 120_000 },
);
