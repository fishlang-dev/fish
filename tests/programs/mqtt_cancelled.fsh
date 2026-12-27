// expect: publish: gave up
// expect: publish: sent
// expect: publish at QoS 1: acknowledged
// expect: broker: big 20000000, small 2, once 2
// expect: dropped before it was sent: gave up
// expect: publish: sent
// expect: every id used again: 0
// expect: broker: big 20000000
// expect: unsubscribe: gave up
// expect: end: gave up
// expect: broker: big 20000000, unsubscribe, disconnect
// A std:mqtt publish dropped part way, as one losing a race with a timeout is, still finishes its
// packet, so the broker reads the next one whole. One dropped while it waits its turn to write
// leaves no id waiting to take a later packet's acknowledgement, and an
// unsubscribe or an end dropped there is still sent.
import { connectAsync, MqttClient, MqttError } from "std:mqtt";

type Fake = { log: Lock<string[]>; paused: Atomic<boolean>; stuck: Atomic<boolean> };

async function more(conn: Ref<TcpStream>, buffer: Mut<u8[]>, fake: Ref<shared<Fake>>): Promise<void> throws IoError {
  const got = await conn.read(65536);
  if (got.length === 0) throw new IoError("gone");
  for (const b of got) buffer.push(b);
  while (fake.paused.load()) {
    fake.stuck.store(true);
    await sleep(2);
  }
  fake.stuck.store(false);
}

async function need(conn: Ref<TcpStream>, buffer: Mut<u8[]>, n: i64, fake: Ref<shared<Fake>>): Promise<void> throws IoError {
  while ((buffer.length as i64) < n) {
    await more(conn, buffer, fake);
  }
}

// A broker that acknowledges QoS 1 and stops reading while paused, so a write larger than the sockets' buffers
// stays part done.
async function serving(listener: TcpListener, fake: shared<Fake>): Promise<void> {
  try {
    const conn = await listener.accept();
    let buffer: u8[] = [];
    while (true) {
      let at: i64 = 1;
      let size: i64 = 0;
      while (true) {
        await need(conn, buffer, at + 1, fake);
        const b = buffer[at as usize] as i64;
        size |= (b & 127) << (7 * (at - 1));
        at += 1;
        if (b < 128) break;
      }
      await need(conn, buffer, at + size, fake);
      const type = (buffer[0] >> 4) as i64;
      const qos = ((buffer[0] >> 1) & 3) as i64;
      const body = buffer.splice(0, at + size).slice(at);
      if (type === 1) await conn.write([32, 2, 0, 0]);
      if (type === 10) {
        fake.log.update((g) => g.push("unsubscribe"));
        await conn.write([176, 2, body[0], body[1]]);
      }
      if (type === 14) fake.log.update((g) => g.push("disconnect"));
      if (type !== 3) continue;
      const topic = ((body[0] as i64) << 8) | (body[1] as i64);
      const name = new TextDecoder().decode(body.slice(2, 2 + topic));
      if (name !== "again") fake.log.update((g) => g.push(name + " " + String(size - 2 - topic - qos * 2)));
      if (qos > 0) await conn.write([64, 2, body[(2 + topic) as usize], body[(3 + topic) as usize]]);
    }
  } catch (_e) {}
}

// Gives up once the server has read the start of what it was sent and stopped.
async function stuck(fake: Ref<shared<Fake>>): Promise<string> {
  while (!fake.stuck.load()) await sleep(2);
  return "gave up";
}

async function late(ms: i64): Promise<string> {
  await sleep(ms);
  return "gave up";
}

async function publish(client: Ref<MqttClient>, topic: string, size: usize, qos: i64): Promise<string> {
  try {
    await client.publishAsync(topic, "x".repeat(size), { qos });
    return qos === 0 ? "sent" : "acknowledged";
  } catch (e) {
    return e.message;
  }
}

async function behind(held: shared<{ client: MqttClient }>): Promise<string> {
  return await publish(held.client, "big", 20000000, 0);
}

async function unsubscribe(client: Ref<MqttClient>): Promise<string> {
  try {
    await client.unsubscribeAsync("news");
    return "unsubscribed";
  } catch (e) {
    return e.message;
  }
}

async function end(client: Ref<MqttClient>): Promise<string> {
  try {
    await client.endAsync();
    return "ended";
  } catch (e) {
    return e.message;
  }
}

async function again(held: shared<{ client: MqttClient }>, times: i64): Promise<i64> {
  let lost = 0;
  for (let i = 0; i < times; i++) {
    const r = await Promise.race([publish(held.client, "again", 1, 1), late(3000)]);
    if (r !== "acknowledged") lost += 1;
  }
  return lost;
}

function logged(fake: Ref<shared<Fake>>): string {
  return "broker: " + fake.log.update((g) => g.splice(0)).join(", ");
}

async function main(): Promise<void> throws MqttError | IoError | AbortError | TypeError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const fake = shared<Fake>({ log: new Lock<string[]>([]), paused: new Atomic(false), stuck: new Atomic(false) });
  const url = "mqtt://127.0.0.1:" + String(listener.port);
  spawn(serving(listener, fake.clone()));
  const held = shared<{ client: MqttClient }>({ client: await connectAsync(url) });
  const client: Ref<MqttClient> = held.client;

  fake.paused.store(true);
  console.log("publish:", await Promise.race([publish(client, "big", 20000000, 0), stuck(fake)]));
  fake.paused.store(false);
  console.log("publish:", await publish(client, "small", 2, 0));
  console.log("publish at QoS 1:", await Promise.race([publish(client, "once", 2, 1), late(3000)]));
  console.log(logged(fake));

  fake.paused.store(true);
  let big = spawn(behind(held.clone()));
  await stuck(fake);
  console.log("dropped before it was sent:", await Promise.race([publish(client, "never", 2, 1), late(50)]));
  fake.paused.store(false);
  console.log("publish:", await big);
  // Packet ids go round after 65,535.
  let tasks: JoinHandle<i64>[] = [];
  for (let i = 0; i < 64; i++) tasks.push(spawn(again(held.clone(), 1030)));
  let lost = 0;
  while (tasks.length > 0) lost += await tasks.pop()!;
  console.log("every id used again:", lost);
  console.log(logged(fake));

  fake.paused.store(true);
  big = spawn(behind(held.clone()));
  await stuck(fake);
  console.log("unsubscribe:", await Promise.race([unsubscribe(client), late(50)]));
  console.log("end:", await Promise.race([end(client), late(50)]));
  fake.paused.store(false);
  await big;
  for (let i = 0; i < 300 && !fake.log.update((g) => g.includes("disconnect")); i++) await sleep(10);
  console.log(logged(fake));
}
