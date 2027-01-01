// `fishc db migrate`: inspect, dry-run, and apply a directory of numbered SQL migrations
// against SQLite, Postgres, or MySQL through std:migrations, with URL credential redaction,
// interactive confirmation, and SHA-256 checksum verification for already-applied migrations.
import { createHash } from "std:crypto";
import { existsSync } from "std:fs";
import { dirname, isAbsolute, join } from "std:path";
import {
  MigrationError,
  readMigrations,
  type Migration,
} from "std:migrations";
import { Pool as MysqlPool } from "std:mysql";
import { Pool as PgPool } from "std:postgres";
import { Database } from "std:sqlite";

export type DbDialect = "sqlite" | "postgres" | "mysql";

export type DbTarget = {
  dialect: DbDialect;
  rawUrl: string;
  connectUrl: string;
  redacted: string;
};

export type LocalMigration = {
  version: i64;
  name: string;
  sql: string;
  checksum: string;
};

export type AppliedMigration = {
  version: i64;
  name: string;
  appliedAt: string;
  checksum: string;
};

export type MigrationDrift = {
  version: i64;
  name: string;
  recordedName: string;
  reason: string;
};

export type MigrationPlan = {
  applied: AppliedMigration[];
  pending: LocalMigration[];
  drifted: MigrationDrift[];
};

export type MigrateOptions = {
  url: string;
  dir?: string;
  cwd?: string;
  status?: boolean;
  dryRun?: boolean;
  yes?: boolean;
  interactive?: boolean;
  confirm?: (prompt: string) => boolean;
};

export type MigrateResult = {
  code: i64;
  stdout: string;
  stderr: string;
  applied: string[];
};

const SENSITIVE_PARAMS: string[] = [
  "password",
  "pass",
  "pwd",
  "passwd",
  "secret",
  "token",
  "auth",
  "access_token",
  "api_key",
  "apikey",
];

function isSensitiveParam(key: string): boolean {
  const lower = key.toLowerCase();
  for (const s of SENSITIVE_PARAMS) if (s === lower) return true;
  return false;
}

// Filters sensitive query parameters (like password=...) out of a query string without leading '?'.
function redactQuery(query: string): string {
  if (query === "") return "";
  let kept: string[] = [];
  for (const part of query.split("&")) {
    if (part === "") continue;
    const eq = part.indexOf("=");
    const key = eq >= 0 ? part.slice(0, eq) : part;
    if (isSensitiveParam(key)) continue;
    kept.push(part);
  }
  return kept.join("&");
}

// Extracts any password or sensitive query value embedded in a database URL so error messages can
// never leak it even if an underlying driver echoes part of the connection string.
export function extractDbSecrets(raw: string): string[] {
  let secrets: string[] = [];
  const schemeEnd = raw.indexOf("://");
  if (schemeEnd >= 0) {
    const afterScheme = raw.slice(schemeEnd + 3);
    let authEnd: i64 = afterScheme.length as i64;
    for (const sep of ["/", "?", "#"]) {
      const idx = afterScheme.indexOf(sep);
      if (idx >= 0 && idx < authEnd) authEnd = idx;
    }
    const authority = afterScheme.slice(0, authEnd);
    const at = authority.lastIndexOf("@");
    if (at >= 0) {
      const userinfo = authority.slice(0, at);
      const colon = userinfo.indexOf(":");
      if (colon >= 0) {
        const pw = userinfo.slice(colon + 1);
        if (pw !== "" && !secrets.includes(pw)) secrets.push(pw);
      }
    }
  }
  const qIdx = raw.indexOf("?");
  if (qIdx >= 0) {
    const hashIdx = raw.indexOf("#", qIdx);
    const query =
      hashIdx >= 0 ? raw.slice(qIdx + 1, hashIdx) : raw.slice(qIdx + 1);
    for (const part of query.split("&")) {
      const eq = part.indexOf("=");
      if (eq < 0) continue;
      const key = part.slice(0, eq);
      const val = part.slice(eq + 1);
      if (isSensitiveParam(key) && val !== "" && !secrets.includes(val))
        secrets.push(val);
    }
  }
  return secrets;
}

// Strips credentials (userinfo and sensitive query parameters) from a database URL, returning
// scheme://host[:port]/database for network URLs or the clean file path for SQLite targets.
export function redactDbUrl(raw: string): string {
  const trimmed = raw.trim();
  if (
    trimmed.startsWith("sqlite://") ||
    trimmed.startsWith("sqlite:")
  ) {
    const withoutScheme = trimmed.startsWith("sqlite://")
      ? trimmed.slice(9)
      : trimmed.slice(7);
    const q = withoutScheme.indexOf("?");
    const h = withoutScheme.indexOf("#");
    let cut: i64 = withoutScheme.length as i64;
    if (q >= 0 && q < cut) cut = q;
    if (h >= 0 && h < cut) cut = h;
    return withoutScheme.slice(0, cut);
  }
  const schemeEnd = trimmed.indexOf("://");
  if (schemeEnd >= 0) {
    const scheme = trimmed.slice(0, schemeEnd);
    const rest = trimmed.slice(schemeEnd + 3);
    let authEnd: i64 = rest.length as i64;
    for (const sep of ["/", "?", "#"]) {
      const idx = rest.indexOf(sep);
      if (idx >= 0 && idx < authEnd) authEnd = idx;
    }
    const authority = rest.slice(0, authEnd);
    const at = authority.lastIndexOf("@");
    const hostPort = at >= 0 ? authority.slice(at + 1) : authority;
    const tail = rest.slice(authEnd);
    const qIdx = tail.indexOf("?");
    if (qIdx < 0) return `${scheme}://${hostPort}${tail}`;
    const pathPart = tail.slice(0, qIdx);
    const hashIdx = tail.indexOf("#", qIdx);
    const query =
      hashIdx >= 0 ? tail.slice(qIdx + 1, hashIdx) : tail.slice(qIdx + 1);
    const fragment = hashIdx >= 0 ? tail.slice(hashIdx) : "";
    const cleanQuery = redactQuery(query);
    return cleanQuery === ""
      ? `${scheme}://${hostPort}${pathPart}${fragment}`
      : `${scheme}://${hostPort}${pathPart}?${cleanQuery}${fragment}`;
  }
  // Key-value connection strings (e.g. "host=localhost password=secret dbname=app")
  if (trimmed.includes("password=") || trimmed.includes("PASSWORD=")) {
    let parts: string[] = [];
    for (const tok of trimmed.split(" ")) {
      const eq = tok.indexOf("=");
      if (eq >= 0 && isSensitiveParam(tok.slice(0, eq))) continue;
      parts.push(tok);
    }
    return parts.join(" ");
  }
  return trimmed;
}

// Replaces the raw URL and any extracted password in an error message so secrets never leak.
export function sanitizeDbError(message: string, rawUrl: string): string {
  let out = message;
  const redacted = redactDbUrl(rawUrl);
  if (rawUrl !== "" && rawUrl !== redacted) out = out.replaceAll(rawUrl, redacted);
  for (const secret of extractDbSecrets(rawUrl))
    if (secret !== "") out = out.replaceAll(secret, "[redacted]");
  return out;
}

// Parses a database URL or SQLite path into its dialect, connection string, and redacted display.
export function parseDbTarget(raw: string): DbTarget {
  const trimmed = raw.trim();
  const redacted = redactDbUrl(trimmed);
  if (
    trimmed.startsWith("postgres://") ||
    trimmed.startsWith("postgresql://")
  ) {
    return {
      dialect: "postgres",
      rawUrl: trimmed,
      connectUrl: trimmed,
      redacted,
    };
  }
  if (trimmed.startsWith("mysql://") || trimmed.startsWith("mysql2://")) {
    const connectUrl = trimmed.startsWith("mysql2://")
      ? `mysql://${trimmed.slice(9)}`
      : trimmed;
    return {
      dialect: "mysql",
      rawUrl: trimmed,
      connectUrl,
      redacted,
    };
  }
  return {
    dialect: "sqlite",
    rawUrl: trimmed,
    connectUrl: redacted,
    redacted,
  };
}

// Resolves the migrations directory: explicit --dir, else ./migrations, else nearest fish.toml's
// migrations/ directory, else ./migrations.
export function resolveMigrationsDir(
  dir: string | undefined,
  cwd: string,
): string {
  if (dir !== undefined) return isAbsolute(dir) ? dir : join(cwd, dir);
  const direct = join(cwd, "migrations");
  if (existsSync(direct)) return direct;
  let cur = cwd;
  while (true) {
    if (existsSync(join(cur, "fish.toml"))) {
      const candidate = join(cur, "migrations");
      if (existsSync(candidate)) return candidate;
      break;
    }
    const parent = dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  return direct;
}

// Computes the SHA-256 hex digest of a migration's SQL text.
export function migrationChecksum(sql: string): string {
  return createHash("sha256").update(sql).digest("hex");
}

function migrationVersion(name: string): i64 {
  const base = name.slice(name.lastIndexOf("/") + 1);
  let end: i64 = 0;
  while (
    end < (base.length as i64) &&
    base.charAt(end) >= "0" &&
    base.charAt(end) <= "9"
  )
    end++;
  const parsed = end === 0 ? null : parseInt(base.slice(0, end));
  return parsed ?? 0;
}

// Loads all .sql files in `dir`, ordered and validated by std:migrations' readMigrations.
export async function loadMigrationsDir(
  dir: string,
): Promise<LocalMigration[]> throws IoError | MigrationError {
  const ordered = await readMigrations(dir);
  let out: LocalMigration[] = [];
  for (const m of ordered) {
    out.push({
      version: migrationVersion(m.name),
      name: m.name.clone(),
      sql: m.sql.clone(),
      checksum: migrationChecksum(m.sql),
    });
  }
  return out;
}

// Compares local migrations with those recorded in fish_migrations, finding pending ones and any
// already-applied migration whose checksum (or name when no checksum was stored) changed.
export function planMigrations(
  local: Ref<LocalMigration[]>,
  applied: Ref<AppliedMigration[]>,
): MigrationPlan {
  let appliedOut: AppliedMigration[] = [];
  for (const a of applied) {
    appliedOut.push({
      version: a.version,
      name: a.name.clone(),
      appliedAt: a.appliedAt.clone(),
      checksum: a.checksum.clone(),
    });
  }
  appliedOut.sort((a, b) => a.version - b.version);

  let pending: LocalMigration[] = [];
  let drifted: MigrationDrift[] = [];
  for (const m of local) {
    let found: AppliedMigration | undefined = undefined;
    for (const a of appliedOut) {
      if (a.version === m.version) {
        found = {
          version: a.version,
          name: a.name.clone(),
          appliedAt: a.appliedAt.clone(),
          checksum: a.checksum.clone(),
        };
        break;
      }
    }
    if (found === undefined) {
      pending.push({
        version: m.version,
        name: m.name.clone(),
        sql: m.sql.clone(),
        checksum: m.checksum.clone(),
      });
    } else if (found.checksum !== "" && found.checksum !== m.checksum) {
      drifted.push({
        version: m.version,
        name: m.name.clone(),
        recordedName: found.name.clone(),
        reason: `migration '${m.name}' (version ${m.version}) was already applied with a different checksum`,
      });
    } else if (found.name !== m.name) {
      drifted.push({
        version: m.version,
        name: m.name.clone(),
        recordedName: found.name.clone(),
        reason: `migration version ${m.version} was already applied as '${found.name}', not '${m.name}'`,
      });
    }
  }
  return { applied: appliedOut, pending, drifted };
}

// Formats `--status` output showing applied and pending migrations for the redacted database.
export function formatStatus(
  redactedTarget: string,
  plan: Ref<MigrationPlan>,
): string {
  let lines: string[] = [`Database: ${redactedTarget}`];
  lines.push(`Applied (${plan.applied.length}):`);
  if (plan.applied.length === 0) {
    lines.push("  (none)");
  } else {
    for (const a of plan.applied) {
      let modified = false;
      for (const d of plan.drifted)
        if (d.version === a.version) modified = true;
      const tag = modified ? " [MODIFIED]" : "";
      lines.push(`  ${a.version}  ${a.name}  (${a.appliedAt})${tag}`);
    }
  }
  lines.push(`Pending (${plan.pending.length}):`);
  if (plan.pending.length === 0) {
    lines.push("  (none)");
  } else {
    for (const p of plan.pending) lines.push(`  ${p.version}  ${p.name}`);
  }
  for (const d of plan.drifted) lines.push(`Warning: ${d.reason}`);
  return `${lines.join("\n")}\n`;
}

// Formats `--dry-run` output showing the redacted target and each pending migration's SQL.
export function formatDryRun(
  redactedTarget: string,
  pending: Ref<LocalMigration[]>,
): string {
  let lines: string[] = [`Database: ${redactedTarget}`];
  if (pending.length === 0) {
    lines.push("No pending migrations.");
    return `${lines.join("\n")}\n`;
  }
  for (const m of pending) {
    lines.push(`-- Migration ${m.version}: ${m.name}`);
    lines.push(m.sql.trimEnd());
    lines.push("");
  }
  return `${lines.join("\n")}\n`;
}

type RawAppliedRow = {
  version: i64;
  name: string;
  applied_at: string;
  checksum: string;
};

// Reads applied migrations from SQLite without creating or modifying the database file.
// One-shot CLI command; sync existence check blocks no other task.
@allow("blocking")
async function readAppliedSqlite(
  connectPath: string,
): Promise<AppliedMigration[]> throws Error {
  if (connectPath !== ":memory:" && !existsSync(connectPath)) return [];
  try {
    const db = await Database.open(connectPath, { readonly: true });
    try {
      const tables = await db.query<{ name: string }>(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'fish_migrations'",
      );
      if (tables.length === 0) {
        await db.close();
        return [];
      }
      const cols = await db.query<{ name: string }>(
        "SELECT name FROM pragma_table_info('fish_migrations')",
      );
      const hasChecksum = cols.some((c) => c.name === "checksum");
      const sql = hasChecksum
        ? "SELECT version, name, applied_at, coalesce(checksum, '') AS checksum FROM fish_migrations ORDER BY version"
        : "SELECT version, name, applied_at, '' AS checksum FROM fish_migrations ORDER BY version";
      const rows = await db.query<RawAppliedRow>(sql);
      await db.close();
      let out: AppliedMigration[] = [];
      for (const r of rows) {
        out.push({
          version: r.version,
          name: r.name.clone(),
          appliedAt: r.applied_at.clone(),
          checksum: r.checksum.clone(),
        });
      }
      return out;
    } catch (e) {
      await db.close();
      throw new Error((e as { message: string }).message);
    }
  } catch (e) {
    throw new Error((e as { message: string }).message);
  }
}

// Reads applied migrations from Postgres without mutating the database.
async function readAppliedPostgres(
  connectUrl: string,
): Promise<AppliedMigration[]> throws Error {
  try {
    const pool = await PgPool.connect(connectUrl);
    try {
      const exists = await pool.query<{ name: string }>(
        "SELECT table_name AS name FROM information_schema.tables WHERE table_schema = current_schema() AND table_name = 'fish_migrations'",
      );
      if (exists.length === 0) {
        await pool.close();
        return [];
      }
      const cols = await pool.query<{ name: string }>(
        "SELECT column_name AS name FROM information_schema.columns WHERE table_schema = current_schema() AND table_name = 'fish_migrations'",
      );
      const hasChecksum = cols.some((c) => c.name === "checksum");
      const sql = hasChecksum
        ? "SELECT version, name, CAST(applied_at AS TEXT) AS applied_at, coalesce(checksum, '') AS checksum FROM fish_migrations ORDER BY version"
        : "SELECT version, name, CAST(applied_at AS TEXT) AS applied_at, '' AS checksum FROM fish_migrations ORDER BY version";
      const rows = await pool.query<RawAppliedRow>(sql);
      await pool.close();
      let out: AppliedMigration[] = [];
      for (const r of rows) {
        out.push({
          version: r.version,
          name: r.name.clone(),
          appliedAt: r.applied_at.clone(),
          checksum: r.checksum.clone(),
        });
      }
      return out;
    } catch (e) {
      await pool.close();
      throw new Error((e as { message: string }).message);
    }
  } catch (e) {
    throw new Error((e as { message: string }).message);
  }
}

// Reads applied migrations from MySQL without mutating the database.
async function readAppliedMysql(
  connectUrl: string,
): Promise<AppliedMigration[]> throws Error {
  try {
    const pool = await MysqlPool.connect(connectUrl);
    try {
      const exists = await pool.query<{ name: string }>(
        "SELECT table_name AS name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = 'fish_migrations'",
      );
      if (exists.length === 0) {
        await pool.close();
        return [];
      }
      const cols = await pool.query<{ name: string }>(
        "SELECT column_name AS name FROM information_schema.columns WHERE table_schema = DATABASE() AND table_name = 'fish_migrations'",
      );
      const hasChecksum = cols.some((c) => c.name === "checksum");
      const sql = hasChecksum
        ? "SELECT version, name, CAST(applied_at AS CHAR) AS applied_at, COALESCE(checksum, '') AS checksum FROM fish_migrations ORDER BY version"
        : "SELECT version, name, CAST(applied_at AS CHAR) AS applied_at, '' AS checksum FROM fish_migrations ORDER BY version";
      const rows = await pool.query<RawAppliedRow>(sql);
      await pool.close();
      let out: AppliedMigration[] = [];
      for (const r of rows) {
        out.push({
          version: r.version,
          name: r.name.clone(),
          appliedAt: r.applied_at.clone(),
          checksum: r.checksum.clone(),
        });
      }
      return out;
    } catch (e) {
      await pool.close();
      throw new Error((e as { message: string }).message);
    }
  } catch (e) {
    throw new Error((e as { message: string }).message);
  }
}

async function readApplied(
  target: Ref<DbTarget>,
): Promise<AppliedMigration[]> throws Error {
  if (target.dialect === "sqlite") return await readAppliedSqlite(target.connectUrl);
  if (target.dialect === "postgres")
    return await readAppliedPostgres(target.connectUrl);
  return await readAppliedMysql(target.connectUrl);
}

// Applies migrations to SQLite through std:sqlite's Database.migrate and stores SHA-256 checksums.
async function applySqlite(
  connectPath: string,
  local: Ref<LocalMigration[]>,
): Promise<string[]> throws Error {
  let list: Migration[] = [];
  for (const m of local) list.push({ name: m.name.clone(), sql: m.sql.clone() });
  try {
    const db = await Database.open(connectPath);
    try {
      const applied = await db.migrate(list);
      const cols = await db.query<{ name: string }>(
        "SELECT name FROM pragma_table_info('fish_migrations')",
      );
      if (!cols.some((c) => c.name === "checksum")) {
        await db.exec(
          "ALTER TABLE fish_migrations ADD COLUMN checksum TEXT NOT NULL DEFAULT ''",
        );
      }
      for (const name of applied) {
        for (const m of local) {
          if (m.name === name) {
            await db.run(
              "UPDATE fish_migrations SET checksum = ? WHERE version = ?",
              [m.checksum.clone(), m.version],
            );
            break;
          }
        }
      }
      await db.close();
      return applied;
    } catch (e) {
      await db.close();
      throw new Error((e as { message: string }).message);
    }
  } catch (e) {
    throw new Error((e as { message: string }).message);
  }
}

// Applies migrations to Postgres through std:postgres's Pool.migrate and stores SHA-256 checksums.
async function applyPostgres(
  connectUrl: string,
  local: Ref<LocalMigration[]>,
): Promise<string[]> throws Error {
  let list: Migration[] = [];
  for (const m of local) list.push({ name: m.name.clone(), sql: m.sql.clone() });
  try {
    const pool = await PgPool.connect(connectUrl);
    try {
      const applied = await pool.migrate(list);
      await pool.exec(
        "ALTER TABLE fish_migrations ADD COLUMN IF NOT EXISTS checksum TEXT NOT NULL DEFAULT ''",
      );
      for (const name of applied) {
        for (const m of local) {
          if (m.name === name) {
            await pool.execute(
              "UPDATE fish_migrations SET checksum = $1 WHERE version = $2",
              [m.checksum.clone(), m.version],
            );
            break;
          }
        }
      }
      await pool.close();
      return applied;
    } catch (e) {
      await pool.close();
      throw new Error((e as { message: string }).message);
    }
  } catch (e) {
    throw new Error((e as { message: string }).message);
  }
}

// Applies pending migrations to MySQL in version order and stores SHA-256 checksums.
async function applyMysql(
  connectUrl: string,
  local: Ref<LocalMigration[]>,
): Promise<string[]> throws Error {
  try {
    const pool = await MysqlPool.connect(connectUrl);
    try {
      await pool.exec(
        "CREATE TABLE IF NOT EXISTS fish_migrations (version BIGINT PRIMARY KEY, name VARCHAR(512) NOT NULL, applied_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP, checksum VARCHAR(64) NOT NULL DEFAULT '')",
      );
      const cols = await pool.query<{ name: string }>(
        "SELECT column_name AS name FROM information_schema.columns WHERE table_schema = DATABASE() AND table_name = 'fish_migrations'",
      );
      if (!cols.some((c) => c.name === "checksum")) {
        await pool.exec(
          "ALTER TABLE fish_migrations ADD COLUMN checksum VARCHAR(64) NOT NULL DEFAULT ''",
        );
      }
      const recorded = await pool.query<{ version: i64 }>(
        "SELECT version FROM fish_migrations",
      );
      let applied: string[] = [];
      for (const m of local) {
        if (recorded.some((r) => r.version === m.version)) continue;
        const escapedName = m.name.replaceAll("'", "''");
        const record =
          "INSERT INTO fish_migrations (version, name, checksum) VALUES (" +
          String(m.version) +
          ", '" +
          escapedName +
          "', '" +
          m.checksum +
          "')";
        try {
          await pool.exec(
            "START TRANSACTION;\n" + record + ";\n" + m.sql + "\n;\nCOMMIT",
          );
          applied.push(m.name.clone());
        } catch (e) {
          try {
            await pool.exec("ROLLBACK");
          } catch (_rb) {}
          throw new Error(
            "the migration '" +
              m.name +
              "' failed: " +
              (e as { message: string }).message,
          );
        }
      }
      await pool.close();
      return applied;
    } catch (e) {
      await pool.close();
      throw new Error((e as { message: string }).message);
    }
  } catch (e) {
    throw new Error((e as { message: string }).message);
  }
}

// Runs `fishc db migrate` with the given options, returning exit code, stdout, stderr, and the
// names of any migrations applied. Passwords in `opts.url` are never included in output or errors.
// One-shot CLI command; sync directory checks block no other task.
@allow("blocking")
export async function runDbMigrate(
  opts: MigrateOptions,
): Promise<MigrateResult> {
  const cwd = opts.cwd ?? process.cwd();
  const target = parseDbTarget(opts.url);
  const migDir = resolveMigrationsDir(opts.dir, cwd);

  if (!existsSync(migDir)) {
    return {
      code: 2,
      stdout: "",
      stderr: `fishc db migrate: migrations directory '${migDir}' doesn't exist\n`,
      applied: [],
    };
  }

  let local: LocalMigration[];
  try {
    local = await loadMigrationsDir(migDir);
  } catch (e) {
    const msg = sanitizeDbError((e as { message: string }).message, target.rawUrl);
    return {
      code: 2,
      stdout: "",
      stderr: `fishc db migrate: ${msg}\n`,
      applied: [],
    };
  }

  let appliedRows: AppliedMigration[];
  try {
    appliedRows = await readApplied(target);
  } catch (e) {
    const msg = sanitizeDbError((e as { message: string }).message, target.rawUrl);
    return {
      code: 2,
      stdout: "",
      stderr: `fishc db migrate: ${msg}\n`,
      applied: [],
    };
  }

  const plan = planMigrations(local, appliedRows);

  if (opts.status === true) {
    return {
      code: 0,
      stdout: formatStatus(target.redacted, plan),
      stderr: "",
      applied: [],
    };
  }

  if (plan.drifted.length > 0) {
    let errLines: string[] = [];
    for (const d of plan.drifted)
      errLines.push(`fishc db migrate: ${d.reason}; refusing to continue`);
    return {
      code: 1,
      stdout: "",
      stderr: `${errLines.join("\n")}\n`,
      applied: [],
    };
  }

  if (opts.dryRun === true) {
    return {
      code: 0,
      stdout: formatDryRun(target.redacted, plan.pending),
      stderr: "",
      applied: [],
    };
  }

  if (plan.pending.length === 0) {
    return {
      code: 0,
      stdout: `Database: ${target.redacted}\nNo pending migrations.\n`,
      stderr: "",
      applied: [],
    };
  }

  if (opts.yes !== true) {
    const interactive = opts.interactive === true;
    if (!interactive) {
      return {
        code: 2,
        stdout: "",
        stderr: `fishc db migrate: refusing to apply ${plan.pending.length} pending ${plan.pending.length === 1 ? "migration" : "migrations"} to '${target.redacted}' without --yes on non-interactive stdin\n`,
        applied: [],
      };
    }
    const prompt = `Apply ${plan.pending.length} pending ${plan.pending.length === 1 ? "migration" : "migrations"} to ${target.redacted}? [y/N] `;
    const ok = opts.confirm !== undefined ? opts.confirm(prompt) : false;
    if (!ok) {
      return {
        code: 1,
        stdout: "",
        stderr: `fishc db migrate: aborted; no migrations applied to '${target.redacted}'\n`,
        applied: [],
      };
    }
  }

  try {
    let applied: string[];
    if (target.dialect === "sqlite")
      applied = await applySqlite(target.connectUrl, local);
    else if (target.dialect === "postgres")
      applied = await applyPostgres(target.connectUrl, local);
    else applied = await applyMysql(target.connectUrl, local);
    let outLines: string[] = [`Database: ${target.redacted}`];
    for (const name of applied) outLines.push(`Applied: ${name}`);
    outLines.push(
      `Applied ${applied.length} ${applied.length === 1 ? "migration" : "migrations"}.`,
    );
    return {
      code: 0,
      stdout: `${outLines.join("\n")}\n`,
      stderr: "",
      applied,
    };
  } catch (e) {
    const msg = sanitizeDbError((e as { message: string }).message, target.rawUrl);
    return {
      code: 1,
      stdout: "",
      stderr: `fishc db migrate: ${msg}\n`,
      applied: [],
    };
  }
}
