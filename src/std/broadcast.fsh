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
// message n at n % capacity, the next message's number, whether it is closed, and the receivers
// waiting for the next message, each with a number and a one-shot channel, written out in place since
// a type argument inside an alias isn't carried into a generic class's instances.
class Broadcast<T> {
  private state: shared<{
    held: Lock<{
      ring: T[];
      next: i64;
      capacity: i64;
      closed: boolean;
      waiters: __BroadcastWaiter[];
      made: i64;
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
        waiters: __BroadcastWaiter[];
        made: i64;
      }>;
    }>({
      held: new Lock<{
        ring: T[];
        next: i64;
        capacity: i64;
        closed: boolean;
        waiters: __BroadcastWaiter[];
        made: i64;
      }>({
        ring: [],
        next: 0,
        capacity,
        closed: false,
        waiters: [],
        made: 0,
      }),
    });
  }
  // Holds the message for every subscriber, overwriting the oldest once 'capacity' are held, and
  // wakes those waiting. Sending on a closed Broadcast panics, as on a closed Channel.
  send(value: T): void {
    const sent = this.state.held.update((s) => {
      let woken: __BroadcastWaiter[] = [];
      if (s.closed) return { open: false, woken };
      if ((s.ring.length as i64) < s.capacity) s.ring.push(value);
      else s.ring[(s.next % s.capacity) as usize] = value;
      s.next++;
      while (s.waiters.length > 0) woken.push(s.waiters.pop()!);
      return { open: true, woken };
    });
    assert(sent.open, "send on a closed Broadcast");
    for (const w of sent.woken) w.bell.close();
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
      let all: __BroadcastWaiter[] = [];
      while (s.waiters.length > 0) all.push(s.waiters.pop()!);
      return all;
    });
    for (const w of woken) w.bell.close();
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
      waiters: __BroadcastWaiter[];
      made: i64;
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
        waiters: __BroadcastWaiter[];
        made: i64;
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
          return {
            values,
            seq: first,
            skipped: first - seq,
            closed: false,
            id: 0,
          };
        if (seq < s.next) {
          values.push(s.ring[(seq % s.capacity) as usize].clone());
          return { values, seq: seq + 1, skipped: 0, closed: false, id: 0 };
        }
        if (!s.closed) {
          s.made += 1;
          s.waiters.push({ id: s.made, bell: kept });
        }
        return { values, seq, skipped: 0, closed: s.closed, id: s.made };
      });
      this.seq = got.seq;
      if (got.skipped > 0) throw new LaggedError(got.skipped);
      if (got.values.length > 0) return got.values.pop() as T;
      if (got.closed) return null;
      using _turn = new __BroadcastTurn<T>(
        this.clone(),
        got.id,
        waiter.clone(),
      );
      await waiter.receive();
    }
  }
  // A bell is closed only once its waiter is out of the line.
  __leave(id: i64, bell: Ref<Channel<boolean>>): void {
    if (bell.isClosed) return;
    this.state.held.update((s) => {
      const at = s.waiters.findIndex((w) => w.id === id);
      if (at >= 0) s.waiters.splice(at, 1);
    });
  }
}
type __BroadcastWaiter = { id: i64; bell: Channel<boolean> };
// A 'receive()' waiting for a message: dropped before one is sent, it leaves the line.
class __BroadcastTurn<T> {
  private receiver: BroadcastReceiver<T>;
  private id: i64;
  private bell: Channel<boolean>;
  constructor(receiver: BroadcastReceiver<T>, id: i64, bell: Channel<boolean>) {
    this.receiver = receiver;
    this.id = id;
    this.bell = bell;
  }
  [Symbol.dispose]() {
    this.receiver.__leave(this.id, this.bell);
  }
}
