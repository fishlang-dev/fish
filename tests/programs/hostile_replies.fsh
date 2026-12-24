// Clients of std's protocols against a server sending lengths and nesting made to break them.
// case: redis_hostile_replies
// expect: deep: the Redis server sent a reply nesting over 512 deep
// expect: $9223372036854775807: the Redis server sent a reply of length 9223372036854775807, over the 1 GiB limit
// expect: $9223372036854775800: the Redis server sent a reply of length 9223372036854775800, over the 1 GiB limit
// expect: *9223372036854775807: the Redis server sent a reply of length 9223372036854775807, over the 1 GiB limit
// expect: nested: value
// Arrays nested past the limit are refused, not recursed into, and so is a length no reply has,
// rather than waited for while the server keeps the connection open.
import { createClient } from "std:redis";
async function serving(l: TcpListener, reply: string): Promise<void> {
  try {
    const c = await l.accept();
    await c.read(65536);
    await c.write(new TextEncoder().encode(reply));
    await sleep(500);
  } catch (e) {}
}
async function ask(label: string, reply: string): Promise<void> {
  try {
    const l = await TcpListener.bind("127.0.0.1", 0);
    const url = "redis://127.0.0.1:" + String(l.port);
    spawn(serving(l, reply));
    const c = createClient({ url, poolSize: 1 });
    await c.connect();
    const r = await c.sendCommand(["X"]);
    console.log(label + ":", typeof r === "string" ? "text " + r : "value");
  } catch (e) {
    console.log(label + ":", e.message);
  }
}
async function main(): Promise<void> {
  await ask("deep", "*1\r\n".repeat(100000) + "+x\r\n");
  for (const n of ["$9223372036854775807", "$9223372036854775800", "*9223372036854775807"]) await ask(n, n + "\r\nabc\r\n");
  await ask("nested", "*1\r\n".repeat(500) + "+x\r\n");
}
// case: mqtt_hostile_frames
// expect: negative: the server sent a WebSocket frame length this client can't read
// expect: huge: the server sent a WebSocket frame length this client can't read
// A WebSocket frame's 64-bit length with its top bit set is refused, and so is one near the i64
// maximum, rather than waited for while the broker keeps the connection open.
import { connectAsync } from "std:mqtt";
async function serving(l: TcpListener, frame: u8[]): Promise<void> {
  try {
    const c = await l.accept();
    await c.read(65536);
    await c.write(new TextEncoder().encode("HTTP/1.1 101 Switching Protocols\r\n\r\n"));
    await c.read(65536);
    await c.write(frame);
    await sleep(500);
  } catch (e) {}
}
async function join(label: string, frame: u8[]): Promise<void> {
  try {
    const l = await TcpListener.bind("127.0.0.1", 0);
    const url = "ws://127.0.0.1:" + String(l.port) + "/mqtt";
    spawn(serving(l, frame));
    await connectAsync(url, { clientId: "x", keepalive: 30 });
    console.log(label + ":", "connected");
  } catch (e) {
    console.log(label + ":", e.message);
  }
}
async function main(): Promise<void> {
  await join("negative", [0x82, 127, 255, 255, 255, 255, 255, 255, 255, 0xf6, 1, 2]);
  await join("huge", [0x82, 127, 127, 255, 255, 255, 255, 255, 255, 255, 1, 2]);
}
// case: mqtt_hostile_properties
// mode: release
// expect: [0]: got x
// expect: [129,0]: got x
// expect: [255,255,255,255,0]: the connection closed: the broker sent a PUBLISH this client can't read
// expect: [255,255,255,127]: the connection closed: the broker sent a PUBLISH this client can't read
// expect: []: the connection closed: the broker sent a PUBLISH this client can't read
// An MQTT 5 message's property length takes at most four bytes and stays inside the packet.
import { connectAsync } from "std:mqtt";
async function serving(l: TcpListener, length: u8[]): Promise<void> {
  try {
    const c = await l.accept();
    await c.read(65536);
    await c.write([0x20, 3, 0, 0, 0]);
    let packet: u8[] = [0x30, 0, 0, 1, 97];
    for (const b of length) packet.push(b);
    if (length.length === 2) packet.push(0);
    if (length.length > 0) packet.push(120);
    packet[1] = (packet.length - 2) as u8;
    await c.write(packet);
    await sleep(500);
  } catch (e) {}
}
async function ask(length: u8[]): Promise<void> {
  const label = JSON.stringify(length);
  try {
    const l = await TcpListener.bind("127.0.0.1", 0);
    const url = "mqtt://127.0.0.1:" + String(l.port);
    spawn(serving(l, length.clone()));
    const c = await connectAsync(url, { clientId: "x", protocolVersion: 5 });
    for await (const m of c.messages()) {
      console.log(label + ": got", new TextDecoder().decode(m.payload));
      return;
    }
    await c.publishAsync("t", "x");
  } catch (e) {
    console.log(label + ":", e.message);
  }
}
async function main(): Promise<void> {
  await ask([0]);
  await ask([129, 0]);
  await ask([255, 255, 255, 255, 0]);
  await ask([255, 255, 255, 127]);
  await ask([]);
}
// case: nats_hostile_length
// mode: release
// expect: 3: got abc
// expect: 1073741825: the connection closed: the server sent a message line this client can't read: MSG a 1 1073741825
// expect: 9223372036854775806: the connection closed: the server sent a message line this client can't read: MSG a 1 9223372036854775806
// A length no message has ends the connection, rather than being waited for while the server keeps
// it open.
import { connect } from "std:nats";
async function serving(l: TcpListener, size: string): Promise<void> {
  try {
    const c = await l.accept();
    await c.write(new TextEncoder().encode('INFO {"server_id":"f","version":"2.10.0","headers":true,"max_payload":1024,"proto":1}\r\n'));
    await c.read(65536);
    await c.write(new TextEncoder().encode("PONG\r\n"));
    await c.read(65536);
    await c.write(new TextEncoder().encode("MSG a 1 " + size + "\r\nabc\r\n"));
    await sleep(500);
  } catch (e) {}
}
async function ask(size: string): Promise<void> {
  try {
    const l = await TcpListener.bind("127.0.0.1", 0);
    const url = "nats://127.0.0.1:" + String(l.port);
    spawn(serving(l, size));
    const nc = await connect({ servers: url });
    const sub = await nc.subscribe("a");
    for await (const m of sub.messages()) {
      console.log(size + ": got", m.string());
      return;
    }
    await nc.publish("b", "x");
  } catch (e) {
    console.log(size + ":", e.message);
  }
}
async function main(): Promise<void> {
  await ask("3");
  await ask("1073741825");
  await ask("9223372036854775806");
}
// case: kafka_hostile_partition
// expect: -1 the broker sent a response this client can't read
// expect: 1 the broker sent a response this client can't read
// expect: 2147483647 the broker sent a response this client can't read
// expect: 100000000 the broker sent a response this client can't read
// timeout: 5
// A partition numbered outside the topic's count of them would index, or grow, the list of leaders,
// as would a count larger than the reply could hold.
import { Kafka } from "std:kafka";
function p32(o: Mut<u8[]>, n: i64) { for (let i = 3; i >= 0; i--) o.push(((n >> (8 * i)) & 255) as u8); }
function str(o: Mut<u8[]>, s: string) { o.push(0); o.push(s.length as u8); for (const b of new TextEncoder().encode(s)) o.push(b); }
async function serving(l: TcpListener, port: i64, index: i64, count: i64): Promise<void> {
  try {
    const c = await l.accept();
    while (true) {
      const q = await c.read(65536);
      if (q.length < 12) break;
      let b: u8[] = q.slice(8, 12);
      p32(b, 0); p32(b, 1); p32(b, 1); str(b, "127.0.0.1"); p32(b, port); str(b, ""); str(b, "c"); p32(b, 1);
      p32(b, 1); b.push(0); b.push(0); str(b, "t"); b.push(0);
      p32(b, count); b.push(0); b.push(0); p32(b, index); p32(b, 1); p32(b, 0); p32(b, 0);
      let o: u8[] = [];
      p32(o, b.length as i64);
      for (const x of b) o.push(x);
      await c.write(o);
    }
  } catch (e) {}
}
async function sent(index: i64, count: i64): Promise<void> throws IoError | TypeError {
  const l = await TcpListener.bind("127.0.0.1", 0);
  const port = l.port;
  spawn(serving(l, port, index, count));
  const kafka = new Kafka({ clientId: "g", brokers: ["127.0.0.1:" + String(port)] });
  const p = kafka.producer();
  try {
    await p.connect();
    await p.send({ topic: "t", messages: [{ value: "x" }] });
    console.log("sent");
  } catch (e) { console.log(index, e.message); }
  await p.disconnect();
}
async function main(): Promise<void> throws IoError | TypeError {
  for (const index of [-1, 1, 2147483647]) await sent(index, 1);
  await sent(100000000, 2147483647);
}
// case: kafka_hostile_batches
// expect: one batch: kept
// expect: length -12: the broker sent a response this client can't read
// expect: records past the batch: the broker sent a response this client can't read
// expect: partition -1: the broker sent a response this client can't read
// expect: partition 7: topic 't' partition 7: the broker answered UNKNOWN_TOPIC_OR_PARTITION (3)
// timeout: 5
// A batch whose length leads back to its own start was read forever, and one whose records run on
// into the batches after it had them read again for each. A group's partition numbers index a list.
import { Kafka } from "std:kafka";
function num(o: Mut<u8[]>, size: i64, n: i64) { for (let i = size - 1; i >= 0; i--) o.push(((n >> (8 * i)) & 255) as u8); }
function str(o: Mut<u8[]>, s: string) { num(o, 2, s.length as i64); for (const b of new TextEncoder().encode(s)) o.push(b); }
function sized(o: Mut<u8[]>, bytes: Ref<u8[]>) { num(o, 4, bytes.length as i64); for (const b of bytes) o.push(b); }
function crc32c(b: Ref<u8[]>): i64 {
  let c: u64 = 0xffffffff;
  for (const x of b) {
    c = c ^ (x as u64);
    for (let k = 0; k < 8; k++) c = (c & 1) === 1 ? (c >> 1) ^ 0x82f63b78 : c >> 1;
  }
  return (c ^ 0xffffffff) as i64;
}
// A batch holding one record of the value "kept", saying it is `length` bytes long when that isn't 0.
function batch(length: i64, short: i64): u8[] {
  let body: u8[] = [];
  num(body, 2, 0); num(body, 4, 0); num(body, 8, 0); num(body, 8, 0); num(body, 8, 0); num(body, 2, 0); num(body, 4, 0);
  num(body, 4, 1);
  for (const b of [20, 0, 0, 0, 1, 8]) body.push(b as u8);
  for (const b of new TextEncoder().encode("kept")) body.push(b);
  body.push(0);
  const size = 9 + (body.length as i64) - short;
  let out: u8[] = [];
  num(out, 8, 0); num(out, 4, length !== 0 ? length : size); num(out, 4, 0); out.push(2);
  num(out, 4, length !== 0 ? 0 : crc32c(body.slice(0, (body.length as i64) - short)));
  for (const b of body) out.push(b);
  return out;
}
function partitionOf(o: Mut<u8[]>, partition: i64) { num(o, 4, 1); str(o, "t"); num(o, 4, 1); num(o, 4, partition); }
// One broker is the leader and the coordinator, each reached over a connection of its own.
async function accepting(l: TcpListener, port: i64, partition: i64, records: u8[]): Promise<void> {
  try {
    while (true) spawn(serving(await l.accept(), port, partition, records.clone()));
  } catch (e) {}
}
async function serving(c: TcpStream, port: i64, partition: i64, records: u8[]): Promise<void> {
  try {
    while (true) {
      const q = await c.read(65536);
      if (q.length < 12) break;
      const key = q[5];
      let b: u8[] = q.slice(8, 12);
      if (key !== 9) num(b, 4, 0);
      if (key === 3) {
        num(b, 4, 1); num(b, 4, 1); str(b, "127.0.0.1"); num(b, 4, port); str(b, ""); str(b, "c"); num(b, 4, 1);
        num(b, 4, 1); num(b, 2, 0); str(b, "t"); b.push(0);
        num(b, 4, 1); num(b, 2, 0); num(b, 4, 0); num(b, 4, 1); num(b, 4, 0); num(b, 4, 0);
      } else if (key === 10) { num(b, 2, 0); str(b, ""); num(b, 4, 1); str(b, "127.0.0.1"); num(b, 4, port); }
      else if (key === 11) { num(b, 2, 0); num(b, 4, 1); str(b, "range"); str(b, "other"); str(b, "me"); num(b, 4, 0); }
      else if (key === 14) {
        let mine: u8[] = [0, 0];
        partitionOf(mine, partition);
        num(b, 2, 0); sized(b, mine);
      } else if (key === 9) { partitionOf(b, partition); num(b, 8, partition > 0 ? -1 : 0); str(b, ""); num(b, 2, 0); }
      else if (key === 1) { partitionOf(b, partition); num(b, 2, 0); num(b, 8, 0); num(b, 8, 0); num(b, 4, 0); sized(b, records); }
      else num(b, 2, 0);
      let o: u8[] = [];
      sized(o, b);
      await c.write(o);
    }
  } catch (e) {}
}
async function read(label: string, partition: i64, records: u8[]): Promise<void> throws IoError {
  const l = await TcpListener.bind("127.0.0.1", 0);
  const port = l.port;
  spawn(accepting(l, port, partition, records));
  try {
    const kafka = new Kafka({ clientId: "g", brokers: ["127.0.0.1:" + String(port)] });
    let c = kafka.consumer({ groupId: "g", maxWaitTimeInMs: 50 });
    await c.connect();
    await c.subscribe({ topics: ["t"] });
    for await (const { message } of c.messages()) {
      const value = message.value;
      console.log(label + ":", value === null ? "null" : new TextDecoder().decode(value));
      break;
    }
  } catch (e) { console.log(label + ":", e.message); }
}
async function main(): Promise<void> throws IoError {
  await read("one batch", 0, batch(0, 0));
  await read("length -12", 0, batch(-12, 0));
  await read("records past the batch", 0, batch(0, 5));
  await read("partition -1", -1, []);
  await read("partition 7", 7, []);
}
