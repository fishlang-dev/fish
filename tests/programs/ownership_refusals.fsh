// Ownership, thread-safety, raw-pointer, Rc, mutPtrOf, non-cloneable array operations,
// and reference-to-temporary refusals.

// case: raw_ptr_in_channel
// error: raw pointer
function main() {
  const ch = new Channel<Ptr<i64>>();
  console.log(ch);
}

// case: raw_ptr_in_shared
// error: shared
function main() {
  let x: i64 = 1;
  const p = unsafe { ptrOf(x) };
  const s = shared({ p });
  console.log(s);
}

// case: raw_ptr_in_spawn
// error: Ptr<i64>
async function main(): Promise<void> {
  let x: i64 = 1;
  const p = unsafe { ptrOf(x) };
  await spawn(async () => {
    console.log(p);
  });
}

// case: raw_ptr_in_dyn
// error: Dyn
interface Show {
  show(this: Ref<this>): i64;
}
class Holder implements Show {
  p: Ptr<i64>;
  constructor(p: Ptr<i64>) { this.p = p; }
  show(this: Ref<this>): i64 { return 1; }
}
function main() {
  let x: i64 = 1;
  const h = new Holder(unsafe { ptrOf(x) });
  const d: Dyn<Show> = h;
  console.log(d.show());
}

// case: rc_in_abort_listener
// error: Rc
async function main(): Promise<void> {
  const ac = new AbortController();
  const r = new Rc<i64>(1);
  ac.signal.addEventListener("abort", () => {
    console.log(r.get());
  });
}

// case: rc_across_await
// error: Rc
async function main(): Promise<void> {
  const r = new Rc<i64>(1);
  await sleep(0);
  console.log(r.get());
}

// case: mutptrof_const
// error: mutPtrOf
function main() {
  const x: i64 = 1;
  const p = unsafe { mutPtrOf(x) };
  console.log(p);
}

// case: slice_non_clone
// error: clone
class Own {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose]() {}
}
function main() {
  const xs: Own[] = [new Own(1), new Own(2)];
  const ys = xs.slice(0);
  console.log(ys.length);
}

// case: concat_non_clone
// error: clone
class Own {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose]() {}
}
function main() {
  const a: Own[] = [new Own(1)];
  const b: Own[] = [new Own(2)];
  const c = a.concat(b);
  console.log(c.length);
}

// case: flat_non_clone
// error: clone
class Own {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose]() {}
}
function main() {
  const a: Own[][] = [[new Own(1)]];
  const b = a.flat();
  console.log(b.length);
}

// case: with_non_clone
// error: clone
class Own {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose]() {}
}
function main() {
  const a: Own[] = [new Own(1), new Own(2)];
  const b = a.with(0, new Own(3));
  console.log(b.length);
}

// case: spread_non_clone
// error: clone
class Own {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose]() {}
}
function main() {
  const a: Own[] = [new Own(1)];
  const b: Own[] = [...a];
  console.log(b.length);
}

// case: ref_stored_to_temporary
// error: temporary
function id(x: Ref<i64[]>): Ref<i64[]> {
  return x;
}
function main() {
  const r = id([1, 2, 3]);
  console.log(r.length);
}
