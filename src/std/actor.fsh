// Runs the jobs the mailbox receives one at a time, each taking the state and handing it back when
// it ends, so only one call ever holds it.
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

// Why an actor ended, and a channel closed once that is known.
class __ActorEnd {
  why: Lock<string> = new Lock<string>("");
  known: Channel<boolean> = new Channel<boolean>(1);
}

// Where a call's job sends what the method gave. A job dropped before it did, its call panicking or
// never reached, closes the channel, so the caller wakes.
class __ActorReply<R> {
  ch: Channel<{ value: R }>;
  constructor(ch: Channel<{ value: R }>) {
    this.ch = ch;
  }
  [Symbol.dispose](): void {
    this.ch.close();
  }
}

// The task an @actor's state lives on. A panic in a call takes the state with it, so the actor ends
// there, leaving the reason for every call to read.
async function __actorRun<S>(
  state: S,
  jobs: Channel<(state: S) => Promise<S>>,
  end: shared<__ActorEnd>,
): Promise<void> {
  try {
    await spawn(__actorServe<S>(state, jobs.clone())).join();
  } catch (e) {
    end.why.update((w) => {
      w = e.message;
    });
    end.known.close();
  }
  // Calls still come, each dropped with what it was given rather than kept while a handle lives.
  while (true) {
    const job = await jobs.receive();
    if (job === undefined) break;
  }
}

// An @actor's mailbox, its task started on `state`. A full mailbox makes a caller's send wait, so a
// busy actor slows its callers down rather than letting calls pile up.
function __actorStart<S>(
  state: S,
  end: shared<__ActorEnd>,
): Channel<(state: S) => Promise<S>> {
  const jobs = new Channel<(state: S) => Promise<S>>(64);
  spawn(__actorRun<S>(state, jobs.clone(), end));
  return jobs;
}

// What a call's job replied. A call that panicked the actor, one waiting its turn then, and every
// later one panic in their callers too, as awaiting a task that panicked does.
async function __actorReplied<R>(
  reply: Channel<{ value: R }>,
  end: shared<__ActorEnd>,
): Promise<R> {
  const got = await reply.receive();
  if (got !== undefined) return got.value;
  await end.known.receive();
  const why = end.why.update((w) => w.clone());
  panic("a call to this actor panicked, which ended it: " + why);
}
