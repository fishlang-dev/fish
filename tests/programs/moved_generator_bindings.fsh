// case: moved_generator_match_binding
// expect: 0
// expect: 1
// A pattern's copy lives in the generator's frame, and the binding follows the frame when it moves.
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
// `if (x matches P)` keeps its copy in the frame too, so it outlives the run that made it.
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
