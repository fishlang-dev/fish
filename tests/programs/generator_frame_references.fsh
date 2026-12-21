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
// panic: async generator moved while paused at this 'await'
// The loser of the race leaves the generator at its `await`, where the reference into its own
// variable would point at the frame's old place once the generator is in the array.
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
// panic: async generator moved while paused at this 'await'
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
// panic: async generator moved while paused at this 'await'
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
