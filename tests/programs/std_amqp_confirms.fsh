// expect: select: confirm.select 1
// expect: single: ok ok
// expect: multi-ack: 3 ok
// expect: nack-single: AmqpError 0 the AMQP broker nacked delivery tag 6
// expect: nack-prior-wait: AmqpError 0 the AMQP broker nacked delivery tag 6
// expect: nack-prior-clear: ok
// expect: nack-multi: 2 2
// expect: nack-two-seq: 2 ok
// expect: backpressure: max=2 ok=4
// expect: invalid-max: maxOutstanding must be a positive integer
// expect: returned: 312 NO_ROUTE events unroutable application/json ret-1 orphan payload
// expect: returned-late: 312 NO_ROUTE events dead-letter text/plain ret-2 second orphan
// expect: chan-close: 404 NOT_FOUND - no exchange 'missing'
// expect: chan-close-wait: 404 NOT_FOUND - no exchange 'missing'
// expect: chan-close-after: 404 NOT_FOUND - no exchange 'missing'
// expect: conn-drop: 320 320 320
// RabbitMQ publisher confirms in std:amqp: confirm.select/confirm.select-ok, single and
// multiple=true basic.ack and basic.nack, waitForConfirms(), maxOutstanding backpressure,
// mandatory basic.return delivered to onReturn, and clean rejection on unexpected close.
import {
  connect,
  AmqpConfirmChannel,
  AmqpError,
  ReturnedMessage,
} from "std:amqp";

type PendingMsg = {
  channel: i64;
  exchange: string;
  key: string;
  mandatory: boolean;
  header: u8[];
  body: u8[];
  size: i64;
};

type BrokerState = {
  selects: string[];
  bpMaxInFlight: i64;
};

type BrokerBox = {
  state: Lock<BrokerState>;
};

type LogBox = {
  lines: Lock<string[]>;
};

const FRAME_MAX: i64 = 4096;

function put16(out: Mut<u8[]>, n: i64): void {
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function put32(out: Mut<u8[]>, n: i64): void {
  put16(out, n >> 16);
  put16(out, n);
}

function put64(out: Mut<u8[]>, n: i64): void {
  put32(out, n >> 32);
  put32(out, n);
}

function putShort(out: Mut<u8[]>, s: string): void {
  const b = new TextEncoder().encode(s);
  out.push(b.length as u8);
  for (const x of b) out.push(x);
}

function get16(b: Ref<u8[]>, at: i64): i64 {
  return ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
}

function get32(b: Ref<u8[]>, at: i64): i64 {
  return (get16(b, at) << 16) | get16(b, at + 2);
}

function readShort(b: Ref<u8[]>, at: i64): [string, i64] {
  const n = b[at as usize] as i64;
  return [new TextDecoder().decode(b.slice(at + 1, at + 1 + n)), at + 1 + n];
}

function frame(kind: i64, channel: i64, payload: Ref<u8[]>): u8[] {
  let out: u8[] = [kind as u8];
  put16(out, channel);
  put32(out, payload.length as i64);
  for (const b of payload) out.push(b);
  out.push(206);
  return out;
}

function method(channel: i64, c: i64, m: i64, args: Ref<u8[]>): u8[] {
  let p: u8[] = [];
  put16(p, c);
  put16(p, m);
  for (const b of args) p.push(b);
  return frame(1, channel, p);
}

function ackFrame(channel: i64, tag: i64, multiple: boolean): u8[] {
  let args: u8[] = [];
  put64(args, tag);
  args.push(multiple ? 1 : 0);
  return method(channel, 60, 80, args);
}

function nackFrame(channel: i64, tag: i64, multiple: boolean): u8[] {
  let args: u8[] = [];
  put64(args, tag);
  args.push(multiple ? 1 : 0);
  return method(channel, 60, 120, args);
}

function returnFrames(
  channel: i64,
  replyCode: i64,
  replyText: string,
  msg: Ref<PendingMsg>,
): u8[] {
  let args: u8[] = [];
  put16(args, replyCode);
  putShort(args, replyText);
  putShort(args, msg.exchange);
  putShort(args, msg.key);
  let out = method(channel, 60, 50, args);
  for (const b of frame(2, channel, msg.header)) out.push(b);
  if (msg.body.length > 0) {
    for (const b of frame(3, channel, msg.body)) out.push(b);
  }
  return out;
}

async function nextFrame(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
): Promise<[i64, i64, u8[]] | null> throws IoError | AbortError {
  while (true) {
    if (buffer.length >= 7) {
      const size = get32(buffer, 3);
      if ((buffer.length as i64) >= size + 8) {
        const whole = buffer.splice(0, size + 8);
        return [whole[0] as i64, get16(whole, 1), whole.slice(7, size + 7)];
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

async function delayedAck(
  conn: TcpStream,
  channel: i64,
  tag: i64,
  multiple: boolean,
  delayMs: i64,
  inFlight: shared<{ count: Atomic<i64> }>,
  releaseCount: i64,
): Promise<void> {
  await sleep(delayMs);
  inFlight.count.sub(releaseCount);
  try {
    await conn.write(ackFrame(channel, tag, multiple));
  } catch (_e) {}
}

async function delayedTwoNacks(
  conn: TcpStream,
  channel: i64,
  firstTag: i64,
  secondTag: i64,
  delayMs: i64,
): Promise<void> {
  await sleep(delayMs);
  try {
    await conn.write(nackFrame(channel, firstTag, false));
    await conn.write(nackFrame(channel, secondTag, false));
  } catch (_e) {}
}

async function serving(conn: TcpStream, box: shared<BrokerBox>): Promise<void> {
  let buffer: u8[] = [];
  let publishing = new Map<i64, PendingMsg>();
  let tags = new Map<i64, i64>();
  let multiBatch = new Map<i64, i64>();
  let nackBatch = new Map<i64, i64>();
  let nackSeq = new Map<i64, i64[]>();
  let closeBatch = new Map<i64, i64>();
  let dropBatch = new Map<i64, i64>();
  let bpInFlight = shared<{ count: Atomic<i64> }>({ count: new Atomic(0) });
  let bpPending: i64[] = [];
  try {
    let greeting: u8[] = [];
    while (greeting.length < 8) {
      const got = await conn.read(8);
      if (got.length === 0) return;
      for (const b of got) greeting.push(b);
    }
    let start: u8[] = [0, 9];
    put32(start, 0);
    put32(start, 5);
    for (const b of new TextEncoder().encode("PLAIN")) start.push(b);
    put32(start, 5);
    for (const b of new TextEncoder().encode("en_US")) start.push(b);
    await conn.write(method(0, 10, 10, start));
    while (true) {
      const f = await nextFrame(conn, buffer);
      if (f === null) return;
      const [kind, channel, p] = f;
      if (kind === 2 || kind === 3) {
        const cur = publishing.get(channel);
        if (cur === null) continue;
        let msg = cur;
        if (kind === 2) {
          msg.size = get32(p, 8);
          msg.header = p.clone();
        } else {
          for (const b of p) msg.body.push(b);
        }
        if ((msg.body.length as i64) < msg.size) {
          publishing.set(channel, msg);
          continue;
        }
        publishing.delete(channel);
        const tag = (tags.get(channel) ?? 0) + 1;
        tags.set(channel, tag);

        if (msg.key === "single") {
          await conn.write(ackFrame(channel, tag, false));
        } else if (msg.key === "multi-ack") {
          const seen = (multiBatch.get(channel) ?? 0) + 1;
          multiBatch.set(channel, seen);
          if (seen === 3) {
            multiBatch.set(channel, 0);
            await conn.write(ackFrame(channel, tag, true));
          }
        } else if (msg.key === "nack-one") {
          await conn.write(nackFrame(channel, tag, false));
        } else if (msg.key === "nack-multi") {
          const seen = (nackBatch.get(channel) ?? 0) + 1;
          nackBatch.set(channel, seen);
          if (seen === 2) {
            nackBatch.set(channel, 0);
            await conn.write(nackFrame(channel, tag, true));
          }
        } else if (msg.key === "nack-two-seq") {
          let held = nackSeq.get(channel) ?? [];
          held.push(tag);
          if (held.length === 2) {
            const firstTag = held[0];
            const secondTag = held[1];
            nackSeq.delete(channel);
            spawn(
              delayedTwoNacks(conn.clone(), channel, firstTag, secondTag, 30),
            );
          } else {
            nackSeq.set(channel, held);
          }
        } else if (msg.key === "bp") {
          const live = bpInFlight.count.add(1) + 1;
          box.state.update((s) => {
            if (live > s.bpMaxInFlight) s.bpMaxInFlight = live;
          });
          bpPending.push(tag);
          if (bpPending.length === 2) {
            const top = bpPending[1];
            bpPending = [];
            spawn(
              delayedAck(
                conn.clone(),
                channel,
                top,
                true,
                40,
                bpInFlight.clone(),
                2,
              ),
            );
          }
        } else if (
          msg.mandatory &&
          (msg.key === "unroutable" || msg.key === "dead-letter")
        ) {
          let out = returnFrames(channel, 312, "NO_ROUTE", msg);
          for (const b of ackFrame(channel, tag, false)) out.push(b);
          await conn.write(out);
        } else if (msg.key === "close-me") {
          const seen = (closeBatch.get(channel) ?? 0) + 1;
          closeBatch.set(channel, seen);
          if (seen === 2) {
            let args: u8[] = [];
            put16(args, 404);
            putShort(args, "NOT_FOUND - no exchange 'missing'");
            put16(args, 60);
            put16(args, 40);
            await conn.write(method(channel, 20, 40, args));
          }
        } else if (msg.key === "drop-conn") {
          const seen = (dropBatch.get(channel) ?? 0) + 1;
          dropBatch.set(channel, seen);
          if (seen === 2) {
            await sleep(20);
            conn.shutdown("both");
            return;
          }
        } else {
          await conn.write(ackFrame(channel, tag, false));
        }
        continue;
      }
      if (kind !== 1) continue;
      const c = get16(p, 0);
      const m = get16(p, 2);
      if (c === 10 && m === 11) {
        let tune: u8[] = [];
        put16(tune, 2047);
        put32(tune, FRAME_MAX);
        put16(tune, 0);
        await conn.write(method(0, 10, 30, tune));
      } else if (c === 10 && m === 40) {
        const ok: u8[] = [0];
        await conn.write(method(0, 10, 41, ok));
      } else if (c === 10 && m === 50) {
        const none: u8[] = [];
        await conn.write(method(0, 10, 51, none));
        return;
      } else if (c === 20 && m === 10) {
        tags.delete(channel);
        multiBatch.delete(channel);
        nackBatch.delete(channel);
        nackSeq.delete(channel);
        closeBatch.delete(channel);
        dropBatch.delete(channel);
        let ok: u8[] = [];
        put32(ok, 0);
        await conn.write(method(channel, 20, 11, ok));
      } else if (c === 20 && m === 40) {
        const none: u8[] = [];
        await conn.write(method(channel, 20, 41, none));
      } else if (c === 85 && m === 10) {
        const label = "confirm.select " + String(channel);
        box.state.update((s) => s.selects.push(label));
        const none: u8[] = [];
        await conn.write(method(channel, 85, 11, none));
      } else if (c === 60 && m === 40) {
        const [exchange, a1] = readShort(p, 6);
        const [key, a2] = readShort(p, a1);
        const mandatory = (p[a2 as usize] & 1) !== 0;
        publishing.set(channel, {
          channel: channel,
          exchange: exchange,
          key: key,
          mandatory: mandatory,
          header: [],
          body: [],
          size: 0,
        });
      }
    }
  } catch (_e) {
    return;
  }
}

async function accepting(
  listener: TcpListener,
  box: shared<BrokerBox>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(conn, box.clone()));
    } catch (_e) {
      return;
    }
  }
}

async function pubOk(
  ch: AmqpConfirmChannel,
  exchange: string,
  key: string,
  body: string,
): Promise<string> {
  try {
    await ch.publish(exchange, key, body);
    return "ok";
  } catch (e) {
    if (e instanceof AmqpError) return String(e.code) + " " + e.message;
    return e.message;
  }
}

async function waitOk(ch: AmqpConfirmChannel): Promise<string> {
  try {
    await ch.waitForConfirms();
    return "ok";
  } catch (e) {
    if (e instanceof AmqpError) return String(e.code) + " " + e.message;
    return e.message;
  }
}

async function main(): Promise<void> throws
  AmqpError | IoError | AbortError | TypeError | TaskPanic {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const brokerBox = shared<BrokerBox>({
    state: new Lock<BrokerState>({ selects: [], bpMaxInFlight: 0 }),
  });
  spawn(accepting(listener, brokerBox.clone()));
  const url = "amqp://guest:guest@127.0.0.1:" + String(port) + "/";

  const conn = await connect(url);
  const returnedLog = shared<LogBox>({ lines: new Lock<string[]>([]) });
  const logRef = returnedLog.clone();
  const ch = await conn.createConfirmChannel({
    onReturn: move (msg: ReturnedMessage) => {
      const line =
        String(msg.replyCode) +
        " " +
        msg.replyText +
        " " +
        msg.exchange +
        " " +
        msg.routingKey +
        " " +
        (msg.properties.contentType ?? "-") +
        " " +
        (msg.properties.messageId ?? "-") +
        " " +
        new TextDecoder().decode(msg.content);
      logRef.lines.update((g) => g.push(line));
    },
  });

  // 1. confirm.select / confirm.select-ok
  const selects = brokerBox.state.update((s) => s.selects.clone());
  console.log("select:", selects[0]);

  // 2. Single basic.ack (tags 1 and 2)
  await ch.publish("", "single", "first");
  await ch.sendToQueue("single", "second");
  console.log("single: ok ok");

  // 3. multiple=true basic.ack + waitForConfirms() (tags 3, 4, 5)
  const m1 = spawn(pubOk(ch.clone(), "", "multi-ack", "a"));
  const m2 = spawn(pubOk(ch.clone(), "", "multi-ack", "b"));
  await sleep(10);
  const wMulti = spawn(waitOk(ch.clone()));
  const m3 = spawn(pubOk(ch.clone(), "", "multi-ack", "c"));
  const r1 = await m1.join();
  const r2 = await m2.join();
  const r3 = await m3.join();
  const rw = await wMulti.join();
  let multiOk: i64 = 0;
  if (r1 === "ok") multiOk += 1;
  if (r2 === "ok") multiOk += 1;
  if (r3 === "ok") multiOk += 1;
  console.log("multi-ack:", multiOk, rw);

  // 4. Single basic.nack (tag 6)
  try {
    await ch.publish("", "nack-one", "bad");
  } catch (e) {
    if (e instanceof AmqpError)
      console.log("nack-single:", e.name, e.code, e.message);
  }

  // 4b. waitForConfirms() reports a basic.nack that settled before it was called, then clears it
  try {
    await ch.waitForConfirms();
  } catch (e) {
    if (e instanceof AmqpError)
      console.log("nack-prior-wait:", e.name, e.code, e.message);
  }
  await ch.waitForConfirms();
  console.log("nack-prior-clear: ok");

  // 5. multiple=true basic.nack + waitForConfirms() (tags 7, 8)
  const n1 = spawn(pubOk(ch.clone(), "", "nack-multi", "x"));
  await sleep(10);
  const wNack = spawn(waitOk(ch.clone()));
  const n2 = spawn(pubOk(ch.clone(), "", "nack-multi", "y"));
  const nr1 = await n1.join();
  const nr2 = await n2.join();
  const wNackRes = await wNack.join();
  let nackedCount: i64 = 0;
  if (nr1.includes("nacked")) nackedCount += 1;
  if (nr2.includes("nacked")) nackedCount += 1;
  console.log(
    "nack-multi:",
    nackedCount,
    nackedCount === 2 && wNackRes.includes("nacked") ? 2 : 0,
  );

  // 5b. Two separate basic.nack frames in one waitForConfirms() batch do not poison a subsequent clean batch
  const s1 = spawn(pubOk(ch.clone(), "", "nack-two-seq", "p1"));
  const s2 = spawn(pubOk(ch.clone(), "", "nack-two-seq", "p2"));
  await sleep(10);
  const wSeq = spawn(waitOk(ch.clone()));
  const sr1 = await s1.join();
  const sr2 = await s2.join();
  const wSeqRes = await wSeq.join();
  let seqNacks: i64 = 0;
  if (sr1.includes("nacked")) seqNacks += 1;
  if (sr2.includes("nacked")) seqNacks += 1;
  await ch.publish("", "single", "clean-after-two-nacks");
  const cleanAfter = await waitOk(ch.clone());
  console.log(
    "nack-two-seq:",
    seqNacks === 2 && wSeqRes.includes("nacked") ? 2 : 0,
    cleanAfter,
  );

  // 6. maxOutstanding backpressure enforcement
  const bpCh = await conn.createConfirmChannel({ maxOutstanding: 2 });
  let bpTasks: JoinHandle<string>[] = [];
  for (let i: i64 = 0; i < 4; i++) {
    bpTasks.push(spawn(pubOk(bpCh.clone(), "", "bp", "m" + String(i))));
  }
  let bpOk: i64 = 0;
  while (bpTasks.length > 0) {
    const t = bpTasks.pop()!;
    if ((await t.join()) === "ok") bpOk += 1;
  }
  await bpCh.waitForConfirms();
  const maxSeen = brokerBox.state.update((s) => s.bpMaxInFlight);
  console.log("backpressure: max=" + String(maxSeen) + " ok=" + String(bpOk));
  await bpCh.close();

  try {
    await conn.createConfirmChannel({ maxOutstanding: 0 });
  } catch (e) {
    console.log("invalid-max:", e.message);
  }

  // 7. mandatory: true + basic.return delivered to onReturn (both option and method)
  await ch.publish("events", "unroutable", "orphan payload", {
    mandatory: true,
    contentType: "application/json",
    messageId: "ret-1",
  });
  const ret1 = returnedLog.lines.update((g) => g.shift() ?? "");
  console.log("returned:", ret1);

  const lateCh = await conn.createConfirmChannel();
  const lateLog = shared<LogBox>({ lines: new Lock<string[]>([]) });
  const lateRef = lateLog.clone();
  lateCh.onReturn(move (msg: ReturnedMessage) => {
    const line =
      String(msg.replyCode) +
      " " +
      msg.replyText +
      " " +
      msg.exchange +
      " " +
      msg.routingKey +
      " " +
      (msg.properties.contentType ?? "-") +
      " " +
      (msg.properties.messageId ?? "-") +
      " " +
      new TextDecoder().decode(msg.content);
    lateRef.lines.update((g) => g.push(line));
  });
  await lateCh.publish("events", "dead-letter", "second orphan", {
    mandatory: true,
    contentType: "text/plain",
    messageId: "ret-2",
  });
  const ret2 = lateLog.lines.update((g) => g.shift() ?? "");
  console.log("returned-late:", ret2);
  await lateCh.close();

  // 8. Unexpected channel close rejects in-flight publishes and waitForConfirms cleanly
  const c1 = spawn(pubOk(ch.clone(), "", "close-me", "one"));
  await sleep(10);
  const cWait = spawn(waitOk(ch.clone()));
  const c2 = spawn(pubOk(ch.clone(), "", "close-me", "two"));
  const cr1 = await c1.join();
  const _cr2 = await c2.join();
  const crw = await cWait.join();
  console.log("chan-close:", cr1);
  console.log("chan-close-wait:", crw);
  try {
    await ch.waitForConfirms();
  } catch (e) {
    if (e instanceof AmqpError)
      console.log("chan-close-after:", e.code, e.message);
  }
  await conn.close();

  // 9. Unexpected connection drop rejects in-flight and backpressured publishes cleanly
  const conn2 = await connect(url);
  const dropCh = await conn2.createConfirmChannel({ maxOutstanding: 2 });
  const d1 = spawn(pubOk(dropCh.clone(), "", "drop-conn", "d1"));
  const d2 = spawn(pubOk(dropCh.clone(), "", "drop-conn", "d2"));
  const d3 = spawn(pubOk(dropCh.clone(), "", "drop-conn", "d3"));
  const dr1 = await d1.join();
  const dr2 = await d2.join();
  const dr3 = await d3.join();
  console.log(
    "conn-drop:",
    dr1.split(" ")[0],
    dr2.split(" ")[0],
    dr3.split(" ")[0],
  );
}
