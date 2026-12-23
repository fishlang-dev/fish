// case: relent_narrowed_let
// A copy of a mutable reference may change what a check was about.
// error: property 'length' does not exist on type 'null | string'
type Row = { s: string | null };
function f(m: Mut<Row>): void {
  if (m.s !== null) {
    let y = m;
    y.s = null;
    console.log(m.s.length);
  }
}
function main(): void {
  let r: Row = { s: "kept" };
  f(r);
}

// case: relent_narrowed_let_called
// So may a function the copy is given to.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
function f(m: Mut<Box>): void {
  if (m.s !== null) {
    const y = m;
    clear(y);
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_shorthand
// A field written as a shorthand copies the reference.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
function f(m: Mut<Box>): void {
  if (m.s !== null) {
    const h = { m };
    let y = h.m;
    clear(y);
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_object_argument
// So does a field of an object given to a function.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
type H<L extends Lifetime> = { m: Mut<Box, L> };
function via<L extends Lifetime>(h: H<L>): void {
  let y = h.m;
  clear(y);
}
function f(m: Mut<Box>): void {
  if (m.s !== null) {
    via({ m: m });
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_array
// An element of an array literal copies it.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
function f(m: Mut<Box>): void {
  if (m.s !== null) {
    const h = [m];
    let y = h[0]!;
    clear(y);
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_option
// An Option of the reference holds a copy.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function via<L extends Lifetime>(b: Mut<Box, L> | null): void {
  if (b !== null) b.s = null;
}
function f(m: Mut<Box>): void {
  if (m.s !== null) {
    via(m);
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_conditional
// Either side a `?:` chooses is copied.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
function f<L extends Lifetime>(m: Mut<Box, L>, o: Mut<Box, L>): void {
  if (m.s !== null) {
    clear(m.k > 0 ? m : o);
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  let o = new Box();
  f(b, o);
}

// case: relent_narrowed_destructured
// A field holding a mutable reference is copied out of its object.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
type H<L extends Lifetime> = { m: Mut<Box, L>; q: i64 };
function f<L extends Lifetime>(h: H<L>): void {
  if (h.m.s !== null) {
    const { m } = h;
    clear(m);
    console.log(h.m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f({ m: b, q: 1 });
}

// case: relent_narrowed_match
// A match binding the field copies it too.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
type H<L extends Lifetime> = { m: Mut<Box, L>; q: i64 };
function f<L extends Lifetime>(h: H<L>): void {
  if (h.m.s !== null) {
    match (h) {
      case { m, q } => clear(m),
    };
    console.log(h.m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f({ m: b, q: 1 });
}

// case: relent_narrowed_yield
// A generator waits while its caller changes what it yielded.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
type H<L extends Lifetime> = { m: Mut<Box, L> };
function* g<L extends Lifetime>(m: Mut<Box, L>): Generator<H<L>> {
  if (m.s !== null) {
    yield { m };
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  for (const h of g(b)) {
    let y = h.m;
    clear(y);
  }
}

// case: relent_narrowed_await
// A copy held across an await still changes it.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
async function f(m: Mut<Box>): Promise<void> {
  if (m.s !== null) {
    let y = m;
    await sleep(1);
    clear(y);
    console.log(m.s.length);
  }
}
async function main(): Promise<void> {
  let b = new Box();
  await f(b);
}

// case: relent_narrowed_early_return
// A check that left early is forgotten as one with an `if` is.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
function f(m: Mut<Box>): void {
  if (m.s === null) return;
  let y = m;
  clear(y);
  console.log(m.s.length);
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_discriminant
// So is one on a union's tag.
// error: property 't' does not exist on type
type E = { kind: "a"; t: string } | { kind: "b"; n: i64 };
type U = { e: E };
function f(m: Mut<U>): void {
  if (m.e.kind === "a") {
    let y = m;
    y.e = { kind: "b", n: 1 };
    console.log(m.e.t.length);
  }
}
function main(): void {
  let u: U = { e: { kind: "a", t: "kept" } };
  f(u);
}

// case: relent_narrowed_loop
// A copy made after a read in a loop is there the next time round.
// error: earlier in this loop a field it reaches was read as narrowed
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
function f(m: Mut<Box>): void {
  if (m.s !== null) {
    for (let i = 0; i < 2; i++) {
      console.log(m.s.length);
      let y = m;
      clear(y);
    }
  }
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_shared
// A copy that only shares it changes nothing, so what a check found holds.
// expect: 1
// expect: 4
// expect: 1
// expect: 4
// expect: 1
// expect: 4
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
type S<L extends Lifetime> = { r: Ref<Box, L> };
function read<L extends Lifetime>(h: S<L>): i64 {
  return h.r.k;
}
function f<L extends Lifetime>(m: Mut<Box, L>): void {
  if (m.s !== null) {
    const r: Ref<Box, L> = m;
    console.log(r.k);
    console.log(m.s.length);
    const h: S<L> = { r: m };
    console.log(h.r.k);
    console.log(m.s.length);
    console.log(read({ r: m }));
    console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_narrowed_kept
// A field beside the one copied, and the reference a check found present, are still known.
// expect: 4
// expect: 1
// expect: 1
// expect: null
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function clear(b: Mut<Box>): void {
  b.s = null;
}
function f<L extends Lifetime>(h: {
  a: Mut<Box, L>;
  b: Mut<Box, L> | null;
}): void {
  if (h.a.s !== null && h.b !== null) {
    for (let i = 0; i < 2; i++) {
      if (i === 0) console.log(h.a.s.length);
      let y = h.b;
      clear(y);
      console.log(h.b.k);
    }
  }
}
function main(): void {
  let a = new Box();
  let b = new Box();
  f({ a: a, b: b });
  console.log(b.s);
}

// case: relent_narrowed_rechecked
// Checked again after the copy is used, the field is known again.
// expect: 5
class Box {
  s: string | null = "kept";
  k: i64 = 1;
}
function f(m: Mut<Box>): void {
  if (m.s !== null) {
    let y = m;
    y.s = "again";
    if (m.s !== null) console.log(m.s.length);
  }
}
function main(): void {
  let b = new Box();
  f(b);
}
