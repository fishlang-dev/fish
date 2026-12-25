// A loop in an async function may stop where it comes round, when nothing it lends is held over,
// so a task that computes for long doesn't keep the others on its worker from running.

// case: preempt_one_worker
// env: FISH_WORKERS=1
// expect: tick
// expect: spun
async function spin(): Promise<i64> {
  const start = Date.now();
  let n = 0;
  while (Date.now() - start < 300) n++;
  return n;
}
async function tick(): Promise<void> {}
async function main() {
  const began = Date.now();
  const spinning = spawn(spin());
  await sleep(20);
  const ticking = spawn(tick());
  await ticking;
  // Had the spinning task kept the worker, nothing else would run until it ended.
  console.log(Date.now() - began < 200 ? "tick" : "late");
  const n = await spinning;
  console.log(n > 0 ? "spun" : "never");
}
// case: preempt_loops
// mode: llvm
// ir: call i32 @fsh_rt_preempt()
async function count(limit: i64): Promise<i64> {
  let total = 0;
  for (let i = 0; i < limit; i++) total += i;
  let j = 0;
  do {
    j++;
  } while (j < limit);
  return total + j;
}
async function main() {
  console.log(await count(10));
}
// case: preempt_not_while_lent
// mode: llvm
// ir-not: call i32 @fsh_rt_preempt()
async function sum(xs: Ref<i64[]>): Promise<i64> {
  let total = 0;
  let i: usize = 0;
  while (i < xs.length) {
    total += xs[i];
    i++;
  }
  return total;
}
async function main() {
  const xs = [1, 2, 3];
  console.log(await sum(xs));
}
// case: preempt_not_sync
// mode: llvm
// ir-not: call i32 @fsh_rt_preempt()
function count(limit: i64): i64 {
  let total = 0;
  for (let i = 0; i < limit; i++) total += i;
  return total;
}
async function main() {
  console.log(count(10));
}
// case: preempt_slow_body
// env: FISH_WORKERS=1
// expect: tick
// A loop is timed by the clock, not by how often it comes round: one with a slow body stops too.
function work(ms: i64): i64 {
  const start = Date.now();
  let n = 0;
  while (Date.now() - start < ms) n++;
  return n;
}
async function spin(): Promise<i64> {
  let n = 0;
  for (let i = 0; i < 200; i++) n += work(5);
  return n;
}
async function main() {
  const spinning = spawn(spin());
  const began = Date.now();
  await sleep(20);
  console.log(Date.now() - began < 500 ? "tick" : "late");
  await spinning;
}
// case: preempt_busy_queue
// env: FISH_WORKERS=1
// expect: woken
// expect: answered hello
// Two tasks that keep waking each other never leave their worker without work, and a timer, a
// blocking task's end and a socket still wake others there. The two run until main ends.
async function pass(from: Channel<i64>, to: Channel<i64>): Promise<void> {
  while (true) {
    const n = await from.receive();
    if (n === undefined) return;
    await to.send(n);
  }
}
async function echo(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
  const got = await conn.read(10);
  await conn.write(got);
}
async function main(): Promise<void> throws IoError {
  const there = new Channel<i64>(2);
  const back = new Channel<i64>(2);
  spawn(pass(there.clone(), back.clone()));
  spawn(pass(back.clone(), there.clone()));
  await there.send(1);
  for (let i = 0; i < 5; i++) await sleep(2);
  await spawnBlocking(() => work(2));
  console.log("woken");
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const echoed = spawn(echo(listener.clone()));
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  await conn.write(new TextEncoder().encode("hello"));
  const got = await conn.read(10);
  console.log("answered", new TextDecoder().decode(got));
  await echoed;
}
function work(ms: i64): i64 {
  const start = Date.now();
  let n = 0;
  while (Date.now() - start < ms) n++;
  return n;
}

// case: preempt_not_while_a_tested_part_is_named
// mode: llvm
// ir-not: call i32 @fsh_rt_preempt()
// An `if`'s names point into the copy of what a shared value holds, which a stop would drop.
type U = { k: "a"; v: string[] } | { k: "b" };
async function f(r: shared<{ i: { u: U } }>): Promise<i64> {
  let t = 0;
  if (r.i.u matches { k: "a", v }) {
    for (let i = 0; i < 1000; i++) t = (t * 7 + i) % 1000003;
    console.log(v.length, v[0]);
  }
  return t;
}
async function main(): Promise<void> {
  const u: U = { k: "a", v: ["x"] };
  await f(shared({ i: { u } }));
}

// case: preempt_keeps_a_tested_part
// env: FISH_WORKERS=1
// expect: true
type U = { k: "a"; v: string[] } | { k: "b" };
async function f(r: shared<{ i: { u: U } }>): Promise<boolean> {
  let t = 0;
  if (r.i.u matches { k: "a", v }) {
    for (let i = 0; i < 20000000; i++) t = (t * 7 + i) % 1000003;
    return v.length === 1 && v[0] === "x".repeat(30) && t >= 0;
  }
  return false;
}
async function main(): Promise<void> {
  const u: U = { k: "a", v: ["x".repeat(30)] };
  console.log(await spawn(f(shared({ i: { u } }))));
}

// case: preempt_not_partway_through_an_expression
// expect: n2 [ 'n', '2' ] n 7
// A stop inside such a match would lose the values made before it.
function some(): string[] | null {
  return ["m", "m"];
}
function name(): string {
  return "n".repeat(1);
}
async function f(): Promise<void> {
  let t = 0;
  const added =
    name() +
    match (some()) {
      case null => "",
      case Some(v) => {
        for (let i = 0; i < 10; i++) t += i;
        return String(v.length);
      },
    };
  const listed = [
    name(),
    match (some()) {
      case null => "",
      case Some(v) => {
        for (let i = 0; i < 10; i++) t += i;
        return String(v.length);
      },
    },
  ];
  const held = {
    a: name(),
    b: match (some()) {
      case null => 0,
      case Some(v) => {
        while (t > 80) t--;
        return v.length + 5;
      },
    },
  };
  console.log(added, listed, held.a, held.b);
}
async function main(): Promise<void> {
  await f();
}

// case: preempt_in_a_match_whose_value_is_used
// env: FISH_WORKERS=1
// expect: 7 7 8 9 x7y 7 true
// Such a match runs before its statement holds a value, so a loop in its arm lets the task it
// waits for run.
type Flag = shared<{ asked: Atomic<i64>; given: Atomic<i64> }>;
const LIMIT = 100000000;
async function answers(flag: Flag): Promise<void> {
  while (flag.given.load() < 6) {
    flag.given.store(flag.asked.load());
    await yieldNow();
  }
}
function sum(a: i64, b: i64): i64 {
  return a + b;
}
async function waits(flag: Flag, n: i64): Promise<string> {
  let t: i64 = 0;
  let plain = 0;
  plain = match (n) {
    case 30 => {
      flag.asked.add(1);
      while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
      return 7;
    },
    case _ => 2,
  };
  let held = { n: 0 };
  held.n = match (n) {
    case 30 => {
      flag.asked.add(1);
      while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
      return 7;
    },
    case _ => 2,
  };
  const added =
    1 +
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    };
  const passed = sum(
    2,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  const text = `x${match (n) {
    case 30 => {
      flag.asked.add(1);
      while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
      return 7;
    },
    case _ => 2,
  }}y`;
  const picked =
    n > 3
      ? match (n) {
          case 30 => {
            flag.asked.add(1);
            while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
            return 7;
          },
          case _ => 2,
        }
      : 0;
  return `${plain} ${held.n} ${added} ${passed} ${text} ${picked} ${t < LIMIT}`;
}
async function main(): Promise<void> {
  const flag: Flag = shared({
    asked: new Atomic<i64>(0),
    given: new Atomic<i64>(0),
  });
  const other = spawn(answers(flag.clone()));
  console.log(await spawn(waits(flag.clone(), 30)));
  flag.given.store(6);
  await other;
}

// case: preempt_in_a_match_after_a_constant
// env: FISH_WORKERS=1
// expect: logged 7
// expect: 6 12 ks7 7 7 7 8 8 x7 true 8 true
// A constant is in no register or slot a stop would lose, wherever it is written.
type Flag = shared<{ asked: Atomic<i64>; given: Atomic<i64> }>;
const LIMIT = 100000000;
async function answers(flag: Flag): Promise<void> {
  while (flag.given.load() < 99) {
    if (flag.given.load() < flag.asked.load())
      flag.given.store(flag.asked.load());
    await yieldNow();
  }
}
const K = 5;
const KS = "ks";
enum Side {
  Left,
  Right,
}
function sideOf(_s: Side, n: i64): i64 {
  return n;
}
function maybe(_n: i64 | null, n: i64): i64 {
  return n;
}
function joined(s: string, n: i64): string {
  return s + String(n);
}
function big(_b: bigint, n: i64): i64 {
  return n;
}
function called(f: () => i64, n: i64): i64 {
  return f() + n;
}
function sum(a: i64, b: i64): i64 {
  return a + b;
}
async function waits(flag: Flag, n: i64): Promise<string> {
  let t: i64 = 0;
  const negative =
    -1 +
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    };
  const named =
    K +
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    };
  const text = joined(
    KS,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  const side = sideOf(
    Side.Left,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  const none = maybe(
    undefined,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  const large = big(
    1n,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  const arrow = called(
    () => 1,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  const cast =
    (1 as i64) +
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    };
  const plain = joined(
    `x`,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  let both = true;
  both &&= match (n) {
    case 30 => {
      flag.asked.add(1);
      while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
      return true;
    },
    case _ => false,
  };
  const piped =
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    } |> sum(%, 1);
  console.log(
    "logged",
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  return `${negative} ${named} ${text} ${side} ${none} ${large} ${arrow} ${cast} ${plain} ${both} ${piped} ${t < LIMIT}`;
}
async function main(): Promise<void> {
  const flag: Flag = shared({
    asked: new Atomic<i64>(0),
    given: new Atomic<i64>(0),
  });
  const other = spawn(answers(flag.clone()));
  console.log(await spawn(waits(flag.clone(), 30)));
  flag.given.store(99);
  await other;
}

// case: preempt_in_an_argument_of_a_constructor
// env: FISH_WORKERS=1
// expect: x 7
// expect: ks 7
// expect: dropped ks
// expect: dropped x
// expect: stopped
// The instance is made once its arguments are, so a stop in one can't lose it.
type Flag = shared<{ asked: Atomic<i64>; given: Atomic<i64> }>;
const LIMIT = 100000000;
async function answers(flag: Flag): Promise<void> {
  while (flag.given.load() < 99) {
    if (flag.given.load() < flag.asked.load())
      flag.given.store(flag.asked.load());
    await yieldNow();
  }
}
const KS = "ks";
class Named {
  n: i64;
  name: string;
  constructor(name: string, n: i64) {
    this.name = name;
    this.n = n;
  }
  [Symbol.dispose](): void {
    console.log("dropped", this.name);
  }
}
async function waits(flag: Flag, n: i64): Promise<string> {
  let t: i64 = 0;
  const first = new Named(
    "x",
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  const second = new Named(
    KS,
    match (n) {
      case 30 => {
        flag.asked.add(1);
        while (flag.given.load() < flag.asked.load() && t < LIMIT) t++;
        return 7;
      },
      case _ => 2,
    },
  );
  console.log(first.name, first.n);
  console.log(second.name, second.n);
  return t < LIMIT ? "stopped" : "ran on";
}
async function main(): Promise<void> {
  const flag: Flag = shared({
    asked: new Atomic<i64>(0),
    given: new Atomic<i64>(0),
  });
  const other = spawn(answers(flag.clone()));
  console.log(await spawn(waits(flag.clone(), 30)));
  flag.given.store(99);
  await other;
}

// case: preempt_not_after_a_constant_made_an_option
// expect: 45 45
// The Option made of the constant is in a register, so a loop after it runs on.
function second(_n: i64 | null, n: i64): i64 {
  return n;
}
async function f(n: i64): Promise<string> {
  let t: i64 = 0;
  const given = second(
    3,
    match (n) {
      case 30 => {
        for (let i = 0; i < 10; i++) t += i;
        return t;
      },
      case _ => 0,
    },
  );
  return `${given} ${t}`;
}
async function main(): Promise<void> {
  console.log(await spawn(f(30)));
}

// case: preempt_not_after_a_receiver_or_an_object
// env: FISH_WORKERS=1
// expect: 701 31
// Both sit in slots a stop would lose, so the loop runs on until it is done.
class Base {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
  add(x: i64): i64 {
    return this.n * 100 + x;
  }
}
function both(p: { q: i64 }, n: i64): i64 {
  return p.q * 10 + n;
}
async function f(n: i64): Promise<string> {
  const start = performance.now();
  const added = new Base(7).add(
    match (n) {
      case 30 => {
        while (performance.now() < start + 60) {}
        return 1;
      },
      case _ => 0,
    },
  );
  const given = both(
    { q: 3 },
    match (n) {
      case 30 => {
        while (performance.now() < start + 120) {}
        return 1;
      },
      case _ => 0,
    },
  );
  return `${added} ${given}`;
}
async function main(): Promise<void> {
  console.log(await spawn(f(30)));
}
