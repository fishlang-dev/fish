// Wakes tasks waiting on it, as Tokio's Notify does: 'notifyOne' wakes the task waiting longest, or
// with none waiting leaves one permit the next 'notified' takes at once; 'notifyAll' wakes every task
// waiting now and leaves no permit. Clones share it. A waiter is a one-shot channel the wake closes.
// ponytail: a 'notified()' dropped before it is woken keeps its place, so a notifyOne can go to it
// and wake nobody; count waiters on a drop hook if that loses wakes in practice.
class Notify {
  private state: shared<{
    held: Lock<{ waiters: Channel<boolean>[]; permit: boolean }>;
  }>;
  constructor() {
    this.state = shared<{
      held: Lock<{ waiters: Channel<boolean>[]; permit: boolean }>;
    }>({
      held: new Lock<{ waiters: Channel<boolean>[]; permit: boolean }>({
        waiters: [],
        permit: false,
      }),
    });
  }
  // Waits for a notifyOne or notifyAll after the call, or takes a permit a notifyOne left before it.
  async notified(): Promise<void> {
    const waiter = new Channel<boolean>(1);
    const kept = waiter.clone();
    const ready = this.state.held.update((s) => {
      if (s.permit) {
        s.permit = false;
        return true;
      }
      s.waiters.push(kept);
      return false;
    });
    if (!ready) await waiter.receive();
  }
  notifyOne(): void {
    const woken = this.state.held.update((s): Channel<boolean> | null => {
      if (s.waiters.length === 0) {
        s.permit = true;
        return null;
      }
      return s.waiters.shift()!;
    });
    if (woken !== null) woken.close();
  }
  notifyAll(): void {
    const woken = this.state.held.update((s) => {
      let all: Channel<boolean>[] = [];
      while (s.waiters.length > 0) all.push(s.waiters.pop()!);
      return all;
    });
    for (const w of woken) w.close();
  }
}
