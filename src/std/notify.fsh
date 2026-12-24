// Wakes tasks waiting on it, as Tokio's Notify does: 'notifyOne' wakes the task waiting longest, or
// with none waiting leaves one permit the next 'notified' takes at once; 'notifyAll' wakes every task
// waiting now and leaves no permit. Clones share it. A waiter is a one-shot channel the wake closes,
// a notifyOne leaving a value in it, so a 'notified()' dropped before it runs hands that one on.
class Notify {
  private state: shared<{
    held: Lock<{ waiters: __NotifyWaiter[]; permit: boolean; made: i64 }>;
  }>;
  constructor() {
    this.state = shared<{
      held: Lock<{ waiters: __NotifyWaiter[]; permit: boolean; made: i64 }>;
    }>({
      held: new Lock<{
        waiters: __NotifyWaiter[];
        permit: boolean;
        made: i64;
      }>({ waiters: [], permit: false, made: 0 }),
    });
  }
  // Waits for a notifyOne or notifyAll after the call, or takes a permit a notifyOne left before it.
  async notified(): Promise<void> {
    const waiter = new Channel<boolean>(1);
    const kept = waiter.clone();
    const id = this.state.held.update((s): i64 => {
      if (s.permit) {
        s.permit = false;
        return 0;
      }
      s.made += 1;
      s.waiters.push({ id: s.made, bell: kept });
      return s.made;
    });
    if (id === 0) return;
    using _turn = new __NotifyTurn(this.clone(), id, waiter.clone());
    await waiter.receive();
  }
  notifyOne(): void {
    // Rung under the lock, so a waiter leaving finds itself still in line or its wake in its bell.
    this.state.held.update((s) => {
      if (s.waiters.length === 0) s.permit = true;
      else s.waiters.shift()!.bell.settle(true);
    });
  }
  notifyAll(): void {
    const woken = this.state.held.update((s) => {
      let all: __NotifyWaiter[] = [];
      while (s.waiters.length > 0) all.push(s.waiters.pop()!);
      return all;
    });
    for (const w of woken) w.bell.close();
  }
  __leave(id: i64, bell: Ref<Channel<boolean>>): void {
    // A bell is closed only once its waiter is out of the line, so one woken has nothing to find
    // there; an open one may be out too, as notifyAll closes them after it empties the line.
    if (!bell.isClosed)
      this.state.held.update((s) => {
        const at = s.waiters.findIndex((w) => w.id === id);
        if (at >= 0) s.waiters.splice(at, 1);
      });
    if (bell.tryReceive() === true) this.notifyOne();
  }
}
type __NotifyWaiter = { id: i64; bell: Channel<boolean> };
// A 'notified()' waiting: ended, woken or dropped, it leaves the line, passing on a wake it was given
// and never took.
class __NotifyTurn {
  private notify: Notify;
  private id: i64;
  private bell: Channel<boolean>;
  constructor(notify: Notify, id: i64, bell: Channel<boolean>) {
    this.notify = notify;
    this.id = id;
    this.bell = bell;
  }
  [Symbol.dispose]() {
    this.notify.__leave(this.id, this.bell);
  }
}
