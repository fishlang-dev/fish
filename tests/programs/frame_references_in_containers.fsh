// case: loop_over_references_into_fixed_array_moved
// expect: 5
// expect: a
// expect: 7
// expect: c
// expect: done
// An array's elements are on the heap, and each reference one holds into the generator's own
// fixed array moves with the generator.
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 3> = [
    new N(k, "a"),
    new N(k + 1, "b"),
    new N(k + 2, "c"),
  ];
  const rs: Ref<N>[] = [arr[0], arr[2]];
  for (const x of rs) {
    yield x.v;
    console.log(x.name);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): boolean {
  const a = g.next();
  if (a.done === false) {
    console.log(a.value);
    return true;
  }
  console.log("done");
  return false;
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  while (step(h)) {}
}
// case: loop_over_references_into_fixed_array_moved_each_step
// mode: release
// expect: 5
// expect: a
// expect: 7
// expect: c
// expect: 6
// expect: done
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
type H = { r: Ref<N>; n: i64 };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 3> = [
    new N(k, "a"),
    new N(k + 1, "b"),
    new N(k + 2, "c"),
  ];
  const hs: H[] = [{ r: arr[1], n: 1 }];
  const a: Ref<N> = arr[0];
  const c: Ref<N> = arr[2];
  for (const x of [a, c]) {
    yield x.v;
    console.log(x.name);
  }
  for (const { r } of hs) yield r.v;
}
function main() {
  let gs = [go(5)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n * 3; i++) gs.push(go(0));
    gs.unshift(h);
  }
  console.log("done");
}
// case: references_in_option_union_and_tuple_moved
// expect: 0
// expect: 6
// expect: 7
// expect: 105
// expect: ba
// expect: done
// A reference an Option, a union's member or a tuple holds is found by the member the value
// has when the generator resumes.
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
type U = { kind: "a"; r: Ref<N> } | { kind: "b"; n: i64 };
function uv(u: Ref<U>): i64 {
  return match (u) {
    case { kind: "a", r } => r.v,
    case { kind: "b", n } => n,
  };
}
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 3> = [
    new N(k, "a"),
    new N(k + 1, "b"),
    new N(k + 2, "c"),
  ];
  const o: Ref<N> | null = k > 0 ? arr[1] : null;
  let u: U = { kind: "b", n: 1 };
  const t: [Ref<N>, i64] = [arr[0], 100];
  yield 0;
  u = { kind: "a", r: arr[2] };
  if (o !== null) yield o.v;
  yield uv(u);
  yield t[0].v + t[1];
  if (o !== null) console.log(o.name + t[0].name);
}
function step<G extends Generator<i64>>(g: Mut<G>): boolean {
  const a = g.next();
  if (a.done === false) {
    console.log(a.value);
    return true;
  }
  console.log("done");
  return false;
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  while (step(h)) {}
}
// case: references_in_objects_in_array_moved
// expect: 0
// expect: 6
// expect: 7
// expect: 5
// expect: bca
// expect: done
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
class Hold {
  r: Ref<N>;
  n: i64;
  constructor(r: Ref<N>, n: i64) {
    this.r = r;
    this.n = n;
  }
}
type Box = { inner: { r: Ref<N>; n: i64 }[]; held: Hold | null };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 3> = [
    new N(k, "a"),
    new N(k + 1, "b"),
    new N(k + 2, "c"),
  ];
  let box: Box = { inner: [{ r: arr[1], n: 1 }], held: null };
  yield 0;
  box.inner.push({ r: arr[2], n: 2 });
  box.held = new Hold(arr[0], 3);
  yield box.inner[0]!.r.v;
  yield box.inner[1]!.r.v;
  const held = box.held;
  if (held !== null) {
    yield held.r.v;
    console.log(box.inner[0]!.r.name + box.inner[1]!.r.name + held.r.name);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): boolean {
  const a = g.next();
  if (a.done === false) {
    console.log(a.value);
    return true;
  }
  console.log("done");
  return false;
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  while (step(h)) {}
}
// case: async_references_in_containers_moved
// expect: 5
// expect: a
// expect: 7
// expect: c
// expect: 6
// expect: done
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
async function tick(): Promise<void> {
  await sleep(0);
}
async function* go(k: i64): AsyncGenerator<i64> {
  const arr: FixedArray<N, 3> = [
    new N(k, "a"),
    new N(k + 1, "b"),
    new N(k + 2, "c"),
  ];
  const rs: Ref<N>[] = [arr[0], arr[2]];
  const o: Ref<N> | null = k > 0 ? arr[1] : null;
  for (const x of rs) {
    yield x.v;
    await tick();
    console.log(x.name);
  }
  if (o !== null) yield o.v;
}
async function main() {
  let g = go(5);
  const first = await g.next();
  if (first.done === false) console.log(first.value);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  while (true) {
    const a = await h.next();
    if (a.done === true) break;
    console.log(a.value);
  }
  console.log("done");
}
// case: outside_references_beside_fixed_array_moved
// expect: 5
// expect: a
// expect: 7
// expect: c
// expect: 6
// expect: 9
// expect: done
// Only a reference into where the generator was is moved: one to a caller's value stays.
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
type H = { r: Ref<N>; n: i64 };
function* go(pool: Ref<N[]>, one: Ref<N>): Generator<i64> {
  const arr: FixedArray<N, 2> = [new N(9, "x"), new N(8, "y")];
  const rs: Ref<N>[] = [pool[0]!, pool[2]!];
  const hs: H[] = [
    { r: one, n: 1 },
    { r: arr[0], n: 2 },
  ];
  for (const x of rs) {
    yield x.v;
    console.log(x.name);
  }
  for (const h of hs) yield h.r.v;
  console.log("done");
}
function main() {
  const pool: N[] = [new N(5, "a"), new N(6, "b"), new N(7, "c")];
  let g = go(pool, pool[1]!);
  const a = g.next();
  if (a.done === false) console.log(a.value);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(pool, pool[1]!));
  let h = hs.shift()!;
  while (true) {
    const b = h.next();
    if (b.done === true) break;
    console.log(b.value);
  }
}
// case: owned_receiver_references_moved
// expect: 5
// expect: 7
// expect: 7
// expect: 5
// expect: a
// expect: 7
// expect: c
// expect: done
// The object a generator method owns as `this` lies in the generator, so a reference into it
// moves with the generator wherever it is held.
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
class G {
  d: N;
  k: i64;
  e: N;
  constructor(k: i64) {
    this.d = new N(k, "a");
    this.k = k;
    this.e = new N(k + 2, "c");
  }
  pick(i: i64): Ref<N> {
    return i > 0 ? this.e : this.d;
  }
  *run(this: Own<this>): Generator<i64> {
    const r: Ref<N> = this.e;
    const o: Ref<N> | null = this.k > 0 ? this.pick(1) : null;
    const rs: Ref<N>[] = [this.d, this.e];
    yield this.d.v;
    yield r.v;
    if (o !== null) yield o.v;
    for (const x of rs) {
      yield x.v;
      console.log(x.name);
    }
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): boolean {
  const a = g.next();
  if (a.done === false) {
    console.log(a.value);
    return true;
  }
  console.log("done");
  return false;
}
function main() {
  let g = new G(5).run();
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(new G(5).run());
  let h = hs.shift()!;
  while (step(h)) {}
}
// case: owned_receiver_subject_holding_references_moved
// expect: 0
// expect: 5
// expect: 5
// expect: 5
// expect: disposed 5
// expect: done
// A subject a match made keeps its references in an array, an Option and a union's member, and
// each finds the receiver where the generator went.
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
class Res {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  [Symbol.dispose](): void {
    console.log(`disposed ${this.v}`);
  }
}
type U = { kind: "v"; r: Ref<N> } | { kind: "n"; n: i64 };
type View = { rs: Ref<N>[]; o: Ref<N> | null; u: U; own: Res };
function view(a: Ref<N>, k: i64): View {
  return {
    rs: [a, a],
    o: k > 0 ? a : null,
    u: { kind: "v", r: a },
    own: new Res(k),
  };
}
function inUnion(u: Ref<U>): i64 {
  return match (u) {
    case { kind: "v", r } => r.v,
    case { kind: "n", n } => n,
  };
}
class G {
  d: N;
  k: i64;
  constructor(k: i64) {
    this.d = new N(k, "a");
    this.k = k;
  }
  *run(this: Own<this>): Generator<i64> {
    match (view(this.d, this.k)) {
      case whole if this.k > -5 => {
        yield 0;
        yield whole.rs[1]!.v;
        const o = whole.o;
        if (o !== null) yield o.v;
        yield inUnion(whole.u);
      },
      case _ => {
        yield -1;
      },
    };
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): boolean {
  const a = g.next();
  if (a.done === false) {
    console.log(a.value);
    return true;
  }
  console.log("done");
  return false;
}
function main() {
  let g = new G(5).run();
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(new G(0).run());
  let h = hs.shift()!;
  while (step(h)) {}
}
// case: owned_receiver_lent_to_closure_across_yield
// error: a reference into 'this' is still in use at this 'yield'
// A closure keeps the address of the receiver it borrows, where a resume doesn't look.
class N {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
class G {
  d: N;
  e: N;
  constructor(k: i64) {
    this.d = new N(k);
    this.e = new N(k + 2);
  }
  *run(this: Own<this>): Generator<i64> {
    const f = () => this.e.v;
    yield this.d.v;
    yield f();
  }
}
function main() {
  for (const v of new G(5).run()) console.log(v);
}
// case: owned_receiver_lent_to_delegate
// error: holds a reference into 'this' while it yields
class N {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
class G {
  d: N;
  e: N;
  constructor(k: i64) {
    this.d = new N(k);
    this.e = new N(k + 2);
  }
  *inner(): Generator<i64> {
    yield this.d.v;
    yield this.e.v;
  }
  *run(this: Own<this>): Generator<i64> {
    yield* this.inner();
  }
}
function main() {
  for (const v of new G(5).run()) console.log(v);
}

// case: reference_in_a_boxed_member_of_a_recursive_union_across_yield
// error: a reference into 'arr[...]' is still in use at this 'yield'
// A union that leads back to itself keeps a large member behind a pointer, which the walk that
// moves a generator's references doesn't follow.
class N {
  v: i64;
  name: string;
  constructor(v: i64, name: string) {
    this.v = v;
    this.name = name;
  }
}
type L = { d: i64; next: L | null };
type Big = {
  kind: "v";
  r: Ref<N>;
  s: string;
  a: i64;
  b: i64;
  c: i64;
  d: i64;
  e: i64;
  f: i64;
};
type U = Big | { kind: "l"; l: L };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> = [new N(k, "a"), new N(k + 1, "b")];
  const u: U = {
    kind: "v",
    r: arr[1],
    s: "x",
    a: k,
    b: k,
    c: k,
    d: k,
    e: k,
    f: k,
  };
  yield 0;
  if (u.kind === "v") yield u.r.v;
}
function step<G extends Generator<i64>>(g: Mut<G>): boolean {
  const a = g.next();
  if (a.done === false) {
    console.log(a.value);
    return true;
  }
  return false;
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  while (step(h)) {}
}
