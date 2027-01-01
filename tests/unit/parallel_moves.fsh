// Unit tests for deterministic parallel move checking across worker threads.
// Verifies byte-identical LLVM IR, identical diagnostics and ordering, multi-module programs,
// closures/lentOn/async interplay, and keepsKnown ref-holding methods between workers=1 and workers=4.
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check, checkAsync } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { checkedSourceAsync } from "../../src/queries.fsh";
import { same } from "./support.fsh";

async function emitIrWithWorkers(
  src: string,
  workers: usize,
  release: boolean = false,
): Promise<string> {
  try {
    let session = cachedSession();
    session.moveWorkers = workers;
    let compilation = newCompilation(session);
    const program = parse(src, compilation.ids);
    const checked = await checkAsync(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "parallel_moves_test.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    return done.ir.join("\n");
  } catch (e) {
    assert(false, `emitIrWithWorkers(${workers}) failed: ${e.message}`);
    return "";
  }
}

function emitIrSync(src: string, release: boolean = false): string {
  try {
    let session = cachedSession();
    session.moveWorkers = 1;
    let compilation = newCompilation(session);
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "parallel_moves_test.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    return done.ir.join("\n");
  } catch (e) {
    assert(false, `emitIrSync failed: ${e.message}`);
    return "";
  }
}

async function collectErrorsWithWorkers(
  src: string,
  workers: usize,
): Promise<string[]> {
  let session = cachedSession();
  session.moveWorkers = workers;
  let compilation = newCompilation(session);
  try {
    const program = parse(src, compilation.ids);
    await checkAsync(compilation, program, false);
    return [];
  } catch (e) {
    if (!(e instanceof CompileError))
      assert(false, `unexpected error: ${e.message}`);
    const err = e as CompileError;
    const list = err.errors.length > 0 ? err.errors : [err];
    return list.map((x) => `${x.code}@${x.start}-${x.end}:${x.message}`);
  }
}

async function collectWarningsWithWorkers(
  src: string,
  workers: usize,
): Promise<string[]> {
  try {
    let session = cachedSession();
    session.moveWorkers = workers;
    let compilation = newCompilation(session);
    const program = parse(src, compilation.ids);
    const checked = await checkAsync(compilation, program, false);
    return checked.warnings.map(
      (w) => `${w.code}@${w.start}-${w.end}:${w.message}`,
    );
  } catch (e) {
    assert(false, `collectWarningsWithWorkers(${workers}) failed: ${e.message}`);
    return [];
  }
}

test("multi-function program with moves, borrows, drops, generics, and closures produces byte-identical LLVM IR", async () => {
  const src = `
class Boxed {
  label: string;
  items: i64[];
  constructor(label: string, items: i64[]) {
    this.label = label;
    this.items = items;
  }
  total(this: Ref<this>): i64 {
    let acc: i64 = 0;
    for (const v of this.items) acc += v;
    return acc;
  }
  append(this: Mut<this>, v: i64): void {
    this.items.push(v);
  }
}

function consumeBox(b: Boxed): i64 {
  return b.total() + (b.label.length as i64);
}

function f1(a: string, b: string): i64 {
  let x = new Boxed(a, [1, 2, 3]);
  x.append(4);
  const n = x.total();
  const c = consumeBox(x);
  return n + c + (b.length as i64);
}

function f2(xs: i64[]): i64 {
  let ys = xs;
  ys.push(10);
  let sum: i64 = 0;
  for (const v of ys) sum += v;
  return sum;
}

function f3(s: Ref<string>): i64 {
  const a = s.length as i64;
  return a * 2;
}

function f4(n: i64): i64 {
  let b = new Boxed("four", [n, n + 1, n + 2]);
  const r: Ref<Boxed> = b;
  const t = r.total();
  b.append(t);
  return consumeBox(b);
}

function f5(flag: boolean): i64 {
  let a = new Boxed("left", [5]);
  let b = new Boxed("right", [6, 7]);
  if (flag) {
    return consumeBox(a) + b.total();
  }
  return a.total() + consumeBox(b);
}

function f6<T>(x: T): T {
  return x;
}

function f7(): i64 {
  const s = f6<string>("hello");
  const v = f6<i64[]>([1, 2, 3]);
  return (s.length as i64) + f2(v);
}

function f8(base: i64): i64 {
  let acc = base;
  function bump(k: i64): void {
    acc += k;
  }
  bump(3);
  bump(4);
  return acc;
}

function f9(seed: i64): i64 {
  let xs = [seed, seed + 1];
  const add = (k: i64): i64 => k + seed;
  return add(xs[0]!) + add(xs[1]!);
}

function main(): void {
  const name = "fish";
  const total =
    f1("a", "b") +
    f2([1, 2]) +
    f3(name) +
    f4(3) +
    f5(true) +
    f7() +
    f8(10) +
    f9(5);
  console.log(total);
}
`;
  const irSync = emitIrSync(src);
  const ir1 = await emitIrWithWorkers(src, 1);
  const ir4 = await emitIrWithWorkers(src, 4);
  same(ir1, irSync, "workers=1 matches synchronous check IR byte-for-byte");
  same(ir4, ir1, "workers=4 matches workers=1 IR byte-for-byte");
});

test("multi-module program produces byte-identical LLVM IR with workers=1 and workers=4", async () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-par-moves-"));
    try {
      writeFileSync(
        join(dir, "math_mod.fsh"),
        `
export function sumMoved(xs: i64[]): i64 {
  let acc: i64 = 0;
  for (const x of xs) acc += x;
  return acc;
}
export function pairScore(a: string, b: string): i64 {
  return (a.length as i64) + (b.length as i64);
}
export function scaleAll(xs: Mut<i64[]>, factor: i64): void {
  for (let i: usize = 0; i < xs.length; i++) xs[i] = xs[i]! * factor;
}
`,
      );
      writeFileSync(
        join(dir, "holder_mod.fsh"),
        `
export class Holder {
  name: string;
  values: i64[];
  constructor(name: string, values: i64[]) {
    this.name = name;
    this.values = values;
  }
  count(this: Ref<this>): i64 {
    return this.values.length as i64;
  }
}
export function drainHolder(h: Holder): i64 {
  let s: i64 = h.name.length as i64;
  for (const v of h.values) s += v;
  return s;
}
`,
      );
      const entry = join(dir, "entry.fsh");
      const entrySrc = `
import { sumMoved, pairScore, scaleAll } from "./math_mod.fsh";
import { Holder, drainHolder } from "./holder_mod.fsh";

function stageA(): i64 {
  let arr = [1, 2, 3, 4];
  scaleAll(arr, 2);
  return sumMoved(arr);
}

function stageB(): i64 {
  const h = new Holder("beta", [10, 20]);
  return h.count() + drainHolder(h);
}

function stageC(): i64 {
  return pairScore("alpha", "gamma");
}

function main(): void {
  console.log(stageA() + stageB() + stageC());
}
`;
      writeFileSync(entry, entrySrc);

      const compileMod = async (workers: usize): Promise<string> => {
        try {
          let session = cachedSession();
          session.moveWorkers = workers;
          let compilation = newCompilation(session);
          let looked: string[] = [];
          const made = await checkedSourceAsync(
            compilation,
            entry,
            entrySrc,
            false,
            looked,
          );
          const done = codegenChecked(made.checked, {
            src: entrySrc,
            file: entry,
            release: false,
            panic: "unwind",
            sources: [...made.loaded.sources],
            keep: false,
          });
          return done.ir.join("\n");
        } catch (e) {
          assert(false, `multi-module compile(${workers}) failed: ${e.message}`);
          return "";
        }
      };

      const ir1 = await compileMod(1);
      const ir4 = await compileMod(4);
      same(
        ir4,
        ir1,
        "multi-module workers=4 IR matches workers=1 byte-for-byte",
      );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `multi-module test fs error: ${e.message}`);
  }
});

test("sequential and parallel report identical move and borrow errors in exact same order", async () => {
  const src = `
function takes(xs: i64[]): i64 {
  let kept: i64[][] = [];
  kept.push(xs);
  return kept.length as i64;
}

function bad1(): i64 {
  const a = [1, 2, 3];
  const n = takes(a);
  return n + (a.length as i64);
}

function bad2(): i64 {
  let b = [4, 5, 6];
  const r: Ref<i64[]> = b;
  const n = takes(b);
  return n + (r.length as i64);
}

function bad3(x: Ref<i64[]>): i64 {
  return takes(x);
}

function bad4(): i64 {
  const c = [7, 8, 9];
  const n = takes(c);
  return n + (c.length as i64);
}

function bad5(): i64 {
  const d = [10, 11];
  const m = takes(d);
  return m + (d.length as i64);
}

function main(): void {
  const ok = [0];
  console.log(bad1() + bad2() + bad3(ok) + bad4() + bad5());
}
`;
  const errs1 = await collectErrorsWithWorkers(src, 1);
  const errs4 = await collectErrorsWithWorkers(src, 4);
  assert(
    errs1.length >= 4,
    `expected at least 4 move errors, got ${errs1.length}: ${errs1.join(" | ")}`,
  );
  same(String(errs4.length), String(errs1.length), "same number of errors");
  for (let i: usize = 0; i < errs1.length; i++) {
    same(errs4[i]!, errs1[i]!, `error ${i} matches in code, span, and message`);
  }
});

test("sequential and parallel report identical warnings in exact same order", async () => {
  const src = `
function w1(): i64 {
  let a: i64 = 1;
  return a;
}
function w2(): i64 {
  let b: i64 = 2;
  return b;
}
function w3(): i64 {
  let c: i64 = 3;
  return c;
}
function w4(): i64 {
  let d: i64 = 4;
  return d;
}
function w5(): i64 {
  let e: i64 = 5;
  return e;
}
function main(): void {
  console.log(w1() + w2() + w3() + w4() + w5());
}
`;
  const warn1 = await collectWarningsWithWorkers(src, 1);
  const warn4 = await collectWarningsWithWorkers(src, 4);
  same(String(warn4.length), String(warn1.length), "same warning count");
  for (let i: usize = 0; i < warn1.length; i++) {
    same(warn4[i]!, warn1[i]!, `warning ${i} matches`);
  }
});

test("keepsKnown ref-holding mutable methods and recursive ref-holding methods stay identical", async () => {
  const validSrc = `
class RefBox<L extends Lifetime> {
  held: Ref<string, L>;
  count: i64;
  constructor(held: Ref<string, L>) {
    this.held = held;
    this.count = 0;
  }
  touch(this: Mut<this>, other: Ref<string>): i64 {
    this.count += other.length as i64;
    return this.count;
  }
  touchRec(this: Mut<this>, other: Ref<string>, depth: i64): i64 {
    if (depth <= 0) return this.count;
    this.count += other.length as i64;
    return this.touchRec(other, depth - 1);
  }
  replaceHeld(this: Mut<this>, next: Ref<string, L>): void {
    this.held = next;
  }
}

function caller1(a: string): i64 {
  let b = new RefBox(a);
  let tmp = "ephemeral";
  const r = b.touch(tmp);
  tmp = "updated";
  return r + (b.held.length as i64) + (tmp.length as i64);
}

function caller2(a: string): i64 {
  let b = new RefBox(a);
  let tmp = "ephemeral2";
  const r = b.touchRec(tmp, 2);
  tmp = "updated2";
  return r + (b.held.length as i64) + (tmp.length as i64);
}

function caller3(a: string, c: string): i64 {
  let b = new RefBox(a);
  b.replaceHeld(c);
  return b.held.length as i64;
}

function helper4(x: i64): i64 {
  return x * 3;
}

function helper5(x: i64): i64 {
  return x + 7;
}

function main(): void {
  console.log(
    caller1("one") +
      caller2("two") +
      caller3("three", "four") +
      helper4(2) +
      helper5(3),
  );
}
`;
  const ir1 = await emitIrWithWorkers(validSrc, 1);
  const ir4 = await emitIrWithWorkers(validSrc, 4);
  same(ir4, ir1, "keepsKnown valid program IR matches between workers=1 and workers=4");

  const invalidSrc = `
class RefBox<L extends Lifetime> {
  held: Ref<string, L>;
  constructor(held: Ref<string, L>) {
    this.held = held;
  }
  replaceHeld(this: Mut<this>, next: Ref<string, L>): void {
    this.held = next;
  }
}

function badKeep(a: string): i64 {
  let b = new RefBox(a);
  let short = "local";
  b.replaceHeld(short);
  short = "changed";
  return (b.held.length as i64) + (short.length as i64);
}

function ok1(x: i64): i64 { return x + 1; }
function ok2(x: i64): i64 { return x + 2; }
function ok3(x: i64): i64 { return x + 3; }

function main(): void {
  console.log(badKeep("a") + ok1(1) + ok2(2) + ok3(3));
}
`;
  const errs1 = await collectErrorsWithWorkers(invalidSrc, 1);
  const errs4 = await collectErrorsWithWorkers(invalidSrc, 4);
  assert(errs1.length > 0, "expected keepsKnown borrow error");
  same(
    String(errs4.length),
    String(errs1.length),
    "same error count for keepsKnown violation",
  );
  for (let i: usize = 0; i < errs1.length; i++) {
    same(errs4[i]!, errs1[i]!, `keepsKnown error ${i} matches`);
  }
});

test("ref-holding base and subclass constructors with super(localRef) match between workers=1 and workers=4", async () => {
  const validSrc = `
class BaseRef<L extends Lifetime> {
  held: Ref<string, L>;
  constructor(held: Ref<string, L>) {
    this.held = held;
  }
}

class ChildRef<L extends Lifetime> extends BaseRef<L> {
  tag: i64;
  constructor(held: Ref<string, L>, tag: i64) {
    super(held);
    this.tag = tag;
  }
}

function useChild(s: string): i64 {
  const c = new ChildRef(s, 7);
  return (c.held.length as i64) + c.tag;
}

function pad1(n: i64): i64 { return n + 1; }
function pad2(n: i64): i64 { return n + 2; }
function pad3(n: i64): i64 { return n + 3; }

function main(): void {
  console.log(useChild("hello") + pad1(1) + pad2(2) + pad3(3));
}
`;
  const ir1 = await emitIrWithWorkers(validSrc, 1);
  const ir4 = await emitIrWithWorkers(validSrc, 4);
  same(
    ir4,
    ir1,
    "ref-holding subclass constructor valid IR matches between workers=1 and workers=4",
  );

  const invalidSrc = `
class BaseRef<L extends Lifetime> {
  held: Ref<string, L>;
  constructor(held: Ref<string, L>) {
    this.held = held;
  }
}

class BadChild<L extends Lifetime> extends BaseRef<L> {
  constructor() {
    const local = "ephemeral";
    super(local);
  }
}

function pad1(n: i64): i64 { return n + 1; }
function pad2(n: i64): i64 { return n + 2; }
function pad3(n: i64): i64 { return n + 3; }

function main(): void {
  const c = new BadChild();
  console.log((c.held.length as i64) + pad1(1) + pad2(2) + pad3(3));
}
`;
  const errs1 = await collectErrorsWithWorkers(invalidSrc, 1);
  const errs4 = await collectErrorsWithWorkers(invalidSrc, 4);
  assert(
    errs1.length > 0,
    "expected borrow error when super() keeps a local reference",
  );
  same(
    String(errs4.length),
    String(errs1.length),
    "same error count for super(localRef) dangling borrow",
  );
  for (let i: usize = 0; i < errs1.length; i++) {
    same(errs4[i]!, errs1[i]!, `super(localRef) error ${i} matches`);
  }
});

test("comptime calling deferred normal and generic helper functions matches between workers=1 and workers=4", async () => {
  const src = `
function helperSum(xs: i64[]): i64 {
  let acc: i64 = 0;
  for (const x of xs) acc += x;
  return acc;
}

function genericDouble<T>(x: T): T {
  return x;
}

function helperMix(n: i64): i64 {
  const arr = genericDouble<i64[]>([n, n + 1, n + 2]);
  return helperSum(arr);
}

const COMPTIME_VAL = comptime helperMix(10);

function pad1(a: i64[]): i64 { return helperSum(a); }
function pad2(a: i64[]): i64 { return helperSum(a) + 1; }
function pad3(a: i64[]): i64 { return helperSum(a) + 2; }
function pad4(a: i64[]): i64 { return helperSum(a) + 3; }

function main(): void {
  console.log(
    COMPTIME_VAL +
      pad1([1, 2]) +
      pad2([3, 4]) +
      pad3([5, 6]) +
      pad4([7, 8]),
  );
}
`;
  const ir1 = await emitIrWithWorkers(src, 1);
  const ir4 = await emitIrWithWorkers(src, 4);
  same(
    ir4,
    ir1,
    "comptime calling deferred helpers IR matches between workers=1 and workers=4",
  );
});
