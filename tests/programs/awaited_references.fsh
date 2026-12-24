// A reference written before an await in the same statement is used once the await is over, so what
// it points into can't change while the await runs.
// case: string_added_after_an_await
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Mut<R> = c.rows[0];
  q.t += await f(c);
}
// case: number_added_after_an_await
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Mut<R> = c.rows[0];
  q.n += await fi(c);
}
// case: reference_to_a_string_added_after_an_await
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Mut<string> = c.rows[0].t;
  q += await f(c);
}
// case: assigned_after_an_await_in_the_value
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Mut<R> = c.rows[0];
  q.t = "p" + (await f(c));
}
// case: index_awaited_read
// error: 'q' borrows 'c.h[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Mut<{ rs: R[] }> = c.h[0];
  console.log(q.rs[await fu(c)].t);
}
// case: index_awaited_written
// error: 'q' borrows 'c.h[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Mut<{ rs: R[] }> = c.h[0];
  q.rs[await fu(c)].t = "z";
}
// case: added_after_a_yield
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[] };
function clear(c: Mut<C>): string { c.rows = []; return "z"; }
function* g(): Generator<string, void, string> {
  let c: C = { rows: [{ t: "a".repeat(20), n: 1 }] };
  const q: Mut<R> = c.rows[0];
  q.t += yield clear(c);
}
function main(): void {
  let it = g();
  it.next();
  it.next("s");
}
// case: object_passed_before_an_await
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Ref<R> = c.rows[0];
  console.log(q, await f(c));
}
// case: spread_before_an_await
// error: 'q' borrows 'c.h[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  const q: Ref<{ rs: R[] }> = c.h[0];
  const z = [...q.rs, { t: await f(c), n: 1 }];
  console.log(z.length);
}
// case: added_after_an_await_in_a_loop
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function main(): Promise<void> {
  let c = mk();
  for (let i = 0; i < 2; i++) {
    const q: Mut<R> = c.rows[0];
    q.t += await f(c);
  }
}
// case: added_after_an_await_in_an_async_generator
// error: 'q' borrows 'c.rows[...]
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function* g(): AsyncGenerator<string> {
  let c = mk();
  const q: Mut<R> = c.rows[0];
  q.t += await f(c);
  yield "e";
}
async function main(): Promise<void> {
  for await (const x of g()) console.log(x);
}
// case: references_across_harmless_awaits
// expect: ab
// expect: abw
// expect: abw1
// expect: 5
// expect: 1
// expect: x2
// expect: 0
// expect: 1zy
type R = { t: string; n: i64 };
type C = { rows: R[] };
async function s(x: string): Promise<string> { return x; }
async function read(c: Ref<C>): Promise<string> { return `${c.rows.length}`; }
async function f(c: Mut<C>): Promise<string> { c.rows = []; return "z"; }
async function fi(c: Mut<C>): Promise<i64> { c.rows = []; return 4; }
async function main(): Promise<void> {
  let c: C = { rows: [{ t: "a", n: 1 }] };
  let d: C = { rows: [{ t: "x", n: 1 }] };
  const q: Mut<R> = c.rows[0];
  q.t += await s("b");
  console.log(q.t);
  q.t = q.t + (await s("w"));
  console.log(q.t);
  const r: Ref<R> = c.rows[0];
  console.log(`${r.t}${await read(c)}`);
  // The number is read before the await, so nothing points into 'd' while it runs.
  const e: Ref<R> = d.rows[0];
  console.log(e.n + (await fi(d)));
  d.rows.push({ t: "x", n: 1 });
  const k: Mut<R> = d.rows[0];
  k.t += await s("2");console.log((await f(c)).length);
  console.log(k.t);
  const l: Mut<R> = d.rows[0];
  l.t += await s("3");d.rows = [];
  console.log(d.rows.length);
  c.rows.push({ t: "1", n: 1 });
  const m: Mut<R> = c.rows[0];
  m.t += (await f(d)) + (await s("y"));
  console.log(m.t);
}
// case: read_before_an_await
// expect: aaaaaaaaaaaaaaaaaaaazzzzzzzzzzzzzzzzzzzz
// expect: 5
// expect: { a: 'aaaaaaaaaaaaaaaaaaaa', n: 4 }
// expect: false
// expect: aaaaaaaaaaaaaaaaaaaazzzzzzzzzzzzzzzzzzzz
// expect: aaaaaaaaaaaaaaaaaaaazzzzzzzzzzzzzzzzzzzz
type R = { t: string; n: i64 };
type C = { rows: R[]; h: { rs: R[] }[] };
function mk(): C {
  return { rows: [{ t: "a".repeat(20), n: 1 }], h: [{ rs: [{ t: "b".repeat(20), n: 2 }] }] };
}
async function f(c: Mut<C>): Promise<string> {
  c.rows = [];
  c.h = [];
  return "z".repeat(20);
}
async function fi(c: Mut<C>): Promise<i64> {
  c.rows = [];
  return 4;
}
async function fu(c: Mut<C>): Promise<usize> {
  c.h = [];
  return 0;
}
async function go(c: Mut<C>): Promise<string> {
  const q: Ref<R> = c.rows[0];
  return q.t + (await f(c));
}
// A string or a number is read before the await, as in JavaScript, so the reference is done with.
async function main(): Promise<void> {
  let c = mk();
  const q: Mut<R> = c.rows[0];
  console.log(`${q.t}${await f(c)}`);
  c = mk();
  const n: Ref<R> = c.rows[0];
  console.log(n.n + (await fi(c)));
  c = mk();
  const o: Ref<R> = c.rows[0];
  console.log({ a: o.t, n: await fi(c) });
  c = mk();
  const e: Ref<R> = c.rows[0];
  console.log(e.t === (await f(c)));
  c = mk();
  const w: { r: Ref<R> } = { r: c.rows[0] };
  console.log(w.r.t + (await f(c)));
  c = mk();
  console.log(await go(c));
}
