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
