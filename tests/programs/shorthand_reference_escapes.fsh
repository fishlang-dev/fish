// case: shorthand_owned_param_returned_in_option
// error: can't return a reference to 'p', which belongs to this function
// A shorthand lending an owned parameter to a reference field lends it as `p: p` does, also when
// the literal goes into a union the function returns.
type P = { s: string };
type Arg<A extends Lifetime> = { p: Ref<P | undefined, A>; k: i64 };
function f<A extends Lifetime>(p: P | undefined): Arg<A> | undefined {
  const k: i64 = 1;
  return { p, k };
}
function main(): void {
  const a = f({ s: "a string long enough to live on the heap" });
  if (a !== undefined) console.log(`${a.k}`);
}
// case: shorthand_narrowed_param_returned_in_option
// error: can't return a reference to 'p', which belongs to this function
type P = { s: string };
type Arg<A extends Lifetime> = { p: Ref<P | undefined, A>; k: i64 };
function f<A extends Lifetime>(p: P | undefined): Arg<A> | undefined {
  const k: i64 = 1;
  if (p !== undefined) return { p, k };
  return undefined;
}
function main(): void {
  const a = f({ s: "a string long enough to live on the heap" });
  if (a !== undefined) console.log(`${a.k}`);
}
// case: shorthand_owned_local_returned_in_union
// error: can't return a reference to 'p', which belongs to this function
type P = { s: string };
type Arg<A extends Lifetime> = { p: Ref<P | undefined, A>; k: i64 };
function f<A extends Lifetime>(q: i64): Arg<A> | i64 {
  const k: i64 = 1;
  const p: P | undefined =
    q > 0 ? { s: "a string long enough to live on the heap" } : undefined;
  return { p, k };
}
function main(): void {
  const a = f(1);
  if (typeof a === "number") console.log(`${a}`);
  else console.log(`${a.k}`);
}
// case: shorthand_generic_param_returned_in_option
// error: can't return a reference to 'p', which belongs to this function
type G<T, A extends Lifetime> = { p: Ref<T | undefined, A>; k: i64 };
function f<T, A extends Lifetime>(p: T | undefined): G<T, A> | undefined {
  const k: i64 = 1;
  if (p !== undefined) return { p, k };
  return undefined;
}
function main(): void {
  const r = f<string>("a string long enough to live on the heap");
  if (r !== undefined) console.log(`${r.k}`);
}
// case: shorthand_owned_param_stored_in_this
// error: can't store in 'this' a reference to 'p', which belongs to this function
type P = { s: string };
type Arg<A extends Lifetime> = { p: Ref<P | undefined, A>; k: i64 };
class C<A extends Lifetime> {
  a: Arg<A> | undefined = undefined;
  set(this: Mut<this>, p: P | undefined): void {
    const k: i64 = 1;
    this.a = { p, k };
  }
}
function main(): void {
  let c = new C();
  c.set({ s: "a string long enough to live on the heap" });
  const a = c.a;
  if (a !== undefined) console.log(`${a.k}`);
}
