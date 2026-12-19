// expect: greet: greet.joe hi -
// expect: greet: greet.ann yo 7
// expect: once: 1
// expect: queue: 2 2
// expect: request: hello me / hello again
// expect: slow: TIMEOUT no response to the request on 'slow' within 50 ms
// expect: nobody: 503 no responders are subscribed to 'nobody'
// expect: subject: BAD_SUBJECT
// expect: payload: MAX_PAYLOAD_EXCEEDED
// expect: refused: AUTHORIZATION_VIOLATION
// expect: after close: 0
// expect: closed: CONNECTION_CLOSED
// expect: bad server: a NATS server is 'host:port' or 'nats://host:port', not 'nats://:0'
// std:nats against a small server in fake.fsh: wildcard subscriptions, headers, max, queue
// groups, request and reply with timeouts and no responders, the server's limits and refusals, and
// closing.
import { connect, NatsConnection, NatsError, Subscription } from "std:nats";
import { fakeNats } from "./fake.fsh";

async function answering(sub: Subscription): Promise<void> throws NatsError | IoError | AbortError {
  for await (const m of sub.messages()) await m.respond("hello " + m.string());
}

async function counted(sub: Subscription): Promise<i64> {
  let n = 0;
  for await (const _ of sub.messages()) n += 1;
  return n;
}

async function failing(nc: Ref<NatsConnection>, subject: string, data: string, timeout: i64): Promise<void> throws IoError | AbortError {
  try {
    const r = await nc.request(subject, data, { timeout: timeout });
    console.log("answered:", r.string());
  } catch (e) {
    if (e instanceof NatsError) console.log(subject + ":", e.code, e.message);
  }
}

async function main(): Promise<void> throws NatsError | TypeError | IoError | AbortError {
  const port = await fakeNats();
  const nc = await connect({ servers: "nats://127.0.0.1:" + String(port), name: "golden" });
  const greet = await nc.subscribe("greet.*");
  await nc.publish("greet.joe", "hi");
  const headers: Record<string, string> = { "X-Id": "7" };
  await nc.publish("greet.ann", "yo", { headers: headers });
  let seen = 0;
  for await (const m of greet.messages()) {
    console.log("greet:", m.subject, m.string(), m.header("X-Id") ?? "-");
    seen += 1;
    if (seen === 2) break;
  }
  const once = await nc.subscribe("once", { max: 1 });
  await nc.publish("once", "1");
  await nc.publish("once", "2");
  await nc.flush();
  for await (const m of once.messages()) console.log("once:", m.string());
  const a = await nc.subscribe("jobs", { queue: "workers" });
  const b = await nc.subscribe("jobs", { queue: "workers" });
  for (let i = 0; i < 4; i++) await nc.publish("jobs", String(i));
  await nc.flush();
  await a.unsubscribe();
  await b.unsubscribe();
  const na = await counted(a);
  const nb = await counted(b);
  console.log("queue:", na, nb);
  const helper = await nc.subscribe("help");
  spawn(answering(helper));
  const r = await nc.request("help", "me");
  const r2 = await nc.request("help", "again");
  console.log("request:", r.string(), "/", r2.string());
  await nc.subscribe("slow");
  await failing(nc, "slow", "x", 50);
  await failing(nc, "nobody", "x", 1000);
  try {
    await nc.publish("a b", "x");
  } catch (e) {
    if (e instanceof NatsError) console.log("subject:", e.code);
  }
  try {
    await nc.publish("big", "x".repeat(2000));
  } catch (e) {
    if (e instanceof NatsError) console.log("payload:", e.code);
  }
  try {
    await connect({ servers: ["127.0.0.1:" + String(port)], user: "bad", pass: "x" });
  } catch (e) {
    if (e instanceof NatsError) console.log("refused:", e.code);
  }
  const closing = await nc.subscribe("closing");
  await nc.close();
  const left = await counted(closing);
  console.log("after close:", left);
  try {
    await nc.publish("x", "y");
  } catch (e) {
    if (e instanceof NatsError) console.log("closed:", e.code);
  }
  try {
    await connect({ servers: "nats://:0" });
  } catch (e) {
    console.log("bad server:", e.message);
  }
}
