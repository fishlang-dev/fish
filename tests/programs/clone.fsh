// case: clone
// `.clone()` copies an object, an instance or a union; a class's own `clone()` runs instead,
// through a type parameter too.
type Point = { x: i64; y: i64 }

class Counter {
  n: i64 = 0
  bump(this: Mut<this>) {
    this.n = this.n + 1
  }
}

class Tracked {
  copies: i64 = 0
  clone(): Tracked {
    let t = new Tracked()
    t.copies = this.copies + 1
    return t
  }
}

interface Shape {
  sides: i64
}

function twin<T>(t: T): T {
  return t.clone()
}

function main() {
  let p: Point = { x: 1, y: 2 }
  let q = p.clone()
  q.x = 9
  let c = new Counter()
  let d = c.clone()
  d.bump()
  d.bump()
  const u: Point | i64 = { x: 3, y: 4 }
  const v = u.clone()
  const t = new Tracked().clone().clone()
  const w = twin(new Tracked())
  const z = twin({ x: 5, y: 6 })
  print(p.x, q.x, c.n, d.n, typeof v === "number" ? 0 : v.y, t.copies, w.copies, z.y)
}
// expect: 1 9 0 2 4 2 1 6
// case: clone_inherited
// A base's own clone() makes a base, so a derived class without one gets the compiler's copy;
// Copy values clone too.
class Base {
  n: i64 = 1
  clone(): Base {
    let b = new Base()
    b.n = this.n + 100
    return b
  }
}

class Derived extends Base {
  m: i64 = 2
}

function main() {
  const d = new Derived()
  const e: Derived = d.clone()
  const five = 5
  print(e.n, e.m, d.clone().n, new Base().clone().n, five.clone())
}
// expect: 1 2 1 101 5
// case: clone_shape
class Tracked {
  copies: i64 = 0
  clone(extra: i64): Tracked {
    return new Tracked()
  }
}

function main() {}
// error: a 'clone' method must take no parameters and return 'Tracked', since it replaces the compiler's copy
// case: structured_clone
// expect: 1 9 [1,2] [1,2,3]
// expect: 1 7 true
// `structuredClone(x)` is a deep `x.clone()`: changing the copy leaves the original as it was.
type Point = { x: i64; y: i64; tags: i64[] }
function main() {
  const p: Point = { x: 1, y: 2, tags: [1, 2] }
  let q = structuredClone(p)
  q.x = 9
  q.tags.push(3)
  console.log(p.x, q.x, JSON.stringify(p.tags), JSON.stringify(q.tags))
  const m = new Map<string, i64>([["ann", 7]])
  const n = structuredClone(m)
  console.log(n.size, n.get("ann") ?? 0, structuredClone("s") === "s")
}
// case: structured_clone_handle
// error: 'structuredClone' copies as 'clone()' does: can't clone a JoinHandle, or a value holding one
async function work(s: string): Promise<string> { return s + "!"; }
async function main() { const o = { h: spawn(work("a")), n: 1 }; const q = structuredClone(o); const v = await o.h; }
// case: structured_clone_function
// error: 'structuredClone' copies as 'clone()' does: can't clone a value holding a Dyn
function main() { const o = { f: (x: i64) => x + 1, n: 1 }; const q = structuredClone(o); }
// case: structured_clone_options
// error: 'structuredClone' options are not supported yet
function main() { const q = structuredClone([1], { transfer: [] }); }

// case: large_records_copied
type Part = {
  s0: string;
  s1: string;
  s2: string;
  s3: string;
  s4: string;
  s5: string;
  s6: string;
  s7: string;
  s8: string;
  s9: string;
  s10: string;
  s11: string;
  s12: string;
  s13: string;
  s14: string;
  s15: string;
  s16: string;
  s17: string;
  s18: string;
  s19: string;
  s20: string;
  s21: string;
  s22: string;
  s23: string;
  s24: string;
  s25: string;
  s26: string;
  s27: string;
  s28: string;
  s29: string;
  s30: string;
  s31: string;
  s32: string;
  s33: string;
  s34: string;
  s35: string;
  s36: string;
  s37: string;
  s38: string;
  s39: string;
  s40: string;
  s41: string;
  s42: string;
  s43: string;
  s44: string;
  s45: string;
  s46: string;
  s47: string;
  s48: string;
  s49: string;
  s50: string;
  s51: string;
  s52: string;
  s53: string;
  s54: string;
  s55: string;
  s56: string;
  s57: string;
  s58: string;
  s59: string;
  s60: string;
  s61: string;
  s62: string;
  s63: string;
  s64: string;
  s65: string;
  s66: string;
  s67: string;
  s68: string;
  s69: string;
};
type Whole = { a: Part; b: Part; names: string[]; next: Part | null };
function part(t: string): Part {
  return { s0: t, s1: t, s2: t, s3: t, s4: t, s5: t, s6: t, s7: t, s8: t, s9: t, s10: t, s11: t, s12: t, s13: t, s14: t, s15: t, s16: t, s17: t, s18: t, s19: t, s20: t, s21: t, s22: t, s23: t, s24: t, s25: t, s26: t, s27: t, s28: t, s29: t, s30: t, s31: t, s32: t, s33: t, s34: t, s35: t, s36: t, s37: t, s38: t, s39: t, s40: t, s41: t, s42: t, s43: t, s44: t, s45: t, s46: t, s47: t, s48: t, s49: t, s50: t, s51: t, s52: t, s53: t, s54: t, s55: t, s56: t, s57: t, s58: t, s59: t, s60: t, s61: t, s62: t, s63: t, s64: t, s65: t, s66: t, s67: t, s68: t, s69: t };
}
function main() {
  let whole: Whole = { a: part("a1"), b: part("b1"), names: ["n"], next: part("c1") };
  let copy = whole.clone();
  copy.a.s0 = "changed";
  copy.names.push("m");
  copy.b.s69 = "last";
  const all = [whole.clone(), copy.clone()];
  const again = all.clone();
  const held = new Map<string, Whole>([["k", copy]]);
  const kept = held.clone();
  console.log(whole.a.s0, whole.names.length, whole.b.s69, whole.next!.s1);
  console.log(again[1]!.a.s0, again[1]!.names.length, again[0]!.b.s69);
  console.log(kept.get("k")!.a.s0, kept.get("k")!.b.s69, kept.get("k")!.next!.s69);
}
// expect: a1 1 b1 c1
// expect: changed 2 b1
// expect: changed last c1
