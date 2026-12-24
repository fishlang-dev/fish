// case: let_typed_later_typeof
// A variable typed by its first value behaves as one declared with that type.
// expect: string string
function f(): string | null {
  return "a";
}
function main(): void {
  let t;
  t = f();
  let u: string | null = f();
  console.log(typeof t, typeof u);
}

// case: let_typed_later_switch
// expect: text ab
function f(): string | i64 {
  return "ab";
}
function main(): void {
  let t;
  t = f();
  switch (typeof t) {
    case "string":
      console.log("text", t);
      break;
    default:
      console.log("other");
  }
}

// case: let_typed_later_destructured
// expect: 1 b
function f(): { a: i64; b: string } {
  return { a: 1, b: "b" };
}
function main(): void {
  let t;
  t = f();
  const { a, b } = t;
  console.log(a, b);
}

// case: let_typed_later_asserted
// expect: 2
function f(): string | null {
  return "ab";
}
function main(): void {
  let t;
  t = f();
  console.log(t!.length);
}

// case: let_typed_later_in_closures
// Two of them, one inside a closure of a generic function.
// expect: 3
// expect: string
function f(): string | null {
  return "abc";
}
function run<T>(x: T): usize {
  const g = (): usize => {
    let t;
    t = f();
    if (t === null) return 0;
    return t.length;
  };
  let u;
  u = f();
  const n = g();
  console.log(n);
  console.log(typeof u);
  return n;
}
function main(): void {
  run(1);
}
