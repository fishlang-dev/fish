// case: match_bindings_kept_from_loop_elements
// expect: a1,b2
// expect: a1,b2
// expect: a1
// A name bound from a loop's variable refers to the element, not to the variable or a copy.
type N = { s: string };
type U = { kind: "a"; d: N } | { kind: "b"; k: i64; d: N } | { kind: "c" };
function smash(i: i64): i64 {
  const t = [i, i + 1, i + 2, i + 3];
  return i === 0 ? t[1]! : smash(i - 1) + t[2]!;
}
function shown(rs: Ref<N>[]): string { smash(40); return rs.map((r) => r.s).join(","); }
function shapes(xs: Ref<{ d: N; k: i64 }[]>): Ref<N>[] {
  let out: Ref<N>[] = [];
  for (const x of xs) match (x) { case { d } => { out.push(d); } };
  return out;
}
function members(xs: Ref<(U | null)[]>): Ref<N>[] {
  let out: Ref<N>[] = [];
  for (const x of xs)
    if (x !== null)
      match (x) {
        case { kind: "a", d } | { kind: "b", d } => { out.push(d); },
        case _ => {}
      };
  return out;
}
function tested(xs: Ref<U[]>): Ref<N>[] {
  let out: Ref<N>[] = [];
  for (const x of xs) if (x matches { kind: "a", d }) out.push(d);
  return out;
}
function main() {
  const xs = [{ d: { s: "a1" }, k: 1 }, { d: { s: "b2" }, k: 2 }];
  console.log(shown(shapes(xs)));
  const us: (U | null)[] = [{ kind: "a", d: { s: "a1" } }, null, { kind: "b", k: 2, d: { s: "b2" } }];
  console.log(shown(members(us)));
  const vs: U[] = [{ kind: "a", d: { s: "a1" } }, { kind: "c" }];
  console.log(shown(tested(vs)));
}
// case: match_bindings_kept_from_references
// expect: x
// expect: x
// expect: x
// expect: x
type N = { s: string };
type F = { d: N; k: i64 };
type U = { kind: "a"; d: N } | { kind: "b"; k: i64; d: N } | { kind: "c" };
// Called where the function under test was, so its frames cover the one that left.
function smash(i: i64): i64 {
  const t = [i, i + 1, i + 2, i + 3];
  return i === 0 ? t[1]! : smash(i - 1) + t[2]!;
}
function shown(rs: Ref<N>[]): string { return rs.map((r) => r.s).join(","); }
function whole(u: Ref<F>): Ref<N>[] {
  let out: Ref<N>[] = [];
  match (u) { case { d } => { out.push(d); } };
  return out;
}
// Narrowed to one member, a reference already points at that member.
function one(u: Ref<F | null>): Ref<N>[] {
  let out: Ref<N>[] = [];
  if (u === null) return out;
  match (u) { case { d } => { out.push(d); } };
  return out;
}
// Narrowed to several, it still points at the whole union.
function several(u: Ref<U>): Ref<N>[] {
  let out: Ref<N>[] = [];
  if (u.kind === "c") return out;
  match (u) { case { kind: "a", d } => { out.push(d); }, case { kind: "b", d } => { out.push(d); } };
  return out;
}
function field(o: Ref<{ u: U | null }>): Ref<N>[] {
  let out: Ref<N>[] = [];
  if (o.u === null) return out;
  match (o.u) { case { kind: "b", d } => { out.push(d); }, case _ => {} };
  return out;
}
function main() {
  const f: F = { d: { s: "x" }, k: 1 };
  const a = whole(f);
  smash(40);
  console.log(shown(a));
  const g: F | null = { d: { s: "x" }, k: 1 };
  const b = one(g);
  smash(40);
  console.log(shown(b));
  const u: U = { kind: "b", k: 1, d: { s: "x" } };
  const c = several(u);
  smash(40);
  console.log(shown(c));
  const o: { u: U | null } = { u: { kind: "b", k: 1, d: { s: "x" } } };
  const d = field(o);
  smash(40);
  console.log(shown(d));
}
// case: match_on_an_unwrapped_element_reads_it_once
// expect: at
// expect: at
// expect: 1,2
type F = { d: { v: i64 }; k: i64 };
function at(i: usize): usize { console.log("at"); return i; }
function smash(i: i64): i64 {
  const t = [i, i + 1, i + 2, i + 3];
  return i === 0 ? t[1]! : smash(i - 1) + t[2]!;
}
function go(xs: Ref<(F | null)[]>): Ref<{ v: i64 }>[] {
  let out: Ref<{ v: i64 }>[] = [];
  for (let i: usize = 0; i < xs.length; i++)
    match (xs[at(i)]!) { case { d } => { out.push(d); } };
  return out;
}
function main() {
  const xs: (F | null)[] = [{ d: { v: 1 }, k: 1 }, { d: { v: 2 }, k: 1 }];
  const rs = go(xs);
  smash(40);
  console.log(rs.map((r) => `${r.v}`).join(","));
}
// case: match_copy_kept_across_runs
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
type U = { kind: "a"; n: i64 } | { kind: "b"; s: string };
function go(xs: Ref<(U | null)[]>): Ref<U>[] {
  let out: Ref<U>[] = [];
  for (const x of xs) match (x) { case Some(u) => { out.push(u); }, case None => {} };
  return out;
}
function main() { console.log(go([{ kind: "a", n: 1 }, null]).length); }
// case: match_copy_returned
// error: can't return a reference to a temporary or a copy
type A = { d: { v: i64 }; x: i64 };
type B = { a: string; d: { v: i64 } | null };
function go(u: Ref<A | B>): Ref<{ v: i64 } | null>[] {
  let out: Ref<{ v: i64 } | null>[] = [];
  match (u) { case { d } => { out.push(d); } };
  return out;
}
function main() { const u: A | B = { d: { v: 1 }, x: 1 }; console.log(go(u).length); }
// case: match_copy_lends_what_its_arrays_hold
// expect: 7,8
// expect: 3
// The elements live in the array's buffer, which the copy only points to.
type U = { kind: "a"; n: i64; xs: { v: i64 }[] } | { kind: "b"; s: string };
function go(us: Ref<(U | null)[]>): Ref<{ v: i64 }>[] {
  let out: Ref<{ v: i64 }>[] = [];
  for (const u of us)
    match (u) {
      case Some(x) => {
        if (x.kind === "a") {
          out.push(x.xs[0]!);
          for (const y of x.xs) if (y.v > 7) out.push(y);
        }
      },
      case None => {}
    };
  return out;
}
function total(us: Ref<(U | null)[]>): i64 {
  let t: i64 = 0;
  for (const u of us) if (u matches Some(x)) t += x.kind === "a" ? x.n : 0;
  return t;
}
function main() {
  const us: (U | null)[] = [{ kind: "a", n: 1, xs: [{ v: 7 }, { v: 8 }] }, null, { kind: "a", n: 2, xs: [{ v: 1 }] }];
  console.log(go(us).filter((r) => r.v > 1).map((r) => `${r.v}`).join(","));
  console.log(total(us));
}
// case: match_copy_of_an_enum_member_kept
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
type N = { v: i64 };
enum E { D(N, i64), S }
function go(us: Ref<(E | null)[]>): Ref<N>[] {
  let out: Ref<N>[] = [];
  for (const u of us) if (u !== null) match (u) { case D(d, _) => { out.push(d); }, case S => {} };
  return out;
}
function main() { const us: (E | null)[] = [E.D({ v: 1 }, 0), E.S]; console.log(go(us).length); }
// case: match_copy_through_an_optional_chain_kept
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
type N = { v: i64 };
type F = { d: N; k: i64 };
function go(us: Ref<{ i: { u: F } | null }[]>): Ref<N>[] {
  let out: Ref<N>[] = [];
  for (const u of us) match (u.i?.u) { case Some({ d }) => { out.push(d); }, case None => {} };
  return out;
}
function main() { const us: { i: { u: F } | null }[] = [{ i: null }]; console.log(go(us).length); }
// case: match_copy_under_an_as_kept
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
type N = { v: i64 };
type A = { kind: "a"; d: N };
type B = { kind: "b"; k: i64; d: N };
function go(us: Ref<(A | B | { kind: "c" })[]>): Ref<N>[] {
  let out: Ref<N>[] = [];
  for (let i: usize = 0; i < us.length; i++)
    match (us[i]! as A | B) { case { kind: "a", d } => { out.push(d); }, case { kind: "b", d } => { out.push(d); } };
  return out;
}
function main() { const us: (A | B | { kind: "c" })[] = [{ kind: "a", d: { v: 1 } }]; console.log(go(us).length); }
// case: match_copy_kept_through_an_array_of_references
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N | null };
function go(us: Ref<S[]>): Ref<N | null>[] {
  let out: Ref<N | null>[] = [];
  for (const u of us) match (u) { case { d } => { const t: Ref<N | null>[] = [d]; out.push(t[0]!); } };
  return out;
}
function main() { const us: S[] = [{ a: 1, d: { v: 1 } }]; console.log(go(us).length); }
// case: match_copy_used_after_a_pause
// mode: release
// expect: 1
// expect: 2
// expect: 1
// expect: 2
// expect: 1
// expect: 2
// Each is in the function's frame, whichever form bound it.
type N = { v: i64; s: string };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
type U = { kind: "a"; d: N } | { kind: "b"; k: i64; d: N };
async function tested(us: Ref<S[]>): Promise<void> {
  for (const x of us) if (x matches { d }) { await sleep(1); console.log(d.v); }
}
async function renamed(us: Ref<(U | null)[]>): Promise<void> {
  for (const x of us) match (x) { case Some(w) => { const d: Ref<N> = w.d; await sleep(1); console.log(d.v); }, case None => {} };
}
function* yielded(us: Ref<(U | null)[]>): Generator<i64> {
  for (const x of us) if (x matches Some(w)) { yield 0; yield w.d.v; }
}
async function main(): Promise<void> {
  const ss: S[] = [{ a: 1, d: { v: 1, s: "" } }, { b: "x", c: 1, d: { v: 2, s: "" } }];
  await tested(ss);
  const us: (U | null)[] = [{ kind: "a", d: { v: 1, s: "" } }, null, { kind: "b", k: 5, d: { v: 2, s: "" } }];
  await renamed(us);
  for (const v of yielded(us)) if (v > 0) console.log(v);
}
// case: match_on_a_narrowed_variable_kept
// expect: 1
// expect: 7
type N = { v: i64 };
type U = { kind: "a"; d: N } | { kind: "b"; k: i64; d: N };
async function main(): Promise<void> {
  const u: U | null = { kind: "a", d: { v: 1 } };
  let o: Ref<N>[] = [];
  if (u !== null) match (u) { case { kind: "a", d } => { o.push(d); }, case _ => {} };
  await sleep(1);
  console.log(o[0]!.v);
  const s: { a: i64; p: N[] } | { b: string; c: i64; p: N[] } = { b: "", c: 1, p: [{ v: 7 }] };
  let q: Ref<N>[] = [];
  match (s) { case { p } => { match (p) { case [x] => { q.push(x); }, case _ => {} }; } };
  console.log(q[0]!.v);
}
// case: match_binding_kept_past_a_temporary_loop
// error: 'out' would keep borrowing this temporary
// The name refers into the array the call made, which is gone once the loop ends.
type N = { v: i64 };
type F = { d: N; k: i64 };
function made(): F[] { return [{ d: { v: 7 }, k: 1 }]; }
function main() {
  let out: Ref<N>[] = [];
  for (const u of made()) match (u) { case { d } => { out.push(d); } };
  console.log(out[0]!.v);
}
// case: match_binding_kept_past_a_temporary_loop_of_references
// error: 'out' would keep borrowing this temporary
type N = { v: i64 };
type G = { d: N; r: Ref<N> };
function main() {
  const ps: N[] = [{ v: 1 }, { v: 2 }];
  let out: Ref<N>[] = [];
  for (const u of ps.map((x): G => ({ d: { v: x.v + 6 }, r: x })))
    if (u matches { d }) out.push(d);
  console.log(out[0]!.v);
}
// case: match_on_a_reference_field_checked_to_some_members
// expect: 1s1,2s2,
// expect: 2s2,3s3,
// A field holding a reference to a union, checked to hold some of its members, is matched
// where the reference points.
type N = { v: i64; s: string };
type G = { kind: "g"; d: N; z: i64 };
type H = { kind: "h"; d: N; y: string };
type B = { r: Ref<G | H | undefined>; z: i64 };
function n(v: i64): N {
  return { v, s: `s${v}` };
}
function shown(rs: Ref<Ref<N>[]>): string {
  let s = "";
  for (const r of rs) s += `${r.v}${r.s},`;
  return s;
}
function tested(bs: Ref<B[]>): Ref<N>[] {
  let o: Ref<N>[] = [];
  for (const b of bs) if (b.r !== undefined) { if (b.r matches { kind: "h", d }) o.push(d); }
  return o;
}
function main(): void {
  const f: G | H | undefined = { kind: "g", d: n(1), z: 0 };
  const g: G | H | undefined = { kind: "h", d: n(2), y: "" };
  const h: G | H | undefined = { kind: "h", d: n(3), y: "" };
  const bs: B[] = [{ r: f, z: 0 }, { r: g, z: 0 }, { r: h, z: 0 }];
  let o: Ref<N>[] = [];
  for (const b of bs)
    if (b.r !== undefined && b.z === 0)
      match (b.r) {
        case { kind: "g", d } => { if (d.v < 3) o.push(d); },
        case { kind: "h", d } => { if (d.v < 3) o.push(d); },
      };
  console.log(shown(o));
  console.log(shown(tested(bs)));
}

// case: match_subject_places_shared_part_across_an_await
// A subject read out of the copy an Rc's field gives outlives an arm's pause.
type Inner = { o: string[] | null; n: i64; pair: [string, i64] };
class Holder {
  r: Rc<{ i: Inner }>;
  constructor(r: Rc<{ i: Inner }>) {
    this.r = r;
  }
  get all(): { i: Inner } {
    return { i: this.r.i };
  }
}
function made(): Rc<{ i: Inner }> {
  const i: Inner = { o: ["a", "b"], n: 3, pair: ["p", 2] };
  return new Rc({ i });
}
async function whole(r: Rc<{ i: Inner }>): Promise<void> {
  match (r.i.o) {
    case null => {},
    case Some(o) => {
      await yieldNow();
      r.update((v) => {
        v.i = { o: null, n: 0, pair: ["q", 0] };
      });
      await yieldNow();
      console.log(o);
    },
  };
}
async function parts(r: Rc<{ i: Inner }>): Promise<i64> {
  for (let k = 0; k < 3; k++) {
    match (r.i.pair) {
      case [s, n] if n > 5 => console.log("big", s),
      case [s, n] => {
        await yieldNow();
        console.log(k, s, n);
      },
    };
  }
  const twice = match (r.i.n) {
    case 0 => 0,
    case n => {
      await yieldNow();
      return n * 2;
    },
  };
  return twice;
}
async function getter(h: Ref<Holder>): Promise<void> {
  match (h.all.i.o) {
    case null => {},
    case Some(o) => {
      await yieldNow();
      if (o.length === 2) return;
      console.log("not reached");
    },
  };
  console.log("after the arm");
}
async function main(): Promise<void> {
  await whole(made());
  console.log(await parts(made()));
  const h = new Holder(made());
  await getter(h);
  console.log("done");
}
// expect: [ 'a', 'b' ]
// expect: 0 p 2
// expect: 1 p 2
// expect: 2 p 2
// expect: 6
// expect: after the arm
// expect: done

// case: match_subject_places_shared_part_across_a_yield
// A generator keeps the subject while it moves, and frees it when it is left inside the arm.
type Inner = { o: string[] | null };
function* each(r: Rc<{ i: Inner }>): Generator<i64> {
  match (r.i.o) {
    case null => {},
    case Some(o) => {
      yield 1;
      console.log(o);
      yield 2;
    },
  };
}
function main(): void {
  const i: Inner = { o: ["a", "b"] };
  const r = new Rc({ i });
  let gens = [each(r.clone())];
  gens[0]!.next();
  for (let k = 0; k < 4; k++) gens.push(each(r.clone()));
  const first = gens.shift()!;
  for (const n of first) console.log(n);
  for (const n of each(r)) {
    console.log("left at", n);
    break;
  }
}
// expect: [ 'a', 'b' ]
// expect: 2
// expect: left at 1

// case: match_subject_places_if_matches_shared_part
// The names an `if` binds into such a subject hold while the consequent runs, paused or not.
type U = { k: "a"; v: string[] } | { k: "b" };
function now(r: Rc<{ i: { u: U } }>): void {
  if (r.i.u matches { k: "a", v }) {
    r.update((o) => {
      o.i = { u: { k: "b" } };
    });
    const other = ["different", "entirely"];
    console.log(v, other.length);
  }
}
async function later(r: Rc<{ i: { u: U } }>): Promise<void> {
  if (r.i.u matches { k: "a", v }) {
    await yieldNow();
    r.update((o) => {
      o.i = { u: { k: "b" } };
    });
    console.log(v);
  }
  if (r.i.u matches { k: "a", v }) {
    console.log("not reached", v);
  } else {
    await yieldNow();
    console.log("else");
  }
}
function made(): Rc<{ i: { u: U } }> {
  const u: U = { k: "a", v: ["one", "two"] };
  return new Rc({ i: { u } });
}
async function main(): Promise<void> {
  now(made());
  await later(made());
}
// expect: [ 'one', 'two' ] 2
// expect: [ 'one', 'two' ]
// expect: else

// case: match_subject_places_if_part_kept_outside
// error: matched value doesn't live long enough: 'zs' still borrows it after the 'if' ends
type U = { k: "a"; v: string[] } | { k: "b" };
function main(): void {
  const u: U = { k: "a", v: ["b".repeat(30)] };
  const r = new Rc({ i: { u } });
  let zs: Ref<string>[] = [];
  if (r.i.u matches { k: "a", v }) {
    zs.push(v[0]);
  }
  console.log(zs[0]);
}

// case: match_subject_places_if_part_kept_whole_outside
// error: matched value doesn't live long enough: 'zs' still borrows it after the 'if' ends
type U = { k: "a"; v: string[] } | { k: "b" };
function main(): void {
  const u: U = { k: "a", v: ["b".repeat(30)] };
  const r = new Rc({ i: { u } });
  let zs: Ref<string[]>[] = [];
  if (r.i.u matches { k: "b" }) {
    console.log("b");
  } else if (r.i.u matches { k: "a", v }) {
    zs.push(v);
  }
  console.log(zs[0]);
}

// case: match_subject_places_if_part_kept_past_a_break
// error: matched value doesn't live long enough: 'zs' still borrows it after the 'if' ends
type U = { k: "a"; v: string[] } | { k: "b" };
function main(): void {
  const u: U = { k: "a", v: ["b".repeat(30)] };
  const r = new Rc({ i: { u } });
  let zs: Ref<string[]>[] = [];
  while (true) {
    if (r.i.u matches { k: "a", v }) {
      zs.push(v);
      break;
    }
  }
  console.log(zs[0]);
}

// case: match_subject_places_if_part_used_inside
// expect: 2 1
// expect: b
// What a name borrows may be kept until the `if` ends, or copied.
type U = { k: "a"; v: string[] } | { k: "b" };
const plain: { u: U } = { u: { k: "a", v: ["b"] } };
function main(): void {
  const u: U = { k: "a", v: ["b", "c"] };
  const r = new Rc({ i: { u } });
  let kept: string[] = [];
  if (r.i.u matches { k: "a", v }) {
    let zs: Ref<string>[] = [];
    zs.push(v[0]);
    zs.push(v[1]);
    kept = v.slice(1);
    console.log(zs.length, kept.length);
  }
  let from: Ref<string[]>[] = [];
  if (plain.u matches { k: "a", v }) {
    from.push(v);
  }
  console.log(from[0]![0]);
}

// case: match_subject_places_part_left_from_a_loop
// expect: 0 a
// expect: caught a
// expect: 2 a
// expect: a
// A name goes with its arm or branch each time round, however that is left.
type U = { k: "a"; v: string[] } | { k: "b" };
function may(v: Ref<string[]>, n: i64): void throws Error {
  if (n === 1) throw new Error(v[0]);
  console.log(n, v[0]);
}
function main(): void {
  const u: U = { k: "a", v: ["a"] };
  const r = new Rc({ i: { u, x: ["a"] } });
  for (let n = 0; n < 3; n++) {
    try {
      match (r.i.x) {
        case v => {
          if (n !== 1) may(v, n);
        },
      };
      if (r.i.u matches { k: "a", v }) {
        for (const s of v) if (s === "a" && n === 1) may(v, n);
      }
    } catch (e) {
      console.log("caught", e.message);
    }
  }
  while (true) {
    if (r.i.u matches { k: "a", v }) {
      for (const s of v) console.log(s);
      const c = v[0];
      if (c === "a") break;
    }
  }
}

// case: match_subject_places_if_part_read_by_a_finally
// error: matched value doesn't live long enough: 'zs' still borrows it after the 'if' ends
type U = { k: "a"; v: string[] } | { k: "b" };
function main(): void {
  const u: U = { k: "a", v: ["a"] };
  const r = new Rc({ i: { u } });
  let zs: Ref<string>[] = [];
  try {
    if (r.i.u matches { k: "a", v }) {
      zs.push(v[0]);
      return;
    }
  } finally {
    console.log(zs);
  }
}

// case: match_subject_places_if_part_left_by_a_return
// expect: done
// expect: 0
// A return leaves with the names, so only what a `finally` reads counts.
type U = { k: "a"; v: string[] } | { k: "b" };
function keep(r: Rc<{ i: { u: U } }>, early: boolean): void {
  let zs: Ref<string>[] = [];
  try {
    if (r.i.u matches { k: "a", v }) {
      zs.push(v[0]);
      if (early) return;
      zs = [];
    }
  } finally {
    console.log("done");
  }
}
function main(): void {
  const u: U = { k: "a", v: ["a"] };
  keep(new Rc({ i: { u } }), true);
  let zs: Ref<string>[] = [];
  const other: U = { k: "b" };
  const r = new Rc({ i: { u: other } });
  if (r.i.u matches { k: "a", v }) {
    zs.push(v[0]);
    return;
  }
  console.log(zs.length);
}

// case: match_subject_places_name_read_after_a_throw
// error: 'v[...]' doesn't live long enough: 'zs' still borrows it after its block ends
function some(): string[] {
  return ["a"];
}
function main(): void {
  let zs: Ref<string>[] = [];
  try {
    match (some()) {
      case v => {
        zs.push(v[0]);
        throw new Error("left");
      },
    };
  } catch (_) {
    console.log(zs);
  }
}
// case: tested_name_kept_past_a_break
// error: 's' doesn't live long enough: 'kept' still borrows it after its block ends
type Item = { kind: "named"; name: string } | { kind: "none" };

function item(): Item {
  return { kind: "named", name: "value".repeat(9) };
}

function main(): void {
  let kept: Ref<string>[] = [];
  const held = item();
  while (true) {
    if (held matches { kind: "named", name: s }) {
      kept.push(s);
      break;
    }
  }
  console.log(kept);
}
// case: tested_name_kept_past_a_continue
// error: 's' doesn't live long enough: 'kept' still borrows it after its block ends
type Item = { kind: "named"; name: string } | { kind: "none" };

function item(): Item {
  return { kind: "named", name: "value".repeat(9) };
}

function main(): void {
  let kept: Ref<string>[] = [];
  const held = item();
  for (let i = 0; i < 2; i++) {
    if (held matches { kind: "named", name: s }) {
      kept.push(s);
      continue;
    }
    console.log(i);
  }
  console.log(kept);
}
// case: tested_name_kept_past_a_cancelled_finally_that_breaks
// error: 's' doesn't live long enough: 'kept' still borrows it after its block ends
type Item = { kind: "named"; name: string } | { kind: "none" };

function item(): Item {
  return { kind: "named", name: "value".repeat(9) };
}

async function work(): Promise<void> {
  let kept: Ref<string>[] = [];
  const held = item();
  while (true) {
    if (held matches { kind: "named", name: s }) {
      try {
        kept.push(s);
        await sleep(100);
        kept = [];
      } finally {
        break;
      }
    }
  }
  console.log(kept);
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: nullable_recursive_field_matched
// A shared field is bound where it lives, in the block or beside it.
// expect: b1 other other
// expect: c1 none
// expect: d1 e1 other other
type P = { v: string };
type Q = { v: string; w: string; next: U | null };
type R = { v: string; w: string; next: U | null; n: i64 };
type U = P | Q | R;
type S = { w: string; s: i64 };
function field(h: Ref<{ u: U | null }>): string {
  return match (h.u) {
    case { w } => w,
    case _ => "other",
  };
}
function tested(h: Ref<{ u: U | null }>): string {
  if (h.u matches { w }) {
    return w;
  }
  return "none";
}
function beside(h: Ref<{ u: U | S | null }>): string {
  return match (h.u) {
    case { w } => w,
    case _ => "other",
  };
}
function main(): void {
  console.log(
    field({ u: { v: "a", w: "b" + 1, next: null } }),
    field({ u: { v: "a" } }),
    field({ u: null }),
  );
  console.log(
    tested({ u: { v: "a", w: "c" + 1, next: null, n: 1 } }),
    tested({ u: null }),
  );
  console.log(
    beside({ u: { v: "a", w: "d" + 1, next: null } }),
    beside({ u: { w: "e" + 1, s: 2 } }),
    beside({ u: { v: "a" } }),
    beside({ u: null }),
  );
}
