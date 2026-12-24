// Notify: a wake with no value, to one waiting task or to all of them.
// case: notify
// expect: permit taken
// expect: woken 3
// expect: one woken
async function waitFor(n: Notify, woken: shared<{ count: Atomic<i64> }>): Promise<void> {
  await n.notified();
  woken.count.add(1);
}

async function main() {
  const n = new Notify();
  n.notifyOne();
  await n.notified();
  console.log("permit taken");
  const woken = shared({ count: new Atomic(0) });
  let handles: JoinHandle<void>[] = [];
  for (let i = 0; i < 3; i++) handles.push(spawn(waitFor(n.clone(), woken.clone())));
  await sleep(20);
  n.notifyAll();
  while (handles.length > 0) {
    const h = handles.pop()!;
    await h;
  }
  console.log("woken", woken.count.load());
  const one = spawn(waitFor(n.clone(), woken.clone()));
  await sleep(20);
  n.notifyOne();
  await one;
  console.log("one woken");
}
// case: notify_all_leaves_no_permit
// expect: no permit
// expect: 1
async function waitFor(n: Notify, woken: shared<{ count: Atomic<i64> }>): Promise<void> {
  await n.notified();
  woken.count.add(1);
}

async function main() {
  const n = new Notify();
  n.notifyAll();
  const woken = shared({ count: new Atomic(0) });
  const waiting = spawn(waitFor(n.clone(), woken.clone()));
  await sleep(20);
  if (woken.count.load() === 0) console.log("no permit");
  n.notifyOne();
  await waiting;
  console.log(woken.count.load());
}
// A task that stops waiting leaves the line, and a wake it was given but never took goes on to the
// next one.
// case: notify_waiter_gone
// expect: aborted in line: woken
// expect: aborted once woken: woken
// expect: lost a race: woken
// expect: only one woken: false
async function waitFor(n: Notify): Promise<string> {
  await n.notified();
  return "woken";
}
async function late(ms: i64): Promise<string> {
  await sleep(ms);
  return "never woken";
}
async function limit(h: JoinHandle<string>): Promise<string> {
  return await Promise.race([h, late(3000)]);
}
async function main() {
  const n = new Notify();
  {
    const gone = spawn(waitFor(n.clone()));
    await sleep(10);
    const next = spawn(waitFor(n.clone()));
    await sleep(10);
    gone.abort();
    await sleep(10);
    n.notifyOne();
    console.log("aborted in line:", await limit(next));
  }
  {
    const gone = spawn(waitFor(n.clone()));
    await sleep(10);
    n.notifyOne();
    gone.abort();
    await sleep(10);
    // It may have run, taking its wake, before it was aborted.
    const ran = await took(gone);
    if (ran) n.notifyOne();
    console.log("aborted once woken:", await limit(spawn(waitFor(n.clone()))));
  }
  await Promise.race([waitFor(n.clone()), late(10)]);
  const next = spawn(waitFor(n.clone()));
  await sleep(10);
  const last = spawn(waitFor(n.clone()));
  await sleep(10);
  n.notifyOne();
  console.log("lost a race:", await limit(next));
  console.log("only one woken:", last.isFinished);
}
async function took(h: JoinHandle<string>): Promise<boolean> {
  try {
    await h.join();
    return true;
  } catch (_e) {
    return false;
  }
}

// A task that was woken has left the line already, so its end doesn't search all who still wait.
// case: notify_long_line
// expect: true
async function waitFor(n: Notify): Promise<void> {
  await n.notified();
}
async function wake(waiting: i64): Promise<number> {
  const n = new Notify();
  for (let i = 0; i < waiting + 4000; i++) spawn(waitFor(n.clone()));
  await sleep(300);
  const from = performance.now();
  for (let i = 0; i < 4000; i++) {
    n.notifyOne();
    await yieldNow();
  }
  await sleep(1);
  const took = performance.now() - from;
  n.notifyAll();
  await sleep(100);
  return took;
}
async function main() {
  const short = Math.min(await wake(0), await wake(0));
  const long = await wake(40000);
  if (long > short * 8.0 + 600.0) console.log(short, long);
  else console.log(true);
}
