// case: log_levels
// expect: done
// std:log writes to stderr only, with fields or without, at every level.
import * as log from "std:log";
type Hit = { user: string; n: i64 };
function main() {
  log.debug("hidden");
  log.info("started");
  log.warn("slow", { ms: 12 });
  const hit: Hit = { user: "ann", n: 2 };
  log.error("failed", hit);
  console.log("done");
}
// case: log_request_id
// expect: 200 abc-1
// expect: 200 16
// serve takes a request's x-request-id, or makes one of 16 hex digits, and echoes it.
import * as log from "std:log";
async function get(port: i64, id: string | null): Promise<void> throws IoError | AbortError {
  let headers = new Headers();
  if (id !== null) headers.set("x-request-id", id);
  const res = await fetch("http://127.0.0.1:" + String(port) + "/", { headers });
  const echoed = res.headers.get("x-request-id") ?? "";
  console.log(res.status, id !== null ? echoed : String(echoed.length));
}
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("/", async (_req) => {
    await sleep(1);
    log.info("served");
    return new Response("ok");
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  await get(port, "abc-1");
  await get(port, null);
}
// case: log_filter_directives
// env: FISH_LOG=warn,db=debug,noisy=off,http,cache=loud
// expect: "" warn error
// expect: "db" debug info warn error
// expect: "db.pool" debug info warn error
// expect: "dbx" warn error
// expect: "http" debug info warn error
// expect: "noisy"
// expect: "cache" warn error
// A bare level is the default, module=level a module's own and its dotted children's, a bare
// module turns all its levels on, and a directive with an unknown level is ignored.
import { enabled, type LogLevel } from "std:log";
function main() {
  const levels: LogLevel[] = ["debug", "info", "warn", "error"];
  for (const m of ["", "db", "db.pool", "dbx", "http", "noisy", "cache"]) {
    let on: string[] = [];
    for (const l of levels) if (enabled(l, m)) on.push(l);
    console.log(on.length > 0 ? `${JSON.stringify(m)} ${on.join(" ")}` : JSON.stringify(m));
  }
}
// case: log_module_lines
// expect: {"level":"debug","module":"db","msg":"query","ms":3}
// expect: {"level":"error","module":"db.pool","msg":"lost","user":"ann","n":2}
// expect: {"level":"info","msg":"top"}
// expect: {"level":"warn","msg":"list","fields":[1,2]}
// The program runs itself with FISH_LOG=info,db=debug and prints the entries it wrote, without
// their timestamps: db's debug entry is written, the default's isn't.
import { debug, info, logger, warn } from "std:log";
import { spawnSync } from "node:child_process";
type Hit = { user: string; n: i64 };
async function main(): Promise<void> {
  if (process.argv.length > 2) {
    const db = logger("db");
    db.debug("query", { ms: 3 });
    const hit: Hit = { user: "ann", n: 2 };
    logger("db.pool").error("lost", hit);
    info("top");
    debug("hidden");
    warn("list", [1, 2]);
    return;
  }
  const me = process.execPath;
  const stderr = await spawnBlocking(() => new TextDecoder().decode(spawnSync("sh", ["-c", "FISH_LOG=info,db=debug exec \"$0\" child", me]).stderr));
  for (const line of stderr.trimEnd().split("\n")) console.log(line.replace(/^\{"ts":"[^"]*",/, "{"));
}
// case: log_request_sampling
// expect: no FISH_LOG: 0 lines
// expect: http=debug: GET / 200, GET /fail 500
// expect: http=debug, sampled to 0: GET /fail 500
// serve logs each request at debug under "http", so only FISH_LOG turns it on; FISH_LOG_SAMPLE
// keeps that share of them, and every 5xx. Only a program importing std:log has that log.
import { spawnSync } from "node:child_process";
import { debug } from "std:log";
async function get(port: i64, path: string): Promise<void> throws IoError | AbortError {
  const res = await fetch("http://127.0.0.1:" + String(port) + path);
  await res.text();
}
async function child(): Promise<void> throws IoError | AbortError {
  // Off at every FISH_LOG this runs with, so it adds no line.
  debug("child starting");
  let app = new Router();
  app.get("/", async (_req) => new Response("ok"));
  app.get("/fail", async (_req) => new Response("no", { status: 500 }));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  await get(found.port.load(), "/");
  await get(found.port.load(), "/fail");
}
async function main(): Promise<void> throws IoError | AbortError {
  if (process.argv.length > 2) {
    await child();
    return;
  }
  const runs: [string, string][] = [["no FISH_LOG", "exec \"$0\" child"], ["http=debug", "FISH_LOG=http=debug exec \"$0\" child"], ["http=debug, sampled to 0", "FISH_LOG=http=debug FISH_LOG_SAMPLE=0 exec \"$0\" child"]];
  for (const [what, command] of runs) {
    const me = process.execPath;
    const stderr = await spawnBlocking(() => new TextDecoder().decode(spawnSync("sh", ["-c", command, me]).stderr));
    let seen: string[] = [];
    for (const line of stderr.split("\n")) {
      const m = line.match(/"module":"http","msg":"request","requestId":"[^"]+","method":"(\w+)","path":"([^"]+)","status":(\d+),"durationMs":[0-9.]+,"cpuMs":[0-9.]+,"allocations":\d+,"allocatedBytes":\d+,"tasks":\d+\}$/);
      if (m !== null) seen.push(m[1]! + " " + m[2]! + " " + m[3]!);
    }
    console.log(what + ": " + (seen.length === 0 ? "0 lines" : seen.join(", ")));
  }
}
