// Broadcast: every message to every subscriber, with lagging subscribers told.
// case: broadcast
// expect: one two three
// expect: this receiver fell behind its Broadcast and missed 1 message 1
// expect: two
// expect: four
// expect: four true
async function firstOf(r: BroadcastReceiver<string>): Promise<string> throws LaggedError {
  const v = await r.receive();
  if (v === null) return "closed";
  return v;
}

async function main(): Promise<void> throws LaggedError {
  const b = new Broadcast<string>(2);
  let fast = b.subscribe();
  let slow = b.subscribe();
  b.send("one" + "");
  const one = await fast.receive();
  b.send("two" + "");
  b.send("three" + "");
  const two = await fast.receive();
  const three = await fast.receive();
  console.log(one, two, three);
  try {
    const lost = await slow.receive();
  } catch (e) {
    console.log(e.message, e.skipped);
  }
  const kept = await slow.receive();
  console.log(kept);
  const waiting = spawn(firstOf(b.subscribe()));
  await sleep(10);
  b.send("four" + "");
  const woken = await waiting;
  console.log(woken);
  b.close();
  const four = await fast.receive();
  const end = await fast.receive();
  console.log(four, end === null);
}
// case: broadcast_capacity
// panic: a Broadcast's capacity must be at least 1
function main() {
  const b = new Broadcast<i64>(0);
}
// case: broadcast_send_closed
// panic: send on a closed Broadcast
function main() {
  const b = new Broadcast<i64>(4);
  b.close();
  b.send(1);
}
// case: broadcast_null_message
// expect: null
// expect: a
// expect: null
// expect: b
async function main() {
  const b = new Broadcast<string | null>(4);
  let r = b.subscribe();
  b.send(null);
  b.send("a");
  b.send(null);
  b.send("b");
  try {
    for (let i = 0; i < 4; i++) console.log(await r.receive());
  } catch (e) {
    console.log(e.message);
  }
}
// case: broadcast_receive_dropped
// expect: true
// expect: 7
// A receive dropped where it waits leaves nothing behind in the Broadcast.
async function waits(b: Broadcast<i64>): Promise<void> {
  let r = b.subscribe();
  try {
    await r.receive();
  } catch (_e) {}
}
async function drop(b: Ref<Broadcast<i64>>, times: i64): Promise<i64> {
  for (let i = 0; i < times; i++)
    await Promise.race([waits(b.clone()), yieldNow()]);
  return process.memoryUsage().rss as i64;
}
async function main() {
  const b = new Broadcast<i64>(4);
  const before = await drop(b, 1000);
  const after = await drop(b, 20000);
  console.log(after - before < 3000000);
  let r = b.subscribe();
  b.send(7);
  try {
    console.log(await r.receive());
  } catch (e) {
    console.log(e.message);
  }
}
