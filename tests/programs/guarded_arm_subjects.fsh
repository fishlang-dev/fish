// case: guarded_arm_name_kept_in_array
// expect: 0
// expect: 5
// expect: 10
// expect: disposed r5 0
// A guarded arm's names point at the subject the match made, which stays where it is when the
// generator moves between steps, so a copy of a name kept in an array still finds it.
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(): Generator<i64> {
  match (mk(5)) {
    case { d, k } if k > 0 => { const rs = [d]; yield 0; yield rs[0]!.v; yield d.v + rs[0]!.v; },
    case _ => {},
  };
}
function main() {
  let g = go();
  const a = g.next();
  if (a.done === false) console.log(a.value);
  let h = g;
  const b = h.next();
  if (b.done === false) console.log(b.value);
  let hs = [h];
  let last = hs.pop()!;
  for (const v of last) console.log(v);
}
// case: guarded_arm_change_through_kept_name
// expect: 0
// expect: 2
// expect: 7
// expect: disposed r3 7
// expect: disposed r7 1
// expect: disposed r7 2
// expect: disposed r7 7
// expect: disposed r7 7
// A change made through the name or through its copy reaches the one subject, which is dropped
// once: when its arm ends, or with a generator dropped at any pause in the arm.
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(k: i64): Generator<i64> {
  match (mk(k)) {
    case { d, k } if k > 0 => {
      const rs = [d];
      d.last.set(1);
      yield 0;
      d.last.set(d.last.get() + 1);
      yield rs[0]!.last.get();
      rs[0]!.last.set(rs[0]!.last.get() + 5);
      yield d.last.get();
    },
    case _ => {},
  };
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
  for (let k = 0; k < 5; k++) { let g = go(7); for (let i = 0; i < k; i++) g.next(); let h = g; }
}
// case: guarded_arm_name_kept_in_option
// expect: 0
// expect: 3
// expect: 2
// expect: disposed r3 2
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(k: i64): Generator<i64> {
  match (mk(k)) {
    case { d, k } if k > 0 => {
      const o: Ref<R> | null = d;
      yield 0;
      if (o !== null) { o.last.set(2); yield o.v; }
      yield d.last.get();
    },
    case _ => {},
  };
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
}
// case: guarded_arm_name_lent_to_generator
// expect: 0
// expect: 3
// expect: 6
// expect: disposed r3 3
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* inner(r: Ref<R>): Generator<i64> { yield r.v; r.last.set(3); yield r.v + r.last.get(); }
function* go(k: i64): Generator<i64> {
  match (mk(k)) {
    case { d, k } if k > 0 => {
      let it = inner(d);
      yield 0;
      const a = it.next();
      if (a.done === false) yield a.value;
      const b = it.next();
      if (b.done === false) yield b.value;
    },
    case _ => {},
  };
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
}
// case: guarded_arms_tried_in_turn
// expect: 1
// expect: 3
// expect: disposed r3 0
// expect: 10
// expect: 14
// expect: disposed r13 1
// expect: 100
// expect: 203
// expect: disposed r203 0
// expect: 217
// A failed guard leaves the subject whole for the arms after it, and each turn of the loop
// makes and drops its own.
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(k: i64): Generator<i64> {
  let total = 0;
  for (const j of [k, k + 10, k + 200]) {
    match (mk(j)) {
      case { d, k } if k > 100 => { const rs = [d]; yield 100; yield rs[0]!.v; total += rs[0]!.v; },
      case { d, k } if k > 9 => { const rs = [d]; d.last.set(1); yield 10; yield rs[0]!.v + rs[0]!.last.get(); total += rs[0]!.v; },
      case { d } => { const own = [d]; yield 1; yield own[0]!.v; total += 1; },
    };
  }
  yield total;
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
}
// case: guarded_arm_left_by_throw_and_return
// expect: 0
// expect: disposed r3 0
// expect: -1
// expect: 0
// expect: 4
// expect: disposed r4 0
// expect: 8
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(k: i64): Generator<i64> {
  try {
    match (mk(k)) {
      case { d, k } if k > 0 => { const rs = [d]; yield 0; if (rs[0]!.v > 2) throw new Error("big"); yield 1; },
      case _ => {},
    };
  } catch (e) { yield -1; }
  const got = match (mk(k + 1)) {
    case { d, k } if k > 5 => d.v,
    case { d, k } if k > 0 => { const rs = [d]; yield 0; yield rs[0]!.v; return k * 2; },
    case _ => 0,
  };
  yield got;
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
}
function main() {
  let g1 = go(3);
  step(g1);
  let g2 = g1;
  step(g2);
  let g3 = g2;
  step(g3);
  let g4 = g3;
  step(g4);
  let g5 = g4;
  step(g5);
  let g6 = g5;
  step(g6);
}
// case: guarded_arms_nested
// expect: 0
// expect: 7
// expect: 2
// expect: disposed r4 2
// expect: 3
// expect: disposed r3 0
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(k: i64): Generator<i64> {
  match (mk(k)) {
    case { d, k } if k > 0 => {
      match (mk(k + 1)) {
        case { d: e, k: j } if j > 0 => { const rs = [d, e]; yield 0; e.last.set(2); yield rs[0]!.v + rs[1]!.v; yield rs[1]!.last.get(); },
        case _ => {},
      };
      yield d.v;
    },
    case _ => {},
  };
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
}
// case: guarded_arm_parts_of_variants
// expect: 2
// expect: 18
// expect: disposed r7 0
// expect: disposed r8 3
// expect: 1
// expect: 7
// expect: disposed r3 4
// expect: 0
// expect: 9
// expect: disposed r3 6
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
enum E { Leaf(R), Pair(R, R), Empty }
function mke(k: i64): E {
  if (k > 5) return E.Pair(new R(k), new R(k + 1));
  if (k > 0) return E.Leaf(new R(k));
  return E.Empty;
}
function mko(k: i64): R | null { return k > 0 ? new R(k) : null; }
function* go(k: i64): Generator<i64> {
  for (const j of [k + 4, k]) {
    match (mke(j)) {
      case Pair(a, b) if a.v > 0 => { const rs = [a, b]; yield 2; b.last.set(3); yield rs[0]!.v + rs[1]!.v + rs[1]!.last.get(); },
      case Leaf(a) if a.v > 0 => { const rs = [a]; yield 1; a.last.set(4); yield rs[0]!.v + rs[0]!.last.get(); },
      case _ => {},
    };
  }
  match (mko(k)) {
    case Some(r) if r.v > 0 => { const rs = [r]; yield 0; r.last.set(6); yield rs[0]!.v + rs[0]!.last.get(); },
    case _ => {},
  };
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
}
// case: guarded_arm_in_method_generator
// expect: 0
// expect: 6
// expect: disposed r3 3
// expect: disposed r7 0
// expect: disposed r7 7
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
class H {
  base: i64;
  constructor(k: i64) { this.base = k; }
  *run(): Generator<i64> {
    match (mk(this.base)) {
      case { d, k } if k > 0 => { const rs = [d]; yield 0; d.last.set(this.base); yield rs[0]!.v + rs[0]!.last.get(); },
      case _ => {},
    };
  }
}
function main() {
  const h = new H(3);
  let gs = [h.run()];
  const a = gs[0]!.next();
  if (a.done === false) console.log(a.value);
  let g = gs.shift()!;
  gs.push(h.run());
  gs.push(h.run());
  for (const v of g) console.log(v);
  for (let k = 1; k < 3; k++) { const o = new H(7); let q = o.run(); for (let i = 0; i < k; i++) q.next(); let w = q; }
}
// case: guarded_arm_in_async_generator
// expect: 0
// expect: 2
// expect: 3
// expect: disposed r3 2
// expect: disposed r7 1
// expect: disposed r7 2
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
async function tick(): Promise<i64> { await sleep(1); return 1; }
async function* go(k: i64): AsyncGenerator<i64> {
  match (mk(k)) {
    case { d, k } if k > 0 => {
      const rs = [d];
      d.last.set(1);
      yield 0;
      const t = await tick();
      d.last.set(d.last.get() + t);
      yield rs[0]!.last.get();
      yield rs[0]!.v;
    },
    case _ => {},
  };
}
async function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = await gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
  for (let k = 1; k < 3; k++) { let g = go(7); for (let i = 0; i < k; i++) await g.next(); let h = g; }
}
// case: guarded_arm_name_kept_in_release
// mode: release
// expect: 0
// expect: 44
// expect: 47
// expect: disposed r3 0
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type N = { name: string; d: R; items: i64[] };
function mkn(k: i64): N { return { name: `name ${k}`.padEnd(40, "."), d: new R(k), items: [k, k + 1] }; }
function* go(k: i64): Generator<i64> {
  match (mkn(k)) {
    case { name, d, items } if items.length > 1 => {
      const hs = [name];
      const rs = [d];
      yield 0;
      yield (hs[0]!.length as i64) + rs[0]!.v + 1;
      yield (hs[0]!.length as i64) + rs[0]!.v + items[1]!;
    },
    case _ => {},
  };
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
}
// case: guarded_arm_subject_points_into_receiver
// expect: 0
// expect: 3
// expect: disposed r0 0
// expect: 57
// expect: disposed r0 0
// expect: disposed r0 0
// expect: disposed r53 0
// expect: disposed r3 4
// expect: disposed r7 0
// expect: disposed r57 0
// expect: disposed r7 4
// expect: disposed r57 0
// expect: disposed r0 0
// expect: disposed r0 0
// expect: disposed r0 0
// A subject may hold a reference into the generator's own variables, here its receiver. Kept
// outside the frame, where a copy of the arm's name finds it, it still has that reference moved
// with the frame.
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type V = { r: Ref<R>; own: R };
function view(r: Ref<R>, k: i64): V { return { r, own: new R(k + 50) }; }
class H {
  d: R;
  constructor(k: i64) { this.d = new R(k); }
  *run(this: Own<this>): Generator<i64> {
    match (view(this.d, this.d.v)) {
      case whole if whole.own.v > 50 => {
        const ws = [whole];
        yield 0;
        whole.r.last.set(4);
        yield ws[0]!.r.v;
        yield whole.own.v + this.d.last.get();
      },
      case _ => { yield -1; },
    };
  }
}
function go(k: i64): Generator<i64> { return new H(k).run(); }
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
  for (let k = 1; k < 3; k++) { let g = go(7); for (let i = 0; i < k; i++) g.next(); let h = g; }
}
// case: guarded_arm_subject_points_into_receiver_async
// expect: 0
// expect: 3
// expect: disposed r0 0
// expect: 57
// expect: disposed r0 0
// expect: disposed r0 0
// expect: disposed r53 0
// expect: disposed r3 4
// expect: disposed r7 0
// expect: disposed r57 0
// expect: disposed r7 4
// expect: disposed r57 0
// expect: disposed r0 0
// expect: disposed r0 0
// expect: disposed r0 0
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type V = { r: Ref<R>; own: R };
function view(r: Ref<R>, k: i64): V { return { r, own: new R(k + 50) }; }
class H {
  d: R;
  constructor(k: i64) { this.d = new R(k); }
  async *run(this: Own<this>): AsyncGenerator<i64> {
    match (view(this.d, this.d.v)) {
      case whole if whole.own.v > 50 => {
        const ws = [whole];
        await sleep(1);
        yield 0;
        whole.r.last.set(4);
        yield ws[0]!.r.v;
        await sleep(1);
        yield whole.own.v + this.d.last.get();
      },
      case _ => { yield -1; },
    };
  }
}
function go(k: i64): AsyncGenerator<i64> { return new H(k).run(); }
async function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = await gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
  for (let k = 1; k < 3; k++) { let g = go(7); for (let i = 0; i < k; i++) await g.next(); let h = g; }
}
// case: guarded_arm_subject_points_at_variable
// expect: 0
// expect: 9
// expect: 53
// expect: disposed r53 0
// expect: disposed r3 6
// expect: disposed r7 0
// expect: disposed r57 0
// expect: disposed r7 6
// expect: disposed r57 0
// The inner subject holds `d`, a reference to the variable `x`, which moves with the generator.
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(k: i64): Generator<i64> {
  const x = mk(k);
  match (x) {
    case { d, k } if k > 0 => {
      match ({ r: d, own: new R(k + 50) }) {
        case whole if whole.own.v > 50 => {
          const ws = [whole];
          yield 0;
          whole.r.last.set(6);
          yield ws[0]!.r.v + x.d.last.get();
          yield whole.own.v;
        },
        case _ => {},
      };
    },
    case _ => { yield -1; },
  };
}
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
  for (let k = 1; k < 3; k++) { let g = go(7); for (let i = 0; i < k; i++) g.next(); let h = g; }
}
// case: guarded_arm_subject_points_at_parameter
// expect: 0
// expect: 9
// expect: disposed r0 0
// expect: 63
// expect: disposed r0 0
// expect: disposed r0 0
// expect: disposed r63 0
// expect: disposed r3 6
// expect: disposed r7 0
// expect: disposed r57 0
// expect: disposed r7 6
// expect: disposed r57 0
// expect: disposed r0 0
// expect: disposed r0 0
// expect: disposed r0 0
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* run(k: i64, x: B): Generator<i64> {
  match (x) {
    case { d, k } if k > 0 => {
      match (k > 5 ? { r: d, own: new R(k + 50) } : { r: d, own: new R(k + 60) }) {
        case whole if whole.own.v > 50 => {
          const ws = [whole];
          yield 0;
          whole.r.last.set(6);
          yield ws[0]!.r.v + whole.r.last.get();
          yield whole.own.v;
        },
        case _ => {},
      };
    },
    case _ => { yield -1; },
  };
}
function go(k: i64): Generator<i64> { return run(k, mk(k)); }
function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
  for (let k = 1; k < 3; k++) { let g = go(7); for (let i = 0; i < k; i++) g.next(); let h = g; }
}
// case: guarded_arm_subject_points_at_variable_async
// expect: 0
// expect: 9
// expect: 53
// expect: disposed r53 0
// expect: disposed r3 6
// expect: disposed r7 0
// expect: disposed r57 0
// expect: disposed r7 6
// expect: disposed r57 0
class R {
  v: i64;
  tag: string;
  last: Cell<i64>;
  constructor(v: i64) { this.v = v; this.tag = `r${v}`; this.last = new Cell(0); }
  [Symbol.dispose](): void { console.log(`disposed ${this.tag} ${this.last.get()}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
async function* go(k: i64): AsyncGenerator<i64> {
  const x = mk(k);
  match (x) {
    case { d, k } if k > 0 => {
      match ({ r: d, own: new R(k + 50) }) {
        case whole if whole.own.v > 50 => {
          const ws = [whole];
          await sleep(1);
          yield 0;
          whole.r.last.set(6);
          yield ws[0]!.r.v + x.d.last.get();
          yield whole.own.v;
        },
        case _ => {},
      };
    },
    case _ => { yield -1; },
  };
}
async function main() {
  let gs = [go(3)];
  let n = 0;
  while (true) {
    const a = await gs[0]!.next();
    if (a.done === true) break;
    console.log(a.value);
    n++;
    let h = gs.shift()!;
    gs = [];
    for (let i = 0; i < n; i++) gs.push(go(0));
    gs.unshift(h);
  }
  for (let k = 1; k < 3; k++) { let g = go(7); for (let i = 0; i < k; i++) await g.next(); let h = g; }
}
// case: paused_match_settles_subject_temporaries_async
// expect: k3!
// A match kept across a pause settles the temporaries its subject's expression made before the
// first arm runs, whether its subject stays in the frame or not.
type B = { d: string; k: i64 };
function lookup(key: string, k: i64): B { return { d: key + "!", k }; }
async function go(k: i64): Promise<void> {
  match (lookup(`k${k}`, k)) {
    case { d } => { await sleep(1); console.log(d); },
  };
}
async function main() { await go(3); }
// case: paused_match_settles_subject_temporaries_generator
// expect: 0
// expect: 6
type B = { d: string; k: i64 };
function lookup(key: string, k: i64): B { return { d: key + "!", k }; }
function* go(k: i64): Generator<i64> {
  match (lookup(`k${k}`, k)) {
    case { d, k } => { yield 0; yield (d.length as i64) + k; },
  };
}
function main() { for (const v of go(3)) console.log(v); }
// case: paused_match_drops_subject_temporary
// expect: dropped t
// expect: 0
// expect: 5
// The instance made for the call is dropped once the subject is made, before the first pause.
class T { n: i64; constructor(n: i64) { this.n = n; } [Symbol.dispose](): void { console.log("dropped t"); } }
type B = { s: string; k: i64 };
function wrap(t: Ref<T>): B { return { s: "x".repeat(t.n as usize), k: t.n }; }
function* go(k: i64): Generator<i64> {
  match (wrap(new T(k))) {
    case { s, k } => { yield 0; yield (s.length as i64) + k - 1; },
  };
}
function main() { for (const v of go(3)) console.log(v); }
