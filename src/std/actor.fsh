// The task an @actor's state lives on. It runs the jobs its mailbox receives one at a time, each
// taking the state and handing it back when it ends, so only one call ever holds it.
async function __actorServe<S>(
  state: S,
  jobs: Channel<(state: S) => Promise<S>>,
): Promise<void> {
  let held = state;
  while (true) {
    const job = await jobs.receive();
    if (job === undefined) break;
    held = await job(held);
  }
}

// An @actor's mailbox, its task started on `state`. A full mailbox makes a caller's send wait, so a
// busy actor slows its callers down rather than letting calls pile up.
function __actorStart<S>(state: S): Channel<(state: S) => Promise<S>> {
  const jobs = new Channel<(state: S) => Promise<S>>(64);
  spawn(__actorServe<S>(state, jobs.clone()));
  return jobs;
}
