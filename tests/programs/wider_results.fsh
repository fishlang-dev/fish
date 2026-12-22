// case: callback_result_rest_dropped
// expect: drop r
// expect: 1
// expect: end
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
type W = { n: i64; r: Res };
function run(f: (k: string) => { n: i64 }): void {
  const v = f("r");
  console.log(v.n);
  console.log("end");
}
function wide(k: string): W {
  return { n: 1, r: new Res(k) };
}
function main() {
  run((k) => wide(k));
}
// case: callback_result_rest_dropped_in_release
// mode: release
// expect: drop r
// expect: 1
// expect: end
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
type W = { n: i64; r: Res };
function run(f: (k: string) => { n: i64 }): void {
  const v = f("r");
  console.log(v.n);
  console.log("end");
}
function wide(k: string): W {
  return { n: 1, r: new Res(k) };
}
function main() {
  run((k) => wide(k));
}
// case: callback_result_keeps_a_never_copied_field
// expect: drop b
// expect: a
// expect: end
// expect: drop a
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
function run(f: () => { a: Res }): void {
  const v = f();
  console.log(v.a.s);
  console.log("end");
}
function main() {
  run(() => ({ a: new Res("a"), b: new Res("b") }));
}
// case: callback_result_own_disposer_keeps_containers
// expect: drop 2 1 one
// expect: x0,x1
// expect: v
// expect: one two
// expect: end
type T = { v: string; next: T | null };
class Own {
  xs: string[];
  m: Map<string, string>;
  t: T;
  constructor(k: string) {
    this.xs = [k + "0", k + "1"];
    this.m = new Map();
    this.t = { v: "one", next: { v: "two", next: null } };
    this.m.set(k, "v");
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.xs.length} ${this.m.size} ${this.t.v}`);
  }
}
type N = { xs: string[]; m: Map<string, string>; t: T };
function run(f: (k: string) => N): void {
  const v = f("x");
  console.log(v.xs.join(","));
  console.log(v.m.get("x") ?? "none");
  console.log(v.t.v, v.t.next?.v ?? "none");
  console.log("end");
}
function main() {
  run((k) => new Own(k));
}
// case: callback_result_option_of_a_disposer
// expect: drop a
// expect: a
// expect: none
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
function run(f: (k: string) => { s: string } | null): void {
  console.log(f("a")?.s ?? "none");
  console.log(f("")?.s ?? "none");
}
function main() {
  run((k): Res | null => (k.length > 0 ? new Res(k) : null));
}
// case: callback_result_nested_disposer
// expect: drop a
// expect: a
// expect: end
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
function run(f: () => { r: { s: string } }): void {
  const v = f();
  console.log(v.r.s);
  console.log("end");
}
function main() {
  run(() => ({ r: new Res("a") }));
}
// case: callback_result_block_handed_into_option
// expect: drop r
// expect: 1 2
// expect: end
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
type T = { v: string; next: T | null };
function wide(): { t: T; r: Res } {
  return { t: { v: "1", next: { v: "2", next: null } }, r: new Res("r") };
}
function run(f: () => { t: T | null }): void {
  const v = f();
  console.log(v.t?.v ?? "none", v.t?.next?.v ?? "none");
  console.log("end");
}
function main() {
  run(() => wide());
}
// case: interface_method_and_getter_results_rest_dropped
// expect: drop m
// expect: m
// expect: drop g
// expect: g
// expect: end
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
interface Source {
  get(k: string): { s: string };
  readonly last: { s: string };
}
class Wide {
  get(k: string): { s: string; r: Res } {
    return { s: k, r: new Res(k) };
  }
  get last(): { s: string; r: Res } {
    return { s: "g", r: new Res("g") };
  }
}
function run(x: Source): void {
  const a = x.get("m");
  console.log(a.s);
  const b = x.last;
  console.log(b.s);
  console.log("end");
}
function main() {
  run(new Wide());
}
// case: shared_callback_result_rest_dropped
// expect: drop 2
// expect: 2
// expect: drop 1
// expect: 1
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
function walk(n: i64, f: (n: i64) => { s: string }): void {
  if (n === 0) return;
  const v = f(n);
  console.log(v.s);
  walk(n - 1, f);
}
function main() {
  walk(2, (n) => ({ s: `${n}`, r: new Res(`${n}`) }));
}
// case: dyn_result_keeps_a_never_copied_field
// expect: drop b
// expect: a
// expect: end
// expect: drop a
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
interface Source {
  get(): { a: Res };
}
class Wide {
  q: i64 = 1;
  get(): { a: Res; b: Res } {
    return { a: new Res("a"), b: new Res("b") };
  }
}
function main() {
  let xs: Dyn<Source>[] = [];
  xs.push(new Wide());
  const v = xs[0]!.get();
  console.log(v.a.s);
  console.log("end");
}
// case: reduce_and_map_callback_results_rest_dropped
// expect: drop a
// expect: drop ab
// expect: ab
// expect: drop m
// expect: m
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
type N = { s: string };
function wide(s: string): { s: string; r: Res } {
  return { s, r: new Res(s) };
}
function main() {
  const z: N = { s: "" };
  console.log(["a", "b"].reduce((acc, k) => wide(acc.s + k), z).s);
  let m = new Map<string, N>();
  console.log(m.getOrInsertComputed("m", (k) => wide(k)).s);
}
// case: callback_result_taking_a_disposer_apart
// error: error[E0214]: '(...)', a 'Box' in a call of 'run', can't become a '{ r: Res }', which would take a 'Box' apart
class Res {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.s}`);
  }
}
class Box {
  r: Res;
  constructor(k: string) {
    this.r = new Res(k);
  }
  [Symbol.dispose](): void {
    console.log("box");
  }
}
function run(f: () => { r: Res }): void {
  console.log(f().r.s);
}
function main() {
  run(() => new Box("a"));
}
