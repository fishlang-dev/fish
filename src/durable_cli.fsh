// `fishc durable`: inspect, retry and cancel workflows in std:durable's SQLite journal.
import { existsSync } from "std:fs";
import { Database } from "std:sqlite";

export const DURABLE_SCHEMA_VERSION: i64 = 1;

export const VALID_STATUSES: string[] = [
  "pending",
  "running",
  "completed",
  "failed",
  "cancelled",
];

export type WorkflowSummary = {
  id: string;
  name: string;
  status: string;
  stepCount: i64;
  failedSteps: i64;
  createdAt: i64;
  updatedAt: i64;
  finishedAt: i64 | null;
  lastError: string | null;
  cancelReason: string | null;
};

export type StepRecord = {
  step: i64;
  name: string;
  status: string;
  value: string;
  error: string | null;
  attempts: i64;
  startedAt: i64;
  finishedAt: i64 | null;
};

export type ListResult = {
  schemaVersion: i64;
  database: string;
  workflows: WorkflowSummary[];
};

export type ShowResult = {
  schemaVersion: i64;
  database: string;
  workflow: WorkflowSummary;
  steps: StepRecord[];
};

export type RetryResult = {
  id: string;
  previousStatus: string;
  status: string;
  clearedFailedSteps: i64;
  updatedAt: i64;
};

export type CancelResult = {
  id: string;
  previousStatus: string;
  status: string;
  reason: string | null;
  updatedAt: i64;
};

type OpenedJournal = {
  db: Database;
  schemaVersion: i64;
  hasRunsTable: boolean;
  hasRichSteps: boolean;
};

const CREATE_META_SQL =
  "CREATE TABLE IF NOT EXISTS durable_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)";

const CREATE_RUNS_SQL =
  "CREATE TABLE IF NOT EXISTS durable_runs (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'running', created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0, finished_at INTEGER, last_error TEXT, cancel_reason TEXT)";

function parseVersionText(raw: Ref<string>): i64 throws Error {
  if (!/^\d+$/.test(raw))
    throw new Error(`invalid durable journal schema version '${raw}'`);
  const parsed = parseInt(raw);
  if (parsed === undefined || parsed < 0)
    throw new Error(`invalid durable journal schema version '${raw}'`);
  return parsed;
}

async function tableExists(
  db: Ref<Database>,
  name: string,
): Promise<boolean> throws Error {
  try {
    const row = await db.queryOne<{ name: string }>(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      [name],
    );
    return row !== null;
  } catch (e) {
    throw new Error(e.message);
  }
}

async function stepColumnSet(
  db: Ref<Database>,
): Promise<Set<string>> throws Error {
  try {
    const cols = await db.query<{ name: string }>(
      "PRAGMA table_info(durable_steps)",
    );
    let out = new Set<string>();
    for (const c of cols) out.add(c.name.clone());
    return out;
  } catch (e) {
    throw new Error(e.message);
  }
}

async function readVersion(db: Ref<Database>): Promise<i64> throws Error {
  try {
    const pragmaRow = await db.queryOne<{ user_version: i64 }>(
      "PRAGMA user_version",
    );
    const pragmaVersion: i64 =
      pragmaRow !== null ? pragmaRow.user_version : 0;
    let metaVersion: i64 = 0;
    if (await tableExists(db, "durable_meta")) {
      const vRow = await db.queryOne<{ value: string }>(
        "SELECT value FROM durable_meta WHERE key = 'schema_version'",
      );
      if (vRow !== null) metaVersion = parseVersionText(vRow.value);
    }
    return pragmaVersion > metaVersion ? pragmaVersion : metaVersion;
  } catch (e) {
    throw new Error(e.message);
  }
}

async function upgradeLegacyJournal(db: Ref<Database>): Promise<void> throws Error {
  try {
    await db.run(CREATE_META_SQL);
    await db.run(CREATE_RUNS_SQL);
    const have = await stepColumnSet(db);
    if (!have.has("name"))
      await db.run(
        "ALTER TABLE durable_steps ADD COLUMN name TEXT NOT NULL DEFAULT ''",
      );
    if (!have.has("status"))
      await db.run(
        "ALTER TABLE durable_steps ADD COLUMN status TEXT NOT NULL DEFAULT 'completed'",
      );
    if (!have.has("error"))
      await db.run("ALTER TABLE durable_steps ADD COLUMN error TEXT");
    if (!have.has("attempts"))
      await db.run(
        "ALTER TABLE durable_steps ADD COLUMN attempts INTEGER NOT NULL DEFAULT 1",
      );
    if (!have.has("started_at"))
      await db.run(
        "ALTER TABLE durable_steps ADD COLUMN started_at INTEGER NOT NULL DEFAULT 0",
      );
    if (!have.has("finished_at"))
      await db.run("ALTER TABLE durable_steps ADD COLUMN finished_at INTEGER");
    const now = Date.now();
    await db.run(
      "INSERT OR IGNORE INTO durable_runs (id, name, status, created_at, updated_at) SELECT DISTINCT run, '', 'running', ?, ? FROM durable_steps",
      [now, now],
    );
    await db.run(
      "INSERT OR REPLACE INTO durable_meta (key, value) VALUES ('schema_version', ?)",
      [String(DURABLE_SCHEMA_VERSION)],
    );
    await db.exec("PRAGMA user_version = " + String(DURABLE_SCHEMA_VERSION));
  } catch (e) {
    throw new Error(e.message);
  }
}

async function openJournal(
  dbPath: string,
  readonly: boolean,
): Promise<OpenedJournal> throws Error {
  const pathCopy = dbPath.clone();
  const exists = await spawnBlocking(() => existsSync(pathCopy));
  if (!exists)
    throw new Error(`durable journal '${dbPath}' does not exist`);
  let db: Database;
  try {
    db = await Database.open(dbPath, { readonly });
  } catch (e) {
    throw new Error(`cannot open durable journal '${dbPath}': ${e.message}`);
  }
  try {
    const version = await readVersion(db);
    if (version > DURABLE_SCHEMA_VERSION) {
      await db.close();
      throw new Error(
        `unsupported durable journal schema version ${version} (this fishc supports up to version ${DURABLE_SCHEMA_VERSION})`,
      );
    }
    const hasRuns = await tableExists(db, "durable_runs");
    const hasSteps = await tableExists(db, "durable_steps");
    if (!hasRuns && !hasSteps && version === 0) {
      await db.close();
      throw new Error(
        `'${dbPath}' does not contain a std:durable journal (no durable_runs or durable_steps table)`,
      );
    }
    if (!readonly && (version === 0 || !hasRuns)) {
      await upgradeLegacyJournal(db);
      return {
        db,
        schemaVersion: DURABLE_SCHEMA_VERSION,
        hasRunsTable: true,
        hasRichSteps: true,
      };
    }
    let hasRichSteps = false;
    if (hasSteps) {
      const cols = await stepColumnSet(db);
      hasRichSteps = cols.has("status") && cols.has("attempts");
    }
    return {
      db,
      schemaVersion: version,
      hasRunsTable: hasRuns,
      hasRichSteps,
    };
  } catch (e) {
    await db.close();
    throw new Error(e.message);
  }
}

function checkStatusFilter(statusFilter: string | undefined): void throws Error {
  if (statusFilter === undefined) return;
  if (!VALID_STATUSES.includes(statusFilter!))
    throw new Error(
      `unknown status '${statusFilter!}'; expected one of: ${VALID_STATUSES.join(", ")}`,
    );
}

type RunQueryRow = {
  id: string;
  name: string;
  status: string;
  created_at: i64;
  updated_at: i64;
  finished_at: i64 | null;
  last_error: string | null;
  cancel_reason: string | null;
  step_count: i64;
  failed_steps: i64;
};

function summaryFromRow(r: Ref<RunQueryRow>): WorkflowSummary {
  return {
    id: r.id.clone(),
    name: r.name.clone(),
    status: r.status.clone(),
    stepCount: r.step_count,
    failedSteps: r.failed_steps,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
    finishedAt: r.finished_at,
    lastError: r.last_error === null ? null : r.last_error.clone(),
    cancelReason: r.cancel_reason === null ? null : r.cancel_reason.clone(),
  };
}

export async function listWorkflows(
  dbPath: string,
  statusFilter?: string,
): Promise<ListResult> throws Error {
  checkStatusFilter(statusFilter);
  const opened = await openJournal(dbPath.clone(), true);
  try {
    let workflows: WorkflowSummary[] = [];
    if (!opened.hasRunsTable) {
      // Legacy v0 journal: only durable_steps exists, all recorded runs are treated as running.
      if (statusFilter === undefined || statusFilter! === "running") {
        const rows = await opened.db.query<{ run: string; step_count: i64 }>(
          "SELECT run, COUNT(*) AS step_count FROM durable_steps GROUP BY run ORDER BY run",
        );
        for (const r of rows) {
          workflows.push({
            id: r.run.clone(),
            name: "",
            status: "running",
            stepCount: r.step_count,
            failedSteps: 0,
            createdAt: 0,
            updatedAt: 0,
            finishedAt: null,
            lastError: null,
            cancelReason: null,
          });
        }
      }
    } else {
      const sql =
        statusFilter === undefined
          ? "SELECT r.id, r.name, r.status, r.created_at, r.updated_at, r.finished_at, r.last_error, r.cancel_reason, (SELECT COUNT(*) FROM durable_steps s WHERE s.run = r.id) AS step_count, (SELECT COUNT(*) FROM durable_steps s WHERE s.run = r.id AND s.status = 'failed') AS failed_steps FROM durable_runs r ORDER BY r.id"
          : "SELECT r.id, r.name, r.status, r.created_at, r.updated_at, r.finished_at, r.last_error, r.cancel_reason, (SELECT COUNT(*) FROM durable_steps s WHERE s.run = r.id) AS step_count, (SELECT COUNT(*) FROM durable_steps s WHERE s.run = r.id AND s.status = 'failed') AS failed_steps FROM durable_runs r WHERE r.status = ? ORDER BY r.id";
      let rows: RunQueryRow[];
      if (statusFilter === undefined)
        rows = await opened.db.query<RunQueryRow>(sql);
      else
        rows = await opened.db.query<RunQueryRow>(sql, [statusFilter!.clone()]);
      for (const r of rows) workflows.push(summaryFromRow(r));
    }
    await opened.db.close();
    return {
      schemaVersion: opened.schemaVersion,
      database: dbPath,
      workflows,
    };
  } catch (e) {
    await opened.db.close();
    throw new Error(e.message);
  }
}

export async function showWorkflow(
  dbPath: string,
  id: string,
): Promise<ShowResult> throws Error {
  const opened = await openJournal(dbPath.clone(), true);
  try {
    let workflow: WorkflowSummary;
    let steps: StepRecord[] = [];
    if (!opened.hasRunsTable) {
      const rawSteps = await opened.db.query<{ step: i64; value: string }>(
        "SELECT step, value FROM durable_steps WHERE run = ? ORDER BY step",
        [id.clone()],
      );
      if (rawSteps.length === 0) {
        await opened.db.close();
        throw new Error(`workflow '${id}' not found in ${dbPath}`);
      }
      for (const s of rawSteps) {
        steps.push({
          step: s.step,
          name: "",
          status: "completed",
          value: s.value.clone(),
          error: null,
          attempts: 1,
          startedAt: 0,
          finishedAt: null,
        });
      }
      workflow = {
        id: id.clone(),
        name: "",
        status: "running",
        stepCount: steps.length as i64,
        failedSteps: 0,
        createdAt: 0,
        updatedAt: 0,
        finishedAt: null,
        lastError: null,
        cancelReason: null,
      };
    } else {
      const row = await opened.db.queryOne<RunQueryRow>(
        "SELECT r.id, r.name, r.status, r.created_at, r.updated_at, r.finished_at, r.last_error, r.cancel_reason, (SELECT COUNT(*) FROM durable_steps s WHERE s.run = r.id) AS step_count, (SELECT COUNT(*) FROM durable_steps s WHERE s.run = r.id AND s.status = 'failed') AS failed_steps FROM durable_runs r WHERE r.id = ?",
        [id.clone()],
      );
      if (row === null) {
        await opened.db.close();
        throw new Error(`workflow '${id}' not found in ${dbPath}`);
      }
      workflow = summaryFromRow(row);
      if (opened.hasRichSteps) {
        const stepRows = await opened.db.query<{
          step: i64;
          name: string;
          status: string;
          value: string;
          error: string | null;
          attempts: i64;
          started_at: i64;
          finished_at: i64 | null;
        }>(
          "SELECT step, name, status, value, error, attempts, started_at, finished_at FROM durable_steps WHERE run = ? ORDER BY step",
          [id.clone()],
        );
        for (const s of stepRows) {
          steps.push({
            step: s.step,
            name: s.name.clone(),
            status: s.status.clone(),
            value: s.value.clone(),
            error: s.error === null ? null : s.error.clone(),
            attempts: s.attempts,
            startedAt: s.started_at,
            finishedAt: s.finished_at,
          });
        }
      } else {
        const stepRows = await opened.db.query<{ step: i64; value: string }>(
          "SELECT step, value FROM durable_steps WHERE run = ? ORDER BY step",
          [id.clone()],
        );
        for (const s of stepRows) {
          steps.push({
            step: s.step,
            name: "",
            status: "completed",
            value: s.value.clone(),
            error: null,
            attempts: 1,
            startedAt: 0,
            finishedAt: null,
          });
        }
      }
    }
    await opened.db.close();
    return {
      schemaVersion: opened.schemaVersion,
      database: dbPath,
      workflow,
      steps,
    };
  } catch (e) {
    await opened.db.close();
    throw new Error(e.message);
  }
}

export async function retryWorkflow(
  dbPath: string,
  id: string,
  force: boolean = false,
): Promise<RetryResult> throws Error {
  const opened = await openJournal(dbPath.clone(), false);
  try {
    const row = await opened.db.queryOne<{ status: string }>(
      "SELECT status FROM durable_runs WHERE id = ?",
      [id.clone()],
    );
    if (row === null) {
      await opened.db.close();
      throw new Error(`workflow '${id}' not found in ${dbPath}`);
    }
    const previousStatus = row.status.clone();
    if (previousStatus === "completed" && !force) {
      await opened.db.close();
      throw new Error(
        `workflow '${id}' is already completed; pass --force to reset it for retry`,
      );
    }
    const deleted = await opened.db.run(
      "DELETE FROM durable_steps WHERE run = ? AND status = 'failed'",
      [id.clone()],
    );
    const now = Date.now();
    await opened.db.run(
      "UPDATE durable_runs SET status = 'pending', last_error = NULL, cancel_reason = NULL, finished_at = NULL, updated_at = ? WHERE id = ?",
      [now, id.clone()],
    );
    await opened.db.close();
    return {
      id,
      previousStatus,
      status: "pending",
      clearedFailedSteps: deleted.changes,
      updatedAt: now,
    };
  } catch (e) {
    await opened.db.close();
    throw new Error(e.message);
  }
}

export async function cancelWorkflow(
  dbPath: string,
  id: string,
  reason?: string,
): Promise<CancelResult> throws Error {
  const opened = await openJournal(dbPath.clone(), false);
  try {
    const row = await opened.db.queryOne<{ status: string }>(
      "SELECT status FROM durable_runs WHERE id = ?",
      [id.clone()],
    );
    if (row === null) {
      await opened.db.close();
      throw new Error(`workflow '${id}' not found in ${dbPath}`);
    }
    const previousStatus = row.status.clone();
    if (previousStatus === "completed") {
      await opened.db.close();
      throw new Error(
        `workflow '${id}' is already completed and cannot be cancelled`,
      );
    }
    if (previousStatus === "cancelled") {
      await opened.db.close();
      throw new Error(`workflow '${id}' is already cancelled`);
    }
    const now = Date.now();
    const storedReason: string | null =
      reason !== undefined && reason!.length > 0 ? reason!.clone() : null;
    await opened.db.run(
      "UPDATE durable_runs SET status = 'cancelled', cancel_reason = ?, finished_at = ?, updated_at = ? WHERE id = ?",
      [
        storedReason === null ? null : storedReason.clone(),
        now,
        now,
        id.clone(),
      ],
    );
    await opened.db.close();
    return {
      id,
      previousStatus,
      status: "cancelled",
      reason: storedReason,
      updatedAt: now,
    };
  } catch (e) {
    await opened.db.close();
    throw new Error(e.message);
  }
}

function formatTimestamp(ms: i64 | null): string {
  if (ms === null || ms <= 0) return "-";
  return new Date(ms).toISOString();
}

export function formatListText(
  result: Ref<ListResult>,
  statusFilter?: string,
): string {
  if (result.workflows.length === 0) {
    return statusFilter !== undefined
      ? `no workflows with status '${statusFilter!}' in ${result.database}`
      : `no workflows in ${result.database}`;
  }
  let idWidth: usize = 2;
  let nameWidth: usize = 4;
  let statusWidth: usize = 6;
  for (const w of result.workflows) {
    if (w.id.length > idWidth) idWidth = w.id.length;
    const shownName = w.name.length > 0 ? w.name : "-";
    if (shownName.length > nameWidth) nameWidth = shownName.length;
    if (w.status.length > statusWidth) statusWidth = w.status.length;
  }
  let lines: string[] = [
    `${"ID".padEnd(idWidth)}  ${"NAME".padEnd(nameWidth)}  ${"STATUS".padEnd(statusWidth)}  STEPS  UPDATED                   DETAIL`,
  ];
  for (const w of result.workflows) {
    const shownName = w.name.length > 0 ? w.name : "-";
    const detail =
      w.lastError !== null
        ? `error: ${w.lastError}`
        : w.cancelReason !== null
          ? `cancelled: ${w.cancelReason}`
          : "-";
    lines.push(
      `${w.id.padEnd(idWidth)}  ${shownName.padEnd(nameWidth)}  ${w.status.padEnd(statusWidth)}  ${String(w.stepCount).padEnd(5)}  ${formatTimestamp(w.updatedAt).padEnd(24)}  ${detail}`,
    );
  }
  return lines.join("\n");
}

export function formatListJson(result: Ref<ListResult>): string {
  return JSON.stringify(result);
}

export function formatShowText(result: Ref<ShowResult>): string {
  const w = result.workflow.clone();
  let lines: string[] = [
    `workflow: ${w.id}`,
    `name: ${w.name.length > 0 ? w.name : "(unnamed)"}`,
    `status: ${w.status}`,
    `schema: v${result.schemaVersion}`,
    `created: ${formatTimestamp(w.createdAt)}`,
    `updated: ${formatTimestamp(w.updatedAt)}`,
  ];
  if (w.finishedAt !== null)
    lines.push(`finished: ${formatTimestamp(w.finishedAt)}`);
  if (w.lastError !== null) lines.push(`last error: ${w.lastError}`);
  if (w.cancelReason !== null) lines.push(`cancel reason: ${w.cancelReason}`);
  lines.push("");
  lines.push(`steps (${result.steps.length}):`);
  if (result.steps.length === 0) {
    lines.push("  (none)");
  } else {
    for (const s of result.steps) {
      const label = s.name.length > 0 ? ` ${s.name}` : "";
      lines.push(
        `  #${s.step} [${s.status}]${label} (attempts: ${s.attempts}, started: ${formatTimestamp(s.startedAt)}, finished: ${formatTimestamp(s.finishedAt)})`,
      );
      if (s.status !== "failed") lines.push(`    result: ${s.value}`);
      if (s.error !== null) lines.push(`    error: ${s.error}`);
    }
  }
  return lines.join("\n");
}

export function formatShowJson(result: Ref<ShowResult>): string {
  return JSON.stringify(result);
}

export function formatRetryText(result: Ref<RetryResult>): string {
  return `retried workflow '${result.id}' (was ${result.previousStatus}, cleared ${result.clearedFailedSteps} failed step(s), now ${result.status})`;
}

export function formatRetryJson(result: Ref<RetryResult>): string {
  return JSON.stringify(result);
}

export function formatCancelText(result: Ref<CancelResult>): string {
  const suffix = result.reason !== null ? `: ${result.reason}` : "";
  return `cancelled workflow '${result.id}' (was ${result.previousStatus})${suffix}`;
}

export function formatCancelJson(result: Ref<CancelResult>): string {
  return JSON.stringify(result);
}
