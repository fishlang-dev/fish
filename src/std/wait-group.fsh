// A count of work still running, as Go's sync.WaitGroup: 'add' before starting each piece, 'done'
// as each ends, and 'wait' until the count is zero, at once if it is already. Clones share it.
class WaitGroup {
  private state: shared<{
    held: Lock<{ count: i64; waiters: Channel<boolean>[] }>;
  }>;
  constructor() {
    this.state = shared<{
      held: Lock<{ count: i64; waiters: Channel<boolean>[] }>;
    }>({
      held: new Lock<{ count: i64; waiters: Channel<boolean>[] }>({
        count: 0,
        waiters: [],
      }),
    });
  }
  // Adds n to the count, which may be negative; reaching zero wakes every waiter. Going below zero
  // panics, as Go's does: a 'done' with no 'add' for it.
  add(n?: i64): void {
    const by = n ?? 1;
    const changed = this.state.held.update((s) => {
      s.count += by;
      let woken: Channel<boolean>[] = [];
      if (s.count === 0)
        while (s.waiters.length > 0) woken.push(s.waiters.pop()!);
      return { count: s.count, woken };
    });
    assert(
      changed.count >= 0,
      "a WaitGroup's count can't go below zero: 'done' was called more times than 'add' added",
    );
    for (const w of changed.woken) w.close();
  }
  done(): void {
    this.add(-1);
  }
  async wait(): Promise<void> {
    const waiter = new Channel<boolean>(1);
    const kept = waiter.clone();
    const zero = this.state.held.update((s) => {
      if (s.count === 0) return true;
      s.waiters.push(kept);
      return false;
    });
    if (!zero) await waiter.receive();
  }
}
