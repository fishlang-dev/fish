// case: parameter_lent_in_closure
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
// A closure lending a string parameter as `Mut` replaces the string the parameter holds, which stays
// the caller's to release.
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  const g = () => { put(s); };
  g();
  g();
  return s;
}
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: parameter_lent_in_closure_release
// mode: release
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  const g = () => { put(s); };
  g();
  g();
  return s;
}
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: parameter_lent_in_nested_function
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  function g(): void { put(s); }
  g();
  g();
  return s;
}
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: parameter_lent_in_callback
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  [1, 2].forEach((_) => { put(s); });
  return s;
}
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: parameter_lent_in_method_closure
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
class C {
  n: i64 = 1;
  m(s: string): string {
    const g = () => { put(s); };
    g();
    g();
    return s;
  }
}
function f(s: string): string { return new C().m(s); }
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: parameter_lent_two_closures_down
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  const g = () => {
    const h = () => { put(s); };
    h();
    h();
  };
  g();
  return s;
}
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: closure_parameter_lent_in_closure
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  const k = (t: string): string => {
    const g = () => { put(t); };
    g();
    g();
    return t;
  };
  return k(s);
}
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: generic_parameter_lent_in_closure
// expect: one long piece of text-another long piece of text and more1
// expect: one long piece of text-another long piece of text and more2
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f<T>(s: string, xs: T[]): string {
  const g = () => { put(s); };
  g();
  return s + `${xs.length}`;
}
function main(): void {
  const a = long();
  console.log(f(a, [1]));
  console.log(f(a, ["x", "y"]));
  console.log(a);
}
// case: parameter_lent_in_async_callee
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  const g = () => { put(s); };
  g();
  g();
  return s;
}
async function main(): Promise<void> {
  const a = long();
  await sleep(1);
  console.log(f(a));
  console.log(a);
}
// case: parameter_lent_through_bang
// expect: one long piece of text-another long piece of text and more and more
// expect: one long piece of text-another long piece of text
// A `!` that changes nothing lends the parameter itself.
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function f(s: string): string {
  put(s!);
  put(s!);
  return s;
}
function main(): void {
  const a = long();
  console.log(f(a));
  console.log(a);
}
// case: bigint_parameter_lent_in_closure
// expect: 137174208779149530754458164063100137505048011018628257890875171467988751714689n
// expect: 370370367037037036703703703670370370367n
function square(b: Mut<bigint>): void { b = b * b; }
function f(b: bigint): bigint {
  const g = () => { square(b); };
  g();
  return b;
}
function main(): void {
  const a = 123456789012345678901234567890123456789n * 3n;
  const kept = f(a);
  const other = a + 1n;
  console.log(kept);
  console.log(other - 1n);
}
// case: argument_changed_by_closure_argument
// expect: one long piece of text-another long piece of text!
// expect: one long piece of text-another long piece of text! and more and more
// The callee keeps the string it was given while the closure given beside it changes the variable.
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function use(t: string, g: () => void): string {
  g();
  g();
  const reused = [long(), "?"].join("");
  return reused.length > 0 ? t : reused;
}
function main(): void {
  let l = long() + "!";
  console.log(use(l, () => { put(l); }));
  console.log(l);
}
// case: argument_lent_beside_itself_through_bang
// expect: one long piece of text-another long piece of text!
// expect: one long piece of text-another long piece of text! and more and more
function put(s: Mut<string>): void { s = s + " and more"; }
function long(): string { return ["one long piece of text", "another long piece of text"].join("-"); }
function pair(t: string, m: Mut<string>): string {
  put(m);
  put(m);
  const reused = [long(), "?"].join("");
  return reused.length > 0 ? t : reused;
}
function main(): void {
  let l = long() + "!";
  console.log(pair(l, l!));
  console.log(l);
}
