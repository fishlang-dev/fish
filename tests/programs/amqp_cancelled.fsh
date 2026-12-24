// expect: get: gave up
// expect: get mail: mail 2
// expect: assertQueue: jobs
// expect: server: get 1, nack 1, get 2, ack 2
// expect: get without acks: gave up
// expect: get mail: mail 4
// expect: server: get 3, get 4
// expect: publish: gave up
// expect: publish: sent
// expect: get mail: mail 5
// expect: server: publish big 20000000, publish small 2, get 5
// expect: createChannel: gave up
// expect: createChannel: 2
// expect: get mail: mail 6
// expect: close: gave up
// expect: get on the closed channel: the AMQP channel is closed
// expect: server: open 2, close 2, open 2, get 6, close 2
// expect: assertQueue: the AMQP connection was lost
// expect: createChannel: the AMQP connection was lost
// A std:amqp call dropped part way, as one losing a race with a timeout is, leaves its channel and
// connection whole for the next: its reply is not taken for another call's, a message it was given is
// put back before the next get, a frame being written is finished, and a channel nobody got is closed.
// A channel asked for once the connection was lost, its socket still open, fails.
import { connect, AmqpChannel, AmqpError, Connection } from "std:amqp";

type Fake = { log: Lock<string[]>; paused: Atomic<boolean>; stuck: Atomic<boolean> };
type Frame = { kind: i64; channel: i64; body: u8[] };

function num(b: Ref<u8[]>, at: i64, size: i64): i64 {
  let n: i64 = 0;
  for (let i = at; i < at + size; i++) n = (n << 8) | (b[i as usize] as i64);
  return n;
}

function put(out: Mut<u8[]>, n: i64, size: i64) {
  for (let i = size - 1; i >= 0; i--) out.push(((n >> (8 * i)) & 255) as u8);
}

function text(out: Mut<u8[]>, s: string, size: i64) {
  const b = new TextEncoder().encode(s);
  put(out, b.length as i64, size);
  for (const x of b) out.push(x);
}

function frame(kind: i64, channel: i64, body: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  put(out, kind, 1);
  put(out, channel, 2);
  put(out, body.length as i64, 4);
  for (const x of body) out.push(x);
  out.push(206);
  return out;
}

function method(classId: i64, methodId: i64): u8[] {
  let out: u8[] = [];
  put(out, classId, 2);
  put(out, methodId, 2);
  return out;
}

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

async function next(conn: Ref<TcpStream>, buffer: Mut<u8[]>, fake: Ref<shared<Fake>>): Promise<Frame> throws IoError {
  while (buffer.length < 7 || (buffer.length as i64) < num(buffer, 3, 4) + 8) {
    await more(conn, buffer, fake);
  }
  const whole = buffer.splice(0, num(buffer, 3, 4) + 8);
  return { kind: whole[0] as i64, channel: num(whole, 1, 2), body: whole.slice(7, (whole.length as i64) - 1) };
}

// A broker that answers in order and stops reading while paused, so a write larger than the sockets' buffers
// stays part done. Every queue has a message at each
// get, saying the queue's name and its delivery tag.
async function serving(listener: TcpListener, fake: shared<Fake>): Promise<void> {
  try {
    const conn = await listener.accept();
    await conn.read(8);
    let start = method(10, 10);
    put(start, 9, 2);
    put(start, 0, 4);
    text(start, "PLAIN", 4);
    text(start, "en_US", 4);
    await conn.write(frame(1, 0, start));
    let tag = 0;
    let buffer: u8[] = [];
    let publishing = "";
    let size: i64 = 0;
    let left: i64 = 0;
    while (true) {
      const f = await next(conn, buffer, fake);
      if (f.kind === 2) {
        size = num(f.body, 4, 8);
        left = size;
      }
      if (f.kind === 3) left -= f.body.length as i64;
      if (f.kind !== 1) {
        if (left === 0) {
          const said = "publish " + publishing + " " + String(size);
          fake.log.update((g) => g.push(said));
        }
        continue;
      }
      const at = num(f.body, 0, 2) * 1000 + num(f.body, 2, 2);
      let out: u8[] = [];
      const said = at === 20010 ? "open " + String(f.channel) : at === 20040 ? "close " + String(f.channel) : at === 60080 ? "ack " + String(num(f.body, 4, 8)) : at === 60120 ? "nack " + String(num(f.body, 4, 8)) : "";
      if (said.length > 0) fake.log.update((g) => g.push(said));
      if (at === 10011) {
        let tune = method(10, 30);
        put(tune, 0, 2);
        put(tune, 131072, 4);
        put(tune, 0, 2);
        out = frame(1, 0, tune);
      } else if (at === 10040) {
        let ok = method(10, 41);
        ok.push(0);
        out = frame(1, 0, ok);
      } else if (at === 20010) {
        let ok = method(20, 11);
        put(ok, 0, 4);
        out = frame(1, f.channel, ok);
      } else if (at === 20040) out = frame(1, f.channel, method(20, 41));
      else if (at === 50010 && name(f.body) === "huge") out = [1, 0, 1, 127, 255, 255, 255];
      else if (at === 50010) {
        let ok = method(50, 11);
        text(ok, name(f.body), 1);
        put(ok, 0, 8);
        out = frame(1, f.channel, ok);
      } else if (at === 60040) {
        const exchange = num(f.body, 6, 1);
        publishing = new TextDecoder().decode(f.body.slice(8 + exchange, (f.body.length as i64) - 1));
      } else if (at === 60070) {
        tag += 1;
        fake.log.update((g) => g.push("get " + String(tag)));
        let ok = method(60, 71);
        put(ok, tag, 8);
        ok.push(0);
        text(ok, "", 1);
        text(ok, name(f.body), 1);
        put(ok, 0, 4);
        out = frame(1, f.channel, ok);
        const content = new TextEncoder().encode(name(f.body) + " " + String(tag));
        let head: u8[] = [];
        put(head, 60, 2);
        put(head, 0, 2);
        put(head, content.length as i64, 8);
        put(head, 0, 2);
        for (const b of frame(2, f.channel, head)) out.push(b);
        for (const b of frame(3, f.channel, content)) out.push(b);
      }
      if (out.length > 0) await conn.write(out);
    }
  } catch (_e) {}
}

function name(body: Ref<u8[]>): string {
  return new TextDecoder().decode(body.slice(7, 7 + num(body, 6, 1)));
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

async function get(ch: Ref<AmqpChannel>, queue: string, noAck: boolean, ack: boolean): Promise<string> {
  try {
    const m = await ch.get(queue, { noAck });
    if (m === null) return "nothing";
    if (ack) await ch.ack(m);
    return new TextDecoder().decode(m.content);
  } catch (e) {
    return e.message;
  }
}

async function publish(ch: Ref<AmqpChannel>, queue: string, size: usize): Promise<string> {
  try {
    await ch.sendToQueue(queue, "x".repeat(size));
    return "sent";
  } catch (e) {
    return e.message;
  }
}

async function open(conn: Ref<Connection>): Promise<string> {
  try {
    const ch = await conn.createChannel();
    return String(ch.id);
  } catch (e) {
    return e.message;
  }
}

async function close(ch: Ref<AmqpChannel>): Promise<string> {
  try {
    await ch.close();
    return "closed";
  } catch (e) {
    return e.message;
  }
}

function logged(fake: Ref<shared<Fake>>): string {
  return ("server: " + fake.log.update((g) => g.splice(0)).join(", ")).trimEnd();
}

async function main(): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const fake = shared<Fake>({ log: new Lock<string[]>([]), paused: new Atomic(false), stuck: new Atomic(false) });
  const url = "amqp://127.0.0.1:" + String(listener.port);
  spawn(serving(listener, fake.clone()));
  const conn = await connect(url);
  const ch = await conn.createChannel();
  logged(fake);

  fake.paused.store(true);
  console.log("get:", await Promise.race([get(ch, "orders", false, false), stuck(fake)]));
  fake.paused.store(false);
  console.log("get mail:", await Promise.race([get(ch, "mail", false, true), late(3000)]));
  const q = await ch.assertQueue("jobs");
  console.log("assertQueue:", q.queue);
  console.log(logged(fake));

  fake.paused.store(true);
  console.log("get without acks:", await Promise.race([get(ch, "orders", true, false), stuck(fake)]));
  fake.paused.store(false);
  console.log("get mail:", await Promise.race([get(ch, "mail", false, false), late(3000)]));
  console.log(logged(fake));

  fake.paused.store(true);
  console.log("publish:", await Promise.race([publish(ch, "big", 20000000), stuck(fake)]));
  fake.paused.store(false);
  console.log("publish:", await publish(ch, "small", 2));
  console.log("get mail:", await Promise.race([get(ch, "mail", false, false), late(3000)]));
  console.log(logged(fake));

  fake.paused.store(true);
  console.log("createChannel:", await Promise.race([open(conn), stuck(fake)]));
  fake.paused.store(false);
  // The dropped channel's number is free once the broker has closed it.
  await sleep(200);
  const second = await conn.createChannel();
  console.log("createChannel:", second.id);
  console.log("get mail:", await Promise.race([get(ch, "mail", false, false), late(3000)]));

  fake.paused.store(true);
  console.log("close:", await Promise.race([close(second), stuck(fake)]));
  fake.paused.store(false);
  await sleep(200);
  console.log("get on the closed channel:", await Promise.race([get(second, "mail", false, false), late(3000)]));
  console.log(logged(fake));

  // Answered with a frame past the size agreed, which ends the client's reader.
  try {
    await ch.assertQueue("huge");
  } catch (e) {
    console.log("assertQueue:", e.message);
  }
  console.log("createChannel:", await Promise.race([open(conn), late(3000)]));
}
