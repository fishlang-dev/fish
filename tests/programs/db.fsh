// case: db_on_sqlite
// expect: sqlite added 1
// expect: 1 tea null
// expect: 2 cup green
// expect: one: cup
// expect: none: true
// expect: updated 2
// expect: DatabaseError 19 UNIQUE constraint failed: items.id
// expect: RowError: column 'name' is null, which its field can't hold; type it 'T | null'
// Code written once against std:db's Database, run here on std:sqlite's: ? placeholders, typed
// rows, counts, a script, and the database's error as a DatabaseError.
import { query, queryOne, execute, exec, DatabaseError, RowError, type Database } from "std:db";
import { Database as Sqlite } from "std:sqlite";

type Item = { id: i64; name: string; note: string | null };

async function portable(db: Ref<Database>): Promise<void> throws DatabaseError | IoError | RowError {
  await exec(db, "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, note TEXT); INSERT INTO items VALUES (1, 'tea', NULL)");
  const added = await execute(db, "INSERT INTO items VALUES (?, ?, ?)", [2, "cup", "green"]);
  console.log(db.dialect(), "added", added);
  const items = await query<Item>(db, "SELECT id, name, note FROM items ORDER BY id");
  for (const i of items) console.log(i.id, i.name, i.note);
  const one = await queryOne<Item>(db, "SELECT id, name, note FROM items WHERE note = ?", ["green"]);
  if (one !== null) console.log("one:", one.name);
  const none = await queryOne<Item>(db, "SELECT id, name, note FROM items WHERE id = ?", [9]);
  console.log("none:", none === null);
  const updated = await execute(db, "UPDATE items SET note = ?", ["x"]);
  console.log("updated", updated);
  try {
    await execute(db, "INSERT INTO items VALUES (?, ?, ?)", [1, "again", null]);
  } catch (e) {
    if (e instanceof DatabaseError) console.log("DatabaseError", e.code, e.message);
  }
  await execute(db, "INSERT INTO items VALUES (?, ?, ?)", [3, null, null]);
  try {
    await query<Item>(db, "SELECT id, name, note FROM items WHERE id = ?", [3]);
  } catch (e) {
    if (e instanceof RowError) console.log("RowError:", e.message);
  }
}

async function main(): Promise<void> throws DatabaseError | IoError | RowError {
  try {
    const db = await Sqlite.open(":memory:");
    await portable(db);
  } catch (e) {
    console.log("unexpected:", e.message);
  }
}
// case: db_on_postgres
// expect: server: UPDATE items SET name = $1 WHERE id = $2 AND note <> '?' AND "?" = $3
// expect: postgres updated 2
// expect: server: fail
// expect: DatabaseError 23505 duplicate key value violates unique constraint
// std:postgres's Pool as std:db's Database: each ? outside a quoted string or name is numbered as
// Postgres reads it, and the server's error is a DatabaseError with its SQLSTATE. A stand-in
// server prints each statement and answers it with a count, or an error for "fail".
import { execute, DatabaseError, type Database } from "std:db";
import { Pool } from "std:postgres";

function message(kind: u8, body: u8[]): u8[] {
  const n = (body.length as i64) + 4;
  let out: u8[] = [kind, ((n >> 24) & 255) as u8, ((n >> 16) & 255) as u8, ((n >> 8) & 255) as u8, (n & 255) as u8];
  for (const b of body) out.push(b);
  return out;
}

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function length(b: Ref<u8[]>, at: usize): usize {
  return (((b[at] as i64) << 24) | ((b[at + 1] as i64) << 16) | ((b[at + 2] as i64) << 8) | (b[at + 3] as i64)) as usize;
}

async function postgres(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    let got: u8[] = [];
    let started = false;
    let failing = false;
    while (true) {
      const more = await conn.read(65536);
      if (more.length === 0) return;
      for (const b of more) got.push(b);
      let at: usize = 0;
      let reply: u8[] = [];
      while (true) {
        if (!started) {
          if (got.length < 4 || got.length < length(got, 0)) break;
          at = length(got, 0);
          started = true;
          for (const b of message(82, [0, 0, 0, 0])) reply.push(b);
          for (const b of message(90, [73])) reply.push(b);
          continue;
        }
        if (got.length < at + 5 || got.length < at + 1 + length(got, at + 1)) break;
        const kind = got[at];
        const body = got.slice((at + 5) as i64, (at + 1 + length(got, at + 1)) as i64);
        if (kind === 80) {
          const sql = new TextDecoder().decode(body).split("\0")[1].clone();
          console.log("server:", sql);
          failing = sql === "fail";
        } else if (kind === 83) {
          if (failing) {
            let fields: u8[] = [67];
            for (const b of cstring("23505")) fields.push(b);
            fields.push(77);
            for (const b of cstring("duplicate key value violates unique constraint")) fields.push(b);
            fields.push(0);
            for (const b of message(69, fields)) reply.push(b);
          } else for (const b of message(67, cstring("UPDATE 2"))) reply.push(b);
          for (const b of message(90, [73])) reply.push(b);
        }
        at = at + 1 + length(got, at + 1);
      }
      got.splice(0, at as i64);
      if (reply.length > 0) await conn.write(reply);
    }
  } catch (e) {
    console.log("the stand-in server failed: " + e.message);
  }
}

async function portable(db: Ref<Database>): Promise<void> throws DatabaseError | IoError {
  const updated = await execute(db, "UPDATE items SET name = ? WHERE id = ? AND note <> '?' AND \"?\" = ?", ["tea", 1, 2]);
  console.log(db.dialect(), "updated", updated);
  try {
    await execute(db, "fail");
  } catch (e) {
    if (e instanceof DatabaseError) console.log("DatabaseError", e.code, e.message);
  }
}

async function main(): Promise<void> {
  try {
    const listener = await TcpListener.bind("127.0.0.1", 0);
    const url = "postgres://golden@127.0.0.1:" + String(listener.port) + "/golden";
    spawn(postgres(listener));
    const pool = await Pool.connect(url);
    await portable(pool);
  } catch (e) {
    console.log("unexpected:", e.message);
  }
}
