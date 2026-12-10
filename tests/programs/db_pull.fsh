// The types `fishc db pull` writes, used as written: rows read through std:sqlite, and the DB type
// std:query's Kysely takes. tests/unit/dbpull.fsh runs the command itself.
// case: db_pull_sqlite_rows
// expect: 1 Ann 30 1.5 [ 1, 2 ] 2024-01-02 A
// expect: 2 Bo null null null null null
// expect: 2
// expect: select "owner", "species" from "pet" where "owner" = ? cat
import { Database, RowError, SqliteError } from "std:sqlite";
import { Kysely } from "std:query";
// Written by `fishc db pull` from a SQLite database; run it again when the schema changes.
export type Named = { name: string | null };
export type Person = { id: i64; name: string; age: i64 | null; score: f64 | null; pic: u8[] | null; born: string | null; "first name": string | null };
export type Pet = { owner: i64; species: string | null };
export type DB = { named: Named; person: Person; pet: Pet };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(`create table person (id integer primary key, name text not null, age int, score real, pic blob, born date, "first name" varchar(20));
create table pet (owner integer not null, species text);
create view named as select name from person;
insert into person (name, age, score, pic, born, "first name") values ('Ann', 30, 1.5, x'0102', '2024-01-02', 'A'), ('Bo', null, null, null, null, null);
insert into pet values (1, 'cat');`);
  const people = await db.query<Person>("select * from person");
  for (const p of people) console.log(p.id, p.name, p.age, p.score, p.pic, p.born, p["first name"]);
  const named = await db.query<Named>("select * from named");
  console.log(named.length);
  const q = new Kysely<DB>({ dialect: "sqlite" }).selectFrom("pet").select(["owner", "species"]).where("owner", "=", 1).compile();
  const pets = await db.executeQuery(q);
  console.log(q.sql, pets[0]!.species);
}

// case: db_pull_untyped_column
// expect: {"k":1}
// expect: null
// expect: 3
// expect: [ 1 ]
// A SQLite column declared with no type holds any value, so it is pulled as Json, as Postgres's
// json and jsonb columns are.
import { Database, RowError, SqliteError } from "std:sqlite";
export type Doc = { body: Json | null };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(`create table doc (body); insert into doc values ('{"k":1}'), (null), (3), (x'01');`);
  const docs = await db.query<Doc>("select body from doc");
  for (const d of docs) console.log(d.body);
}
