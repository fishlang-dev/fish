// case: typeof_value_known
// expect: number string boolean bigint object undefined function
// expect: number
// expect: 1
class Point {
  x: i64 = 0;
}
function main() {
  const n: i64 = 5;
  const s = "hi";
  const b = true;
  const big = 10n;
  const p = new Point();
  const f = (x: i64) => x + 1;
  console.log(typeof n, typeof s, typeof b, typeof big, typeof p, typeof undefined, typeof f);
  const t: string = typeof 1.5;
  console.log(t);
  console.log(typeof p.x === "number" ? 1 : 0);
}
// case: typeof_value_union
// expect: number
// expect: string
// expect: undefined
// expect: num
function describe(v: i64 | string | undefined): string {
  return typeof v;
}
function main() {
  console.log(describe(1));
  console.log(describe("a"));
  console.log(describe(undefined));
  const v: i64 | string = 3;
  switch (typeof v) {
    case "number":
      console.log("num");
      break;
    default:
      console.log("other");
  }
}
// case: typeof_value_generic
// expect: number string object
class Box {
  n: i64 = 1;
}
function name<T>(x: T): string {
  return typeof x;
}
function main() {
  console.log(name(1), name("s"), name(new Box()));
}
// case: typeof_value_computed
function f(): i64 {
  return 1;
}
function main() {
  const t = typeof f();  // error: 'typeof' as a value reads a name, 'this', a field or a literal
}
// case: typeof_value_no_move
// expect: object 3
// expect: number
function main() {
  const xs = [1, 2, 3];
  const t = typeof xs;
  const ys = xs;
  console.log(t, ys.length);
  const v: i64 | f64 = 2;
  console.log(typeof v);
}
// case: typeof_comparison_still_narrows
// expect: a 2
function f(v: string | i64): string {
  if (typeof v === "string") return v;
  return `${v + 1}`;
}
function main() {
  console.log(f("a"), f(1));
}

// case: typeof_value_unknown
// expect: number string
// expect: a number
// expect: a string
function main() {
  const n: unknown = 5;
  const s: unknown = "text";
  console.log(typeof n, typeof s);
  if (typeof n === "number") console.log("a number");
  if (typeof s === "string") console.log("a string");
}

// case: typeof_choice_in_quoted_code
// A `?:` in quoted code is not a `typeof` read as a value, though all of it sits at one place.
macro function named(input: AstStmt): AstStmt {
  let d = input;
  if (d.kind === "function")
    d.body = [
      quote`return (typeof v === "string" ? "number" : "string") === "string" ? "N" : "S";`,
    ];
  return d;
}
macro function labelled(input: AstStmt): AstStmt {
  let d = input;
  if (d.kind === "function")
    d.body = [
      quote`return (typeof v === "string" ? "text" : "other") === "text" ? "T" : "O";`,
    ];
  return d;
}
@named
function plain(v: string | i64): string {
  return "";
}
@named
function generic<T>(v: T | null): string {
  return "";
}
@labelled
function label(v: string | i64): string {
  return "";
}
function main(): void {
  // expect: S N
  console.log(plain("a"), plain(3));
  // expect: S N
  console.log(generic<string>("a"), generic<i64>(3));
  // expect: T O
  console.log(label("a"), label(3));
}
// case: typeof_switched_on_after_a_typeof_check
function kind<T>(v: T | null): string {
  if (typeof v === "string" || typeof v === "number") {
    switch (typeof v) {
      case "string":
        return "S";
      case "number":
        return "N";
      default:
        return "D";
    }
  }
  return ".";
}
function text<T>(v: T | null): string {
  if (typeof v !== "string") return ".";
  let out = "";
  switch (typeof v) {
    case "string":
      out += v + "!";
      break;
    case "number":
      out += `${v + 1}`;
      break;
  }
  return out;
}
class Box<T> {
  v: T | null;
  constructor(v: T) {
    this.v = v;
  }
  kind(): string {
    if (typeof this.v !== "string" && typeof this.v !== "number") return ".";
    const name = typeof this.v;
    return name === "string" ? "S" : name;
  }
}
function main(): void {
  // expect: S N S .
  console.log(
    kind<string>("ab"),
    kind<i64>(1),
    kind<string | i64>("a"),
    kind<boolean>(true),
  );
  // expect: ab! . a!
  console.log(text<string>("ab"), text<i64>(1), text<string | i64>("a"));
  // expect: S number .
  console.log(
    new Box<string>("a").kind(),
    new Box<i64>(1).kind(),
    new Box<boolean>(true).kind(),
  );
}
// case: typeof_switched_on_for_a_name_it_never_gives
function kind<T>(v: T | null): string {
  if (typeof v === "string" || typeof v === "number") {
    switch (typeof v) {
      case "strnig":
        return "S";
      default:
        return "D";
    }
  }
  return ".";
}
function main(): void {
  console.log(kind<string>("ab"));
}
// error: type '"strnig"' is not comparable to type
// case: typeof_switch_case_leaving_from_a_block
function plain(v: string | i64 | null): string {
  let out = "";
  switch (typeof v) {
    case "string": {
      out += v;
      break;
    }
    case "number": {
      return `${v + 1}`;
    }
  }
  return out + "z";
}
function generic<T extends "a" | "b" | 5>(v: T | null): string {
  switch (typeof v) {
    case "string": {
      break;
    }
    case "number": {
      if (v === null) return "r";
      return `${v + 1}`;
    }
  }
  return "z";
}
function through(v: string | i64 | null): string {
  let out = "";
  switch (typeof v) {
    case "string": {
      out += v;
    }
    case "number": {
      return typeof v === "string" ? out + v.length : "n";
    }
  }
  return "z";
}
function main(): void {
  // expect: az 6 z
  console.log(plain("a"), plain(5), plain(null));
  // expect: z 6 z
  console.log(generic<"b">("b"), generic<5>(5), generic<"b">(null));
  // expect: ab2 n
  console.log(through("ab"), through(1));
}
