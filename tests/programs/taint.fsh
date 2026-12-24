// case: taint_sql_concat
// error: error[E0514]: request data reaches the text of an SQL query
// error: the request data comes from here
// Request data concatenated into SQL text is refused at the query, pointing at where it was read.
import { Database, SqliteError } from "std:sqlite";

async function remove(db: Ref<Database>, req: Ref<Request>): Promise<void> throws SqliteError {
  await db.exec("delete from users where name = '" + req.path + "'");
}

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:");
  const req = new Request("http://localhost/ann");
  await remove(db, req);
}
// case: taint_sql_template
// error: error[E0514]: request data reaches the text of an SQL query
// A query string parameter read through URL, in a template, is still request data.
import { Database, RowError, SqliteError } from "std:sqlite";
type User = { name: string };

async function find(db: Ref<Database>, req: Ref<Request>): Promise<User[]> throws SqliteError | RowError | TypeError {
  const name = new URL(req.url).searchParams.get("name") ?? "";
  return await db.query<User>(`select name from users where name = '${name}'`);
}

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const req = new Request("http://localhost/?name=ann");
  console.log((await find(db, req)).length);
}
// case: taint_shell
// error: error[E0514]: request data reaches a shell command
// error: execFileSync
import { ExecError, execSyncText } from "std:child_process";

function list(req: Ref<Request>): string throws IoError | ExecError {
  return execSyncText(`ls ${req.path}`);
}

function main(): void throws IoError | ExecError {
  console.log(list(new Request("http://localhost/tmp")));
}
// case: taint_html_raw
// error: error[E0514]: request data reaches 'Html.raw' unescaped
// A request's body taken as markup.
async function page(req: Ref<Request>): Promise<Html> {
  return Html.raw(await req.text());
}

async function main(): Promise<void> {
  const req = new Request("http://localhost/");
  console.log((await page(req)).toString());
}
// case: taint_array_join
// error: error[E0514]: request data reaches the text of an SQL query
// A header pushed into an array, then joined into SQL text.
import { Database, SqliteError } from "std:sqlite";

async function tag(db: Ref<Database>, req: Ref<Request>): Promise<void> throws SqliteError {
  let values: string[] = ["'a'"];
  values.push("'" + (req.headers.get("x-tag") ?? "") + "'");
  await db.exec("insert into tags values (" + values.join("), (") + ")");
}

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:");
  const req = new Request("http://localhost/");
  await tag(db, req);
}
// case: taint_json_body
// error: error[E0514]: request data reaches the text of an SQL query
// A field of the JSON body, read into a typed object, concatenated into SQL text.
import { Database, SqliteError } from "std:sqlite";
type NewUser = { name: string };

async function create(db: Ref<Database>, req: Ref<Request>): Promise<void> throws SqliteError | JsonError {
  const user = await req.json<NewUser>();
  await db.run("insert into users (name) values ('" + user.name + "')");
}

async function main(): Promise<void> throws SqliteError | JsonError {
  const db = await Database.open(":memory:");
  const req = new Request("http://localhost/", { method: "POST", body: "{\"name\":\"ann\"}" });
  await create(db, req);
}
// case: taint_closure
// error: error[E0514]: request data reaches 'Html.raw' unescaped
// A closure capturing request data takes it as markup.
function render(req: Ref<Request>): Html[] {
  const name = req.path;
  return ["a", "b"].map((x) => Html.raw(x + name));
}

function main(): void {
  console.log(render(new Request("http://localhost/ann")).length);
}
// case: taint_callback
// error: error[E0514]: request data reaches 'Html.raw' unescaped
// A closure given to std is called with what std holds: here a request header's value.
function items(req: Ref<Request>): Html[] {
  return [req.headers.get("x-item") ?? ""].map((d) => Html.raw("<li>" + d + "</li>"));
}

function main(): void {
  console.log(items(new Request("http://localhost/")).length);
}
// case: taint_helper
// error: error[E0514]: request data reaches the text of an SQL query
// A helper building SQL from its parameters is refused for the call passing request data, at the
// helper's query, while the same helper given constants is not.
import { Database, SqliteError } from "std:sqlite";

async function whereEq(db: Ref<Database>, col: string, v: string): Promise<void> throws SqliteError {
  await db.exec("delete from users where " + col + " = '" + v + "'");
}

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:");
  await db.exec("create table users (name text)");
  await whereEq(db, "name", "ann");
  const req = new Request("http://localhost/bob");
  await whereEq(db, "name", req.path);
}
// case: taint_safe
// expect: 2 1
// expect: <p>&lt;b&gt;</p>
// expect: <p>&lt;b&gt;</p>
// expect: /x
// expect: 1
// Bound parameters, numbers, constants, escaped markup, a choice of literals, a Map allowlist,
// execFileSync's arguments and JSX all take request data safely.
import { Database, RowError, SqliteError } from "std:sqlite";
import { ExecError, execFileSyncText } from "std:child_process";
import { escapeXml } from "std:xml";
type Row = { name: string };

function para(text: string): Html {
  return <p>{text}</p>;
}

async function handle(db: Ref<Database>, req: Ref<Request>): Promise<void> throws SqliteError | RowError | IoError | ExecError | TypeError {
  const SORTS = new Map<string, string>([["name", "name"], ["newest", "rowid desc"]]);
  const params = new URL(req.url).searchParams;
  await db.run("insert into users (name) values (?)", [params.get("name") ?? ""]);
  const limit = parseInt(params.get("limit") ?? "10") ?? 10;
  const order = params.get("order") === "name" ? "name" : "rowid";
  const sort = SORTS.get(params.get("sort") ?? "") ?? "name";
  const rows = await db.query<Row>("select name from users order by " + order + ", " + sort + " limit " + limit);
  const counted = await db.query<Row>("select name from users where name = ? limit 5", [params.get("name") ?? ""]);
  console.log(rows.length, counted.length);
  console.log(Html.raw("<p>" + escapeXml(params.get("name") ?? "") + "</p>").toString());
  console.log(para(params.get("name") ?? "").toString());
  console.log(execFileSyncText("echo", [req.path]).trim());
}

async function main(): Promise<void> throws SqliteError | RowError | IoError | ExecError | TypeError {
  const db = await Database.open(":memory:");
  await db.exec("create table users (name text)");
  await db.run("insert into users (name) values ('ann')");
  const req = new Request("http://localhost/x?name=%3Cb%3E&limit=2&order=name&sort=newest");
  await handle(db, req);
  console.log((await db.query<Row>("select name from users where name = 'ann'")).length);
}
// case: taint_trusted
// expect: 1
// A value the program has checked, marked by trusted(), may reach SQL text.
import { Database, RowError, SqliteError } from "std:sqlite";
type Row = { name: string };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table users (name text)");
  await db.exec("insert into users values ('ann')");
  const req = new Request("http://localhost/ann");
  const name = req.path.slice(1);
  if (!/^[a-z]+$/.test(name)) return;
  const rows = await db.query<Row>("select name from users where name = '" + trusted(name, "letters only, checked above") + "'");
  console.log(rows.length);
}

// case: taint_sql_transaction
// error: taint_sql_transaction.fsh:12:17: error[E0514]
// error: taint_sql_transaction.fsh:13:16: error[E0514]
// error: taint_sql_transaction.fsh:14:36: error[E0514]
// error: taint_sql_transaction.fsh:15:38: error[E0514]
// errors: 4
// A transaction's own queries take SQL text as the Database's do; its bound values are left alone.
import { Database, RowError, SqliteError } from "std:sqlite";
type Row = { name: string };
async function add(db: Ref<Database>, req: Ref<Request>): Promise<void> throws SqliteError | RowError {
  const name = req.path.slice(1);
  let tx = await db.begin();
  await tx.exec("insert into users values ('" + name + "')");
  await tx.run("insert into users values ('" + name + "')");
  const rows = await tx.query<Row>("select name from users where name = '" + name + "'");
  const row = await tx.queryOne<Row>("select name from users where name = '" + name + "'");
  await tx.run("insert into users values (?)", [name]);
  console.log(rows.length, row === null);
  await tx.commit();
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  const req = new Request("http://localhost/ann");
  await add(db, req);
}
// case: taint_sql_migration
// error: taint_sql_migration.fsh:7:22: error[E0514]
// A migration's sql is run as it is.
import { Database } from "std:sqlite";
async function add(db: Ref<Database>, req: Ref<Request>): Promise<void> {
  const ms = [{ name: "001_a.sql", sql: "create table " + req.path.slice(1) + " (n text)" }];
  try {
    await db.migrate(ms);
  } catch (e) {
    console.log("failed");
  }
}
async function main(): Promise<void> {
  try {
    const db = await Database.open(":memory:");
    const req = new Request("http://localhost/ann");
    await add(db, req);
  } catch (e) {
    console.log("failed");
  }
}
// case: taint_sql_bun
// error: taint_sql_bun.fsh:11:10: error[E0514]
// error: taint_sql_bun.fsh:12:11: error[E0514]
// error: taint_sql_bun.fsh:13:12: error[E0514]
// error: taint_sql_bun.fsh:14:14: error[E0514]
// errors: 4
// bun:sqlite's queries, its bindings left alone.
import { Database } from "bun:sqlite";
import { SqliteError } from "std:sqlite";
function add(db: Ref<Database>, req: Ref<Request>): void throws SqliteError {
  const name = req.path.slice(1);
  db.run("insert into users values ('" + name + "')");
  db.exec("insert into users values ('" + name + "')");
  db.query("select '" + name + "'");
  db.prepare("select '" + name + "'");
  db.run("insert into users values (?)", name);
}

function main(): void throws SqliteError {
  const db = new Database(":memory:");
  const req = new Request("http://localhost/ann");
  add(db, req);
}
// case: taint_sql_servers
// error: taint_sql_servers.fsh:22:18: error[E0514]
// error: taint_sql_servers.fsh:23:24: error[E0514]
// error: taint_sql_servers.fsh:26:42: error[E0514]
// error: taint_sql_servers.fsh:27:19: error[E0514]
// error: taint_sql_servers.fsh:28:25: error[E0514]
// error: taint_sql_servers.fsh:29:18: error[E0514]
// error: taint_sql_servers.fsh:31:21: error[E0514]
// error: taint_sql_servers.fsh:34:20: error[E0514]
// error: taint_sql_servers.fsh:35:38: error[E0514]
// errors: 9
// std:postgres's and std:mysql's pools, their transactions, copyTo, std:db's functions and a
// CompiledQuery made from text.
import { exec } from "std:db";
import { Pool as MysqlPool, MysqlError } from "std:mysql";
import { Pool, PostgresError, RowError } from "std:postgres";
import { CompiledQuery } from "std:query";
type Row = { a: string };
async function ask(pg: Ref<Pool>, my: Ref<MysqlPool>, req: Ref<Request>): Promise<void> {
  const text = "select '" + req.path + "' as a";
  try {
    let a = await pg.begin();
    await a.exec(text);
    await a.query<Row>(text);
    await a.execute("select $1", [req.path]);
    await a.commit();
    for await (const r of pg.copyTo<Row>(text)) console.log(r.a);
    await my.exec(text);
    await my.query<Row>(text);
    await my.run(text);
    let b = await my.begin();
    await b.execute(text);
    await b.query<Row>("select ? as a", [req.path]);
    await b.commit();
    await exec(pg, text);
    const q = new CompiledQuery<Row>(text, []);
    console.log((await pg.executeQuery(q)).length);
  } catch (e) {
    console.log("failed");
  }
}

async function main(): Promise<void> {
  try {
    const pg = await Pool.connect("postgres://localhost/app");
    const my = await MysqlPool.connect("mysql://localhost/app");
    const req = new Request("http://localhost/ann");
    await ask(pg, my, req);
  } catch (e) {
    console.log("failed");
  }
}
// case: taint_shell_spawned
// error: taint_shell_spawned.fsh:11:28: error[E0514]
// error: taint_shell_spawned.fsh:12:57: error[E0514]
// error: taint_shell_spawned.fsh:13:27: error[E0514]
// error: taint_shell_spawned.fsh:14:32: error[E0514]
// error: taint_shell_spawned.fsh:15:29: error[E0514]
// errors: 5
// A shell run with -c takes the word after its options as a command, whichever call runs it.
import { execFileSync, spawn, spawnSync } from "std:child_process";
function list(req: Ref<Request>): void {
  try {
    spawnSync("sh", ["-c", req.path]);
    execFileSync("/bin/bash", ["-eo", "pipefail", "-c", "ls " + req.path]);
    spawn("bash", ["-lc", `ls ${req.path}`]);
    Bun.spawnSync(["sh", "-c", req.path]);
    Bun.spawn(["zsh", "-c", req.path]);
  } catch (e) {
    console.log("failed");
  }
}

function main(): void {
  list(new Request("http://localhost/tmp"));
}
// case: taint_shell_arguments
// expect: /a;b
// expect: 1
// What a shell's script reads as its arguments, and another program's own -c, run nothing.
import { ExecError, execFileSyncText, spawnSync } from "std:child_process";
function main(): void throws IoError | ExecError {
  const req = new Request("http://localhost/a;b");
  console.log(execFileSyncText("sh", ["-c", 'echo "$1"', "sh", req.path]).trim());
  console.log(spawnSync("grep", ["-c", req.path], { input: "/a;b\n" }).stdout[0] - 48);
}
