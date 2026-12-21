// case: moved_generator_match_binding
// expect: 0
// expect: 1
// A pattern's copy lives in a buffer the generator's frame owns, which stays where it is when the
// generator moves.
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        yield 0;
        yield d.v;
      },
    };
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  for (const v of g) {
    console.log(v);
    break;
  }
}
// case: moved_generator_rest_binding
// expect: 0
// expect: 1
type N = { v: i64 };
function* go(us: Ref<{ d: N; k: i64 }[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { k, ...r } => {
        yield 0;
        yield r.d.v + k - 1;
      },
    };
}
function main() {
  const us = [{ d: { v: 1 }, k: 1 }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  const q = h.next();
  if (q.done === false) console.log(q.value);
}
// case: moved_generator_returned
// expect: 0
// expect: 1
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        yield 0;
        yield d.v;
      },
    };
}
function started(us: Ref<S[]>): Generator<i64> {
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  return g;
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = started(us);
  for (const v of g) {
    console.log(v);
    break;
  }
}
// case: moved_generator_loop_over_binding
// mode: release
// expect: 0
// expect: 3
// expect: 4
type N = { v: i64; xs: i64[] };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        yield 0;
        for (const y of d.xs) yield y;
      },
    };
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1, xs: [3, 4] } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  const q = h.next();
  if (q.done === false) console.log(q.value);
  let k = h;
  for (const v of k) console.log(v);
}
// case: generator_matches_binding
// expect: 0
// expect: 1
// `if (x matches P)` keeps its copy in such a buffer too, so it outlives the run that made it.
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    if (x matches { d }) {
      yield 0;
      let z = [1, 2, 3, 4, 5, 6, 7, 8, 9];
      z.push(1);
      yield d.v;
    }
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  for (const v of go(us)) console.log(v);
}
// case: moved_generator_matches_binding
// expect: 0
// expect: 1
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    if (x matches { d }) {
      yield 0;
      yield d.v;
    }
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  const q = h.next();
  if (q.done === false) console.log(q.value);
}
// case: moved_async_generator_matches_binding
// expect: 0
// expect: 1
// expect: 2
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
async function* go(us: Ref<S[]>): AsyncGenerator<i64> {
  for (const x of us)
    if (x matches { d }) {
      yield 0;
      await sleep(1);
      yield d.v;
    }
}
async function main(): Promise<void> {
  const us: S[] = [
    { a: 1, d: { v: 1 } },
    { b: "", c: 2, d: { v: 2 } },
  ];
  let g = go(us);
  const r = await g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  for await (const v of h) if (v > 0) console.log(v);
}
// case: moved_generator_binding_held_in_object
// expect: 0
// expect: 1
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        const t = { r: d };
        yield 0;
        yield t.r.v;
      },
    };
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  const q = h.next();
  if (q.done === false) console.log(q.value);
}
// case: moved_generator_binding_held_in_option
// expect: 0
// expect: 1
// A binding's reference copied anywhere still points at the copy once the generator has moved.
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        const r: Ref<N> | undefined = d;
        yield 0;
        if (r !== undefined) yield r.v;
      },
    };
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  const q = h.next();
  if (q.done === false) console.log(q.value);
}
// case: moved_generator_binding_held_in_array
// mode: release
// expect: 0
// expect: 3
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        const rs = [d];
        const held = [{ r: d, k: 1 }];
        const pair: [Ref<N>, i64] = [d, 1];
        yield 0;
        yield rs[0]!.v + held[0]!.r.v + pair[0].v;
      },
    };
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  const q = h.next();
  if (q.done === false) console.log(q.value);
}
// case: moved_generator_binding_given_to_delegate
// expect: 0
// expect: 1
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* inner(d: Ref<N>): Generator<i64> {
  yield 0;
  yield d.v;
}
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        yield* inner(d);
      },
    };
}
function started(us: Ref<S[]>): Generator<i64> {
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  return g;
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = started(us);
  for (const v of g) {
    console.log(v);
    break;
  }
}
// case: moved_generator_binding_given_to_looped_generator
// expect: 0
// expect: 1
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* inner(d: Ref<N>): Generator<i64> {
  yield 0;
  yield d.v;
}
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        for (const y of inner(d)) yield y;
      },
    };
}
function rest(g: Generator<i64>): void {
  let h = g;
  for (const v of h) console.log(v);
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  rest(g);
}
// case: moved_generator_alternatives_binding_held
// expect: 0
// expect: 1
// expect: 0
// expect: 2
type N = { v: i64 };
type S =
  { kind: "a"; d: N } | { kind: "b"; c: i64; d: N } | { kind: "c"; e: string };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { kind: "a", d } | { kind: "b", d } => {
        const rs = [d];
        yield 0;
        yield rs[0]!.v;
      },
      case _ => {},
    };
}
function main() {
  const us: S[] = [
    { kind: "a", d: { v: 1 } },
    { kind: "b", c: 1, d: { v: 2 } },
    { kind: "c", e: "" },
  ];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  for (const v of h) console.log(v);
}
// case: generators_resumed_from_an_array
// expect: 0
// expect: 0
// expect: 1
// expect: 2
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>, i: i64): Generator<i64> {
  let k = 0;
  for (const x of us) {
    if (k === i)
      match (x) {
        case { d } => {
          const r: Ref<N> | undefined = d;
          yield 0;
          if (r !== undefined) yield r.v;
        },
      };
    k++;
  }
}
function main() {
  const us: S[] = [
    { a: 1, d: { v: 1 } },
    { b: "x", c: 2, d: { v: 2 } },
  ];
  let g0 = go(us, 0);
  const r0 = g0.next();
  if (r0.done === false) console.log(r0.value);
  let g1 = go(us, 1);
  const r1 = g1.next();
  if (r1.done === false) console.log(r1.value);
  let gs = [g0];
  gs.push(g1);
  for (let i = 0; i < 20; i++) gs.push(go(us, 0));
  const a = gs[0]!.next();
  if (a.done === false) console.log(a.value);
  const b = gs[1]!.next();
  if (b.done === false) console.log(b.value);
}
// case: moved_async_generator_binding_held
// expect: 0
// expect: 1
// expect: 2
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
async function* go(us: Ref<S[]>): AsyncGenerator<i64> {
  for (const x of us)
    if (x matches { d }) {
      const r: Ref<N> | undefined = d;
      const rs = [d];
      yield 0;
      await sleep(1);
      if (r !== undefined) yield r.v + rs[0]!.v - d.v;
    }
}
async function main(): Promise<void> {
  const us: S[] = [
    { a: 1, d: { v: 1 } },
    { b: "", c: 2, d: { v: 2 } },
  ];
  let g = go(us);
  const r = await g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  for await (const v of h) if (v > 0) console.log(v);
}
// case: generator_closure_borrowing_binding_at_yield
// error: a reference into 'd' is still in use at this 'yield'
// A closure borrowing a variable points at the variable, which moves with the generator, even
// when the variable is a reference.
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        const f = () => d.v;
        yield 0;
        yield f();
      },
    };
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 1 } }];
  let g = go(us);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let h = g;
  const q = h.next();
  if (q.done === false) console.log(q.value);
}
// case: generator_closure_borrowing_reference_parameter_at_yield
// error: a reference into 'n' is still in use at this 'yield'
type N = { v: i64 };
function* go(n: Ref<N>): Generator<i64> {
  const f = () => n.v;
  yield 0;
  yield f();
}
function main() {
  const n: N = { v: 1 };
  for (const v of go(n)) console.log(v);
}
// case: generator_nested_function_value_over_reference_at_yield
// error: a reference into 'n' is still in use at this 'yield'
type N = { v: i64 };
function* go(n: Ref<N>): Generator<i64> {
  function f(): i64 {
    return n.v;
  }
  const k = f;
  yield 0;
  yield k();
}
function main() {
  const n: N = { v: 1 };
  for (const v of go(n)) console.log(v);
}

// case: pattern_copies_freed_when_a_task_finishes
// expect: 6
// expect: no
// expect: 1
// expect: 2
// A task that finishes is never dropped, so it frees the copies its names pointed at itself.
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
async function work(us: S[]): Promise<i64> {
  let t = 0;
  for (const x of us) match (x) { case { d } => { const rs = [d]; await sleep(1); t += rs[0]!.v; } };
  return t;
}
async function fail(us: S[]): Promise<i64> throws Error {
  for (const x of us) match (x) { case { d } => { const rs = [d]; await sleep(1); if (rs[0]!.v > 0) throw new Error("no"); } };
  return 0;
}
function mk(): S[] { return [{ a: 1, d: { v: 1 } }, { b: "", c: 2, d: { v: 2 } }]; }
async function main(): Promise<void> {
  const us = mk();
  const h = spawn(work(mk()));
  const g = spawn(work(mk()));
  console.log((await h) + (await g));
  try { await spawn(fail(mk())); } catch (e) { console.log(e.message); }
  for (const x of us) match (x) { case { d } => { const rs = [d]; await sleep(1); console.log(rs[0]!.v); } };
}
