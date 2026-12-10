// N+1 queries: a database query inside a loop over the rows of another query warns, suggesting a
// join or a DataLoader.
// case: n_plus_one_for_of
// expect: ann hi
// expect: bo yo
// expect: hi
// expect: yo
// warning: n_plus_one_for_of.fsh:22:21: warning[W0020]: a database query inside a loop over query results runs once per row
// warning: n_plus_one_for_of.fsh:28:21: warning[W0020]: a database query inside a loop over query results runs once per row
// note: the loop goes over the results of this query
// A query per row of a for...of over query results warns, a prepared statement's too, with a note at the rows.
import { Database, RowError, SqliteError } from "std:sqlite";

type User = { id: i64; name: string };
type Post = { title: string };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table users (id integer primary key, name text)");
  await db.run("create table posts (author integer, title text)");
  await db.run("insert into users (name) values ('ann'), ('bo')");
  await db.run("insert into posts values (1, 'hi'), (2, 'yo')");
  const users = await db.query<User>("select id, name from users order by id");
  for (const u of users) {
    const p = await db.queryOne<Post>("select title from posts where author = ?", [u.id]);
    if (p !== null) console.log(u.name, p.title);
  }
  const titles = await db.prepare("select title from posts where author = ?");
  const again = await db.query<User>("select id, name from users order by id");
  for (const u of again) {
    const p = await titles.get<Post>([u.id]);
    if (p !== null) console.log(p.title);
  }
}
// case: n_plus_one_counting
// expect: 2
// warning: n_plus_one_counting.fsh:16:11: warning[W0020]: a database query inside a loop over query results runs once per row
// note: the loop goes over the results of this query
// A counting loop over rows a callback filtered warns at the query it runs per row.
import { Database, RowError, SqliteError } from "std:sqlite";

type User = { id: i64; name: string };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table users (id integer primary key, name text, seen integer)");
  await db.run("insert into users (name, seen) values ('ann', 0), ('bo', 0)");
  const users = await db.query<User>("select id, name from users order by id");
  const named = users.filter((u) => u.name !== "");
  for (let k: usize = 0; k < named.length; k++) {
    await db.run("update users set seen = 1 where id = ?", [named[k].id]);
  }
  const seen = await db.query<User>("select id, name from users where seen = 1");
  console.log(seen.length);
}
// case: n_plus_one_quiet
// expect: u1 hi
// expect: u2 yo
// warning: n_plus_one_quiet.fsh:18:9: warning[W0001]: unused variable 'unused'
// A join fetches the rows at once, and a loop over values no query returned may query: neither warns.
import { Database, RowError, SqliteError } from "std:sqlite";

type Row = { name: string; title: string };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table users (id integer primary key, name text)");
  await db.run("create table posts (author integer, title text)");
  const ids: i64[] = [1, 2];
  for (const id of ids) await db.run("insert into users (id, name) values (?, ?)", [id, "u" + id.toString()]);
  await db.run("insert into posts values (1, 'hi'), (2, 'yo')");
  const rows = await db.query<Row>("select users.name, posts.title from users join posts on posts.author = users.id order by users.id");
  for (const r of rows) console.log(r.name, r.title);
  const unused = 1;
}
