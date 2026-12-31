// OpenTelemetry client spans from fetch, std:postgres, std:mysql, std:redis, std:kafka and
// std:sqlite: child spans with semantic conventions when tracing is on, free when it is off,
// statements recorded without bound parameters, and no secrets or payloads in span attributes.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync } from "std:child_process";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, scratch, text } from "./support.fsh";

function compiledIr(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    return compile(cachedSession(), src, file);
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
    return "";
  }
}

function ran(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    build(cachedSession(), file, join(dir, name));
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
    return "";
  }
  const run = spawnSync("env", ["FISH_LEAKS=1", join(dir, name)]);
  assert(
    run.status === 0,
    `${name} exited ${run.status ?? -1}:\nstdout:\n${text(run.stdout)}\nstderr:\n${text(run.stderr)}`,
  );
  assert(
    !text(run.stderr).includes("fish: leaked"),
    `${name} leaked:\n${text(run.stderr)}`,
  );
  return text(run.stdout);
}

test(
  "untraced programs using std clients do not pull tracing runtime into IR",
  () => {
    const dir = scratch("fish-client-spans-ir-");
    try {
      const ir = compiledIr(
        dir,
        "untraced",
        `import { Database } from "std:sqlite";
import { createClient } from "std:redis";
import { Kafka } from "std:kafka";

async function main(): Promise<void> throws TypeError {
  const _c = createClient({ url: "redis://127.0.0.1:6379" });
  const _k = new Kafka({ brokers: ["127.0.0.1:9092"] });
  try {
    const db = await Database.open(":memory:");
    await db.run("SELECT 1");
    const _r = await fetch("http://127.0.0.1:1/");
  } catch (_e) {}
}
`,
      );
      assert(
        !ir.includes('@"fsh.__traceFinish'),
        "untraced program should not include __traceFinish",
      );
      assert(
        !ir.includes('@"fsh.__traceBegin'),
        "untraced program should not include __traceBegin",
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "tracing off: fetch and sqlite record zero spans and do not leak",
  () => {
    const dir = scratch("fish-client-spans-off-");
    try {
      const out = ran(
        dir,
        "off",
        `import { configureTracing, span, takeSpans } from "std:trace";
import { Database } from "std:sqlite";

async function main(): Promise<void> throws IoError | AbortError {
  configureTracing({ exporter: "none" });
  const ready = shared({ port: new Atomic(0), sawTp: new Atomic(0) });
  const sReady = ready.clone();
  const hReady = ready.clone();
  const srv = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        sReady.port.store(info.port);
      },
    },
    async (req: Request) => {
      if (req.headers.has("traceparent")) hReady.sawTp.store(1);
      return new Response("pong");
    },
  );
  while (ready.port.load() === 0) await sleep(1);
  {
    using _s = span("ignored");
    const res = await fetch("http://127.0.0.1:" + String(ready.port.load()) + "/ping");
    assert(res.status === 200, "fetch status");
    assert((await res.text()) === "pong", "fetch body");
    try {
      const db = await Database.open(":memory:");
      await db.run("CREATE TABLE t (n INTEGER)");
      await db.run("INSERT INTO t VALUES (?)", [42]);
    } catch (e) {
      assert(false, e.message);
    }
  }
  srv.stop();
  await srv.finished;
  assert(ready.sawTp.load() === 0, "should not inject traceparent when tracing is off");
  assert(takeSpans().length === 0, "should record zero spans when tracing is off");
  console.log("ok-off");
}
`,
      );
      assert(out.trim() === "ok-off", `unexpected stdout: ${out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "tracing on: fetch emits OTel HTTP client span, handles traceparent and 5xx",
  () => {
    const dir = scratch("fish-client-spans-fetch-");
    try {
      const out = ran(
        dir,
        "fetch_spans",
        `import { configureTracing, span, takeSpans } from "std:trace";

async function main(): Promise<void> throws IoError | AbortError {
  configureTracing({ exporter: "memory" });
  const ready = shared({ port: new Atomic(0) });
  const sReady = ready.clone();
  const srv = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        sReady.port.store(info.port);
      },
    },
    async (req: Request) => {
      const tp = req.headers.get("traceparent") ?? "";
      return new Response(tp, { status: req.path === "/err" ? 500 : 200 });
    },
  );
  while (ready.port.load() === 0) await sleep(1);
  const port = ready.port.load();
  const base = "http://127.0.0.1:" + String(port);
  const customTp = "00-11111111111111111111111111111111-2222222222222222-01";
  let rootId = "";
  let rootTraceId = "";
  let echoedTp = "";
  let echoedCustom = "";
  {
    using root = span("root");
    rootId = root.spanId;
    rootTraceId = root.traceId;
    const ok = await fetch(base + "/ok");
    assert(ok.status === 200, "ok status");
    echoedTp = await ok.text();

    let hdrs = new Headers();
    hdrs.set("traceparent", customTp);
    const preserved = await fetch(base + "/ok", { headers: hdrs });
    assert(preserved.status === 200, "preserved status");
    echoedCustom = await preserved.text();

    const err = await fetch(base + "/err");
    assert(err.status === 500, "err status");
    await err.text();

    const withQuery = await fetch(base + "/users?email=a@b.com");
    assert(withQuery.status === 200, "query status");
    await withQuery.text();

    let rejectedCreds = false;
    try {
      const _bad = await fetch("http://user:secret@127.0.0.1:" + String(port) + "/users?email=a@b.com");
    } catch (_e) {
      rejectedCreds = true;
    }
    assert(rejectedCreds, "fetch should reject userinfo URL");
  }
  srv.stop();
  await srv.finished;

  const spans = takeSpans();
  assert(spans.length === 5, "expected 5 spans, got " + String(spans.length));
  const okSpan = spans[1].clone();
  assert(okSpan.name === "GET", "okSpan name: " + okSpan.name);
  assert(okSpan.kind === 3, "okSpan kind");
  assert(okSpan.parentSpanId === rootId, "okSpan parent");
  assert(okSpan.attributes.get("http.request.method") === "GET", "method attr");
  assert(okSpan.attributes.get("url.full") === base + "/ok", "url.full attr");
  assert(okSpan.attributes.get("server.address") === "127.0.0.1", "server.address attr");
  assert(okSpan.attributes.get("server.port") === String(port), "server.port attr");
  assert(okSpan.attributes.get("http.response.status_code") === "200", "status attr");
  assert(
    echoedTp === "00-" + rootTraceId + "-" + okSpan.spanId + "-01",
    "traceparent mismatch: " + echoedTp,
  );
  assert(echoedCustom === customTp, "custom traceparent should be preserved: " + echoedCustom);

  const errSpan = spans[3].clone();
  assert(errSpan.attributes.get("http.response.status_code") === "500", "500 status attr");
  assert(errSpan.attributes.get("error.type") === "500", "500 error.type attr");

  const querySpan = spans[4].clone();
  assert(
    querySpan.attributes.get("url.full") === base + "/users?email=a@b.com",
    "query with @ should be preserved: " + (querySpan.attributes.get("url.full") ?? ""),
  );
  for (const s of spans) {
    for (const [_k, v] of s.attributes) {
      assert(!v.includes("secret"), "credential leaked in attr: " + v);
    }
  }
  console.log("ok-fetch");
}
`,
      );
      assert(out.trim() === "ok-fetch", `unexpected stdout: ${out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "tracing on: sqlite emits OTel DB spans without bound parameter values",
  () => {
    const dir = scratch("fish-client-spans-sqlite-");
    try {
      const out = ran(
        dir,
        "sqlite_spans",
        `import { configureTracing, span, takeSpans } from "std:trace";
import { Database, SqliteError, RowError } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  configureTracing({ exporter: "memory" });
  const db = await Database.open(":memory:");
  let rootId = "";
  {
    using root = span("root");
    rootId = root.spanId;
    await db.exec("CREATE TABLE secrets (id INTEGER, token TEXT)");
    await db.run("INSERT INTO secrets VALUES (?, ?)", [1, "SQLITE_SUPER_SECRET_TOKEN"]);
    const rows = await db.query<{ id: i64; token: string }>(
      "SELECT id, token FROM secrets WHERE token = ?",
      ["SQLITE_SUPER_SECRET_TOKEN"],
    );
    assert(rows.length === 1, "expected 1 row");
    const st = await db.prepare("UPDATE secrets SET token = ? WHERE id = ?");
    await st.run(["ANOTHER_SECRET_999", 1]);
    const r1 = await db.query<{ n: i64 }>("-- load user\\nSELECT 1 AS n");
    assert(r1.length === 1 && r1[0]!.n === 1, "line comment select");
    const r2 = await db.query<{ n: i64 }>("/*user=alice*/SELECT 1 AS n");
    assert(r2.length === 1 && r2[0]!.n === 1, "block comment select");
    await db.exec("BEGIN; COMMIT;");
  }
  const spans = takeSpans();
  assert(spans.length === 8, "expected 8 spans, got " + String(spans.length));
  const wantOps = ["CREATE", "INSERT", "SELECT", "UPDATE", "SELECT", "SELECT", "BEGIN"];
  for (let i: usize = 0; i < wantOps.length; i++) {
    const s = spans[i + 1].clone();
    assert(s.name === wantOps[i], "span name: " + s.name);
    assert(s.kind === 3, "span kind");
    assert(s.parentSpanId === rootId, "span parent");
    assert(s.attributes.get("db.system") === "sqlite", "db.system");
    assert(s.attributes.get("db.operation.name") === wantOps[i], "db.operation.name: " + (s.attributes.get("db.operation.name") ?? ""));
    assert((s.attributes.get("db.query.text") ?? "").length > 0, "db.query.text present");
  }
  for (const s of spans) {
    assert(!s.name.includes("SQLITE_SUPER_SECRET_TOKEN"), "secret in name");
    assert(!s.name.includes("alice"), "comment leaked into span name: " + s.name);
    for (const [k, v] of s.attributes) {
      assert(!v.includes("SQLITE_SUPER_SECRET_TOKEN"), "secret param leaked: " + v);
      assert(!v.includes("ANOTHER_SECRET_999"), "prepared param leaked: " + v);
      if (k === "db.operation.name")
        assert(!v.includes("alice") && !v.includes(";"), "dirty db.operation.name: " + v);
    }
  }
  console.log("ok-sqlite");
}
`,
      );
      assert(out.trim() === "ok-sqlite", `unexpected stdout: ${out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "tracing on: redis emits OTel DB spans with command name only and never keys or values",
  () => {
    const dir = scratch("fish-client-spans-redis-");
    try {
      const out = ran(
        dir,
        "redis_spans",
        `import { configureTracing, span, takeSpans } from "std:trace";
import { createClient, RedisError } from "std:redis";

async function mockRedis(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    let count = 0;
    while (count < 2) {
      const chunk = await conn.read(4096);
      if (chunk.length === 0) return;
      count += 1;
      if (count === 1) await conn.write(new TextEncoder().encode("+OK\\r\\n"));
      else await conn.write(new TextEncoder().encode("$5\\r\\nhello\\r\\n"));
    }
  } catch (_e) {}
}

async function main(): Promise<void> throws RedisError | IoError | AbortError | TypeError {
  configureTracing({ exporter: "memory" });
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(mockRedis(listener));
  const client = createClient({ url: "redis://127.0.0.1:" + String(port) });
  let rootId = "";
  {
    using root = span("root");
    rootId = root.spanId;
    const setRes = await client.set("user:secret_key", "REDIS_SECRET_PASSWORD");
    assert(setRes === "OK", "redis set");
    const getRes = await client.get("user:secret_key");
    assert(getRes === "hello", "redis get");
  }
  client.close();
  const spans = takeSpans();
  assert(spans.length === 3, "expected 3 spans, got " + String(spans.length));
  const setSpan = spans[1].clone();
  assert(setSpan.name === "SET", "setSpan name: " + setSpan.name);
  assert(setSpan.kind === 3, "setSpan kind");
  assert(setSpan.parentSpanId === rootId, "setSpan parent");
  assert(setSpan.attributes.get("db.system") === "redis", "setSpan db.system");
  assert(setSpan.attributes.get("db.operation.name") === "SET", "setSpan db.operation.name");
  assert(setSpan.attributes.get("db.query.text") === null, "redis must not set db.query.text");

  const getSpan = spans[2].clone();
  assert(getSpan.name === "GET", "getSpan name: " + getSpan.name);
  assert(getSpan.kind === 3, "getSpan kind");
  assert(getSpan.parentSpanId === rootId, "getSpan parent");
  assert(getSpan.attributes.get("db.system") === "redis", "getSpan db.system");
  assert(getSpan.attributes.get("db.operation.name") === "GET", "getSpan db.operation.name");

  for (const s of spans) {
    assert(!s.name.includes("secret_key") && !s.name.includes("REDIS_SECRET_PASSWORD"), "secret in name");
    for (const [_k, v] of s.attributes) {
      assert(!v.includes("secret_key"), "redis key leaked: " + v);
      assert(!v.includes("REDIS_SECRET_PASSWORD"), "redis value leaked: " + v);
    }
  }
  console.log("ok-redis");
}
`,
      );
      assert(out.trim() === "ok-redis", `unexpected stdout: ${out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "tracing on: postgres, mysql and kafka emit OTel spans without parameter values or payloads",
  () => {
    const dir = scratch("fish-client-spans-pg-mysql-kafka-");
    try {
      const out = ran(
        dir,
        "pg_mysql_kafka",
        `import { configureTracing, span, takeSpans } from "std:trace";
import { Pool as PgPool, PostgresError } from "std:postgres";
import { Pool as MysqlPool, MysqlError } from "std:mysql";
import { Kafka } from "std:kafka";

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

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function msgLen(b: Ref<u8[]>, at: usize): usize {
  return (
    ((b[at] as i64) << 24) |
    ((b[at + 1] as i64) << 16) |
    ((b[at + 2] as i64) << 8) |
    (b[at + 3] as i64)
  ) as usize;
}

async function mockPostgres(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    let got: u8[] = [];
    let started = false;
    while (true) {
      const more = await conn.read(65536);
      if (more.length === 0) return;
      for (const b of more) got.push(b);
      let at: usize = 0;
      let reply: u8[] = [];
      while (true) {
        if (!started) {
          if (got.length < 4 || got.length < msgLen(got, 0)) break;
          at = msgLen(got, 0);
          started = true;
          for (const b of pgMessage(82, [0, 0, 0, 0])) reply.push(b);
          for (const b of pgMessage(90, [73])) reply.push(b);
          continue;
        }
        if (got.length < at + 5 || got.length < at + 1 + msgLen(got, at + 1)) break;
        const kind = got[at];
        const end = at + 1 + msgLen(got, at + 1);
        if (kind === 83) {
          for (const b of pgMessage(67, cstring("INSERT 0 1"))) reply.push(b);
          for (const b of pgMessage(90, [73])) reply.push(b);
        }
        at = end;
      }
      got.splice(0, at as i64);
      if (reply.length > 0) await conn.write(reply);
    }
  } catch (_e) {}
}

function le(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = 0; i < width; i++) out.push(((n >> (8 * i)) & 255) as u8);
  return out;
}

function addBytes(out: Mut<u8[]>, more: Ref<u8[]>): void {
  for (const b of more) out.push(b);
}

function mysqlPacket(seq: i64, body: Ref<u8[]>): u8[] {
  let out = le(body.length as i64, 3);
  out.push(seq as u8);
  addBytes(out, body);
  return out;
}

function mysqlGreeting(): u8[] {
  const caps: i64 = 0x00000200 | 0x00008000 | 0x00080000 | 0x00200000;
  let body: u8[] = [10 as u8];
  addBytes(body, new TextEncoder().encode("8.0.0-fake"));
  body.push(0 as u8);
  addBytes(body, le(1, 4));
  for (let i: i64 = 0; i < 8; i++) body.push((65 + i) as u8);
  body.push(0 as u8);
  addBytes(body, le(caps & 0xffff, 2));
  body.push(45 as u8);
  addBytes(body, le(2, 2));
  addBytes(body, le((caps >> 16) & 0xffff, 2));
  body.push(21 as u8);
  for (let i: i64 = 0; i < 10; i++) body.push(0 as u8);
  for (let i: i64 = 0; i < 12; i++) body.push((73 + i) as u8);
  body.push(0 as u8);
  addBytes(body, new TextEncoder().encode("mysql_native_password"));
  body.push(0 as u8);
  return mysqlPacket(0, body);
}

async function mockMysql(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    await conn.write(mysqlGreeting());
    const _auth = await conn.read(4096);
    await conn.write(mysqlPacket(2, [0, 0, 0, 2, 0, 0, 0]));
    const _query = await conn.read(4096);
    await conn.write(mysqlPacket(1, [0, 1, 0, 2, 0, 0, 0]));
    const _quit = await conn.read(4096, AbortSignal.timeout(500));
  } catch (_e) {}
}

async function main(): Promise<void> throws PostgresError | MysqlError | IoError | AbortError | TypeError {
  configureTracing({ exporter: "memory" });

  const pgListener = await TcpListener.bind("127.0.0.1", 0);
  const pgUrl = "postgres://test@127.0.0.1:" + String(pgListener.port) + "/test";
  spawn(mockPostgres(pgListener));
  const pgPool = await PgPool.connect(pgUrl);

  const myListener = await TcpListener.bind("127.0.0.1", 0);
  const myUrl = "mysql://u:p@127.0.0.1:" + String(myListener.port) + "/db?ssl-mode=DISABLED";
  spawn(mockMysql(myListener));
  const myPool = await MysqlPool.connect(myUrl);

  const kafka = new Kafka({ brokers: ["127.0.0.1:1"] });
  const producer = kafka.producer();

  let rootId = "";
  {
    using root = span("root");
    rootId = root.spanId;

    const n = await pgPool.execute("INSERT INTO secrets VALUES ($1)", ["PG_SECRET_PARAM"]);
    assert(n === 1, "pg execute count");

    await myPool.exec("DELETE FROM sessions WHERE id = 1");

    try {
      await producer.send({
        topic: "orders",
        messages: [{ key: "KAFKA_SECRET_KEY", value: "KAFKA_SECRET_PAYLOAD" }],
      });
    } catch (_e) {}
  }
  await pgPool.close();
  await myPool.close();

  const spans = takeSpans();
  assert(spans.length === 4, "expected 4 spans, got " + String(spans.length));

  const pgSpan = spans[1].clone();
  assert(pgSpan.name === "INSERT", "pg name: " + pgSpan.name);
  assert(pgSpan.kind === 3, "pg kind");
  assert(pgSpan.parentSpanId === rootId, "pg parent");
  assert(pgSpan.attributes.get("db.system") === "postgresql", "pg db.system");
  assert(pgSpan.attributes.get("db.operation.name") === "INSERT", "pg db.operation.name");
  assert(pgSpan.attributes.get("db.query.text") === "INSERT INTO secrets VALUES ($1)", "pg query");

  const mySpan = spans[2].clone();
  assert(mySpan.name === "DELETE", "mysql name: " + mySpan.name);
  assert(mySpan.kind === 3, "mysql kind");
  assert(mySpan.parentSpanId === rootId, "mysql parent");
  assert(mySpan.attributes.get("db.system") === "mysql", "mysql db.system");
  assert(mySpan.attributes.get("db.operation.name") === "DELETE", "mysql db.operation.name");
  assert(
    mySpan.attributes.get("db.query.text") === "DELETE FROM sessions WHERE id = 1",
    "mysql query",
  );

  const pubSpan = spans[3].clone();
  assert(pubSpan.name === "publish orders", "kafka publish name: " + pubSpan.name);
  assert(pubSpan.kind === 4, "kafka publish kind");
  assert(pubSpan.parentSpanId === rootId, "kafka publish parent");
  assert(pubSpan.attributes.get("messaging.system") === "kafka", "kafka pub system");
  assert(pubSpan.attributes.get("messaging.operation.type") === "publish", "kafka pub op");
  assert(pubSpan.attributes.get("messaging.destination.name") === "orders", "kafka pub dest");

  for (const s of spans) {
    assert(
      !s.name.includes("PG_SECRET_PARAM") &&
        !s.name.includes("KAFKA_SECRET_KEY") &&
        !s.name.includes("KAFKA_SECRET_PAYLOAD"),
      "secret leaked in span name",
    );
    for (const [_k, v] of s.attributes) {
      assert(!v.includes("PG_SECRET_PARAM"), "pg param leaked: " + v);
      assert(!v.includes("KAFKA_SECRET_KEY"), "kafka key leaked: " + v);
      assert(!v.includes("KAFKA_SECRET_PAYLOAD"), "kafka payload leaked: " + v);
    }
  }
  console.log("ok-pg-mysql-kafka");
}
`,
      );
      assert(out.trim() === "ok-pg-mysql-kafka", `unexpected stdout: ${out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "userinfo stripping removes user:secret@ while preserving ?email=a@b.com",
  () => {
    const dir = scratch("fish-client-spans-userinfo-");
    try {
      let spansSrc = "";
      try {
        spansSrc = readFileSync("../../src/std/trace-spans.fsh", "utf8");
      } catch (e) {
        assert(false, `can't read trace-spans.fsh: ${e.message}`);
      }
      const start = spansSrc.indexOf("function __traceStripUserinfo(");
      const end = spansSrc.indexOf("// fetch's client span", start);
      assert(start >= 0 && end > start, "could not locate __traceStripUserinfo");
      const fnSrc = spansSrc
        .slice(start, end)
        .replace("__traceStripUserinfo", "traceStripUserinfo");
      const out = ran(
        dir,
        "userinfo",
        `${fnSrc}
function main(): void {
  assert(
    traceStripUserinfo("http://user:secret@127.0.0.1:8080/users?email=a@b.com") ===
      "http://127.0.0.1:8080/users?email=a@b.com",
    "strip user:secret@ while keeping query @",
  );
  assert(
    traceStripUserinfo("http://127.0.0.1:8080/users?email=a@b.com") ===
      "http://127.0.0.1:8080/users?email=a@b.com",
    "no userinfo unchanged",
  );
  assert(
    traceStripUserinfo("https://u:p@w@api.example.com:8443/v1") ===
      "https://api.example.com:8443/v1",
    "password with @ stripped",
  );
  console.log("ok-userinfo");
}
`,
      );
      assert(out.trim() === "ok-userinfo", `unexpected stdout: ${out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
