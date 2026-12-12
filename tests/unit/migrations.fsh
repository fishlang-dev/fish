// std:migrations: migrations embedded in a binary with std:comptime's readText and applied to
// SQLite, and applied to a throwaway Postgres when one is installed. tests/programs/migrations.fsh
// covers SQLite's order, rollback and refusals.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { built, freePort, removed, same, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// A package whose fish.toml lets comptime read its migrations, with two of them written.
function pkg(): string {
  const dir = scratch("fish-migrations-");
  write(
    join(dir, "fish.toml"),
    '[package]\nname = "m"\nversion = "0.1.0"\n\n[comptime]\nreads = ["migrations/*.sql"]\n',
  );
  try {
    mkdirSync(join(dir, "migrations"));
  } catch (e) {
    assert(false, `can't make the migrations directory: ${e.message}`);
  }
  write(
    join(dir, "migrations", "001_users.sql"),
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL);\n",
  );
  write(
    join(dir, "migrations", "002_ann.sql"),
    "INSERT INTO users (name) VALUES ('ann');\n-- the first user",
  );
  return dir;
}

test(
  "migrations embedded with readText apply from the binary alone, once",
  () => {
    const dir = pkg();
    const binary = built(
      dir,
      "main",
      `import { readText } from "std:comptime";
import { Database, RowError, SqliteError } from "std:sqlite";
import { type Migration, type MigrationError } from "std:migrations";

const MIGRATIONS: Migration[] = [
  { name: "001_users.sql", sql: readText("migrations/001_users.sql") },
  { name: "002_ann.sql", sql: readText("migrations/002_ann.sql") },
];

async function main(): Promise<void> throws SqliteError | RowError | MigrationError {
  const db = await Database.open(process.argv[2]);
  const applied = await db.migrate(MIGRATIONS);
  const users = await db.query<{ name: string }>("SELECT name FROM users");
  console.log(applied, users.length);
}
`,
    );
    // The files are gone once the binary is built: what it applies is what it holds.
    removed(join(dir, "migrations"));
    const db = join(dir, "app.db");
    const first = spawnSync(binary, [db]);
    same(
      text(first.stdout) + text(first.stderr),
      "[ '001_users.sql', '002_ann.sql' ] 1\n",
      "the first run",
    );
    const second = spawnSync(binary, [db]);
    same(text(second.stdout) + text(second.stderr), "[] 1\n", "the second run");
    removed(dir);
  },
  { timeout: 60_000 },
);

// Applies, applies again, fails a migration, then races two pools applying the same ten.
function againstPostgres(): string {
  return `import { Pool, PostgresError, RowError } from "std:postgres";
import { type Migration, type MigrationError } from "std:migrations";

async function race(url: string): Promise<i64> {
  try {
    const pool = await Pool.connect(url);
    let list: Migration[] = [];
    for (let i: i64 = 3; i <= 12; i++) list.push({ name: String(i) + "_t.sql", sql: "CREATE TABLE t" + String(i) + " (x int); SELECT pg_sleep(0.01);" });
    const applied = await pool.migrate(list);
    return applied.length as i64;
  } catch (e) {
    console.log("failed", e.message);
    return -1000;
  }
}

async function main(): Promise<void> throws PostgresError | RowError | MigrationError | IoError | AbortError | TypeError {
  const url = process.argv[2];
  const pool = await Pool.connect(url);
  const migrations: Migration[] = [
    { name: "001_users.sql", sql: "CREATE TABLE users (id SERIAL PRIMARY KEY, name TEXT NOT NULL);\\n-- the users" },
    { name: "002_ann.sql", sql: "INSERT INTO users (name) VALUES ('ann')" },
  ];
  const applied = await pool.migrate(migrations);
  console.log("applied", applied);
  const again = await pool.migrate(migrations);
  console.log("again", again);
  let broken = migrations.clone();
  broken.push({ name: "013_bad.sql", sql: "INSERT INTO users (name) VALUES ('bob'); INSERT INTO nowhere VALUES (1);" });
  try {
    await pool.migrate(broken);
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message);
  }
  const users = await pool.query<{ name: string }>("SELECT name FROM users ORDER BY id");
  console.log("users", users.map((u) => u.name));
  const open = await pool.queryOne<{ n: i64 }>("SELECT count(*) AS n FROM pg_stat_activity WHERE state LIKE 'idle in transaction%'");
  if (open !== null) console.log("idle in transaction", open.n);
  const a = spawn(race(url));
  const b = spawn(race(url));
  const one = await a;
  const two = await b;
  console.log("raced", one + two);
  const records = await pool.queryOne<{ n: i64 }>("SELECT count(*) AS n FROM fish_migrations");
  if (records !== null) console.log("records", records.n);
}
`;
}

// Where Postgres's binaries are: Homebrew's postgresql@17, else the directory of initdb on PATH.
function pgBin(): string {
  if (existsSync("/opt/homebrew/opt/postgresql@17/bin/initdb"))
    return "/opt/homebrew/opt/postgresql@17/bin";
  const found = text(
    spawnSync("sh", ["-c", "command -v initdb"]).stdout,
  ).trim();
  return found === "" ? "" : found.slice(0, found.lastIndexOf("/") as i64);
}

test(
  "a real Postgres: applied once in order, a failure rolled back, two pools racing apply each once",
  () => {
    const bin = pgBin();
    if (bin === "")
      skip(
        "no initdb found, in /opt/homebrew/opt/postgresql@17/bin or on PATH",
      );
    const tmp = scratch("fish-migrations-");
    const binary = built(tmp, "pg", againstPostgres());
    const port = freePort();
    const script = `tmp=$1 bin=$2 port=$3
dir="$tmp/cluster"
"$bin/initdb" -D "$dir" -U fish --auth=trust -E UTF8 --no-locale > "$tmp/initdb.log" 2>&1 || { echo "initdb failed: $(cat "$tmp/initdb.log")"; exit 1; }
LC_ALL=\${LC_ALL:-C} "$bin/pg_ctl" -D "$dir" -o "-p $port -k $tmp -c listen_addresses=127.0.0.1" -l "$tmp/postgres.log" -w start > /dev/null 2>&1 || { echo "pg_ctl start failed: $(cat "$tmp/postgres.log")"; exit 1; }
trap '"$bin/pg_ctl" -D "$dir" -m immediate stop > /dev/null 2>&1' EXIT
"$4" "postgres://fish@127.0.0.1:$port/postgres" 2>&1`;
    const run = spawnSync("sh", [
      "-c",
      script,
      "sh",
      tmp,
      bin,
      `${port}`,
      binary,
    ]);
    removed(tmp);
    same(
      text(run.stdout),
      [
        "applied [ '001_users.sql', '002_ann.sql' ]",
        "again []",
        "PostgresError 42P01 the migration '013_bad.sql' failed: relation \"nowhere\" does not exist",
        "users [ 'ann' ]",
        "idle in transaction 0",
        "raced 10",
        "records 12",
        "",
      ].join("\n"),
      "the program's output",
    );
  },
  { timeout: 120_000 },
);
