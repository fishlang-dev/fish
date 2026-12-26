// case: future_dropped_in_place_task_aborted
// expect: task left 41
// expect: nested left 41
// expect: end
class Rows {
  items: string[];
  constructor(name: string) {
    this.items = [name];
  }
  [Symbol.dispose](): void {
    console.log(this.items[0]!, "left", this.items.length);
  }
}

class Rollback {
  constructor(public rows: Mut<Rows>) {}
  [Symbol.dispose](this: Mut<this>): void {
    for (let i = 0; i < 40; i++)
      this.rows.items.push(
        "undone " + i + ", as text long enough for the heap",
      );
  }
}

async function work(name: string, ms: i64): Promise<i64> {
  using rows = new Rows(name);
  using _undo = new Rollback(rows);
  await sleep(ms);
  return ms;
}

async function outer(name: string): Promise<i64> {
  return (await work(name, 5000)) + 1;
}

async function main(): Promise<void> {
  const task = spawn(work("task", 5000));
  await sleep(20);
  task.abort();
  await sleep(50);
  const nested = spawn(outer("nested"));
  await sleep(20);
  nested.abort();
  await sleep(50);
  console.log("end");
}
// case: future_dropped_in_place_race_loser
// expect: race left 41
// expect: too slow
class Rows {
  items: string[];
  constructor(name: string) {
    this.items = [name];
  }
  [Symbol.dispose](): void {
    console.log(this.items[0]!, "left", this.items.length);
  }
}

class Rollback {
  constructor(public rows: Mut<Rows>) {}
  [Symbol.dispose](this: Mut<this>): void {
    for (let i = 0; i < 40; i++)
      this.rows.items.push(
        "undone " + i + ", as text long enough for the heap",
      );
  }
}

async function work(name: string, ms: i64): Promise<i64> {
  using rows = new Rows(name);
  using _undo = new Rollback(rows);
  await sleep(ms);
  return ms;
}

async function late(ms: i64): Promise<i64> throws Error {
  await sleep(ms);
  throw new Error("too slow");
}

async function race(): Promise<i64> throws Error {
  return await Promise.race([work("race", 5000), late(20)]);
}

async function main(): Promise<void> {
  try {
    console.log(await race());
  } catch (e) {
    console.log(e.message);
  }
}
// case: future_dropped_in_place_all_rejected
// expect: done left 41
// expect: waiting left 41
// expect: too slow
class Rows {
  items: string[];
  constructor(name: string) {
    this.items = [name];
  }
  [Symbol.dispose](): void {
    console.log(this.items[0]!, "left", this.items.length);
  }
}

class Rollback {
  constructor(public rows: Mut<Rows>) {}
  [Symbol.dispose](this: Mut<this>): void {
    for (let i = 0; i < 40; i++)
      this.rows.items.push(
        "undone " + i + ", as text long enough for the heap",
      );
  }
}

async function work(name: string, ms: i64): Promise<i64> {
  using rows = new Rows(name);
  using _undo = new Rollback(rows);
  await sleep(ms);
  return ms;
}

async function late(ms: i64): Promise<i64> throws Error {
  await sleep(ms);
  throw new Error("too slow");
}

async function all(): Promise<usize> throws Error {
  const xs = await Promise.all([
    work("done", 0),
    work("waiting", 5000),
    late(50),
  ]);
  return xs.length;
}

async function main(): Promise<void> {
  try {
    console.log(await all());
  } catch (e) {
    console.log(e.message);
  }
}
// case: future_dropped_in_place_array_of_jobs
// expect: job 20 left 41
// expect: job 5000 left 41
// expect: job 6000 left 41
// expect: 20
class Rows {
  items: string[];
  constructor(name: string) {
    this.items = [name];
  }
  [Symbol.dispose](): void {
    console.log(this.items[0]!, "left", this.items.length);
  }
}

class Rollback {
  constructor(public rows: Mut<Rows>) {}
  [Symbol.dispose](this: Mut<this>): void {
    for (let i = 0; i < 40; i++)
      this.rows.items.push(
        "undone " + i + ", as text long enough for the heap",
      );
  }
}

async function work(name: string, ms: i64): Promise<i64> {
  using rows = new Rows(name);
  using _undo = new Rollback(rows);
  await sleep(ms);
  return ms;
}

async function main(): Promise<void> {
  const jobs = [5000, 20, 6000].map((ms) => work("job " + ms, ms));
  console.log(await Promise.race(jobs));
}
