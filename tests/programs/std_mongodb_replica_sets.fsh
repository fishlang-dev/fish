// expect: discover: type=replicaSetWithPrimary set=rs0 primary=1 secondaries=2 mismatch=ReplicaSetMismatch
// expect: srv: srvQuery=_mongodb._tcp.cluster.example.com txtQuery=cluster.example.com set=rs0 primary=1 secondaries=2 readOk=true
// expect: srv-security: spoofBlocked=true portBlocked=true multiBlocked=true shortBlocked=true tlsDefault=true
// expect: read-pref: primaryNode=1 secondaryNodes=2,3 rpAttached=true secPrefFallbackNode=1 collOverride=2 opOverride=1
// expect: retry-read: val=seed-1 n1Fails=1 n2Reads=1 newPrimary=2
// expect: retry-write: inserted=true sameLsid=true sameTxn=true noAutocommit=true n2Fails=1 n3Writes=1 newPrimary=3
// expect: retry-once-bound: failedAfterTwo=true totalAttempts=2
// expect: tx-failover: committed=true txAttempts=2 txReadOnPrimary=true txPrimaryNode=1 finalVal=99
// Tests std:mongodb replica set support against an in-process 3-node mock replica set:
// multi-host seed discovery, mongodb+srv:// SRV/TXT discovery and parent-domain validation,
// read preferences (primary, secondary, secondaryPreferred fallback, collection/op overrides),
// elections and failover, single-retry retryable reads and retryable writes with identical
// lsid+txnNumber, and multi-document transactions routing to the new primary after failover.
import {
  MongoClient,
  MongoError,
  BsonError,
  serialize,
  deserialize,
  type MongoSrvRecord,
  type SrvResolver,
} from "std:mongodb";

type Item = {
  _id: string;
  val: string;
  n: i64;
};

type WriteLogEntry = {
  nodeId: i64;
  cmd: string;
  lsidHex: string;
  txnNumber: i64;
  hasAutocommit: boolean;
  succeeded: boolean;
};

type ReadLogEntry = {
  nodeId: i64;
  cmd: string;
  readPrefMode: string;
  inTxn: boolean;
  succeeded: boolean;
};

type ClusterState = {
  ports: i64[];
  primaryNode: i64; // 1, 2, or 3 (0 means no primary)
  downNodes: boolean[]; // index 0..2 for nodes 1..3
  electionId: string;
  setVersion: i64;
  docs: Map<string, Json>;
  // Optional: fail next N writes on primary with NotWritablePrimary (for retry-once bound test)
  failNextWrites: i64;
  // Optional: attach TransientTransactionError on NotWritablePrimary for in-txn commands
  // Observations
  readLog: ReadLogEntry[];
  writeLog: WriteLogEntry[];
  commitNodes: i64[];
  // Use logical hostnames in hello.hosts when non-empty (for SRV test)
  logicalHosts: string[];
};

type MockCluster = {
  state: Lock<ClusterState>;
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

function nodeAddr(s: Ref<ClusterState>, nodeId: i64): string {
  const idx = (nodeId - 1) as usize;
  if (s.logicalHosts.length === 3) {
    return s.logicalHosts[idx] + ":" + String(s.ports[idx]);
  }
  return "127.0.0.1:" + String(s.ports[idx]);
}

function readPrefFromCmd(command: Ref<Map<string, Json>>): string {
  const rp = command.get("$readPreference");
  if (rp !== null && rp instanceof Map) {
    return text(rp.get("mode"));
  }
  return "";
}

function lsidFromCmd(command: Ref<Map<string, Json>>): string {
  const lsid = command.get("lsid");
  if (lsid === null) return "";
  return JSON.stringify(lsid);
}

function handleNodeCommand(
  s: Mut<ClusterState>,
  nodeId: i64,
  name: string,
  command: Ref<Map<string, Json>>,
): { drop: boolean; reply: Json } {
  if (s.downNodes[(nodeId - 1) as usize]) {
    return { drop: true, reply: obj() };
  }

  if (name === "hello" || name === "isMaster") {
    const isPrim = s.primaryNode === nodeId;
    let m = obj();
    m.set("isWritablePrimary", isPrim);
    m.set("ismaster", isPrim);
    m.set("secondary", !isPrim);
    m.set("setName", "rs0");
    m.set("setVersion", s.setVersion as f64);
    let elec = obj();
    elec.set("$oid", s.electionId.clone());
    m.set("electionId", elec);
    let hosts: Json[] = [nodeAddr(s, 1), nodeAddr(s, 2), nodeAddr(s, 3)];
    m.set("hosts", hosts);
    if (s.primaryNode >= 1 && s.primaryNode <= 3) {
      m.set("primary", nodeAddr(s, s.primaryNode));
    }
    m.set("me", nodeAddr(s, nodeId));
    m.set("maxWireVersion", 17.0);
    return { drop: false, reply: ok(m) };
  }

  const isPrim = s.primaryNode === nodeId;
  const inTxn = command.get("autocommit") === false && command.has("txnNumber");
  const rpMode = readPrefFromCmd(command);

  if (name === "find") {
    const allowSecondary = rpMode.length > 0 && rpMode !== "primary" && !inTxn;
    if (!isPrim && !allowSecondary) {
      s.readLog.push({
        nodeId: nodeId,
        cmd: "find",
        readPrefMode: rpMode,
        inTxn: inTxn,
        succeeded: false,
      });
      const labels = inTxn ? ["TransientTransactionError"] : [];
      return {
        drop: false,
        reply: failed("not primary", 10107.0, "NotWritablePrimary", labels),
      };
    }
    s.readLog.push({
      nodeId: nodeId,
      cmd: "find",
      readPrefMode: rpMode,
      inTxn: inTxn,
      succeeded: true,
    });
    const filter = command.get("filter");
    let matched: Json[] = [];
    for (const [_k, doc] of s.docs) {
      if (filter !== null && filter instanceof Map && doc instanceof Map) {
        let same = true;
        for (const [fk, fv] of filter) {
          if (JSON.stringify(doc.get(fk)) !== JSON.stringify(fv)) same = false;
        }
        if (same) matched.push(doc.clone());
      } else {
        matched.push(doc.clone());
      }
    }
    let cursor = obj();
    cursor.set("id", 0.0);
    cursor.set("firstBatch", matched);
    let m = obj();
    m.set("cursor", cursor);
    return { drop: false, reply: ok(m) };
  }

  if (name === "count") {
    const allowSecondary = rpMode.length > 0 && rpMode !== "primary" && !inTxn;
    if (!isPrim && !allowSecondary) {
      s.readLog.push({
        nodeId: nodeId,
        cmd: "count",
        readPrefMode: rpMode,
        inTxn: inTxn,
        succeeded: false,
      });
      return {
        drop: false,
        reply: failed("not primary", 10107.0, "NotWritablePrimary"),
      };
    }
    s.readLog.push({
      nodeId: nodeId,
      cmd: "count",
      readPrefMode: rpMode,
      inTxn: inTxn,
      succeeded: true,
    });
    let m = obj();
    m.set("n", s.docs.size as f64);
    return { drop: false, reply: ok(m) };
  }

  if (name === "insert" || name === "update") {
    const lsidHex = lsidFromCmd(command);
    const txnNum = command.has("txnNumber")
      ? (num(command.get("txnNumber")) as i64)
      : 0;
    const hasAuto = command.has("autocommit");
    let rejectWrite = !isPrim;
    if (isPrim && s.failNextWrites > 0) {
      s.failNextWrites -= 1;
      rejectWrite = true;
    }
    if (rejectWrite) {
      s.writeLog.push({
        nodeId: nodeId,
        cmd: name.clone(),
        lsidHex: lsidHex,
        txnNumber: txnNum,
        hasAutocommit: hasAuto,
        succeeded: false,
      });
      const labels = inTxn ? ["TransientTransactionError"] : [];
      return {
        drop: false,
        reply: failed("not primary", 10107.0, "NotWritablePrimary", labels),
      };
    }
    s.writeLog.push({
      nodeId: nodeId,
      cmd: name.clone(),
      lsidHex: lsidHex,
      txnNumber: txnNum,
      hasAutocommit: hasAuto,
      succeeded: true,
    });
    if (name === "insert") {
      let n = 0.0;
      for (const doc of list(command.get("documents"))) {
        if (doc instanceof Map) {
          const id = text(doc.get("_id"));
          s.docs.set(id, doc.clone());
          n += 1.0;
        }
      }
      let m = obj();
      m.set("n", n);
      return { drop: false, reply: ok(m) };
    }
    let matched = 0.0;
    let modified = 0.0;
    for (const u of list(command.get("updates"))) {
      if (!(u instanceof Map)) continue;
      const q = u.get("q");
      const upd = u.get("u");
      if (q !== null && q instanceof Map) {
        const targetId = text(q.get("_id"));
        const existing = s.docs.get(targetId);
        if (existing !== null && existing instanceof Map) {
          matched += 1.0;
          let copy = existing.clone();
          if (upd !== null && upd instanceof Map) {
            const set = upd.get("$set");
            if (set !== null && set instanceof Map) {
              for (const [k, v] of set) copy.set(k, v.clone());
            }
          }
          s.docs.set(targetId, copy);
          modified += 1.0;
        }
      }
    }
    let m = obj();
    m.set("n", matched);
    m.set("nModified", modified);
    return { drop: false, reply: ok(m) };
  }

  if (name === "commitTransaction") {
    if (!isPrim) {
      return {
        drop: false,
        reply: failed("not primary", 10107.0, "NotWritablePrimary", [
          "UnknownTransactionCommitResult",
        ]),
      };
    }
    s.commitNodes.push(nodeId);
    let m = obj();
    return { drop: false, reply: ok(m) };
  }

  if (name === "abortTransaction") {
    let m = obj();
    return { drop: false, reply: ok(m) };
  }

  return {
    drop: false,
    reply: failed("unsupported command " + name, 59.0, "CommandNotFound"),
  };
}

async function serveConn(
  conn: TcpStream,
  cluster: shared<MockCluster>,
  nodeId: i64,
): Promise<void> {
  let buffer: u8[] = [];
  try {
    while (true) {
      const body = await readMsg(conn, buffer);
      if (body === null) return;
      const command = deserialize<Map<string, Json>>(body);
      let name = "";
      for (const [k, _v] of command) {
        name = k;
        break;
      }
      const outcome = cluster.state.update((s) =>
        handleNodeCommand(s, nodeId, name, command),
      );
      if (outcome.drop) return;
      const payload = serialize(outcome.reply);
      let message: u8[] = [];
      le32(message, (payload.length as i64) + 21);
      le32(message, 0);
      le32(message, 0);
      le32(message, 2013);
      le32(message, 0);
      message.push(0);
      for (const b of payload) message.push(b);
      await conn.write(message);
    }
  } catch (_e) {
    return;
  }
}

async function acceptLoop(
  listener: TcpListener,
  cluster: shared<MockCluster>,
  nodeId: i64,
): Promise<void> {
  try {
    while (true) {
      const conn = await listener.accept();
      spawn(serveConn(conn, cluster.clone(), nodeId));
    }
  } catch (_e) {
    return;
  }
}

async function hangUpOnce(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept();
    await conn.read(65536);
  } catch (_e) {
    return;
  }
}

async function startCluster(): Promise<{
  ports: i64[];
  cluster: shared<MockCluster>;
}> throws IoError {
  const l1 = await TcpListener.bind("127.0.0.1", 0);
  const l2 = await TcpListener.bind("127.0.0.1", 0);
  const l3 = await TcpListener.bind("127.0.0.1", 0);
  const p1 = l1.port as i64;
  const p2 = l2.port as i64;
  const p3 = l3.port as i64;

  let seedDoc = obj();
  seedDoc.set("_id", "k1");
  seedDoc.set("val", "seed-1");
  seedDoc.set("n", 10.0);
  let docs = new Map<string, Json>();
  docs.set("k1", seedDoc);

  const init: ClusterState = {
    ports: [p1, p2, p3],
    primaryNode: 1,
    downNodes: [false, false, false],
    electionId: "000000000000000000000001",
    setVersion: 1,
    docs: docs,
    failNextWrites: 0,
    readLog: [],
    writeLog: [],
    commitNodes: [],
    logicalHosts: [],
  };
  const cluster = shared<MockCluster>({ state: new Lock<ClusterState>(init) });
  spawn(acceptLoop(l1, cluster.clone(), 1));
  spawn(acceptLoop(l2, cluster.clone(), 2));
  spawn(acceptLoop(l3, cluster.clone(), 3));
  return { ports: [p1, p2, p3], cluster: cluster };
}

async function main(): Promise<void> throws
  MongoError | BsonError | IoError | AbortError | TypeError {
  const started = await startCluster();
  const p1 = started.ports[0];
  const p2 = started.ports[1];
  const p3 = started.ports[2];
  const cluster = started.cluster;

  const seedUrl =
    "mongodb://127.0.0.1:" +
    String(p1) +
    ",127.0.0.1:" +
    String(p2) +
    ",127.0.0.1:" +
    String(p3) +
    "/app?replicaSet=rs0";

  // 1. Multi-host seed URL discovery + replicaSet mismatch check.
  const client = await MongoClient.connect(seedUrl);
  const topo = client.topologyDescription();
  let primCount: i64 = 0;
  let secCount: i64 = 0;
  for (const [_k, sd] of topo.servers) {
    if (sd.type === "rsPrimary") primCount += 1;
    else if (sd.type === "rsSecondary") secCount += 1;
  }
  let mismatchCode = "";
  try {
    await MongoClient.connect(
      "mongodb://127.0.0.1:" +
        String(p1) +
        ",127.0.0.1:" +
        String(p2) +
        "/app?replicaSet=wrongSet",
    );
  } catch (e) {
    if (e instanceof MongoError) mismatchCode = e.codeName;
  }
  console.log(
    "discover: type=" +
      topo.type +
      " set=" +
      topo.setName +
      " primary=" +
      String(primCount) +
      " secondaries=" +
      String(secCount) +
      " mismatch=" +
      mismatchCode,
  );

  // 2. mongodb+srv:// SRV/TXT discovery + parent-domain validation + default TLS.
  cluster.state.update((s) => {
    s.logicalHosts = [
      "node1.example.com",
      "node2.example.com",
      "node3.example.com",
    ];
  });
  const srvState = shared({
    lock: new Lock<{ srvQuery: string; txtQuery: string }>({
      srvQuery: "",
      txtQuery: "",
    }),
  });
  const srvStateA = srvState.clone();
  const srvStateB = srvState.clone();
  const mockResolver: SrvResolver = {
    resolveSrv: async (
      hostname: string,
    ): Promise<MongoSrvRecord[]> throws IoError => {
      srvStateA.lock.update((s) => {
        s.srvQuery = hostname.clone();
      });
      return [
        { name: "node1.example.com.", port: p1, priority: 0, weight: 0 },
        { name: "node2.example.com", port: p2, priority: 0, weight: 0 },
        { name: "node3.example.com", port: p3, priority: 0, weight: 0 },
      ];
    },
    resolveTxt: async (
      hostname: string,
    ): Promise<string[][]> throws IoError => {
      srvStateB.lock.update((s) => {
        s.txtQuery = hostname.clone();
      });
      return [["replicaSet=rs0&authSource=admin"]];
    },
  };
  let aliases = new Map<string, string>();
  aliases.set("node1.example.com", "127.0.0.1");
  aliases.set("node2.example.com", "127.0.0.1");
  aliases.set("node3.example.com", "127.0.0.1");

  const srvClient = await MongoClient.connect(
    "mongodb+srv://cluster.example.com/app?tls=false",
    {
      srvResolver: mockResolver,
      hostAliases: aliases,
    },
  );
  const srvTopo = srvClient.topologyDescription();
  let srvPrim: i64 = 0;
  let srvSec: i64 = 0;
  for (const [_k, sd] of srvTopo.servers) {
    if (sd.type === "rsPrimary") srvPrim += 1;
    else if (sd.type === "rsSecondary") srvSec += 1;
  }
  const srvItems = srvClient.db().collection<Item>("items");
  const srvDoc = await srvItems.findOne({ _id: "k1" });
  const srvQ = srvState.lock.update((s) => s.srvQuery.clone());
  const txtQ = srvState.lock.update((s) => s.txtQuery.clone());
  console.log(
    "srv: srvQuery=" +
      srvQ +
      " txtQuery=" +
      txtQ +
      " set=" +
      srvTopo.setName +
      " primary=" +
      String(srvPrim) +
      " secondaries=" +
      String(srvSec) +
      " readOk=" +
      String(srvDoc !== null && srvDoc.val === "seed-1"),
  );
  await srvClient.close();

  // Restore IP-based hostnames for remaining tests.
  cluster.state.update((s) => {
    s.logicalHosts = [];
  });

  // 2b. SRV security & validation: spoofed target rejected, port/multi/short rejected, default TLS enabled.
  const spoofResolver: SrvResolver = {
    resolveSrv: async (
      _h: string,
    ): Promise<MongoSrvRecord[]> throws IoError => {
      return [{ name: "evil.attacker.com", port: p1, priority: 0, weight: 0 }];
    },
    resolveTxt: async (_h: string): Promise<string[][]> throws IoError => {
      return [];
    },
  };
  let spoofBlocked = false;
  try {
    await MongoClient.connect(
      "mongodb+srv://cluster.example.com/app?tls=false",
      { srvResolver: spoofResolver },
    );
  } catch (e) {
    if (e instanceof TypeError && e.message.includes("parent domain"))
      spoofBlocked = true;
  }

  let portBlocked = false;
  try {
    await MongoClient.connect("mongodb+srv://cluster.example.com:27017/app");
  } catch (e) {
    if (e instanceof TypeError) portBlocked = true;
  }

  let multiBlocked = false;
  try {
    await MongoClient.connect("mongodb+srv://a.example.com,b.example.com/app");
  } catch (e) {
    if (e instanceof TypeError) multiBlocked = true;
  }

  let shortBlocked = false;
  try {
    await MongoClient.connect("mongodb+srv://example.com/app");
  } catch (e) {
    if (e instanceof TypeError) shortBlocked = true;
  }

  // Default TLS on mongodb+srv:// when tls=false is omitted.
  const tlsListener = await TcpListener.bind("127.0.0.1", 0);
  const tlsPort = tlsListener.port as i64;
  spawn(hangUpOnce(tlsListener));
  const tlsSrvResolver: SrvResolver = {
    resolveSrv: async (
      _h: string,
    ): Promise<MongoSrvRecord[]> throws IoError => {
      return [
        { name: "tls1.example.com", port: tlsPort, priority: 0, weight: 0 },
      ];
    },
    resolveTxt: async (_h: string): Promise<string[][]> throws IoError => {
      return [];
    },
  };
  let tlsAliases = new Map<string, string>();
  tlsAliases.set("tls1.example.com", "127.0.0.1");
  let tlsDefault = false;
  try {
    await MongoClient.connect("mongodb+srv://cluster.example.com/app", {
      srvResolver: tlsSrvResolver,
      hostAliases: tlsAliases,
    });
  } catch (e) {
    if (e instanceof IoError && e.message.includes("TLS")) tlsDefault = true;
  }
  console.log(
    "srv-security: spoofBlocked=" +
      String(spoofBlocked) +
      " portBlocked=" +
      String(portBlocked) +
      " multiBlocked=" +
      String(multiBlocked) +
      " shortBlocked=" +
      String(shortBlocked) +
      " tlsDefault=" +
      String(tlsDefault),
  );

  // 3. Read preferences: primary, secondary, secondaryPreferred fallback, collection & op overrides.
  cluster.state.update((s) => {
    s.readLog = [];
  });
  const items = client.db().collection<Item>("items");
  await items.findOne({ _id: "k1" }); // default primary -> Node 1
  const primReadNode = cluster.state.update((s): i64 =>
    s.readLog.length > 0 ? s.readLog[s.readLog.length - 1].nodeId : 0,
  );

  // Secondary reads (two reads should hit both secondaries via round-robin and attach $readPreference).
  cluster.state.update((s) => {
    s.readLog = [];
  });
  await items.findOne({ _id: "k1" }, { readPreference: "secondary" });
  await items.findOne({ _id: "k1" }, { readPreference: "secondary" });
  const secInfo = cluster.state.update(
    (s): { nodes: string; rpOk: boolean } => {
      let ns: i64[] = [];
      let allRp = true;
      for (const r of s.readLog) {
        ns.push(r.nodeId);
        if (r.readPrefMode !== "secondary") allRp = false;
      }
      ns.sort((a, b) => a - b);
      let parts: string[] = [];
      for (const n of ns) parts.push(String(n));
      return { nodes: parts.join(","), rpOk: allRp && ns.length === 2 };
    },
  );

  // Collection-level override (secondary) and per-operation override (primary).
  const secColl = client
    .db()
    .collection<Item>("items", { readPreference: "secondary" });
  cluster.state.update((s) => {
    s.readLog = [];
  });
  await secColl.findOne({ _id: "k1" });
  const collOverrideNode = cluster.state.update((s): i64 =>
    s.readLog.length > 0 ? s.readLog[0].nodeId : 0,
  );
  cluster.state.update((s) => {
    s.readLog = [];
  });
  await secColl.findOne({ _id: "k1" }, { readPreference: "primary" });
  const opOverrideNode = cluster.state.update((s): i64 =>
    s.readLog.length > 0 ? s.readLog[0].nodeId : 0,
  );

  // secondaryPreferred fallback: take both secondaries down, read should fail over to Node 1 (primary).
  cluster.state.update((s) => {
    s.downNodes = [false, true, true];
    s.readLog = [];
  });
  await items.findOne({ _id: "k1" }, { readPreference: "secondaryPreferred" });
  const fallbackNode = cluster.state.update((s): i64 => {
    for (const r of s.readLog) {
      if (r.succeeded) return r.nodeId;
    }
    return 0;
  });
  // Bring secondaries back up and refresh topology.
  cluster.state.update((s) => {
    s.downNodes = [false, false, false];
  });
  await client.refreshTopology();

  console.log(
    "read-pref: primaryNode=" +
      String(primReadNode) +
      " secondaryNodes=" +
      secInfo.nodes +
      " rpAttached=" +
      String(secInfo.rpOk) +
      " secPrefFallbackNode=" +
      String(fallbackNode) +
      " collOverride=" +
      String(collOverrideNode === 2 || collOverrideNode === 3 ? 2 : 0) +
      " opOverride=" +
      String(opOverrideNode),
  );

  // 4. Election 1 (Node 1 -> Node 2) + Retryable Read (retries ONCE on Node 2).
  cluster.state.update((s) => {
    s.primaryNode = 2;
    s.electionId = "000000000000000000000002";
    s.setVersion = 2;
    s.readLog = [];
  });
  // Client still thinks Node 1 is primary; first attempt hits Node 1 (NotWritablePrimary),
  // driver refreshes topology, discovers Node 2 as primary, and retries ONCE.
  const retriedDoc = await items.findOne({ _id: "k1" });
  const readRetryStats = cluster.state.update(
    (s): { n1Fails: i64; n2Reads: i64 } => {
      let n1f: i64 = 0;
      let n2ok: i64 = 0;
      for (const r of s.readLog) {
        if (r.nodeId === 1 && !r.succeeded) n1f += 1;
        if (r.nodeId === 2 && r.succeeded) n2ok += 1;
      }
      return { n1Fails: n1f, n2Reads: n2ok };
    },
  );
  const topoAfterRead = client.topologyDescription();
  let newPrimAfterRead: i64 = 0;
  for (const [_k, sd] of topoAfterRead.servers) {
    if (sd.type === "rsPrimary") {
      if (sd.port === p1) newPrimAfterRead = 1;
      else if (sd.port === p2) newPrimAfterRead = 2;
      else if (sd.port === p3) newPrimAfterRead = 3;
    }
  }
  console.log(
    "retry-read: val=" +
      (retriedDoc !== null ? retriedDoc.val : "null") +
      " n1Fails=" +
      String(readRetryStats.n1Fails) +
      " n2Reads=" +
      String(readRetryStats.n2Reads) +
      " newPrimary=" +
      String(newPrimAfterRead),
  );

  // 5. Election 2 (Node 2 -> Node 3) + Retryable Write (retries ONCE with SAME lsid + txnNumber).
  cluster.state.update((s) => {
    s.primaryNode = 3;
    s.electionId = "000000000000000000000003";
    s.setVersion = 3;
    s.writeLog = [];
  });
  // Client still thinks Node 2 is primary; insertOne hits Node 2 (NotWritablePrimary),
  // driver refreshes topology, discovers Node 3, retries ONCE with identical lsid + txnNumber.
  await items.insertOne({ _id: "k2", val: "written-after-failover", n: 42 });
  const writeStats = cluster.state.update(
    (
      s,
    ): {
      sameLsid: boolean;
      sameTxn: boolean;
      noAuto: boolean;
      n2Fails: i64;
      n3Writes: i64;
    } => {
      let n2f: i64 = 0;
      let n3ok: i64 = 0;
      for (const w of s.writeLog) {
        if (w.nodeId === 2 && !w.succeeded) n2f += 1;
        if (w.nodeId === 3 && w.succeeded) n3ok += 1;
      }
      const sameLsid =
        s.writeLog.length === 2 &&
        s.writeLog[0].lsidHex.length > 0 &&
        s.writeLog[0].lsidHex === s.writeLog[1].lsidHex;
      const sameTxn =
        s.writeLog.length === 2 &&
        s.writeLog[0].txnNumber > 0 &&
        s.writeLog[0].txnNumber === s.writeLog[1].txnNumber;
      const noAuto =
        s.writeLog.length === 2 &&
        !s.writeLog[0].hasAutocommit &&
        !s.writeLog[1].hasAutocommit;
      return {
        sameLsid: sameLsid,
        sameTxn: sameTxn,
        noAuto: noAuto,
        n2Fails: n2f,
        n3Writes: n3ok,
      };
    },
  );
  const topoAfterWrite = client.topologyDescription();
  let newPrimAfterWrite: i64 = 0;
  for (const [_k, sd] of topoAfterWrite.servers) {
    if (sd.type === "rsPrimary") {
      if (sd.port === p1) newPrimAfterWrite = 1;
      else if (sd.port === p2) newPrimAfterWrite = 2;
      else if (sd.port === p3) newPrimAfterWrite = 3;
    }
  }
  const insertedDoc = await items.findOne({ _id: "k2" });
  console.log(
    "retry-write: inserted=" +
      String(insertedDoc !== null && insertedDoc.n === 42) +
      " sameLsid=" +
      String(writeStats.sameLsid) +
      " sameTxn=" +
      String(writeStats.sameTxn) +
      " noAutocommit=" +
      String(writeStats.noAuto) +
      " n2Fails=" +
      String(writeStats.n2Fails) +
      " n3Writes=" +
      String(writeStats.n3Writes) +
      " newPrimary=" +
      String(newPrimAfterWrite),
  );

  // 6. Retry-once bound: if primary rejects twice with NotWritablePrimary, retry stops after 1 retry (2 total).
  cluster.state.update((s) => {
    s.failNextWrites = 2;
    s.writeLog = [];
  });
  let failedAfterTwo = false;
  try {
    await items.insertOne({ _id: "k3", val: "should-fail", n: 0 });
  } catch (e) {
    if (e instanceof MongoError && e.code === 10107) failedAfterTwo = true;
  }
  const boundAttempts = cluster.state.update(
    (s): i64 => s.writeLog.length as i64,
  );
  console.log(
    "retry-once-bound: failedAfterTwo=" +
      String(failedAfterTwo) +
      " totalAttempts=" +
      String(boundAttempts),
  );

  // 7. Multi-document transaction (withTransaction) routing to the new primary after failover,
  // even when using a client/collection whose readPreference is "secondary".
  const secClient = await MongoClient.connect(
    seedUrl + "&readPreference=secondary",
  );
  const txColl = secClient.db().collection<Item>("items");
  // Trigger failover: Node 3 -> Node 1 (electionId 5, setVersion 5).
  cluster.state.update((s) => {
    s.primaryNode = 1;
    s.electionId = "000000000000000000000005";
    s.setVersion = 5;
    s.readLog = [];
    s.writeLog = [];
    s.commitNodes = [];
  });

  const txCounter = shared({ n: new Atomic(0) });
  const txCounterIn = txCounter.clone();
  await secClient.withTransaction(async (session) => {
    txCounterIn.n.add(1);
    const found = await txColl.findOne(
      { _id: "k2" },
      { session: session.clone() },
    );
    if (found === null) throw new MongoError("missing k2", 0, "Missing");
    await txColl.updateOne(
      { _id: "k2" },
      { $set: { n: 99 } },
      { session: session },
    );
  });
  const txAttempts = txCounter.n.load();

  const txStats = cluster.state.update(
    (s): { readOnPrim: boolean; commitNode: i64; committed: boolean } => {
      let okReadNode: i64 = 0;
      for (const r of s.readLog) {
        if (r.inTxn && r.succeeded) okReadNode = r.nodeId;
      }
      const commitNode =
        s.commitNodes.length > 0 ? s.commitNodes[s.commitNodes.length - 1] : 0;
      return {
        readOnPrim: okReadNode === 1,
        commitNode: commitNode,
        committed: s.commitNodes.length === 1,
      };
    },
  );
  const finalDoc = await items.findOne({ _id: "k2" });
  console.log(
    "tx-failover: committed=" +
      String(txStats.committed) +
      " txAttempts=" +
      String(txAttempts) +
      " txReadOnPrimary=" +
      String(txStats.readOnPrim) +
      " txPrimaryNode=" +
      String(txStats.commitNode) +
      " finalVal=" +
      String(finalDoc !== null ? finalDoc.n : 0),
  );

  await secClient.close();
  await client.close();
}
