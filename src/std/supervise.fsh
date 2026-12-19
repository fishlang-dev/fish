// When 'supervise' starts its task again: "on-failure" after a run panicked, "always" after a run
// ended either way, "never" not at all.
type SupervisePolicy = "always" | "on-failure" | "never";
// 'backoff' is the wait before each restart in milliseconds: a number waits that long every time,
// '{ initial, max }' doubles from 'initial' up to 'max'. 'maxRestarts' counts over the
// supervisor's whole life. 'signal' stops it starting runs; a run that should stop too takes the
// signal itself.
type SuperviseOptions = {
  restart?: SupervisePolicy;
  maxRestarts?: i64;
  backoff?: i64 | { initial: i64; max: i64 };
  signal?: AbortSignal;
};
// Runs what 'task' makes, each run a task of its own so a panic ends only that run, and makes a
// fresh run to restart it. A run keeps nothing from the last: what survives lives in a shared<T>
// the closure clones into each run. A failed run it won't restart is thrown as its TaskPanic,
// unless the signal stopped it.
async function supervise(
  task: () => Promise<void>,
  given?: SuperviseOptions,
): Promise<void> throws TaskPanic {
  let options: SuperviseOptions = {};
  if (given !== null) options = given;
  let restart: SupervisePolicy = "on-failure";
  const policy = options.restart;
  if (policy !== null) restart = policy;
  const signal = options.signal;
  let delay: i64 = 0;
  let cap: i64 = 0;
  const backoff = options.backoff;
  if (backoff !== null) {
    if (typeof backoff === "number") {
      delay = backoff;
      cap = backoff;
    } else {
      delay = backoff.initial;
      cap = backoff.max;
    }
  }
  let restarts: i64 = 0;
  while (true) {
    let failure: TaskPanic | null = null;
    try {
      await spawn(__superviseRun(task())).join();
    } catch (e) {
      failure = e;
    }
    const again = failure !== null ? restart !== "never" : restart === "always";
    const max = options.maxRestarts;
    const spent = max !== null && restarts >= max;
    const stopped = signal !== null && signal.aborted;
    if (!again || spent || stopped) {
      if (failure !== null && !stopped) throw failure;
      return;
    }
    restarts++;
    if (delay > 0) {
      if (signal !== null) {
        try {
          await sleep(delay, signal.clone());
        } catch (e) {
          return;
        }
      } else {
        await sleep(delay);
      }
      delay = delay * 2 > cap ? cap : delay * 2;
    }
  }
}

async function __superviseRun(run: Promise<void>): Promise<void> {
  await run;
}
