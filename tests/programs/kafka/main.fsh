// expect: murmur2: 340 166 112
// expect: events: 0 0
// expect: events: 2 0
// expect: alice goes to 0 bob to 0 carol to 2
// expect: turns: 0 3
// expect: turns: 1 0
// expect: turns: 2 1
// expect: batch: orders 0 1
// expect: batch: audit 0 0
// expect: after a closed connection: connected again
// expect: acks 0: -1
// expect: refused: TOPIC_AUTHORIZATION_FAILED 29 false
// expect: first: orders 0 0 null o1 web
// expect: first: orders 0 1 k null -
// expect: first: orders 0 2 null o3 -
// expect: first: orders 0 3 null o4 -
// expect: second: 3 o4
// expect: second: 4 o5
// expect: events read: 0 0 a1
// expect: events read: 0 1 b1
// expect: events read: 0 2 a2
// expect: events read: 0 3 x
// expect: events read: 1 0 y
// expect: events read: 2 0 c1
// expect: events read: 2 1 z
// expect: bad broker: a Kafka broker is 'host:port', not 'nohost'
// std:kafka against a one-node broker in fake.fsh: keyed messages partitioned by murmur2 as Java's
// client does, key-less ones taking turns, one batch per partition, a refused topic thrown as
// KafkaError, and consumer groups reading from the beginning, committing, and resuming from the
// commit.
import { Kafka, KafkaError, Producer, partitionForKey } from "std:kafka";
import { fakeKafka } from "./fake.fsh";

function text(b: Ref<u8[] | null>): string {
  return b === null ? "null" : new TextDecoder().decode(b);
}

async function more(producer: Producer): Promise<void> throws KafkaError | IoError | AbortError {
  await producer.send({ topic: "orders", messages: [{ value: "o4" }, { value: "o5" }] });
}

async function main(): Promise<void> throws IoError | AbortError | KafkaError | TypeError {
  console.log("murmur2:", partitionForKey("21", 1000), partitionForKey("foobar", 1000), partitionForKey("a-little-bit-long-string", 1000));
  const port = await fakeKafka();
  const kafka = new Kafka({ clientId: "golden", brokers: ["127.0.0.1:" + String(port)] });
  const producer = kafka.producer();
  await producer.connect();
  const keyed = await producer.send({ topic: "events", messages: [{ key: "alice", value: "a1" }, { key: "bob", value: "b1" }, { key: "alice", value: "a2" }, { key: "carol", value: "c1" }] });
  for (const r of keyed) console.log("events:", r.partition, r.baseOffset);
  console.log("alice goes to", partitionForKey("alice", 3), "bob to", partitionForKey("bob", 3), "carol to", partitionForKey("carol", 3));
  const turns = await producer.send({ topic: "events", messages: [{ value: "x" }, { value: "y" }, { value: "z", partition: 2 }] });
  for (const r of turns) console.log("turns:", r.partition, r.baseOffset);
  const headers: Record<string, string> = { source: "web" };
  await producer.send({ topic: "orders", messages: [{ value: "o1", headers: headers }] });
  const both = await producer.sendBatch({ topicMessages: [{ topic: "orders", messages: [{ key: "k", value: null }] }, { topic: "audit", messages: [{ value: "seen" }] }] });
  for (const r of both) console.log("batch:", r.topicName, r.partition, r.baseOffset);
  await producer.send({ topic: "hangup", messages: [{ value: "h" }] });
  await producer.connect();
  console.log("after a closed connection: connected again");
  const quiet = await producer.send({ topic: "orders", messages: [{ value: "o3" }], acks: 0 });
  console.log("acks 0:", quiet[0].baseOffset);
  try {
    await producer.send({ topic: "forbidden", messages: [{ value: "no" }] });
  } catch (e) {
    if (e instanceof KafkaError) console.log("refused:", e.type, e.code, e.retriable);
  }
  let first = kafka.consumer({ groupId: "g", maxWaitTimeInMs: 50 });
  await first.connect();
  await first.subscribe({ topics: ["orders"], fromBeginning: true });
  for await (const { topic, partition, message } of first.messages()) {
    console.log("first:", topic, partition, message.offset, text(message.key), text(message.value), message.headers["source"] ?? "-");
    if (text(message.value) === "o3") spawn(more(producer.clone()));
    if (text(message.value) === "o4") break;
  }
  // The group committed through o3 before fetching o4, which it handed out and didn't commit.
  let second = kafka.consumer({ groupId: "g", maxWaitTimeInMs: 50 });
  await second.subscribe({ topics: ["orders"] });
  for await (const p of second.messages()) {
    console.log("second:", p.message.offset, text(p.message.value));
    if (text(p.message.value) === "o5") break;
  }
  let all = kafka.consumer({ groupId: "all", maxWaitTimeInMs: 50 });
  await all.subscribe({ topics: ["events"], fromBeginning: true });
  let seen = 0;
  for await (const p of all.messages()) {
    console.log("events read:", p.partition, p.message.offset, text(p.message.value));
    seen += 1;
    if (seen === 7) break;
  }
  await producer.disconnect();
  try {
    new Kafka({ brokers: ["nohost"] });
  } catch (e) {
    console.log("bad broker:", e.message);
  }
}
