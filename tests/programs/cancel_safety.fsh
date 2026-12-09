// W0012: state that outlives a future, changed on both sides of an await its cancellation could
// stop at. A case stating the W0001 warning is checked to give no other, so it proves W0012 quiet.
// case: cancel_gauge
// warning: cancelling at this await leaves 'gauge' with what was written to it before and not what is written after
// expect: 0
async function work(gauge: shared<{ inside: Atomic<i64> }>): Promise<void> {
  gauge.inside.add(1);
  await sleep(1);
  gauge.inside.sub(1);
}

async function main() {
  const gauge = shared({ inside: new Atomic(0) });
  await work(gauge.clone());
  console.log(gauge.inside.load());
}
// case: cancel_taken_and_returned
// warning: cancelling at this await leaves 'this' with what was written to it before and not what is written after
// expect: 2 1
class Pool {
  free: i64[] = [1, 2];
  async use(this: Mut<this>): Promise<i64> {
    const conn = this.free.pop()!;
    await yieldNow();
    this.free.push(conn);
    return conn;
  }
}

async function main() {
  let pool = new Pool();
  const got = await pool.use();
  console.log(got, pool.free[0]);
}
// case: cancel_mut_parameter
// warning: cancelling at this await leaves 'seen' with what was written to it before and not what is written after
// expect: 0
async function track(seen: Mut<Set<i64>>, id: i64): Promise<void> {
  seen.add(id);
  await sleep(1);
  seen.delete(id);
}

async function main() {
  let seen = new Set<i64>();
  await track(seen, 7);
  console.log(seen.size);
}
// case: cancel_quiet_appending_awaited
// warning: unused variable 'unused'
// expect: 3
async function chunk(): Promise<i64[]> {
  await yieldNow();
  return [1, 2, 3];
}

class Reader {
  buffer: i64[] = [];
  start: i64 = 0;
  async fill(this: Mut<this>): Promise<void> {
    if (this.start > 0) {
      this.buffer.splice(0, this.start);
      this.start = 0;
    }
    const got = await chunk();
    for (const b of got) this.buffer.push(b);
  }
}

async function main() {
  const unused = 0;
  let r = new Reader();
  await r.fill();
  console.log(r.buffer.length);
}
// case: cancel_quiet_branch_returns
// warning: unused variable 'unused'
// expect: 1
class Queue {
  items: i64[] = [];
  async next(this: Mut<this>): Promise<i64> {
    while (true) {
      if (this.items.length > 0) {
        const v = this.items.shift()!;
        return v;
      }
      await yieldNow();
      this.items.push(1);
    }
  }
}

async function main() {
  const unused = 0;
  let q = new Queue();
  console.log(await q.next());
}
// case: cancel_quiet_local
// warning: unused variable 'unused'
// expect: 2
async function build(): Promise<i64> {
  let xs: i64[] = [];
  xs.push(1);
  await yieldNow();
  xs.push(2);
  return xs.length as i64;
}

async function main() {
  const unused = 0;
  console.log(await build());
}
