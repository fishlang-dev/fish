// case: supervise_restarts_on_panic
// expect: run 1
// expect: run 2
// expect: run 3
// expect: done after 3 runs
type Count = { runs: i64 };
async function work(state: shared<Count>) {
  const n = state.update((s) => {
    s.runs++;
    return s.runs;
  });
  console.log("run", n);
  const xs = [n];
  if (n < 3) console.log(xs[n as usize]);
}
async function main(): Promise<void> throws TaskPanic {
  const state = shared<Count>({ runs: 0 });
  const handle = state.clone();
  await supervise(() => work(handle.clone()), { maxRestarts: 5 });
  console.log("done after", state.update((s) => s.runs), "runs");
}
// case: supervise_max_restarts
// expect: runs 3
// expect: gave up: index out of bounds: the len is 0 but the index is 0
async function crash(state: shared<Count>) {
  state.update((s) => {
    s.runs++;
  });
  const xs: i64[] = [];
  console.log(xs[0]);
}
type Count = { runs: i64 };
async function main() {
  const state = shared<Count>({ runs: 0 });
  try {
    const handle = state.clone();
    await supervise(() => crash(handle.clone()), { maxRestarts: 2, backoff: { initial: 1, max: 4 } });
  } catch (e) {
    console.log("runs", state.update((s) => s.runs));
    console.log("gave up:", e.message);
  }
}
// case: supervise_always
// expect: ended 1
// expect: ended 2
// expect: ended 3
type Count = { runs: i64 };
async function tick(state: shared<Count>) {
  const n = state.update((s) => {
    s.runs++;
    return s.runs;
  });
  console.log("ended", n);
}
async function main(): Promise<void> throws TaskPanic {
  const state = shared<Count>({ runs: 0 });
  await supervise(() => tick(state.clone()), { restart: "always", maxRestarts: 2, backoff: 1 });
}
// case: supervise_on_failure_returns
// expect: ran once
// expect: after
async function fine() {
  console.log("ran once");
}
async function main(): Promise<void> throws TaskPanic {
  await supervise(() => fine());
  console.log("after");
}
// case: supervise_never
// expect: caught index out of bounds: the len is 0 but the index is 1
async function crash() {
  const xs: i64[] = [];
  console.log(xs[1]);
}
async function main() {
  try {
    await supervise(() => crash(), { restart: "never" });
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: supervise_signal_stops
// expect: stopped
async function crash() {
  const xs: i64[] = [];
  console.log(xs[2]);
}
async function watch(signal: AbortSignal) {
  try {
    await supervise(() => crash(), { backoff: 60000, signal });
    console.log("stopped");
  } catch (e) {
    console.log("not stopped:", e.message);
  }
}
async function main() {
  const c = new AbortController();
  const watching = spawn(watch(c.signal));
  await sleep(20);
  c.abort();
  await watching;
}
