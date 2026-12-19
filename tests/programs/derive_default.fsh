// case: derive_default_fields
// expect: 0 "" false 0 null
// expect: 3 0 0
@derive(Default)
class Settings {
  retries: i64;
  name: string;
  verbose: boolean;
  ratio: f64;
  owner: string | null;
  port: u16 = 3;
  tags: string[];
  seen: Map<string, i64>;
}
function main() {
  const s = Settings.default();
  console.log(s.retries, JSON.stringify(s.name), s.verbose, s.ratio, s.owner);
  console.log(s.port, s.tags.length, s.seen.size);
}

// case: derive_default_parameter_properties
// expect: 0 0 ok
@derive(Default)
class Point {
  label: string = "ok";
  constructor(public x: i64, public y: i64) {}
}
function main() {
  const p = Point.default();
  console.log(p.x, p.y, p.label);
}

// case: derive_default_nested
// expect: 0 0
@derive(Default)
class Inner {
  n: i64;
}
@derive(Default)
class Outer {
  inner: Inner;
  count: u8;
}
function main() {
  const o = Outer.default();
  console.log(o.inner.n, o.count);
}

// case: derive_default_generic
// expect: 0 "" 0 false
// expect: 7
function fresh<T>(): T {
  return T.default();
}
@derive(Default)
class Counter {
  hits: i64 = 7;
}
function main() {
  const n: i64 = fresh<i64>();
  const s: string = fresh<string>();
  const xs: string[] = fresh<string[]>();
  const b: boolean = fresh<boolean>();
  console.log(n, JSON.stringify(s), xs.length, b);
  console.log(fresh<Counter>().hits);
}

// case: derive_default_generic_class
// expect: 0 0
class Slot<T> {
  value: T;
  constructor() {
    this.value = T.default();
  }
}
function main() {
  const a = new Slot<i64>();
  const b = new Slot<string[]>();
  console.log(a.value, b.value.length);
}

// case: derive_default_handwritten
// expect: 5
class Budget {
  cents: i64;
  constructor(cents: i64) {
    this.cents = cents;
  }
  static default(): Budget {
    return new Budget(5);
  }
}
function make<T>(): T {
  return T.default();
}
function main() {
  console.log(make<Budget>().cents);
}

// case: derive_default_take
// expect: 4 0
import { take } from "std:mem";
@derive(Default)
class Stats {
  total: i64;
}
class Job {
  stats: Stats = new Stats();
}
function main() {
  let j = new Job();
  j.stats.total = 4;
  const was = take(j.stats);
  console.log(was.total, j.stats.total);
}

// case: derive_default_none
// error: 'Conn' has no default value; derive one with '@derive(Default)' on its class, or give the class a 'static default()'
class Conn {
  id: i64 = 1;
}
function make<T>(): T {
  return T.default();
}
function main() {
  console.log(make<Conn>().id);
}

// case: derive_default_plain_parameter
// error: 'derive(Default)' gives each parameter property its type's default, and 'n' isn't one
@derive(Default)
class Limit {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
}
function main() {
  console.log(Limit.default().n);
}

// case: derive_default_untyped_field
// error: 'derive(Default)' needs the type of 'n' written to know its default
@derive(Default)
class Loose {
  n;
}
function main() {}

// case: derive_default_generic_refused
// error: 'derive(Default)' can't make a generic class's default yet
@derive(Default)
class Box<T> {
  value: T;
}
function main() {}

// case: derive_default_enum_refused
// error: 'derive(Default)' applies to a class; an enum has no default member yet
@derive(Default)
enum Mode { Fast, Slow }
function main() {}
