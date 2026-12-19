// case: method_value_bound
// expect: 5
// expect: 5
class C {
  n: i64 = 5;
  get(): i64 {
    return this.n;
  }
}
function call(f: () => i64): i64 {
  return f();
}
function main() {
  const c = new C();
  const g = c.get;
  console.log(g());
  console.log(call(c.get));
}
// case: method_value_this_callback
// expect: s/a,s/b
class Server {
  name: string = "s";
  handle(path: string): string {
    return this.name + path;
  }
  run(): void {
    const out = ["/a", "/b"].map(this.handle);
    console.log(out.join(","));
  }
}
function main() {
  new Server().run();
}
// case: method_value_with_args
// expect: 7
class Adder {
  base: i64 = 4;
  add(n: i64): i64 {
    return this.base + n;
  }
}
function apply(f: (n: i64) => i64, n: i64): i64 {
  return f(n);
}
function main() {
  const a = new Adder();
  console.log(apply(a.add, 3));
}
// case: method_value_temporary
// error: error[E0801]: a method used as a value needs its object in a variable
class C {
  get(): i64 {
    return 1;
  }
}
function main() {
  const g = new C().get;
}
