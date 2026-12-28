// WaitGroup: a count of running work, awaited until it reaches zero.
// case: wait_group
// expect: zero at once
// expect: 4 done
async function work(wg: WaitGroup, finished: shared<{ count: Atomic<i64> }>, ms: i64): Promise<void> {
  await sleep(ms);
  finished.count.add(1);
  wg.done();
}

async function main() {
  const wg = new WaitGroup();
  await wg.wait();
  console.log("zero at once");
  const finished = shared({ count: new Atomic(0) });
  for (let i = 0; i < 4; i++) {
    wg.add(1);
    spawn(work(wg.clone(), finished.clone(), 5 * i));
  }
  await wg.wait();
  console.log(finished.count.load(), "done");
}
// case: wait_group_negative
// panic: a WaitGroup's count can't go below zero: 'done' was called more times than 'add' added
function main() {
  const wg = new WaitGroup();
  wg.add(2);
  wg.done();
  wg.done();
  wg.done();
}
// case: wait_group_wait_dropped
// expect: true
// expect: done
// A wait dropped before the count is zero leaves nothing behind in the WaitGroup.
async function drop(wg: Ref<WaitGroup>, times: i64): Promise<i64> {
  for (let i = 0; i < times; i++) await Promise.race([wg.wait(), yieldNow()]);
  return process.memoryUsage().rss as i64;
}
async function main() {
  const wg = new WaitGroup();
  wg.add();
  const before = await drop(wg, 1000);
  const after = await drop(wg, 20000);
  console.log(after - before < 3000000);
  wg.done();
  await wg.wait();
  console.log("done");
}
