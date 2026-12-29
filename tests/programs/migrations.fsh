// std:migrations, applied by std:sqlite's Database.migrate on databases in memory; the Postgres
// side and migrations embedded with readText are in tests/unit/migrations.fsh.
// case: migrations_sqlite_once_in_order
// expect: applied [ '1_users.sql', '2_ann.sql', '10_bob.sql' ]
// expect: again []
// expect: users [ 'ann', 'bob' ]
// expect: recorded 1 1_users.sql
// expect: recorded 2 2_ann.sql
// expect: recorded 10 10_bob.sql
// Migrations apply in the order of their numbers, not their names, each once: a second run applies
// none, and one ending in a comment still ends.
import { Database, RowError, SqliteError } from "std:sqlite";
import { type Migration, type MigrationError } from "std:migrations";

async function main(): Promise<void> throws SqliteError | RowError | MigrationError {
  const db = await Database.open(":memory:");
  const migrations: Migration[] = [
    { name: "10_bob.sql", sql: "INSERT INTO users (name) VALUES ('bob');" },
    { name: "1_users.sql", sql: "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL);\n-- the users" },
    { name: "2_ann.sql", sql: "INSERT INTO users (name) VALUES ('ann')" },
  ];
  const applied = await db.migrate(migrations);
  console.log("applied", applied);
  const again = await db.migrate(migrations);
  console.log("again", again);
  const users = await db.query<{ name: string }>("SELECT name FROM users ORDER BY id");
  console.log("users", users.map((u) => u.name));
  const recorded = await db.query<{ version: i64; name: string }>("SELECT version, name FROM fish_migrations ORDER BY version");
  for (const r of recorded) console.log("recorded", r.version, r.name);
}
// case: migrations_sqlite_failure_rolls_back
// expect: SqliteError 1 the migration '002_broken.sql' failed: no such table: nowhere
// expect: users [ 'ann' ]
// expect: recorded [ 1 ]
// expect: applied [ '002_fixed.sql' ]
// A migration that fails is undone with its record, the ones before it stay, and a fixed one
// applies on the next run.
import { Database, RowError, SqliteError } from "std:sqlite";
import { type Migration, type MigrationError } from "std:migrations";

async function main(): Promise<void> throws SqliteError | RowError | MigrationError {
  const db = await Database.open(":memory:");
  const broken: Migration[] = [
    { name: "001_users.sql", sql: "CREATE TABLE users (name TEXT); INSERT INTO users VALUES ('ann');" },
    { name: "002_broken.sql", sql: "INSERT INTO users VALUES ('bob'); INSERT INTO nowhere VALUES (1);" },
  ];
  try {
    await db.migrate(broken);
  } catch (e) {
    if (e instanceof SqliteError) console.log("SqliteError", e.code, e.message);
  }
  const users = await db.query<{ name: string }>("SELECT name FROM users");
  console.log("users", users.map((u) => u.name));
  const recorded = await db.query<{ version: i64 }>("SELECT version FROM fish_migrations");
  console.log("recorded", recorded.map((r) => r.version));
  const fixed: Migration[] = [
    { name: "001_users.sql", sql: "CREATE TABLE users (name TEXT); INSERT INTO users VALUES ('ann');" },
    { name: "002_fixed.sql", sql: "INSERT INTO users VALUES ('bob');" },
  ];
  const applied = await db.migrate(fixed);
  console.log("applied", applied);
}
// case: migrations_refused_names
// expect: MigrationError the migration 'users.sql' has no version: name it with a number in front, as 001_create_users.sql
// expect: MigrationError the migrations '1_a.sql' and '01_b.sql' are both version 1; give each its own number
// expect: MigrationError the migration '3_it's\.sql' has a backslash in its name; rename it without one
// expect: tables 0
// A name with no number, two of one number, or a backslash is refused before anything runs; a
// name given as a path counts from its last '/'.
import { Database, RowError, SqliteError } from "std:sqlite";
import { MigrationError, type Migration } from "std:migrations";

async function attempt(db: Ref<Database>, migrations: Migration[]): Promise<void> throws SqliteError | RowError {
  try {
    await db.migrate(migrations);
    console.log("applied");
  } catch (e) {
    if (e instanceof MigrationError) console.log("MigrationError", e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await attempt(db, [{ name: "users.sql", sql: "" }]);
  await attempt(db, [{ name: "1_a.sql", sql: "" }, { name: "migrations/01_b.sql", sql: "" }]);
  await attempt(db, [{ name: "3_it's\\.sql", sql: "" }]);
  const tables = await db.query<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table'");
  console.log("tables", tables.length);
}
// case: migrations_read_from_a_directory
// expect: [ '1_a.sql', '2_b.sql' ]
// expect: rows 1
// readMigrations reads a directory's .sql files, passing over the rest, in version order.
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { Database, RowError, SqliteError } from "std:sqlite";
import { readMigrations, type MigrationError } from "std:migrations";

async function main(): Promise<void> throws SqliteError | RowError | MigrationError | IoError {
  const dir = mkdtempSync("/tmp/fish-migrations-");
  writeFileSync(dir + "/2_b.sql", "INSERT INTO t VALUES (1);");
  writeFileSync(dir + "/1_a.sql", "CREATE TABLE t (x INTEGER);");
  writeFileSync(dir + "/README.md", "not a migration");
  const migrations = await readMigrations(dir);
  rmSync(dir, { recursive: true });
  console.log(migrations.map((m) => m.name));
  const db = await Database.open(":memory:");
  await db.migrate(migrations);
  const rows = await db.query<{ x: i64 }>("SELECT x FROM t");
  console.log("rows", rows.length);
}
// case: migrations_quote_and_comment
// A migration name with a single quote is escaped in the record insert, and SQL ending in a
// line comment without a trailing newline still commits cleanly.
// expect: applied ["1_user's_table.sql"]
// expect: recorded 1_user's_table.sql
// expect: rows 1
import { Database, RowError, SqliteError } from "std:sqlite";
import { type Migration, type MigrationError } from "std:migrations";

async function main(): Promise<void> throws SqliteError | RowError | MigrationError {
  const db = await Database.open(":memory:");
  const migrations: Migration[] = [
    { name: "1_user's_table.sql", sql: "CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (7) -- trailing comment" },
  ];
  const applied = await db.migrate(migrations);
  console.log("applied", JSON.stringify(applied));
  const rec = await db.query<{ name: string }>("SELECT name FROM fish_migrations");
  console.log("recorded", rec[0]!.name);
  const rows = await db.query<{ x: i64 }>("SELECT x FROM t");
  console.log("rows", rows.length);
}
