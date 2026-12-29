// case: channel_buffered_drop
// expect: sent
async function main() {
  const ch = new Channel<{ name: string; tags: string[] }>(4);
  await ch.send({ name: "a" + "", tags: ["x" + ""] });
  await ch.send({ name: "b" + "", tags: [] });
  const first = await ch.receive();
  await ch.send({ name: "c" + "", tags: ["y" + "", "z" + ""] });
  console.log("sent");
}
// case: channel_capacity
// panic: a channel's capacity must be at least 1
function main() {
  const n = 0;
  const ch = new Channel<i64>(n);
}
// spec: memory.waiting normative
// case: channel_capacity_too_large
// panic: a channel's capacity is too large to allocate
async function main() {
  const ch = new Channel<string>(2305843009213693952);
  for (let i = 0; i < 1000; i++) await ch.send("value " + i);
}
// case: channel_close
// expect: 30 true
async function produce(ch: Channel<i64>): Promise<i64> {
  for (let i = 1; i <= 30; i++) await ch.send(i);
  ch.close();
  return 0;
}

async function drain(ch: Channel<i64>): Promise<i64> {
  let count = 0;
  while (true) {
    const v = await ch.receive();
    if (v === null) break;
    count++;
  }
  return count;
}

async function main() {
  const ch = new Channel<i64>(3);
  const p = spawn(produce(ch.clone()));
  let consumers: JoinHandle<i64>[] = [];
  for (let n = 0; n < 3; n++) consumers.push(spawn(drain(ch.clone())));
  let total = 0;
  for (let n = 0; n < 3; n++) {
    const c = consumers.pop()!;
    const got = await c;
    total += got;
  }
  await p;
  const after = await ch.receive();
  console.log(total, after === null);
}
// case: channel_needs_type
// error: 'Channel' needs the type it carries, as in 'new Channel<string>(8)'
function main() {
  const ch = new Channel(8);
}
// case: channel_of_cell
// error: a 'Channel' carries values to other tasks, so it can't carry a 'Cell<i64>', which changes without a lock
function main() {
  const ch = new Channel<Cell<i64>>(8);
}
// case: channel_of_interface
// error: a 'Channel' can't hold a 'Named' yet: name a concrete type
interface Named {
  name: string;
}

function main() {
  const ch = new Channel<Named>(1);
}
// case: channel_of_option
// error: a 'Channel' can't carry 'i64 | null': 'receive' gives null once the channel is closed
async function main() {
  const ch = new Channel<i64 | null>(4);
}
// case: channel_producers
// expect: 600 true 600
type Item = { from: i64; seq: i64; label: string };

async function produce(ch: Channel<Item>, n: i64, count: shared<{ sent: Atomic<i64> }>): Promise<i64> {
  for (let i = 0; i < 100; i++) {
    await ch.send({ from: n, seq: i, label: "p" + n + ":" + i });
    count.sent.add(1);
  }
  return n;
}

async function consume(ch: Channel<Item>, wanted: i64): Promise<i64> {
  let last = [-1, -1, -1, -1, -1, -1];
  let good = 0;
  for (let i = 0; i < wanted; i++) {
    const v = await ch.receive();
    if (v !== null) {
      const at = v.from as usize;
      if (v.seq > last[at] && v.label.startsWith("p")) good++;
      last[at] = v.seq;
    }
  }
  return good;
}

async function main() {
  const ch = new Channel<Item>(2);
  const count = shared({ sent: new Atomic(0) });
  let producers: JoinHandle<i64>[] = [];
  let consumers: JoinHandle<i64>[] = [];
  for (let n = 0; n < 6; n++) producers.push(spawn(produce(ch.clone(), n, count.clone())));
  for (let n = 0; n < 4; n++) consumers.push(spawn(consume(ch.clone(), 150)));
  let good = 0;
  for (let n = 0; n < 4; n++) {
    const c = consumers.pop()!;
    const got = await c;
    good += got;
  }
  for (let n = 0; n < 6; n++) {
    const p = producers.pop()!;
    await p;
  }
  console.log(good, good === 600, count.sent.load());
}
// case: channel_send_closed
// panic: send on a closed channel
async function main() {
  const ch = new Channel<string>(2);
  ch.close();
  await ch.send("late" + "");
}
// case: channel_unawaited_send
// error: this Promise does nothing until it's awaited, since Fish's promises are lazy; add 'await'
async function main() {
  const ch = new Channel<string>(1);
  ch.send("dropped" + "");
}
// case: channel_unbounded
// expect: 1000 499500 true
async function main() {
  const ch = new Channel<i64>();
  for (let i = 0; i < 1000; i++) await ch.send(i);
  const tried = ch.trySend(1000);
  ch.close();
  let n = 0;
  let sum = 0;
  while (true) {
    const v = await ch.receive();
    if (v === null) break;
    if (v < 1000) sum += v;
    n++;
  }
  console.log(n - 1, sum, tried === null);
}
// case: channel_unbounded_wraps
// expect: a3 a4 b0 b1 b2 b3 b4 b5 b6 b7 b8 b9 b10 b11 b12 b13 b14 b15 b16 b17 b18 b19
async function main() {
  const ch = new Channel<string>();
  for (let i = 0; i < 5; i++) await ch.send("a" + i);
  for (let i = 0; i < 3; i++) await ch.receive();
  for (let i = 0; i < 20; i++) await ch.send("b" + i);
  ch.close();
  let got: string[] = [];
  while (true) {
    const v = await ch.receive();
    if (v === null) break;
    got.push(v);
  }
  console.log(got.join(" "));
}
// case: channel_waiting_at_exit
// expect: main done
async function stuck(ch: Channel<string>): Promise<i64> {
  const v = await ch.receive();
  return 1;
}

async function full(ch: Channel<string>): Promise<i64> {
  await ch.send("a" + "");
  await ch.send("b" + "");
  return 2;
}

async function main() {
  const empty = new Channel<string>(1);
  const busy = new Channel<string>(1);
  const a = spawn(stuck(empty.clone()));
  const b = spawn(full(busy.clone()));
  await sleep(30);
  console.log("main done");
}
// case: channel_loop_moves_values
// expect: 3 bytes
// expect: 1 bytes
// Each pass of a 'for await' over a Channel owns the value it received, so it can hand it over.
function size(bytes: u8[]): string {
  return String(bytes.length) + " bytes";
}
async function main() {
  const ch = new Channel<u8[]>(2);
  await ch.send([1 as u8, 2 as u8, 3 as u8]);
  await ch.send([4 as u8]);
  ch.close();
  for await (const b of ch) console.log(size(b));
}
// case: channel_try
// expect: true
// expect: true true
// expect: full, kept c
// expect: a
// expect: closed, kept d
// expect: b
// expect: true
function main() {
  const ch = new Channel<string>(2);
  const empty = ch.tryReceive();
  console.log(empty === null);
  const a = ch.trySend("a" + "");
  const b = ch.trySend("b" + "");
  console.log(a === null, b === null);
  const back = ch.trySend("c" + "");
  if (back !== null) console.log("full, kept", back);
  const first = ch.tryReceive();
  if (first !== null) console.log(first);
  ch.close();
  const refused = ch.trySend("d" + "");
  if (refused !== null) console.log("closed, kept", refused);
  const second = ch.tryReceive();
  if (second !== null) console.log(second);
  const last = ch.tryReceive();
  console.log(last === null);
}
// case: channel_try_wakes
// expect: 7
// expect: 9
async function take(ch: Channel<i64>): Promise<i64> {
  const v = await ch.receive();
  if (v === null) return -1;
  return v;
}

async function put(ch: Channel<i64>): Promise<void> {
  await ch.send(9);
}

async function main() {
  const ch = new Channel<i64>(1);
  const taker = spawn(take(ch.clone()));
  await sleep(10);
  ch.trySend(7);
  const took = await taker;
  console.log(took);
  ch.trySend(8);
  const putter = spawn(put(ch.clone()));
  await sleep(10);
  const got = ch.tryReceive();
  await putter;
  const next = ch.tryReceive();
  if (got !== null && next !== null) console.log(next);
}
// case: channel_inspect
// expect: 0 3 false
// expect: 2 3 false
// expect: 1 3 true
// expect: depth 1 of 3
async function depth(ch: Ref<Channel<string>>): Promise<void> {
  // A snapshot: other tasks may send or receive before it is printed.
  console.log(`depth ${ch.length} of ${ch.capacity}`);
}

async function main() {
  const ch = new Channel<string>(3);
  console.log(ch.length, ch.capacity, ch.isClosed);
  await ch.send("a");
  await ch.send("b");
  console.log(ch.length, ch.capacity, ch.isClosed);
  await ch.receive();
  ch.close();
  console.log(ch.length, ch.capacity, ch.isClosed);
  await depth(ch);
}
// case: channel_inspect_unknown
// error: property 'size' does not exist on type 'Channel<i64>'
function main() {
  const ch = new Channel<i64>(2);
  console.log(ch.size);
}
// case: channel_close_wakes_parked_sender
// panic: send on a closed channel
// Closing a full channel while a sender is already parked wakes that sender to fail.
async function closeLater(ch: Channel<string>): Promise<void> {
  await sleep(15);
  ch.close();
}

async function main() {
  const ch = new Channel<string>(1);
  await ch.send("first" + "");
  const _closer = spawn(closeLater(ch.clone()));
  await ch.send("second" + "");
}
// case: channel_cancel_forwards_wake
// expect: forwarded 20 true
// Cancelling a parked receiver that already took a wakeup forwards that wake to the second waiter.
async function firstWaiter(ch: Channel<i64>, signal: AbortSignal): Promise<i64> {
  try {
    const v = await ch.receive(signal);
    return v === null ? -1 : v;
  } catch (_e) {
    return -2;
  }
}

async function secondWaiter(ch: Channel<i64>): Promise<i64> {
  const v = await ch.receive();
  return v === null ? -1 : v;
}

async function main() {
  let received: i64 = 0;
  let forwarded: i64 = 0;
  for (let i: i64 = 1; i <= 20; i++) {
    const ch = new Channel<i64>(1);
    const ac = new AbortController();
    const w1 = spawn(firstWaiter(ch.clone(), ac.signal));
    await sleep(5);
    const w2 = spawn(secondWaiter(ch.clone()));
    await sleep(5);
    // send() pops w1 from c->receivers and stores i (capacity 1), returning immediately.
    // Aborting ac right away causes w1's fsh_rt_channel_leave to hit !mine && c->length > 0
    // and forward the wake to w2.
    await ch.send(i);
    ac.abort();
    const a = await w1;
    if (a === i) ch.close();
    const b = await w2;
    if (a === i || b === i) received++;
    if (a === -2 && b === i) forwarded++;
  }
  console.log("forwarded", received, forwarded > 0);
}
