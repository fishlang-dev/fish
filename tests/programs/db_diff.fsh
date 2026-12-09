// The SQL `fishc db diff` writes, applied as written: a SQLite table remade to change a column's
// nullability, its rows copied across under a renamed column, then read with the new row type.
// tests/unit/dbdiff.fsh runs the command itself.
// case: db_diff_sqlite_rebuild
// expect: 1 Ann ann@example.com null
// expect: 1 hello
import { Database, RowError, SqliteError } from "std:sqlite";
export type Users = { id: i64; full_name: string; email: string; age: i64 | null };
export type Articles = { id: i64; body: string };

const MIGRATION = `ALTER TABLE "posts" RENAME TO "articles";
CREATE TABLE "__new_users" (
  "id" INTEGER NOT NULL,
  "full_name" TEXT NOT NULL,
  "email" TEXT NOT NULL,
  "age" INTEGER
);
INSERT INTO "__new_users" ("id", "full_name", "email") SELECT "id", "name", "email" FROM "users";
DROP TABLE "users";
ALTER TABLE "__new_users" RENAME TO "users";
`;

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(`create table users (id integer primary key, name text not null, email text);
create table posts (id integer primary key, body text not null);
insert into users (name, email) values ('Ann', 'ann@example.com');
insert into posts (body) values ('hello');`);
  await db.exec(MIGRATION);
  const users = await db.query<Users>("select * from users");
  for (const u of users) console.log(u.id, u.full_name, u.email, u.age);
  const articles = await db.query<Articles>("select * from articles");
  for (const a of articles) console.log(a.id, a.body);
}
