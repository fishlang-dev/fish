// case: relent_async_generic_nested
// A generic nested function in an async one changes a narrowed variable where it lives.
// expect: gone
type U = string | null;
function big(): U {
  return "kept".repeat(9);
}
function clear(s: Mut<U>): void {
  s = null;
}
async function main(): Promise<void> {
  let s = big();
  if (s === null) return;
  function c<T>(x: T): void {
    clear(s);
  }
  c(1);
  console.log(s ?? "gone");
}

// case: relent_async_generic_arrow
// expect: gone
type U = string | null;
function clear(s: Mut<U>): void {
  s = null;
}
async function main(): Promise<void> {
  let s: U = "kept".repeat(9);
  if (s === null) return;
  const c = <T,>(x: T): void => {
    clear(s);
  };
  c(1);
  console.log(s ?? "gone");
}

// case: relent_async_generator
// expect: gone
type U = string | null;
function clear(s: Mut<U>): void {
  s = null;
}
async function* each(): AsyncGenerator<string> {
  let s: U = "kept".repeat(9);
  if (s === null) return;
  function c<T>(x: T): void {
    clear(s);
  }
  c(1);
  yield s ?? "gone";
}
async function main(): Promise<void> {
  for await (const s of each()) console.log(s);
}

// case: relent_async_direct
// Lent straight to a function, to a method and to an async function, a pause on either side.
// expect: string 7
// expect: string method
// expect: null
type U = string | i64 | null;
function put(u: Mut<U>, to: U): void {
  u = to.clone();
}
class K {
  put(u: Mut<U>): void {
    u = "method";
  }
}
async function later(u: Mut<U>): Promise<void> {
  await yieldNow();
  u = null;
}
function show(u: Ref<U>): void {
  if (u === null) console.log("null");
  else if (typeof u === "string") console.log("string", u);
  else console.log("number", u);
}
async function main(): Promise<void> {
  let u: U = "kept".repeat(9);
  if (typeof u !== "string") return;
  await yieldNow();
  put(u, "7");
  await yieldNow();
  show(u);
  if (typeof u !== "string") return;
  new K().put(u);
  show(u);
  if (typeof u !== "string") return;
  await later(u);
  show(u);
}

// case: relent_generic_only_reads
// One that only reads what it captured leaves the variable as narrowed as it was.
// expect: 1 36
// expect: 36
function main(): void {
  let s: string | null = "kept".repeat(9);
  if (s === null) return;
  function c<T>(x: T): void {
    if (s !== null) console.log(x, s.length);
  }
  c(1);
  console.log(s.length);
}

// case: relent_generic_only_reads_async
// expect: 1 36
// expect: 36
async function main(): Promise<void> {
  let s: string | null = "kept".repeat(9);
  if (s === null) return;
  function c<T>(x: T): void {
    if (s !== null) console.log(x, s.length);
  }
  c(1);
  await yieldNow();
  console.log(s.length);
}
