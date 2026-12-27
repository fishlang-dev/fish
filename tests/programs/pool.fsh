// case: pool_reuse
// expect: 1 2 0
// expect: 2 2
// expect: 1 1
// expect: closed 2
// expect: closed 1
// A dropped guard puts its value back, the most recently returned first, and frees its turn.
import { Pool } from "std:pool";
class Conn {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log("closed", this.id);
  }
}
class Factory {
  made: shared<{ n: Atomic<i64> }> = shared({ n: new Atomic(0) });
  async create(): Promise<Conn> {
    return new Conn(this.made.n.add(1) + 1);
  }
}
async function main(): Promise<void> {
  const pool = new Pool<Conn>(new Factory(), { max: 2 });
  {
    const a = await pool.acquire();
    using b = await pool.acquire();
    console.log(a.get().id, b.get().id, pool.available);
  }
  console.log(pool.idle, pool.available);
  {
    const c = await pool.acquire();
    console.log(c.get().id, pool.idle);
  }
}
// case: pool_max_tasks
// expect: true true true
// At most max values are out at once; tasks past that wait for a guard to drop.
import { Pool } from "std:pool";
class Conn {
  busy: i64 = 0;
}
type Seen = shared<{ made: Atomic<i64>; inside: Atomic<i64>; most: Atomic<i64> }>;
class Factory {
  seen: Seen;
  constructor(seen: Seen) {
    this.seen = seen;
  }
  async create(): Promise<Conn> {
    this.seen.made.add(1);
    return new Conn();
  }
}
async function work(pool: Pool<Conn>, seen: Seen): Promise<void> {
  let g = await pool.acquire();
  g.mut().busy += 1;
  const now = seen.inside.add(1) + 1;
  if (now > seen.most.load()) seen.most.store(now);
  await sleep(5);
  seen.inside.sub(1);
}
async function main(): Promise<void> {
  const seen: Seen = shared({ made: new Atomic(0), inside: new Atomic(0), most: new Atomic(0) });
  const pool = new Pool<Conn>(new Factory(seen.clone()), { max: 2 });
  let hs: JoinHandle<void>[] = [];
  for (let i = 0; i < 8; i++) hs.push(spawn(work(pool.clone(), seen.clone())));
  for (let i = 0; i < 8; i++) {
    const h = hs.pop()!;
    await h;
  }
  const made = seen.made.load();
  console.log(seen.most.load() <= 2, made <= 2, pool.idle === made as usize);
}
// case: pool_validate
// expect: 1 1
// expect: closed 1
// expect: 2
// expect: closed 2
// An idle value validate refuses is dropped and another made in its place.
import { Pool } from "std:pool";
class Conn {
  id: i64;
  uses: i64 = 0;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log("closed", this.id);
  }
}
class Factory {
  made: shared<{ n: Atomic<i64> }> = shared({ n: new Atomic(0) });
  async create(): Promise<Conn> {
    return new Conn(this.made.n.add(1) + 1);
  }
  async validate(c: Ref<Conn>): Promise<boolean> {
    return c.uses < 2;
  }
}
async function main(): Promise<void> {
  const pool = new Pool<Conn>(new Factory());
  {
    let a = await pool.acquire();
    a.mut().uses += 1;
  }
  {
    let b = await pool.acquire();
    b.mut().uses += 1;
    console.log(b.get().id, b.get().uses - 1);
  }
  const c = await pool.acquire();
  console.log(c.get().id);
}
// case: pool_discard
// expect: closed 1
// expect: 0 1
// A discarded value is dropped rather than put back; its turn still frees with the guard.
import { Pool } from "std:pool";
class Conn {
  [Symbol.dispose](): void {
    console.log("closed", 1);
  }
}
async function main(): Promise<void> {
  const pool = new Pool<Conn>({
    async create(): Promise<Conn> {
      return new Conn();
    },
  }, { max: 1 });
  {
    let g = await pool.acquire();
    g.discard();
  }
  console.log(pool.idle, pool.available);
}
// case: pool_idle_timeout
// expect: 1
// expect: closed 1
// expect: 2
// expect: closed 2
// A value idle past idleTimeout is dropped the next time the pool is used, not handed out.
import { Pool } from "std:pool";
class Conn {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log("closed", this.id);
  }
}
class Factory {
  made: shared<{ n: Atomic<i64> }> = shared({ n: new Atomic(0) });
  async create(): Promise<Conn> {
    return new Conn(this.made.n.add(1) + 1);
  }
}
async function main(): Promise<void> {
  const pool = new Pool<Conn>(new Factory(), { idleTimeout: 30 });
  {
    const a = await pool.acquire();
    console.log(a.get().id);
  }
  await sleep(60);
  const b = await pool.acquire();
  console.log(b.get().id);
}
// case: pool_defaults
// expect: 42 9 10
// expect: 1 10
// With no options a pool lets 10 out at once and keeps idle values forever.
import { Pool } from "std:pool";
class Conn {
  id: i64 = 42;
}
async function main(): Promise<void> {
  const pool = new Pool<Conn>({
    async create(): Promise<Conn> {
      return new Conn();
    },
  });
  {
    using g = await pool.acquire();
    console.log(g.get().id, pool.available, pool.max);
  }
  console.log(pool.idle, pool.available);
}
// case: pool_null_value
// expect: null
// expect: null
// expect: null
// expect: 1 1
import { Pool } from "std:pool";
class Factory {
  made: shared<{ n: Atomic<i64> }> = shared({ n: new Atomic(0) });
  async create(): Promise<string | null> {
    this.made.n.add(1);
    return null;
  }
}
async function main(): Promise<void> {
  const made = shared({ n: new Atomic(0) });
  let factory = new Factory();
  factory.made = made.clone();
  const pool = new Pool<string | null>(factory);
  for (let i = 0; i < 3; i++) {
    using held = await pool.acquire();
    console.log(held.get());
  }
  console.log(made.n.load(), pool.idle);
}
