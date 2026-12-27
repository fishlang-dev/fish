// expect: db: app
// expect: inserted: true
// expect: insertMany: 3 3
// expect: findOne: bo 25 true
// expect: missing: true
// expect: sorted: di,bo,cy,ann
// expect: over 30: 2
// expect: updateOne: 1 1 0
// expect: updateMany: 4 4
// expect: upsert: 0 1
// expect: replaceOne: 1 99 new
// expect: count: 5
// expect: pooled: 54
// expect: first: ann
// expect: closed: true
// expect: deleted: 1 3 1
// expect: duplicate: 11000
// expect: auth: 1
// expect: wrong: 18 AuthenticationFailed
// expect: bson: 3b00000010610001000000026200030000006869000463000c000000083000010a310000016400000000000000044012650000f2052a0100000000
// expect: back: 1 hi 2 2.5 5000000000
// expect: bad type: true
// expect: bad url: a MongoDB URL starts with mongodb://, not http:
// expect: bad url: a mongodb+srv:// URL needs DNS SRV lookups, which Fish's driver doesn't make yet; give a mongodb:// URL naming one host
// expect: bad url: the MongoDB URL names several hosts, and Fish's driver connects to one; name the replica set's primary
// expect: bad url: maxPoolSize is a whole number of at least 1, not '0'
// expect: bad url: maxPoolSize is a whole number of at least 1, not '0'
// expect: bad url: tls is 'true' or 'false', not '1'
// expect: bad url: ssl is 'true' or 'false', not 'yes'
// expect: bad url: tls is 'true' or 'false', not 'TRUE'
// expect: bad url: tls is 'true' or 'false', not ''
// expect: bad url: tlsInsecure is 'true' or 'false', not 'maybe'
// expect: bad url: the MongoDB URL gives tls or ssl as both 'true' and 'false'
// expect: bad url: 'tlsCAFile' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write tls=true, or take 'tlsCAFile' out
// expect: bad url: 'amp;tls' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write tls=true, or take 'amp;tls' out
// expect: bad url: tls is 'true' or 'false', not a value with '@' in it, which isn't shown as it may be part of a password
// expect: bad url: authMechanism 'PLAIN' isn't one Fish's driver speaks; it speaks SCRAM-SHA-256
// expect: date: +275760-09-13T00:00:00.000Z
// expect: date: -271821-04-20T00:00:00.000Z
// expect: date: the BSON date at byte 7 is 8640000000000001 milliseconds from 1970, further than a Date holds
// expect: date: the BSON date at byte 7 is -8640000000000001 milliseconds from 1970, further than a Date holds
// expect: date: the BSON date at byte 7 is 9223372036854775807 milliseconds from 1970, further than a Date holds
// expect: lying: the MongoDB server's reply counts fewer documents than it upserted
// expect: TLS: the connection closed during the TLS handshake
// expect: plain: 0
// expect: gave up on next after 1
// expect: next: the next documents of this MongoDB cursor are lost: an earlier read was cancelled or failed part way, or a clone of the cursor read on; run the find again
// expect: toArray: the next documents of this MongoDB cursor are lost: an earlier read was cancelled or failed part way, or a clone of the cursor read on; run the find again
// expect: closed: true
// expect: gave up on toArray after 0
// expect: next: the next documents of this MongoDB cursor are lost: an earlier read was cancelled or failed part way, or a clone of the cursor read on; run the find again
// expect: patient: 4
// expect: clones not started: 4 4
// expect: first: a
// expect: cursor: b
// expect: clone: the next documents of this MongoDB cursor are lost: an earlier read was cancelled or failed part way, or a clone of the cursor read on; run the find again
// expect: cursor: c
// expect: clone of it: d
// expect: cursor: the next documents of this MongoDB cursor are lost: an earlier read was cancelled or failed part way, or a clone of the cursor read on; run the find again
// std:mongodb against a small OP_MSG server in fake.fsh: documents typed through their JSON form,
// CRUD, a cursor read over getMore, a pool shared by tasks, SCRAM-SHA-256, and server errors thrown
// as MongoError.
import { MongoClient, MongoError, BsonError, Collection, FindCursor, objectId, serialize, deserialize, type ObjectId } from "std:mongodb";
import { fakeMongo } from "./fake.fsh";

type User = { _id?: ObjectId; name: string; age: i64; tags: string[] };

async function bump(users: Collection<User>): Promise<i64> {
  try {
    const r = await users.updateOne({ name: "cy" }, { $inc: { age: 1 } });
    return r.modifiedCount;
  } catch (e) {
    return -1;
  }
}

async function main(): Promise<void> throws MongoError | BsonError | IoError | AbortError | TypeError | TaskPanic {
  const port = await fakeMongo();
  const base = "127.0.0.1:" + String(port);
  const client = await MongoClient.connect("mongodb://" + base + "/app?maxPoolSize=4");
  const db = client.db();
  console.log("db:", db.databaseName);
  const users = db.collection<User>("users");
  const one = await users.insertOne({ name: "ann", age: 40, tags: ["admin"] });
  console.log("inserted:", one.insertedId !== null);
  const many = await users.insertMany([{ name: "bo", age: 25, tags: [] }, { name: "cy", age: 33, tags: ["x", "y"] }, { name: "di", age: 19, tags: [] }]);
  console.log("insertMany:", many.insertedCount, many.insertedIds.length);
  const bo = await users.findOne({ name: "bo" });
  if (bo !== null) console.log("findOne:", bo.name, bo.age, bo._id !== undefined);
  const none = await users.findOne({ name: "zed" });
  console.log("missing:", none === null);
  let cursor = users.find({}, { sort: "age", batchSize: 2 });
  const sorted = await cursor.toArray();
  let names: string[] = [];
  for (const u of sorted) names.push(u.name);
  console.log("sorted:", names.join(","));
  let over = users.find({ age: { $gt: 30 } });
  const older = await over.toArray();
  console.log("over 30:", older.length);
  const set = await users.updateOne({ name: "ann" }, { $set: { age: 41 } });
  console.log("updateOne:", set.matchedCount, set.modifiedCount, set.upsertedCount);
  const all = await users.updateMany({}, { $inc: { age: 1 } });
  console.log("updateMany:", all.matchedCount, all.modifiedCount);
  const up = await users.updateOne({ name: "ed" }, { $set: { age: 50, tags: [] } }, { upsert: true });
  console.log("upsert:", up.matchedCount, up.upsertedCount);
  const replaced = await users.replaceOne({ name: "di" }, { name: "di", age: 99, tags: ["new"] });
  const di = await users.findOne({ name: "di" });
  if (di !== null) console.log("replaceOne:", replaced.modifiedCount, di.age, di.tags.join(","));
  const count = await users.countDocuments({});
  console.log("count:", count);
  let tasks: JoinHandle<i64>[] = [];
  for (let i = 0; i < 20; i++) tasks.push(spawn(bump(users.clone())));
  while (tasks.length > 0) {
    const t = tasks.pop()!;
    await t.join();
  }
  const cy = await users.findOne({ name: "cy" });
  if (cy !== null) console.log("pooled:", cy.age);
  let partial = users.find({}, { batchSize: 1 });
  const head = await partial.next();
  if (head !== null) console.log("first:", head.name);
  await partial.close();
  const after = await partial.next();
  console.log("closed:", after === null);
  const gone = await users.deleteOne({ name: "ed" });
  const rest = await users.deleteMany({ age: { $gt: 30 } });
  const left = await users.countDocuments({});
  console.log("deleted:", gone.deletedCount, rest.deletedCount, left);
  const id = objectId();
  await users.insertOne({ _id: id.clone(), name: "fay", age: 1, tags: [] });
  try {
    await users.insertOne({ _id: id, name: "fay", age: 1, tags: [] });
  } catch (e) {
    if (e instanceof MongoError) console.log("duplicate:", e.code);
  }
  const authed = await MongoClient.connect("mongodb://ann:secret@" + base + "/app?authSource=admin");
  const signedIn = authed.db().collection<User>("users");
  const fays = await signedIn.countDocuments({ name: "fay" });
  console.log("auth:", fays);
  try {
    await MongoClient.connect("mongodb://ann:wrong@" + base + "/app");
  } catch (e) {
    if (e instanceof MongoError) console.log("wrong:", e.code, e.codeName);
  }
  const bytes = serialize({ a: 1, b: "hi", c: [true, null], d: 2.5, e: 5000000000 });
  console.log("bson:", bytes.toHex());
  const back = deserialize<{ a: i64; b: string; c: (boolean | null)[]; d: f64; e: i64 }>(bytes);
  console.log("back:", back.a, back.b, back.c.length, back.d, back.e);
  try {
    deserialize<{ a: string }>(bytes);
  } catch (e) {
    console.log("bad type:", e instanceof BsonError);
  }
  for (const url of ["http://x", "mongodb+srv://c.example.com", "mongodb://a:1,b:2/db", "mongodb://h/?maxPoolSize=0", ...TLS_URLS]) {
    try {
      await MongoClient.connect(url);
    } catch (e) {
      if (e instanceof TypeError) console.log("bad url:", e.message);
    }
  }
  for (const ms of [8640000000000000, -8640000000000000, 8640000000000001, -8640000000000001, 9223372036854775807]) {
    let dated: u8[] = [16, 0, 0, 0, 9, 97, 0];
    for (let i: i64 = 0; i < 8; i++) dated.push(((ms >> (8 * i)) & 255) as u8);
    dated.push(0);
    try {
      const read = deserialize<{ a: { $date: string } }>(dated);
      console.log("date:", read.a.$date);
    } catch (e) {
      console.log("date:", e.message);
    }
  }
  const liar = await TcpListener.bind("127.0.0.1", 0);
  const lies = String(liar.port);
  spawn(lying(liar));
  const misled = await MongoClient.connect("mongodb://127.0.0.1:" + lies);
  try {
    const users = misled.db().collection<User>("users");
    await users.updateOne({ name: "ann" }, { $set: { age: 1 } });
  } catch (e) {
    console.log("lying:", e.message);
  }
  // An option's name is read in any case, so this asks for TLS, which a server that hangs up fails.
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const deaf = String(listener.port);
  spawn(hangUp(listener));
  try {
    await MongoClient.connect("mongodb://127.0.0.1:" + deaf + "/?TLS=true&tlsInsecure=true");
  } catch (e) {
    console.log("TLS:", e.message);
  }
  const plain = await MongoClient.connect("mongodb://" + base + "/app?tls=false&ssl=false&retryWrites=true");
  const empty = plain.db().collection<User>("nobody");
  const nobody = await empty.countDocuments({});
  console.log("plain:", nobody);
  await givingUp(client);
  await cloning(client);
}

const TLS_URLS = [
  "mongodb://h/?maxpoolsize=0",
  "mongodb://h/?tls=1",
  "mongodb://h/?ssl=yes",
  "mongodb://h/?tls=TRUE",
  "mongodb://h/?tls=",
  "mongodb://h/?tls=true&tlsInsecure=maybe",
  "mongodb://h/?tls=false&ssl=true",
  "mongodb://h/?tlsCAFile=/ca.pem",
  "mongodb://h/?w=1&amp;tls=true",
  "mongodb://u:12?tls=secret@h/db",
  "mongodb://h/?authmechanism=PLAIN",
];

// Answers every command with an upsert that matched as few documents as an i64 can say.
async function lying(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept();
    const doc = serialize({ ok: 1, maxWireVersion: 17, n: -9223372036854775807 - 1, nModified: 0, upserted: [{ index: 0 }] });
    let reply: u8[] = [];
    for (const n of [(doc.length as i64) + 21, 0, 0, 2013, 0]) for (let i: i64 = 0; i < 4; i++) reply.push(((n >> (8 * i)) & 255) as u8);
    reply.push(0);
    for (const b of doc) reply.push(b);
    while (true) {
      const got = await conn.read(65536);
      if (got.length === 0) return;
      await conn.write(reply.clone());
    }
  } catch (e) {
    return;
  }
}

async function hangUp(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept();
    await conn.read(65536);
  } catch (e) {
    return;
  }
}

async function late(): Promise<string> {
  await sleep(100);
  return "late";
}

async function nextOf(cursor: Mut<FindCursor<User>>): Promise<string> {
  try {
    const u = await cursor.next();
    return u === null ? "none" : u.name;
  } catch (e) {
    return e.message;
  }
}

async function allOf(cursor: Mut<FindCursor<User>>): Promise<string> {
  try {
    const all = await cursor.toArray();
    return String(all.length);
  } catch (e) {
    return e.message;
  }
}

// A read given up while the server's next batch is on its way: that batch can't be asked for again,
// so the cursor says so and doesn't go on past it.
async function givingUp(client: Ref<MongoClient>): Promise<void> throws MongoError | BsonError | IoError | AbortError {
  const slow = client.db().collection<User>("slow");
  await slow.insertMany(["a", "b", "c", "d"].map((name): User => ({ name, age: 1, tags: [] })));
  let cursor = slow.find({}, { batchSize: 1 });
  let read = 0;
  while (true) {
    const got = await Promise.race([nextOf(cursor), late()]);
    if (got === "late") break;
    read++;
  }
  console.log("gave up on next after", read);
  const again = await nextOf(cursor);
  console.log("next:", again);
  const rest = await allOf(cursor);
  console.log("toArray:", rest);
  await cursor.close();
  const closed = await cursor.next();
  console.log("closed:", closed === null);
  let whole = slow.find({}, { batchSize: 3 });
  const got = await Promise.race([allOf(whole), late()]);
  console.log("gave up on toArray after", got === "late" ? "0" : got);
  const after = await nextOf(whole);
  console.log("next:", after);
  let patient = slow.find({}, { batchSize: 3 });
  const all = await allOf(patient);
  console.log("patient:", all);
}

// A cursor and its clone each run a find of their own when neither has started. Once one has, the
// server gives each batch once, so the copy that didn't get it says so and doesn't skip it.
async function cloning(client: Ref<MongoClient>): Promise<void> throws MongoError | BsonError | IoError | AbortError {
  const letters = client.db().collection<User>("letters");
  await letters.insertMany(["a", "b", "c", "d"].map((name): User => ({ name, age: 1, tags: [] })));
  let held = { cursor: letters.find({}, { batchSize: 1 }) };
  let copied = held.clone();
  const mine = await allOf(held.cursor);
  const theirs = await allOf(copied.cursor);
  console.log("clones not started:", mine, theirs);
  let cursor = letters.find({}, { batchSize: 1 });
  const first = await nextOf(cursor);
  let clone = cursor.clone();
  console.log("first:", first);
  console.log("cursor:", await nextOf(cursor));
  console.log("clone:", await nextOf(clone));
  console.log("cursor:", await nextOf(cursor));
  let later = cursor.clone();
  console.log("clone of it:", await nextOf(later));
  console.log("cursor:", await nextOf(cursor));
}
