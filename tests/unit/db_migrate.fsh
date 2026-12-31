// `fishc db migrate`: URL credential redaction, migration loading, checksum drift detection,
// confirmation gating, and end-to-end SQLite runs (--status, --dry-run, --yes, interactive).
import { existsSync, mkdirSync } from "std:fs";
import { join } from "std:path";
import { Database } from "std:sqlite";
import {
  extractDbSecrets,
  loadMigrationsDir,
  migrationChecksum,
  parseDbTarget,
  redactDbUrl,
  resolveMigrationsDir,
  runDbMigrate,
  sanitizeDbError,
} from "../../src/dbmigrate.fsh";
import { removed, same, scratch, write } from "./support.fsh";

test("redactDbUrl strips passwords from postgres, mysql, query params, and handles sqlite paths", () => {
  same(
    redactDbUrl("postgres://user:secret@host:5432/db"),
    "postgres://host:5432/db",
    "postgres user:password",
  );
  same(
    redactDbUrl("postgresql://admin:p@ss:word@db.example.com:5432/prod"),
    "postgresql://db.example.com:5432/prod",
    "postgresql password with @ and :",
  );
  same(
    redactDbUrl("mysql://root:pw@127.0.0.1/app"),
    "mysql://127.0.0.1/app",
    "mysql user:password",
  );
  same(
    redactDbUrl("postgres://user:topsecret@host:5432/db?password=qsecret&sslmode=require"),
    "postgres://host:5432/db?sslmode=require",
    "postgres query-param password stripped while keeping sslmode",
  );
  same(
    redactDbUrl("mysql://127.0.0.1:3306/app?pass=hidden&token=tok"),
    "mysql://127.0.0.1:3306/app",
    "mysql query-param pass and token stripped",
  );
  same(
    redactDbUrl("sqlite:///tmp/example/app.db"),
    "/tmp/example/app.db",
    "sqlite:/// absolute path",
  );
  same(
    redactDbUrl("sqlite://./local.db?password=secret"),
    "./local.db",
    "sqlite:// relative path with query param stripped",
  );
  same(redactDbUrl("data/app.db"), "data/app.db", "plain sqlite path");
  same(redactDbUrl(":memory:"), ":memory:", "in-memory sqlite");
  same(
    redactDbUrl("host=localhost dbname=app password=mysecret"),
    "host=localhost dbname=app",
    "key-value password stripped",
  );
});

test("extractDbSecrets and sanitizeDbError never leave passwords in error messages", () => {
  const url = "postgres://alice:s3cr3tPass@127.0.0.1:5432/mydb?token=tok999";
  const secrets = extractDbSecrets(url);
  assert(secrets.includes("s3cr3tPass"), "extracted userinfo password");
  assert(secrets.includes("tok999"), "extracted query token");
  const cleaned = sanitizeDbError(
    `failed to connect to ${url}: auth failed for s3cr3tPass and tok999`,
    url,
  );
  assert(!cleaned.includes("s3cr3tPass"), `password leaked: ${cleaned}`);
  assert(!cleaned.includes("tok999"), `token leaked: ${cleaned}`);
  assert(
    cleaned.includes("postgres://127.0.0.1:5432/mydb"),
    `redacted url missing: ${cleaned}`,
  );
});

test("parseDbTarget classifies postgres, mysql, and sqlite URLs", () => {
  const pg = parseDbTarget("postgres://u:p@localhost:5432/app");
  same(pg.dialect, "postgres", "pg dialect");
  same(pg.redacted, "postgres://localhost:5432/app", "pg redacted");

  const my = parseDbTarget("mysql://root:pw@127.0.0.1:3306/app");
  same(my.dialect, "mysql", "mysql dialect");
  same(my.redacted, "mysql://127.0.0.1:3306/app", "mysql redacted");

  const sq = parseDbTarget("sqlite:///tmp/test.db?mode=rw");
  same(sq.dialect, "sqlite", "sqlite dialect");
  same(sq.connectUrl, "/tmp/test.db", "sqlite connect path");
  same(sq.redacted, "/tmp/test.db", "sqlite redacted");
});

test("loadMigrationsDir orders by version, ignores non-sql files, and hashes SQL", async () => {
  const dir = scratch("fish-dbmig-load-");
  write(join(dir, "10_posts.sql"), "CREATE TABLE posts (id INTEGER PRIMARY KEY);");
  write(join(dir, "2_users.sql"), "CREATE TABLE users (id INTEGER PRIMARY KEY);");
  write(join(dir, "README.md"), "ignored");
  try {
    const list = await loadMigrationsDir(dir);
    assert(list.length === 2, `expected 2 migrations, got ${list.length}`);
    same(list[0]!.name, "2_users.sql", "first migration");
    same(list[1]!.name, "10_posts.sql", "second migration");
    same(
      list[0]!.checksum,
      migrationChecksum("CREATE TABLE users (id INTEGER PRIMARY KEY);"),
      "checksum matches",
    );
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
});

test("resolveMigrationsDir uses --dir, cwd/migrations, or project root migrations", () => {
  const root = scratch("fish-dbmig-root-");
  try {
    mkdirSync(join(root, "migrations"));
    mkdirSync(join(root, "sub", "nested"), { recursive: true });
  } catch (e) {
    assert(false, e.message);
  }
  write(join(root, "fish.toml"), '[package]\nname = "demo"\nversion = "0.1.0"\n');
  same(
    resolveMigrationsDir(undefined, join(root, "sub", "nested")),
    join(root, "migrations"),
    "finds project root migrations",
  );
  same(
    resolveMigrationsDir("custom", root),
    join(root, "custom"),
    "explicit relative --dir",
  );
  removed(root);
});

test(
  "end-to-end SQLite: status, dry-run, apply, incremental migration, and checksum mismatch refusal",
  async () => {
    const dir = scratch("fish-dbmig-e2e-");
    const migDir = join(dir, "migrations");
    try {
      mkdirSync(migDir);
    } catch (e) {
      assert(false, e.message);
    }
    const dbPath = join(dir, "app.db");
    const sql1 =
      "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL);\nINSERT INTO users (name) VALUES ('alice');\n";
    write(join(migDir, "001_users.sql"), sql1);

    // 1. --status before any migration lists pending and does not create the DB file.
    const st0 = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      status: true,
    });
    assert(st0.code === 0, `status failed: ${st0.stderr}`);
    assert(!existsSync(dbPath), "status must not create sqlite file");
    assert(st0.stdout.includes("Applied (0):"), `expected Applied (0):\n${st0.stdout}`);
    assert(st0.stdout.includes("Pending (1):"), `expected Pending (1):\n${st0.stdout}`);
    assert(st0.stdout.includes("001_users.sql"), `expected 001_users.sql:\n${st0.stdout}`);

    // 2. --dry-run prints pending SQL without creating the DB file or tables.
    const dr0 = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      dryRun: true,
    });
    assert(dr0.code === 0, `dry-run failed: ${dr0.stderr}`);
    assert(!existsSync(dbPath), "dry-run must not create sqlite file");
    assert(dr0.stdout.includes(`Database: ${dbPath}`), `redacted db in dry-run:\n${dr0.stdout}`);
    assert(dr0.stdout.includes("CREATE TABLE users"), `SQL in dry-run:\n${dr0.stdout}`);

    // 3. Refuses applying without --yes when non-interactive.
    const noYes = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      interactive: false,
    });
    assert(noYes.code === 2, `expected code 2 without --yes, got ${noYes.code}`);
    assert(
      noYes.stderr.includes("--yes"),
      `expected --yes guidance in stderr:\n${noYes.stderr}`,
    );
    assert(!existsSync(dbPath), "non-interactive refusal must not create DB");

    // 4. Interactive confirmation declined aborts cleanly without applying.
    const expectedDb = dbPath.clone();
    const declined = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      interactive: true,
      confirm: (p: string) => {
        assert(
          p.includes(expectedDb) && p.includes("1 pending migration"),
          `unexpected prompt: ${p}`,
        );
        return false;
      },
    });
    assert(declined.code === 1, `expected code 1 on decline, got ${declined.code}`);
    assert(!existsSync(dbPath), "declined confirmation must not create DB");

    // 5. Apply with --yes applies 001_users.sql and records it in fish_migrations with checksum.
    const ap1 = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      yes: true,
    });
    assert(ap1.code === 0, `apply 1 failed: ${ap1.stderr}`);
    assert(ap1.applied.length === 1 && ap1.applied[0]! === "001_users.sql", "applied 001");
    assert(existsSync(dbPath), "DB file created");

    try {
      const db = await Database.open(dbPath, { readonly: true });
      const users = await db.query<{ name: string }>("SELECT name FROM users");
      assert(users.length === 1 && users[0]!.name === "alice", "row inserted");
      const rec = await db.query<{ version: i64; name: string; checksum: string }>(
        "SELECT version, name, checksum FROM fish_migrations ORDER BY version",
      );
      assert(rec.length === 1, "one record in fish_migrations");
      same(rec[0]!.name, "001_users.sql", "recorded name");
      same(rec[0]!.checksum, migrationChecksum(sql1), "recorded checksum");
      await db.close();
    } catch (e) {
      assert(false, `db inspect failed: ${e.message}`);
    }

    // 6. --status after apply shows 1 applied, 0 pending.
    const st1 = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      status: true,
    });
    assert(st1.code === 0, `status 1 failed: ${st1.stderr}`);
    assert(st1.stdout.includes("Applied (1):"), `Applied (1):\n${st1.stdout}`);
    assert(st1.stdout.includes("Pending (0):"), `Pending (0):\n${st1.stdout}`);

    // 7. Add 002_posts.sql -> status shows 1 applied, 1 pending; apply runs only 002.
    write(
      join(migDir, "002_posts.sql"),
      "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL);\nINSERT INTO posts (title) VALUES ('hello');\n",
    );
    const st2 = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      status: true,
    });
    assert(st2.code === 0, `status 2 failed: ${st2.stderr}`);
    assert(st2.stdout.includes("Applied (1):"), `Applied (1):\n${st2.stdout}`);
    assert(st2.stdout.includes("Pending (1):"), `Pending (1):\n${st2.stdout}`);
    assert(st2.stdout.includes("002_posts.sql"), `002 pending:\n${st2.stdout}`);

    const ap2 = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      interactive: true,
      confirm: (_p: string) => true,
    });
    assert(ap2.code === 0, `apply 2 failed: ${ap2.stderr}`);
    assert(ap2.applied.length === 1 && ap2.applied[0]! === "002_posts.sql", "only 002 applied");

    // 8. Editing already-applied 001_users.sql is refused on both --dry-run and --yes.
    write(
      join(migDir, "001_users.sql"),
      "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, extra TEXT);\n",
    );
    const drDrift = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      dryRun: true,
    });
    assert(drDrift.code === 1, `dry-run must refuse drift, got ${drDrift.code}`);
    assert(
      drDrift.stderr.includes("001_users.sql") &&
        drDrift.stderr.includes("checksum"),
      `expected checksum error naming 001_users.sql:\n${drDrift.stderr}`,
    );

    const apDrift = await runDbMigrate({
      url: dbPath,
      dir: migDir,
      yes: true,
    });
    assert(apDrift.code === 1, `apply must refuse drift, got ${apDrift.code}`);
    assert(
      apDrift.stderr.includes("001_users.sql") &&
        apDrift.stderr.includes("checksum"),
      `expected checksum error naming 001_users.sql:\n${apDrift.stderr}`,
    );

    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "passwords never leak in prompts, output, or connection errors",
  async () => {
    const dir = scratch("fish-dbmig-secret-");
    const migDir = join(dir, "migrations");
    try {
      mkdirSync(migDir);
    } catch (e) {
      assert(false, e.message);
    }
    write(join(migDir, "001_init.sql"), "CREATE TABLE t (x INTEGER);");

    const dbPath = join(dir, "secret.db");
    const secretUrl = `sqlite://${dbPath}?password=SuperSecretSqlitePw`;
    const noYes = await runDbMigrate({
      url: secretUrl,
      dir: migDir,
      interactive: false,
    });
    assert(noYes.code === 2, "refused non-interactive");
    assert(
      !noYes.stderr.includes("SuperSecretSqlitePw") &&
        !noYes.stdout.includes("SuperSecretSqlitePw"),
      `sqlite query password leaked:\n${noYes.stderr}`,
    );

    const pgFail = await runDbMigrate({
      url: "postgres://alice:SuperSecretPgPw@127.0.0.1:1/mydb",
      dir: migDir,
      status: true,
    });
    assert(pgFail.code === 2, "unreachable postgres returns code 2");
    assert(
      !pgFail.stderr.includes("SuperSecretPgPw") &&
        !pgFail.stdout.includes("SuperSecretPgPw"),
      `postgres password leaked:\n${pgFail.stderr}`,
    );

    removed(dir);
  },
  { timeout: 60_000 },
);
