// `fishc db pull`: columns as Fish types, then the command against a SQLite file, a fake Postgres
// server that answers its one query, and a throwaway real Postgres when one is installed.
import { spawnSync, spawn as spawnChild } from "std:child_process";
import { existsSync, readFileSync } from "std:fs";
import { join } from "std:path";
import { Database } from "std:sqlite";
import { fishType, tableTypes, type DbColumn } from "../../src/dbpull.fsh";
import {
  fishc,
  fishcPath,
  freePort,
  pgBin,
  ran,
  removed,
  same,
  scratch,
  text,
} from "./support.fsh";

function col(
  table: string,
  column: string,
  type: string,
  nullable: i64,
): DbColumn {
  return { table, column, type, nullable };
}

test("a type per table in the database's order, then DB naming them all", () => {
  const columns = [
    col("user_accounts", "id", "int4", 0),
    col("user_accounts", "first name", "text", 1),
    col("user_accounts", "meta", "jsonb", 1),
    col("2fa", "code", "varchar", 0),
    col("json", "v", "bool", 0),
    col("userAccounts", "x", "float8", 0),
  ];
  same(
    tableTypes("postgres", columns),
    [
      "// Written by `fishc db pull` from a Postgres database; run it again when the schema changes.",
      'export type UserAccounts = { id: i64; "first name": string | null; meta: Json | null };',
      "export type Table2fa = { code: string };",
      "export type Json2 = { v: boolean };",
      "export type UserAccounts2 = { x: f64 };",
      'export type DB = { user_accounts: UserAccounts; "2fa": Table2fa; json: Json2; userAccounts: UserAccounts2 };',
      "",
    ].join("\n"),
    "the types",
  );
  same(
    tableTypes("sqlite", []),
    "// Written by `fishc db pull` from a SQLite database; run it again when the schema changes.\nexport type DB = {};\n",
    "no tables",
  );
});

test("each database's column types read as what std's clients give back", () => {
  const postgres: [string, string][] = [
    ["bool", "boolean"],
    ["int2", "i64"],
    ["int8", "i64"],
    ["float4", "f64"],
    ["numeric", "string"],
    ["json", "Json"],
    ["bytea", "u8[]"],
    ["timestamptz", "string"],
    ["uuid", "string"],
    ["_int4", "string"],
  ];
  for (const [t, want] of postgres)
    same(fishType("postgres", t), want, `postgres ${t}`);
  // SQLite's affinity rules, in its order: INT before CHAR, so POINT is an integer.
  const sqlite: [string, string][] = [
    ["INTEGER", "i64"],
    ["BIGINT", "i64"],
    ["POINT", "i64"],
    ["VARCHAR(20)", "string"],
    ["TEXT", "string"],
    ["CLOB", "string"],
    ["BLOB", "u8[]"],
    ["", "Json"],
    ["REAL", "f64"],
    ["DOUBLE PRECISION", "f64"],
    ["FLOAT", "f64"],
    ["DATE", "string"],
    ["DATETIME", "string"],
    ["BOOLEAN", "i64"],
    ["NUMERIC", "f64"],
    ["DECIMAL(10,2)", "f64"],
  ];
  for (const [t, want] of sqlite)
    same(fishType("sqlite", t), want, `sqlite ${t}`);
});

test(
  "fishc db pull reads a SQLite file's tables and views, and writes them with -o",
  async () => {
    const dir = scratch("fish-dbpull-");
    try {
      const file = join(dir, "app.db");
      const db = await Database.open(file);
      await db.exec(`create table person (id integer primary key, name text not null, age int, pic blob, born date);
create table tag (person integer not null, label text, primary key (person, label));
create view named as select name from person;`);
      await db.close();
      const want = [
        "// Written by `fishc db pull` from a SQLite database; run it again when the schema changes.",
        "export type Named = { name: string | null };",
        "export type Person = { id: i64; name: string; age: i64 | null; pic: u8[] | null; born: string | null };",
        "export type Tag = { person: i64; label: string | null };",
        "export type DB = { named: Named; person: Person; tag: Tag };",
        "",
      ].join("\n");
      ran(
        fishc(dir, ["db", "pull", "app.db"]),
        0,
        want,
        "",
        "pulling to stdout",
      );
      ran(
        fishc(dir, ["db", "pull", "app.db", "-o", "db.fsh"]),
        0,
        "",
        "",
        "pulling to a file",
      );
      same(readFileSync(join(dir, "db.fsh"), "utf8"), want, "the file written");
    } catch (e) {
      assert(false, e.message);
    }
    removed(dir);
  },
  { timeout: 300_000 },
);

test(
  "fishc db pull refuses a missing database, a file that isn't one, and wrong arguments",
  () => {
    const dir = scratch("fish-dbpull-");
    ran(
      fishc(dir, ["db", "pull", "none.db"]),
      2,
      "",
      "fishc db pull: there's no SQLite database at 'none.db'; give the path of one, or a postgres:// URL\n",
      "a missing file",
    );
    assert(!existsSync(join(dir, "none.db")), "a missing database was made");
    ran(
      fishc(dir, ["db", "pull", "postgres://nobody@127.0.0.1:1/x"]),
      2,
      "",
      "fishc db pull: can't connect: Connection refused\n",
      "no server",
    );
    const usage = fishc(dir, ["db", "push", "x.db"]);
    assert(
      usage.code === 2 &&
        usage.err.includes("fishc db pull <postgres-url | sqlite-file>"),
      `usage:\n${usage.err}`,
    );
    removed(dir);
  },
  { timeout: 300_000 },
);

function put32(out: Mut<u8[]>, n: i64): void {
  for (const shift of [24, 16, 8, 0]) out.push(((n >> shift) & 255) as u8);
}

function message(kind: string, body: Ref<u8[]>): u8[] {
  let out: u8[] = [kind.charCodeAt(0) as u8];
  put32(out, (body.length as i64) + 4);
  for (const b of body) out.push(b);
  return out;
}

// The bytes of a reply holding `rows` of text columns, the fourth an int4, as information_schema
// gives them: RowDescription, a DataRow each, CommandComplete, ReadyForQuery.
function answer(rows: Ref<string[][]>): u8[] {
  let out: u8[] = [];
  const none: u8[] = [];
  for (const b of message("1", none)) out.push(b);
  for (const b of message("2", none)) out.push(b);
  let fields: u8[] = [0, 4];
  const names = ["table", "column", "type", "nullable"];
  for (const name of names) {
    for (const b of new TextEncoder().encode(name)) fields.push(b);
    fields.push(0);
    put32(fields, 0);
    fields.push(0);
    fields.push(0);
    put32(fields, name === "nullable" ? 23 : 25);
    // typlen -1, typmod -1, text format.
    fields.push(255);
    fields.push(255);
    put32(fields, -1);
    fields.push(0);
    fields.push(0);
  }
  for (const b of message("T", fields)) out.push(b);
  for (const row of rows) {
    let data: u8[] = [0, 4];
    for (const value of row) {
      const bytes = new TextEncoder().encode(value);
      put32(data, bytes.length as i64);
      for (const b of bytes) data.push(b);
    }
    for (const b of message("D", data)) out.push(b);
  }
  for (const b of message("C", new TextEncoder().encode("SELECT 2\0")))
    out.push(b);
  for (const b of message("Z", new TextEncoder().encode("I"))) out.push(b);
  return out;
}

// A Postgres server for one connection: it takes the startup, asks for no password, and answers the
// first query, whatever it asks, with `rows`.
async function fakePostgres(
  listener: TcpListener,
  rows: string[][],
): Promise<void> {
  try {
    const conn = await listener.accept();
    let buffer: u8[] = [];
    let ready = false;
    while (true) {
      const got = await conn.read(65536);
      if (got.length === 0) return;
      for (const b of got) buffer.push(b);
      if (!ready) {
        if (buffer.length < 4) continue;
        const length =
          ((buffer[0] as i64) << 24) |
          ((buffer[1] as i64) << 16) |
          ((buffer[2] as i64) << 8) |
          (buffer[3] as i64);
        if ((buffer.length as i64) < length) continue;
        buffer.splice(0, length);
        ready = true;
        const ok: u8[] = [0, 0, 0, 0];
        let hello = message("R", ok);
        for (const b of message("Z", new TextEncoder().encode("I")))
          hello.push(b);
        await conn.write(hello);
      }
      // The extended query ends with Sync, an S and the length 4.
      const n = buffer.length;
      if (n >= 5 && buffer[n - 5] === 83 && buffer[n - 1] === 4) {
        await conn.write(answer(rows));
        return;
      }
    }
  } catch (_e) {}
}

test(
  "fishc db pull reads a Postgres server's columns through std:postgres",
  async () => {
    try {
      const listener = await TcpListener.bind("127.0.0.1", 0);
      const url = `postgres://fish@127.0.0.1:${listener.port}/app`;
      spawn(
        fakePostgres(listener, [
          ["person", "id", "int8", "0"],
          ["person", "nick", "varchar", "1"],
          ["person", "active", "bool", "0"],
        ]),
      );
      const child = spawnChild(fishcPath(), ["db", "pull", url], {
        stdio: ["ignore", "pipe", "pipe"],
      });
      const stdout = new Response(child.stdout);
      const stderr = new Response(child.stderr);
      const [code, out, err] = await Promise.all([
        child.exited,
        stdout.text(),
        stderr.text(),
      ]);
      ran(
        { code, out, err },
        0,
        "// Written by `fishc db pull` from a Postgres database; run it again when the schema changes.\nexport type Person = { id: i64; nick: string | null; active: boolean };\nexport type DB = { person: Person };\n",
        "",
        "pulling from the fake server",
      );
    } catch (e) {
      assert(false, e.message);
    }
  },
  { timeout: 300_000 },
);

test(
  "fishc db pull against a real Postgres: tables, views and their types",
  () => {
    const bin = pgBin();
    if (bin === "")
      skip(
        "no initdb found, in /opt/homebrew/opt/postgresql@17/bin or on PATH",
      );
    const tmp = scratch("fish-dbpull-pg-");
    const port = freePort();
    const sql =
      "create table user_accounts (id serial primary key, email text not null, active boolean not null default true, score double precision, meta jsonb, avatar bytea, created timestamptz not null default now()); create view active_users as select id, email from user_accounts where active;";
    const script = `tmp=$1 bin=$2 port=$3
dir="$tmp/cluster"
"$bin/initdb" -D "$dir" -U fish --auth=trust -E UTF8 --no-locale > "$tmp/initdb.log" 2>&1 || { echo "initdb failed: $(cat "$tmp/initdb.log")"; exit 1; }
LC_ALL=\${LC_ALL:-C} "$bin/pg_ctl" -D "$dir" -o "-p $port -k $tmp -c listen_addresses=127.0.0.1" -l "$tmp/postgres.log" -w start > /dev/null 2>&1 || { echo "pg_ctl start failed: $(cat "$tmp/postgres.log")"; exit 1; }
trap '"$bin/pg_ctl" -D "$dir" -m immediate stop > /dev/null 2>&1' EXIT
"$bin/psql" -h 127.0.0.1 -p "$port" -U fish -q -c "$5" postgres || exit 1
"$4" db pull "postgres://fish@127.0.0.1:$port/postgres" 2>&1`;
    const run = spawnSync("sh", [
      "-c",
      script,
      "sh",
      tmp,
      bin,
      `${port}`,
      fishcPath(),
      sql,
    ]);
    removed(tmp);
    same(
      text(run.stdout),
      [
        "// Written by `fishc db pull` from a Postgres database; run it again when the schema changes.",
        "export type ActiveUsers = { id: i64 | null; email: string | null };",
        "export type UserAccounts = { id: i64; email: string; active: boolean; score: f64 | null; meta: Json | null; avatar: u8[] | null; created: string };",
        "export type DB = { active_users: ActiveUsers; user_accounts: UserAccounts };",
        "",
      ].join("\n"),
      "the types",
    );
  },
  { timeout: 300_000 },
);
