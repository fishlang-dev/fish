// case: compound_assign_calls_once
// The call a compound assignment starts at runs once, before the indexes and the value.
class V {
  n: i64 = 1;
  s: string = "s";
  f: number = 1.5;
  b: bigint = 9007199254740993n;
  on: boolean = false;
  xs: i64[] = [1, 2];
}

class W {
  v: V = new V();
  vs: V[] = [new V(), new V()];
  bytes: Uint8Array = new Uint8Array(3);
  calls: i64 = 0;
  view(this: Mut<this>): Mut<V> {
    this.calls += 1;
    return this.v;
  }
  all(this: Mut<this>): Mut<V[]> {
    console.log("all");
    return this.vs;
  }
  raw(this: Mut<this>): Mut<Uint8Array> {
    console.log("raw");
    return this.bytes;
  }
}

function at(i: usize): usize {
  console.log("at", i);
  return i;
}

function val(k: i64): i64 {
  console.log("val", k);
  return k;
}

function yes(b: boolean): boolean {
  console.log("yes", b);
  return b;
}

function main() {
  let w = new W();
  w.view().n += 5;
  w.view().n -= 2;
  w.view().n *= 6;
  w.view().n /= 2;
  w.view().n %= 7;
  w.view().n **= 2;
  w.view().n <<= 3;
  w.view().n >>= 1;
  w.view().n |= 1;
  w.view().n &= 13;
  w.view().n ^= 6;
  console.log(w.v.n, w.calls);
  w.view().n++;
  --w.view().n;
  console.log(w.view().n++, ++w.view().n, w.view().n--, w.calls);
  w.view().f += 0.5;
  w.view().s += "t";
  w.view().b *= 2n;
  w.view().b++;
  console.log(w.v.f, w.v.s, w.v.b, w.calls);
  w.view().on ||= yes(true);
  w.view().on ||= yes(false);
  w.view().on &&= yes(false);
  w.view().on &&= yes(true);
  console.log(w.v.on, w.calls);
  w.all()[at(1)].xs[at(0)] += val(4);
  w.all()[at(0)].n++;
  w.raw()[at(2)] += 7;
  console.log(w.vs[1].xs, w.vs[0].n, w.bytes[2]);
}
// expect: 3 11
// expect: 3 5 5 16
// expect: 2 st 18014398509481987n 20
// expect: yes true
// expect: yes false
// expect: false 24
// expect: all
// expect: at 1
// expect: at 0
// expect: val 4
// expect: all
// expect: at 0
// expect: raw
// expect: at 2
// expect: [ 5, 2 ] 2 7
// case: compound_assign_calls_as_a_value
// A call among the target's calls, and one inside the value, each run once.
class V {
  n: i64 = 1;
}

class W {
  v: V = new V();
  me(this: Mut<this>): Mut<W> {
    console.log("me");
    return this;
  }
  view(this: Mut<this>): Mut<V> {
    console.log("view");
    return this.v;
  }
}

function pick(w: Mut<W>, k: string): Mut<V> {
  console.log(k);
  return w.v;
}

function main() {
  let w = new W();
  let u = new W();
  const m = (w.me().view().n += u.view().n += 2);
  console.log(m, w.v.n, u.v.n);
  w.view().n *= u.view().n;
  const long = "a name too long to sit in a pointer ".repeat(2);
  pick(w, long + "x").n += pick(u, `${long}y`).n;
  console.log(`${pick(w, long + "z").n--}`, w.v.n);
}
// expect: me
// expect: view
// expect: view
// expect: 4 4 3
// expect: view
// expect: view
// expect: a name too long to sit in a pointer a name too long to sit in a pointer x
// expect: a name too long to sit in a pointer a name too long to sit in a pointer y
// expect: a name too long to sit in a pointer a name too long to sit in a pointer z
// expect: 15 14
// case: compound_assign_calls_before_a_pause
// In async functions and generators too.
class V {
  n: i64 = 1;
  s: string = "a";
}

class W {
  v: V = new V();
  calls: i64 = 0;
  view(this: Mut<this>): Mut<V> {
    this.calls += 1;
    return this.v;
  }
}

function* steps(): Generator<i64> {
  let w = new W();
  w.view().n += 2;
  yield w.v.n;
  yield w.view().n++;
  yield w.v.n * 10 + w.calls;
}

async function run(): Promise<void> {
  let w = new W();
  await sleep(1);
  w.view().n += 2;
  w.view().s += "b";
  await sleep(1);
  w.view().n++;
  console.log(w.v.n, w.v.s, w.calls);
}

async function main() {
  for (const n of steps()) console.log(n);
  await run();
}
// expect: 3
// expect: 3
// expect: 42
// expect: 4 ab 3
// case: compound_assign_calls_overflow
// The panic names the assignment, and the call has run once.
class V {
  n: i64 = 9223372036854775807;
}

class W {
  v: V = new V();
  view(this: Mut<this>): Mut<V> {
    console.log("view");
    return this.v;
  }
}

function main() {
  let w = new W();
  w.view().n += 1;
}
// expect: view
// panic: compound_assign_calls_overflow.fsh:16:3:
// case: compound_assign_calls_out_of_range
// The call has run by the time an index is out of range.
class W {
  xs: i64[] = [1];
  all(this: Mut<this>): Mut<i64[]> {
    console.log("all");
    return this.xs;
  }
}

function main() {
  let w = new W();
  w.all()[3]++;
}
// expect: all
// panic: index out of bounds: the len is 1 but the index is 3
// case: compound_assign_calls_value_changes_it
// The value may not change what the call's reference points into.
class V {
  n: i64 = 1;
}

class W {
  vs: V[] = [new V()];
  view(this: Mut<this>): Mut<V> {
    return this.vs[0];
  }
  next(this: Mut<this>): i64 {
    this.vs = [];
    return 5;
  }
  go(this: Mut<this>): void {
    this.view().n += this.next();
  }
}

function main() {
  let w = new W();
  w.go();
}
// error: cannot mutably lend 'this' while 'this' is lent to the assignment to '(...).n'
// error: take the value into a 'const' first
// case: compound_assign_calls_value_changes_a_parameter
class V {
  s: string = "a";
}

class W {
  vs: V[] = [new V()];
  next(this: Mut<this>): string {
    this.vs = [];
    return "b";
  }
}

function first(w: Mut<W>): Mut<V> {
  return w.vs[0];
}

function go(w: Mut<W>): void {
  first(w).s += w.next();
}

function main() {
  let w = new W();
  go(w);
}
// error: cannot mutably lend 'w' while 'w' is lent to the assignment to '(...).s'
// case: compound_assign_calls_value_changes_an_element
class W {
  xs: i64[] = [1];
  all(this: Mut<this>): Mut<i64[]> {
    return this.xs;
  }
  next(this: Mut<this>): i64 {
    this.xs = [];
    return 5;
  }
}

function main() {
  let w = new W();
  const r: Mut<W> = w;
  r.all()[0] += w.next();
}
// error: cannot mutably lend 'w' while
// case: compound_assign_calls_value_taken_first
// Taking the value first, as the error's rewrite does, is allowed.
class V {
  n: i64 = 1;
}

class W {
  vs: V[] = [new V()];
  view(this: Mut<this>): Mut<V> {
    return this.vs[this.vs.length - 1];
  }
  next(this: Mut<this>): i64 {
    this.vs.push(new V());
    return 5;
  }
  go(this: Mut<this>): void {
    const by = this.next();
    this.view().n += by;
  }
}

function main() {
  let w = new W();
  w.go();
  console.log(w.vs[0].n, w.vs[1].n);
}
// expect: 1 6
// case: compound_assign_calls_through_a_dyn
// A method called through a Dyn runs once too, wherever the Dyn is held.
class V {
  n: i64 = 0;
  xs: i64[] = [1, 2];
}

interface Has {
  view(this: Mut<this>): Mut<V>;
  push(this: Mut<this>): Mut<V>;
}

class W {
  v: V = new V();
  vs: V[] = [];
  view(this: Mut<this>): Mut<V> {
    console.log("view");
    return this.v;
  }
  push(this: Mut<this>): Mut<V> {
    this.vs.push(new V());
    return this.vs[this.vs.length - 1];
  }
}

class Holder {
  one: Dyn<Has> = new W();
  all: Dyn<Has>[] = [new W(), new W()];
}

function at(i: usize): usize {
  console.log("at", i);
  return i;
}

function through(d: Mut<Dyn<Has>>): void {
  d.view().n += 4;
  d.view().n--;
}

function main() {
  let d: Dyn<Has> = new W();
  d.view().n += 1;
  d.view().n++;
  d.view().xs[at(1)] += 3;
  d.push().n += 5;
  through(d);
  console.log(d.view().n, d.view().xs, d.push().n);
  let h = new Holder();
  h.one.view().n += 2;
  h.all[at(1)].view().n -= 2;
  console.log(h.one.view().n, h.all[1].view().n);
}
// expect: view
// expect: view
// expect: view
// expect: at 1
// expect: view
// expect: view
// expect: view
// expect: view
// expect: 5 [ 1, 5 ] 0
// expect: view
// expect: at 1
// expect: view
// expect: view
// expect: view
// expect: 2 -2
// case: compound_assign_call_beside_checked_index
// A compound target's call runs before its indexes, and indexes across a check keep their order.
// expect: k1
// expect: k0
// expect: cells
// expect: k0
// expect: k1
// expect: k1
// expect: k0
// expect: 5
// expect: k0
// expect: k1
// expect: 5,2
class Grid {
  rows: i64[][] = [
    [1, 2],
    [3, 4],
  ];
  cells(this: Mut<this>): Mut<i64[][]> {
    console.log("cells");
    return this.rows;
  }
}
function k(n: usize): usize {
  console.log("k" + n);
  return n;
}
function main(): void {
  let g = new Grid();
  const picks: (usize[] | null)[] = [null, [0, 1]];
  const adds: (i64[] | null)[] = [null, [4, 5]];
  g.rows[picks[k(1)]![k(0)]!]![0] += 0;
  g.cells()[k(0)]![k(1)] += adds[k(1)]![k(0)] - 1;
  console.log(g.rows[0]![1]);
  const mixed: (i64[] | string)[] = [[7, 4], "a"];
  g.rows[0]![0] += (mixed[k(0)] as i64[])[k(1)];
  g.rows[0]![1] = 2;
  console.log(g.rows[0]!.join());
}
