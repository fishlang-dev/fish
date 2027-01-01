// expect: agg-typed: eng=300,ops=150,sales=50 getMore=2 opts=true
// expect: agg-default: 3
// expect: idx-create: dept_1_score_-1 uniq_email bio_text
// expect: idx-list: _id_,dept_1_score_-1,uniq_email,bio_text unique=true ttl=3600 getMore=1
// expect: idx-drop: _id_,dept_1_score_-1,uniq_email
// expect: idx-drop-missing: 27 IndexNotFound
// expect: fau-before: old=100 now=110
// expect: fau-after: score=225 opts=true
// expect: fau-upsert: created=999
// expect: fau-missing: true
// expect: fau-bad-ret: true
// expect: far-after: replaced=777
// expect: far-upsert-before: null=true count=8
// expect: fad: deleted=50 left=7 missing=true
// expect: distinct-all: 4
// expect: distinct-filtered: 1 opts=true
// expect: bulk-empty: 0 0 0 0 0
// expect: bulk-ordered: ins=2 match=3 mod=3 del=2 ups=1 upsIdx=2
// expect: bulk-ordered-err: 11000 after=false
// expect: bulk-unordered-err: 11000 applied=true
// expect: bulk-invalid: true
// expect: upsert-one: 0 0 1 true
// expect: upsert-replace: 0 0 1 true
// expect: upsert-many: 0 0 1 true
// Tests Collection.aggregate, createIndex/dropIndex/listIndexes, findOneAndUpdate,
// findOneAndReplace, findOneAndDelete, distinct, bulkWrite, and upserts over OP_MSG.
import {
  MongoClient,
  MongoError,
  BsonError,
  objectId,
  serialize,
  deserialize,
  type ObjectId,
  type BsonValue,
  type BulkWriteOperation,
} from "std:mongodb";

type Employee = {
  _id?: ObjectId;
  name: string;
  dept: string;
  score: i64;
  active: boolean;
};

type DeptSummary = {
  _id: string;
  total: i64;
};

type MockStore = {
  collections: Map<string, Json[]>;
  indexes: Map<string, Json[]>;
  cursors: Map<i64, Json[]>;
  nextCursor: i64;
  aggGetMores: i64;
  idxGetMores: i64;
  lastAggOptsOk: boolean;
  lastFauOptsOk: boolean;
  lastDistinctOptsOk: boolean;
};

type MockServer = {
  store: Lock<MockStore>;
};

function j(text: string): Json {
  try {
    return JSON.parse<Json>(text);
  } catch (e) {
    return null;
  }
}

function obj(): Map<string, Json> {
  return new Map<string, Json>();
}

function ok(m: Mut<Map<string, Json>>): Json {
  m.set("ok", 1.0);
  return m.clone();
}

function failed(message: string, code: f64, codeName: string): Json {
  let m = obj();
  m.set("ok", 0.0);
  m.set("errmsg", message);
  m.set("code", code);
  m.set("codeName", codeName);
  return m;
}

function num(v: Ref<Json | null>): f64 {
  if (v !== null && typeof v === "number") return v;
  return 0.0;
}

function text(v: Ref<Json | null>): string {
  if (v !== null && typeof v === "string") return v.clone();
  return "";
}

function list(v: Ref<Json | null>): Json[] {
  if (v !== null && Array.isArray(v)) return v.clone();
  return [];
}

function le32(out: Mut<u8[]>, n: i64): void {
  for (let i = 0; i < 4; i++) out.push(((n >> (8 * i)) & 255) as u8);
}

function get32(b: Ref<u8[]>, at: i64): i64 {
  let n: i64 = 0;
  for (let i = 3; i >= 0; i--) n = (n << 8) | (b[(at + i) as usize] as i64);
  return n;
}

async function readMsg(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
): Promise<u8[] | null> throws IoError | AbortError {
  while (true) {
    if (buffer.length >= 4) {
      const n = get32(buffer, 0);
      if ((buffer.length as i64) >= n) {
        const whole = buffer.splice(0, n);
        return whole.slice(21, n);
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

function matches(doc: Ref<Json>, filter: Ref<Json | null>): boolean {
  if (filter === null || !(filter instanceof Map) || !(doc instanceof Map))
    return true;
  for (const [k, want] of filter) {
    const have = doc.get(k);
    if (want instanceof Map && want.has("$gt")) {
      if (!(num(have) > num(want.get("$gt")))) return false;
    } else if (JSON.stringify(have) !== JSON.stringify(want)) return false;
  }
  return true;
}

function applyUpdate(doc: Ref<Json>, update: Ref<Json | null>): Json {
  if (!(doc instanceof Map) || update === null || !(update instanceof Map))
    return doc.clone();
  let out = doc.clone();
  if (!update.has("$set") && !update.has("$inc")) {
    let replaced = obj();
    const id = doc.get("_id");
    if (id !== null) replaced.set("_id", id.clone());
    for (const [k, v] of update) replaced.set(k, v.clone());
    return replaced;
  }
  const set = update.get("$set");
  if (set !== null && set instanceof Map)
    for (const [k, v] of set) out.set(k, v.clone());
  const inc = update.get("$inc");
  if (inc !== null && inc instanceof Map)
    for (const [k, v] of inc) out.set(k, num(out.get(k)) + num(v));
  return out;
}

function sortDocs(docs: Mut<Json[]>, sort: Ref<Json | null>): void {
  if (sort === null || !(sort instanceof Map)) return;
  for (const [k, dir] of sort) {
    const key = k.clone();
    const up = num(dir) > 0.0;
    docs.sort((a, b) => {
      if (a instanceof Map && b instanceof Map) {
        const av = a.get(key);
        const bv = b.get(key);
        if (typeof av === "string" && typeof bv === "string") {
          if (av < bv) return up ? -1.0 : 1.0;
          if (av > bv) return up ? 1.0 : -1.0;
          return 0.0;
        }
        const x = num(av);
        const y = num(bv);
        return up ? x - y : y - x;
      }
      return 0.0;
    });
  }
}

function takeBatch(docs: Mut<Json[]>, n: i64): Json[] {
  return docs.splice(0, n < (docs.length as i64) ? n : (docs.length as i64));
}

function cursorReply(
  s: Mut<MockStore>,
  ns: string,
  field: string,
  docs: Json[],
  id: i64,
): Json {
  let cursor = obj();
  cursor.set("id", id as f64);
  cursor.set("ns", ns);
  cursor.set(field, docs);
  let m = obj();
  m.set("cursor", cursor);
  if (id !== 0 && field === "firstBatch") s.nextCursor += 1;
  return ok(m);
}

function ensureDefaultIndexes(s: Mut<MockStore>, coll: string): Json[] {
  const existing = s.indexes.get(coll);
  if (existing !== null) return existing.clone();
  let idKey = obj();
  idKey.set("_id", 1.0);
  let idIdx = obj();
  idIdx.set("v", 2.0);
  idIdx.set("key", idKey);
  idIdx.set("name", "_id_");
  const init: Json[] = [idIdx];
  s.indexes.set(coll, init.clone());
  return init;
}

function makeUpsertId(): Json {
  const oid = objectId();
  let m = obj();
  m.set("$oid", oid.$oid);
  return m;
}

function handleCommand(
  s: Mut<MockStore>,
  name: string,
  command: Ref<Map<string, Json>>,
): Json {
  const coll = text(command.get(name));
  if (name === "hello") {
    let m = obj();
    m.set("isWritablePrimary", true);
    m.set("maxWireVersion", 17.0);
    return ok(m);
  }
  let docs: Json[] = [];
  const held = s.collections.get(coll);
  if (held !== null) docs = held.clone();

  if (name === "insert") {
    const ordered = command.get("ordered") !== false;
    let n = 0.0;
    let errors: Json[] = [];
    const incoming = list(command.get("documents"));
    for (let i: usize = 0; i < incoming.length; i++) {
      const d = incoming[i].clone();
      let dup = false;
      if (d instanceof Map) {
        for (const have of docs) {
          if (
            have instanceof Map &&
            JSON.stringify(have.get("_id")) === JSON.stringify(d.get("_id"))
          )
            dup = true;
        }
      }
      if (dup) {
        let e = obj();
        e.set("index", i as f64);
        e.set("code", 11000.0);
        e.set("errmsg", "E11000 duplicate key error collection: " + coll);
        errors.push(e);
        if (ordered) break;
        continue;
      }
      docs.push(d.clone());
      n += 1.0;
    }
    s.collections.set(coll, docs);
    let m = obj();
    m.set("n", n);
    if (errors.length > 0) m.set("writeErrors", errors);
    return ok(m);
  }

  if (name === "find") {
    const filter = command.get("filter");
    let found: Json[] = [];
    for (const d of docs) if (matches(d, filter)) found.push(d.clone());
    sortDocs(found, command.get("sort"));
    const limit = num(command.get("limit")) as i64;
    if (limit > 0 && (found.length as i64) > limit) found.splice(limit);
    const size = command.has("batchSize")
      ? (num(command.get("batchSize")) as i64)
      : 101;
    const first = takeBatch(found, size);
    const id =
      found.length > 0 && !command.has("singleBatch") ? s.nextCursor : 0;
    if (id !== 0) s.cursors.set(id, found);
    return cursorReply(s, coll, "firstBatch", first, id);
  }

  if (name === "count") {
    const query = command.get("query");
    let n = 0.0;
    for (const d of docs) if (matches(d, query)) n += 1.0;
    let m = obj();
    m.set("n", n);
    return ok(m);
  }

  if (name === "update") {
    let n = 0.0;
    let modified = 0.0;
    let upserted: Json[] = [];
    const updates = list(command.get("updates"));
    for (let idx: usize = 0; idx < updates.length; idx++) {
      const u = updates[idx].clone();
      if (!(u instanceof Map)) continue;
      const q = u.get("q");
      const change = u.get("u");
      const multi = u.get("multi") === true;
      let hit = false;
      for (let i: usize = 0; i < docs.length; i++) {
        if (!matches(docs[i], q)) continue;
        hit = true;
        n += 1.0;
        const next = applyUpdate(docs[i], change);
        if (JSON.stringify(next) !== JSON.stringify(docs[i])) modified += 1.0;
        docs[i] = next;
        if (!multi) break;
      }
      if (!hit && u.get("upsert") === true) {
        let made = obj();
        if (q !== null && q instanceof Map)
          for (const [k, v] of q) made.set(k, v.clone());
        const doc = applyUpdate(made, change);
        const uid = makeUpsertId();
        if (doc instanceof Map) {
          let withIdDoc = doc.clone();
          if (!withIdDoc.has("_id")) withIdDoc.set("_id", uid.clone());
          docs.push(withIdDoc);
        } else {
          docs.push(doc);
        }
        let one = obj();
        one.set("index", idx as f64);
        one.set("_id", uid);
        upserted.push(one);
        n += 1.0;
      }
    }
    s.collections.set(coll, docs);
    let m = obj();
    m.set("n", n);
    m.set("nModified", modified);
    if (upserted.length > 0) m.set("upserted", upserted);
    return ok(m);
  }

  if (name === "delete") {
    let n = 0.0;
    for (const d of list(command.get("deletes"))) {
      if (!(d instanceof Map)) continue;
      const q = d.get("q");
      const one = num(d.get("limit")) === 1.0;
      let kept: Json[] = [];
      let gone = false;
      for (const doc of docs) {
        if (!(one && gone) && matches(doc, q)) {
          n += 1.0;
          gone = true;
        } else kept.push(doc.clone());
      }
      docs = kept;
    }
    s.collections.set(coll, docs);
    let m = obj();
    m.set("n", n);
    return ok(m);
  }

  if (name === "aggregate") {
    if (
      command.get("allowDiskUse") === true &&
      num(command.get("maxTimeMS")) === 5000.0 &&
      text(command.get("comment")) === "dept-rollup" &&
      text(command.get("hint")) === "dept_1"
    ) {
      s.lastAggOptsOk = true;
    }
    let current = docs.clone();
    for (const stage of list(command.get("pipeline"))) {
      if (!(stage instanceof Map)) continue;
      if (stage.has("$match")) {
        const mf = stage.get("$match");
        let filtered: Json[] = [];
        for (const d of current) if (matches(d, mf)) filtered.push(d.clone());
        current = filtered;
      } else if (stage.has("$group")) {
        const grp = stage.get("$group");
        if (grp !== null && grp instanceof Map) {
          const idExpr = text(grp.get("_id"));
          const keyField = idExpr.startsWith("$") ? idExpr.slice(1) : idExpr;
          let sums = new Map<string, f64>();
          let order: string[] = [];
          for (const d of current) {
            if (!(d instanceof Map)) continue;
            const k = text(d.get(keyField));
            const val = num(d.get("score"));
            const prev = sums.get(k);
            if (prev === null) {
              order.push(k.clone());
              sums.set(k, val);
            } else {
              sums.set(k, prev + val);
            }
          }
          let grouped: Json[] = [];
          for (const k of order) {
            let row = obj();
            row.set("_id", k.clone());
            row.set("total", sums.get(k) ?? 0.0);
            grouped.push(row);
          }
          current = grouped;
        }
      } else if (stage.has("$sort")) {
        sortDocs(current, stage.get("$sort"));
      }
    }
    const cursorOpt = command.get("cursor");
    let size: i64 = 101;
    if (
      cursorOpt !== null &&
      cursorOpt instanceof Map &&
      cursorOpt.has("batchSize")
    )
      size = num(cursorOpt.get("batchSize")) as i64;
    const first = takeBatch(current, size);
    const id = current.length > 0 ? s.nextCursor : 0;
    if (id !== 0) s.cursors.set(id, current);
    return cursorReply(s, coll, "firstBatch", first, id);
  }

  if (name === "getMore") {
    const id = num(command.get("getMore")) as i64;
    const target = text(command.get("collection"));
    if (target === "idx_test") s.idxGetMores += 1;
    else s.aggGetMores += 1;
    let rest: Json[] = [];
    const heldRest = s.cursors.get(id);
    if (heldRest !== null) rest = heldRest.clone();
    const size = command.has("batchSize")
      ? (num(command.get("batchSize")) as i64)
      : 101;
    const next = takeBatch(rest, size);
    if (rest.length === 0) {
      s.cursors.delete(id);
      return cursorReply(s, target, "nextBatch", next, 0);
    }
    s.cursors.set(id, rest);
    return cursorReply(s, target, "nextBatch", next, id);
  }

  if (name === "createIndexes") {
    let idxs = ensureDefaultIndexes(s, coll);
    for (const spec of list(command.get("indexes"))) {
      if (!(spec instanceof Map)) continue;
      let stored = spec.clone();
      stored.set("v", 2.0);
      idxs.push(stored);
    }
    const numAfter = idxs.length as f64;
    s.indexes.set(coll, idxs);
    let m = obj();
    m.set("numIndexesAfter", numAfter);
    return ok(m);
  }

  if (name === "listIndexes") {
    let idxs = ensureDefaultIndexes(s, coll);
    const cursorOpt = command.get("cursor");
    let size: i64 = 101;
    if (
      cursorOpt !== null &&
      cursorOpt instanceof Map &&
      cursorOpt.has("batchSize")
    )
      size = num(cursorOpt.get("batchSize")) as i64;
    const first = takeBatch(idxs, size);
    const id = idxs.length > 0 ? s.nextCursor : 0;
    if (id !== 0) s.cursors.set(id, idxs);
    return cursorReply(s, coll, "firstBatch", first, id);
  }

  if (name === "dropIndexes") {
    const targetName = text(command.get("index"));
    let idxs = ensureDefaultIndexes(s, coll);
    let kept: Json[] = [];
    let found = false;
    for (const ix of idxs) {
      if (ix instanceof Map && text(ix.get("name")) === targetName)
        found = true;
      else kept.push(ix.clone());
    }
    if (!found)
      return failed(
        "index not found with name [" + targetName + "]",
        27.0,
        "IndexNotFound",
      );
    s.indexes.set(coll, kept);
    let m = obj();
    m.set("nIndexesWas", idxs.length as f64);
    return ok(m);
  }

  if (name === "findAndModify") {
    if (
      command.has("fields") &&
      command.has("arrayFilters") &&
      text(command.get("hint")) === "score_1" &&
      num(command.get("maxTimeMS")) === 3000.0
    ) {
      s.lastFauOptsOk = true;
    }
    const query = command.get("query");
    const wantRemove = command.get("remove") === true;
    const wantNew = command.get("new") === true;
    const wantUpsert = command.get("upsert") === true;
    let candidates: Json[] = [];
    for (const d of docs) if (matches(d, query)) candidates.push(d.clone());
    sortDocs(candidates, command.get("sort"));
    let targetIdx: i64 = -1;
    if (candidates.length > 0) {
      const targetJson = JSON.stringify(candidates[0]);
      for (let i: usize = 0; i < docs.length; i++) {
        if (JSON.stringify(docs[i]) === targetJson) {
          targetIdx = i as i64;
          break;
        }
      }
    }
    let m = obj();
    if (targetIdx < 0) {
      if (!wantRemove && wantUpsert) {
        let made = obj();
        if (query !== null && query instanceof Map)
          for (const [k, v] of query) made.set(k, v.clone());
        const created = applyUpdate(made, command.get("update"));
        docs.push(created.clone());
        s.collections.set(coll, docs);
        m.set("value", wantNew ? created : null);
        return ok(m);
      }
      m.set("value", null);
      return ok(m);
    }
    const before = docs[targetIdx as usize].clone();
    if (wantRemove) {
      docs.splice(targetIdx, 1);
      s.collections.set(coll, docs);
      m.set("value", before);
      return ok(m);
    }
    const after = applyUpdate(before, command.get("update"));
    docs[targetIdx as usize] = after.clone();
    s.collections.set(coll, docs);
    m.set("value", wantNew ? after : before);
    return ok(m);
  }

  if (name === "distinct") {
    if (
      num(command.get("maxTimeMS")) === 2000.0 &&
      text(command.get("comment")) === "active-depts"
    ) {
      s.lastDistinctOptsOk = true;
    }
    const field = text(command.get("key"));
    const query = command.get("query");
    let seen = new Set<string>();
    let values: Json[] = [];
    for (const d of docs) {
      if (!matches(d, query)) continue;
      if (!(d instanceof Map)) continue;
      const v = d.get(field);
      if (v === null) continue;
      const key = JSON.stringify(v);
      if (!seen.has(key)) {
        seen.add(key);
        values.push(v.clone());
      }
    }
    let m = obj();
    m.set("values", values);
    return ok(m);
  }

  return failed("no such command: '" + name + "'", 59.0, "CommandNotFound");
}

async function serveConn(
  conn: TcpStream,
  server: shared<MockServer>,
): Promise<void> {
  let buffer: u8[] = [];
  try {
    while (true) {
      const body = await readMsg(conn, buffer);
      if (body === null) return;
      const command = deserialize<Json>(body);
      if (!(command instanceof Map)) return;
      let name = "";
      for (const [k, _v] of command) {
        name = k;
        break;
      }
      const reply = server.store.update((s) => handleCommand(s, name, command));
      const doc = serialize(reply);
      let out: u8[] = [];
      le32(out, (doc.length as i64) + 21);
      le32(out, 0);
      le32(out, 0);
      le32(out, 2013);
      le32(out, 0);
      out.push(0);
      for (const b of doc) out.push(b);
      await conn.write(out);
    }
  } catch (e) {
    return;
  }
}

async function startMock(): Promise<[i64, shared<MockServer>]> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const store: MockStore = {
    collections: new Map(),
    indexes: new Map(),
    cursors: new Map(),
    nextCursor: 1,
    aggGetMores: 0,
    idxGetMores: 0,
    lastAggOptsOk: false,
    lastFauOptsOk: false,
    lastDistinctOptsOk: false,
  };
  const server = shared<MockServer>({ store: new Lock(store) });
  const srv = server.clone();
  spawn(async () => {
    while (true) {
      try {
        const conn = await listener.accept();
        spawn(serveConn(conn, srv.clone()));
      } catch (e) {
        return;
      }
    }
  });
  return [port, server];
}

async function main(): Promise<void> throws
  MongoError | BsonError | IoError | AbortError | TypeError {
  const [port, server] = await startMock();
  const client = await MongoClient.connect(
    "mongodb://127.0.0.1:" + String(port) + "/app",
  );
  const db = client.db();
  const emps = db.collection<Employee>("emps");

  await emps.insertMany([
    { name: "ann", dept: "eng", score: 100, active: true },
    { name: "bo", dept: "eng", score: 200, active: true },
    { name: "cy", dept: "ops", score: 150, active: true },
    { name: "di", dept: "sales", score: 50, active: false },
    { name: "ed", dept: "sales", score: 50, active: true },
    { name: "fay", dept: "ops", score: 80, active: false },
  ]);

  // 1. Multi-batch aggregate<R> + getMore + options
  const pipeline: BsonValue[] = [
    j('{"$match":{"active":true}}'),
    j('{"$group":{"_id":"$dept","total":{"$sum":"$score"}}}'),
    j('{"$sort":{"total":-1}}'),
  ];
  const summaries = await emps.aggregate<DeptSummary>(pipeline.clone(), {
    batchSize: 1,
    allowDiskUse: true,
    maxTimeMS: 5000,
    comment: "dept-rollup",
    hint: "dept_1",
  });
  let parts: string[] = [];
  for (const row of summaries) parts.push(row._id + "=" + String(row.total));
  const aggMeta = server.store.update((s) => [s.aggGetMores, s.lastAggOptsOk]);
  console.log(
    "agg-typed:",
    parts.join(","),
    "getMore=" + String(aggMeta[0]),
    "opts=" + String(aggMeta[1]),
  );

  const rawAgg = await emps.aggregate(pipeline);
  console.log("agg-default:", rawAgg.length);

  // 2. createIndex, listIndexes (multi-batch), dropIndex
  const idxColl = db.collection<Employee>("idx_test");
  const idx1 = await idxColl.createIndex({ dept: 1, score: -1 });
  const idx2 = await idxColl.createIndex(
    { email: 1 },
    {
      name: "uniq_email",
      unique: true,
      sparse: true,
      expireAfterSeconds: 3600,
      background: true,
      partialFilterExpression: j('{"active":true}'),
    },
  );
  const idx3 = await idxColl.createIndex({ bio: "text" });
  console.log("idx-create:", idx1, idx2, idx3);

  const listed = await idxColl.listIndexes({ batchSize: 2 });
  let idxNames: string[] = [];
  let uniqFlag = false;
  let ttlVal: i64 = 0;
  for (const ix of listed) {
    idxNames.push(ix.name.clone());
    if (ix.name === "uniq_email") {
      uniqFlag = ix.unique ?? false;
      ttlVal = ix.expireAfterSeconds ?? 0;
    }
  }
  const idxGetMores = server.store.update((s) => s.idxGetMores);
  console.log(
    "idx-list:",
    idxNames.join(","),
    "unique=" + String(uniqFlag),
    "ttl=" + String(ttlVal),
    "getMore=" + String(idxGetMores),
  );

  await idxColl.dropIndex("bio_text");
  const afterDrop = await idxColl.listIndexes();
  let afterNames: string[] = [];
  for (const ix of afterDrop) afterNames.push(ix.name.clone());
  console.log("idx-drop:", afterNames.join(","));

  try {
    await idxColl.dropIndex("no_such_index");
  } catch (e) {
    if (e instanceof MongoError)
      console.log("idx-drop-missing:", e.code, e.codeName);
  }

  // 3. findOneAndUpdate, findOneAndReplace, findOneAndDelete
  const beforeAnn = await emps.findOneAndUpdate(
    { name: "ann" },
    { $inc: { score: 10 } },
  );
  const nowAnn = await emps.findOne({ name: "ann" });
  if (beforeAnn !== null && nowAnn !== null)
    console.log(
      "fau-before:",
      "old=" + String(beforeAnn.score),
      "now=" + String(nowAnn.score),
    );

  const afterEng = await emps.findOneAndUpdate(
    { dept: "eng" },
    { $inc: { score: 25 } },
    {
      returnDocument: "after",
      sort: "-score",
      projection: j('{"name":1,"dept":1,"score":1,"active":1}'),
      arrayFilters: [j('{"elem":{"$gt":0}}')],
      hint: "score_1",
      maxTimeMS: 3000,
    },
  );
  const fauOptsOk = server.store.update((s) => s.lastFauOptsOk);
  if (afterEng !== null)
    console.log(
      "fau-after:",
      "score=" + String(afterEng.score),
      "opts=" + String(fauOptsOk),
    );

  const upsertedEmp = await emps.findOneAndUpdate(
    { name: "gus" },
    { $set: { dept: "qa", score: 999, active: true } },
    { upsert: true, returnDocument: "after" },
  );
  if (upsertedEmp !== null)
    console.log("fau-upsert:", "created=" + String(upsertedEmp.score));

  const missFau = await emps.findOneAndUpdate(
    { name: "nobody" },
    { $set: { score: 1 } },
  );
  console.log("fau-missing:", missFau === null);

  try {
    await emps.findOneAndUpdate(
      { name: "ann" },
      { $set: { score: 1 } },
      { returnDocument: "sideways" },
    );
  } catch (e) {
    console.log("fau-bad-ret:", e instanceof BsonError);
  }

  const replacedGus = await emps.findOneAndReplace(
    { name: "gus" },
    { name: "gus", dept: "qa", score: 777, active: true },
    { returnDocument: "after" },
  );
  if (replacedGus !== null)
    console.log("far-after:", "replaced=" + String(replacedGus.score));

  const upsertRepBefore = await emps.findOneAndReplace(
    { name: "hal" },
    { name: "hal", dept: "qa", score: 42, active: true },
    { upsert: true, returnDocument: "before" },
  );
  const countAfterRep = await emps.countDocuments({});
  console.log(
    "far-upsert-before:",
    "null=" + String(upsertRepBefore === null),
    "count=" + String(countAfterRep),
  );

  const deletedSales = await emps.findOneAndDelete(
    { dept: "sales" },
    { sort: "score" },
  );
  const leftAfterDel = await emps.countDocuments({});
  const missingDel = await emps.findOneAndDelete({ name: "nobody" });
  if (deletedSales !== null)
    console.log(
      "fad:",
      "deleted=" + String(deletedSales.score),
      "left=" + String(leftAfterDel),
      "missing=" + String(missingDel === null),
    );

  // 4. distinct
  const allDepts = await emps.distinct("dept");
  console.log("distinct-all:", allDepts.length);
  const activeDepts = await emps.distinct(
    "dept",
    { active: false },
    { maxTimeMS: 2000, comment: "active-depts" },
  );
  const distOptsOk = server.store.update((s) => s.lastDistinctOptsOk);
  console.log(
    "distinct-filtered:",
    activeDepts.length,
    "opts=" + String(distOptsOk),
  );

  // 5. bulkWrite
  const bulk = db.collection<Employee>("bulk_test");
  const emptyRes = await bulk.bulkWrite([]);
  console.log(
    "bulk-empty:",
    emptyRes.insertedCount,
    emptyRes.matchedCount,
    emptyRes.modifiedCount,
    emptyRes.deletedCount,
    emptyRes.upsertedCount,
  );

  const ops: BulkWriteOperation<Employee>[] = [
    {
      insertOne: { document: { name: "a", dept: "x", score: 1, active: true } },
    },
    {
      insertOne: { document: { name: "b", dept: "x", score: 2, active: true } },
    },
    {
      updateOne: {
        filter: j('{"name":"c"}'),
        update: j('{"$set":{"dept":"y","score":3,"active":true}}'),
        upsert: true,
      },
    },
    {
      updateMany: {
        filter: j('{"dept":"x"}'),
        update: j('{"$inc":{"score":10}}'),
      },
    },
    {
      replaceOne: {
        filter: j('{"name":"c"}'),
        replacement: { name: "c", dept: "y", score: 33, active: false },
      },
    },
    {
      deleteOne: {
        filter: j('{"name":"a"}'),
      },
    },
    {
      deleteMany: {
        filter: j('{"dept":"y"}'),
      },
    },
  ];
  const bulkRes = await bulk.bulkWrite(ops);
  const hasUpsIdx2 = bulkRes.upsertedIds.has(2);
  console.log(
    "bulk-ordered:",
    "ins=" + String(bulkRes.insertedCount),
    "match=" + String(bulkRes.matchedCount),
    "mod=" + String(bulkRes.modifiedCount),
    "del=" + String(bulkRes.deletedCount),
    "ups=" + String(bulkRes.upsertedCount),
    "upsIdx=" + (hasUpsIdx2 ? "2" : "none"),
  );

  // Ordered bulkWrite stops on duplicate key error before subsequent ops.
  const dupId = objectId();
  await bulk.insertOne({
    _id: dupId.clone(),
    name: "dup",
    dept: "z",
    score: 0,
    active: true,
  });
  try {
    await bulk.bulkWrite([
      {
        insertOne: {
          document: {
            _id: dupId.clone(),
            name: "dup2",
            dept: "z",
            score: 0,
            active: true,
          },
        },
      },
      {
        updateOne: {
          filter: j('{"name":"b"}'),
          update: j('{"$set":{"score":999}}'),
        },
      },
    ]);
  } catch (e) {
    if (e instanceof MongoError) {
      const bDoc = await bulk.findOne({ name: "b" });
      const ran = bDoc !== null && bDoc.score === 999;
      console.log("bulk-ordered-err:", e.code, "after=" + String(ran));
    }
  }

  // Unordered bulkWrite continues applying non-failing ops despite duplicate key error.
  try {
    await bulk.bulkWrite(
      [
        {
          insertOne: {
            document: {
              _id: dupId.clone(),
              name: "dup3",
              dept: "z",
              score: 0,
              active: true,
            },
          },
        },
        {
          insertOne: {
            document: {
              name: "after_dup",
              dept: "z",
              score: 77,
              active: true,
            },
          },
        },
        {
          updateOne: {
            filter: j('{"name":"b"}'),
            update: j('{"$set":{"score":888}}'),
          },
        },
      ],
      { ordered: false },
    );
  } catch (e) {
    if (e instanceof MongoError) {
      const bDoc = await bulk.findOne({ name: "b" });
      const afterDup = await bulk.findOne({ name: "after_dup" });
      const applied = bDoc !== null && bDoc.score === 888 && afterDup !== null;
      console.log("bulk-unordered-err:", e.code, "applied=" + String(applied));
    }
  }

  // Invalid empty operation throws BsonError.
  try {
    await bulk.bulkWrite([{}]);
  } catch (e) {
    console.log("bulk-invalid:", e instanceof BsonError);
  }

  // 6. Upserts on updateOne, replaceOne, updateMany
  const upColl = db.collection<Employee>("upserts");
  const u1 = await upColl.updateOne(
    { name: "u1" },
    { $set: { dept: "d", score: 1, active: true } },
    { upsert: true },
  );
  console.log(
    "upsert-one:",
    u1.matchedCount,
    u1.modifiedCount,
    u1.upsertedCount,
    u1.upsertedId !== null,
  );
  const u2 = await upColl.replaceOne(
    { name: "u2" },
    { name: "u2", dept: "d", score: 2, active: true },
    { upsert: true },
  );
  console.log(
    "upsert-replace:",
    u2.matchedCount,
    u2.modifiedCount,
    u2.upsertedCount,
    u2.upsertedId !== null,
  );
  const u3 = await upColl.updateMany(
    { name: "u3" },
    { $set: { dept: "d", score: 3, active: true } },
    { upsert: true },
  );
  console.log(
    "upsert-many:",
    u3.matchedCount,
    u3.modifiedCount,
    u3.upsertedCount,
    u3.upsertedId !== null,
  );

  await client.close();
}
