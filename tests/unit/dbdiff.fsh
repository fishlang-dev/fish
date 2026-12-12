// `fishc db diff`: table types and databases compared, the SQL between them, renames asked about,
// then the command against a SQLite file, its migration applied and diffed again.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { Database } from "std:sqlite";
import {
  databaseTables,
  diffSql,
  typeTables,
  type Table,
} from "../../src/dbdiff.fsh";
import type { DbColumn } from "../../src/dbpull.fsh";
import { fishc, ran, removed, same, scratch, write } from "./support.fsh";

const OLD = `export type Users = { id: i64; name: string; email: string | null };
export type Posts = { id: i64; body: string };
export type DB = { users: Users; posts: Posts };
`;

const NEW = `export type Users = { id: i64; full_name: string; email: string; age: i32 | null };
export interface Articles { id: i64; body: string }
export type DB = { users: Users; articles: Articles; tags: { label: "a" | "b"; note?: Json } };
`;

function tables(dialect: "postgres" | "sqlite", src: string): Table[] {
  try {
    return typeTables(dialect, "db.fsh", src);
  } catch (e) {
    assert(false, `the types didn't read: ${e.message}`);
    return [];
  }
}

test("Postgres SQL with each rename confirmed", () => {
  same(
    diffSql(
      "postgres",
      tables("postgres", OLD),
      tables("postgres", NEW),
      (_q: string) => true,
    ),
    [
      'ALTER TABLE "posts" RENAME TO "articles";',
      'CREATE TABLE "tags" (',
      '  "label" text NOT NULL,',
      '  "note" jsonb',
      ");",
      'ALTER TABLE "users" RENAME COLUMN "name" TO "full_name";',
      'ALTER TABLE "users" ALTER COLUMN "email" SET NOT NULL;',
      'ALTER TABLE "users" ADD COLUMN "age" int4;',
      "",
    ].join("\n"),
    "renamed",
  );
});

test("Postgres SQL with each rename refused: made anew and dropped", () => {
  same(
    diffSql(
      "postgres",
      tables("postgres", OLD),
      tables("postgres", NEW),
      (_q: string) => false,
    ),
    [
      'CREATE TABLE "articles" (',
      '  "id" int8 NOT NULL,',
      '  "body" text NOT NULL',
      ");",
      'CREATE TABLE "tags" (',
      '  "label" text NOT NULL,',
      '  "note" jsonb',
      ");",
      '-- "users"."full_name" is NOT NULL with no default, so adding it fails while "users" has rows.',
      'ALTER TABLE "users" ADD COLUMN "full_name" text NOT NULL;',
      'ALTER TABLE "users" ALTER COLUMN "email" SET NOT NULL;',
      'ALTER TABLE "users" ADD COLUMN "age" int4;',
      'ALTER TABLE "users" DROP COLUMN "name";',
      'DROP TABLE "posts";',
      "",
    ].join("\n"),
    "refused",
  );
});

test("a Postgres column's type changed, and nothing for matching tables", () => {
  const a = tables(
    "postgres",
    "type DB = { t: { n: i64; s: string | null } };",
  );
  const b = tables("postgres", "type DB = { t: { n: f64; s: string } };");
  same(
    diffSql("postgres", a, b, (_q: string) => true),
    'ALTER TABLE "t" ALTER COLUMN "n" TYPE float8 USING "n"::float8;\nALTER TABLE "t" ALTER COLUMN "s" SET NOT NULL;\n',
    "changed",
  );
  same(
    diffSql("postgres", a, a, (_q: string) => true),
    "",
    "the same",
  );
});

test("SQLite remakes a table whose column changes in a way it can't alter", () => {
  same(
    diffSql(
      "sqlite",
      tables("sqlite", OLD),
      tables("sqlite", NEW),
      (_q: string) => true,
    ),
    [
      "PRAGMA legacy_alter_table=OFF;",
      'ALTER TABLE "posts" RENAME TO "articles";',
      'CREATE TABLE "tags" (',
      '  "label" TEXT NOT NULL,',
      '  "note"',
      ");",
      'CREATE TABLE "__new_users" (',
      '  "id" INTEGER NOT NULL,',
      '  "full_name" TEXT NOT NULL,',
      '  "email" TEXT NOT NULL,',
      '  "age" INTEGER',
      ");",
      'INSERT INTO "__new_users" ("id", "full_name", "email") SELECT "id", "name", "email" FROM "users";',
      "PRAGMA legacy_alter_table=ON;",
      'DROP TABLE "users";',
      'ALTER TABLE "__new_users" RENAME TO "users";',
      "PRAGMA legacy_alter_table=OFF;",
      "",
    ].join("\n"),
    "sqlite",
  );
});

test("a database's views, migrations table and Postgres arrays", () => {
  const columns: DbColumn[] = [
    { table: "fish_migrations", column: "version", type: "int8", nullable: 0 },
    { table: "t", column: "tags", type: "_text", nullable: 1 },
    { table: "v", column: "x", type: "int8", nullable: 1 },
  ];
  const found = databaseTables(columns, ["v"]);
  same(
    `${found.length} ${found[0]!.name} ${found[0]!.columns[0]!.type}`,
    "1 t text[]",
    "tables",
  );
});

test("table types that can't be read say where", () => {
  const cases: [string, string][] = [
    [
      "type Users = { id: i64 };",
      "db.fsh: there's no DB type naming the tables",
    ],
    [
      "type DB = { users: Users };",
      "db.fsh:1:20: `users`'s row type isn't an object type",
    ],
    [
      "type DB = { t: { at: Date } };",
      "db.fsh:1:22: `t.at`'s type has no SQL column type",
    ],
  ];
  for (const [src, want] of cases) {
    let message = "";
    try {
      typeTables("postgres", "db.fsh", src);
    } catch (e) {
      message = e.message;
    }
    assert(message.startsWith(want), `${src}: ${message}`);
  }
});

test(
  "fishc db diff against a SQLite file asks on renames, and its SQL brings the database level",
  async () => {
    const dir = scratch("fish-dbdiff-");
    try {
      const file = join(dir, "app.db");
      const db = await Database.open(file);
      await db.exec(`create table users (id integer primary key, name text not null, email text);
create table posts (id integer primary key, body text not null);
create table fish_migrations (version integer primary key, name text not null);
create view bodies as select body from posts;
insert into users (name, email) values ('Ann', 'ann@example.com');`);
      await db.close();
      writeFileSync(join(dir, "new.fsh"), NEW);
      const asked =
        'fishc db diff: is the table "posts" renamed to "articles"? [y/n] fishc db diff: is "users"."name" renamed to "full_name"? [y/n] ';
      const got = fishc(
        dir,
        ["db", "diff", "app.db", "new.fsh", "-o", "001_next.sql"],
        "y\nyes\n",
      );
      ran(got, 0, "", asked, "the diff");
      const migration = await Database.open(file);
      await migration.exec(readFileSync(join(dir, "001_next.sql"), "utf8"));
      await migration.close();
      ran(
        fishc(dir, ["db", "diff", "app.db", "new.fsh"], ""),
        0,
        "",
        "fishc db diff: no changes\n",
        "after the migration",
      );
      ran(
        fishc(dir, ["db", "diff", "app.db", "new.fsh"], "maybe\n"),
        0,
        "",
        "fishc db diff: no changes\n",
        "no question once level",
      );
    } catch (e) {
      assert(false, e.message);
    }
    removed(dir);
  },
  { timeout: 300_000 },
);

test("fishc db diff between two type files stops when no answer comes", () => {
  const dir = scratch("fish-dbdiff-");
  write(join(dir, "old.fsh"), OLD);
  write(join(dir, "new.fsh"), NEW);
  const question = 'is the table "posts" renamed to "articles"?';
  ran(
    fishc(dir, ["db", "diff", "old.fsh", "new.fsh"], ""),
    2,
    "",
    `fishc db diff: ${question} [y/n] \nfishc db diff: ${question} answer y or n on standard input\n`,
    "no answer",
  );
  ran(
    fishc(dir, ["db", "diff", "old.fsh", "new.fsh", "--dialect", "mysql"], ""),
    2,
    "",
    "fishc db diff: 'mysql' isn't a dialect; give postgres or sqlite\n",
    "a dialect",
  );
  ran(
    fishc(dir, ["db", "diff", "old.fsh", "none.db"], ""),
    2,
    "",
    "fishc db diff: there's no SQLite database at 'none.db'; give the path of one, or a postgres:// URL\n",
    "a missing database",
  );
  removed(dir);
});
