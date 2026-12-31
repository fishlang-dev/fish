// expect: tx-manual: committed=true balA=70 balB=130 startFlags=1,0,0 lsidSub4=true adminCommit=true
// expect: tx-helper: returned=ok count=3 txnNum=1
// expect: tx-abort: caught=insufficient funds balA=70 aborts=1
// expect: tx-end-abort: ended=true aborts=2
// expect: tx-transient-retry: attempts=2 txnNums=1,2 balA=60 balB=140
// expect: tx-unknown-commit-retry: attempts=1 commitCalls=2 committed=true
// expect: err-labels: transient=true unknown=false count=1
// expect: cs-events: insert:o1:10,update:o1:25,insert:o2:50,delete:o2:0,insert:o3:99
// expect: cs-resume: drops=1 resumableErrs=1 resumedAfter=tok-2,tok-4 lastToken=tok-5
// expect: cs-close: closed=true killed=3 nextNull=true
// Tests MongoDB client sessions, multi-document transactions (commit, abort, endSession abort,
// TransientTransactionError retry, UnknownTransactionCommitResult retry), MongoError errorLabels,
// and collection.watch() typed change streams with automatic resume after TCP drops and resumable errors.
import {
  MongoClient,
  MongoError,
  BsonError,
  ClientSession,
  ChangeStream,
  serialize,
  deserialize,
  type BsonValue,
  type ChangeStreamEvent,
} from "std:mongodb";

type Account = {
  _id: string;
  balance: i64;
};

type Order = {
  _id: string;
  amount: i64;
  status: string;
};

type TxnRecord = {
  lsidHex: string;
  txnNumber: i64;
  staged: Map<string, Json[]>;
};

type MockReplicaState = {
  collections: Map<string, Json[]>;
  activeTxns: Map<string, TxnRecord>;
  // Wire protocol observations for assertions
  startFlags: i64[];
  lsidSubtype4Ok: boolean;
  adminCommits: i64;
  adminAborts: i64;
  // Fault injection for retry tests
  failTransientOnce: boolean;
  failUnknownCommitOnce: boolean;
  commitCallsForRetryTest: i64;
  // Change stream oplog + fault injection
  oplog: Json[];
  csCursors: Map<i64, i64>;
  nextCursor: i64;
  dropNextGetMore: boolean;
  failResumableNextGetMore: boolean;
  droppedCount: i64;
  resumableErrCount: i64;
  resumedTokens: string[];
  killedCursors: i64;
};

type MockReplicaServer = {
  state: Lock<MockReplicaState>;
};

function obj(): Map<string, Json> {
  return new Map<string, Json>();
}

function ok(m: Mut<Map<string, Json>>): Json {
  m.set("ok", 1.0);
  return m.clone();
}

function failed(
  message: string,
  code: f64,
  codeName: string,
  labels: string[] = [],
): Json {
  let m = obj();
  m.set("ok", 0.0);
  m.set("errmsg", message);
  m.set("code", code);
  m.set("codeName", codeName);
  if (labels.length > 0) {
    let arr: Json[] = [];
    for (const l of labels) arr.push(l);
    m.set("errorLabels", arr);
  }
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

// Checks raw BSON bytes for an lsid.id field encoded as BSON Binary subtype 4 (UUID) of length 16.
function hasLsidUuidSubtype4(doc: Ref<u8[]>): boolean {
  const n = doc.length as i64;
  // Pattern inside lsid subdoc: 0x05 "id" 0x00 <len=16 le32> <subtype=4>
  for (let i: i64 = 0; i + 9 < n; i++) {
    if (
      doc[i as usize] === 5 &&
      doc[(i + 1) as usize] === 105 &&
      doc[(i + 2) as usize] === 100 &&
      doc[(i + 3) as usize] === 0 &&
      doc[(i + 4) as usize] === 16 &&
      doc[(i + 5) as usize] === 0 &&
      doc[(i + 6) as usize] === 0 &&
      doc[(i + 7) as usize] === 0 &&
      doc[(i + 8) as usize] === 4
    ) {
      return true;
    }
  }
  return false;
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
    if (JSON.stringify(have) !== JSON.stringify(want)) return false;
  }
  return true;
}

function applyUpdate(doc: Ref<Json>, update: Ref<Json | null>): Json {
  if (!(doc instanceof Map) || update === null || !(update instanceof Map))
    return doc.clone();
  let out = doc.clone();
  const set = update.get("$set");
  if (set !== null && set instanceof Map)
    for (const [k, v] of set) out.set(k, v.clone());
  const inc = update.get("$inc");
  if (inc !== null && inc instanceof Map)
    for (const [k, v] of inc) out.set(k, num(out.get(k)) + num(v));
  return out;
}

function lsidKey(command: Ref<Map<string, Json>>): string {
  const lsid = command.get("lsid");
  if (lsid === null) return "";
  return JSON.stringify(lsid);
}

function cloneCollections(src: Ref<Map<string, Json[]>>): Map<string, Json[]> {
  let out = new Map<string, Json[]>();
  for (const [k, v] of src) out.set(k, v.clone());
  return out;
}

function makeChangeEvent(
  tokenId: string,
  opType: string,
  docId: string,
  amount: f64,
  status: string,
  hasFullDoc: boolean,
  updatedAmount: f64,
): Json {
  let ev = obj();
  let tok = obj();
  tok.set("_data", tokenId);
  ev.set("_id", tok);
  ev.set("operationType", opType);
  let ns = obj();
  ns.set("db", "app");
  ns.set("coll", "orders");
  ev.set("ns", ns);
  let dk = obj();
  dk.set("_id", docId);
  ev.set("documentKey", dk);
  if (hasFullDoc) {
    let full = obj();
    full.set("_id", docId);
    full.set("amount", amount);
    full.set("status", status);
    ev.set("fullDocument", full);
  }
  if (opType === "update") {
    let ud = obj();
    let uf = obj();
    uf.set("amount", updatedAmount);
    ud.set("updatedFields", uf);
    let rf: Json[] = [];
    ud.set("removedFields", rf);
    ev.set("updateDescription", ud);
  }
  return ev;
}

function handleCommand(
  s: Mut<MockReplicaState>,
  name: string,
  command: Ref<Map<string, Json>>,
  rawBody: Ref<u8[]>,
): { drop: boolean; reply: Json } {
  if (name === "hello") {
    let m = obj();
    m.set("isWritablePrimary", true);
    m.set("setName", "rs0");
    m.set("maxWireVersion", 17.0);
    return { drop: false, reply: ok(m) };
  }

  const dbName = text(command.get("$db"));
  const lsid = lsidKey(command);
  const inTxn = command.get("autocommit") === false && command.has("txnNumber");
  const txnNumber = num(command.get("txnNumber")) as i64;
  const txnKey = lsid + "#" + String(txnNumber);

  if (lsid.length > 0 && !hasLsidUuidSubtype4(rawBody)) {
    s.lsidSubtype4Ok = false;
  }

  if (name === "commitTransaction") {
    if (dbName === "admin") s.adminCommits += 1;
    if (s.failUnknownCommitOnce) {
      s.failUnknownCommitOnce = false;
      s.commitCallsForRetryTest += 1;
      return {
        drop: false,
        reply: failed(
          "replica set failover during commit",
          91.0,
          "ShutdownInProgress",
          ["UnknownTransactionCommitResult"],
        ),
      };
    }
    if (s.commitCallsForRetryTest > 0) {
      s.commitCallsForRetryTest += 1;
    }
    const rec = s.activeTxns.get(txnKey);
    if (rec !== null) {
      s.collections = rec.staged.clone();
      s.activeTxns.delete(txnKey);
    }
    let m = obj();
    return { drop: false, reply: ok(m) };
  }

  if (name === "abortTransaction") {
    if (dbName === "admin") s.adminAborts += 1;
    s.activeTxns.delete(txnKey);
    let m = obj();
    return { drop: false, reply: ok(m) };
  }

  if (name === "killCursors") {
    const ids = list(command.get("cursors"));
    for (const rawId of ids) {
      const cid = num(rawId) as i64;
      s.csCursors.delete(cid);
      s.killedCursors += 1;
    }
    let m = obj();
    return { drop: false, reply: ok(m) };
  }

  // Handle change stream aggregate
  if (name === "aggregate") {
    const pipeline = list(command.get("pipeline"));
    if (pipeline.length > 0) {
      const first = pipeline[0].clone();
      if (first instanceof Map && first.has("$changeStream")) {
        const csSpec = first.get("$changeStream");
        let startIdx: i64 = 0;
        if (
          csSpec !== null &&
          csSpec instanceof Map &&
          csSpec.has("resumeAfter")
        ) {
          const ra = csSpec.get("resumeAfter");
          if (ra !== null && ra instanceof Map) {
            const tokStr = text(ra.get("_data"));
            s.resumedTokens.push(tokStr.clone());
            for (let i: usize = 0; i < s.oplog.length; i++) {
              const ev = s.oplog[i].clone();
              if (ev instanceof Map) {
                const evId = ev.get("_id");
                if (
                  evId !== null &&
                  evId instanceof Map &&
                  text(evId.get("_data")) === tokStr
                ) {
                  startIdx = (i as i64) + 1;
                  break;
                }
              }
            }
          }
        }
        const cursorOpt = command.get("cursor");
        let batchSize: i64 = 2;
        if (
          cursorOpt !== null &&
          cursorOpt instanceof Map &&
          cursorOpt.has("batchSize")
        ) {
          batchSize = num(cursorOpt.get("batchSize")) as i64;
        }
        let batch: Json[] = [];
        let nextIdx = startIdx;
        while (
          nextIdx < (s.oplog.length as i64) &&
          (batch.length as i64) < batchSize
        ) {
          batch.push(s.oplog[nextIdx as usize].clone());
          nextIdx += 1;
        }
        const cid = s.nextCursor;
        s.nextCursor += 1;
        s.csCursors.set(cid, nextIdx);
        let cursor = obj();
        cursor.set("id", cid as f64);
        cursor.set("ns", "app.orders");
        cursor.set("firstBatch", batch);
        let m = obj();
        m.set("cursor", cursor);
        return { drop: false, reply: ok(m) };
      }
    }
  }

  if (name === "getMore") {
    const cid = num(command.get("getMore")) as i64;
    if (s.dropNextGetMore) {
      s.dropNextGetMore = false;
      s.droppedCount += 1;
      return { drop: true, reply: null };
    }
    if (s.failResumableNextGetMore) {
      s.failResumableNextGetMore = false;
      s.resumableErrCount += 1;
      return {
        drop: false,
        reply: failed(
          "not primary during change stream getMore",
          10107.0,
          "NotWritablePrimary",
          ["ResumableChangeStreamError"],
        ),
      };
    }
    const idxVal = s.csCursors.get(cid);
    let nextIdx: i64 = idxVal !== null ? idxVal : (s.oplog.length as i64);
    const batchSize = command.has("batchSize")
      ? (num(command.get("batchSize")) as i64)
      : 2;
    let batch: Json[] = [];
    while (
      nextIdx < (s.oplog.length as i64) &&
      (batch.length as i64) < batchSize
    ) {
      batch.push(s.oplog[nextIdx as usize].clone());
      nextIdx += 1;
    }
    s.csCursors.set(cid, nextIdx);
    let cursor = obj();
    cursor.set("id", cid as f64);
    cursor.set("ns", "app.orders");
    cursor.set("nextBatch", batch);
    let m = obj();
    m.set("cursor", cursor);
    return { drop: false, reply: ok(m) };
  }

  // Record startTransaction flags for transaction commands and inject transient fault if armed.
  if (inTxn) {
    if (command.get("startTransaction") === true) {
      s.startFlags.push(1);
      if (!s.activeTxns.has(txnKey)) {
        s.activeTxns.set(txnKey, {
          lsidHex: lsid.clone(),
          txnNumber: txnNumber,
          staged: cloneCollections(s.collections),
        });
      }
    } else {
      s.startFlags.push(0);
    }

    if (s.failTransientOnce) {
      s.failTransientOnce = false;
      return {
        drop: false,
        reply: failed(
          "WriteConflict during transaction",
          112.0,
          "WriteConflict",
          ["TransientTransactionError"],
        ),
      };
    }
  }

  const coll = text(command.get(name));
  // Choose working collection map: staged if inside active transaction, otherwise committed.
  let working: Map<string, Json[]> = inTxn
    ? (() => {
        const rec = s.activeTxns.get(txnKey);
        return rec !== null
          ? rec.staged.clone()
          : cloneCollections(s.collections);
      })()
    : s.collections.clone();

  let docs: Json[] = [];
  const held = working.get(coll);
  if (held !== null) docs = held.clone();

  if (name === "insert") {
    let n = 0.0;
    for (const d of list(command.get("documents"))) {
      docs.push(d.clone());
      n += 1.0;
    }
    working.set(coll, docs);
    if (inTxn) {
      s.activeTxns.set(txnKey, {
        lsidHex: lsid,
        txnNumber: txnNumber,
        staged: working,
      });
    } else {
      s.collections = working;
    }
    let m = obj();
    m.set("n", n);
    return { drop: false, reply: ok(m) };
  }

  if (name === "update") {
    let n = 0.0;
    let modified = 0.0;
    for (const u of list(command.get("updates"))) {
      if (!(u instanceof Map)) continue;
      const q = u.get("q");
      const change = u.get("u");
      const multi = u.get("multi") === true;
      for (let i: usize = 0; i < docs.length; i++) {
        if (!matches(docs[i], q)) continue;
        n += 1.0;
        const next = applyUpdate(docs[i], change);
        if (JSON.stringify(next) !== JSON.stringify(docs[i])) modified += 1.0;
        docs[i] = next;
        if (!multi) break;
      }
    }
    working.set(coll, docs);
    if (inTxn) {
      s.activeTxns.set(txnKey, {
        lsidHex: lsid,
        txnNumber: txnNumber,
        staged: working,
      });
    } else {
      s.collections = working;
    }
    let m = obj();
    m.set("n", n);
    m.set("nModified", modified);
    return { drop: false, reply: ok(m) };
  }

  if (name === "find") {
    const filter = command.get("filter");
    let found: Json[] = [];
    for (const d of docs) if (matches(d, filter)) found.push(d.clone());
    const limit = num(command.get("limit")) as i64;
    if (limit > 0 && (found.length as i64) > limit) found.splice(limit);
    let cursor = obj();
    cursor.set("id", 0.0);
    cursor.set("ns", coll);
    cursor.set("firstBatch", found);
    let m = obj();
    m.set("cursor", cursor);
    return { drop: false, reply: ok(m) };
  }

  if (name === "count") {
    const query = command.get("query");
    let n = 0.0;
    for (const d of docs) if (matches(d, query)) n += 1.0;
    let m = obj();
    m.set("n", n);
    return { drop: false, reply: ok(m) };
  }

  return {
    drop: false,
    reply: failed("no such command: '" + name + "'", 59.0, "CommandNotFound"),
  };
}

async function serveConn(
  conn: TcpStream,
  server: shared<MockReplicaServer>,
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
      const outcome = server.state.update((s) =>
        handleCommand(s, name, command, body),
      );
      if (outcome.drop) {
        // Simulate abrupt TCP disconnect mid-stream without sending a reply.
        return;
      }
      const doc = serialize(outcome.reply);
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
  } catch (_e) {
    return;
  }
}

async function startMockReplica(): Promise<
  [i64, shared<MockReplicaServer>]
> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const oplog: Json[] = [
    makeChangeEvent("tok-1", "insert", "o1", 10.0, "new", true, 0.0),
    makeChangeEvent("tok-2", "update", "o1", 25.0, "paid", true, 25.0),
    makeChangeEvent("tok-3", "insert", "o2", 50.0, "new", true, 0.0),
    makeChangeEvent("tok-4", "delete", "o2", 0.0, "", false, 0.0),
    makeChangeEvent("tok-5", "insert", "o3", 99.0, "new", true, 0.0),
  ];
  const init: MockReplicaState = {
    collections: new Map(),
    activeTxns: new Map(),
    startFlags: [],
    lsidSubtype4Ok: true,
    adminCommits: 0,
    adminAborts: 0,
    failTransientOnce: false,
    failUnknownCommitOnce: false,
    commitCallsForRetryTest: 0,
    oplog: oplog,
    csCursors: new Map(),
    nextCursor: 100,
    dropNextGetMore: false,
    failResumableNextGetMore: false,
    droppedCount: 0,
    resumableErrCount: 0,
    resumedTokens: [],
    killedCursors: 0,
  };
  const server = shared<MockReplicaServer>({ state: new Lock(init) });
  const srv = server.clone();
  spawn(async () => {
    while (true) {
      try {
        const conn = await listener.accept();
        spawn(serveConn(conn, srv.clone()));
      } catch (_e) {
        return;
      }
    }
  });
  return [port, server];
}

async function main(): Promise<void> throws
  MongoError | BsonError | IoError | AbortError | TypeError | Error {
  const [port, server] = await startMockReplica();
  const client = await MongoClient.connect(
    "mongodb://127.0.0.1:" + String(port) + "/app",
  );
  const db = client.db();
  const accounts = db.collection<Account>("accounts");
  await accounts.insertMany([
    { _id: "A", balance: 100 },
    { _id: "B", balance: 100 },
  ]);

  // 1. Successful multi-write transaction via manual ClientSession
  const s1: ClientSession = client.startSession();
  s1.startTransaction({ readConcern: { level: "snapshot" } });
  await accounts.updateOne(
    { _id: "A" },
    { $inc: { balance: -30 } },
    { session: s1.clone() },
  );
  await accounts.updateOne(
    { _id: "B" },
    { $inc: { balance: 30 } },
    { session: s1.clone() },
  );
  // Read inside same transaction sees uncommitted writes
  const midA = await accounts.findOne({ _id: "A" }, { session: s1.clone() });
  await s1.commitTransaction();
  const committedState = s1.transactionState === "committed";
  await s1.endSession();
  const balA1 = (await accounts.findOne({ _id: "A" }))?.balance ?? -1;
  const balB1 = (await accounts.findOne({ _id: "B" }))?.balance ?? -1;
  const meta1 = server.state.update((st) => {
    let flags: string[] = [];
    for (const f of st.startFlags) flags.push(String(f));
    return [
      flags.join(","),
      String(st.lsidSubtype4Ok),
      String(st.adminCommits > 0),
    ];
  });
  console.log(
    "tx-manual:",
    "committed=" +
      String(committedState && midA !== null && midA.balance === 70),
    "balA=" + String(balA1),
    "balB=" + String(balB1),
    "startFlags=" + meta1[0],
    "lsidSub4=" + meta1[1],
    "adminCommit=" + meta1[2],
  );

  // 2. client.withTransaction convenience helper
  const obsTxn = shared({ n: new Atomic<i64>(0) });
  const obsTxnIn = obsTxn.clone();
  const acc2 = accounts.clone();
  const retVal = await client.withTransaction(async (session) => {
    obsTxnIn.n.store(session.txnNumber);
    await acc2.insertOne({ _id: "C", balance: 50 }, { session: session });
    return "ok";
  });
  const totalCount = await accounts.countDocuments({});
  console.log(
    "tx-helper:",
    "returned=" + retVal,
    "count=" + String(totalCount),
    "txnNum=" + String(obsTxn.n.load()),
  );

  // 3. Aborted transaction on thrown error inside withTransaction
  let caughtMsg = "";
  const acc3 = accounts.clone();
  try {
    await client.withTransaction(async (session) => {
      await acc3.updateOne(
        { _id: "A" },
        { $inc: { balance: -999 } },
        { session: session },
      );
      throw new Error("insufficient funds");
    });
  } catch (e) {
    caughtMsg = e.message;
  }
  const balA2 = (await accounts.findOne({ _id: "A" }))?.balance ?? -1;
  const aborts1 = server.state.update((st) => st.adminAborts);
  console.log(
    "tx-abort:",
    "caught=" + caughtMsg,
    "balA=" + String(balA2),
    "aborts=" + String(aborts1),
  );

  // 4. endSession() automatically aborts an active transaction
  const sEnd = client.startSession();
  sEnd.startTransaction();
  await accounts.updateOne(
    { _id: "A" },
    { $inc: { balance: -5 } },
    { session: sEnd.clone() },
  );
  await sEnd.endSession();
  const aborts2 = server.state.update((st) => st.adminAborts);
  console.log(
    "tx-end-abort:",
    "ended=" + String(sEnd.hasEnded),
    "aborts=" + String(aborts2),
  );

  // 5. TransientTransactionError retry in withTransaction
  server.state.update((st) => {
    st.failTransientOnce = true;
  });
  const retryTracker = shared({
    lock: new Lock<{ attempts: i64; txnNums: string[] }>({
      attempts: 0,
      txnNums: [],
    }),
  });
  const retryTrackerIn = retryTracker.clone();
  const acc5 = accounts.clone();
  await client.withTransaction(async (session) => {
    const tn = String(session.txnNumber);
    retryTrackerIn.lock.update((r) => {
      r.attempts += 1;
      r.txnNums.push(tn);
    });
    await acc5.updateOne(
      { _id: "A" },
      { $inc: { balance: -10 } },
      { session: session.clone() },
    );
    await acc5.updateOne(
      { _id: "B" },
      { $inc: { balance: 10 } },
      { session: session },
    );
  });
  const balA3 = (await accounts.findOne({ _id: "A" }))?.balance ?? -1;
  const balB3 = (await accounts.findOne({ _id: "B" }))?.balance ?? -1;
  const retryRes = retryTracker.lock.update((r) => [
    String(r.attempts),
    r.txnNums.join(","),
  ]);
  console.log(
    "tx-transient-retry:",
    "attempts=" + retryRes[0],
    "txnNums=" + retryRes[1],
    "balA=" + String(balA3),
    "balB=" + String(balB3),
  );

  // 6. UnknownTransactionCommitResult retry on commitTransaction
  server.state.update((st) => {
    st.failUnknownCommitOnce = true;
    st.commitCallsForRetryTest = 0;
  });
  const commitRetryCount = shared({ n: new Atomic<i64>(0) });
  const commitRetryCountIn = commitRetryCount.clone();
  const acc6 = accounts.clone();
  const sCommit = client.startSession();
  await sCommit.withTransaction(async (session) => {
    commitRetryCountIn.n.add(1);
    await acc6.updateOne(
      { _id: "C" },
      { $inc: { balance: 5 } },
      { session: session },
    );
  });
  const commitCalls = server.state.update((st) => st.commitCallsForRetryTest);
  console.log(
    "tx-unknown-commit-retry:",
    "attempts=" + String(commitRetryCount.n.load()),
    "commitCalls=" + String(commitCalls),
    "committed=" + String(sCommit.transactionState === "committed"),
  );
  await sCommit.endSession();

  // 7. MongoError.errorLabels and hasErrorLabel() direct check
  server.state.update((st) => {
    st.failTransientOnce = true;
  });
  const sLabel = client.startSession();
  sLabel.startTransaction();
  try {
    await accounts.updateOne(
      { _id: "A" },
      { $inc: { balance: 1 } },
      { session: sLabel.clone() },
    );
  } catch (e) {
    if (e instanceof MongoError) {
      console.log(
        "err-labels:",
        "transient=" + String(e.hasErrorLabel("TransientTransactionError")),
        "unknown=" + String(e.hasErrorLabel("UnknownTransactionCommitResult")),
        "count=" + String(e.errorLabels.length),
      );
    }
  }
  await sLabel.endSession();

  // 8. Change streams: typed events + automatic resume after TCP drop & resumable MongoError
  const orders = db.collection<Order>("orders");
  const stream: ChangeStream<Order> = orders.watch([], {
    fullDocument: "updateLookup",
    batchSize: 2,
  });

  // Arm a TCP connection drop on the first getMore (after events 1 & 2 from firstBatch).
  server.state.update((st) => {
    st.dropNextGetMore = true;
  });

  let seen: string[] = [];
  for await (const ev of stream) {
    const idField =
      ev.documentKey !== undefined ? text(ev.documentKey.get("_id")) : "";
    const amt =
      ev.fullDocument !== undefined && ev.fullDocument !== null
        ? ev.fullDocument.amount
        : 0;
    seen.push(ev.operationType + ":" + idField + ":" + String(amt));

    // After event 4 (second batch after TCP drop), arm a ResumableChangeStreamError on next getMore.
    if (seen.length === 4) {
      server.state.update((st) => {
        st.failResumableNextGetMore = true;
      });
    }
    if (seen.length === 5) break;
  }

  console.log("cs-events:", seen.join(","));

  const tok = stream.resumeToken;
  let lastTokStr = "";
  if (tok !== null && tok instanceof Map) {
    lastTokStr = text(tok.get("_data"));
  }
  const csMeta = server.state.update((st) => [
    String(st.droppedCount),
    String(st.resumableErrCount),
    st.resumedTokens.join(","),
  ]);
  console.log(
    "cs-resume:",
    "drops=" + csMeta[0],
    "resumableErrs=" + csMeta[1],
    "resumedAfter=" + csMeta[2],
    "lastToken=" + lastTokStr,
  );

  await stream.close();
  const afterClose = await stream.next();
  const killed = server.state.update((st) => st.killedCursors);
  console.log(
    "cs-close:",
    "closed=" + String(stream.closed),
    "killed=" + String(killed),
    "nextNull=" + String(afterClose === null),
  );

  await client.close();
}

main();
