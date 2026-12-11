// SQL checked while compiling: a schema file's CREATE TABLE statements read as tables, std:query's
// sql templates checked against them, and packages whose fish.toml names a schema built and run.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { readManifest } from "../../src/manifest.fsh";
import type { Span } from "../../src/parser.fsh";
import { checkQuery, parseSchema, type SqlTable } from "../../src/sql.fsh";
import { built, fishc, removed, same, scratch, text } from "./support.fsh";

const SCHEMA = `-- the app's tables
CREATE TABLE users (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  email VARCHAR(255),
  score REAL NOT NULL DEFAULT 0,
  avatar BLOB
);
CREATE INDEX users_name ON users (name);
CREATE TABLE IF NOT EXISTS posts (
  id BIGSERIAL,
  author INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  PRIMARY KEY (id)
);
`;

const AT: Span = { start: 0, end: 1 };

function tables(schema: string): SqlTable[] {
  try {
    return parseSchema(schema, "schema.sql", AT);
  } catch (e) {
    assert(false, `the schema was refused: ${e.message}`);
    return [];
  }
}

// The columns a query gives, as `name:type` with `?` when nullable, then each value's type; or the
// error checking it gave. `${}` stands for each value.
function shape(query: string): string {
  const parts = query.split("${}");
  let spans: Span[] = [];
  for (let i: usize = 1; i < parts.length; i++)
    spans.push({ start: i, end: i });
  try {
    const s = checkQuery(tables(SCHEMA), parts, AT, spans);
    let columns: string[] = [];
    for (const c of s.columns)
      columns.push(`${c.name}:${c.type}${c.nullable ? "?" : ""}`);
    let params: string[] = [];
    for (const p of s.params) params.push(`${p.type}${p.nullable ? "?" : ""}`);
    return `${columns.join(" ")} | ${params.join(" ")}`;
  } catch (e) {
    return `error: ${e.message}`;
  }
}

function refused(query: string, said: string): void {
  const got = shape(query);
  assert(got.startsWith("error: ") && got.includes(said), `${query}: ${got}`);
}

function schemaError(schema: string): string {
  try {
    parseSchema(schema, "schema.sql", AT);
    return "";
  } catch (e) {
    return e.message;
  }
}

test("a schema's CREATE TABLE statements give each column's type and whether it may be null", () => {
  same(
    shape("select * from users"),
    "id:integer name:text email:text? score:real avatar:blob? | ",
    "users",
  );
  same(
    shape("select * from posts"),
    "id:integer author:integer title:text | ",
    "posts, its key from a table constraint",
  );
  assert(
    schemaError("create table t (on_off boolean)").includes(
      "schema.sql:1: the column 'on_off' is BOOLEAN",
    ),
    "a boolean column",
  );
  assert(
    schemaError("create table t (a text);\n\ncreate table t (b text)").includes(
      "schema.sql:3: the table 't' is created twice",
    ),
    "a table twice",
  );
  assert(
    schemaError("create table t (a)").includes("the column 'a' has no type"),
    "an untyped column",
  );
});

test("a select gives its columns, a left join's nullable, and its values take the types they meet", () => {
  same(
    shape(
      "select u.name, p.title as heading from users u left join posts p on p.author = u.id",
    ),
    "name:text heading:text? | ",
    "a left join",
  );
  same(
    shape(
      "select id from users where name = ${} and score > ${} order by name limit ${} offset ${}",
    ),
    "id:integer | text real integer integer",
    "values",
  );
  same(
    shape(
      "select count(*) as n, max(score) as best from users where email like ${} or id in (${}, ${})",
    ),
    "n:integer best:real? | text integer integer",
    "functions",
  );
  same(
    shape(
      "select coalesce(email, ${}) as contact from users where id between ${} and ${}",
    ),
    "contact:text | text integer integer",
    "coalesce",
  );
  same(
    shape("select name || ' <' || email || '>' as shown from users"),
    "shown:text? | ",
    "concatenation",
  );
});

test("an insert, update and delete take their values from the columns they write", () => {
  same(
    shape("insert into users (name, email) values (${}, ${}) returning id"),
    "id:integer | text text?",
    "an insert",
  );
  same(
    shape("insert into posts (author, title) values (${}, 'hi'), (${}, ${})"),
    " | integer integer text",
    "several rows",
  );
  same(
    shape("update users set email = ${}, score = score + ${} where id = ${}"),
    " | text? real integer",
    "an update",
  );
  same(
    shape("delete from posts where author = ${} returning title"),
    "title:text | integer",
    "a delete",
  );
});

test("a query the schema doesn't fit is refused with what to change", () => {
  refused("select nme from users", "there's no column 'nme' in users");
  refused(
    "select * from user",
    "there's no table 'user' in the schema; it has users, posts",
  );
  refused(
    "select u.nme from users u",
    "the table 'users' has no column 'nme'; it has id, name, email, score, avatar",
  );
  refused(
    "select id from users, posts",
    "'id' is a column of users and posts; write which, as in users.id",
  );
  refused("select count(*) from users", "name this column with AS");
  refused("select id = 1 as same from users", "a condition");
  refused(
    "insert into users (email) values (${})",
    "the insert leaves out users.name, which is NOT NULL with no default",
  );
  refused(
    "insert into users (name) values (${}, ${})",
    "the insert names 1 columns and gives more values",
  );
  refused(
    "select id from users where name = 1",
    "users.name, text, can't be compared with an integer",
  );
  refused("select id from users where id = $1", "'$' marks a parameter");
  refused("select id from users where ${} = ${}", "neither says its type");
  refused("select id from users where email = null", "write IS NULL");
  refused(
    "select id from users; select 1 as x",
    "a sql template is one statement",
  );
  refused("select id from users where name = 'x", "this string isn't closed");
  refused("select now() as t", "now() isn't a function a sql template checks");
  refused(
    "select id from users where id in (select author from posts)",
    "a subquery in IN isn't checked",
  );
});

test("fish.toml's [sql] schema names a file inside the package", () => {
  let named = "";
  try {
    const m = readManifest(
      '[package]\nname = "a"\nversion = "0.1.0"\n\n[sql]\nschema = "db/schema.sql"\n',
      "/pkg",
    );
    if (m.sqlSchema !== undefined) named = m.sqlSchema!;
  } catch (e) {
    assert(false, `the manifest was refused: ${e.message}`);
  }
  same(named, "db/schema.sql", "the schema's path");
  const cases: [string, string][] = [
    ['schema = "../schema.sql"', "isn't a file inside the package"],
    ["schema = 1", "'schema' is a string"],
    ['file = "a.sql"', "[sql] has no key 'file'"],
  ];
  for (const [bad, said] of cases) {
    let message = "";
    try {
      readManifest(
        `[package]\nname = "a"\nversion = "0.1.0"\n\n[sql]\n${bad}\n`,
        "/pkg",
      );
    } catch (e) {
      message = e.message;
    }
    assert(message.includes(said), `${bad}: ${message}`);
  }
});

const MANIFEST = `[package]
name = "app"
version = "0.1.0"
entry = "main.fsh"

[sql]
schema = "schema.sql"
`;

// A package in a fresh directory with a manifest naming the schema above.
function pkg(): string {
  const dir = scratch("fish-sql-");
  try {
    writeFileSync(join(dir, "fish.toml"), MANIFEST);
    writeFileSync(join(dir, "schema.sql"), SCHEMA);
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  return dir;
}

test("sql templates checked against the schema run on SQLite and give typed rows", () => {
  const dir = pkg();
  const binary = built(
    dir,
    "main",
    `import { sql } from "std:query";
import { Database, RowError, SqliteError } from "std:sqlite";

type User = { id: i64; name: string; email: string | null };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table users (id integer primary key, name text not null, email text, score real not null default 0, avatar blob)");
  const name = "Ann";
  const ann = sql\`insert into users (name, email) values (\${name}, \${null})\`;
  await db.executeQuery(ann);
  const bo = sql\`insert into users (name, email) values (\${"Bo"}, \${"bo@example.com"})\`;
  await db.executeQuery(bo);
  const q = sql<User>\`select id, name, email from users where name <> \${"Cy"} order by name\`;
  console.log(q.sql);
  const rows = await db.executeQuery(q);
  for (const r of rows) console.log(r.id, r.name, r.email);
}
`,
  );
  const run = spawnSync(binary, []);
  same(
    text(run.stdout),
    "select id, name, email from users where name <> $1 order by name\n1 Ann null\n2 Bo bo@example.com\n",
    "the program's output",
  );
  removed(dir);
});

test("a query, a value or a row type the schema doesn't fit fails the build where it is written", () => {
  const cases: [string, string][] = [
    [
      "const q = sql<{ id: i64 }>`select id from users where nme = 'x'`;",
      "there's no column 'nme' in users",
    ],
    [
      'const q = sql<{ id: i64 }>`select id from users where id = ${"1"}`;',
      "this value is a 'string', and the query takes a 'i64' here, compared with users.id",
    ],
    [
      "const q = sql<{ email: string }>`select email from users`;",
      "the row type's field 'email: string' can't hold",
    ],
    [
      "const q = sql<{ title: string }>`select id from users`;",
      "the row type's field 'title' isn't a column the query gives; it gives id",
    ],
  ];
  for (const [line, said] of cases) {
    const dir = pkg();
    try {
      writeFileSync(
        join(dir, "main.fsh"),
        `import { sql } from "std:query";\nfunction main() {\n  ${line}\n  console.log(q.sql);\n}\n`,
      );
    } catch (e) {
      assert(false, `can't write main.fsh: ${e.message}`);
    }
    const run = fishc(dir, ["build", "main.fsh"]);
    assert(
      run.code === 1 &&
        run.err.includes("main.fsh:3:") &&
        run.err.includes(said),
      `${line}\nstderr:\n${run.err}`,
    );
    removed(dir);
  }
});
