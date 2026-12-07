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
