// `fishc db check`: reading EXPLAIN's whole-table scans, and a run against a throwaway Postgres when
// one is installed, warning on the queries no index serves and on Postgres's own errors.
import { spawnSync } from "std:child_process";
import { existsSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { filtered, fullScans } from "../../src/dbcheck.fsh";
import { fishc, freePort, removed, same, scratch, text } from "./support.fsh";

test("a plan's whole-table scans, with their filters, and whether each is the whole plan", () => {
  const scans = fullScans([
    "Seq Scan on users  (cost=0.00..25.00 rows=6 width=40)",
    "  Filter: (email = $1)",
  ]);
  same(
    JSON.stringify(scans),
    `[{"filter":"(email = $1)","table":"users","top":true}]`,
    "a filtered scan",
  );
  const joined = fullScans([
    "Hash Join  (cost=1.00..2.00 rows=1 width=32)",
    "  Hash Cond: (o.user_id = u.id)",
    "  ->  Seq Scan on orders o  (cost=0.00..1.00 rows=1 width=8)",
    "        Filter: (total > $1)",
    "  ->  Hash  (cost=1.00..1.00 rows=1 width=40)",
    "        ->  Seq Scan on users u  (cost=0.00..1.00 rows=1 width=40)",
  ]);
  same(
    JSON.stringify(joined),
    `[{"filter":"(total > $1)","table":"orders","top":false},{"filter":"","table":"users","top":false}]`,
    "a join's scans",
  );
  same(
    JSON.stringify(
      fullScans([
        "Index Scan using users_pkey on users",
        "  Index Cond: (id = $1)",
      ]),
    ),
    "[]",
    "an index scan",
  );
});

test("the columns a filter names, as whole words", () => {
  const columns = ["id", "email", "user_id", "total"];
  same(
    filtered("((email = $1) AND (total > $2))", columns).join(" "),
    "email total",
    "two columns",
  );
  same(
    filtered("(lower(email) = $1)", columns).join(" "),
    "email",
    "inside a function call",
  );
  same(
    filtered("(user_id = $1)", columns).join(" "),
    "user_id",
    "not id inside user_id",
  );
});

// Where Postgres's binaries are: Homebrew's postgresql@17, else the directory of initdb on PATH.
function pgBin(): string {
  if (existsSync("/opt/homebrew/opt/postgresql@17/bin/initdb"))
    return "/opt/homebrew/opt/postgresql@17/bin";
  const found = text(
    spawnSync("sh", ["-c", "command -v initdb"]).stdout,
  ).trim();
  return found === "" ? "" : found.slice(0, found.lastIndexOf("/") as i64);
}

const SCHEMA = `CREATE TABLE users (id BIGINT PRIMARY KEY, email TEXT NOT NULL);
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price REAL);
`;

const PROGRAM = `import { sql } from "std:query";

type User = { id: i64; email: string };

export function byEmail(email: string) {
  return sql<User>\`select id, email from users where email = \${email}\`;
}

export function byName(name: string) {
  return sql<{ id: i64 }>\`select id from items where name = \${name}\`;
}

export function everything() {
  return sql<{ id: i64 }>\`select id from items\`;
}

function main(): void {
  const _a = byEmail("a@b.c");
  const _b = byName("pen");
  const _c = everything();
}
`;

function put(path: string, body: string): void {
  try {
    writeFileSync(path, body);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

test(
  "a real Postgres: a filter no index serves and a whole-table read warned about, an indexed one not",
  () => {
    const bin = pgBin();
    if (bin === "")
      skip(
        "no initdb found, in /opt/homebrew/opt/postgresql@17/bin or on PATH",
      );
    const dir = scratch("fish-db-check-");
    put(
      join(dir, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[sql]\nschema = "schema.sql"\n`,
    );
    put(join(dir, "schema.sql"), SCHEMA);
    put(join(dir, "main.fsh"), PROGRAM);
    const port = freePort();
    const script = `dir=$1 bin=$2 port=$3
"$bin/initdb" -D "$dir/cluster" -U fish --auth=trust -E UTF8 --no-locale > "$dir/initdb.log" 2>&1 || { echo "initdb failed: $(cat "$dir/initdb.log")"; exit 1; }
LC_ALL=\${LC_ALL:-C} "$bin/pg_ctl" -D "$dir/cluster" -o "-p $port -k $dir -c listen_addresses=127.0.0.1" -l "$dir/postgres.log" -w start > /dev/null 2>&1 || { echo "pg_ctl start failed: $(cat "$dir/postgres.log")"; exit 1; }
"$bin/psql" -h 127.0.0.1 -p "$port" -U fish -d postgres -qAt -f "$dir/schema.sql" -c "CREATE INDEX ON items (name)" > /dev/null`;
    const up = spawnSync("sh", ["-c", script, "sh", dir, bin, `${port}`]);
    same(text(up.stdout), "", "starting Postgres");
    const got = fishc(dir, [
      "db",
      "check",
      "main.fsh",
      "--url",
      `postgres://fish@127.0.0.1:${port}/postgres`,
    ]);
    const strict = fishc(dir, [
      "db",
      "check",
      "main.fsh",
      "--strict",
      "--url",
      `postgres://fish@127.0.0.1:${port}/postgres`,
    ]);
    spawnSync("sh", [
      "-c",
      `"$1/pg_ctl" -D "$2/cluster" -m immediate stop`,
      "sh",
      bin,
      dir,
    ]);
    removed(dir);
    assert(got.code === 0, `exit ${got.code}: ${got.err}`);
    assert(
      got.err.includes(
        "warning[W0019]: this query reads every row of 'users' to filter on (email = $1), and no index starts with email",
      ),
      got.err,
    );
    assert(
      got.err.includes(
        "warning[W0019]: this query reads every row of 'items'; add a WHERE",
      ),
      got.err,
    );
    assert(!got.err.includes("filter on (name = $1)"), got.err);
    assert(
      got.err.endsWith(
        "fishc db check: planned 3 queries: 2 warnings, 0 errors\n",
      ),
      got.err,
    );
    assert(
      strict.code === 1,
      `--strict exits 1 on warnings, not ${strict.code}`,
    );
  },
  { timeout: 300_000 },
);

test("db check without a database to plan against says how to give one", () => {
  const dir = scratch("fish-db-check-");
  put(join(dir, "main.fsh"), "function main(): void {}\n");
  const got = fishc(dir, ["db", "check", "main.fsh"]);
  removed(dir);
  assert(
    got.code !== 0 &&
      got.err.includes("--url <postgres url>, or set DATABASE_URL"),
    got.err,
  );
});
