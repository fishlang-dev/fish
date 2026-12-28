// case: match
// mode: parse
function describe(value: Option<i64>, response: Result<User, ApiError>) {
  let n = match (value) {
    case Some(v) => v,
    case None => 0,
  }
  let size = match (n) {
    case 0 => "none",
    case 1 | 2 => "few",
    case x if x > 100 => "many",
    case _ => "some",
  }
  return match (response) {
    case Ok(user) => user.name,
    case Err(ApiError.NotFound) => "missing",
    case Err(e) => {
      log(e)
      return "error"
    },
  }
}
let viaCall = match(pattern)
let shape = match (input) {
  case { kind: "circle", radius } => radius * radius,
  case { kind: "rect", size: [w, h] } | { kind: "square", size: [w, h] } => w * h,
  case [first, , ...rest] => first,
  case Point({ x: 0, y }) => y,
  case _ => 0,
}
// case: match_arm_bare_return
function f(n: i64): i64 {
  return match (n) {
    case 0 => {
      return;
    },
    case _ => 2,
  };
}

function main() {
  console.log(f(0));
}
// error: this match gives a value, so a 'return' in its arm needs one
// case: match_arm_break
function main() {
  for (let i = 0; i < 3; i++) {
    match (i) {
      case 1 => {
        break;
      },
      case _ => console.log(i),
    }
  }
}
// error: 'break' can't leave a match arm, which is a body of its own like an arrow's
// case: match_arm_moves
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}

function main() {
  const b = new Box(1);
  const got = match (b.v) {
    case 1 => {
      return b;
    },
    case _ => new Box(0),
  };
  console.log(got.v, b.v);
}
// error: 'b.v' can't be used here because 'b' was moved
// case: match_arm_no_value
function f(n: i64): i64 {
  return match (n) {
    case 0 => {
      if (n > 0) return 1;
    },
    case _ => 2,
  };
}

function main() {
  console.log(f(0));
}
// error: this arm can reach its end without giving a value; give one with 'return'
// case: match_arm_panic
function pick(n: i64): string {
  const xs = ["a", "b"];
  return "got " + match (n) {
    case 0 => {
      const local = "x" + n;
      return local + xs[(n + 5) as usize];
    },
    case _ => "none",
  };
}

function main() {
  const s = "outer";
  console.log(s + "!", pick(1), pick(0));
}
// panic: index out of bounds
// case: match_arm_switch
function label(n: i64): string {
  const s: string = match (n) {
    case 0 => "zero",
    case _ => {
      switch (n % 2) {
        case 0: return "even";
      }
      return "odd";
    },
  };
  return s;
}
function show(a: string, b: string): string { return a + b; }
function main() {
  for (let i = 0; i < 3; i++) {
    console.log(show("n=" + i, match (i) {
      case 0 => "zero",
      case _ => {
        switch (i % 2) {
          case 0: return " even";
        }
        return " odd";
      },
    }));
  }
}
// expect: n=0zero
// expect: n=1 odd
// expect: n=2 even
// case: match_arm_types
function small(n: i64): u8 {
  return match (n) {
    case 0 => 1,
    case _ => 2,
  };
}

function pick(n: i64): u8 {
  return n === 0 ? 3 : 4;
}

function mixed(n: i64, x: u8): u8 {
  const v = match (n) {
    case 0 => x,
    case _ => 7,
  };
  return v;
}

function main() {
  const k = 1;
  const s = match (k) {
    case 0 => "zero",
    case _ => "many",
  };
  console.log(s + "!", small(0), small(5), pick(0), pick(1), mixed(0, 9), mixed(1, 9));
}
// expect: many! 1 2 3 4 9 7
// case: match_arms_only_throw
class Oops {
  constructor() {}
}

function f(n: i64): i64 throws Oops {
  return match (n) {
    case _ => {
      throw new Oops();
    },
  };
}

function main() throws Oops {
  console.log(f(0));
}
// error: no arm of this match gives a value
// case: match_binding_borrows
type P = { name: string };
enum Box {
  Has(P),
  No,
}

function touch(b: Mut<Box>): i64 {
  b = Box.No;
  return 1;
}

function main() {
  let b = Box.Has({ name: "n" + 1 });
  const x = match (b) {
    case Has(p) => touch(b) + (p.name.length as i64),
    case No => 0,
  };
}
// error: cannot mutably lend 'b' while 'p' borrows 'b' and is used later
// case: match_binding_moves_in_loop
type Box = { s: string };
function mk(n: i64): Box | null {
  return { s: "s" + n };
}
function take(b: Box): string { return b.s; }
function main() {
  for (let i = 0; i < 3; i++) {
    match (mk(i)) {
      case Some(b) => { console.log(take(b)); },
      case None => {},
    };
  }
}
// expect: s0
// expect: s1
// expect: s2
// case: match_binding_through_ref
enum M { T(string[]), N(i64) }
function main() {
  let m = M.T(["hello" + 1]);
  const r: Ref<M> = m;
  const n = match (r) {
    case T(s) => { m = M.N(3); return s[0].length; },
    case N(_) => 0 as usize,
  };
  console.log(n);
}
// error: cannot change 'm' while 's' borrows 'm'
// case: match_block_arms
enum Shape {
  Circle(f64),
  Label(string),
  Many(i64),
}

class Oops {
  why: string;
  constructor(why: string) {
    this.why = why;
  }
}

function describe(s: Shape): string {
  const out = match (s) {
    case Circle(r) => {
      if (r > 10.0) return "big";
      const name = "circle";
      return name + " " + r;
    },
    case Label(text) => {
      let joined = "";
      for (let i = 0; i < 3; i++) {
        joined += text;
        if (joined.length > 4) return "long " + joined;
      }
      return joined;
    },
    case Many(n) => {
      let total = 0;
      let i = 0;
      while (true) {
        i++;
        if (i > n) break;
        total += i;
      }
      return "sum " + total;
    },
  };
  // A return in an arm never leaves the function.
  return "<" + out + ">";
}

function nested(a: i64, b: i64): string {
  return match (a) {
    case 0 => {
      const inner = match (b) {
        case 0 => {
          return "zero zero";
        },
        case _ => "zero " + b,
      };
      return inner + "!";
    },
    case _ => "other",
  };
}

function risky(n: i64): string throws Oops {
  const s = "kept";
  return s + match (n) {
    case 0 => {
      try {
        if (n === 0) throw new Oops("inner");
        return "unreached";
      } catch (e) {
        return "caught " + e.why;
      } finally {
        console.log("finally ran");
      }
    },
    case 1 => {
      throw new Oops("outer " + "temp");
    },
    case _ => "plain",
  };
}

function main() throws Oops {
  console.log(describe(Shape.Circle(2.0)), describe(Shape.Circle(20.0)));
  console.log(describe(Shape.Label("ab")), describe(Shape.Label("x")), describe(Shape.Many(4)));
  console.log(nested(0, 0), nested(0, 5), nested(1, 0));
  console.log(risky(0), risky(2));
  try {
    console.log(risky(1));
  } catch (e) {
    console.log("error " + e.why);
  }
  const prefix = "p";
  match (prefix + "q") {
    case "pq" => {
      console.log("statement arm");
      return;
    },
    case _ => {
      console.log("no");
    },
  }
  console.log("after", prefix);
}
// expect: <circle 2> <big>
// expect: <long ababab> <xxx> <sum 10>
// expect: zero zero! zero 5! other
// expect: finally ran
// expect: keptcaught inner keptplain
// expect: error outer temp
// expect: statement arm
// expect: after p
// case: match_closure_arms
function apply(f: () => i64): i64 {
  return f();
}

function main() {
  const n = 1;
  const h = match (n) {
    case 1 => move () => n + 1,
    case _ => move () => n + 20,
  };
  console.log(apply(h));
}
// error: unions holding functions are not supported yet
// case: match_core
enum Color {
  Red,
  Green,
  Blue,
}

type Dir = "up" | "down";

function name(c: Color): string {
  return match (c) {
    case Color.Red => "red",
    case Color.Green | Color.Blue => "cool",
  };
}

function size(n: i64): string {
  return match (n) {
    case 0 => "none",
    case 1 | 2 => "few",
    case k if k < 0 => "negative " + k,
    case _ => "many",
  };
}

function flip(d: Dir): Dir {
  return match (d) {
    case "up" => "down",
    case "down" => "up",
  };
}

function main() {
  const b = true;
  const yes = match (b) {
    case true => 1,
    case false => 0,
  };
  console.log(name(Color.Red), name(Color.Blue), size(0), size(2), size(-3), size(9), flip("up"), yes);
  const word: string = "hi" + 1;
  match (word) {
    case "hi1" => console.log("matched", word),
    case w => console.log("other", w),
  };
  const small: u8 = 7;
  const label = match (small) {
    case 7 => "seven",
    case _ => "?",
  };
  const maybe: i64 | null = null;
  const m = match (maybe) {
    case null => -1,
    case v => v,
  };
  console.log(label, m);
}
// expect: red cool none few negative -3 many down 1
// expect: matched hi1
// expect: seven -1
// case: match_enum_bare
enum Color {
  Red,
  Green,
  Blue,
}

function name(c: Color): string {
  return match (c) {
    case Red => "red",
    case Green => "green",
    case Blue => "blue",
  };
}

function main() {
  console.log(name(Color.Red), name(Color.Green), name(Color.Blue));
}
// expect: red green blue
// case: match_enum_bare_ambiguous
enum Color {
  Red,
  Green,
}

enum Light {
  Red = 10,
  Off = 11,
}

function h(x: Color | Light): string {
  return match (x) {
    case Red => "red",
    case _ => "rest",
  };
}

function main() {
  console.log(h(Light.Red));
}
// error: 'Red' is a member of 'Color' and 'Light'; name which, as 'Color.Red'
// case: match_expected_enum
enum Res<T, E> {
  Ok(T),
  Err(E),
}

function f(n: i64): Res<i64, string> {
  return match (n) {
    case 0 => Res.Ok(1),
    case _ => Res.Err("x" + n),
  };
}

function show(r: Res<i64, string>): string {
  return match (r) {
    case Ok(v) => "ok " + v,
    case Err(e) => "err " + e,
  };
}

function main() {
  const n = 3;
  const r: Res<i64, string> = n |> Res.Ok(%);
  const blk: Res<i64, string> = match (n) {
    case 3 => {
      return Res.Ok(3);
    },
    case _ => Res.Err("b"),
  };
  console.log(show(f(0)), show(f(2)), show(r), show(blk));
}
// expect: ok 1 err x2 ok 3 ok 3
// case: match_guard_changes_place
type Box = { s: string; n: i64 };
function clear(b: Mut<Box | null>): boolean { b = null; return false; }
function main() {
  let x: Box | null = { s: "hello" + "1", n: 1 };
  const r = match (x) {
    case Some({ n }) if clear(x) => "cleared",
    case Some(b) => b.s,
    case None => "none",
  };
  console.log(r);
}
// error: cannot mutably lend 'x' while a match guard is reading 'x'
// case: match_guard_moves_other
type Box = { s: string };

export function take(b: Box): boolean {
  return b.s === "no";
}

function main() {
  const n = 2;
  const y: Box = { s: "a" + "b" };
  const r = match (n) {
    case 1 if take(y) => "taken",
    case _ => y.s,
  };
  console.log(r);
}
// error: 'y.s' can't be used here because 'y' was moved
// case: match_guard_moves_place
type Box = { s: string; n: i64 };
function eat(b: Box | null): boolean { return false; }
function main() {
  let x: Box | null = { s: "hello" + "1", n: 1 };
  const r = match (x) {
    case Some({ n }) if eat(x) => "ate",
    case Some(b) => b.s,
    case None => "none",
  };
  console.log(r);
}
// error: cannot move 'x' while a match guard is reading 'x'
// case: match_guard_not_cover
function main() {
  const n: i64 = 3;
  const x = match (n) {
    case k if k > 0 => 1,
  };
}
// error: this match doesn't cover every 'i64'
// case: match_guard_throws
class Oops {
  why: string;
  constructor(why: string) { this.why = why; }
}
type Box = { s: string; n: i64 };
function risky(n: i64): boolean throws Oops {
  if (n > 0) throw new Oops("boom");
  return false;
}
function main() {
  let x: Box | null = { s: "a" + "b", n: 1 };
  try {
    const r = match (x) {
      case Some({ n }) if risky(n) => "risky",
      case _ => "other",
    };
    console.log(r);
  } catch (e) {
    x = null;
    console.log("caught " + e.why);
  }
  console.log(x === null);
}
// expect: caught boom
// expect: true
// case: match_impossible
function main() {
  const n: i64 = 3;
  const x = match (n) {
    case "s" => 1,
    case _ => 2,
  };
}
// error: this pattern can never match a 'i64'
// case: match_missing_array
function count(xs: i64[]): i64 {
  return match (xs) {
    case [] => 0,
    case [_] => 1,
  };
}

function main() {
  console.log(count([]));
}
// error: this match doesn't cover every 'i64[]'; add 'case _ =>' for the rest
// case: match_missing_boolean
function f(b: boolean): i64 {
  return match (b) {
    case true => 1,
  };
}

function main() {}
// error: this match doesn't cover false; add 'case false =>', or 'case _ =>' for the rest
// case: match_missing_enum
enum Color {
  Red,
  Green,
  Blue,
}

function f(c: Color): i64 {
  return match (c) {
    case Color.Red => 1,
    case Color.Green => 2,
  };
}

function main() {}
// error: this match doesn't cover Color.Blue; add 'case Color.Blue =>', or 'case _ =>' for the rest
// case: match_missing_nested
enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Empty,
}

function f(s: Shape): i64 {
  return match (s) {
    case Circle(_) => 1,
    case Rect(1.0, _) => 2,
    case Empty => 3,
  };
}

function main() {}
// error: this match doesn't cover Shape.Rect(_, _)
// case: match_missing_none
enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Empty,
}

function f(o: string | null): i64 {
  return match (o) {
    case Some(x) => 1,
  };
}

function main() {}
// error: this match doesn't cover null
// case: match_missing_number
function main() {
  const n: i64 = 3;
  const x = match (n) {
    case 1 => "a",
  };
}
// error: this match doesn't cover every 'i64'; add 'case _ =>' for the rest
// case: match_missing_shape
type Shape = { kind: "circle"; r: f64 } | { kind: "rect"; w: f64; h: f64 };

function area(s: Shape): f64 {
  return match (s) {
    case { kind: "circle", r } => r,
  };
}

function main() {
  console.log(area({ kind: "circle", r: 1.0 }));
}
// error: this match doesn't cover { kind: "rect" }; add 'case { kind: "rect" } =>'
// case: match_missing_variant
enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Empty,
}

function f(s: Shape): i64 {
  return match (s) {
    case Circle(_) => 1,
    case Rect(_, _) => 2,
  };
}

function main() {}
// error: this match doesn't cover Shape.Empty; add 'case Shape.Empty =>', or 'case _ =>' for the rest
// case: match_mut_field
// expect: 6 t
// expect: 6 t
// A Mut field bound by a match pattern writes through to what it points at.
type R = { m: Mut<i64>; tag: string };
function all(): string {
  let x = 1;
  let r: R = { m: x, tag: "t" };
  const label = match (r) { case { m, tag } => { m += 5; return tag; } };
  return `${x} ${label}`;
}
function main() { console.log(all()); console.log(comptime all()); }
// case: match_non_null_lends
type Box = { s: string };
type W = { b: Box };
function main() {
  let x: W | null = { b: { s: "hello" + "1" } };
  match (x!) {
    case { b } => {
      x = null;
      console.log(b.s);
    },
  };
}
// error: cannot change 'x' while 'b' borrows 'x'
// case: match_object_getter
interface HasN { n: i64; }
class G {
  k: i64;
  constructor(k: i64) { this.k = k; }
  get n(): i64 { return this.k * 10; }
}
function f(x: HasN): string {
  return match (x) { case { n: 10 } => "ten", case { n } => "n" + n };
}
function main() { console.log(f(new G(1)), f(new G(2))); }
// error: object patterns reading a field a getter provides are not supported yet
// case: match_object_impossible
type Shape = { kind: "circle"; r: f64 } | { kind: "rect"; w: f64; h: f64 };

function main() {
  const s: Shape = { kind: "circle", r: 1.0 };
  const n = match (s) {
    case { radius } => 1,
    case _ => 0,
  };
  console.log(n);
}
// error: this pattern can never match
// case: match_object_interface
interface HasA {
  a: i64;
}

class K {
  a: i64;
  constructor(a: i64) {
    this.a = a;
  }
}

function f(x: HasA): string {
  return match (x) {
    case { a: 1 } => "one",
    case { a } => "a=" + a,
  };
}

function main() {
  console.log(f(new K(1)), f(new K(4)), f({ a: 1, b: true }));
}
// expect: one a=4 one
// case: match_object_param
type W = { a: i64; c: string };

function g(w: W): string {
  return match (w) {
    case { a: 1, c } => "one " + c,
    case _ => "other",
  };
}

function h(w: Ref<W>): string {
  return match (w) {
    case { a: 2 } => "two",
    case { c } => c,
  };
}

function main() {
  const w: W = { a: 1, c: "cc" };
  const v = { a: 2, c: "dd", extra: true };
  console.log(h(w), h(v), g(w), g(v));
}
// expect: cc two one cc other
// case: match_object_shapes
class Base {
  name: string;
  constructor(name: string) { this.name = name; }
}
class Kid extends Base {
  age: i64;
  constructor(name: string, age: i64) { super(name); this.age = age; }
}
class Other {
  name: string;
  id: i64;
  constructor(name: string, id: i64) { this.name = name; this.id = id; }
}
type V = { tag: "n"; v: i64 } | { tag: "s"; v: string } | { tag: "b"; v: boolean };
function kid(k: Ref<Kid>): string {
  return match (k) {
    case { name: "bob", age } => "bob " + age,
    case { name, age: 3 } => name + " three",
    case { name } => name,
  };
}
function either(x: Ref<Kid | Other>): string {
  return match (x) {
    case { age, name } => "kid " + name + age,
    case { id } => "other " + id,
  };
}
function names(x: Kid | Other): string {
  return match (x) {
    case { name } => name,
  };
}
function vv(x: Ref<V>): string {
  return match (x) {
    case { v: 1 } => "one",
    case { v: "s" } => "ess",
    case { v: true } => "yes",
    case { tag: "s", v } => "s" + v,
    case _ => "other",
  };
}
function opts(xs: Ref<(string | null)[]>): string {
  return match (xs) {
    case [Some(a), null] => "a then none " + a,
    case [Some(a), Some(b)] => a + b,
    case _ => "?",
  };
}
function main() {
  const k = new Kid("bob", 7);
  const j = new Kid("jo", 3);
  console.log(kid(k), kid(j));
  const e1: Kid | Other = new Kid("al", 5);
  const e2: Kid | Other = new Other("ot", 9);
  console.log(either(e1), either(e2));
  console.log(names(e1), names(e2));
  const a: V = { tag: "n", v: 1 };
  const b: V = { tag: "s", v: "s" };
  const c: V = { tag: "s", v: "zz" };
  const d: V = { tag: "b", v: false };
  console.log(vv(a), vv(b), vv(c), vv(d));
  const xs: (string | null)[] = ["x", null];
  const ys: (string | null)[] = ["x", "y"];
  console.log(opts(xs), opts(ys));
}
// expect: bob 7 jo three
// expect: kid al5 other 9
// expect: al ot
// expect: one ess szz other
// expect: a then none x xy
// case: match_objects
type Shape = { kind: "circle"; r: f64 } | { kind: "rect"; w: f64; h: f64 } | { kind: "label"; text: string };

class Point {
  x: i64;
  y: i64;
  constructor(x: i64, y: i64) {
    this.x = x;
    this.y = y;
  }
}

function area(s: Ref<Shape>): f64 {
  return match (s) {
    case { kind: "circle", r } => r * r * 3.0,
    case { kind: "rect", w, h } => w * h,
    case { kind: "label" } => 0.0,
  };
}

function name(s: Shape): string {
  return match (s) {
    case { kind: "label", text } => "label " + text,
    case { kind: "circle", r: 1.0 } => "unit circle",
    case _ => "other",
  };
}

function make(n: i64): Shape {
  if (n > 0) return { kind: "label", text: "made" + n };
  return { kind: "circle", r: 2.0 };
}

function where(p: Point): string {
  return match (p) {
    case { x: 0, y: 0 } => "origin",
    case { x: 0 } => "on y",
    case { y } if y > 5 => "high",
    case _ => "elsewhere",
  };
}

function sum(xs: i64[]): i64 {
  return match (xs) {
    case [] => 0,
    case [a] => a,
    case [a, b] => a + b,
    case [_, _, c] => c * 100,
    case _ => -1,
  };
}

function first(xs: Ref<string[]>): string {
  return match (xs) {
    case [a] => "one " + a,
    case [a, "x"] => "pair " + a,
    case _ => "many",
  };
}

function main() {
  const shapes: Shape[] = [{ kind: "circle", r: 1.0 }, { kind: "rect", w: 2.0, h: 3.0 }, { kind: "label", text: "hi" }];
  for (const s of shapes) console.log(area(s));
  const label: Shape = { kind: "label", text: "kept" };
  console.log(name({ kind: "label", text: "hi" }), name({ kind: "circle", r: 1.0 }), name({ kind: "rect", w: 1.0, h: 1.0 }));
  const kept = match (label) {
    case { kind: "label", text } => text,
    case _ => "none",
  };
  console.log(kept, area(label));
  const moved = match (make(3)) {
    case { kind: "label", text } => text,
    case _ => "none",
  };
  console.log(moved);
  console.log(where(new Point(0, 0)), where(new Point(0, 3)), where(new Point(1, 9)), where(new Point(1, 1)));
  console.log(sum([]), sum([4]), sum([4, 5]), sum([1, 2, 3]), sum([1, 2, 3, 4]));
  const words = ["a", "x"];
  console.log(first(["z"]), first(words), first(["q", "y"]), words.length);
  const taken = match (["p", "q"]) {
    case [a, b] => b + a,
    case _ => "",
  };
  console.log(taken);
}
// expect: 3
// expect: 6
// expect: 0
// expect: label hi unit circle other
// expect: kept 0
// expect: made3
// expect: origin on y high elsewhere
// expect: 0 4 9 300 -1
// expect: one z pair a many 2
// expect: qp
// case: match_on_length
function main() {
  const t = "a" + "-long";
  const s = match (t.length) {
    case 0 => "",
    case _ => t + "!",
  };
  const xs = [1, 2];
  console.log(s, match (xs.length) { case 2 => "two", case _ => "other" });
}
// expect: a-long! two
// case: match_place_usable
type P = { name: string };
enum Box {
  Has(P),
  No,
}

function main() {
  let b = Box.Has({ name: "n" + 1 });
  const x = match (b) {
    case Has(p) => p.name.length,
    case No => 0,
  };
  b = Box.No;
  console.log(x);
}
// expect: 2
// case: match_several_numbers
function f(x: i32 | u8): string {
  return match (x) {
    case 5 => "five",
    case _ => "other",
  };
}

function main() {
  const v: u8 = 5;
  console.log(f(v));
}
// error: a number can't be matched against 'i32 | u8', which holds several number types
// case: match_statement_return_value
function check(n: i64): string {
  match (n) {
    case 0 => {
      return "zero";
    },
    case _ => {},
  }
  return "fell through";
}

function main() {
  console.log(check(0));
}
// error: this match's value isn't used, so a 'return' in its arm can't give one
// case: match_variant_arity
enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Empty,
}

function f(s: Shape): i64 {
  return match (s) {
    case Circle(a, b) => 1,
    case _ => 2,
  };
}

function main() {}
// error: 'Shape.Circle' holds 1 value, so its pattern takes 1
// case: match_variants
enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Label(string),
  Empty,
}

enum Result<T, E> {
  Ok(T),
  Err(E),
}

type P = { name: string };

function area(s: Ref<Shape>): f64 {
  return match (s) {
    case Circle(r) => r * r * 3.0,
    case Shape.Rect(w, h) => w * h,
    case Label(_) | Empty => 0.0,
  };
}

function describe(s: Shape): string {
  return match (s) {
    case Circle(r) if r > 10.0 => "big circle",
    case Circle(_) => "circle",
    case Label(text) => "label " + text,
    case Rect(w, 0.0) => "flat",
    case Rect(_, _) => "rect",
    case Empty => "empty",
  };
}

function parse(s: string): Result<i64, string> {
  if (s === "1") return Result.Ok(1);
  return Result.Err("bad " + s);
}

function make(n: i64): Shape {
  return n > 0 ? Shape.Label("made" + n) : Shape.Empty;
}

function main() {
  const shapes = [Shape.Circle(1.0), Shape.Rect(2.0, 3.0), Shape.Label("x" + 1), Shape.Empty, Shape.Circle(20.0), Shape.Rect(5.0, 0.0)];
  let total = 0.0;
  for (const s of shapes) total += area(s);
  console.log(total);
  for (const s of shapes) console.log(describe(s.clone()));
  const r = parse("1");
  const e = parse("q");
  const shown = match (e) {
    case Ok(n) => "ok " + n,
    case Err(msg) => msg,
  };
  console.log(shown, match (r) { case Ok(n) => n, case Err(_) => -1 });
  const o: string | null = "here" + 1;
  const n: i64 | null = null;
  console.log(match (o) { case Some(text) => text, case None => "none" }, match (n) { case None => "empty", case Some(v) => "has" });
  const nested: Result<Shape, string> = Result.Ok(Shape.Label("deep" + 1));
  console.log(match (nested) { case Ok(Label(t)) => t, case Ok(_) => "other", case Err(m) => m });
  const owned = match (make(3)) { case Label(t) => t, case _ => "" };
  console.log(owned, match (make(0)) { case Empty => "nothing", case _ => "?" });
  const people: P[] = [{ name: "ann" + 1 }];
  const maybe: P | null = { name: "bo" + 2 };
  console.log(match (maybe) { case Some(p) => p.name, case None => "" }, maybe !== null);
}
// expect: 1209
// expect: circle
// expect: rect
// expect: label x1
// expect: empty
// expect: big circle
// expect: flat
// expect: bad q 1
// expect: here1 empty
// expect: deep1
// expect: made3 nothing
// expect: bo2 true
// case: match_variants_release
enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Label(string),
  Empty,
}

enum Result<T, E> {
  Ok(T),
  Err(E),
}

type P = { name: string };

function area(s: Ref<Shape>): f64 {
  return match (s) {
    case Circle(r) => r * r * 3.0,
    case Shape.Rect(w, h) => w * h,
    case Label(_) | Empty => 0.0,
  };
}

function describe(s: Shape): string {
  return match (s) {
    case Circle(r) if r > 10.0 => "big circle",
    case Circle(_) => "circle",
    case Label(text) => "label " + text,
    case Rect(w, 0.0) => "flat",
    case Rect(_, _) => "rect",
    case Empty => "empty",
  };
}

function parse(s: string): Result<i64, string> {
  if (s === "1") return Result.Ok(1);
  return Result.Err("bad " + s);
}

function make(n: i64): Shape {
  return n > 0 ? Shape.Label("made" + n) : Shape.Empty;
}

function main() {
  const shapes = [Shape.Circle(1.0), Shape.Rect(2.0, 3.0), Shape.Label("x" + 1), Shape.Empty, Shape.Circle(20.0), Shape.Rect(5.0, 0.0)];
  let total = 0.0;
  for (const s of shapes) total += area(s);
  console.log(total);
  for (const s of shapes) console.log(describe(s.clone()));
  const r = parse("1");
  const e = parse("q");
  const shown = match (e) {
    case Ok(n) => "ok " + n,
    case Err(msg) => msg,
  };
  console.log(shown, match (r) { case Ok(n) => n, case Err(_) => -1 });
  const o: string | null = "here" + 1;
  const n: i64 | null = null;
  console.log(match (o) { case Some(text) => text, case None => "none" }, match (n) { case None => "empty", case Some(v) => "has" });
  const nested: Result<Shape, string> = Result.Ok(Shape.Label("deep" + 1));
  console.log(match (nested) { case Ok(Label(t)) => t, case Ok(_) => "other", case Err(m) => m });
  const owned = match (make(3)) { case Label(t) => t, case _ => "" };
  console.log(owned, match (make(0)) { case Empty => "nothing", case _ => "?" });
  const people: P[] = [{ name: "ann" + 1 }];
  const maybe: P | null = { name: "bo" + 2 };
  console.log(match (maybe) { case Some(p) => p.name, case None => "" }, maybe !== null);
}
// mode: release
// expect: 1209
// expect: circle
// expect: rect
// expect: label x1
// expect: empty
// expect: big circle
// expect: flat
// expect: bad q 1
// expect: here1 empty
// expect: deep1
// expect: made3 nothing
// expect: bo2 true
// case: match_fresh_move_only
class Res {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() { console.log("drop", this.id); }
}

class ResB {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() { console.log("dropB", this.id); }
}

class Factory {
  get opt(): Res | null { return new Res(1); }
}

class DispBox {
  label: string;
  r: Res;
  constructor(label: string, r: Res) { this.label = label; this.r = r; }
  [Symbol.dispose]() { console.log("box_drop", this.label, this.r.id); }
}

type Multi = { tag: "a"; r: Res } | { tag: "b"; r: Res };

function makeSeed(n: i64): { n: i64 } { return { n }; }
function wrap(s: { n: i64 }): Res | null { return new Res(s.n); }
function makeNested(n: i64): { r: Res } | null { return { r: new Res(n) }; }
function makeNum(): i64 { return 5; }
function makeOptNum(): i64 | null { return 5; }
function makeEither(flag: boolean): Res | ResB | null { return flag ? new Res(6) : new ResB(60); }
function makeOpt(n: i64): Res | null { return new Res(n); }
function makeMulti(): Multi { return { tag: "a", r: new Res(9) }; }
function makeEmptyFixed(): FixedArray<Res, 0> { return []; }
function peek(x: Ref<Res | null>): Ref<Res | null> { return x; }

function run(): void {
  const r1 = match (new Factory().opt) {
    case Some(r) => r,
    case None => new Res(0),
  };
  console.log("get", r1.id);

  const r2 = match (makeSeed(2) |> wrap(%)) {
    case Some(r) => r,
    case None => new Res(0),
  };
  console.log("pipe", r2.id);

  const r3 = match (makeNested(3)!) {
    case { r } => r,
  };
  console.log("bang", r3.id);

  const r4 = match (new Res(4) as Res | null) {
    case Some(r) => r,
    case None => new Res(0),
  };
  console.log("as", r4.id);

  const u5 = match (makeNum() as i64 | Res) {
    case v => v,
  };
  console.log("widen", match (u5) { case 5 => "five", case _ => "other" });

  const u5b = match ((makeOptNum()!) as i64 | Res) {
    case v => v,
  };
  console.log("widen_bang", match (u5b) { case 5 => "five", case _ => "other" });

  const u6 = match (makeEither(true)) {
    case Some(v) => v,
    case None => new Res(0),
  };
  console.log("either", match (u6) { case { id } => id });

  const r7 = match (makeOpt(7)) {
    case Some(r) if r.id > 10 => new Res(99),
    case Some(r) => r,
    case None => new Res(0),
  };
  console.log("guard", r7.id);

  const g8 = match (makeOpt(12)) {
    case Some(r) if r.id > 10 => r.id,
    case _ => 0,
  };
  console.log("guard_hit", g8);

  const m9 = match (makeMulti()) {
    case { r } => r.id,
  };
  console.log("multi", m9);

  const kept: Res | null = new Res(10);
  const p10 = match (peek(kept)) {
    case Some(r) => r.id,
    case None => 0,
  };
  console.log("peek", p10);

  const s = "a" + "b";
  console.log("idx", match (s[0]) { case "a" => "ok", case _ => "no" });

  const box = { r: new Res(11) };
  const p11 = match (box |> %.r) {
    case { id } => id,
  };
  console.log("steady", p11);

  const dbLabel = match (new DispBox("hi" + "!", new Res(13))) {
    case { label, r } => `${label}:${r.id}`,
  };
  console.log("dispbox", dbLabel);

  const a1 = new Res(14);
  const b1 = new Res(15);
  const r14 = match (true ? a1 : b1) { case x => x };
  console.log("cond_move", r14.id);

  const a2 = new Res(16);
  const r16 = match (makeSeed(1) |> (%.n > 0 ? a2 : new Res(99))) { case x => x };
  console.log("pipe_move", r16.id);

  const a3 = new Res(17);
  const b3 = new Res(18);
  const r17 = match (match (true) { case true => a3, case false => b3 }) { case x => x };
  console.log("nested_move", r17.id);

  const emptyFixed = match (makeEmptyFixed()) { case x => x };
  console.log("fixed0", emptyFixed.length);
}

function main() {
  run();
}
// expect: get 1
// expect: pipe 2
// expect: bang 3
// expect: as 4
// expect: widen five
// expect: widen_bang five
// expect: either 6
// expect: guard 7
// expect: drop 12
// expect: guard_hit 12
// expect: drop 9
// expect: multi 9
// expect: peek 10
// expect: idx ok
// expect: steady 11
// expect: box_drop hi! 13
// expect: drop 13
// expect: dispbox hi!:13
// expect: cond_move 14
// expect: pipe_move 16
// expect: nested_move 17
// expect: fixed0 0
// expect: drop 17
// expect: drop 18
// expect: drop 16
// expect: drop 14
// expect: drop 15
// expect: drop 11
// expect: drop 10
// expect: drop 7
// expect: drop 6
// expect: drop 4
// expect: drop 3
// expect: drop 2
// expect: drop 1
// case: match_cond_move_only_rejects_reuse
class Res {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() {}
}
function main() {
  const a = new Res(1);
  const b = new Res(2);
  const r = match (true ? a : b) { case x => x };
  console.log(r.id, a.id);
}
// error: 'a.id' can't be used here because 'a' was moved
// case: match_nullish_ref_move_only_rejects
class Res {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() {}
}
function check(r: Ref<Res | null>): i64 {
  return match (r ?? new Res(0)) {
    case v => v.id,
  };
}
function main() {
  const x: Res | null = new Res(1);
  console.log(check(x));
}
// error: can't move a value out of a reference to it
// case: match_cond_dyn_move_only
class Res {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() { console.log("drop", this.id); }
}
class Plain {
  id: i64;
  constructor(id: i64) { this.id = id; }
}
function main() {
  const a = new Res(1);
  const b = new Plain(2);
  const got = match (true ? (a as unknown) : (b as unknown)) {
    case v => v,
  };
  console.log("ok", b.id, got instanceof Res);
}
// expect: ok 2 true
// expect: drop 1
// case: match_cond_dyn_move_only_rejects_reuse
class Res {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() {}
}
class Plain {
  id: i64;
  constructor(id: i64) { this.id = id; }
}
function main() {
  const a = new Res(1);
  const b = new Plain(2);
  const got = match (true ? (a as unknown) : (b as unknown)) {
    case v => v,
  };
  console.log(got instanceof Res, a.id);
}
// error: 'a.id' can't be used here because 'a' was moved
// case: match_mixed_union_keeps_copyable_branches
class Res {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() { console.log("drop", this.id); }
}
class Plain {
  id: i64;
  label: string;
  constructor(id: i64, label: string) { this.id = id; this.label = label; }
  pick(flag: boolean, a: Res): i64 {
    return match (flag ? a : this) { case { id } => id };
  }
}
function makeUnknown(n: i64): unknown { return new Res(n); }
function main() {
  const u: i64 | Res = 5;
  const n = match (true ? (u as i64) : 0) { case x => x };
  console.log("narrow", n, match (u) { case 5 => 5, case _ => 0 });

  const a = new Res(1);
  const b = new Plain(2, "hi" + "!");
  const id = match (true ? a : b) { case { id } => id };
  console.log("mixed", id, b.id, b.label, b.pick(false, new Res(3)));

  const a2 = new Res(4);
  const s = "hello" + "!";
  const gotStr = match (true ? a2 : s) { case _ => 1 };
  console.log("str", gotStr, s);

  const a3 = new Res(5);
  const b3 = new Plain(6, "world" + "!");
  const gotUnk = match (true ? (a3 as unknown) : (b3 as unknown)) { case v => v };
  console.log("unk_copy", b3.label, gotUnk instanceof Res);

  const u1: unknown = new Res(7);
  const u2: unknown = 2;
  const gotU = match (true ? u1 : u2) { case v => v instanceof Res };
  console.log("unk_cond", gotU);

  const u3: unknown = new Res(8);
  const gotNullish = match (u3 ?? 2) { case v => v instanceof Res };
  console.log("unk_nullish", gotNullish);

  const gUnk = match (makeUnknown(9)) {
    case v if v instanceof Res => 1,
    case _ => 0,
  };
  console.log("unk_guard", gUnk);
}
// expect: narrow 5 5
// expect: drop 1
// expect: drop 3
// expect: mixed 1 2 hi! 2
// expect: drop 4
// expect: str 1 hello!
// expect: unk_copy world! true
// expect: drop 7
// expect: unk_cond true
// expect: drop 8
// expect: unk_nullish true
// expect: drop 9
// expect: unk_guard 1
// expect: drop 5
// case: match_v5_edge_cases
interface HasId { id(): i64; }
class Res implements HasId {
  n: i64;
  constructor(n: i64) { this.n = n; }
  id(): i64 { return this.n; }
  [Symbol.dispose]() { console.log("drop", this.n); }
}
class Plain implements HasId {
  n: i64;
  constructor(n: i64) { this.n = n; }
  id(): i64 { return this.n; }
}
type Box = { a: string; r?: Res };
function pickRef(flag: boolean, r: Ref<string>): string | Res {
  return flag ? r : new Res(1);
}
function main() {
  const s = "hello" + "!";
  {
    const u = pickRef(true, s);
    console.log("ref", match (u) { case _ => 1 });
  }
  console.log("after_ref", s);

  const x1 = { a: "hi" + "!", extra: "drop_me" + "!" };
  const x2 = { a: "hi" + "!", extra: "drop_me" + "!" };
  const x3 = { a: "hi" + "!", extra: "drop_me" + "!" };
  const a1 = match (true ? x1 : new Res(2)) { case { a } => a, case _ => "" };
  const a2 = match (true ? x2 : 0) { case { a } => a, case _ => "" };
  const b: Box = x3;
  console.log("box", b.a, x1.extra, a1, a2);

  const d1: Dyn<HasId> = new Plain(3);
  const d2: Dyn<HasId> = new Plain(4);
  const did = match (true ? d1 : d2) { case v => v.id() };
  console.log("dyn", did);

  const optDyn: Dyn<HasId> | null = new Plain(7);
  const fbDyn: Dyn<HasId> = new Plain(8);
  const did2 = match ((optDyn satisfies Dyn<HasId> | null) ?? fbDyn) { case v => v.id() };
  console.log("dyn_nullish", did2);

  const optRes: Res | null = new Res(9);
  const gotRes = match ((optRes satisfies Res | null) ?? new Res(10)) { case v => v.n };
  console.log("res_nullish", gotRes);

  const optStr: string | null = "opt" + "!";
  const gotNullish = match (optStr ?? ("fb" + "!")) { case v => v };
  console.log("nullish", gotNullish, optStr);

  // Widening `as` on `??` LHS: Copy variable, literal, `as unknown`, projected struct, and unconsumed Dyn.
  const copyOpt: string | null = "hi" + "!";
  const w1 = (copyOpt as string | Res | null) ?? new Res(11);
  const w2 = (null as Res | null) ?? new Res(12);
  const unkRes: unknown = new Res(13);
  const s2 = "ok" + "!";
  const w3 = match ((s2 as unknown) ?? ("fb" + "!")) { case _ => 1 };
  const projSrc = { a: "keep" + "!", extra: "drop_me" + "!" };
  const w4 = (projSrc as Box | null) ?? { a: "fb" + "!" };
  const optDyn2: Dyn<HasId> | null = new Plain(14);
  const fbDyn2: Dyn<HasId> = new Plain(15);
  const w5 = match (optDyn2 ?? fbDyn2) { case v => v.id() };
  console.log("widened_nullish", w1 instanceof Res, w2 instanceof Res, unkRes instanceof Res, w3, s2, w4.a, w5);
}
// expect: ref 1
// expect: after_ref hello!
// expect: box hi! drop_me! hi! hi!
// expect: dyn 3
// expect: dyn_nullish 7
// expect: drop 9
// expect: res_nullish 9
// expect: nullish opt! opt!
// expect: widened_nullish false true true 1 ok! keep! 14
// expect: drop 13
// expect: drop 12
// case: match_fresh_nomove_borrow_rejects_escape
class Res {
  id: i64;
  s: string;
  constructor(id: i64, s: string) { this.id = id; this.s = s; }
  [Symbol.dispose]() {}
}
class DispBox {
  r: Res;
  constructor(r: Res) { this.r = r; }
  [Symbol.dispose]() {}
}
function main() {
  const fallback = new Res(0, "ok" + "!");
  let outer: Ref<Res> = fallback;
  match (new DispBox(new Res(1, "hello" + "!"))) {
    case { r } => { outer = r; },
  }
  console.log(outer.s);
}
// error: 'outer' can only be pointed at a variable
// case: match_fresh_nomove_borrow_rejects_push_escape
class Res {
  id: i64;
  s: string;
  constructor(id: i64, s: string) { this.id = id; this.s = s; }
  [Symbol.dispose]() {}
}
class DispBox {
  r: Res;
  constructor(r: Res) { this.r = r; }
  [Symbol.dispose]() {}
}
function main() {
  let arr: Ref<Res>[] = [];
  match (new DispBox(new Res(1, "hello" + "!"))) {
    case { r } => { arr.push(r); },
  }
  console.log(arr[0]!.s);
}
// error: matched value doesn't live long enough
// case: match_fresh_nomove_borrow_rejects_throw_escape
class Boom { msg: string; constructor(msg: string) { this.msg = msg; } }
class Res {
  id: i64;
  s: string;
  constructor(id: i64, s: string) { this.id = id; this.s = s; }
  [Symbol.dispose]() {}
}
class DispBox {
  r: Res;
  constructor(r: Res) { this.r = r; }
  [Symbol.dispose]() {}
}
function main() {
  let arr: Ref<Res>[] = [];
  try {
    match (new DispBox(new Res(1, "hello" + "!"))) {
      case { r } => { arr.push(r); throw new Boom("x"); },
    }
  } catch (_) {
    console.log(arr[0]!.s);
  }
}
// error: matched value doesn't live long enough
// case: match_fresh_nomove_with_ref_field_rejects_escape
class Res {
  id: i64;
  s: string;
  constructor(id: i64, s: string) { this.id = id; this.s = s; }
  [Symbol.dispose]() {}
}
type Multi = { tag: "a"; keep: Ref<string>; r: Res } | { tag: "b"; keep: Ref<string>; r: Res };
function makeMulti(keep: Ref<string>): Multi {
  return { tag: "a", keep, r: new Res(1, "dead" + "!") };
}
function main() {
  const alive = "alive" + "!";
  let arr: Ref<Res>[] = [];
  match (makeMulti(alive)) {
    case { r } => { arr.push(r); },
  }
  console.log(arr[0]!.s);
}
// error: matched value doesn't live long enough
// case: match_range
function size(n: i64): string {
  return match (n) {
    case 0..=9 => "digit",
    case -9..=-1 => "negative digit",
    case 10..=99 => "two digits",
    case _ => "other",
  };
}

function kind(c: string): string {
  return match (c) {
    case 'a'..='z' => "lower",
    case 'A'..='Z' => "upper",
    case '0'..='9' => "digit",
    case '\u{1F600}'..='\u{1F64F}' => "emoticon",
    case _ => "other",
  };
}

function main() {
  for (const n of [0, 9, 10, 99, 100, -1, -9, -10]) console.log(n, size(n));
  for (const c of ["a", "q", "Z", "5", "ab", "", "é", "😀"]) console.log(`[${c}]`, kind(c));
}
// expect: 0 digit
// expect: 9 digit
// expect: 10 two digits
// expect: 99 two digits
// expect: 100 other
// expect: -1 negative digit
// expect: -9 negative digit
// expect: -10 other
// expect: [a] lower
// expect: [q] lower
// expect: [Z] upper
// expect: [5] digit
// expect: [ab] other
// expect: [] other
// expect: [é] other
// expect: [😀] emoticon
// case: match_range_exhaustive
function byte(b: u8): string {
  return match (b) {
    case 0..=127 => "ascii",
    case 128..=191 => "continuation",
    case 192..=255 => "lead",
  };
}

function sign(n: i8): string {
  return match (n) {
    case -128..=-1 => "negative",
    case 0 => "zero",
    case 1..=127 => "positive",
  };
}

function maybe(n: i64 | null): string {
  return match (n) {
    case null => "none",
    case 1..=5 => "few",
    case _ => "many",
  };
}

function main() {
  const bytes: u8[] = [65, 128, 200, 255];
  for (const b of bytes) console.log(byte(b));
  const signs: i8[] = [-128, 0, 127];
  for (const n of signs) console.log(sign(n));
  console.log(maybe(null), maybe(3), maybe(9));
}
// expect: ascii
// expect: continuation
// expect: lead
// expect: lead
// expect: negative
// expect: zero
// expect: positive
// expect: none few many
// case: match_range_missing
function f(n: u8): string {
  return match (n) {
    case 0..=99 => "small",
    case 150 => "middle",
    case 200..=255 => "big",
  };
}

function main() {
  console.log(f(1));
}
// error: this match doesn't cover 100..=149; add 'case 100..=149 =>', or 'case _ =>' for the rest
// case: match_range_missing_end
function f(n: i64): string {
  return match (n) {
    case -9223372036854775808..=0 => "low",
  };
}

function main() {
  console.log(f(1));
}
// error: this match doesn't cover 1..=9223372036854775807
// case: match_range_empty
function f(n: i64): string {
  return match (n) {
    case 9..=0 => "never",
    case _ => "other",
  };
}

function main() {
  console.log(f(1));
}
// error: this range matches nothing, since its start is above its end
// case: match_range_too_wide
function f(n: u8): string {
  return match (n) {
    case 0..=300 => "any",
    case _ => "other",
  };
}

function main() {
  console.log(f(1));
}
// error: this range reaches past what a 'u8' holds, 0..=255
// case: match_range_mixed_ends
function f(n: i64): string {
  return match (n) {
    case 0..='z' => "odd",
    case _ => "other",
  };
}

function main() {
  console.log(f(1));
}
// error: each end of this range must be an integer, as in 0..=9
// case: match_range_long_character
function f(c: string): string {
  return match (c) {
    case 'a'..='zz' => "odd",
    case _ => "other",
  };
}

function main() {
  console.log(f("a"));
}
// error: each end of this range must be a string of one character, as in 'a'..='z'
// case: match_range_wrong_type
function f(c: string): string {
  return match (c) {
    case 0..=9 => "digit",
    case _ => "other",
  };
}

function main() {
  console.log(f("a"));
}
// error: this pattern can never match a 'string'
// case: match_template
function route(line: string): string {
  return match (line) {
    case `get /users/${id}` => "user " + id,
    case `get ${path}` => "get " + path,
    case `${verb} ${path}?${query}` => verb + " " + path + " with " + query,
    case `${name}.fsh` => "source " + name,
    case `ping` => "pong",
    case _ => "unknown",
  };
}

function prefixed(s: string | null): string {
  return match (s) {
    case null => "nothing",
    case `#${_}` => "comment",
    case _ => "text",
  };
}

function main() {
  for (const line of ["get /users/7", "get /", "get ", "put /a?x=1", "main.fsh", ".fsh", "ping", "pings", "naïve 😀?ü"]) {
    console.log(`[${route(line)}]`);
  }
  console.log(prefixed(null), prefixed("#x"), prefixed("x"));
}
// expect: [user 7]
// expect: [get /]
// expect: [get ]
// expect: [put /a with x=1]
// expect: [source main]
// expect: [source ]
// expect: [pong]
// expect: [unknown]
// expect: [naïve 😀 with ü]
// expect: nothing comment text
// case: match_template_owned
function tail(words: string[]): string[] {
  let out: string[] = [];
  for (const w of words) {
    const t = match (w) {
      case `re${rest}` => rest,
      case _ => w,
    };
    out.push(t);
  }
  return out;
}

function main() {
  console.log(tail(["redo", "make", "re"]).join(","));
}
// expect: do,make,
// case: match_template_adjacent
function f(s: string): string {
  return match (s) {
    case `${a}${b}` => a + b,
    case _ => "",
  };
}

function main() {
  console.log(f("ab"));
}
// error: two holes in a template pattern need text between them
// case: match_template_hole
function f(s: string): string {
  return match (s) {
    case `get ${s.length}` => "odd",
    case _ => "",
  };
}

function main() {
  console.log(f("ab"));
}
// error: a template pattern's holes are names or '_'
// case: match_template_not_string
function f(n: i64): string {
  return match (n) {
    case `${x}` => x,
    case _ => "",
  };
}

function main() {
  console.log(f(1));
}
// error: this pattern can never match a 'i64'
// case: match_template_cover
function f(s: string): string {
  return match (s) {
    case `${x}` => x,
  };
}

function main() {
  console.log(f("ab"));
}
// error: this match doesn't cover every 'string'
// case: match_class_patterns
class Circle {
  radius: f64;
  constructor(radius: f64) { this.radius = radius; }
}
class Rect {
  w: f64;
  h: f64;
  constructor(w: f64, h: f64) { this.w = w; this.h = h; }
}
class Dot {
  constructor() {}
}
type Shape = Circle | Rect | Dot;

function area(s: Ref<Shape>): f64 {
  return match (s) {
    case Circle({ radius }) => 3.0 * radius * radius,
    case Rect({ w, h: 1.0 }) => w,
    case Rect({ w, h }) => w * h,
    case Dot() => 0.0,
  };
}

function name(s: Shape): string {
  return match (s) {
    case Circle({ radius: 1.0 }) => "unit circle",
    case Circle(_) => "circle",
    case Rect({}) => "rect",
    case _ => "other",
  };
}

function main() {
  const shapes: Shape[] = [new Circle(2.0), new Rect(3.0, 1.0), new Rect(2.0, 5.0), new Dot()];
  for (const s of shapes) console.log(area(s));
  console.log(name(new Circle(1.0)), name(new Circle(3.0)), name(new Rect(1.0, 1.0)), name(new Dot()));
}
// expect: 12
// expect: 3
// expect: 10
// expect: 0
// expect: unit circle circle rect other
// case: match_class_missing
class Circle {
  radius: f64;
  constructor(radius: f64) { this.radius = radius; }
}
class Rect {
  w: f64;
  constructor(w: f64) { this.w = w; }
}

function f(s: Circle | Rect): string {
  return match (s) {
    case Circle({ radius }) => "circle " + radius,
  };
}

function main() {
  console.log(f(new Circle(1.0)));
}
// error: this match doesn't cover Rect(); add 'case Rect() =>'
// case: match_class_not_member
class Circle {
  radius: f64;
  constructor(radius: f64) { this.radius = radius; }
}
class Rect {
  w: f64;
  constructor(w: f64) { this.w = w; }
}

function f(s: Circle): string {
  return match (s) {
    case Rect({ w }) => "rect",
    case _ => "other",
  };
}

function main() {
  console.log(f(new Circle(1.0)));
}
// error: this pattern can never match a 'Circle'
// case: match_class_two_args
class Circle {
  radius: f64;
  constructor(radius: f64) { this.radius = radius; }
}

function f(s: Circle | null): string {
  return match (s) {
    case Circle(r, q) => "circle",
    case _ => "other",
  };
}

function main() {
  console.log(f(new Circle(1.0)));
}
// error: a class pattern takes the fields it tests as one object pattern
// case: match_type_patterns
function show(v: i64 | string | boolean): string {
  return match (v) {
    case n: i64 => "number " + (n + 1),
    case s: string => "text " + s.length,
    case _: boolean => "flag",
  };
}

function maybe(v: string | f64 | null): string {
  return match (v) {
    case null => "none",
    case x: f64 => "float " + x,
    case s: string => s,
  };
}

function wide(v: Ref<i64 | string | boolean>): string {
  return match (v) {
    case x: i64 | boolean => "scalar",
    case s: string => "text " + s,
  };
}

function main() {
  console.log(show(41), show("abc"), show(true));
  console.log(maybe(null), maybe(1.5), maybe("hi"));
  const a: i64 | string | boolean = false;
  const b: i64 | string | boolean = "s";
  console.log(wide(a), wide(b));
}
// expect: number 42 text 3 flag
// expect: none float 1.5 hi
// expect: scalar text s
// case: match_type_patterns_owned
function names(xs: (string | i64)[]): string[] {
  let out: string[] = [];
  for (const x of xs) {
    const name = match (x) {
      case s: string => s,
      case n: i64 => `#${n}`,
    };
    out.push(name);
  }
  return out;
}

function main() {
  console.log(names(["a", 2, "c"]).join(","));
}
// expect: a,#2,c
// case: match_type_patterns_missing
function f(v: i64 | string | boolean): string {
  return match (v) {
    case n: i64 => "number",
    case s: string => "text",
  };
}

function main() {
  console.log(f(1));
}
// error: this match doesn't cover true; add 'case true =>', or 'case _ =>' for the rest
// case: match_type_patterns_never
function f(v: i64 | string): string {
  return match (v) {
    case b: boolean => "flag",
    case _ => "other",
  };
}

function main() {
  console.log(f(1));
}
// error: this pattern can never match a
// case: match_at_bindings
function status(code: i64): string {
  return match (code) {
    case c @ 200..=299 => "ok " + c,
    case c @ (301 | 302) => "moved " + c,
    case c @ 400..=499 => "client error " + c,
    case c => "other " + c,
  };
}

type Pair = { a: i64; b: i64 };

function pair(p: Pair): string {
  return match (p) {
    case whole @ { a: 0, b } => "zero first, b " + b + ", sum " + (whole.a + whole.b),
    case { a, b } => "" + a + b,
  };
}

function word(w: string): string {
  return match (w) {
    case s @ `re${_}` => "again: " + s,
    case s @ 'a'..='z' => "letter: " + s,
    case s => "word: " + s,
  };
}

function main() {
  for (const c of [204, 302, 404, 500]) console.log(status(c));
  console.log(pair({ a: 0, b: 5 }), pair({ a: 1, b: 2 }));
  console.log(word("redo"), word("q"), word("go"));
}
// expect: ok 204
// expect: moved 302
// expect: client error 404
// expect: other 500
// expect: zero first, b 5, sum 5 12
// expect: again: redo letter: q word: go
// case: match_at_moves_twice
type Named = { name: string; id: i64 };

function make(): Named {
  return { name: "a", id: 1 };
}

function f(): string {
  return match (make()) {
    case whole @ { name } => name,
  };
}

function main() {
  console.log(f());
}
// error: isn't Copy, so it can't be bound by '@' and by names inside the pattern both
// case: match_matches_expression
type Event = { kind: "click"; x: i64; y: i64 } | { kind: "key"; code: string };

function describe(e: Ref<Event>): string {
  if (e matches { kind: "click", x, y }) {
    if (x < 0) return "offscreen";
    return "click at " + x + "," + y;
  } else if (e matches { kind: "key", code: "Enter" }) {
    return "enter";
  }
  return "other";
}

function count(xs: (i64 | null)[]): i64 {
  let n = 0;
  for (const x of xs) {
    if (x matches Some(v)) {
      if (v > 100) break;
      n += v;
    }
  }
  return n;
}

function main() {
  const events: Event[] = [{ kind: "click", x: 1, y: 2 }, { kind: "click", x: -1, y: 0 }, { kind: "key", code: "Enter" }, { kind: "key", code: "a" }];
  for (const e of events) console.log(describe(e));
  console.log(count([1, null, 2, 500, 3]));
  const n: i64 = 404;
  const big = n matches 400..=499;
  const word: string = "abc";
  console.log(big, n matches 0, word matches 'a'..='z', [1, 2] matches [_, 2]);
}
// expect: click at 1,2
// expect: offscreen
// expect: enter
// expect: other
// expect: 3
// expect: true false false true
// case: match_matches_borrows
type Named = { name: string; tags: string[] };

function main() {
  let n: Named = { name: "a", tags: ["x"] };
  if (n matches { name, tags: [only] }) {
    console.log(name, only);
  }
  n.name = "b";
  console.log(n.name);
}
// expect: a x
// expect: b
// case: match_matches_binding_outside_if
function main() {
  const v: i64 | null = 3;
  const ok = v matches Some(x);
  console.log(ok);
}
// error: a 'matches' pattern can bind names only as the whole condition of an 'if'
// case: match_matches_binding_scope
function main() {
  const v: i64 | null = 3;
  if (v matches Some(x)) console.log(x);
  console.log(x);
}
// error: cannot find name 'x'
// case: match_alternatives_bind
enum Shape {
  Circle(f64),
  Square(f64),
  Rect(f64, f64),
  Label(string),
  Note(string),
}

type Tagged = { kind: "c"; r: i64 } | { kind: "s"; r: i64 } | { kind: "t"; w: i64 };

function size(s: Ref<Shape>): f64 {
  return match (s) {
    case Circle(r) | Square(r) => r,
    case Rect(w, _) => w,
    case Label(_) | Note(_) => 0.0,
  };
}

function text(s: Shape): string {
  return match (s) {
    case Label(t) | Note(t) => t,
    case _ => "-",
  };
}

function width(t: Tagged): i64 {
  return match (t) {
    case { kind: "c", r } | { kind: "s", r } => r,
    case { kind: "t", w } => w * 10,
  };
}

function main() {
  console.log(size(Shape.Circle(1.5)), size(Shape.Square(2.5)), size(Shape.Rect(3.0, 4.0)));
  console.log(text(Shape.Label("la" + "bel")), text(Shape.Note("no" + "te")), text(Shape.Circle(1.0)));
  const notes = [Shape.Note("k" + 1), Shape.Label("kept" + 2)];
  for (const n of notes) {
    match (n) {
      case Label(t) | Note(t) if t.length > 4 => console.log("long", t),
      case Label(t) | Note(t) => console.log("short", t),
      case _ => {},
    }
  }
  console.log(width({ kind: "c", r: 1 }), width({ kind: "s", r: 2 }), width({ kind: "t", w: 3 }));
  const tag: Tagged = { kind: "s", r: 7 };
  if (tag matches { kind: "c", r } | { kind: "s", r }) console.log("round", r);
  for (let i = 0; i < 3; i++) {
    const taken = match (make(i)) {
      case Label(t) | Note(t) => t,
      case Circle(r) | Square(r) => `${r}`,
      case _ => "rect",
    };
    console.log(taken);
  }
}

function make(i: i64): Shape {
  if (i === 0) return Shape.Note("moved" + i);
  if (i === 1) return Shape.Square(0.5);
  return Shape.Rect(1.0, 2.0);
}
// expect: 1.5 2.5 3
// expect: label note -
// expect: short k1
// expect: long kept2
// expect: 1 2 30
// expect: round 7
// expect: moved0
// expect: 0.5
// expect: rect
// case: match_alternatives_missing_name
enum Shape {
  Circle(f64),
  Square(f64),
}

function size(s: Shape): f64 {
  return match (s) {
    case Circle(r) | Square(_) => 1.0,
  };
}

function main() {
  console.log(size(Shape.Circle(1.0)));
}
// error: this alternative doesn't bind 'r', which the first does
// case: match_alternatives_extra_name
enum Shape {
  Circle(f64),
  Square(f64),
}

function size(s: Shape): f64 {
  return match (s) {
    case Circle(_) | Square(r) => r,
  };
}

function main() {
  console.log(size(Shape.Circle(1.0)));
}
// error: 'r' isn't bound by the first alternative
// case: match_alternatives_other_type
enum Value {
  Int(i64),
  Text(string),
}

function show(v: Value): string {
  return match (v) {
    case Int(x) | Text(x) => `${x}`,
  };
}

function main() {
  console.log(show(Value.Int(1)));
}
// error: here but a 'i64' in the first alternative
// case: match_object_rest
type Event = { kind: "move"; x: i64; y: i64; by: string } | { kind: "quit"; code: i64 };

class Point {
  x: i64;
  y: i64;
  label: string;
  private seen: i64;
  constructor(x: i64, y: i64, label: string) {
    this.x = x;
    this.y = y;
    this.label = label;
    this.seen = 0;
  }
}

function describe(e: Event): string {
  return match (e) {
    case { kind: "move", x, ...others } => `${x} ${others.y} ${others.by}`,
    case { kind: "quit", ...others } => `quit ${others.code}`,
  };
}

function make(i: i64): Event {
  if (i === 0) return { kind: "move", x: 1, y: 2, by: "made" + i };
  return { kind: "quit", code: i };
}

function main() {
  console.log(describe({ kind: "move", x: 3, y: 4, by: "me" + 1 }));
  console.log(describe({ kind: "quit", code: 9 }));
  for (let i = 0; i < 2; i++) {
    const by = match (make(i)) {
      case { kind: "move", ...rest } if rest.x > 5 => "far",
      case { kind: "move", ...rest } => rest.by,
      case { kind: "quit", ...rest } => `code ${rest.code}`,
    };
    console.log(by);
  }
  for (let i = 0; i < 1; i++) {
    match (make(i)) {
      case { kind: "move", x, ...rest } => {
        const kept = rest;
        console.log(x, kept.y, kept.by);
      },
      case _ => {},
    }
  }
  const p = new Point(5, 6, "pt" + 1);
  match (p) {
    case { x, ...more } => console.log(x, more.y, more.label),
  }
}
// expect: 3 4 me1
// expect: quit 9
// expect: made0
// expect: code 1
// expect: 1 2 made0
// expect: 5 6 pt1
// case: match_object_rest_several_shapes
type Ev = { kind: "a"; n: i64 } | { kind: "b"; n: i64 };

function count(e: Ev): i64 {
  return match (e) {
    case { n, ...more } => n,
  };
}

function main() {
  console.log(count({ kind: "a", n: 1 }));
}
// error: '...' takes the other fields of one shape, and this pattern can match several
// case: match_regex
function who(s: string): string {
  return match (s) {
    case /^(?<user>\w+)@(?<host>[\w.]+)$/ => user + " at " + host,
    case /^\d+$/ => "number",
    case /^hello$/i => "greeting",
    case _ => "other",
  };
}

function main() {
  for (const s of ["ann@example.com", "42", "HeLLo", "hi there", "@x"]) console.log(who(s));
}
// expect: ann at example.com
// expect: number
// expect: greeting
// expect: other
// expect: other
// case: match_regex_optional
function pair(s: string): string {
  return match (s) {
    case /^(?<key>\w+)(?:=(?<value>\w*))?$/ => `${key}:${value ?? "none"}`,
    case _ => "bad",
  };
}

function digit(s: string): string {
  return match (s) {
    case /^(?:(?<d>\d)x|y(?<d>\d))$/ => d ?? "?",
    case _ => "-",
  };
}

function main() {
  console.log(pair("a=1"), pair("b"), pair("c="), pair("=d"));
  console.log(digit("1x"), digit("y2"), digit("yx"));
}
// expect: a:1 b:none c: bad
// expect: 1 2 -
// case: match_regex_union
function kind(v: string | i64 | null): string {
  return match (v) {
    case null => "nothing",
    case /^(?<first>\w)/ => "word starting " + first,
    case n: i64 => `number ${n}`,
    case _ => "text",
  };
}

function main() {
  console.log(kind(null), "|", kind("fish"), "|", kind(7), "|", kind(" "));
}
// expect: nothing | word starting f | number 7 | text
// case: match_regex_guard_or
function size(s: string): string {
  return match (s) {
    case /^(?<n>\d+)$/ if n.length > 2 => "long " + n,
    case /^(?<n>\d+)$/ => "short " + n,
    case /^a(?<x>\d)$/ | /^b(?<x>\d)$/ => "tagged " + x,
    case _ => "none",
  };
}

function main() {
  for (const s of ["12345", "12", "a1", "b2", "c3"]) console.log(size(s));
}
// expect: long 12345
// expect: short 12
// expect: tagged 1
// expect: tagged 2
// expect: none
// case: match_regex_owned
function users(lines: string[]): string[] {
  let out: string[] = [];
  for (const line of lines) {
    const u = match (line) {
      case /^(?<name>[a-z]+)@/ => name,
      case _ => "?",
    };
    out.push(u);
  }
  return out;
}

function main() {
  console.log(users(["ann@a", "bob@b", "nope"]).join(","));
}
// expect: ann,bob,?
// case: match_regex_escapes
function f(s: string): string {
  return match (s) {
    case /^\(?<x>[(?<y>)]$/ => "literal",
    case _ => "no",
  };
}

function main() {
  console.log(f("(<x>y"), f("<x>)"), f("x"));
}
// expect: literal literal no
// case: match_regex_not_string
function f(n: i64): string {
  return match (n) {
    case /^(?<x>\d+)$/ => x,
    case _ => "",
  };
}

function main() {
  console.log(f(1));
}
// error: this pattern can never match a 'i64'
// case: match_regex_cover
function f(s: string): string {
  return match (s) {
    case /(?<x>.*)/ => x,
  };
}

function main() {
  console.log(f("ab"));
}
// error: this match doesn't cover every 'string'
// case: match_regex_comptime
function f(s: string): string {
  return match (s) {
    case /^a/ => "a",
    case _ => "other",
  };
}

function main() {
  console.log(comptime f("abc"));
}
// error: regex patterns in a match aren't supported in comptime code yet
// case: match_tuple_patterns
// A tuple pattern tests and binds each element by position.
function where(p: [i64, i64]): string {
  return match (p) {
    case [0, 0] => "origin",
    case [0, y] => "on y at " + y,
    case [x, 0] => "on x at " + x,
    case [, y] => "off axis, y " + y,
  };
}
function nested(t: [[i64, i64], boolean]): i64 {
  return match (t) {
    case [[0, y], true] => y,
    case [[x, _], true] => x,
    case [_, false] => -1,
  };
}
function maybe(o: [i64, string] | null): string {
  return match (o) {
    case [1, s] => "one " + s,
    case [_, s] => "other " + s,
    case null => "none",
  };
}
function sized(t: [i64] | [i64, i64]): i64 {
  return match (t) {
    case [a] => a,
    case [a, b] => a + b,
  };
}
function main() {
  console.log(where([0, 0]), "|", where([0, 4]), "|", where([3, 0]), "|", where([1, 2]));
  console.log(nested([[0, 5], true]), nested([[7, 5], true]), nested([[7, 5], false]));
  console.log(maybe([1, "a" + 1]), "|", maybe([2, "b" + 2]), "|", maybe(null));
  console.log(sized([4]), sized([4, 5]));
  const owned: [string, i64] = ["s" + 1, 2];
  match (owned) {
    case [s, n] => console.log(s, n),
  }
}
// expect: origin | on y at 4 | on x at 3 | off axis, y 2
// expect: 5 7 -1
// expect: one a1 | other b2 | none
// expect: 4 9
// expect: s1 2
// case: match_tuple_exhaustive
// Every combination of the elements covered needs no catch-all.
function both(t: [boolean, boolean]): string {
  return match (t) {
    case [true, true] => "tt",
    case [true, false] => "tf",
    case [false, _] => "f",
  };
}
function main() {
  console.log(both([true, true]), both([true, false]), both([false, true]));
}
// expect: tt tf f
// case: match_tuple_missing
function both(t: [boolean, boolean]): string {
  return match (t) {
    case [false, _] => "f",
    case [true, true] => "tt",
  };
}
function main() {
  console.log(both([true, true]));
}
// error: this match doesn't cover [true, false]; add 'case [true, false] =>', or 'case _ =>' for the rest
// case: match_tuple_length
function f(t: [i64, i64]): i64 {
  return match (t) {
    case [a, b, c] => a,
    case _ => 0,
  };
}
function main() {
  console.log(f([1, 2]));
}
// error: this pattern can never match a '[i64, i64]'
// case: match_undefined
// 'undefined' is the absent value, as 'null' is, not a name to bind.
// expect: some none none some
// expect: none none a some
// expect: on off 7
function plain(s: string | undefined): string {
  return match (s) { case undefined => "none", case _ => "some" };
}
function nullable(s: string | null): string {
  return match (s) { case undefined => "none", case x: string => x.clone() };
}
function either(s: string | null | undefined): string {
  return match (s) { case null | undefined => "none", case "a" => "a", case _ => "some" };
}
function guarded(n: i64 | undefined, on: boolean): string {
  return match (n) {
    case undefined if (on) => "on",
    case undefined => "off",
    case n: i64 => `${n}`,
  };
}
function main() {
  console.log(plain("x"), plain(undefined), nullable(null), nullable("some"));
  console.log(either(null), either(undefined), either("a"), either("x"));
  console.log(guarded(undefined, true), guarded(undefined, false), guarded(7, true));
}
// case: match_undefined_nested
// expect: both a b none
// expect: one first second rest
// expect: u1 a2
// expect: H- H4 B- B+
type Part = { a?: string; b: i64 | undefined };
enum Held { Has(i64 | undefined), Both(string | undefined, i64) }
function fields(p: Part): string {
  return match (p) {
    case { a: undefined, b: undefined } => "both",
    case { a: undefined } => "a",
    case { b: undefined } => "b",
    case _ => "none",
  };
}
function items(xs: (i64 | undefined)[]): string {
  return match (xs) {
    case [undefined] => "one",
    case [undefined, _] => "first",
    case [_, undefined] => "second",
    case _ => "rest",
  };
}
function tuple(t: [string | undefined, i64]): string {
  return match (t) { case [undefined, n] => `u${n}`, case [s: string, n] => `${s}${n}` };
}
function variant(h: Held): string {
  return match (h) {
    case Has(undefined) => "H-",
    case Has(n: i64) => `H${n}`,
    case Both(undefined, _) => "B-",
    case Both(_, _) => "B+",
  };
}
function main() {
  console.log(fields({ b: undefined }), fields({ b: 1 }), fields({ a: "x", b: undefined }), fields({ a: "x", b: 1 }));
  console.log(items([undefined]), items([undefined, 1]), items([1, undefined]), items([1, 2]));
  console.log(tuple([undefined, 1]), tuple(["a", 2]));
  console.log(variant(Held.Has(undefined)), variant(Held.Has(4)), variant(Held.Both(undefined, 1)), variant(Held.Both("x", 1)));
}
// case: match_undefined_missing
// error: this match doesn't cover every 'null | string'; add 'case _ =>' for the rest
function f(s: string | undefined): string {
  return match (s) { case undefined => "none" };
}
function main() {
  console.log(f("x"));
}
// case: match_undefined_never
// error: this pattern can never match a 'string'
function f(s: string): string {
  return match (s) { case undefined => "none", case _ => "some" };
}
function main() {
  console.log(f("x"));
}
// case: match_undefined_shorthand
// A field called 'undefined' is bound under another name, as '{ undefined: value }'.
// error: expected ':', found '}'
function f(o: { undefined: i64 }): i64 {
  return match (o) { case { undefined } => 1 };
}
function main() {
  console.log(f({ undefined: 1 }));
}
// case: nested_patterns_over_a_large_recursive_union
// A pattern inside a pattern looks among a recursive union's members wherever its shapes keep it,
// while compiling as at run time.
// expect: none leaf4 deep5 in3 none
// expect: none leaf4 deep5 in3 none
type Big = { a: i64; b: i64; c: i64; d: i64; e: i64; next: Shape | null };
type Flat = { a: i64; b: i64; c: i64; d: i64 };
type Link = { a: i64; c: i64; next: Shape | null };
type Shape = Big | Flat | Link;
function flat(): Shape {
  return { a: 1, b: 2, c: 6, d: 4 };
}
function big(next: Shape | null): Shape {
  return { a: 1, b: 2, c: 6, d: 4, e: 5, next };
}
function made(i: i64): Shape {
  if (i === 0) return flat();
  if (i === 1) return { a: 1, c: 3, next: flat() };
  if (i === 2) return big({ a: 7, c: 5, next: null });
  if (i === 3) return { a: 1, c: 3, next: big(flat()) };
  const link: Link = { a: 1, c: 3, next: null };
  return link;
}
function told(s: Ref<Shape>): string {
  return match (s) {
    case { c: 6, next: { next: null, c } } => `deep${c}`,
    case { c, next: { e: 5 } } => `in${c}`,
    case { next: { d } } => `leaf${d}`,
    case _ => "none",
  };
}
function all(from: i64): string {
  let out = "";
  for (let i = from; i < 5; i++) out += `${told(made(i))} `;
  return out.trimEnd();
}
function main(): void {
  console.log(comptime all(0));
  console.log(all((process.argv.length as i64) - (process.argv.length as i64)));
}

// case: nested_tag_of_a_boxed_member_matched
// A tag inside a nested pattern picks among all of the members, whichever are stored in a block.
// expect: hit5 none
// expect: hit5 none
type Wide = {
  k: "wide";
  a: i64;
  b: i64;
  c: i64;
  d: i64;
  e: i64;
  next: Pair | null;
};
type Slim = { k: "slim"; a: i64; next: Pair | null };
type Pair = Wide | Slim;
function made(next: Pair | null): Pair {
  return { k: "slim", a: 1, next };
}
function told(p: Ref<Pair>): string {
  return match (p) {
    case { k: "slim", next: { k: "wide", e } } => `hit${e}`,
    case _ => "none",
  };
}
function all(): string {
  const hit = made({ k: "wide", a: 1, b: 2, c: 3, d: 4, e: 5, next: null });
  const miss = made(made(null));
  return `${told(hit)} ${told(miss)}`;
}
function main(): void {
  console.log(comptime all());
  console.log(all());
}
// case: match_class_pattern_names_a_base
class Failed extends Error {}
class Worse extends Failed { level: i64 = 7; }
class Pair<T> {
  v: T;
  constructor(v: T) { this.v = v; }
}
class Words extends Pair<string> {
  constructor() { super("words"); }
}

function error(u: Worse | Error | string): string {
  return match (u) { case Error({ message }) => message, case _ => "no" };
}
function only(u: Worse | null): string {
  return match (u) {
    case Error({ message: "x" }) => "x!",
    case Error({ message }) if message.length > 2 => message,
    case Error(_) => "short",
    case null => "null",
  };
}
function first(u: Worse | Failed | null): string {
  return match (u) { case Worse({ level }) => `${level}`, case Failed(_) => "failed", case null => "null" };
}
function pair(u: Words | i64): string {
  return match (u) { case Pair({ v }) => v, case _ => "no" };
}
const EARLY = comptime error(new Worse("early"));

function main() {
  console.log(error(new Worse("worse")), error(new Error("plain")), error("s"));
  console.log(only(new Worse("x")), only(new Worse("long")), only(new Worse("ab")), only(null));
  console.log(first(new Worse("a")), first(new Failed("b")), pair(new Words()), pair(1), EARLY);
}
// expect: worse plain no
// expect: x! long short null
// expect: 7 failed words no early
