// What a BroadcastReceiver's receive throws when it fell so far behind that messages it hadn't read
// were overwritten, as Tokio's RecvError::Lagged: 'skipped' were lost, and the next receive gives
// the oldest message still held.
class LaggedError extends Error {
  skipped: i64;
  constructor(skipped: i64) {
    super(
      "this receiver fell behind its Broadcast and missed " +
        String(skipped) +
        (skipped === 1 ? " message" : " messages"),
    );
    this.name = "LaggedError";
    this.skipped = skipped;
  }
}

// A channel every subscriber reads all of, as Tokio's broadcast: it holds the last 'capacity'
// messages, each subscriber reads from where it subscribed at its own pace, and each gets a clone.
// Sending never waits: a subscriber that falls more than 'capacity' behind is told so, by a
// LaggedError, rather than holding the senders up. Clones share it. The state is the messages held,
// message n at n % capacity, the next message's number, whether it is closed, and the one-shot
// channels of receivers waiting for the next message, written out in place since a type argument
// inside an alias isn't carried into a generic class's instances.
class Broadcast<T> {
  private state: shared<{
    held: Lock<{
      ring: T[];
      next: i64;
      capacity: i64;
      closed: boolean;
      waiters: Channel<boolean>[];
    }>;
  }>;
  constructor(capacity: i64) {
    assert(capacity >= 1, "a Broadcast's capacity must be at least 1");
    this.state = shared<{
      held: Lock<{
        ring: T[];
        next: i64;
        capacity: i64;
        closed: boolean;
        waiters: Channel<boolean>[];
      }>;
    }>({
      held: new Lock<{
        ring: T[];
        next: i64;
        capacity: i64;
        closed: boolean;
        waiters: Channel<boolean>[];
      }>({ ring: [], next: 0, capacity, closed: false, waiters: [] }),
    });
  }
  // Holds the message for every subscriber, overwriting the oldest once 'capacity' are held, and
  // wakes those waiting. Sending on a closed Broadcast panics, as on a closed Channel.
  send(value: T): void {
    const sent = this.state.held.update((s) => {
      let woken: Channel<boolean>[] = [];
      if (s.closed) return { open: false, woken };
      if ((s.ring.length as i64) < s.capacity) s.ring.push(value);
      else s.ring[(s.next % s.capacity) as usize] = value;
      s.next++;
      while (s.waiters.length > 0) woken.push(s.waiters.pop()!);
      return { open: true, woken };
    });
    assert(sent.open, "send on a closed Broadcast");
    for (const w of sent.woken) w.close();
  }
  // A receiver of every message sent from now on.
  subscribe(): BroadcastReceiver<T> {
    const next = this.state.held.update((s) => s.next);
    return new BroadcastReceiver<T>(this.state.clone(), next);
  }
  // Closes it for every clone: what it holds can still be received, then receive gives null.
  close(): void {
    const woken = this.state.held.update((s) => {
      s.closed = true;
      let all: Channel<boolean>[] = [];
      while (s.waiters.length > 0) all.push(s.waiters.pop()!);
      return all;
    });
    for (const w of woken) w.close();
  }
}

// One subscriber's place in a Broadcast: the number of the next message it reads. A clone reads on
// from the same place, on its own.
class BroadcastReceiver<T> {
  private state: shared<{
    held: Lock<{
      ring: T[];
      next: i64;
      capacity: i64;
      closed: boolean;
      waiters: Channel<boolean>[];
    }>;
  }>;
  private seq: i64;
  constructor(
    state: shared<{
      held: Lock<{
        ring: T[];
        next: i64;
        capacity: i64;
        closed: boolean;
        waiters: Channel<boolean>[];
      }>;
    }>,
    seq: i64,
  ) {
    this.state = state;
    this.seq = seq;
  }
  // The next message, waiting for one to be sent, or null once the Broadcast is closed and this
  // receiver has read all it holds.
  async receive(this: Mut<this>): Promise<T | null> throws LaggedError {
    while (true) {
      // The waiter is in place before the lock is let go, so a send between the two still wakes it.
      const waiter = new Channel<boolean>(1);
      const kept = waiter.clone();
      const seq = this.seq;
      let got = this.state.held.update((s) => {
        let values: T[] = [];
        const first = s.next - (s.ring.length as i64);
        if (seq < first)
          return { values, seq: first, skipped: first - seq, closed: false };
        if (seq < s.next) {
          values.push(s.ring[(seq % s.capacity) as usize].clone());
          return { values, seq: seq + 1, skipped: 0, closed: false };
        }
        if (!s.closed) s.waiters.push(kept);
        return { values, seq, skipped: 0, closed: s.closed };
      });
      this.seq = got.seq;
      if (got.skipped > 0) throw new LaggedError(got.skipped);
      if (got.values.length > 0) return got.values.pop() as T;
      if (got.closed) return null;
      await waiter.receive();
    }
  }
}
