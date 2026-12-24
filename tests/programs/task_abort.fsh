// `handle.abort()` cancels a spawned task where it waits, running each `finally` it is inside, and `handle.isFinished` says whether it is
// done; awaiting an aborted task through `join()` throws a TaskPanic saying so, and awaiting it
// plainly panics, as tokio's `handle.await.unwrap()` does.
// case: task_abort_join
// expect: false
// expect: the task was aborted
// expect: true
async function forever(): Promise<i64> {
  await sleep(60000);
  console.log("never");
  return 1;
}
async function main() {
  const h = spawn(forever());
  await yieldNow();
  console.log(h.isFinished);
  h.abort();
  const j = h.join();
  try {
    await j;
  } catch (e) {
    console.log(e.message);
  }
  console.log(true);
}

// case: task_abort_finished
// expect: true
// expect: 2
async function two(): Promise<i64> { return 2; }
async function main() {
  const h = spawn(two());
  await sleep(20);
  console.log(h.isFinished);
  h.abort();
  const v = await h;
  console.log(v);
}

// case: task_abort_await_panics
// panic: a task this awaited was aborted
async function forever(): Promise<i64> {
  await sleep(60000);
  return 1;
}
async function main() {
  const h = spawn(forever());
  h.abort();
  const v = await h;
  console.log(v);
}

// case: task_abort_borrowed
// expect: true
async function forever(): Promise<void> { await sleep(60000); }
function stop(h: Ref<JoinHandle<void>>) { h.abort(); }
async function main() {
  const h = spawn(forever());
  stop(h);
  await sleep(20);
  console.log(h.isFinished);
}

// case: task_abort_arguments
// error: 'abort' takes no arguments
async function forever(): Promise<void> { await sleep(60000); }
async function main() {
  const h = spawn(forever());
  h.abort(1);
}

// case: task_abort_leaves_semaphore
// expect: aborted in line: ran
// expect: aborted holding: ran
// expect: aborted as its turn came: ran
// expect: 1
type Gate = { turns: Semaphore };
async function hold(g: shared<Gate>, ms: i64): Promise<string> {
  const _permit = await g.turns.acquire();
  await sleep(ms);
  return "ran";
}
async function limit(h: JoinHandle<string>): Promise<string> {
  return await Promise.race([h, late()]);
}
async function late(): Promise<string> {
  await sleep(3000);
  return "never woken";
}
async function main() {
  const g = shared<Gate>({ turns: new Semaphore(1) });
  {
    const holder = spawn(hold(g.clone(), 60));
    await sleep(10);
    const gone = spawn(hold(g.clone(), 0));
    await sleep(10);
    const next = spawn(hold(g.clone(), 0));
    await sleep(10);
    gone.abort();
    console.log("aborted in line:", await limit(next));
    await holder;
  }
  {
    const holder = spawn(hold(g.clone(), 60000));
    await sleep(10);
    const next = spawn(hold(g.clone(), 0));
    await sleep(10);
    holder.abort();
    console.log("aborted holding:", await limit(next));
  }
  {
    const holder = spawn(hold(g.clone(), 60000));
    await sleep(10);
    const gone = spawn(hold(g.clone(), 60000));
    await sleep(10);
    const next = spawn(hold(g.clone(), 0));
    await sleep(10);
    holder.abort();
    gone.abort();
    console.log("aborted as its turn came:", await limit(next));
  }
  console.log(g.turns.available());
}

// Whatever the aborted task waits in, it leaves the channel's line, so the next in line is woken.
// case: task_abort_leaves_channel
// expect: call: 7
// expect: all: 7
// expect: race: 7
// expect: array: 7
// expect: group: 7
// expect: generator: 7
// expect: sender: 1 3
async function recv(c: Channel<i64>): Promise<i64> {
  return (await c.receive()) ?? -1;
}
async function late(ms: i64): Promise<i64> {
  await sleep(ms);
  return -2;
}
async function all(c: Channel<i64>): Promise<void> {
  await Promise.all([recv(c.clone()), late(60000)]);
}
async function race(c: Channel<i64>): Promise<void> {
  await Promise.race([late(60000), recv(c.clone())]);
}
async function array(c: Channel<i64>): Promise<void> {
  let waits: Promise<i64>[] = [];
  waits.push(recv(c.clone()));
  waits.push(late(60000));
  await Promise.all(waits);
}
async function group(c: Channel<i64>): Promise<void> {
  await taskGroup(async (_g) => {
    await c.receive();
  });
}
async function* values(c: Channel<i64>): AsyncGenerator<i64> {
  while (true) yield (await c.receive()) ?? -1;
}
async function generator(c: Channel<i64>): Promise<void> {
  for await (const v of values(c)) console.log(v);
}
async function check(name: string, waiting: JoinHandle<void>, c: Channel<i64>): Promise<void> {
  await sleep(10);
  const next = spawn(recv(c.clone()));
  await sleep(10);
  waiting.abort();
  await sleep(10);
  await c.send(7);
  console.log(name, await Promise.race([next, late(1000)]));
}
async function put(c: Channel<i64>, v: i64): Promise<void> {
  await c.send(v);
}
async function called(c: Channel<i64>): Promise<void> {
  await recv(c);
}
async function main() {
  const c = new Channel<i64>(1);
  await check("call:", spawn(called(c.clone())), c.clone());
  await check("all:", spawn(all(c.clone())), c.clone());
  await check("race:", spawn(race(c.clone())), c.clone());
  await check("array:", spawn(array(c.clone())), c.clone());
  await check("group:", spawn(group(c.clone())), c.clone());
  await check("generator:", spawn(generator(c.clone())), c.clone());
  await c.send(1);
  const gone = spawn(put(c.clone(), 2));
  await sleep(10);
  spawn(put(c.clone(), 3));
  await sleep(10);
  gone.abort();
  await sleep(10);
  const first = await recv(c.clone());
  console.log("sender:", first, await Promise.race([recv(c.clone()), late(1000)]));
}

// A `finally` the task stopped inside runs, as it does for a lost race, whether the task stopped at
// an `await` or in a loop that lets others run.
// case: task_abort_runs_finally
// expect: inner
// expect: outer
// expect: the task was aborted
// expect: loop
// expect: whole
// expect: the task was aborted
async function inner(): Promise<void> {
  try {
    await sleep(60000);
  } finally {
    console.log("inner");
  }
}
async function outer(): Promise<void> {
  try {
    await inner();
    console.log("never");
  } finally {
    console.log("outer");
  }
}
async function loop(): Promise<void> {
  let n = 0;
  try {
    while (n >= 0) n = (n + 1) % 1000;
  } finally {
    console.log("loop");
    const start = Date.now();
    while (Date.now() - start < 40) n += 1;
    console.log("whole");
  }
}
async function stop(h: JoinHandle<void>): Promise<void> {
  await sleep(30);
  h.abort();
  try {
    await h.join();
  } catch (e) {
    console.log(e.message);
  }
}
async function main() {
  await stop(spawn(outer()));
  await stop(spawn(loop()));
}

// A `finally` that panics as its task is aborted ends the task with that panic.
// case: task_abort_finally_panics
// expect: true
// expect: false
// stderr: index out of bounds: the len is 0 but the index is 1
async function bad(): Promise<void> {
  try {
    await sleep(60000);
  } finally {
    const xs: i64[] = [];
    console.log(xs[1]);
  }
}
async function main() {
  const h = spawn(bad());
  await sleep(10);
  h.abort();
  await sleep(50);
  console.log(h.isFinished);
  try {
    await h.join();
  } catch (e) {
    console.log(e.message === "the task was aborted");
  }
}

// One future panicking ends the task that awaits it with others, and they leave what they wait on.
// case: task_panic_leaves_channel
// expect: all: 7
// expect: race: 7
// expect: array: 7
// expect: group: 7
// expect: nested: 7
async function recv(c: Channel<i64>): Promise<i64> {
  return (await c.receive()) ?? -1;
}
async function late(ms: i64): Promise<i64> {
  await sleep(ms);
  return -2;
}
async function boom(): Promise<i64> {
  await sleep(30);
  const xs: i64[] = [];
  return xs[1];
}
async function all(c: Channel<i64>): Promise<void> {
  await Promise.all([recv(c.clone()), boom()]);
}
async function race(c: Channel<i64>): Promise<void> {
  await Promise.race([boom(), recv(c.clone())]);
}
async function array(c: Channel<i64>): Promise<void> {
  let waits: Promise<i64>[] = [];
  waits.push(recv(c.clone()));
  waits.push(boom());
  await Promise.all(waits);
}
async function group(c: Channel<i64>): Promise<void> {
  await taskGroup(async (g) => {
    g.spawn(boom());
    await c.receive();
  });
}
async function two(): Promise<void> {
  await Promise.all([late(60000), boom()]);
}
async function nested(c: Channel<i64>): Promise<void> {
  await Promise.all([race2(c.clone()), two()]);
}
async function race2(c: Channel<i64>): Promise<void> {
  await Promise.race([recv(c.clone()), late(60000)]);
}
async function check(name: string, waiting: JoinHandle<void>, c: Channel<i64>): Promise<void> {
  await sleep(10);
  const next = spawn(recv(c.clone()));
  try {
    await waiting.join();
  } catch (_e) {}
  await c.send(7);
  console.log(name, await Promise.race([next, late(1000)]));
}
async function main() {
  const c = new Channel<i64>(1);
  await check("all:", spawn(all(c.clone())), c.clone());
  await check("race:", spawn(race(c.clone())), c.clone());
  await check("array:", spawn(array(c.clone())), c.clone());
  await check("group:", spawn(group(c.clone())), c.clone());
  await check("nested:", spawn(nested(c.clone())), c.clone());
}

// A 'finally' that panics while tasks waiting together are cancelled keeps none of the others in
// line, and doesn't replace the panic that cancelled them.
// case: task_cancel_finally_panics
// expect: all: index out of bounds: the len is 0 but the index is 2 7
// expect: race: index out of bounds: the len is 0 but the index is 2 7
// expect: settled: index out of bounds: the len is 0 but the index is 2 7
// expect: any: index out of bounds: the len is 0 but the index is 2 7
// expect: array: index out of bounds: the len is 0 but the index is 2 7
// expect: group: index out of bounds: the len is 0 but the index is 2 7
// expect: nested: index out of bounds: the len is 0 but the index is 2 7
// expect: disposer: index out of bounds: the len is 0 but the index is 3 7
// expect: panicked: index out of bounds: the len is 0 but the index is 1 7
// expect: array panicked: index out of bounds: the len is 0 but the index is 1 7
// expect: group panicked: a task this awaited panicked: index out of bounds: the len is 0 but the index is 1 7
async function recv(c: Channel<i64>): Promise<i64> {
  return (await c.receive()) ?? -1;
}
async function late(ms: i64): Promise<i64> {
  await sleep(ms);
  return -2;
}
async function boom(): Promise<i64> {
  await sleep(30);
  const xs: i64[] = [];
  return xs[1];
}
async function bad(): Promise<i64> {
  try {
    return await late(60000);
  } finally {
    const xs: i64[] = [];
    console.log(xs[2]);
  }
}
class Bad {
  [Symbol.dispose]() {
    const xs: i64[] = [];
    console.log(xs[3]);
  }
}
async function disposes(): Promise<i64> {
  try {
    using _b = new Bad();
    return await late(60000);
  } finally {
    console.error("left");
  }
}
async function all(c: Channel<i64>): Promise<void> {
  await Promise.all([bad(), recv(c)]);
}
async function race(c: Channel<i64>): Promise<void> {
  await Promise.race([bad(), recv(c)]);
}
async function settled(c: Channel<i64>): Promise<void> {
  await Promise.allSettled([bad(), recv(c)]);
}
async function any(c: Channel<i64>): Promise<void> {
  await Promise.any([bad(), recv(c)]);
}
async function array(c: Channel<i64>): Promise<void> {
  let waits: Promise<i64>[] = [];
  waits.push(bad());
  waits.push(recv(c));
  await Promise.all(waits);
}
async function group(c: Channel<i64>): Promise<void> {
  await taskGroup(async (g) => {
    g.spawn(late(1));
    await Promise.all([bad(), recv(c.clone())]);
  });
}
async function nested(c: Channel<i64>): Promise<void> {
  await Promise.all([all(new Channel<i64>(1)), recv(c)]);
}
async function disposer(c: Channel<i64>): Promise<void> {
  await Promise.all([disposes(), recv(c)]);
}
async function panicked(c: Channel<i64>): Promise<void> {
  await Promise.all([bad(), recv(c), boom()]);
}
async function arrayPanicked(c: Channel<i64>): Promise<void> {
  let waits: Promise<i64>[] = [];
  waits.push(bad());
  waits.push(recv(c));
  waits.push(boom());
  await Promise.all(waits);
}
async function groupPanicked(c: Channel<i64>): Promise<void> {
  await taskGroup(async (g) => {
    g.spawn(boom());
    await Promise.all([bad(), recv(c.clone())]);
  });
}
async function check(name: string, waiting: JoinHandle<void>, c: Channel<i64>, abort: boolean): Promise<void> {
  await sleep(10);
  const next = spawn(recv(c.clone()));
  await sleep(5);
  if (abort) waiting.abort();
  let why = "finished";
  try {
    await waiting.join();
  } catch (e) {
    why = e.message;
  }
  await sleep(10);
  await c.send(7);
  console.log(name, why, await Promise.race([next, late(1000)]));
}
async function main() {
  const c = new Channel<i64>(1);
  await check("all:", spawn(all(c.clone())), c.clone(), true);
  await check("race:", spawn(race(c.clone())), c.clone(), true);
  await check("settled:", spawn(settled(c.clone())), c.clone(), true);
  await check("any:", spawn(any(c.clone())), c.clone(), true);
  await check("array:", spawn(array(c.clone())), c.clone(), true);
  await check("group:", spawn(group(c.clone())), c.clone(), true);
  await check("nested:", spawn(nested(c.clone())), c.clone(), true);
  await check("disposer:", spawn(disposer(c.clone())), c.clone(), true);
  await check("panicked:", spawn(panicked(c.clone())), c.clone(), false);
  await check("array panicked:", spawn(arrayPanicked(c.clone())), c.clone(), false);
  await check("group panicked:", spawn(groupPanicked(c.clone())), c.clone(), false);
}
// case: task_abort_while_waiting_for_a_permit
// expect: second
async function pass(gate: shared<{ s: Semaphore }>): Promise<void> {
  const _permit = await gate.s.acquire();
}
async function named(gate: shared<{ s: Semaphore }>, name: string): Promise<string> {
  await pass(gate);
  return name;
}
async function late(): Promise<string> { await sleep(5000); return "nobody"; }
async function main() {
  const gate = shared({ s: new Semaphore(0) });
  const first = spawn(named(gate.clone(), "first"));
  await sleep(20);
  const second = spawn(named(gate.clone(), "second"));
  await sleep(20);
  first.abort();
  while (!first.isFinished) await sleep(1);
  gate.s.addPermits(1);
  console.log(await Promise.race([second, late()]));
}

// case: task_abort_while_receiving
// expect: second got a value
async function take(from: Channel<string>, name: string): Promise<string> {
  const v = await from.receive();
  return `${name} got ${v ?? "nothing"}`;
}
async function late(): Promise<string> { await sleep(5000); return "nobody"; }
async function main() {
  const c = new Channel<string>(1);
  const first = spawn(take(c.clone(), "first"));
  await sleep(20);
  const second = spawn(take(c.clone(), "second"));
  await sleep(20);
  first.abort();
  while (!first.isFinished) await sleep(1);
  await c.send("a value");
  console.log(await Promise.race([second, late()]));
}

// case: task_abort_runs_finally_while_asleep
// expect: cleaned up
// expect: true
async function work(): Promise<void> {
  try {
    await sleep(60000);
    console.log("never");
  } finally {
    console.log("cleaned up");
  }
}
async function main() {
  const h = spawn(work());
  await sleep(20);
  h.abort();
  while (!h.isFinished) await sleep(1);
  console.log(h.isFinished);
}

// case: task_abort_leaves_a_generator_to_go_on
// expect: 1
type Held = shared<{ values: Lock<Dyn<AsyncGenerator<i64>>[]> }>;
class Lent {
  values: Dyn<AsyncGenerator<i64>>[];
  held: Held;
  constructor(values: Dyn<AsyncGenerator<i64>>, held: Held) {
    this.values = [values];
    this.held = held;
  }
  [Symbol.dispose](this: Mut<this>) {
    const values = this.values.pop();
    if (values !== null) this.held.values.update((v) => v.push(values));
  }
}
async function* counts(): AsyncGenerator<i64> {
  await sleep(200);
  yield 1;
}
async function next(held: Held): Promise<i64> {
  const values = held.values.update((v) => v.pop());
  if (values === null) return -1;
  using lent = new Lent(values, held.clone());
  const step = await lent.values[0].next();
  return step.done === false ? step.value : 0;
}
async function late(): Promise<i64> { await sleep(5000); return -2; }
async function main() {
  const values: Dyn<AsyncGenerator<i64>> = counts();
  const held: Held = shared({ values: new Lock([values]) });
  const h = spawn(next(held.clone()));
  await sleep(20);
  h.abort();
  while (!h.isFinished) await sleep(1);
  console.log(await Promise.race([late(), next(held)]));
}
