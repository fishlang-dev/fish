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
// std:mongodb against a small OP_MSG server in fake.fsh: documents typed through their JSON form,
// CRUD, a cursor read over getMore, a pool shared by tasks, SCRAM-SHA-256, and server errors thrown
// as MongoError.
import { MongoClient, MongoError, BsonError, Collection, objectId, serialize, deserialize, type ObjectId } from "std:mongodb";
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
  for (const url of ["http://x", "mongodb+srv://c.example.com", "mongodb://a:1,b:2/db", "mongodb://h/?maxPoolSize=0"]) {
    try {
      await MongoClient.connect(url);
    } catch (e) {
      if (e instanceof TypeError) console.log("bad url:", e.message);
    }
  }
}
