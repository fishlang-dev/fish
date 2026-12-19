// expect: channel: 1
// expect: queue: tasks 0 0
// expect: get: one text/plain 2 m1 1700000000 tasks
// expect: big: 10000 true
// expect: empty: true
// expect: consumed: disk full logs false
// expect: consumed: cpu hot logs false
// expect: consumed: disk full logs true
// expect: bulk: 20 20
// expect: deleted: 20
// expect: closed: 404 NOT_FOUND - no exchange 'nope' in vhost '/'
// expect: after: the AMQP channel is closed
// expect: reused: 1
// expect: refused: 403
// expect: bad url: an AMQP URL starts with amqp:// or amqps://, not http:
// std:amqp against a small broker in fake.fsh: queues, a direct exchange and a binding, publish
// with properties and a body over several frames, get, a consumer that nacks once and acks the
// redelivery, publishes from many tasks on one channel, and the broker's errors as AmqpError.
import { connect, AmqpChannel, AmqpError } from "std:amqp";
import { fakeAmqp } from "./fake.fsh";

async function send(ch: AmqpChannel, i: i64): Promise<i64> {
  try {
    await ch.sendToQueue("bulk", "n" + String(i));
    return 1;
  } catch (e) {
    return 0;
  }
}

async function main(): Promise<void> throws AmqpError | IoError | AbortError | TypeError | TaskPanic {
  const port = await fakeAmqp();
  const base = "127.0.0.1:" + String(port);
  const conn = await connect("amqp://guest:guest@" + base + "/");
  const ch = await conn.createChannel();
  console.log("channel:", ch.id);
  const q = await ch.assertQueue("tasks", { durable: true });
  console.log("queue:", q.queue, q.messageCount, q.consumerCount);
  await ch.sendToQueue("tasks", "one", { persistent: true, contentType: "text/plain", messageId: "m1", timestamp: 1700000000 });
  let big: u8[] = [];
  for (let i = 0; i < 10000; i++) big.push((i % 251) as u8);
  await ch.sendToQueue("tasks", big);
  const first = await ch.get("tasks");
  if (first !== null) {
    const p = first.properties.clone();
    console.log("get:", new TextDecoder().decode(first.content), p.contentType ?? "-", p.deliveryMode ?? 0, p.messageId ?? "-", p.timestamp ?? 0, first.fields.routingKey);
    await ch.ack(first);
  }
  const second = await ch.get("tasks");
  if (second !== null) {
    let same = second.content.length === 10000;
    for (let i: usize = 0; i < second.content.length; i++) if (second.content[i] !== ((i as i64) % 251) as u8) same = false;
    console.log("big:", second.content.length, same);
    await ch.ack(second);
  }
  const empty = await ch.get("tasks");
  console.log("empty:", empty === null);
  await ch.assertExchange("logs", "direct", { durable: false });
  await ch.assertQueue("errors");
  await ch.bindQueue("errors", "logs", "error");
  await ch.publish("logs", "error", "disk full");
  await ch.publish("logs", "info", "dropped");
  await ch.publish("logs", "error", "cpu hot");
  const listen = await conn.createChannel();
  await listen.prefetch(10);
  let seen = 0;
  for await (const m of listen.consume("errors")) {
    console.log("consumed:", new TextDecoder().decode(m.content), m.fields.exchange, m.fields.redelivered);
    if (!m.fields.redelivered && seen === 0) await listen.nack(m);
    else await listen.ack(m);
    seen++;
    if (seen === 3) break;
  }
  await ch.assertQueue("bulk");
  let tasks: JoinHandle<i64>[] = [];
  for (let i = 0; i < 20; i++) tasks.push(spawn(send(ch.clone(), i)));
  let sent = 0;
  while (tasks.length > 0) {
    const t = tasks.pop()!;
    const one = await t.join();
    sent += one;
  }
  const bulk = await ch.assertQueue("bulk");
  console.log("bulk:", sent, bulk.messageCount);
  const deleted = await ch.deleteQueue("bulk");
  console.log("deleted:", deleted);
  await ch.publish("nope", "x", "lost");
  try {
    await ch.assertQueue("tasks");
  } catch (e) {
    if (e instanceof AmqpError) console.log("closed:", e.code, e.message);
  }
  try {
    await ch.assertQueue("tasks");
  } catch (e) {
    console.log("after:", e.message);
  }
  const other = await conn.createChannel();
  console.log("reused:", other.id);
  await other.close();
  await conn.close();
  try {
    await connect("amqp://guest:wrong@" + base);
  } catch (e) {
    if (e instanceof AmqpError) console.log("refused:", e.code);
  }
  try {
    await connect("http://x");
  } catch (e) {
    console.log("bad url:", e.message);
  }
}
