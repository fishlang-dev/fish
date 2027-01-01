// expect: pipeline: len=6 batch>=6=true err_idx2=ERR val3=15 val5=15 reuse=hello conns=1
// expect: multi: ok=OK,2,10,10 exec_ok=1 abort_err=EXECABORT after=PONG conns=1
// expect: watch_commit: res=OK,150 bal=150
// expect: watch_conflict: res=null bal=999 aborts=1
// expect: watch_cleanup: caught=abort-watch unwatch>=3=true after=PONG
// expect: watch_dirty_multi: discarded=true after=PONG empty_pipe=0 empty_watch=TypeError
// expect: scripts: r1=3 r2=7 miss=1 eval=1 hit=1 s2=10,20 pipe=9,9 multi=10
// Redis pipelining, MULTI/EXEC transactions, WATCH optimistic locking, and EVALSHA scripts.
import { sha1 } from "crypto";
import {
  createClient,
  defineScript,
  RedisError,
  type RedisReply,
  scriptSha1,
} from "std:redis";

function fmtReply(v: Ref<RedisReply>): string {
  if (v === null) return "null";
  if (typeof v === "string") return v.clone();
  if (typeof v === "number") return String(v);
  let parts: string[] = [];
  for (const item of v) parts.push(fmtReply(item));
  return "[" + parts.join(",") + "]";
}

type MockStore = {
  strings: Map<string, string>;
  hashes: Map<string, Map<string, string>>;
  versions: Map<string, i64>;
  scripts: Map<string, string>;
  connCount: i64;
  maxBatch: i64;
  multiCount: i64;
  execOkCount: i64;
  execAbortNullCount: i64;
  unwatchCount: i64;
  evalCount: i64;
  evalShaHitCount: i64;
  evalShaMissCount: i64;
  scriptLoadCount: i64;
};

type ServerShared = {
  lock: Lock<MockStore>;
};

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

function bumpVersion(s: Mut<MockStore>, key: Ref<string>): void {
  const cur = s.versions.get(key) ?? 0;
  s.versions.set(key.clone(), cur + 1);
}

function runMockScript(
  s: Mut<MockStore>,
  script: Ref<string>,
  words: Ref<string[]>,
): string {
  // EVAL/EVALSHA scriptOrSha numkeys key1 ... arg1 ...
  const numKeys = parseInt(words[2]) ?? 0;
  const key = numKeys >= 1 ? words[3].clone() : "";
  const argIdx = (3 + numKeys) as usize;
  const arg0 = argIdx < words.length ? words[argIdx].clone() : "1";
  if (script.includes("INCRBY")) {
    const curStr = s.strings.get(key) ?? "0";
    const cur = parseInt(curStr);
    if (cur === null) return "-ERR value is not an integer or out of range\r\n";
    const delta = parseInt(arg0) ?? 0;
    const next = cur + delta;
    s.strings.set(key.clone(), String(next));
    bumpVersion(s, key);
    return respInt(next);
  }
  return "-ERR unsupported mock script\r\n";
}

function execSingle(s: Mut<MockStore>, words: Ref<string[]>): string {
  const cmd = words[0].toUpperCase();
  if (cmd === "PING") return "+PONG\r\n";
  if (cmd === "GET") {
    const v = s.strings.get(words[1]);
    return v === null ? "$-1\r\n" : respBulk(v);
  }
  if (cmd === "SET") {
    s.strings.set(words[1].clone(), words[2].clone());
    bumpVersion(s, words[1]);
    return "+OK\r\n";
  }
  if (cmd === "DEL") {
    let deleted: i64 = 0;
    for (let i: usize = 1; i < words.length; i++) {
      if (s.strings.delete(words[i])) {
        bumpVersion(s, words[i]);
        deleted += 1;
      }
    }
    return respInt(deleted);
  }
  if (cmd === "INCR") {
    const curStr = s.strings.get(words[1]) ?? "0";
    const cur = parseInt(curStr);
    if (cur === null) return "-ERR value is not an integer or out of range\r\n";
    const next = cur + 1;
    s.strings.set(words[1].clone(), String(next));
    bumpVersion(s, words[1]);
    return respInt(next);
  }
  if (cmd === "INCRBY") {
    const curStr = s.strings.get(words[1]) ?? "0";
    const cur = parseInt(curStr);
    if (cur === null) return "-ERR value is not an integer or out of range\r\n";
    const delta = parseInt(words[2]) ?? 0;
    const next = cur + delta;
    s.strings.set(words[1].clone(), String(next));
    bumpVersion(s, words[1]);
    return respInt(next);
  }
  if (cmd === "HSET") {
    const key = words[1].clone();
    let h = s.hashes.get(key) ?? new Map<string, string>();
    let added: i64 = 0;
    let i: usize = 2;
    while (i + 1 < words.length) {
      if (!h.has(words[i])) added += 1;
      h.set(words[i].clone(), words[i + 1].clone());
      i += 2;
    }
    s.hashes.set(key.clone(), h);
    bumpVersion(s, key);
    return respInt(added);
  }
  if (cmd === "HGET") {
    const h = s.hashes.get(words[1]);
    if (h === null) return "$-1\r\n";
    const v = h.get(words[2]);
    return v === null ? "$-1\r\n" : respBulk(v);
  }
  if (cmd === "SCRIPT") {
    const sub = words.length > 1 ? words[1].toUpperCase() : "";
    if (sub === "LOAD" && words.length > 2) {
      const src = words[2].clone();
      const digest = sha1(src.clone()).toHex();
      s.scripts.set(digest.clone(), src);
      s.scriptLoadCount += 1;
      return respBulk(digest);
    }
    return "-ERR unknown SCRIPT subcommand\r\n";
  }
  if (cmd === "EVAL") {
    const src = words[1].clone();
    const digest = sha1(src.clone()).toHex();
    s.scripts.set(digest, src.clone());
    s.evalCount += 1;
    return runMockScript(s, src, words);
  }
  if (cmd === "EVALSHA") {
    const digest = words[1];
    const src = s.scripts.get(digest);
    if (src === null) {
      s.evalShaMissCount += 1;
      return "-NOSCRIPT No matching script. Please use EVAL.\r\n";
    }
    s.evalShaHitCount += 1;
    return runMockScript(s, src, words);
  }
  return "-ERR unknown command '" + words[0] + "'\r\n";
}

async function startFakeRedis(): Promise<{
  port: i64;
  store: shared<ServerShared>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const st = shared<ServerShared>({
    lock: new Lock<MockStore>({
      strings: new Map(),
      hashes: new Map(),
      versions: new Map(),
      scripts: new Map(),
      connCount: 0,
      maxBatch: 0,
      multiCount: 0,
      execOkCount: 0,
      execAbortNullCount: 0,
      unwatchCount: 0,
      evalCount: 0,
      evalShaHitCount: 0,
      evalShaMissCount: 0,
      scriptLoadCount: 0,
    }),
  });
  spawn(acceptLoop(listener, st.clone()));
  return { port: port, store: st };
}

async function acceptLoop(
  listener: TcpListener,
  store: shared<ServerShared>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      store.lock.update((s) => {
        s.connCount += 1;
      });
      spawn(serveConn(conn, store.clone()));
    } catch (_e) {
      return;
    }
  }
}

async function serveConn(
  conn: TcpStream,
  store: shared<ServerShared>,
): Promise<void> {
  let buf: u8[] = [];
  let inMulti = false;
  let queueDirty = false;
  let queue: string[][] = [];
  let watched: Map<string, i64> = new Map();
  try {
    while (true) {
      const got = await conn.read(65536);
      if (got.length === 0) return;
      for (const b of got) buf.push(b);
      let cmds: string[][] = [];
      while (true) {
        const w = respParseCmd(buf);
        if (w === null) break;
        cmds.push(w);
      }
      if (cmds.length === 0) continue;
      const batchLen = cmds.length as i64;
      store.lock.update((s) => {
        if (batchLen > s.maxBatch) s.maxBatch = batchLen;
      });
      let replyStr = "";
      for (const words of cmds) {
        const cmd = words[0].toUpperCase();
        if (inMulti) {
          if (cmd === "EXEC") {
            const out = store.lock.update((s): string => {
              let conflicted = false;
              for (const [k, ver] of watched.entries()) {
                const cur = s.versions.get(k) ?? 0;
                if (cur !== ver) {
                  conflicted = true;
                  break;
                }
              }
              if (conflicted) {
                s.execAbortNullCount += 1;
                return "*-1\r\n";
              }
              if (queueDirty) {
                return "-EXECABORT Transaction discarded because of previous errors.\r\n";
              }
              let acc = "*" + String(queue.length as i64) + "\r\n";
              for (const q of queue) {
                acc += execSingle(s, q);
              }
              s.execOkCount += 1;
              return acc;
            });
            inMulti = false;
            queueDirty = false;
            queue = [];
            watched = new Map();
            replyStr += out;
          } else if (cmd === "DISCARD") {
            inMulti = false;
            queueDirty = false;
            queue = [];
            watched = new Map();
            replyStr += "+OK\r\n";
          } else if (cmd === "BADSYNTAX") {
            queueDirty = true;
            replyStr += "-ERR syntax error\r\n";
          } else {
            queue.push(words.clone());
            replyStr += "+QUEUED\r\n";
          }
          continue;
        }
        if (cmd === "MULTI") {
          inMulti = true;
          queueDirty = false;
          queue = [];
          store.lock.update((s) => {
            s.multiCount += 1;
          });
          replyStr += "+OK\r\n";
        } else if (cmd === "WATCH") {
          store.lock.update((s) => {
            for (let i: usize = 1; i < words.length; i++) {
              const v = s.versions.get(words[i]) ?? 0;
              watched.set(words[i].clone(), v);
            }
          });
          replyStr += "+OK\r\n";
        } else if (cmd === "UNWATCH") {
          watched = new Map();
          store.lock.update((s) => {
            s.unwatchCount += 1;
          });
          replyStr += "+OK\r\n";
        } else {
          const single = store.lock.update((s) => execSingle(s, words));
          replyStr += single;
        }
      }
      await conn.write(new TextEncoder().encode(replyStr));
    }
  } catch (_e) {
    return;
  }
}

class AppError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "AppError";
  }
}

async function main(): Promise<void> throws
  IoError | AbortError | RedisError | TypeError | AppError {
  const rd = await startFakeRedis();
  const url = "redis://127.0.0.1:" + String(rd.port);
  const client = createClient({ url: url.clone(), poolSize: 2 });
  await client.connect();

  // 1. Pipeline: 6 commands sent in a single TCP write, with an inline ERR at index 2.
  let pipe = client.pipeline();
  pipe
    .set("p:a", "hello")
    .set("p:num", "10")
    .incr("p:a")
    .incrBy("p:num", 5)
    .hSet("p:h", "f", "v")
    .get("p:num");
  const pRes = await pipe.exec();
  const maxBatch = rd.store.lock.update((s) => s.maxBatch);
  let errCode = "none";
  let val3 = "err";
  let val5 = "err";
  let pIdx: usize = 0;
  for (const r of pRes) {
    if (pIdx === 2 && !r.ok) errCode = r.error.code.clone();
    if (pIdx === 3 && r.ok) val3 = fmtReply(r.value);
    if (pIdx === 5 && r.ok) val5 = fmtReply(r.value);
    pIdx += 1;
  }
  const reuse = (await client.get("p:a")) ?? "null";
  const conns1 = rd.store.lock.update((s) => s.connCount);
  console.log(
    "pipeline: len=" +
      String(pRes.length as i64) +
      " batch>=6=" +
      String(maxBatch >= 6) +
      " err_idx2=" +
      errCode +
      " val3=" +
      val3 +
      " val5=" +
      val5 +
      " reuse=" +
      reuse +
      " conns=" +
      String(conns1),
  );

  // 2. MULTI/EXEC atomic batch + EXECABORT recovery on the same pooled connection.
  let tx1 = client.multi();
  tx1.set("m:x", "1").incr("m:x").incrBy("m:x", 8).get("m:x");
  const mRes = await tx1.exec();
  let mParts: string[] = [];
  if (mRes !== null) {
    for (const item of mRes) mParts.push(fmtReply(item));
  }
  let abortCode = "none";
  try {
    let badTx = client.multi();
    badTx.set("m:y", "1").command(["BADSYNTAX"]);
    await badTx.exec();
  } catch (e) {
    if (e instanceof RedisError) abortCode = e.code;
  }
  const afterMulti = await client.ping();
  const execOk = rd.store.lock.update((s) => s.execOkCount);
  const conns2 = rd.store.lock.update((s) => s.connCount);
  console.log(
    "multi: ok=" +
      mParts.join(",") +
      " exec_ok=" +
      String(execOk) +
      " abort_err=" +
      abortCode +
      " after=" +
      afterMulti +
      " conns=" +
      String(conns2),
  );

  // 3. WATCH optimistic locking: clean commit.
  await client.set("bal", "100");
  const committed = await client.watch("bal", async (tx) => {
    const raw = await tx.get("bal");
    const cur = parseInt(raw ?? "0") ?? 0;
    let m = tx.multi();
    m.set("bal", String(cur + 50)).get("bal");
    return await m.exec();
  });
  let cParts: string[] = [];
  if (committed !== null) {
    for (const item of committed) cParts.push(fmtReply(item));
  }
  const balAfterCommit = (await client.get("bal")) ?? "null";
  console.log(
    "watch_commit: res=" + cParts.join(",") + " bal=" + balAfterCommit,
  );

  // 4. WATCH optimistic locking: conflict returns null when another client mutates key.
  const other = createClient({ url: url.clone(), poolSize: 1 });
  const conflicted = await client.watch("bal", async (tx) => {
    await tx.get("bal");
    await other.set("bal", "999");
    let m = tx.multi();
    m.set("bal", "200");
    return await m.exec();
  });
  const balAfterConflict = (await client.get("bal")) ?? "null";
  const aborts = rd.store.lock.update((s) => s.execAbortNullCount);
  console.log(
    "watch_conflict: res=" +
      (conflicted === null ? "null" : "not-null") +
      " bal=" +
      balAfterConflict +
      " aborts=" +
      String(aborts),
  );

  // 5. WATCH cleanup on callback error: UNWATCH issued and pool remains clean.
  let caughtErr = "none";
  try {
    await client.watch("bal", async (tx) => {
      await tx.get("bal");
      throw new AppError("abort-watch");
    });
  } catch (e) {
    if (e instanceof AppError) caughtErr = e.message;
  }
  const unwatchCount = rd.store.lock.update((s) => s.unwatchCount);
  const afterWatch = await client.ping();
  console.log(
    "watch_cleanup: caught=" +
      caughtErr +
      " unwatch>=3=" +
      String(unwatchCount >= 3) +
      " after=" +
      afterWatch,
  );

  // 5b. Unclosed MULTI inside watch() must discard the dirty connection, not return it to the pool.
  const connsBeforeDirty = rd.store.lock.update((s) => s.connCount);
  await client.watch("bal", async (tx) => {
    await tx.sendCommand(["MULTI"]);
    return "left-open";
  });
  const afterDirtyPing = await client.ping();
  const connsAfterDirty = rd.store.lock.update((s) => s.connCount);

  // Empty pipeline returns [] without error; watch with no keys throws TypeError.
  let emptyPipe = client.pipeline();
  const emptyPipeRes = await emptyPipe.exec();
  let emptyWatchErr = "none";
  try {
    await client.watch([], async (_tx) => "never");
  } catch (e) {
    if (e instanceof TypeError) emptyWatchErr = "TypeError";
  }
  console.log(
    "watch_dirty_multi: discarded=" +
      String(connsAfterDirty > connsBeforeDirty) +
      " after=" +
      afterDirtyPing +
      " empty_pipe=" +
      String(emptyPipeRes.length as i64) +
      " empty_watch=" +
      emptyWatchErr,
  );

  // 6. EVALSHA / defineScript / evalScript with NOSCRIPT fallback and pipeline/multi integration.
  const bumpLua = 'return redis.call("INCRBY", KEYS[1], ARGV[1])';
  const bump = defineScript(bumpLua.clone());
  if (bump.sha !== scriptSha1(bumpLua.clone())) {
    throw new AppError("sha mismatch");
  }
  const s1a = await bump.run(client, ["sc:k"], ["3"]);
  const s1b = await bump.run(client, ["sc:k"], ["4"]);
  const miss = rd.store.lock.update((s) => s.evalShaMissCount);
  const evals = rd.store.lock.update((s) => s.evalCount);
  const hits = rd.store.lock.update((s) => s.evalShaHitCount);

  const bumpLua2 = 'return redis.call("INCRBY", KEYS[1], ARGV[1]) -- v2';
  const s2a = await client.evalScript(bumpLua2.clone(), ["sc:k2"], ["10"]);
  const s2b = await client.evalScript(bumpLua2.clone(), ["sc:k2"], ["10"]);

  let sp = client.pipeline();
  sp.evalSha(bump.sha.clone(), ["sc:k"], ["2"]).get("sc:k");
  const spRes = await sp.exec();
  let spParts: string[] = [];
  for (const r of spRes) {
    if (r.ok) spParts.push(fmtReply(r.value));
    else spParts.push("err");
  }
  const spOut = spParts.join(",");

  let sm = client.multi();
  sm.evalSha(bump.sha.clone(), ["sc:k"], ["1"]);
  const smRes = await sm.exec();
  const smOut =
    smRes !== null && smRes.length > 0 ? fmtReply(smRes[0]) : "null";

  console.log(
    "scripts: r1=" +
      fmtReply(s1a) +
      " r2=" +
      fmtReply(s1b) +
      " miss=" +
      String(miss) +
      " eval=" +
      String(evals) +
      " hit=" +
      String(hits) +
      " s2=" +
      fmtReply(s2a) +
      "," +
      fmtReply(s2b) +
      " pipe=" +
      spOut +
      " multi=" +
      smOut,
  );
}
