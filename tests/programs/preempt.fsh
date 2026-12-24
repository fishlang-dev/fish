// A loop in an async function may stop where it comes round, when nothing it lends is held over,
// so a task that computes for long doesn't keep the others on its worker from running.

// case: preempt_one_worker
// env: FISH_WORKERS=1
// expect: tick
// expect: spun
async function spin(): Promise<i64> {
  const start = Date.now();
  let n = 0;
  while (Date.now() - start < 300) n++;
  return n;
}
async function tick(): Promise<void> {}
async function main() {
  const began = Date.now();
  const spinning = spawn(spin());
  await sleep(20);
  const ticking = spawn(tick());
  await ticking;
  // Had the spinning task kept the worker, nothing else would run until it ended.
  console.log(Date.now() - began < 200 ? "tick" : "late");
  const n = await spinning;
  console.log(n > 0 ? "spun" : "never");
}
// case: preempt_loops
// mode: llvm
// ir: call i32 @fsh_rt_preempt()
async function count(limit: i64): Promise<i64> {
  let total = 0;
  for (let i = 0; i < limit; i++) total += i;
  let j = 0;
  do {
    j++;
  } while (j < limit);
  return total + j;
}
async function main() {
  console.log(await count(10));
}
// case: preempt_not_while_lent
// mode: llvm
// ir-not: call i32 @fsh_rt_preempt()
async function sum(xs: Ref<i64[]>): Promise<i64> {
  let total = 0;
  let i: usize = 0;
  while (i < xs.length) {
    total += xs[i];
    i++;
  }
  return total;
}
async function main() {
  const xs = [1, 2, 3];
  console.log(await sum(xs));
}
// case: preempt_not_sync
// mode: llvm
// ir-not: call i32 @fsh_rt_preempt()
function count(limit: i64): i64 {
  let total = 0;
  for (let i = 0; i < limit; i++) total += i;
  return total;
}
async function main() {
  console.log(count(10));
}
// case: preempt_slow_body
// env: FISH_WORKERS=1
// expect: tick
// A loop is timed by the clock, not by how often it comes round: one with a slow body stops too.
function work(ms: i64): i64 {
  const start = Date.now();
  let n = 0;
  while (Date.now() - start < ms) n++;
  return n;
}
async function spin(): Promise<i64> {
  let n = 0;
  for (let i = 0; i < 200; i++) n += work(5);
  return n;
}
async function main() {
  const spinning = spawn(spin());
  const began = Date.now();
  await sleep(20);
  console.log(Date.now() - began < 500 ? "tick" : "late");
  await spinning;
}
// case: preempt_busy_queue
// env: FISH_WORKERS=1
// expect: woken
// expect: answered hello
// Two tasks that keep waking each other never leave their worker without work, and a timer, a
// blocking task's end and a socket still wake others there. The two run until main ends.
async function pass(from: Channel<i64>, to: Channel<i64>): Promise<void> {
  while (true) {
    const n = await from.receive();
    if (n === undefined) return;
    await to.send(n);
  }
}
async function echo(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
  const got = await conn.read(10);
  await conn.write(got);
}
async function main(): Promise<void> throws IoError {
  const there = new Channel<i64>(2);
  const back = new Channel<i64>(2);
  spawn(pass(there.clone(), back.clone()));
  spawn(pass(back.clone(), there.clone()));
  await there.send(1);
  for (let i = 0; i < 5; i++) await sleep(2);
  await spawnBlocking(() => work(2));
  console.log("woken");
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const echoed = spawn(echo(listener.clone()));
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  await conn.write(new TextEncoder().encode("hello"));
  const got = await conn.read(10);
  console.log("answered", new TextDecoder().decode(got));
  await echoed;
}
function work(ms: i64): i64 {
  const start = Date.now();
  let n = 0;
  while (Date.now() - start < ms) n++;
  return n;
}
