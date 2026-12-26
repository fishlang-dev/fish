// case: generator_fixed_array_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: 7
// expect: c
// expect: done
// A fixed array lies in the generator's frame, so the loop's reference to it, and the loop
// variable's into it, move with the generator.
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 3> = [
    { v: k, name: "a" },
    { v: k + 1, name: "b" },
    { v: k + 2, name: "c" },
  ];
  for (const x of arr) {
    yield x.v;
    console.log(x.name);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
  step(h);
}
// case: generator_fixed_array_element_moved
// expect: 0
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 3> = [
    { v: k, name: "a" },
    { v: k + 1, name: "b" },
    { v: k + 2, name: "c" },
  ];
  const r: Ref<N> = arr[1];
  yield 0;
  yield r.v;
  console.log(r.name);
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
}
// case: generator_nested_fixed_arrays_moved
// expect: 5
// expect: 6
// expect: 7
// expect: 8
// expect: done
function* go(k: i64): Generator<i64> {
  const grid: FixedArray<FixedArray<i64, 2>, 2> = [
    [k, k + 1],
    [k + 2, k + 3],
  ];
  for (const row of grid) for (const c of row) yield c;
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
  step(h);
  step(h);
}
// case: generator_fixed_array_delegated_moved
// expect: 5
// expect: 6
// expect: 7
// expect: done
function* go(k: i64): Generator<i64> {
  const xs: FixedArray<i64, 3> = [k, k + 1, k + 2];
  yield* xs;
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
  step(h);
}
// case: async_generator_fixed_array_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: 7
// expect: c
// expect: done
type N = { v: i64; name: string };
async function* ag(k: i64): AsyncGenerator<i64> {
  const arr: FixedArray<N, 3> = [
    { v: k, name: "a" },
    { v: k + 1, name: "b" },
    { v: k + 2, name: "c" },
  ];
  for (const x of arr) {
    await sleep(1);
    yield x.v;
    console.log(x.name);
  }
}
async function step<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<void> {
  const a = await g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
async function main(): Promise<void> {
  let g = ag(5);
  await step(g);
  let gs = [g];
  for (let i = 0; i < 40; i++) gs.push(ag(5));
  await step(gs[0]!);
  await step(gs[0]!);
  await step(gs[0]!);
}
// case: generator_fixed_array_element_in_union
// expect: 0
// expect: 6
// expect: done
// A reference inside a union is moved along with the frame, as a reference variable is.
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> = [
    { v: k, name: "a" },
    { v: k + 1, name: "b" },
  ];
  const r: Ref<N> | undefined = k > 0 ? arr[1] : undefined;
  yield 0;
  if (r !== undefined) yield r.v;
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
// case: generator_fixed_array_element_to_generator
// error: a reference into 'arr[...]' is still in use at this 'yield'
type N = { v: i64; name: string };
function* inner(d: Ref<N>): Generator<i64> {
  yield d.v;
  yield d.v + 100;
}
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> = [
    { v: k, name: "a" },
    { v: k + 1, name: "b" },
  ];
  for (const y of inner(arr[1])) yield y;
}
function main() {
  for (const v of go(5)) console.log(v);
}
// case: generator_delegate_borrows_variable
// error: the generator this 'yield*' runs holds a reference into 'n' while it yields; a generator's variables move with it between 'next()' calls, so move 'n' into that generator, or give it a copy
type N = { v: i64 };
function* inner(d: Ref<N>): Generator<i64> {
  yield 0;
  yield d.v;
}
function* go(): Generator<i64> {
  const n: N = { v: 1 };
  yield* inner(n);
}
function main() {
  for (const v of go()) console.log(v);
}
// case: generator_delegate_closure_borrows_parameter
// error: a closure given to the generator this 'yield*' runs captures 'n', which moves with this generator between 'next()' calls; pass 'n' to that generator as an argument instead of capturing it
// The closure points at the parameter, which lies in the frame, whatever the parameter points to.
type N = { v: i64 };
function* inner(f: () => i64): Generator<i64> {
  yield 0;
  yield f();
}
function* go(n: Ref<N>): Generator<i64> {
  yield* inner(() => n.v);
}
function main() {
  const n: N = { v: 1 };
  for (const v of go(n)) console.log(v);
}
// case: generator_delegate_closure_borrows_binding
// error: a closure given to the generator this 'yield*' runs captures 'd'
type N = { v: i64 };
type S = { a: i64; d: N } | { b: string; c: i64; d: N };
function* inner(f: () => i64): Generator<i64> {
  yield f();
  yield f() + 1;
}
function* go(us: Ref<S[]>): Generator<i64> {
  for (const x of us)
    match (x) {
      case { d } => {
        yield* inner(() => d.v);
      },
    };
}
function main() {
  const us: S[] = [{ a: 1, d: { v: 7 } }];
  for (const v of go(us)) console.log(v);
}
// case: generator_delegate_fixed_array_element
// error: the generator this 'yield*' runs holds a reference into 'arr[...]' while it yields
type N = { v: i64; name: string };
function* inner(d: Ref<N>): Generator<i64> {
  yield d.v;
  yield d.v + 100;
}
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> = [
    { v: k, name: "a" },
    { v: k + 1, name: "b" },
  ];
  yield* inner(arr[1]);
}
function main() {
  for (const v of go(5)) console.log(v);
}
// case: async_generator_delegate_borrows_variable
// error: the generator this 'yield*' runs holds a reference into 'n' while it yields
type N = { v: i64 };
function* inner(d: Ref<N>): Generator<i64> {
  yield d.v;
  yield d.v + 100;
}
async function* ag(k: i64): AsyncGenerator<i64> {
  const n: N = { v: k };
  await sleep(1);
  yield* inner(n);
}
async function main(): Promise<void> {
  for await (const v of ag(5)) console.log(v);
}
// case: generator_fixed_array_in_union_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: 0
// expect: 6
// expect: b
// expect: done
// A fixed array a union holds lies in the frame as any other does.
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> | undefined =
    k > 0
      ? [
          { v: k, name: "a" },
          { v: k + 1, name: "b" },
        ]
      : undefined;
  if (arr === undefined) return;
  for (const x of arr) {
    yield x.v;
    console.log(x.name);
  }
  const r: Ref<N> = arr[1];
  yield 0;
  yield r.v;
  console.log(r.name);
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
  step(h);
  step(h);
}
// case: generator_fixed_array_in_variant_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
type U = { kind: "a"; arr: FixedArray<N, 2> } | { kind: "b"; z: i64 };
function* go(k: i64): Generator<i64> {
  const u: U =
    k > 0
      ? {
          kind: "a",
          arr: [
            { v: k, name: "a" },
            { v: k + 1, name: "b" },
          ],
        }
      : { kind: "b", z: 1 };
  if (u.kind !== "a") return;
  for (const x of u.arr) {
    yield x.v;
    console.log(x.name);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
}
// case: generator_fixed_array_in_nullable_object_moved
// expect: 0
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
type Row = { cells: FixedArray<N, 2> } | null;
function* go(k: i64): Generator<i64> {
  const row: Row =
    k > 0
      ? {
          cells: [
            { v: k, name: "a" },
            { v: k + 1, name: "b" },
          ],
        }
      : null;
  if (row === null) return;
  const r: Ref<N> = row.cells[1];
  yield 0;
  yield r.v;
  console.log(r.name);
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
}
// case: generator_fixed_array_in_union_element_in_union
// expect: 0
// expect: 6
// expect: done
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> | undefined =
    k > 0
      ? [
          { v: k, name: "a" },
          { v: k + 1, name: "b" },
        ]
      : undefined;
  if (arr === undefined) return;
  const u: Ref<N> | undefined = arr[1];
  yield 0;
  if (u !== undefined) yield u.v;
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
// case: generator_fixed_array_in_variant_element_in_array
// expect: 0
// expect: 6
// expect: done
// An array's elements are on the heap, and a reference one holds into the frame moves with it.
type N = { v: i64; name: string };
type U = { kind: "a"; arr: FixedArray<N, 2> } | { kind: "b"; z: i64 };
function* go(k: i64): Generator<i64> {
  const u: U =
    k > 0
      ? {
          kind: "a",
          arr: [
            { v: k, name: "a" },
            { v: k + 1, name: "b" },
          ],
        }
      : { kind: "b", z: 1 };
  if (u.kind !== "a") return;
  const rs: Ref<N>[] = [u.arr[1]];
  yield 0;
  yield rs[0]!.v;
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
// case: generator_delegate_fixed_array_in_union_element
// error: the generator this 'yield*' runs holds a reference into 'arr[...]' while it yields
type N = { v: i64; name: string };
function* inner(d: Ref<N>): Generator<i64> {
  yield d.v;
  yield d.v + 100;
}
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> | undefined =
    k > 0
      ? [
          { v: k, name: "a" },
          { v: k + 1, name: "b" },
        ]
      : undefined;
  if (arr !== undefined) yield* inner(arr[1]);
}
function main() {
  for (const v of go(5)) console.log(v);
}
// case: generator_delegate_fixed_array_in_union_loop_variable
// error: the generator this 'yield*' runs holds a reference into 'arr[...]' while it yields
type N = { v: i64; name: string };
function* inner(d: Ref<N>): Generator<i64> {
  yield d.v;
  yield d.v + 100;
}
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> | undefined =
    k > 0
      ? [
          { v: k, name: "a" },
          { v: k + 1, name: "b" },
        ]
      : undefined;
  if (arr !== undefined) for (const x of arr) yield* inner(x);
}
function main() {
  for (const v of go(5)) console.log(v);
}
// case: generator_fixed_array_in_nullable_object_loop_variable_in_union
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
type Row = { cells: FixedArray<N, 2> } | null;
function* go(k: i64): Generator<i64> {
  const row: Row =
    k > 0
      ? {
          cells: [
            { v: k, name: "a" },
            { v: k + 1, name: "b" },
          ],
        }
      : null;
  if (row === null) return;
  for (const c of row.cells) {
    const keep: Ref<N> | undefined = c;
    yield c.v;
    if (keep !== undefined) console.log(keep.name);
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
// case: generator_delegate_closure_captures_number
// error: a closure given to the generator this 'yield*' runs captures 'k', which moves with this generator between 'next()' calls; pass 'k' to that generator as an argument instead of capturing it
function* pick(xs: i64[], f: (x: i64) => boolean): Generator<i64> {
  for (const x of xs) if (f(x)) yield x;
}
function* go(k: i64): Generator<i64> {
  yield* pick([1, 9, 3, 8], (x) => x > k);
}
function main() {
  for (const v of go(5)) console.log(v);
}
// case: generator_map_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
// A Map's entries live on the heap, so its loop's variable points nowhere into the frame.
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  let m = new Map<string, N>();
  m.set("p", { v: k, name: "a" });
  m.set("q", { v: k + 1, name: "b" });
  for (const [key, n] of m) {
    yield n.v;
    console.log(n.name);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
}
// case: generator_map_entry_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  let m = new Map<i64, N[]>();
  m.set(1, [{ v: k, name: "a" }]);
  m.set(2, [{ v: k + 1, name: "b" }]);
  for (const e of m) {
    yield e[1][0]!.v;
    console.log(e[1][0]!.name);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
}
// case: generator_map_key_only_loop_moved
// expect: 1
// expect: p
// expect: 2
// expect: qq
// expect: done
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  let m = new Map<string, N>();
  m.set("p", { v: k, name: "a" });
  m.set("qq", { v: k + 1, name: "b" });
  for (const [key] of m) {
    yield key.length as i64;
    console.log(key);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
}
// case: generator_set_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
function* go(k: i64): Generator<i64> {
  let s = new Set<[i64, string]>();
  s.add([k, "a"]);
  s.add([k + 1, "b"]);
  for (const x of s) {
    yield x[0];
    console.log(x[1]);
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
}
// case: generator_map_of_fixed_arrays_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: 0
// expect: 6
// expect: b
// expect: done
// The fixed arrays are the Map's values, on the heap with its other entries.
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  let m = new Map<string, FixedArray<N, 2>>();
  m.set("p", [
    { v: k, name: "a" },
    { v: k + 1, name: "b" },
  ]);
  for (const [key, xs] of m) {
    for (const x of xs) {
      yield x.v;
      console.log(x.name);
    }
    const r: Ref<N> | undefined = xs[1];
    yield 0;
    if (r !== undefined) {
      yield r.v;
      console.log(r.name);
    }
  }
}
function step<G extends Generator<i64>>(g: Mut<G>): void {
  const a = g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  step(h);
  step(h);
  step(h);
  step(h);
}
// case: async_generator_map_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
async function* go(k: i64): AsyncGenerator<i64> {
  let m = new Map<string, N>();
  m.set("p", { v: k, name: "a" });
  m.set("q", { v: k + 1, name: "b" });
  for (const [key, n] of m) {
    await sleep(1);
    yield n.v;
    console.log(n.name);
  }
}
async function step<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<void> {
  const a = await g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
async function main(): Promise<void> {
  let g = go(5);
  await step(g);
  let gs = [g];
  for (let i = 0; i < 40; i++) gs.push(go(5));
  await step(gs[0]!);
  await step(gs[0]!);
}
// case: async_generator_map_entry_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
async function* go(k: i64): AsyncGenerator<i64> {
  let m = new Map<i64, N[]>();
  m.set(1, [{ v: k, name: "a" }]);
  m.set(2, [{ v: k + 1, name: "b" }]);
  for (const e of m) {
    await sleep(1);
    yield e[1][0]!.v;
    console.log(e[1][0]!.name);
  }
}
async function step<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<void> {
  const a = await g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
async function main(): Promise<void> {
  let g = go(5);
  await step(g);
  let gs = [g];
  for (let i = 0; i < 40; i++) gs.push(go(5));
  await step(gs[0]!);
  await step(gs[0]!);
}
// case: async_generator_set_loop_moved
// expect: 5
// expect: a
// expect: 6
// expect: b
// expect: done
async function* go(k: i64): AsyncGenerator<i64> {
  let s = new Set<[i64, string]>();
  s.add([k, "a"]);
  s.add([k + 1, "b"]);
  for (const x of s) {
    await sleep(1);
    yield x[0];
    console.log(x[1]);
  }
}
async function step<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<void> {
  const a = await g.next();
  if (a.done === false) console.log(a.value);
  else console.log("done");
}
async function main(): Promise<void> {
  let g = go(5);
  await step(g);
  let gs = [g];
  for (let i = 0; i < 40; i++) gs.push(go(5));
  await step(gs[0]!);
  await step(gs[0]!);
}
// case: async_generator_moved_at_abandoned_await
// expect: -1
// expect: 4
// The loser of the race leaves the generator at its `await`, holding a reference into its own
// variable, and it goes on from there in the array.
class R {
  v: i64;
  name: string;
  constructor(v: i64) {
    this.v = v;
    this.name = `r${v}`;
  }
}
async function* ag(k: i64): AsyncGenerator<i64> {
  const b = new R(k);
  const d: Ref<R> = b;
  await sleep(30);
  yield d.v;
}
async function tick(): Promise<i64> {
  await sleep(1);
  return -1;
}
async function first<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function main(): Promise<void> {
  let g = ag(4);
  console.log(await Promise.race([first(g), tick()]));
  let gs = [g];
  for (let j = 0; j < 40; j++) gs.push(ag(1));
  console.log(await first(gs[0]!));
}
// case: async_generator_moved_while_awaiting_function
// expect: -1
// expect: 14
// The awaited function's frame lies in the generator's, and its closure points into it.
type N = { v: i64; name: string };
async function work(n: Ref<N>, ms: i64): Promise<i64> {
  const f = () => n.v + 1;
  await sleep(ms);
  return 10 + f();
}
async function* ag(n: Ref<N>): AsyncGenerator<i64> {
  const got = await work(n, 30);
  yield got;
}
async function tick(): Promise<i64> {
  await sleep(1);
  return -1;
}
async function first<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function main(): Promise<void> {
  const n: N = { v: 3, name: "n" };
  let g = ag(n);
  console.log(await Promise.race([first(g), tick()]));
  let gs = [g];
  for (let j = 0; j < 40; j++) gs.push(ag(n));
  console.log(await first(gs[0]!));
}
// case: async_generator_moved_while_awaiting_method
// expect: -1
// expect: 44
// The awaited method borrows the generator's own variable as `this`.
class R {
  v: i64;
  name: string;
  constructor(v: i64) {
    this.v = v;
    this.name = `r${v}`;
  }
  async get(k: i64): Promise<i64> {
    await sleep(30);
    return this.v + k + (this.name.length as i64);
  }
}
async function* ag(k: i64): AsyncGenerator<i64> {
  const c = new R(k);
  const r = await c.get(1);
  yield r;
}
async function tick(): Promise<i64> {
  await sleep(1);
  return -1;
}
async function first<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function main(): Promise<void> {
  let g = ag(40);
  console.log(await Promise.race([first(g), tick()]));
  let gs = [g];
  for (let j = 0; j < 40; j++) gs.push(ag(1));
  console.log(await first(gs[0]!));
}
// case: async_generator_moved_at_await_dropped
// expect: array
// expect: drop aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
// expect: field
// expect: drop ffffffffffffffffffffffffffffff
// expect: map
// expect: drop mmmmmmmmmmmmmmmmmmmmmmmmmmmmmm
// expect: returned
// expect: drop rrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
// expect: swapped
// expect: drop ssssssssssssssssssssssssssssss
// expect: end
// The disposer reads the generator's own variable, wherever the generator was moved before its drop.
class D {
  constructor(public r: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(`drop ${this.r}`);
  }
}
async function* ag(k: string): AsyncGenerator<i64> {
  const w = k.repeat(30);
  {
    using d = new D(w);
    await sleep(1000);
    console.log(d.r);
  }
  yield 1;
}
async function step<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<void> {
  await g.next();
}
async function pause<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<void> {
  await Promise.race([step(g), sleep(1)]);
}
function pass<G>(g: G): G {
  let held = [g];
  return held.pop()!;
}
async function array(): Promise<void> {
  let g = ag("a");
  await pause(g);
  let gs = [g];
  for (let i = 0; i < 20; i++) gs.push(ag("n"));
  console.log("array");
}
async function field(): Promise<void> {
  let g = ag("f");
  await pause(g);
  const o = { n: 1, g };
  console.log(o.n === 1 ? "field" : "");
}
async function map(): Promise<void> {
  let g = ag("m");
  await pause(g);
  let m = new Map<i64, typeof g>();
  m.set(0, g);
  for (let i = 1; i < 20; i++) m.set(i, ag("n"));
  console.log("map");
}
async function returned(): Promise<void> {
  let g = ag("r");
  await pause(g);
  let h = pass(g);
  console.log("returned");
}
async function swapped(): Promise<void> {
  let g = ag("s");
  await pause(g);
  let h = ag("n");
  [g, h] = [h, g];
  console.log("swapped");
}
async function main(): Promise<void> {
  await array();
  await field();
  await map();
  await returned();
  await swapped();
  console.log("end");
}
// case: async_generator_moved_at_await_resumed
// expect: xxxxxxxxxxxxxxxxxxxx1
// expect: xxxxxxxxxxxxxxxxxxxx1
// expect: yyyyyyyyyyyyyyyyyyyy1
// expect: xxxxxxxxxxxxxxxxxxxx2
// expect: yyyyyyyyyyyyyyyyyyyy2
// expect: end
// A loop over the generator's own array, paused at an `await` in its body, goes on after a move:
// once with `next()` and to its end, on a task, with `for await`.
async function* ag(): AsyncGenerator<string> {
  const xs: [string, string] = ["x".repeat(20), "y".repeat(20)];
  for (let i = 1; i < 3; i++)
    for (const x of xs) {
      await sleep(30);
      yield `${x}${i}`;
    }
}
async function step<G extends AsyncGenerator<string>>(
  g: Mut<G>,
): Promise<void> {
  const a = await g.next();
  if (a.done === false) console.log(a.value);
}
async function rest<G extends AsyncGenerator<string>>(g: G): Promise<void> {
  for await (const x of g) console.log(x);
}
async function main(): Promise<void> {
  let g = ag();
  await Promise.race([step(g), sleep(1)]);
  let gs = [g];
  for (let i = 0; i < 20; i++) gs.push(ag());
  await step(gs[0]!);
  gs.reverse();
  let h = gs.pop()!;
  await Promise.race([step(gs[0]!), sleep(1)]);
  await step(gs[0]!);
  await Promise.race([step(h), sleep(1)]);
  await spawn(rest(h));
  console.log("end");
}
// case: async_generator_copied
// expect: aaaaaaaaaa
// expect: after aaaaaaaaaa
// expect: bbbbbbbbbb
// expect: after aaaaaaaaaa
// expect: bbbbbbbbbb
// A copy goes on from where the generator was, in a frame of its own.
async function* ag(): AsyncGenerator<string> {
  const xs: [string, string] = ["a".repeat(10), "b".repeat(10)];
  for (const x of xs) {
    yield x.clone();
    console.log(`after ${x}`);
  }
}
async function step<G extends AsyncGenerator<string>>(
  g: Mut<G>,
): Promise<void> {
  const a = await g.next();
  if (a.done === false) console.log(a.value);
}
async function main(): Promise<void> {
  let gs = [ag()];
  await step(gs[0]!);
  let copy = gs.clone();
  await step(gs[0]!);
  gs = [];
  await step(copy[0]!);
}
// case: async_generator_copied_at_abandoned_await
// expect: paused
// panic: it is paused at an 'await', by a 'next()' dropped before it finished, so it can't be copied
async function* ag(): AsyncGenerator<string> {
  const w = "w".repeat(20);
  const r: Ref<string> = w;
  await sleep(1000);
  yield r.clone();
}
async function step<G extends AsyncGenerator<string>>(
  g: Mut<G>,
): Promise<void> {
  await g.next();
}
async function main(): Promise<void> {
  let gs = [ag()];
  await Promise.race([step(gs[0]!), sleep(1)]);
  console.log("paused");
  let copy = gs.clone();
  console.log(copy.length);
}
// case: generator_copied_while_borrowing
// expect: array refused
// expect: param refused
// expect: field refused
// expect: map refused
// expect: set refused
// expect: refLocal refused
// expect: mutLocal refused
// expect: nested refused
// expect: holder refused
// expect: holders refused
// expect: tested refused
// expect: temporary refused
// expect: inFixed refused
// expect: delegated refused
// expect: inner refused
// expect: wholeFixed abcabcabcabcabcabcabcabcabc2
// expect: owned abcabcabcabcabcabcabcabcabc2
// expect: text b-
// expect: indexed abcabcabcabcabcabcabcabcabc2
// expect: over abcabcabcabcabcabcabcabcabc2
// Paused where it still uses a reference into what it owns on the heap, a generator can't be copied,
// since the copy's would lead into the original. Anywhere else it can.
type Held = { items: string[]; n: i64 };
type Lent = { r: Ref<string>; n: i64 };
type Shape = { kind: "some"; items: string[] } | { kind: "none" };
class Named {
  constructor(public name: string) {}
}
function* array(t: string, _ps: string[]): Generator<string> {
  const xs = [t + "1", t + "2"];
  for (const x of xs) yield x.clone();
}
function* param(t: string, ps: string[]): Generator<string> {
  for (const x of ps) yield x.clone();
}
function* field(t: string, _ps: string[]): Generator<string> {
  const o: Held = { items: [t + "1", t + "2"], n: 1 };
  for (const x of o.items) yield x.clone();
}
function* map(t: string, _ps: string[]): Generator<string> {
  const m = new Map<string, string>([
    ["k", t],
    ["l", t],
  ]);
  for (const [k, v] of m) yield k + v;
}
function* set(t: string, _ps: string[]): Generator<string> {
  const s = new Set<string>([t + "1", t + "2"]);
  for (const x of s) yield x.clone();
}
function* refLocal(t: string, _ps: string[]): Generator<string> {
  const xs = [t + "1", t + "2"];
  const r: Ref<string> = xs[1]!;
  yield "ref";
  yield r.clone();
}
function* mutLocal(t: string, _ps: string[]): Generator<string> {
  let xs = [t + "1", t + "2"];
  const r: Mut<string> = xs[1]!;
  yield "mut";
  r += "!";
  yield xs[1]!.clone();
}
function* nested(t: string, _ps: string[]): Generator<string> {
  const ys = [[t + "1"], [t + "2", t + "3"]];
  const r: Ref<string[]> = ys[1]!;
  for (const x of r) yield x.clone();
}
function* holder(t: string, _ps: string[]): Generator<string> {
  const xs = [t + "1", t + "2"];
  const h: Lent = { r: xs[0]!, n: 1 };
  yield "holder";
  yield h.r.clone();
}
function* holders(t: string, _ps: string[]): Generator<string> {
  const xs = [t + "1", t + "2"];
  const rs: Ref<string>[] = [xs[1]!, xs[0]!];
  yield "holders";
  yield rs[1]!.clone();
}
function* tested(t: string, _ps: string[]): Generator<string> {
  const us: Shape[] = [{ kind: "some", items: [t + "1", t + "2"] }];
  if (us[0]! matches { kind: "some", items }) {
    yield "tested";
    yield items[1]!.clone();
  }
}
function* temporary(t: string, _ps: string[]): Generator<string> {
  for (const p of [new Named(t + "1"), new Named(t + "2")]) {
    yield "temporary";
    yield p.name.clone();
  }
}
function* inFixed(t: string, _ps: string[]): Generator<string> {
  const a: FixedArray<Held, 2> = [
    { items: [t + "1"], n: 1 },
    { items: [t + "2"], n: 2 },
  ];
  const r: Ref<string> = a[1].items[0]!;
  yield "in fixed";
  yield r.clone();
}
function* delegated(t: string, ps: string[]): Generator<string> {
  yield* array(t, ps);
}
function* inner(t: string, ps: string[]): Generator<string> {
  let g = array(t, ps);
  const a = g.next();
  yield a.done === false ? a.value : "none";
  yield "past";
}
function* wholeFixed(t: string, _ps: string[]): Generator<string> {
  const a: FixedArray<Held, 2> = [
    { items: [t + "1"], n: 1 },
    { items: [t + "2"], n: 2 },
  ];
  const r: Ref<Held> = a[1];
  yield "whole";
  yield r.items[0]!.clone();
}
function* owned(t: string, _ps: string[]): Generator<string> {
  for (const x of [t + "1", t + "2"]) yield x.clone();
}
function* text(t: string, _ps: string[]): Generator<string> {
  for (const c of t) yield c + "-";
}
function* indexed(t: string, _ps: string[]): Generator<string> {
  const xs = [t + "1", t + "2"];
  for (let i = 0; i < 2; i++) yield xs[i]!.clone();
}
function* over(t: string, _ps: string[]): Generator<string> {
  const xs = [t + "1", t + "2"];
  for (const x of xs) if (x === "") yield "never";
  yield xs[0]!.clone();
  yield xs[1]!.clone();
}
async function copied<G extends Generator<string>>(
  name: string,
  g: G,
): Promise<void> {
  const task = spawn(
    (async () => {
      let gs = [g];
      gs[0]!.next();
      let copy = gs.clone();
      gs = [];
      const a = copy[0]!.next();
      return a.done === false ? a.value : "done";
    })(),
  );
  try {
    console.log(name, await task.join());
  } catch {
    console.log(name, "refused");
  }
}
async function main(): Promise<void> {
  const t = "abc".repeat(9);
  await copied("array", array(t, [t, t + "p"]));
  await copied("param", param(t, [t, t + "p"]));
  await copied("field", field(t, [t, t + "p"]));
  await copied("map", map(t, [t, t + "p"]));
  await copied("set", set(t, [t, t + "p"]));
  await copied("refLocal", refLocal(t, [t, t + "p"]));
  await copied("mutLocal", mutLocal(t, [t, t + "p"]));
  await copied("nested", nested(t, [t, t + "p"]));
  await copied("holder", holder(t, [t, t + "p"]));
  await copied("holders", holders(t, [t, t + "p"]));
  await copied("tested", tested(t, [t, t + "p"]));
  await copied("temporary", temporary(t, [t, t + "p"]));
  await copied("inFixed", inFixed(t, [t, t + "p"]));
  await copied("delegated", delegated(t, [t, t + "p"]));
  await copied("inner", inner(t, [t, t + "p"]));
  await copied("wholeFixed", wholeFixed(t, [t, t + "p"]));
  await copied("owned", owned(t, [t, t + "p"]));
  await copied("text", text(t, [t, t + "p"]));
  await copied("indexed", indexed(t, [t, t + "p"]));
  await copied("over", over(t, [t, t + "p"]));
}
// case: async_generator_copied_while_borrowing
// expect: array refused
// expect: param refused
// expect: field refused
// expect: map refused
// expect: set refused
// expect: refLocal refused
// expect: mutLocal refused
// expect: nested refused
// expect: holder refused
// expect: holders refused
// expect: tested refused
// expect: temporary refused
// expect: inFixed refused
// expect: delegated refused
// expect: inner refused
// expect: wholeFixed abcabcabcabcabcabcabcabcabc2
// expect: owned abcabcabcabcabcabcabcabcabc2
// expect: text b-
// expect: indexed abcabcabcabcabcabcabcabcabc2
// expect: over abcabcabcabcabcabcabcabcabc2
// Paused where it still uses a reference into what it owns on the heap, a generator can't be copied,
// since the copy's would lead into the original. Anywhere else it can.
type Held = { items: string[]; n: i64 };
type Lent = { r: Ref<string>; n: i64 };
type Shape = { kind: "some"; items: string[] } | { kind: "none" };
class Named {
  constructor(public name: string) {}
}
async function* array(t: string, _ps: string[]): AsyncGenerator<string> {
  const xs = [t + "1", t + "2"];
  for (const x of xs) yield x.clone();
}
async function* param(t: string, ps: string[]): AsyncGenerator<string> {
  for (const x of ps) yield x.clone();
}
async function* field(t: string, _ps: string[]): AsyncGenerator<string> {
  const o: Held = { items: [t + "1", t + "2"], n: 1 };
  for (const x of o.items) yield x.clone();
}
async function* map(t: string, _ps: string[]): AsyncGenerator<string> {
  const m = new Map<string, string>([
    ["k", t],
    ["l", t],
  ]);
  for (const [k, v] of m) yield k + v;
}
async function* set(t: string, _ps: string[]): AsyncGenerator<string> {
  const s = new Set<string>([t + "1", t + "2"]);
  for (const x of s) yield x.clone();
}
async function* refLocal(t: string, _ps: string[]): AsyncGenerator<string> {
  const xs = [t + "1", t + "2"];
  const r: Ref<string> = xs[1]!;
  yield "ref";
  yield r.clone();
}
async function* mutLocal(t: string, _ps: string[]): AsyncGenerator<string> {
  let xs = [t + "1", t + "2"];
  const r: Mut<string> = xs[1]!;
  yield "mut";
  r += "!";
  yield xs[1]!.clone();
}
async function* nested(t: string, _ps: string[]): AsyncGenerator<string> {
  const ys = [[t + "1"], [t + "2", t + "3"]];
  const r: Ref<string[]> = ys[1]!;
  for (const x of r) yield x.clone();
}
async function* holder(t: string, _ps: string[]): AsyncGenerator<string> {
  const xs = [t + "1", t + "2"];
  const h: Lent = { r: xs[0]!, n: 1 };
  yield "holder";
  yield h.r.clone();
}
async function* holders(t: string, _ps: string[]): AsyncGenerator<string> {
  const xs = [t + "1", t + "2"];
  const rs: Ref<string>[] = [xs[1]!, xs[0]!];
  yield "holders";
  yield rs[1]!.clone();
}
async function* tested(t: string, _ps: string[]): AsyncGenerator<string> {
  const us: Shape[] = [{ kind: "some", items: [t + "1", t + "2"] }];
  if (us[0]! matches { kind: "some", items }) {
    yield "tested";
    yield items[1]!.clone();
  }
}
async function* temporary(t: string, _ps: string[]): AsyncGenerator<string> {
  for (const p of [new Named(t + "1"), new Named(t + "2")]) {
    yield "temporary";
    yield p.name.clone();
  }
}
async function* inFixed(t: string, _ps: string[]): AsyncGenerator<string> {
  const a: FixedArray<Held, 2> = [
    { items: [t + "1"], n: 1 },
    { items: [t + "2"], n: 2 },
  ];
  const r: Ref<string> = a[1].items[0]!;
  yield "in fixed";
  yield r.clone();
}
async function* delegated(t: string, ps: string[]): AsyncGenerator<string> {
  for await (const x of array(t, ps)) yield x;
}
async function* inner(t: string, ps: string[]): AsyncGenerator<string> {
  let g = array(t, ps);
  const a = await g.next();
  yield a.done === false ? a.value : "none";
  yield "past";
}
async function* wholeFixed(t: string, _ps: string[]): AsyncGenerator<string> {
  const a: FixedArray<Held, 2> = [
    { items: [t + "1"], n: 1 },
    { items: [t + "2"], n: 2 },
  ];
  const r: Ref<Held> = a[1];
  yield "whole";
  yield r.items[0]!.clone();
}
async function* owned(t: string, _ps: string[]): AsyncGenerator<string> {
  for (const x of [t + "1", t + "2"]) yield x.clone();
}
async function* text(t: string, _ps: string[]): AsyncGenerator<string> {
  for (const c of t) yield c + "-";
}
async function* indexed(t: string, _ps: string[]): AsyncGenerator<string> {
  const xs = [t + "1", t + "2"];
  for (let i = 0; i < 2; i++) yield xs[i]!.clone();
}
async function* over(t: string, _ps: string[]): AsyncGenerator<string> {
  const xs = [t + "1", t + "2"];
  for (const x of xs) if (x === "") yield "never";
  yield xs[0]!.clone();
  yield xs[1]!.clone();
}
async function copied<G extends AsyncGenerator<string>>(
  name: string,
  g: G,
): Promise<void> {
  const task = spawn(
    (async () => {
      let gs = [g];
      await gs[0]!.next();
      let copy = gs.clone();
      gs = [];
      const a = await copy[0]!.next();
      return a.done === false ? a.value : "done";
    })(),
  );
  try {
    console.log(name, await task.join());
  } catch {
    console.log(name, "refused");
  }
}
async function main(): Promise<void> {
  const t = "abc".repeat(9);
  await copied("array", array(t, [t, t + "p"]));
  await copied("param", param(t, [t, t + "p"]));
  await copied("field", field(t, [t, t + "p"]));
  await copied("map", map(t, [t, t + "p"]));
  await copied("set", set(t, [t, t + "p"]));
  await copied("refLocal", refLocal(t, [t, t + "p"]));
  await copied("mutLocal", mutLocal(t, [t, t + "p"]));
  await copied("nested", nested(t, [t, t + "p"]));
  await copied("holder", holder(t, [t, t + "p"]));
  await copied("holders", holders(t, [t, t + "p"]));
  await copied("tested", tested(t, [t, t + "p"]));
  await copied("temporary", temporary(t, [t, t + "p"]));
  await copied("inFixed", inFixed(t, [t, t + "p"]));
  await copied("delegated", delegated(t, [t, t + "p"]));
  await copied("inner", inner(t, [t, t + "p"]));
  await copied("wholeFixed", wholeFixed(t, [t, t + "p"]));
  await copied("owned", owned(t, [t, t + "p"]));
  await copied("text", text(t, [t, t + "p"]));
  await copied("indexed", indexed(t, [t, t + "p"]));
  await copied("over", over(t, [t, t + "p"]));
}
// case: generator_copied_with_unset_locals
// expect: 0 start 1 1 370370367037037036703703703670 1
// expect: 1 1 1 370370367037037036703703703670 1 moved
// expect: 2 moved 1 1 370370367037037036703703703670 123456789012345678901234567890 1
// expect: 3 1 1 370370367037037036703703703670 123456789012345678901234567890 1 done
// expect: 4 done done
// A copy leaves empty what the generator hasn't made yet, or has moved out.
type Bag = { m: Map<string, bigint>; b: bigint; s: Set<i64> };
function bag(): Bag {
  return {
    m: new Map([["k", 5n]]),
    b: 123456789012345678901234567890n,
    s: new Set([7]),
  };
}
function* ag(): Generator<string> {
  yield "start";
  const m = new Map<string, string>([["k", "v".repeat(20)]]);
  const s = new Set<string>(["s".repeat(20)]);
  const b = 123456789012345678901234567890n * 3n;
  const all = bag();
  yield `${m.size} ${s.size} ${b} ${all.m.size}`;
  const taken = [m];
  const [moved, big] = [s, b];
  const rest: Bag = all;
  yield "moved";
  yield `${taken[0]!.size} ${moved.size} ${big} ${rest.b} ${rest.s.size}`;
}
function step<G extends Generator<string>>(g: Mut<G>): string {
  const a = g.next();
  return a.done === false ? a.value : "done";
}
async function main(): Promise<void> {
  for (let n = 0; n < 5; n++) {
    let gs = [ag()];
    for (let i = 0; i < n; i++) step(gs[0]!);
    let copy = gs.clone();
    gs = [];
    console.log(n, step(copy[0]!), step(copy[0]!));
  }
}
// case: async_generator_copied_with_unset_locals
// expect: 0 start 1 1 370370367037037036703703703670 1
// expect: 1 1 1 370370367037037036703703703670 1 moved
// expect: 2 moved 1 1 370370367037037036703703703670 123456789012345678901234567890 1
// expect: 3 1 1 370370367037037036703703703670 123456789012345678901234567890 1 done
// expect: 4 done done
// A copy leaves empty what the generator hasn't made yet, or has moved out.
type Bag = { m: Map<string, bigint>; b: bigint; s: Set<i64> };
function bag(): Bag {
  return {
    m: new Map([["k", 5n]]),
    b: 123456789012345678901234567890n,
    s: new Set([7]),
  };
}
async function* ag(): AsyncGenerator<string> {
  yield "start";
  const m = new Map<string, string>([["k", "v".repeat(20)]]);
  const s = new Set<string>(["s".repeat(20)]);
  const b = 123456789012345678901234567890n * 3n;
  const all = bag();
  yield `${m.size} ${s.size} ${b} ${all.m.size}`;
  const taken = [m];
  const [moved, big] = [s, b];
  const rest: Bag = all;
  yield "moved";
  yield `${taken[0]!.size} ${moved.size} ${big} ${rest.b} ${rest.s.size}`;
}
async function step<G extends AsyncGenerator<string>>(
  g: Mut<G>,
): Promise<string> {
  const a = await g.next();
  return a.done === false ? a.value : "done";
}
async function main(): Promise<void> {
  for (let n = 0; n < 5; n++) {
    let gs = [ag()];
    for (let i = 0; i < n; i++) await step(gs[0]!);
    let copy = gs.clone();
    gs = [];
    console.log(n, await step(copy[0]!), await step(copy[0]!));
  }
}
// case: generator_copied_in_loop
// expect: a
// panic: it is paused at a 'yield' where it still uses a reference into an array, a Map or another value of its own
function* ag(): Generator<string> {
  const xs = ["a", "b"];
  for (const x of xs) yield x.clone();
}
function main() {
  let gs = [ag()];
  const a = gs[0]!.next();
  if (a.done === false) console.log(a.value);
  const copy = gs.clone();
  console.log(copy.length);
}
// case: generator_two_panics_moved
// expect: 1
// expect: drop x
// expect: drop o
// expect: caught
// expect: 1
// expect: drop x
// expect: caught
// A disposer that panics while another panic leaves a generator stops its cleanup part way. What
// is left refers to where the generator was, so once it has moved none of that is dropped.
class Held {
  constructor(public n: i64) {}
  view(this: Ref<this>): View {
    return new View(this.n);
  }
  [Symbol.dispose](): void {
    console.log("drop held", this.n);
  }
}
class View {
  constructor(public n: Ref<i64>) {}
  [Symbol.dispose](): void {
    console.log("drop view", this.n);
  }
}
class Fails {
  [Symbol.dispose](): void {
    console.log("drop x");
    panic("disposer");
  }
}
class Loud {
  [Symbol.dispose](): void {
    console.log("drop o");
  }
}
function use(x: Ref<Fails>, k: i64): i64 {
  return k;
}
function boom(b: boolean): i64 {
  if (b) panic("run");
  return 1;
}
function* items(): Generator<i64> {
  const held = new Held(7);
  match (held.view()) {
    case _ => {
      yield 1;
      use(new Fails(), boom(true));
    },
  };
}
async function loop(): Promise<void> {
  using o = new Loud();
  for (const x of items()) console.log(x);
}
async function kept(): Promise<void> {
  let all = [items()];
  const first = all[0]!.next();
  if (first.done === false) console.log(first.value);
  let g = all.pop()!;
  g.next();
}
async function main(): Promise<void> {
  try {
    await spawn(loop()).join();
  } catch (e) {
    console.log("caught");
  }
  try {
    await spawn(kept()).join();
  } catch (e) {
    console.log("caught");
  }
}
// case: generator_two_panics_in_return
// mode: release
// expect: 1
// expect: finally
// expect: drop x
// expect: caught
// `return()` runs the `finally`, which panics, and then a disposer does.
class Held {
  constructor(public n: i64) {}
  view(this: Ref<this>): View {
    return new View(this.n);
  }
  [Symbol.dispose](): void {
    console.log("drop held", this.n);
  }
}
class View {
  constructor(public n: Ref<i64>) {}
  [Symbol.dispose](): void {
    console.log("drop view", this.n);
  }
}
class Fails {
  [Symbol.dispose](): void {
    console.log("drop x");
    panic("disposer");
  }
}
function use(x: Ref<Fails>, k: i64): i64 {
  return k;
}
function boom(b: boolean): i64 {
  if (b) panic("run");
  return 1;
}
function* items(): Generator<i64> {
  const held = new Held(7);
  match (held.view()) {
    case _ => {
      try {
        yield 1;
      } finally {
        console.log("finally");
        use(new Fails(), boom(true));
      }
    },
  };
}
async function stop(): Promise<void> {
  for (const x of items()) {
    console.log(x);
    break;
  }
}
async function main(): Promise<void> {
  try {
    await spawn(stop()).join();
  } catch (e) {
    console.log("caught");
  }
}
// case: async_two_panics_drop_the_rest
// expect: drop x
// expect: drop view 7
// expect: drop held 7
// expect: caught
// An async function's frame stays put, so what a second panic left in it is still dropped.
class Held {
  constructor(public n: i64) {}
  view(this: Ref<this>): View {
    return new View(this.n);
  }
  [Symbol.dispose](): void {
    console.log("drop held", this.n);
  }
}
class View {
  constructor(public n: Ref<i64>) {}
  [Symbol.dispose](): void {
    console.log("drop view", this.n);
  }
}
class Fails {
  [Symbol.dispose](): void {
    console.log("drop x");
    panic("disposer");
  }
}
function use(x: Ref<Fails>, k: i64): i64 {
  return k;
}
function boom(b: boolean): i64 {
  if (b) panic("run");
  return 1;
}
async function work(): Promise<void> {
  const held = new Held(7);
  using view = held.view();
  await sleep(1);
  use(new Fails(), boom(true));
}
async function main(): Promise<void> {
  try {
    await spawn(work()).join();
  } catch (e) {
    console.log("caught");
  }
}
