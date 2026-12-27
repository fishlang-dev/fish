// A count of work still running, as Go's sync.WaitGroup: 'add' before starting each piece, 'done'
// as each ends, and 'wait' until the count is zero, at once if it is already. Clones share it.
class WaitGroup {
  private state: shared<{
    held: Lock<{ count: i64; waiters: __WaitGroupWaiter[]; made: i64 }>;
  }>;
  constructor() {
    this.state = shared<{
      held: Lock<{ count: i64; waiters: __WaitGroupWaiter[]; made: i64 }>;
    }>({
      held: new Lock<{ count: i64; waiters: __WaitGroupWaiter[]; made: i64 }>({
        count: 0,
        waiters: [],
        made: 0,
      }),
    });
  }
  // Adds n to the count, which may be negative; reaching zero wakes every waiter. Going below zero
  // panics, as Go's does: a 'done' with no 'add' for it.
  add(n?: i64): void {
    const by = n ?? 1;
    const changed = this.state.held.update((s) => {
      s.count += by;
      let woken: __WaitGroupWaiter[] = [];
      if (s.count === 0)
        while (s.waiters.length > 0) woken.push(s.waiters.pop()!);
      return { count: s.count, woken };
    });
    assert(
      changed.count >= 0,
      "a WaitGroup's count can't go below zero: 'done' was called more times than 'add' added",
    );
    for (const w of changed.woken) w.bell.close();
  }
  done(): void {
    this.add(-1);
  }
  async wait(): Promise<void> {
    const waiter = new Channel<boolean>(1);
    const kept = waiter.clone();
    const id = this.state.held.update((s): i64 => {
      if (s.count === 0) return 0;
      s.made += 1;
      s.waiters.push({ id: s.made, bell: kept });
      return s.made;
    });
    if (id === 0) return;
    using _turn = new __WaitGroupTurn(this.clone(), id, waiter.clone());
    await waiter.receive();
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
type __WaitGroupWaiter = { id: i64; bell: Channel<boolean> };
// A 'wait()' under way: dropped before the count is zero, it leaves the line.
class __WaitGroupTurn {
  private group: WaitGroup;
  private id: i64;
  private bell: Channel<boolean>;
  constructor(group: WaitGroup, id: i64, bell: Channel<boolean>) {
    this.group = group;
    this.id = id;
    this.bell = bell;
  }
  [Symbol.dispose]() {
    this.group.__leave(this.id, this.bell);
  }
}
