// expect: publish: gave up
// expect: small: sent
// expect: flush: answered
// expect: server: PUB big 20000000, PUB small 2, PING
// expect: flush behind a publish: gave up
// expect: publish: sent
// expect: flush: answered
// expect: request behind a publish: gave up
// expect: publish: sent
// expect: request: pong
// expect: subscribe: gave up
// expect: flush: answered
// expect: request: pong
// expect: abandoned subscriptions: 0
// expect: unsubscribe behind a publish: gave up
// expect: publish: sent
// expect: flush after a burst: answered
// expect: read after unsubscribing: 0
// expect: closed while a flush waits: gave up / failed
// A std:nats call dropped part way, as one losing a race with a timeout is, leaves the connection
// whole for the next: a frame being written is finished, and a call still waiting its turn to
// write leaves no PING, inbox or subscription the server never heard of.
import { connect, NatsConnection, NatsError, Subscription } from "std:nats";

type Fake = { log: Lock<string[]>; subs: Lock<string[]>; paused: Atomic<boolean>; stuck: Atomic<boolean> };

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

async function line(conn: Ref<TcpStream>, buffer: Mut<u8[]>, fake: Ref<shared<Fake>>): Promise<string> throws IoError {
  let seen = 0;
  while (true) {
    const at = buffer.indexOf(10, seen);
    if (at > 0) return new TextDecoder().decode(buffer.splice(0, at + 1).slice(0, at - 1));
    seen = buffer.length as i64;
    await more(conn, buffer, fake);
  }
}

async function say(conn: Ref<TcpStream>, text: string): Promise<void> throws IoError {
  await conn.write(new TextEncoder().encode(text));
}

// Stops reading while paused, so a write larger than the sockets' buffers to it stays part done. A subscription to "flood" gets
// 400 messages at once.
async function serving(listener: TcpListener, fake: shared<Fake>): Promise<void> {
  try {
    const conn = await listener.accept();
    let buffer: u8[] = [];
    await say(conn, 'INFO {"max_payload":32000000}\r\n');
    while (true) {
      const l = await line(conn, buffer, fake);
      const parts = l.split(" ");
      if (parts[0] === "CONNECT") continue;
      if (parts[0] === "PING") {
        fake.log.update((g) => g.push("PING"));
        await say(conn, "PONG\r\n");
      } else if (parts[0] === "SUB") {
        fake.subs.update((s) => s.push(parts[1] + " " + parts[2]));
        if (parts[1].startsWith("flood"))
          for (let i = 0; i < 400; i++) await say(conn, "MSG flood " + parts[2] + " 1\r\nx\r\n");
      } else if (parts[0] === "UNSUB")
        fake.subs.update((s) => {
          const at = s.findIndex((x) => x.endsWith(" " + parts[1]));
          if (at >= 0) s.splice(at, 1);
        });
      else if (parts[0] === "PUB") {
        const n = parseInt(parts[parts.length - 1]) ?? 0;
        while ((buffer.length as i64) < n + 2) {
          await more(conn, buffer, fake);
        }
        buffer.splice(0, n + 2);
        fake.log.update((g) => g.push("PUB " + parts[1] + " " + String(n)));
        if (parts[1] === "burst") {
          for (const x of fake.subs.update((s) => s.slice(0))) {
            if (x.startsWith("news")) for (let i = 0; i < 400; i++) await say(conn, "MSG news " + x.split(" ")[1] + " 1\r\nx\r\n");
          }
        }
        if (parts.length === 4) {
          const inbox = parts[2].slice(0, parts[2].lastIndexOf("."));
          const sid = fake.subs.update((s): string => {
            for (const x of s) if (x.startsWith(inbox)) return x.split(" ")[1];
            return "";
          });
          if (sid.length > 0) await say(conn, "MSG " + parts[2] + " " + sid + " 4\r\npong\r\n");
        }
      } else fake.log.update((g) => g.push("unreadable " + l.slice(0, 20)));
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

async function publish(nc: Ref<NatsConnection>, subject: string, size: i64): Promise<string> {
  try {
    await nc.publish(subject, "x".repeat(size as usize));
    return "sent";
  } catch (e) {
    return e.message;
  }
}

async function flush(nc: Ref<NatsConnection>): Promise<string> {
  try {
    await nc.flush();
    return "answered";
  } catch (e) {
    return e instanceof NatsError ? e.code : e.message;
  }
}

async function request(nc: Ref<NatsConnection>): Promise<string> {
  try {
    const m = await nc.request("ask", "", { timeout: 3000 });
    return m.string();
  } catch (e) {
    return e.message;
  }
}

async function subscribe(nc: Ref<NatsConnection>, subject: string): Promise<string> {
  try {
    const _sub = await nc.subscribe(subject);
    return "subscribed";
  } catch (e) {
    return e.message;
  }
}

async function unsubscribe(sub: Ref<Subscription>): Promise<string> {
  try {
    await sub.unsubscribe();
    return "unsubscribed";
  } catch (e) {
    return e.message;
  }
}

async function behind(nc: shared<{ nc: NatsConnection }>): Promise<string> {
  return await publish(nc.nc, "big", 20000000);
}

async function counted(sub: Ref<Subscription>): Promise<i64> {
  let n = 0;
  for await (const _ of sub.messages()) n += 1;
  return n;
}

async function main(): Promise<void> throws NatsError | TypeError | IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const fake = shared<Fake>({ log: new Lock<string[]>([]), subs: new Lock<string[]>([]), paused: new Atomic(false), stuck: new Atomic(false) });
  const servers = "127.0.0.1:" + String(listener.port);
  spawn(serving(listener, fake.clone()));
  const held = shared<{ nc: NatsConnection }>({ nc: await connect({ servers: servers }) });
  const nc: Ref<NatsConnection> = held.nc;
  fake.log.update((g) => g.splice(0));

  fake.paused.store(true);
  console.log("publish:", await Promise.race([publish(nc, "big", 20000000), stuck(fake)]));
  fake.paused.store(false);
  console.log("small:", await publish(nc, "small", 2));
  console.log("flush:", await Promise.race([flush(nc), late(3000)]));
  console.log("server:", fake.log.update((g) => g.join(", ")));

  fake.paused.store(true);
  let big = spawn(behind(held.clone()));
  await stuck(fake);
  console.log("flush behind a publish:", await Promise.race([flush(nc), late(50)]));
  fake.paused.store(false);
  console.log("publish:", await big);
  console.log("flush:", await Promise.race([flush(nc), late(3000)]));

  fake.paused.store(true);
  big = spawn(behind(held.clone()));
  await stuck(fake);
  console.log("request behind a publish:", await Promise.race([request(nc), late(50)]));
  fake.paused.store(false);
  console.log("publish:", await big);
  console.log("request:", await Promise.race([request(nc), late(3000)]));

  // Dropped with its SUB, made long for it, part of the way out.
  fake.paused.store(true);
  console.log("subscribe:", await Promise.race([subscribe(nc, "flood." + "x".repeat(20000000)), stuck(fake)]));
  fake.paused.store(false);
  console.log("flush:", await Promise.race([flush(nc), late(3000)]));
  console.log("request:", await Promise.race([request(nc), late(3000)]));
  await flush(nc);
  console.log("abandoned subscriptions:", fake.subs.update((s) => s.filter((x) => x.startsWith("flood")).length));

  const sub = await nc.subscribe("news");
  await nc.flush();
  fake.paused.store(true);
  big = spawn(behind(held.clone()));
  await stuck(fake);
  console.log("unsubscribe behind a publish:", await Promise.race([unsubscribe(sub), late(50)]));
  fake.paused.store(false);
  console.log("publish:", await big);
  await publish(nc, "burst", 1);
  console.log("flush after a burst:", await Promise.race([flush(nc), late(3000)]));
  const n = await Promise.race([counted(sub), sleepy(3000)]);
  console.log("read after unsubscribing:", n);

  fake.paused.store(true);
  big = spawn(behind(held.clone()));
  await stuck(fake);
  const waiting = spawn(flushing(held.clone()));
  await sleep(50);
  await nc.close();
  await big;
  const ended = await Promise.race([waiting, late(3000)]);
  console.log("closed while a flush waits:", await late(1), "/", ended === "answered" || ended === "gave up" ? ended : "failed");
}

async function sleepy(ms: i64): Promise<i64> {
  await sleep(ms);
  return 1000;
}

async function flushing(nc: shared<{ nc: NatsConnection }>): Promise<string> {
  return await flush(nc.nc);
}
