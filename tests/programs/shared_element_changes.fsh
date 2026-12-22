// case: shared_element_field_lent
// error: cannot mutably borrow 'xs[0]!.n' because 'xs' is a shared reference
type N = { v: i64; ss: string[] };
type M = { n: N; k: i64 };
function inc(n: Mut<N>): void {
  n.v += 100;
}
function f(xs: Ref<M[]>): void {
  inc(xs[0]!.n);
}
function main(): void {
  const xs: M[] = [{ n: { v: 5, ss: [] }, k: 1 }];
  f(xs);
}

// case: constant_element_field_lent
// error: because 'xs' is a constant
type N = { v: i64; ss: string[] };
type M = { n: N; k: i64 };
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main(): void {
  const xs: M[] = [{ n: { v: 5, ss: [] }, k: 1 }];
  inc(xs[0]!.n);
}

// case: read_only_this_element_field_lent
// error: because 'this' is read-only here
type N = { v: i64; ss: string[] };
type M = { n: N; k: i64 };
function inc(n: Mut<N>): void {
  n.v += 100;
}
class B {
  ms: M[] = [{ n: { v: 5, ss: [] }, k: 1 }];
  go(): void {
    inc(this.ms[0]!.n);
  }
}
function main(): void {
  new B().go();
}

// case: captured_constant_element_field_lent
// error: because 'xs' is a constant
type N = { v: i64; ss: string[] };
type M = { n: N; k: i64 };
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main(): void {
  const xs: M[] = [{ n: { v: 5, ss: [] }, k: 1 }];
  const f = () => {
    inc(xs[0]!.n);
  };
  f();
}

// case: changeable_element_field_lent
// expect: 105 205
type N = { v: i64; ss: string[] };
type M = { n: N; k: i64 };
function inc(n: Mut<N>): void {
  n.v += 100;
}
function f(xs: Mut<M[]>): void {
  inc(xs[0]!.n);
}
function main(): void {
  let xs: M[] = [{ n: { v: 5, ss: [] }, k: 1 }];
  inc(xs[0]!.n);
  const once = xs[0]!.n.v;
  f(xs);
  console.log(once, xs[0]!.n.v);
}
