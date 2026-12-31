// expect: hashSlot: v123456789=12739 tag_eq=true empty_ignored=true nested_eq=true multi_eq=true
// expect: cluster_routing: s0=val0 s1=val1 s2=val2 hits=1,1,1 hget=hv lpush=2 sadd=2 zadd=1
// expect: cluster_moved: got=moved-ok owner_updated=true direct_after=true
// expect: cluster_ask: got=ask-ok asking_same_conn=true owner_unchanged=true pipe_ask=OK,1,pask-ok pipe_asking_each=true
// expect: cluster_moved_multi: res=OK,mm-ok owner_updated=true
// expect: cluster_crossslot: mget=CROSSSLOT del=CROSSSLOT mset=CROSSSLOT eval=CROSSSLOT pipe=CROSSSLOT multi=CROSSSLOT zero_sent=true
// expect: cluster_sameslot: mget=10,20 pipe=OK,1,x multi=OK,1 del=2
// expect: sentinel: initial=A writeA=ok failover_readonly=B writeB=ok failover_multi=A multiA=OK,fromA-multi failover_io=B writeB2=ok
// Redis Cluster (hashSlot, CLUSTER SLOTS, MOVED, ASK, CROSSSLOT) and Sentinel failover tests.
import {
  connectCluster,
  connectSentinel,
  hashSlot,
  RedisError,
  type RedisReply,
} from "std:redis";

function respBulk(s: string): string {
  return (
    "$" +
    String(new TextEncoder().encode(s).length as i64) +
    "\r\n" +
    s +
    "\r\n"
  );
}

function respInt(n: i64): string {
  return ":" + String(n) + "\r\n";
}

function respLineAt(b: Ref<u8[]>, at: i64): { text: string; next: i64 } | null {
  for (let i = at; i + 1 < (b.length as i64); i++) {
    if (b[i as usize] === 13 && b[(i + 1) as usize] === 10)
      return { text: new TextDecoder().decode(b.slice(at, i)), next: i + 2 };
  }
  return null;
}

function respParseCmd(buffer: Mut<u8[]>): string[] | null {
  let at: i64 = 0;
  const head = respLineAt(buffer, at);
  if (head === null) return null;
  const n = parseInt(head.text.slice(1)) ?? 0;
  at = head.next;
  let words: string[] = [];
  for (let i = 0; i < n; i++) {
    const size = respLineAt(buffer, at);
    if (size === null) return null;
    const len = parseInt(size.text.slice(1)) ?? 0;
    if ((buffer.length as i64) < size.next + len + 2) return null;
    words.push(
      new TextDecoder().decode(buffer.slice(size.next, size.next + len)),
    );
    at = size.next + len + 2;
  }
  buffer.splice(0, at);
  return words;
}

async function readCmd(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
): Promise<string[] | null> throws IoError | AbortError {
  while (true) {
    const words = respParseCmd(buf);
    if (words !== null) return words;
    const chunk = await conn.read(65536);
    if (chunk.length === 0) return null;
    for (const b of chunk) buf.push(b);
  }
}

// ============================================================================
// Mock Cluster Node
// ============================================================================

type ClusterNodeState = {
  port: i64;
  slotRanges: { start: i64; end: i64; port: i64 }[];
  strings: Map<string, string>;
  hashes: Map<string, Map<string, string>>;
  lists: Map<string, string[]>;
  sets: Map<string, Set<string>>;
  zsets: Map<string, Map<string, string>>;
  movedOverrides: Map<i64, i64>;
  askOverrides: Map<i64, i64>;
  requireAskingForSlot: Set<i64>;
  commandCount: i64;
  askingVerifiedCount: i64;
};

type ClusterNodeShared = {
  lock: Lock<ClusterNodeState>;
};

function encodeClusterSlots(
  ranges: Ref<{ start: i64; end: i64; port: i64 }[]>,
): string {
  let out = "*" + String(ranges.length as i64) + "\r\n";
  for (const r of ranges) {
    out += "*3\r\n";
    out += respInt(r.start);
    out += respInt(r.end);
    out += "*2\r\n" + respBulk("127.0.0.1") + respInt(r.port);
  }
  return out;
}

function execClusterNodeCmd(
  s: Mut<ClusterNodeState>,
  words: Ref<string[]>,
  hadAsking: boolean,
): string {
  const cmd = words[0].toUpperCase();
  if (cmd === "PING") return "+PONG\r\n";
  if (
    cmd === "CLUSTER" &&
    words.length >= 2 &&
    words[1].toUpperCase() === "SLOTS"
  ) {
    return encodeClusterSlots(s.slotRanges);
  }
  s.commandCount += 1;
  // Determine slot for key-bearing commands to check MOVED / ASK overrides.
  let keySlot: i64 = -1;
  if (
    (cmd === "GET" ||
      cmd === "SET" ||
      cmd === "INCR" ||
      cmd === "DEL" ||
      cmd === "MGET" ||
      cmd === "MSET" ||
      cmd === "HSET" ||
      cmd === "HGET" ||
      cmd === "LPUSH" ||
      cmd === "SADD" ||
      cmd === "ZADD") &&
    words.length >= 2
  ) {
    keySlot = hashSlot(words[1].clone());
  }
  if (keySlot >= 0) {
    const movedPort = s.movedOverrides.get(keySlot);
    if (movedPort !== null) {
      return (
        "-MOVED " + String(keySlot) + " 127.0.0.1:" + String(movedPort) + "\r\n"
      );
    }
    const askPort = s.askOverrides.get(keySlot);
    if (askPort !== null) {
      return (
        "-ASK " + String(keySlot) + " 127.0.0.1:" + String(askPort) + "\r\n"
      );
    }
    if (s.requireAskingForSlot.has(keySlot)) {
      if (!hadAsking) {
        return (
          "-MOVED " + String(keySlot) + " 127.0.0.1:" + String(s.port) + "\r\n"
        );
      }
      s.askingVerifiedCount += 1;
    }
  }
  if (cmd === "SET") {
    s.strings.set(words[1].clone(), words[2].clone());
    return "+OK\r\n";
  }
  if (cmd === "GET") {
    const v = s.strings.get(words[1]);
    return v === null ? "$-1\r\n" : respBulk(v);
  }
  if (cmd === "INCR") {
    const cur = parseInt(s.strings.get(words[1]) ?? "0") ?? 0;
    const next = cur + 1;
    s.strings.set(words[1].clone(), String(next));
    return respInt(next);
  }
  if (cmd === "DEL") {
    let n: i64 = 0;
    for (let i: usize = 1; i < words.length; i++) {
      if (s.strings.delete(words[i])) n += 1;
    }
    return respInt(n);
  }
  if (cmd === "MGET") {
    let out = "*" + String((words.length as i64) - 1) + "\r\n";
    for (let i: usize = 1; i < words.length; i++) {
      const v = s.strings.get(words[i]);
      out += v === null ? "$-1\r\n" : respBulk(v);
    }
    return out;
  }
  if (cmd === "MSET") {
    let i: usize = 1;
    while (i + 1 < words.length) {
      s.strings.set(words[i].clone(), words[i + 1].clone());
      i += 2;
    }
    return "+OK\r\n";
  }
  if (cmd === "HSET") {
    let h = s.hashes.get(words[1]);
    if (h === null) {
      let fresh = new Map<string, string>();
      fresh.set(words[2].clone(), words[3].clone());
      s.hashes.set(words[1].clone(), fresh);
      return respInt(1);
    }
    h.set(words[2].clone(), words[3].clone());
    s.hashes.set(words[1].clone(), h);
    return respInt(1);
  }
  if (cmd === "HGET") {
    const h = s.hashes.get(words[1]);
    if (h === null) return "$-1\r\n";
    const v = h.get(words[2]);
    return v === null ? "$-1\r\n" : respBulk(v);
  }
  if (cmd === "LPUSH") {
    let arr = s.lists.get(words[1]) ?? [];
    for (let i: usize = 2; i < words.length; i++) arr.push(words[i].clone());
    const len = arr.length as i64;
    s.lists.set(words[1].clone(), arr);
    return respInt(len);
  }
  if (cmd === "SADD") {
    let set = s.sets.get(words[1]) ?? new Set<string>();
    let added: i64 = 0;
    for (let i: usize = 2; i < words.length; i++) {
      if (!set.has(words[i])) {
        set.add(words[i].clone());
        added += 1;
      }
    }
    s.sets.set(words[1].clone(), set);
    return respInt(added);
  }
  if (cmd === "ZADD") {
    let z = s.zsets.get(words[1]) ?? new Map<string, string>();
    let added: i64 = 0;
    let i: usize = 2;
    while (i + 1 < words.length) {
      if (!z.has(words[i + 1])) added += 1;
      z.set(words[i + 1].clone(), words[i].clone());
      i += 2;
    }
    s.zsets.set(words[1].clone(), z);
    return respInt(added);
  }
  return "-ERR unknown command '" + words[0] + "'\r\n";
}

async function serveClusterNode(
  conn: TcpStream,
  node: shared<ClusterNodeShared>,
): Promise<void> {
  let buf: u8[] = [];
  let askingActive = false;
  let inMulti = false;
  let multiAborted = false;
  let queued: string[][] = [];
  try {
    while (true) {
      const words = await readCmd(conn, buf);
      if (words === null) return;
      const cmd = words[0].toUpperCase();
      if (cmd === "ASKING") {
        askingActive = true;
        await conn.write(new TextEncoder().encode("+OK\r\n"));
        continue;
      }
      if (cmd === "MULTI") {
        inMulti = true;
        multiAborted = false;
        queued = [];
        await conn.write(new TextEncoder().encode("+OK\r\n"));
        continue;
      }
      if (cmd === "EXEC") {
        inMulti = false;
        const wasAborted = multiAborted;
        multiAborted = false;
        const batch = queued.clone();
        queued = [];
        const hadAsk = askingActive;
        askingActive = false;
        if (wasAborted) {
          await conn.write(
            new TextEncoder().encode(
              "-EXECABORT Transaction discarded because of previous errors.\r\n",
            ),
          );
          continue;
        }
        const out = node.lock.update((s): string => {
          let resp = "*" + String(batch.length as i64) + "\r\n";
          for (const q of batch) {
            resp += execClusterNodeCmd(s, q, hadAsk);
          }
          return resp;
        });
        await conn.write(new TextEncoder().encode(out));
        continue;
      }
      if (inMulti) {
        const queueErr = node.lock.update((s): string => {
          if (words.length >= 2) {
            const slot = hashSlot(words[1].clone());
            const movedPort = s.movedOverrides.get(slot);
            if (movedPort !== null) {
              return (
                "-MOVED " +
                String(slot) +
                " 127.0.0.1:" +
                String(movedPort) +
                "\r\n"
              );
            }
          }
          return "";
        });
        if (queueErr.length > 0) {
          multiAborted = true;
          await conn.write(new TextEncoder().encode(queueErr));
          continue;
        }
        queued.push(words);
        await conn.write(new TextEncoder().encode("+QUEUED\r\n"));
        continue;
      }
      const hadAsk = askingActive;
      askingActive = false;
      const reply = node.lock.update((s): string =>
        execClusterNodeCmd(s, words, hadAsk),
      );
      await conn.write(new TextEncoder().encode(reply));
    }
  } catch (_e) {
    return;
  }
}

async function startClusterNode(): Promise<{
  port: i64;
  node: shared<ClusterNodeShared>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const node = shared<ClusterNodeShared>({
    lock: new Lock<ClusterNodeState>({
      port: port,
      slotRanges: [],
      strings: new Map<string, string>(),
      hashes: new Map<string, Map<string, string>>(),
      lists: new Map<string, string[]>(),
      sets: new Map<string, Set<string>>(),
      zsets: new Map<string, Map<string, string>>(),
      movedOverrides: new Map<i64, i64>(),
      askOverrides: new Map<i64, i64>(),
      requireAskingForSlot: new Set<i64>(),
      commandCount: 0,
      askingVerifiedCount: 0,
    }),
  });
  const nodeForAccept = node.clone();
  spawn(async () => {
    while (true) {
      try {
        const conn = await listener.accept();
        spawn(serveClusterNode(conn, nodeForAccept.clone()));
      } catch (_e) {
        return;
      }
    }
  });
  return { port: port, node: node };
}

// ============================================================================
// Mock Sentinel + Primary A / B
// ============================================================================

type SentinelMockState = {
  masterName: string;
  masterHost: string;
  masterPort: i64;
};

type PrimaryMockState = {
  label: string;
  role: string;
  readonlyMode: boolean;
  dropConnections: boolean;
  strings: Map<string, string>;
};

async function startMockSentinel(
  masterName: string,
  initialPort: i64,
): Promise<{
  port: i64;
  state: shared<{ lock: Lock<SentinelMockState> }>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const state = shared({
    lock: new Lock<SentinelMockState>({
      masterName: masterName,
      masterHost: "127.0.0.1",
      masterPort: initialPort,
    }),
  });
  const stateForAccept = state.clone();
  spawn(async () => {
    while (true) {
      try {
        const conn = await listener.accept();
        const st = stateForAccept.clone();
        spawn(async () => {
          let buf: u8[] = [];
          try {
            while (true) {
              const words = await readCmd(conn, buf);
              if (words === null) return;
              const cmd = words[0].toUpperCase();
              if (
                cmd === "SENTINEL" &&
                words.length >= 3 &&
                words[1].toLowerCase() === "get-master-addr-by-name"
              ) {
                const reply = st.lock.update((s): string => {
                  if (words[2] !== s.masterName) return "*-1\r\n";
                  return (
                    "*2\r\n" +
                    respBulk(s.masterHost.clone()) +
                    respBulk(String(s.masterPort))
                  );
                });
                await conn.write(new TextEncoder().encode(reply));
              } else {
                await conn.write(
                  new TextEncoder().encode("-ERR unknown sentinel command\r\n"),
                );
              }
            }
          } catch (_e) {
            return;
          }
        });
      } catch (_e) {
        return;
      }
    }
  });
  return { port: port, state: state };
}

async function startMockPrimary(label: string): Promise<{
  port: i64;
  state: shared<{ lock: Lock<PrimaryMockState> }>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const state = shared({
    lock: new Lock<PrimaryMockState>({
      label: label,
      role: "master",
      readonlyMode: false,
      dropConnections: false,
      strings: new Map<string, string>(),
    }),
  });
  const stateForAccept = state.clone();
  spawn(async () => {
    while (true) {
      try {
        const conn = await listener.accept();
        const st = stateForAccept.clone();
        spawn(async () => {
          let buf: u8[] = [];
          let inMulti = false;
          let multiAborted = false;
          let queued: string[][] = [];
          try {
            while (true) {
              const words = await readCmd(conn, buf);
              if (words === null) return;
              const shouldDrop = st.lock.update(
                (s): boolean => s.dropConnections,
              );
              if (shouldDrop) return;
              const cmd = words[0].toUpperCase();
              if (cmd === "MULTI") {
                inMulti = true;
                multiAborted = false;
                queued = [];
                await conn.write(new TextEncoder().encode("+OK\r\n"));
                continue;
              }
              if (cmd === "EXEC") {
                inMulti = false;
                const wasAborted = multiAborted;
                multiAborted = false;
                const batch = queued.clone();
                queued = [];
                if (wasAborted) {
                  await conn.write(
                    new TextEncoder().encode(
                      "-EXECABORT Transaction discarded because of previous errors.\r\n",
                    ),
                  );
                  continue;
                }
                const out = st.lock.update((s): string => {
                  let resp = "*" + String(batch.length as i64) + "\r\n";
                  for (const q of batch) {
                    const qc = q[0].toUpperCase();
                    if (qc === "SET") {
                      s.strings.set(q[1].clone(), q[2].clone());
                      resp += "+OK\r\n";
                    } else if (qc === "GET") {
                      const v = s.strings.get(q[1]);
                      resp += v === null ? "$-1\r\n" : respBulk(v);
                    } else {
                      resp += "-ERR unknown command\r\n";
                    }
                  }
                  return resp;
                });
                await conn.write(new TextEncoder().encode(out));
                continue;
              }
              if (inMulti) {
                const isRo = st.lock.update(
                  (s): boolean =>
                    s.readonlyMode &&
                    (cmd === "SET" || cmd === "INCR" || cmd === "DEL"),
                );
                if (isRo) {
                  multiAborted = true;
                  await conn.write(
                    new TextEncoder().encode(
                      "-READONLY You can't write against a read only replica.\r\n",
                    ),
                  );
                  continue;
                }
                queued.push(words);
                await conn.write(new TextEncoder().encode("+QUEUED\r\n"));
                continue;
              }
              const reply = st.lock.update((s): string => {
                if (cmd === "PING") return "+PONG\r\n";
                if (cmd === "ROLE") {
                  return "*3\r\n" + respBulk(s.role.clone()) + ":0\r\n*0\r\n";
                }
                if (
                  s.readonlyMode &&
                  (cmd === "SET" || cmd === "INCR" || cmd === "DEL")
                ) {
                  return "-READONLY You can't write against a read only replica.\r\n";
                }
                if (cmd === "SET") {
                  s.strings.set(words[1].clone(), words[2].clone());
                  return "+OK\r\n";
                }
                if (cmd === "GET") {
                  const v = s.strings.get(words[1]);
                  return v === null ? "$-1\r\n" : respBulk(v);
                }
                return "-ERR unknown command\r\n";
              });
              await conn.write(new TextEncoder().encode(reply));
            }
          } catch (_e) {
            return;
          }
        });
      } catch (_e) {
        return;
      }
    }
  });
  return { port: port, state: state };
}

// Finds a deterministic key whose hashSlot falls in [lo, hi].
function findKeyInRange(prefix: string, lo: i64, hi: i64): string {
  for (let i: i64 = 0; i < 100000; i++) {
    const candidate = prefix + String(i);
    const slot = hashSlot(candidate.clone());
    if (slot >= lo && slot <= hi) return candidate;
  }
  return prefix;
}

function fmtReply(v: Ref<RedisReply>): string {
  if (v === null) return "null";
  if (typeof v === "string") return v.clone();
  if (typeof v === "number") return String(v);
  return "arr";
}

async function main(): Promise<void> throws
  RedisError | IoError | AbortError | TypeError {
  // 1. hashSlot known vectors and hashtag rules
  const v123456789 = hashSlot("123456789");
  const tagEq =
    hashSlot("{user1000}.following") === hashSlot("{user1000}.followers") &&
    hashSlot("{user1000}.following") === hashSlot("user1000");
  const emptyIgnored = hashSlot("foo{}{bar}") !== hashSlot("bar");
  const nestedEq = hashSlot("foo{{bar}}zap") === hashSlot("{bar");
  const multiEq = hashSlot("foo{bar}{zap}") === hashSlot("bar");
  console.log(
    "hashSlot: v123456789=" +
      String(v123456789) +
      " tag_eq=" +
      String(tagEq) +
      " empty_ignored=" +
      String(emptyIgnored) +
      " nested_eq=" +
      String(nestedEq) +
      " multi_eq=" +
      String(multiEq),
  );

  // 2. Start 3-shard mock Redis Cluster
  const shard0 = await startClusterNode();
  const shard1 = await startClusterNode();
  const shard2 = await startClusterNode();
  const ranges: { start: i64; end: i64; port: i64 }[] = [
    { start: 0, end: 5460, port: shard0.port },
    { start: 5461, end: 10922, port: shard1.port },
    { start: 10923, end: 16383, port: shard2.port },
  ];
  shard0.node.lock.update((s) => {
    s.slotRanges = ranges.clone();
  });
  shard1.node.lock.update((s) => {
    s.slotRanges = ranges.clone();
  });
  shard2.node.lock.update((s) => {
    s.slotRanges = ranges.clone();
  });

  const cluster = await connectCluster([
    { host: "127.0.0.1", port: shard0.port },
    { host: "127.0.0.1", port: shard1.port },
  ]);

  const k0 = findKeyInRange("shard0:", 0, 5460);
  const k1 = findKeyInRange("shard1:", 5461, 10922);
  const k2 = findKeyInRange("shard2:", 10923, 16383);

  await cluster.set(k0.clone(), "val0");
  await cluster.set(k1.clone(), "val1");
  await cluster.set(k2.clone(), "val2");
  const hits0 = shard0.node.lock.update((s): i64 => s.commandCount);
  const hits1 = shard1.node.lock.update((s): i64 => s.commandCount);
  const hits2 = shard2.node.lock.update((s): i64 => s.commandCount);
  const g0 = (await cluster.get(k0.clone())) ?? "";
  const g1 = (await cluster.get(k1.clone())) ?? "";
  const g2 = (await cluster.get(k2.clone())) ?? "";

  const hk = findKeyInRange("hash:", 0, 5460);
  await cluster.hSet(hk.clone(), "f1", "hv");
  const hgetVal = (await cluster.hGet(hk.clone(), "f1")) ?? "";
  const lk = findKeyInRange("list:", 5461, 10922);
  const lpushVal = await cluster.lPush(lk.clone(), ["a", "b"]);
  const sk = findKeyInRange("set:", 10923, 16383);
  const saddVal = await cluster.sAdd(sk.clone(), ["m1", "m2"]);
  const zk = findKeyInRange("zset:", 0, 5460);
  const zaddVal = await cluster.zAdd(zk.clone(), { score: 1.5, value: "z1" });
  console.log(
    "cluster_routing: s0=" +
      g0 +
      " s1=" +
      g1 +
      " s2=" +
      g2 +
      " hits=" +
      String(hits0) +
      "," +
      String(hits1) +
      "," +
      String(hits2) +
      " hget=" +
      hgetVal +
      " lpush=" +
      String(lpushVal) +
      " sadd=" +
      String(saddVal) +
      " zadd=" +
      String(zaddVal),
  );

  // 3. MOVED redirection: migrate a slot from shard0 -> shard1
  const movedKey = findKeyInRange("moved:", 0, 5460);
  const movedSlot = hashSlot(movedKey.clone());
  shard0.node.lock.update((s) => {
    s.movedOverrides.set(movedSlot, shard1.port);
  });
  await cluster.set(movedKey.clone(), "moved-ok");
  const movedGot = (await cluster.get(movedKey.clone())) ?? "";
  const ownerAfterMoved = cluster.slotOwner(movedSlot) ?? "";
  const ownerUpdated = ownerAfterMoved === "127.0.0.1:" + String(shard1.port);
  const s0Before = shard0.node.lock.update((s): i64 => s.commandCount);
  await cluster.get(movedKey.clone());
  const s0After = shard0.node.lock.update((s): i64 => s.commandCount);
  console.log(
    "cluster_moved: got=" +
      movedGot +
      " owner_updated=" +
      String(ownerUpdated) +
      " direct_after=" +
      String(s0After === s0Before),
  );

  // 4. ASK redirection: shard1 returns ASK to shard2, which requires ASKING on the same conn
  const askKey = findKeyInRange("ask:", 5461, 10922);
  const askSlot = hashSlot(askKey.clone());
  shard1.node.lock.update((s) => {
    s.askOverrides.set(askSlot, shard2.port);
  });
  shard2.node.lock.update((s) => {
    s.requireAskingForSlot.add(askSlot);
  });
  await cluster.set(askKey.clone(), "ask-ok");
  const askGot = (await cluster.get(askKey.clone())) ?? "";
  const askingVerified = shard2.node.lock.update(
    (s): i64 => s.askingVerifiedCount,
  );
  const ownerAfterAsk = cluster.slotOwner(askSlot) ?? "";
  const ownerUnchanged = ownerAfterAsk === "127.0.0.1:" + String(shard1.port);

  // Multi-command pipeline under ASK must send one-shot ASKING before every command.
  const askTag = "{" + askKey + "}";
  let askPipe = cluster.pipeline();
  askPipe.set(askTag + ":p1", "pask-ok");
  askPipe.incr(askTag + ":p2");
  askPipe.get(askTag + ":p1");
  const askPipeRes = await askPipe.exec();
  let askPipeParts: string[] = [];
  for (const r of askPipeRes) {
    if (r.ok) askPipeParts.push(fmtReply(r.value));
    else askPipeParts.push(r.error.code);
  }
  const askingAfterPipe = shard2.node.lock.update(
    (s): i64 => s.askingVerifiedCount,
  );
  console.log(
    "cluster_ask: got=" +
      askGot +
      " asking_same_conn=" +
      String(askingVerified === 2) +
      " owner_unchanged=" +
      String(ownerUnchanged) +
      " pipe_ask=" +
      askPipeParts.join(",") +
      " pipe_asking_each=" +
      String(askingAfterPipe === 5),
  );

  // 4b. MOVED inside MULTI/EXEC when server aborts with EXECABORT
  const movedMultiKey = findKeyInRange("movedm:", 0, 5460);
  const movedMultiSlot = hashSlot(movedMultiKey.clone());
  shard0.node.lock.update((s) => {
    s.movedOverrides.set(movedMultiSlot, shard1.port);
  });
  let movedMulti = cluster.multi();
  movedMulti.set(movedMultiKey.clone(), "mm-ok");
  movedMulti.get(movedMultiKey.clone());
  const movedMultiRes = (await movedMulti.exec()) ?? [];
  let movedMultiParts: string[] = [];
  for (const r of movedMultiRes) movedMultiParts.push(fmtReply(r));
  const ownerAfterMovedMulti = cluster.slotOwner(movedMultiSlot) ?? "";
  console.log(
    "cluster_moved_multi: res=" +
      movedMultiParts.join(",") +
      " owner_updated=" +
      String(ownerAfterMovedMulti === "127.0.0.1:" + String(shard1.port)),
  );

  // 5. Cross-slot refusal by name BEFORE sending to any node
  const c0Before = shard0.node.lock.update((s): i64 => s.commandCount);
  const c1Before = shard1.node.lock.update((s): i64 => s.commandCount);
  const c2Before = shard2.node.lock.update((s): i64 => s.commandCount);

  let mgetCode = "";
  try {
    await cluster.mGet([k0.clone(), k1.clone()]);
  } catch (e) {
    if (
      e instanceof RedisError &&
      e.message.includes(k0) &&
      e.message.includes(k1)
    ) {
      mgetCode = e.code;
    }
  }
  let delCode = "";
  try {
    await cluster.del([k0.clone(), k2.clone()]);
  } catch (e) {
    if (
      e instanceof RedisError &&
      e.message.includes(k0) &&
      e.message.includes(k2)
    ) {
      delCode = e.code;
    }
  }
  let msetCode = "";
  try {
    let entries: Record<string, string> = {};
    entries[k0.clone()] = "a";
    entries[k1.clone()] = "b";
    await cluster.mSet(entries);
  } catch (e) {
    if (e instanceof RedisError) msetCode = e.code;
  }
  let evalCode = "";
  try {
    await cluster.eval("return 1", [k0.clone(), k1.clone()], []);
  } catch (e) {
    if (e instanceof RedisError) evalCode = e.code;
  }
  let pipeCode = "";
  try {
    let p = cluster.pipeline();
    p.set(k0.clone(), "x");
    p.get(k1.clone());
    await p.exec();
  } catch (e) {
    if (
      e instanceof RedisError &&
      e.message.includes(k0) &&
      e.message.includes(k1)
    ) {
      pipeCode = e.code;
    }
  }
  let multiCode = "";
  try {
    let m = cluster.multi();
    m.set(k0.clone(), "x");
    m.get(k2.clone());
    await m.exec();
  } catch (e) {
    if (e instanceof RedisError) multiCode = e.code;
  }

  const c0After = shard0.node.lock.update((s): i64 => s.commandCount);
  const c1After = shard1.node.lock.update((s): i64 => s.commandCount);
  const c2After = shard2.node.lock.update((s): i64 => s.commandCount);
  const zeroSent =
    c0After === c0Before && c1After === c1Before && c2After === c2Before;
  console.log(
    "cluster_crossslot: mget=" +
      mgetCode +
      " del=" +
      delCode +
      " mset=" +
      msetCode +
      " eval=" +
      evalCode +
      " pipe=" +
      pipeCode +
      " multi=" +
      multiCode +
      " zero_sent=" +
      String(zeroSent),
  );

  // 6. Same-slot {hashtag} multi-key commands, pipeline, and multi succeed
  await cluster.mSet({ "{grp}:a": "10", "{grp}:b": "20" });
  const sameMget = await cluster.mGet(["{grp}:a", "{grp}:b"]);
  let samePipe = cluster.pipeline();
  samePipe.set("{grp}:p1", "x");
  samePipe.incr("{grp}:p2");
  samePipe.get("{grp}:p1");
  const pipeRes = await samePipe.exec();
  let pipeParts: string[] = [];
  for (const r of pipeRes) {
    if (r.ok) pipeParts.push(fmtReply(r.value));
    else pipeParts.push(r.error.code);
  }
  let sameMulti = cluster.multi();
  sameMulti.set("{grp}:m1", "y");
  sameMulti.incr("{grp}:m2");
  const multiRes = (await sameMulti.exec()) ?? [];
  let multiParts: string[] = [];
  for (const r of multiRes) multiParts.push(fmtReply(r));
  const delCount = await cluster.del(["{grp}:a", "{grp}:b"]);
  console.log(
    "cluster_sameslot: mget=" +
      (sameMget[0] ?? "") +
      "," +
      (sameMget[1] ?? "") +
      " pipe=" +
      pipeParts.join(",") +
      " multi=" +
      multiParts.join(",") +
      " del=" +
      String(delCount),
  );
  cluster.close();

  // 7. Sentinel discovery and failover (READONLY + connection drop)
  const primaryA = await startMockPrimary("A");
  const primaryB = await startMockPrimary("B");
  const sentinelSrv = await startMockSentinel("mymaster", primaryA.port);

  const sc = await connectSentinel({
    sentinels: [{ host: "127.0.0.1", port: sentinelSrv.port }],
    masterName: "mymaster",
  });
  const initMaster = sc.currentMaster();
  const initLabel =
    initMaster !== null && initMaster.port === primaryA.port ? "A" : "other";
  await sc.set("k", "fromA");
  const writeA = (await sc.get("k")) === "fromA" ? "ok" : "bad";

  // Trigger failover 1: Primary A becomes READONLY, Sentinel promotes Primary B
  primaryA.state.lock.update((s) => {
    s.readonlyMode = true;
    s.role = "slave";
  });
  sentinelSrv.state.lock.update((s) => {
    s.masterPort = primaryB.port;
  });
  await sc.set("k", "fromB");
  const afterReadonly = sc.currentMaster();
  const failover1Label =
    afterReadonly !== null && afterReadonly.port === primaryB.port
      ? "B"
      : "other";
  const writeB = (await sc.get("k")) === "fromB" ? "ok" : "bad";

  // Trigger failover 2: Primary B becomes READONLY during MULTI/EXEC (EXECABORT), Sentinel promotes Primary A back
  primaryA.state.lock.update((s) => {
    s.readonlyMode = false;
    s.role = "master";
  });
  primaryB.state.lock.update((s) => {
    s.readonlyMode = true;
    s.role = "slave";
  });
  sentinelSrv.state.lock.update((s) => {
    s.masterPort = primaryA.port;
  });
  let sm = sc.multi();
  sm.set("mk", "fromA-multi");
  sm.get("mk");
  const smRes = (await sm.exec()) ?? [];
  let smParts: string[] = [];
  for (const r of smRes) smParts.push(fmtReply(r));
  const afterMultiFailover = sc.currentMaster();
  const failoverMultiLabel =
    afterMultiFailover !== null && afterMultiFailover.port === primaryA.port
      ? "A"
      : "other";

  // Trigger failover 3: Primary A drops connections, Sentinel promotes Primary B back
  primaryB.state.lock.update((s) => {
    s.readonlyMode = false;
    s.role = "master";
  });
  primaryA.state.lock.update((s) => {
    s.dropConnections = true;
  });
  sentinelSrv.state.lock.update((s) => {
    s.masterPort = primaryB.port;
  });
  await sc.set("k2", "fromB2");
  const afterIo = sc.currentMaster();
  const failoverIoLabel =
    afterIo !== null && afterIo.port === primaryB.port ? "B" : "other";
  const writeB2 = (await sc.get("k2")) === "fromB2" ? "ok" : "bad";
  sc.close();

  console.log(
    "sentinel: initial=" +
      initLabel +
      " writeA=" +
      writeA +
      " failover_readonly=" +
      failover1Label +
      " writeB=" +
      writeB +
      " failover_multi=" +
      failoverMultiLabel +
      " multiA=" +
      smParts.join(",") +
      " failover_io=" +
      failoverIoLabel +
      " writeB2=" +
      writeB2,
  );
  process.exit(0);
}

main();
