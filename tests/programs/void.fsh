// case: void_return_value
function f(): void {
  return 1  // error: type 'i64' is not assignable to return type 'void'
}

function main() {
  f()
}
// case: void_value
function nothing() {
}

function main() {
  const x = nothing()  // error: 'nothing' does not return a value
}
// case: void_operator_value
// expect: true
// expect: true
function main() {
  const u = void 0;
  console.log(u === undefined);
  let o: i64 | undefined = 4;
  o = void 0;
  console.log(o === undefined);
}
// case: void_operator_return
// expect: ran 1
// expect: ran 2
// expect: ran 3
// expect: none
@mustUse
function f(n: i64): i64 {
  console.log(`ran ${n}`);
  return n;
}
function g(): void {
  return void f(1);
}
function h(): i64 | undefined {
  return void f(3);
}
function run(cb: () => void) {
  cb();
}
function main() {
  g();
  run(() => void f(2));
  console.log(h() === undefined ? "none" : "some");
}
// case: void_operator_effect
function f(): i64 {
  return 1;
}
function main() {
  const x = void f();  // error: 'void' here would drop a value that does something
}
