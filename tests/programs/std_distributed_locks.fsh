// expect: pg_key: deterministic=true distinct=true empty=TypeError
// expect: pg_basic: res=42 aborted=false unlocks=1
// expect: pg_busy: try=null err=LockBusyError
// expect: pg_mutex: h1:enter,h1:exit,h2:enter,h2:exit
// expect: pg_throw: caught=boom after=ok
// expect: pg_drop: aborted=true recovered=ok
// expect: pg_unlock_fail: discarded=true recovered=ok
// expect: redis_validate: empty=TypeError bad_renew=TypeError
// expect: redis_basic: res=ok key_after=null
// expect: redis_busy: try=null err=RedisLockBusyError timeout=RedisLockBusyError
// expect: redis_wait: h1:enter,h1:exit,h2:enter,h2:exit
// expect: redis_renew: ok renewals>=2=true
// expect: redis_lost: aborted=true other_intact=true
// expect: redis_throw: caught=redis-boom key_after=null
// Distributed locks: Postgres session advisory locks (withLock / tryWithLock)
// and Redis TTL locks with atomic Lua renewal and release (withRedisLock / tryWithRedisLock).
import {
  Pool,
  PostgresError,
  LockBusyError,
  advisoryLockKey,
  withLock,
  tryWithLock,
} from "std:postgres";
import {
  createClient,
  RedisError,
  RedisLockBusyError,
  withRedisLock,
  tryWithRedisLock,
} from "std:redis";

// ---------------- Mock Postgres Wire Server ----------------

type PgLockState = {
  nextConnId: i64;
  // lockKey (stringified i64) -> owning connId
  holders: Map<string, i64>;
  // active streams by connId so tests can drop a specific connection
  streams: Map<i64, TcpStream>;
  unlockCount: i64;
  failUnlockKey: string;
  terminatedCount: i64;
};

type PgServerShared = {
  lock: Lock<PgLockState>;
};

function pgMessage(kind: u8, body: u8[]): u8[] {
  const n = (body.length as i64) + 4;
  let out: u8[] = [
    kind,
    ((n >> 24) & 255) as u8,
    ((n >> 16) & 255) as u8,
    ((n >> 8) & 255) as u8,
    (n & 255) as u8,
  ];
  for (const b of body) out.push(b);
  return out;
}

function pgCString(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function pgPut16(out: Mut<u8[]>, n: i64): void {
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function pgPut32(out: Mut<u8[]>, n: i64): void {
  out.push(((n >> 24) & 255) as u8);
  out.push(((n >> 16) & 255) as u8);
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function pgGet16(b: Ref<u8[]>, at: usize): i64 {
  return ((b[at] as i64) << 8) | (b[at + 1] as i64);
}

function pgGet32(b: Ref<u8[]>, at: usize): i64 {
  return (
    ((b[at] as i64) << 24) |
    ((b[at + 1] as i64) << 16) |
    ((b[at + 2] as i64) << 8) |
    (b[at + 3] as i64)
  );
}

function pgParseSql(body: Ref<u8[]>): string {
  const parts = new TextDecoder().decode(body).split("\0");
  return parts.length > 1 ? parts[1].clone() : "";
}

function pgBindFirstParam(body: Ref<u8[]>): string {
  let at: usize = 0;
  while (at < body.length && body[at] !== 0) at++;
  at++;
  while (at < body.length && body[at] !== 0) at++;
  at++;
  if (at + 2 > body.length) return "";
  const fmtCount = pgGet16(body, at);
  at += (2 + fmtCount * 2) as usize;
  if (at + 2 > body.length) return "";
  const paramCount = pgGet16(body, at);
  at += 2;
  if (paramCount < 1 || at + 4 > body.length) return "";
  const len = pgGet32(body, at);
  at += 4;
  if (len < 0 || at + (len as usize) > body.length) return "";
  return new TextDecoder().decode(body.slice(at as i64, (at as i64) + len));
}

function pgBoolResult(colName: string, val: boolean): u8[] {
  let reply: u8[] = [];
  // RowDescription (T = 84)
  let rd: u8[] = [];
  pgPut16(rd, 1);
  for (const b of pgCString(colName)) rd.push(b);
  pgPut32(rd, 0);
  pgPut16(rd, 0);
  pgPut32(rd, 16); // bool OID
  pgPut16(rd, 1);
  pgPut32(rd, -1);
  pgPut16(rd, 0);
  for (const b of pgMessage(84, rd)) reply.push(b);
  // DataRow (D = 68)
  let dr: u8[] = [];
  pgPut16(dr, 1);
  pgPut32(dr, 1);
  dr.push(val ? 116 : 102); // 't' or 'f'
  for (const b of pgMessage(68, dr)) reply.push(b);
  // CommandComplete (C = 67)
  for (const b of pgMessage(67, pgCString("SELECT 1"))) reply.push(b);
  // ReadyForQuery (Z = 90)
  for (const b of pgMessage(90, [73])) reply.push(b);
  return reply;
}

function pgVoidSelectResult(): u8[] {
  let reply: u8[] = [];
  for (const b of pgMessage(67, pgCString("SELECT 1"))) reply.push(b);
  for (const b of pgMessage(90, [73])) reply.push(b);
  return reply;
}

async function startFakePg(): Promise<{
  port: i64;
  state: shared<PgServerShared>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const st = shared<PgServerShared>({
    lock: new Lock<PgLockState>({
      nextConnId: 1,
      holders: new Map(),
      streams: new Map(),
      unlockCount: 0,
      failUnlockKey: "",
      terminatedCount: 0,
    }),
  });
  spawn(pgAcceptLoop(listener, st.clone()));
  return { port: port, state: st };
}

async function pgAcceptLoop(
  listener: TcpListener,
  state: shared<PgServerShared>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      const cid = state.lock.update((s) => {
        const id = s.nextConnId;
        s.nextConnId += 1;
        s.streams.set(id, conn.clone());
        return id;
      });
      spawn(pgServeConn(conn, cid, state.clone()));
    } catch (_e) {
      return;
    }
  }
}

function pgReleaseConnLocks(
  state: Ref<shared<PgServerShared>>,
  cid: i64,
): void {
  state.lock.update((s) => {
    let toRemove: string[] = [];
    for (const [k, owner] of s.holders.entries()) {
      if (owner === cid) toRemove.push(k.clone());
    }
    for (const k of toRemove) s.holders.delete(k);
    s.streams.delete(cid);
  });
}

async function pgServeConn(
  conn: TcpStream,
  cid: i64,
  state: shared<PgServerShared>,
): Promise<void> {
  let got: u8[] = [];
  let started = false;
  let lastSql = "";
  let lastParam = "";
  try {
    while (true) {
      const more = await conn.read(65536);
      if (more.length === 0) break;
      for (const b of more) got.push(b);
      let at: usize = 0;
      while (true) {
        if (!started) {
          if (got.length < 4) break;
          const total = pgGet32(got, 0) as usize;
          if (got.length < total) break;
          at = total;
          started = true;
          let reply: u8[] = [];
          for (const b of pgMessage(82, [0, 0, 0, 0])) reply.push(b);
          let bk: u8[] = [];
          pgPut32(bk, cid);
          pgPut32(bk, 12345);
          for (const b of pgMessage(75, bk)) reply.push(b);
          for (const b of pgMessage(90, [73])) reply.push(b);
          await conn.write(reply);
          continue;
        }
        if (got.length < at + 5) break;
        const mlen = pgGet32(got, at + 1) as usize;
        if (got.length < at + 1 + mlen) break;
        const kind = got[at];
        const body = got.slice((at + 5) as i64, (at + 1 + mlen) as i64);
        at += 1 + mlen;
        if (kind === 88) {
          state.lock.update((s) => {
            s.terminatedCount += 1;
          });
          pgReleaseConnLocks(state, cid);
          return;
        }
        if (kind === 80) {
          lastSql = pgParseSql(body);
        } else if (kind === 66) {
          lastParam = pgBindFirstParam(body);
        } else if (kind === 83) {
          if (lastSql.includes("pg_try_advisory_lock")) {
            const ok = state.lock.update((s) => {
              const cur = s.holders.get(lastParam);
              if (cur === null || cur === cid) {
                s.holders.set(lastParam.clone(), cid);
                return true;
              }
              return false;
            });
            await conn.write(pgBoolResult("acquired", ok));
          } else if (lastSql.includes("pg_advisory_lock")) {
            while (true) {
              const ok = state.lock.update((s) => {
                const cur = s.holders.get(lastParam);
                if (cur === null || cur === cid) {
                  s.holders.set(lastParam.clone(), cid);
                  return true;
                }
                return false;
              });
              if (ok) break;
              await sleep(10);
            }
            await conn.write(pgVoidSelectResult());
          } else if (lastSql.includes("pg_advisory_unlock")) {
            const shouldFail = state.lock.update(
              (s) =>
                s.failUnlockKey.length > 0 && s.failUnlockKey === lastParam,
            );
            if (shouldFail) {
              let errBody: u8[] = [83];
              for (const b of pgCString("ERROR")) errBody.push(b);
              errBody.push(67);
              for (const b of pgCString("XX000")) errBody.push(b);
              errBody.push(77);
              for (const b of pgCString("simulated unlock failure"))
                errBody.push(b);
              errBody.push(0);
              let reply: u8[] = [];
              for (const b of pgMessage(69, errBody)) reply.push(b);
              for (const b of pgMessage(90, [73])) reply.push(b);
              await conn.write(reply);
            } else {
              const ok = state.lock.update((s) => {
                const cur = s.holders.get(lastParam);
                if (cur === cid) {
                  s.holders.delete(lastParam);
                  s.unlockCount += 1;
                  return true;
                }
                return false;
              });
              await conn.write(pgBoolResult("pg_advisory_unlock", ok));
            }
          } else {
            await conn.write(pgVoidSelectResult());
          }
        }
      }
      if (at > 0) got.splice(0, at as i64);
    }
  } catch (_e) {
    // Connection closed or reset.
  } finally {
    pgReleaseConnLocks(state, cid);
  }
}

// ---------------- Mock Redis RESP Server ----------------

type RedisEntry = {
  value: string;
  expiresAt: i64; // 0 means no expiry
};

type RedisMockStore = {
  entries: Map<string, RedisEntry>;
  renewCount: i64;
  releaseCount: i64;
};

type RedisServerShared = {
  lock: Lock<RedisMockStore>;
};

type LogShared = {
  items: Lock<string[]>;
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

function pruneExpired(s: Mut<RedisMockStore>, key: Ref<string>): void {
  const e = s.entries.get(key);
  if (e !== null && e.expiresAt > 0 && Date.now() >= e.expiresAt) {
    s.entries.delete(key);
  }
}

function handleRedisCmd(s: Mut<RedisMockStore>, words: Ref<string[]>): string {
  const cmd = words[0].toUpperCase();
  if (cmd === "PING") return "+PONG\r\n";
  if (cmd === "GET") {
    pruneExpired(s, words[1]);
    const e = s.entries.get(words[1]);
    return e === null ? "$-1\r\n" : respBulk(e.value);
  }
  if (cmd === "SET") {
    const key = words[1];
    const val = words[2];
    pruneExpired(s, key);
    const exists = s.entries.has(key);
    let nx = false;
    let xx = false;
    let expiresAt: i64 = 0;
    let i: usize = 3;
    while (i < words.length) {
      const opt = words[i].toUpperCase();
      if (opt === "NX") nx = true;
      else if (opt === "XX") xx = true;
      else if (opt === "PX") {
        const ms = parseInt(words[i + 1]) ?? 0;
        expiresAt = Date.now() + ms;
        i += 1;
      } else if (opt === "EX") {
        const sec = parseInt(words[i + 1]) ?? 0;
        expiresAt = Date.now() + sec * 1000;
        i += 1;
      }
      i += 1;
    }
    if (nx && exists) return "$-1\r\n";
    if (xx && !exists) return "$-1\r\n";
    s.entries.set(key.clone(), { value: val.clone(), expiresAt: expiresAt });
    return "+OK\r\n";
  }
  if (cmd === "DEL") {
    let deleted: i64 = 0;
    for (let i: usize = 1; i < words.length; i++) {
      pruneExpired(s, words[i]);
      if (s.entries.delete(words[i])) deleted += 1;
    }
    return respInt(deleted);
  }
  if (cmd === "EVAL") {
    // EVAL script numkeys key1 arg1 [arg2]
    const script = words[1];
    const key = words[3];
    const token = words[4];
    pruneExpired(s, key);
    const cur = s.entries.get(key);
    if (script.includes("PEXPIRE")) {
      if (cur !== null && cur.value === token) {
        const px = parseInt(words[5]) ?? 0;
        s.entries.set(key.clone(), {
          value: cur.value.clone(),
          expiresAt: Date.now() + px,
        });
        s.renewCount += 1;
        return respInt(1);
      }
      return respInt(0);
    }
    if (script.includes("DEL")) {
      if (cur !== null && cur.value === token) {
        s.entries.delete(key);
        s.releaseCount += 1;
        return respInt(1);
      }
      return respInt(0);
    }
    return "-ERR unsupported script\r\n";
  }
  return "-ERR unknown command\r\n";
}

async function startFakeRedis(): Promise<{
  port: i64;
  store: shared<RedisServerShared>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const st = shared<RedisServerShared>({
    lock: new Lock<RedisMockStore>({
      entries: new Map(),
      renewCount: 0,
      releaseCount: 0,
    }),
  });
  spawn(redisAcceptLoop(listener, st.clone()));
  return { port: port, store: st };
}

async function redisAcceptLoop(
  listener: TcpListener,
  store: shared<RedisServerShared>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(redisServeConn(conn, store.clone()));
    } catch (_e) {
      return;
    }
  }
}

async function redisServeConn(
  conn: TcpStream,
  store: shared<RedisServerShared>,
): Promise<void> {
  let buf: u8[] = [];
  try {
    while (true) {
      const words = respParseCmd(buf);
      if (words !== null) {
        const reply = store.lock.update((s) => handleRedisCmd(s, words));
        await conn.write(new TextEncoder().encode(reply));
        continue;
      }
      const got = await conn.read(65536);
      if (got.length === 0) return;
      for (const b of got) buf.push(b);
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

async function testPostgres(): Promise<void> throws
  PostgresError | LockBusyError | IoError | AbortError | TypeError | AppError {
  const k1 = advisoryLockKey("billing-job");
  const k2 = advisoryLockKey("billing-job");
  const k3 = advisoryLockKey("other-job");
  let emptyErr = "none";
  try {
    advisoryLockKey("");
  } catch (e) {
    if (e instanceof TypeError) emptyErr = "TypeError";
  }
  console.log(
    "pg_key: deterministic=" +
      String(k1 === k2) +
      " distinct=" +
      String(k1 !== k3) +
      " empty=" +
      emptyErr,
  );

  const pg = await startFakePg();
  const url = "postgres://user@127.0.0.1:" + String(pg.port) + "/testdb?max=4";
  const pool = await Pool.connect(url);

  // 1. Basic acquire, run, unlock
  const basicRes = await withLock(pool, "basic", async (signal) => {
    return { res: 42, aborted: signal.aborted };
  });
  const unlocks = pg.state.lock.update((s) => s.unlockCount);
  console.log(
    "pg_basic: res=" +
      String(basicRes.res) +
      " aborted=" +
      String(basicRes.aborted) +
      " unlocks=" +
      String(unlocks),
  );

  // 2. Non-blocking busy (tryWithLock returns null, withLock wait:false throws LockBusyError)
  const entered = new Channel<boolean>(1);
  const release = new Channel<boolean>(1);
  const enteredTx = entered.clone();
  const releaseRx = release.clone();
  const pClone1 = pool.clone();
  const holder = spawn(async () => {
    try {
      await withLock(pClone1, "busy-lock", async (_signal) => {
        await enteredTx.send(true);
        await releaseRx.receive();
        return 1;
      });
    } catch (_e) {}
  });
  await entered.receive();
  const tryRes = await tryWithLock(pool, "busy-lock", async (_signal) => 99);
  let busyErr = "none";
  try {
    await withLock(pool, "busy-lock", async (_signal) => 99, { wait: false });
  } catch (e) {
    if (e instanceof LockBusyError) busyErr = e.name;
  }
  await release.send(true);
  await holder;
  console.log(
    "pg_busy: try=" +
      (tryRes === null ? "null" : String(tryRes)) +
      " err=" +
      busyErr,
  );

  // 3. Blocking mutual exclusion
  const log = shared<LogShared>({ items: new Lock<string[]>([]) });
  const mEntered = new Channel<boolean>(1);
  const mEnteredTx = mEntered.clone();
  const pClone2 = pool.clone();
  const pClone3 = pool.clone();
  const log1 = log.clone();
  const log2 = log.clone();
  const w1 = spawn(async () => {
    try {
      await withLock(pClone2, "mutex-lock", async (_signal) => {
        log1.items.update((xs) => xs.push("h1:enter"));
        await mEnteredTx.send(true);
        await sleep(50);
        log1.items.update((xs) => xs.push("h1:exit"));
      });
    } catch (_e) {}
  });
  await mEntered.receive();
  const w2 = spawn(async () => {
    try {
      await withLock(pClone3, "mutex-lock", async (_signal) => {
        log2.items.update((xs) => xs.push("h2:enter"));
        log2.items.update((xs) => xs.push("h2:exit"));
      });
    } catch (_e) {}
  });
  await w1;
  await w2;
  const order = log.items.update((xs) => xs.join(","));
  console.log("pg_mutex: " + order);

  // 4. Unlock in finally when fn throws
  let caughtMsg = "none";
  try {
    await withLock(pool, "throw-lock", async (_signal) => {
      throw new AppError("boom");
    });
  } catch (e) {
    if (e instanceof AppError) caughtMsg = e.message;
  }
  const afterThrow = await tryWithLock(pool, "throw-lock", async (_signal) => {
    return "ok";
  });
  console.log(
    "pg_throw: caught=" + caughtMsg + " after=" + (afterThrow ?? "null"),
  );

  // 5. Connection drop aborts fn's signal and discards dead connection
  const dropKey = String(advisoryLockKey("drop-lock"));
  const dropState = pg.state.clone();
  const dropAborted = await withLock(pool, "drop-lock", async (signal) => {
    // Force-close the server-side socket holding drop-lock.
    dropState.lock.update((s) => {
      const owner = s.holders.get(dropKey);
      if (owner !== null) {
        const st = s.streams.get(owner);
        if (st !== null) {
          st.shutdown();
        }
      }
    });
    try {
      await sleep(1000, signal.clone());
    } catch (_e) {
      // Expected AbortError when connection drops.
    }
    return signal.aborted;
  });
  const recovered = await withLock(pool, "drop-lock", async (_signal) => "ok");
  console.log(
    "pg_drop: aborted=" + String(dropAborted) + " recovered=" + recovered,
  );

  // 6. Unlock failure terminates/discards the connection instead of poisoning the pool
  const failKey = String(advisoryLockKey("fail-unlock-lock"));
  pg.state.lock.update((s) => {
    s.failUnlockKey = failKey.clone();
    s.terminatedCount = 0;
  });
  await withLock(pool, "fail-unlock-lock", async (_signal) => "ran");
  await sleep(30);
  const discarded = pg.state.lock.update((s) => s.terminatedCount > 0);
  pg.state.lock.update((s) => {
    s.failUnlockKey = "";
  });
  const afterFail = await withLock(
    pool,
    "fail-unlock-lock",
    async (_signal) => "ok",
  );
  console.log(
    "pg_unlock_fail: discarded=" +
      String(discarded) +
      " recovered=" +
      afterFail,
  );

  await pool.close();
}

async function testRedis(): Promise<void> throws
  | RedisError
  | RedisLockBusyError
  | IoError
  | AbortError
  | TypeError
  | AppError {
  const rd = await startFakeRedis();
  const client = createClient({
    url: "redis://127.0.0.1:" + String(rd.port),
    poolSize: 4,
  });

  // 1. Validation
  let emptyErr = "none";
  try {
    await withRedisLock(client, "", async (_s) => 1);
  } catch (e) {
    if (e instanceof TypeError) emptyErr = "TypeError";
  }
  let badRenewErr = "none";
  try {
    await withRedisLock(client, "x", async (_s) => 1, {
      ttlMs: 100,
      renewEveryMs: 100,
    });
  } catch (e) {
    if (e instanceof TypeError) badRenewErr = "TypeError";
  }
  console.log(
    "redis_validate: empty=" + emptyErr + " bad_renew=" + badRenewErr,
  );

  // 2. Basic acquire and safe release
  const basic = await withRedisLock(client, "r-basic", async (signal) => {
    return signal.aborted ? "bad" : "ok";
  });
  const keyAfter = await client.get("lock:r-basic");
  console.log(
    "redis_basic: res=" + basic + " key_after=" + (keyAfter ?? "null"),
  );

  // 3. Mutual exclusion: wait:false, tryWithRedisLock, and wait:true timeout
  const rEntered = new Channel<boolean>(1);
  const rRelease = new Channel<boolean>(1);
  const rEnteredTx = rEntered.clone();
  const rReleaseRx = rRelease.clone();
  const c1 = client.clone();
  const rHolder = spawn(async () => {
    try {
      await withRedisLock(c1, "r-busy", async (_s) => {
        await rEnteredTx.send(true);
        await rReleaseRx.receive();
      });
    } catch (_e) {}
  });
  await rEntered.receive();
  const tryNull = await tryWithRedisLock(client, "r-busy", async (_s) => 1);
  let busyErr = "none";
  try {
    await withRedisLock(client, "r-busy", async (_s) => 1, { wait: false });
  } catch (e) {
    if (e instanceof RedisLockBusyError) busyErr = e.name;
  }
  let timeoutErr = "none";
  try {
    await withRedisLock(client, "r-busy", async (_s) => 1, {
      wait: true,
      timeoutMs: 40,
      retryDelayMs: 10,
    });
  } catch (e) {
    if (e instanceof RedisLockBusyError) timeoutErr = e.name;
  }
  await rRelease.send(true);
  await rHolder;
  console.log(
    "redis_busy: try=" +
      (tryNull === null ? "null" : String(tryNull)) +
      " err=" +
      busyErr +
      " timeout=" +
      timeoutErr,
  );

  // 4. Wait and retry until holder releases
  const rlog = shared<LogShared>({ items: new Lock<string[]>([]) });
  const rwEntered = new Channel<boolean>(1);
  const rwEnteredTx = rwEntered.clone();
  const c2 = client.clone();
  const c3 = client.clone();
  const rl1 = rlog.clone();
  const rl2 = rlog.clone();
  const rw1 = spawn(async () => {
    try {
      await withRedisLock(c2, "r-wait", async (_s) => {
        rl1.items.update((xs) => xs.push("h1:enter"));
        await rwEnteredTx.send(true);
        await sleep(50);
        rl1.items.update((xs) => xs.push("h1:exit"));
      });
    } catch (_e) {}
  });
  await rwEntered.receive();
  const rw2 = spawn(async () => {
    try {
      await withRedisLock(
        c3,
        "r-wait",
        async (_s) => {
          rl2.items.update((xs) => xs.push("h2:enter"));
          rl2.items.update((xs) => xs.push("h2:exit"));
        },
        { wait: true, retryDelayMs: 10, timeoutMs: 2000 },
      );
    } catch (_e) {}
  });
  await rw1;
  await rw2;
  console.log("redis_wait: " + rlog.items.update((xs) => xs.join(",")));

  // 5. Automatic TTL renewal while fn runs
  rd.store.lock.update((s) => {
    s.renewCount = 0;
  });
  await withRedisLock(
    client,
    "r-renew",
    async (signal) => {
      await sleep(95, signal);
    },
    { ttlMs: 150, renewEveryMs: 25 },
  );
  const renewals = rd.store.lock.update((s) => s.renewCount);
  console.log("redis_renew: ok renewals>=2=" + String(renewals >= 2));

  // 6. Abort signal fired when renewal detects lost token; release never deletes other holder's key
  const thief = client.clone();
  const lostAborted = await withRedisLock(
    client,
    "r-lost",
    async (signal) => {
      // Simulate lock expiry + another server acquiring the key with a different token.
      await thief.set("lock:r-lost", "other-server-token", { PX: 5000 });
      try {
        await sleep(500, signal.clone());
      } catch (_e) {
        // Expected AbortError when renewal detects token mismatch.
      }
      return signal.aborted;
    },
    { ttlMs: 200, renewEveryMs: 20 },
  );
  const otherVal = await client.get("lock:r-lost");
  console.log(
    "redis_lost: aborted=" +
      String(lostAborted) +
      " other_intact=" +
      String(otherVal === "other-server-token"),
  );

  // 7. Release on throw
  let redisCaught = "none";
  try {
    await withRedisLock(client, "r-throw", async (_s) => {
      throw new AppError("redis-boom");
    });
  } catch (e) {
    if (e instanceof AppError) redisCaught = e.message;
  }
  const afterThrowKey = await client.get("lock:r-throw");
  console.log(
    "redis_throw: caught=" +
      redisCaught +
      " key_after=" +
      (afterThrowKey ?? "null"),
  );

  client.close();
}

async function main(): Promise<void> throws
  | PostgresError
  | LockBusyError
  | RedisError
  | RedisLockBusyError
  | IoError
  | AbortError
  | TypeError
  | AppError {
  await testPostgres();
  await testRedis();
}
