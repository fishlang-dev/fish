// `handle.abort()` drops a spawned task where it waits, and `handle.isFinished` says whether it is
// done; awaiting an aborted task through `join()` throws a TaskPanic saying so, and awaiting it
// plainly panics, as tokio's `handle.await.unwrap()` does.
// case: task_abort_join
// expect: false
// expect: the task was aborted
// expect: true
async function forever(): Promise<i64> {
  await sleep(60000);
  console.log("never");
  return 1;
}
async function main() {
  const h = spawn(forever());
  await yieldNow();
  console.log(h.isFinished);
  h.abort();
  const j = h.join();
  try {
    await j;
  } catch (e) {
    console.log(e.message);
  }
  console.log(true);
}

// case: task_abort_finished
// expect: true
// expect: 2
async function two(): Promise<i64> { return 2; }
async function main() {
  const h = spawn(two());
  await sleep(20);
  console.log(h.isFinished);
  h.abort();
  const v = await h;
  console.log(v);
}

// case: task_abort_await_panics
// panic: a task this awaited was aborted
async function forever(): Promise<i64> {
  await sleep(60000);
  return 1;
}
async function main() {
  const h = spawn(forever());
  h.abort();
  const v = await h;
  console.log(v);
}

// case: task_abort_borrowed
// expect: true
async function forever(): Promise<void> { await sleep(60000); }
function stop(h: Ref<JoinHandle<void>>) { h.abort(); }
async function main() {
  const h = spawn(forever());
  stop(h);
  await sleep(20);
  console.log(h.isFinished);
}

// case: task_abort_arguments
// error: 'abort' takes no arguments
async function forever(): Promise<void> { await sleep(60000); }
async function main() {
  const h = spawn(forever());
  h.abort(1);
}
