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
// error: 'structuredClone' can't copy a function, as JavaScript's can't, and it holds one
function main() { const o = { f: (x: i64) => x + 1, n: 1 }; const q = structuredClone(o); }
// case: structured_clone_options
// error: 'structuredClone' options are not supported yet
function main() { const q = structuredClone([1], { transfer: [] }); }
