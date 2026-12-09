// case: select_aborted
// expect: aborted
// expect: true 5
async function aborter(c: AbortController): Promise<i64> {
  await sleep(10);
  c.abort();
  return 0;
}
async function main() {
  const c = new AbortController();
  const s = c.signal;
  const a = new Channel<i64>(1);
  const t = spawn(aborter(c));
  try {
    const r = await select([a.receive(), s]);
    console.log("got", r.index);
  } catch (e) {
    console.log("aborted");
  }
  await t;
  await a.send(5);
  const v = await a.receive();
  console.log(s.aborted, v!);
}
// case: select_first_ready
// expect: b hi
async function main() {
  const a = new Channel<i64>(1);
  const b = new Channel<string>(1);
  await b.send("hi");
  const r = await select([a.receive(), b.receive()]);
  switch (r.index) {
    case 0:
      console.log("a", r.value ?? -1);
      break;
    case 1:
      console.log("b", r.value ?? "none");
      break;
  }
}
// case: select_loser_keeps_its_value
// expect: 0 1
// expect: 2
async function main() {
  const a = new Channel<i64>(1);
  const b = new Channel<i64>(1);
  await a.send(1);
  await b.send(2);
  const r = await select([a.receive(), b.receive()]);
  console.log(r.index, r.value!);
  const left = await b.receive();
  console.log(left!);
}
// case: select_not_awaited
// error: 'select' is awaited where it is called
async function main() {
  const a = new Channel<i64>(1);
  const p = select([a.receive()]);
}
// case: select_only_signal
// error: 'select' needs a Promise to wait for besides an AbortSignal
async function main() {
  const c = new AbortController();
  const s = c.signal;
  const r = await select([s]);
}
// case: select_shadowed
// expect: 3
function select(n: i64): i64 {
  return n + 1;
}
function main() {
  console.log(select(2));
}
// case: select_signal_untouched
// expect: 1 7
// expect: false
async function main(): Promise<void> throws AbortError {
  const c = new AbortController();
  const s = c.signal;
  const a = new Channel<i64>(1);
  const b = new Channel<i64>(1);
  await b.send(7);
  const r = await select([a.receive(), s, b.receive()]);
  if (r.index === 2) console.log(r.index - 1, r.value!);
  console.log(s.aborted);
}
// case: select_void
// expect: 0 true
async function main() {
  const a = new Channel<i64>(1);
  const r = await select([sleep(5), a.receive()]);
  if (r.index === 0) console.log(r.index, r.value === null);
}
// case: select_waits
// expect: 1 7
async function later(ch: Channel<i64>): Promise<i64> {
  await sleep(20);
  await ch.send(7);
  return 0;
}
async function main() {
  const a = new Channel<i64>(1);
  const b = new Channel<i64>(1);
  const t = spawn(later(b.clone()));
  const r = await select([a.receive(), b.receive()]);
  if (r.index === 1) console.log(r.index, r.value!);
  await t;
}
