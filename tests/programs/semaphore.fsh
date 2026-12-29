// case: semaphore_clone
// error: can't clone a 'Semaphore' or a 'Permit'
function main() {
  const s = new Semaphore(2);
  const t = s.clone();
}
// case: semaphore_limits
// expect: 32 3 3
async function work(sem: shared<{ gate: Semaphore; inside: Atomic<i64>; most: Atomic<i64>; done: Atomic<i64> }>, n: i64): Promise<i64> {
  const permit = await sem.gate.acquire();
  const now = sem.inside.add(1) + 1;
  let seen = sem.most.load();
  while (now > seen) {
    const was = sem.most.compareExchange(seen, now);
    if (was === seen) break;
    seen = was;
  }
  await yieldNow();
  await sleep(1);
  sem.inside.sub(1);
  sem.done.add(1);
  return n;
}

async function main() {
  const state = shared({ gate: new Semaphore(3), inside: new Atomic(0), most: new Atomic(0), done: new Atomic(0) });
  let handles: JoinHandle<i64>[] = [];
  for (let n = 0; n < 32; n++) handles.push(spawn(work(state.clone(), n)));
  for (let n = 0; n < 32; n++) {
    const h = handles.pop()!;
    await h;
  }
  console.log(state.done.load(), state.most.load(), state.gate.available());
}
// spec: memory.waiting normative
// case: semaphore_negative
// panic: a semaphore's number of slots can't be negative
function main() {
  const n = -3;
  const sem = new Semaphore(n);
}
// case: semaphore_permit_copied
// expect: 0 0
// expect: 1
class Holder {
  #p: Permit | null;
  constructor() {
    this.#p = null;
  }
  set p(v: Permit | null) {
    this.#p = v;
  }
}

async function main() {
  const sem = new Semaphore(1);
  const a = await sem.acquire();
  const s = shared({ p: a });
  if (true) {
    const q = s.p;
  }
  const after = sem.available();
  let h = new Holder();
  const b = shared({ inner: { n: 1 } });
  console.log(after, sem.available());
  const sem2 = new Semaphore(1);
  const c = await sem2.acquire();
  h.p = c;
  console.log(sem2.available() + 1);
}
// case: semaphore_permit_scope
// expect: 2 1 2
// expect: 0
async function main() {
  const sem = new Semaphore(2);
  const before = sem.available();
  let during: i64 = -1;
  {
    const permit = await sem.acquire();
    during = sem.available();
  }
  console.log(before, during, sem.available());
  const p1 = await sem.acquire();
  const p2 = await sem.acquire();
  console.log(sem.available());
}
// case: semaphore_waiting_at_exit
// expect: holding
// expect: main done
async function hold(sem: shared<{ gate: Semaphore; held: Channel<i64>; waiting: Channel<i64> }>): Promise<i64> {
  const permit = await sem.gate.acquire();
  console.log("holding");
  await sem.held.send(1);
  await sleep(100000);
  return 1;
}

async function wait(sem: shared<{ gate: Semaphore; held: Channel<i64>; waiting: Channel<i64> }>): Promise<i64> {
  await sem.held.receive();
  await sem.waiting.send(1);
  const permit = await sem.gate.acquire();
  console.log("never");
  return 2;
}

async function main() {
  const state = shared({ gate: new Semaphore(1), held: new Channel<i64>(1), waiting: new Channel<i64>(1) });
  const a = spawn(hold(state.clone()));
  const b = spawn(wait(state.clone()));
  await state.waiting.receive();
  await yieldNow();
  console.log("main done");
}
// case: semaphore_many
// expect: took 3, left 1
// expect: released: 4
// expect: held: 0
// expect: waiter took 3, left 1
// expect: after: 4
// expect: added: 6
// expect: zero: 6
// expect: aborted: 6
// expect: small first, left 0
// expect: then 5 together, left 1
// acquireMany takes its slots together under one Permit, which gives them all back; a waiter for
// more than is free waits for enough, while one behind it that fits goes first; addPermits adds
// slots and wakes the waiters they cover.
async function taker(s: shared<{ gate: Semaphore }>, slots: i64): Promise<i64> {
  const permit = await s.gate.acquireMany(slots);
  return s.gate.available();
}

async function main() {
  const sem = new Semaphore(4);
  {
    const permit = await sem.acquireMany(3);
    console.log("took 3, left", sem.available());
  }
  console.log("released:", sem.available());
  const state = shared({ gate: new Semaphore(4) });
  let waiter: JoinHandle<i64>;
  {
    const held = await state.gate.acquireMany(4);
    waiter = spawn(taker(state.clone(), 3));
    await sleep(10);
    console.log("held:", state.gate.available());
  }
  const left = await waiter;
  console.log("waiter took 3, left", left);
  console.log("after:", state.gate.available());
  state.gate.addPermits(2);
  console.log("added:", state.gate.available());
  const none = await state.gate.acquireMany(0);
  console.log("zero:", state.gate.available());
  try {
    const _p = await state.gate.acquireMany(10, AbortSignal.timeout(20));
  } catch (e) {
    console.log("aborted:", state.gate.available());
  }
  let big: JoinHandle<i64>;
  {
    const five = await state.gate.acquireMany(5);
    let small: JoinHandle<i64>;
    {
      const one = await state.gate.acquireMany(1);
      big = spawn(taker(state.clone(), 5));
      await sleep(10);
      small = spawn(taker(state.clone(), 1));
      await sleep(10);
    }
    const first = await small;
    console.log("small first, left", first);
  }
  const second = await big;
  console.log("then 5 together, left", second);
}
// case: semaphore_many_negative
// panic: a semaphore's number of slots can't be negative
async function main() {
  const sem = new Semaphore(2);
  const n = -1;
  const _p = await sem.acquireMany(n);
}
// case: semaphore_try
// expect: true false 0
// expect: 1
// expect: true
function main() {
  const sem = new Semaphore(1);
  {
    const p = sem.tryAcquire();
    const q = sem.tryAcquire();
    console.log(p !== null, q !== null, sem.available());
  }
  console.log(sem.available());
  const again = sem.tryAcquire();
  console.log(again !== null);
}
