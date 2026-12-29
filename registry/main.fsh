// The package registry's server: publishing with a token, search, package info, downloads with
// counts and yanking, and the index fishc reads, served over HTTP as `sparse+<url>/index`.
// Metadata is kept in SQLite; archives are files in a directory, or objects in an S3 bucket.
//
//   registry token <owner>   prints a new publish token for owner, kept only as its hash
//   registry verify          packs each version waiting on verification again from its source
//   registry                 serves on REGISTRY_HOST (127.0.0.1) and REGISTRY_PORT (8080), with
//                            /healthz and /readyz for probes and /metrics for Prometheus
//
// REGISTRY_DB names the SQLite file (registry.db) and REGISTRY_ARCHIVES the archive directory
// (archives). REGISTRY_S3_BUCKET, when set, keeps archives in that bucket instead, with the
// credentials std:s3 reads from the environment. REGISTRY_URL is the base clients reach the
// server at, for the index's download URLs; the request's own host when unset.
//
// A version published with a `fish-source: <git url>#<commit>` header waits as `pending` until
// `registry verify`, run on a schedule or beside the server, clones that commit and packs it with
// `fishc publish --dry-run` (REGISTRY_FISHC, else fishc on PATH), which runs none of the package's
// code. The same sha256 makes it `verified`, anything else `failed`; one with no source stays
// `unverified`. A source on this machine's disk is refused unless REGISTRY_LOCAL_SOURCES is 1.
import { Database, RowError, SqliteError, type SqlValue } from "sqlite";
import { hash, randomUUID } from "crypto";
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "fs";
import { readFile, writeFile } from "fs/promises";
import { S3Client } from "std:s3";
import * as log from "std:log";
import { health } from "std:health";
import { metricsHandler } from "std:metrics";
import { tmpdir } from "os";
import { dirname, join } from "path";
import { firstLine, git, gitWith } from "../src/git.fsh";

// What every handler is given: the database and where archives go.
// A class, since the router hands each request a clone of its state, and a Database is cloned only
// by its own 'clone()'.
class Registry {
  db: Database;
  archives: string;
  bucket: string;
  base: string;

  constructor(db: Database, archives: string, bucket: string, base: string) {
    this.db = db;
    this.archives = archives;
    this.bucket = bucket;
    this.base = base;
  }

  clone(): Registry {
    return new Registry(this.db.clone(), this.archives.clone(), this.bucket.clone(), this.base.clone());
  }
}

type PackageRow = { name: string; owner: string };
type VersionRow = { version: string; sha256: string; dependencies: string; unsafe: i64; yanked: i64; downloads: i64; published: string; source: string | null; verification: string; detail: string | null };
type Pending = { name: string; version: string; sha256: string; source: string };
type Found = { name: string; downloads: i64; latest: string | null };

// The largest archive taken, as a build accepts.
const MAX_ARCHIVE: i64 = 64 * 1024 * 1024;

// A refusal a client caused, or a failure it is told of without its detail, as a JSON body.
class ApiError extends Error implements IntoResponse {
  status: i64;
  constructor(status: i64, message: string) {
    super(message);
    this.status = status;
  }
  intoResponse(): Response {
    return Response.json({ error: this.message }, { status: this.status });
  }
}

function env(name: string, fallback: string): string {
  const set = process.env[name];
  return set === null || set === "" ? fallback : set;
}

function validName(name: string): boolean {
  return /^[a-z][a-z0-9-]{0,63}$/.test(name);
}

// A semantic version written plainly, as the index keeps them.
function validVersion(version: string): boolean {
  return /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?$/.test(version) && version.length <= 64;
}

// A git URL and the full hash of a commit, as `fishc publish` declares a release's source.
function validSource(source: string): boolean {
  return /^[^\s#-][^\s#]{0,511}#([0-9a-f]{40}|[0-9a-f]{64})$/.test(source);
}

// The database's failures are logged with what they said and reach the client as a bare 500.
async function rows<T>(db: Ref<Database>, sql: string, params: SqlValue[]): Promise<T[]> throws ApiError {
  try {
    return await db.query<T>(sql, params);
  } catch (e) {
    log.error("database query failed", { sql, message: e.message });
    throw new ApiError(500, "internal error");
  }
}

async function row<T>(db: Ref<Database>, sql: string, params: SqlValue[]): Promise<T | null> throws ApiError {
  try {
    return await db.queryOne<T>(sql, params);
  } catch (e) {
    log.error("database query failed", { sql, message: e.message });
    throw new ApiError(500, "internal error");
  }
}

async function exec(db: Ref<Database>, sql: string, params: SqlValue[]): Promise<i64> throws ApiError {
  try {
    const done = await db.run(sql, params);
    return done.changes;
  } catch (e) {
    log.error("database write failed", { sql, message: e.message });
    throw new ApiError(500, "internal error");
  }
}

async function schema(db: Ref<Database>): Promise<void> throws SqliteError | RowError {
  await db.run("create table if not exists tokens (hash text primary key, owner text not null)");
  await db.run("create table if not exists packages (name text primary key, owner text not null)");
  await db.run("create table if not exists versions (name text not null, version text not null, sha256 text not null, dependencies text not null, unsafe integer not null, yanked integer not null default 0, downloads integer not null default 0, published text not null, primary key (name, version))");
  // Databases made before versions recorded their source gain the columns, every version unverified.
  const columns = await db.query<{ name: string }>("select name from pragma_table_info('versions')");
  if (!columns.some((c) => c.name === "source")) {
    await db.run("alter table versions add column source text");
    await db.run("alter table versions add column verification text not null default 'unverified'");
    await db.run("alter table versions add column detail text");
  }
}

// The owner a request's bearer token belongs to.
async function owner(req: Ref<Request>, state: Ref<Registry>): Promise<string> throws ApiError {
  const given = req.headers.get("authorization") ?? "";
  if (!given.startsWith("Bearer ")) throw new ApiError(401, "send a token as 'authorization: Bearer <token>'");
  const found = await row<{ owner: string }>(state.db, "select owner from tokens where hash = ?", [hash("sha256", given.slice(7))]);
  if (found === null) throw new ApiError(401, "the token isn't one this registry gave");
  return found.owner;
}

// The owner may change a package's versions; anyone else is refused.
async function owned(req: Ref<Request>, state: Ref<Registry>, name: string): Promise<void> throws ApiError {
  const who = await owner(req, state);
  const pkg = await row<PackageRow>(state.db, "select name, owner from packages where name = ?", [name]);
  if (pkg === null) throw new ApiError(404, "no package '" + name + "'");
  if (pkg.owner !== who) throw new ApiError(403, "'" + name + "' belongs to another owner");
}

function key(name: string, version: string): string {
  return name + "@" + version + ".tar.gz";
}

async function store(state: Ref<Registry>, name: string, version: string, archive: u8[]): Promise<void> throws ApiError {
  try {
    if (state.bucket !== "") {
      const client = new S3Client({ bucket: state.bucket });
      await client.write(key(name, version), archive);
    } else await writeFile(state.archives + "/" + key(name, version), archive);
  } catch (e) {
    log.error("storing an archive failed", { name, version, message: e.message });
    throw new ApiError(500, "internal error");
  }
}

async function fetched(state: Ref<Registry>, name: string, version: string): Promise<u8[]> throws ApiError {
  try {
    if (state.bucket !== "") {
      const file = new S3Client({ bucket: state.bucket }).file(key(name, version));
      return await file.bytes();
    }
    return await readFile(state.archives + "/" + key(name, version));
  } catch (e) {
    log.error("reading an archive failed", { name, version, message: e.message });
    throw new ApiError(500, "internal error");
  }
}

function urlOf(req: Ref<Request>): URL throws ApiError {
  try {
    return new URL(req.url);
  } catch (_e) {
    throw new ApiError(400, "the request's URL doesn't parse");
  }
}

// The index's settings: where each version's archive is downloaded from.
async function config(req: Request, state: Registry): Promise<Response> throws ApiError {
  const base = state.base !== "" ? state.base : urlOf(req).origin;
  return Response.json({ dl: base + "/api/v1/packages/{name}/{version}/download" });
}

// A package's index file: one JSON line per version, oldest first, as fishc reads them.
async function indexFile(req: Request, state: Registry): Promise<Response> throws ApiError {
  const name = req.param("name");
  if (!validName(name) || req.param("prefix") !== name.slice(0, 2)) throw new ApiError(404, "no such index file");
  const versions = await rows<VersionRow>(state.db, "select * from versions where name = ? order by rowid", [name]);
  if (versions.length === 0) throw new ApiError(404, "no package '" + name + "'");
  let text = "";
  for (const v of versions) {
    text += "{\"name\":" + JSON.stringify(name) + ",\"version\":" + JSON.stringify(v.version) + ",\"dependencies\":" + v.dependencies + ",\"sha256\":\"" + v.sha256 + "\",\"yanked\":" + (v.yanked === 1 ? "true" : "false") + ",\"unsafe\":" + (v.unsafe === 1 ? "true" : "false") + (v.verification === "verified" ? ",\"verified\":true" : "") + "}\n";
  }
  return new Response(text);
}

// A release: the archive as the body, its dependencies and whether it uses unsafe as headers.
// The first to publish a name owns it.
async function publish(req: Request, state: Registry): Promise<Response> throws ApiError {
  const name = req.param("name");
  const version = req.param("version");
  if (!validName(name)) throw new ApiError(400, "'" + name + "' isn't a package name: lowercase letters, digits and '-', starting with a letter, at most 64 characters");
  if (!validVersion(version)) throw new ApiError(400, "'" + version + "' isn't a semantic version written plainly, as in 1.2.0");
  const who = await owner(req, state);
  let dependencies: { [name: string]: string };
  try {
    dependencies = JSON.parse<{ [name: string]: string }>(req.headers.get("fish-dependencies") ?? "{}");
  } catch (_e) {
    throw new ApiError(400, "fish-dependencies isn't a JSON object of names and version ranges");
  }
  const source = req.headers.get("fish-source");
  if (source !== null && !validSource(source)) throw new ApiError(400, "fish-source isn't '<git url>#<commit>', with the commit's full hash");
  for (const [dep, range] of Object.entries(dependencies)) {
    if (!validName(dep) || range.length === 0 || range.length > 128 || /["\\\n\r]/.test(range)) throw new ApiError(400, "the dependency '" + dep + "' isn't a name with a version range");
  }
  const archive = await req.bytes();
  if (archive.length < 2 || archive[0] !== 31 || archive[1] !== 139) throw new ApiError(400, "the body isn't a gzipped archive");
  if ((archive.length as i64) > MAX_ARCHIVE) throw new ApiError(413, "the archive is larger than 64 MiB");
  const pkg = await row<PackageRow>(state.db, "select name, owner from packages where name = ?", [name]);
  if (pkg !== null && pkg.owner !== who) throw new ApiError(403, "'" + name + "' belongs to another owner");
  const had = await row<{ version: string }>(state.db, "select version from versions where name = ? and version = ?", [name, version]);
  if (had !== null) throw new ApiError(409, name + " " + version + " is already published; raise the version to publish again");
  const sum = hash("sha256", archive.clone());
  // The archive is stored first, so a version listed always has one.
  await store(state, name, version, archive);
  const unsafe = req.headers.get("fish-unsafe") === "true";
  try {
    await using tx = await state.db.begin();
    await tx.run("insert or ignore into packages (name, owner) values (?, ?)", [name, who.clone()]);
    const current = await tx.queryOne<PackageRow>("select name, owner from packages where name = ?", [name]);
    if (current === null || current.owner !== who) throw new ApiError(403, "'" + name + "' belongs to another owner");
    const dup = await tx.queryOne<{ version: string }>("select version from versions where name = ? and version = ?", [name, version]);
    if (dup !== null) throw new ApiError(409, name + " " + version + " is already published; raise the version to publish again");
    await tx.run("insert into versions (name, version, sha256, dependencies, unsafe, published, source, verification) values (?, ?, ?, ?, ?, ?, ?, ?)", [name, version, sum.clone(), JSON.stringify(dependencies), unsafe, new Date().toISOString(), source, source === null ? "unverified" : "pending"]);
    await tx.commit();
  } catch (e) {
    if (e instanceof ApiError) throw e;
    log.error("database write failed", { name, version, message: e.message });
    throw new ApiError(500, "internal error");
  }
  log.info("published", { name, version, owner: who });
  return Response.json({ name, version, sha256: sum }, { status: 201 });
}

// A package's owner and versions, with their download counts.
async function info(req: Request, state: Registry): Promise<Response> throws ApiError {
  const name = req.param("name");
  const pkg = await row<PackageRow>(state.db, "select name, owner from packages where name = ?", [name]);
  if (pkg === null) throw new ApiError(404, "no package '" + name + "'");
  const versions = await rows<VersionRow>(state.db, "select * from versions where name = ? order by rowid", [name]);
  let downloads: i64 = 0;
  let listed: { version: string; yanked: boolean; downloads: i64; published: string; verification: string; repository: string | null; commit: string | null; detail: string | null }[] = [];
  for (const v of versions) {
    downloads += v.downloads;
    const at = v.source === null ? -1 : v.source.lastIndexOf("#");
    const repository = v.source === null ? null : v.source.slice(0, at);
    const commit = v.source === null ? null : v.source.slice(at + 1);
    listed.push({ version: v.version, yanked: v.yanked === 1, downloads: v.downloads, published: v.published, verification: v.verification, repository, commit, detail: v.detail });
  }
  return Response.json({ name: pkg.name, owner: pkg.owner, downloads, versions: listed });
}

// Packages whose names hold q, most downloaded first, with their latest version not yanked.
async function search(req: Request, state: Registry): Promise<Response> throws ApiError {
  const params = urlOf(req).searchParams;
  const q = params.get("q") ?? "";
  const asked = parseInt(params.get("limit") ?? "20") ?? 20;
  const limit = asked < 1 ? 1 : asked > 100 ? 100 : asked;
  const found = await rows<Found>(state.db, "select name, sum(downloads) as downloads, (select v.version from versions v where v.name = versions.name and v.yanked = 0 order by v.rowid desc limit 1) as latest from versions where instr(name, ?) > 0 group by name order by downloads desc, name limit ?", [q, limit]);
  return Response.json({ packages: found });
}

// A version's archive, counted.
async function download(req: Request, state: Registry): Promise<Response> throws ApiError {
  const name = req.param("name");
  const version = req.param("version");
  const changed = await exec(state.db, "update versions set downloads = downloads + 1 where name = ? and version = ?", [name, version]);
  if (changed === 0) throw new ApiError(404, "no version " + version + " of '" + name + "'");
  const archive = await fetched(state, name, version);
  let headers = new Headers();
  headers.set("content-type", "application/gzip");
  return new Response(archive, { headers });
}

// Yanked versions stay downloadable for builds that locked them, and new resolutions pass them by.
async function marked(req: Request, state: Registry, yanked: boolean): Promise<Response> throws ApiError {
  const name = req.param("name");
  const version = req.param("version");
  await owned(req, state, name);
  const changed = await exec(state.db, "update versions set yanked = ? where name = ? and version = ?", [yanked, name, version]);
  if (changed === 0) throw new ApiError(404, "no version " + version + " of '" + name + "'");
  log.info(yanked ? "yanked" : "unyanked", { name, version });
  return Response.json({ name, version, yanked });
}

async function yank(req: Request, state: Registry): Promise<Response> throws ApiError {
  return await marked(req, state, true);
}

async function unyank(req: Request, state: Registry): Promise<Response> throws ApiError {
  return await marked(req, state, false);
}

// Whether git reaches `url` over the network, rather than this machine's disk.
function networked(url: string): boolean {
  return /^(https?|ssh|git):\/\//.test(url) || /^[\w.-]+@[\w.-]+:/.test(url);
}

function decoded(bytes: Ref<Uint8Array>): string {
  return new TextDecoder().decode(bytes);
}

// Why `p`'s source doesn't pack into its archive, or null when it does: the commit checked out,
// each fish.toml naming the package packed by `fishc publish --dry-run`, which parses the package
// and runs none of its code.
function mismatch(fishc: string, p: Ref<Pending>): string | null throws IoError {
  const at = p.source.lastIndexOf("#");
  const url = p.source.slice(0, at);
  const commit = p.source.slice(at + 1);
  if (!networked(url) && process.env.REGISTRY_LOCAL_SOURCES !== "1") return "the source '" + url + "' isn't a network URL";
  const dir = mkdtempSync(join(tmpdir(), "registry-verify-"));
  try {
    const cloned = gitWith(dir, !networked(url), "clone", "--quiet", "--no-checkout", "--", url, "repo");
    if (cloned.exitCode !== 0) return "can't clone " + url + ": " + firstLine(decoded(cloned.stderr));
    const repo = join(dir, "repo");
    const out = git(repo, "checkout", "--quiet", "--detach", commit);
    if (out.exitCode !== 0) return "can't check out " + commit + ": " + firstLine(decoded(out.stderr));
    let why = "no fish.toml at " + commit + " names '" + p.name + "' " + p.version;
    for (const path of decoded(git(repo, "ls-files", "-z", "--", "fish.toml", "*/fish.toml").stdout).split("\0")) {
      if (path === "") continue;
      const named = /^name\s*=\s*["']([^"']*)["']/m.exec(readFileSync(join(repo, path), "utf8"));
      if (named === null || named[1] !== p.name) continue;
      const packed = Bun.spawnSync([fishc, "publish", "--dry-run"], { cwd: join(repo, dirname(path)), stdout: "pipe", stderr: "pipe" });
      const found = /^packed (\S+) (\S+): .*sha256 ([0-9a-f]{64})$/m.exec(decoded(packed.stdout));
      if (found === null) {
        why = "packing " + path + " failed: " + firstLine(decoded(packed.stderr));
        continue;
      }
      if (found[2] !== p.version) continue;
      return found[3] === p.sha256 ? null : "packing " + commit + " gives sha256 " + found[3] + ", not the published " + p.sha256;
    }
    return why;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// One pass over the versions waiting on verification, oldest first.
async function verify(db: Ref<Database>): Promise<void> throws SqliteError | RowError | IoError {
  const fishc = env("REGISTRY_FISHC", Bun.which("fishc") ?? "");
  if (fishc === "") {
    console.error("registry verify: packing versions again needs fishc, which isn't on PATH; install it or set REGISTRY_FISHC");
    process.exit(1);
  }
  // The next waiting version each time round, its verdict written before the next is packed, as
  // packing one can take minutes; each verdict takes its version out of the waiting ones.
  while (true) {
    const p = await db.queryOne<Pending>("select name, version, sha256, source from versions where verification = 'pending' order by rowid limit 1", []);
    if (p === null) break;
    const tool = fishc.clone();
    const asked = p.clone();
    const why = await spawnBlocking(() => mismatch(tool, asked));
    await db.run("update versions set verification = ?, detail = ? where name = ? and version = ?", [why === null ? "verified" : "failed", why, p.name, p.version]);
    if (why === null) log.info("verified", { name: p.name, version: p.version });
    else log.warn("verification failed", { name: p.name, version: p.version, why });
  }
}

async function main(): Promise<void> throws SqliteError | RowError | IoError {
  const db = await Database.open(env("REGISTRY_DB", "registry.db"));
  await schema(db);
  const args = process.argv.slice(2);
  if (args.length === 2 && args[0] === "token") {
    const token = "fsh_" + randomUUID().replaceAll("-", "") + randomUUID().replaceAll("-", "");
    await db.run("insert into tokens (hash, owner) values (?, ?)", [hash("sha256", token.clone()), args[1]]);
    console.log(token);
    return;
  }
  if (args.length === 1 && args[0] === "verify") {
    await verify(db);
    return;
  }
  if (args.length > 0) {
    console.error("usage: registry [token <owner> | verify]");
    process.exit(2);
  }
  const archives = env("REGISTRY_ARCHIVES", "archives");
  const bucket = env("REGISTRY_S3_BUCKET", "");
  if (bucket === "") mkdirSync(archives, { recursive: true });
  const state = new Registry(db, archives, bucket, env("REGISTRY_URL", "").replace(/\/+$/, ""));
  let app = new Router().state(state);
  app.get("/index/config.json", config);
  app.get("/index/:prefix/:name", indexFile);
  app.get("/api/v1/search", search);
  app.get("/api/v1/packages/:name", info);
  app.put("/api/v1/packages/:name/:version", publish);
  app.get("/api/v1/packages/:name/:version/download", download);
  app.post("/api/v1/packages/:name/:version/yank", yank);
  app.post("/api/v1/packages/:name/:version/unyank", unyank);
  let probes = new Router();
  health(probes);
  probes.get("/metrics", metricsHandler);
  app.mount("/", probes);
  const port = parseInt(env("REGISTRY_PORT", "8080")) ?? 8080;
  const hostname = env("REGISTRY_HOST", "127.0.0.1");
  const server = await serve({ port, hostname, maxBodySize: MAX_ARCHIVE, onListen: (at) => { log.info("listening", { hostname: at.hostname, port: at.port }); } }, app.handler());
  await server.finished;
}
