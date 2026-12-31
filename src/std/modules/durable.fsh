import { Database, SqliteError } from "std:sqlite";

// Has the next JSON.stringify or JSON.parse keep NaN, the infinities and -0, still as JSON text.
declare function fsh_rt_json_exact(): void;

// Current SQLite journal schema version written by SqliteStore and inspected by `fishc durable`.
export const JOURNAL_SCHEMA_VERSION: i64 = 2;

// Options for Durable.waitForEvent.
export type WaitEventOptions = {
  timeoutMs?: i64;
  pollIntervalMs?: i64;
};

// Outcome of Durable.waitForEvent: either the delivered payload or a timeout.
export type EventOutcome<T> =
  { status: "received"; value: T } | { status: "timeout" };

// Where runs keep what they recorded. A store that can't read or write panics, since a run
// that can't record can't be resumed.
export interface DurableStore {
  // What the run recorded, step by step, as JSON; none for a run not started or finished.
  steps(run: string): Promise<string[]>;
  record(run: string, step: i64, value: string): Promise<void>;
  // Forgets the run, which ended; its id may start a new run.
  finish(run: string): Promise<void>;
  // The runs that recorded a step and haven't ended, to resume.
  unfinished(): Promise<string[]>;
  // Persists a timer's target wake-up timestamp (epoch ms) for (run, step) on first call,
  // returning the recorded wakeAt timestamp so restarts resume with the original target.
  scheduleTimer(run: string, step: i64, wakeAt: i64): Promise<i64>;
  // Marks the timer for (run, step) as fired.
  completeTimer(run: string, step: i64): Promise<void>;
  // Buffers a named event with a JSON payload for delivery to `run`.
  sendEvent(run: string, name: string, payload: string): Promise<void>;
  // Persists an event wait for (run, step, name) with an optional absolute deadline (epoch ms)
  // on first call, returning the recorded deadline so timeouts survive restarts.
  registerWait(
    run: string,
    step: i64,
    name: string,
    deadline: i64 | null,
  ): Promise<i64 | null>;
  // Atomically claims the earliest undelivered event for (run, name) and binds it to (run, step),
  // returning its JSON payload, or returns an already-bound event on replay before record().
  pollEvent(run: string, step: i64, name: string): Promise<string | null>;
  // Marks the event wait for (run, step) as timed out.
  timeoutWait(run: string, step: i64): Promise<void>;
}

const CREATE_META_SQL =
  "CREATE TABLE IF NOT EXISTS durable_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)";

const CREATE_RUNS_SQL =
  "CREATE TABLE IF NOT EXISTS durable_runs (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'running', created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0, finished_at INTEGER, last_error TEXT, cancel_reason TEXT)";

const CREATE_STEPS_SQL =
  "CREATE TABLE IF NOT EXISTS durable_steps (run TEXT NOT NULL, step INTEGER NOT NULL, value TEXT NOT NULL, name TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'completed', error TEXT, attempts INTEGER NOT NULL DEFAULT 1, started_at INTEGER NOT NULL DEFAULT 0, finished_at INTEGER, PRIMARY KEY (run, step))";

const CREATE_TIMERS_SQL =
  "CREATE TABLE IF NOT EXISTS durable_timers (run TEXT NOT NULL, step INTEGER NOT NULL, wake_at INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'waiting', created_at INTEGER NOT NULL DEFAULT 0, fired_at INTEGER, PRIMARY KEY (run, step))";

const CREATE_EVENT_WAITS_SQL =
  "CREATE TABLE IF NOT EXISTS durable_event_waits (run TEXT NOT NULL, step INTEGER NOT NULL, name TEXT NOT NULL, deadline INTEGER, status TEXT NOT NULL DEFAULT 'waiting', created_at INTEGER NOT NULL DEFAULT 0, resolved_at INTEGER, PRIMARY KEY (run, step))";

const CREATE_EVENTS_SQL =
  "CREATE TABLE IF NOT EXISTS durable_events (id INTEGER PRIMARY KEY AUTOINCREMENT, run TEXT NOT NULL, name TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'pending', step INTEGER, created_at INTEGER NOT NULL DEFAULT 0, delivered_at INTEGER)";

const CREATE_EVENTS_INDEX_SQL =
  "CREATE INDEX IF NOT EXISTS idx_durable_events_run_name_status ON durable_events (run, name, status, id)";

function parseSchemaVersion(raw: Ref<string>): i64 throws SqliteError {
  if (!/^\d+$/.test(raw))
    throw new SqliteError(
      "invalid durable journal schema version '" + raw + "'",
      1,
    );
  const parsed = parseInt(raw);
  if (parsed === undefined || parsed < 0)
    throw new SqliteError(
      "invalid durable journal schema version '" + raw + "'",
      1,
    );
  return parsed;
}

async function readJournalVersion(
  db: Ref<Database>,
): Promise<i64> throws SqliteError {
  try {
    const pragmaRow = await db.queryOne<{ user_version: i64 }>(
      "PRAGMA user_version",
    );
    const pragmaVersion: i64 = pragmaRow !== null ? pragmaRow.user_version : 0;
    const metaTable = await db.queryOne<{ name: string }>(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'durable_meta'",
    );
    let metaVersion: i64 = 0;
    if (metaTable !== null) {
      const vRow = await db.queryOne<{ value: string }>(
        "SELECT value FROM durable_meta WHERE key = 'schema_version'",
      );
      if (vRow !== null) metaVersion = parseSchemaVersion(vRow.value);
    }
    return pragmaVersion > metaVersion ? pragmaVersion : metaVersion;
  } catch (e) {
    if (e instanceof SqliteError) throw e;
    throw new SqliteError(e.message, 1);
  }
}

async function ensureStepColumns(
  db: Ref<Database>,
): Promise<void> throws SqliteError {
  try {
    const cols = await db.query<{ name: string }>(
      "PRAGMA table_info(durable_steps)",
    );
    let have = new Set<string>();
    for (const c of cols) have.add(c.name.clone());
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
  } catch (e) {
    if (e instanceof SqliteError) throw e;
    throw new SqliteError(e.message, 1);
  }
}

async function migrateJournal(
  db: Ref<Database>,
): Promise<void> throws SqliteError {
  await db.exec("PRAGMA busy_timeout = 5000");
  const version = await readJournalVersion(db);
  if (version > JOURNAL_SCHEMA_VERSION)
    throw new SqliteError(
      "unsupported durable journal schema version " +
        String(version) +
        " (supported up to version " +
        String(JOURNAL_SCHEMA_VERSION) +
        ")",
      1,
    );
  await db.run(CREATE_META_SQL);
  await db.run(CREATE_RUNS_SQL);
  await db.run(CREATE_STEPS_SQL);
  await db.run(CREATE_TIMERS_SQL);
  await db.run(CREATE_EVENT_WAITS_SQL);
  await db.run(CREATE_EVENTS_SQL);
  await db.run(CREATE_EVENTS_INDEX_SQL);
  if (version === 0) {
    await ensureStepColumns(db);
    const now = Date.now();
    await db.run(
      "INSERT OR IGNORE INTO durable_runs (id, name, status, created_at, updated_at) SELECT DISTINCT run, '', 'running', ?, ? FROM durable_steps",
      [now, now],
    );
  }
  await db.run(
    "INSERT OR REPLACE INTO durable_meta (key, value) VALUES ('schema_version', ?)",
    [String(JOURNAL_SCHEMA_VERSION)],
  );
  await db.exec("PRAGMA user_version = " + String(JOURNAL_SCHEMA_VERSION));
}

// A DurableStore in a SQLite database, its runs in durable_runs and steps in durable_steps,
// with schema version recorded in durable_meta and PRAGMA user_version.
// The database is held shared, so the store has no disposer of its own and can be a
// Dyn<DurableStore>; each use takes a handle on it.
export class SqliteStore {
  #db: shared<{ db: Database }>;

  constructor(db: Database) {
    this.#db = shared({ db });
  }

  #handle(): Database {
    return this.#db.update((v) => v.db.clone());
  }

  // The store in the database file at path, made when it isn't there; ":memory:" keeps it in memory.
  // Upgrades unversioned v0 journals in place and refuses unsupported future schema versions.
  static async open(path: string): Promise<SqliteStore> throws SqliteError {
    const db = await Database.open(path);
    await migrateJournal(db);
    return new SqliteStore(db);
  }

  // The journal schema version this store uses.
  schemaVersion(): i64 {
    return JOURNAL_SCHEMA_VERSION;
  }

  // Another handle on the same database, for a store given to more than one run.
  clone(): SqliteStore {
    return new SqliteStore(this.#handle());
  }

  // Registers or updates a workflow run's name and marks it running.
  async startRun(run: string, name: string = ""): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "INSERT INTO durable_runs (id, name, status, created_at, updated_at) VALUES (?, ?, 'running', ?, ?) ON CONFLICT(id) DO UPDATE SET name = CASE WHEN excluded.name != '' THEN excluded.name ELSE durable_runs.name END, status = 'running', updated_at = excluded.updated_at, finished_at = NULL, last_error = NULL, cancel_reason = NULL",
        [run.clone(), name, now, now],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't start run '" + run + "': " + e.message,
      );
    }
  }

  async steps(run: string): Promise<string[]> {
    let out: string[] = [];
    try {
      const db = this.#handle();
      const rows = await db.query<{ value: string }>(
        "SELECT value FROM durable_steps WHERE run = ? AND status = 'completed' ORDER BY step",
        [run.clone()],
      );
      for (const r of rows) out.push(r.value.clone());
    } catch (e) {
      assert(
        false,
        "the durable store can't read run '" + run + "': " + e.message,
      );
    }
    return out;
  }

  async record(run: string, step: i64, value: string): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "INSERT INTO durable_runs (id, name, status, created_at, updated_at) VALUES (?, '', 'running', ?, ?) ON CONFLICT(id) DO UPDATE SET status = 'running', updated_at = excluded.updated_at, finished_at = NULL, last_error = NULL, cancel_reason = NULL",
        [run.clone(), now, now],
      );
      await db.run(
        "INSERT INTO durable_steps (run, step, value, name, status, error, attempts, started_at, finished_at) VALUES (?, ?, ?, '', 'completed', NULL, 1, ?, ?) ON CONFLICT(run, step) DO UPDATE SET value = excluded.value, status = 'completed', error = NULL, attempts = durable_steps.attempts + 1, finished_at = excluded.finished_at",
        [run.clone(), step, value, now, now],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't record a step of run '" +
          run +
          "': " +
          e.message,
      );
    }
  }

  // Records a failed step and marks the workflow run as failed with the error message.
  async recordFailure(
    run: string,
    step: i64,
    error: string,
    name: string = "",
  ): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "INSERT INTO durable_runs (id, name, status, created_at, updated_at, last_error) VALUES (?, '', 'failed', ?, ?, ?) ON CONFLICT(id) DO UPDATE SET status = 'failed', updated_at = excluded.updated_at, finished_at = NULL, last_error = excluded.last_error",
        [run.clone(), now, now, error.clone()],
      );
      await db.run(
        "INSERT INTO durable_steps (run, step, value, name, status, error, attempts, started_at, finished_at) VALUES (?, ?, 'null', ?, 'failed', ?, 1, ?, ?) ON CONFLICT(run, step) DO UPDATE SET name = CASE WHEN excluded.name != '' THEN excluded.name ELSE durable_steps.name END, status = 'failed', error = excluded.error, attempts = durable_steps.attempts + 1, finished_at = excluded.finished_at",
        [run.clone(), step, name, error, now, now],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't record failure for run '" +
          run +
          "': " +
          e.message,
      );
    }
  }

  // Marks a workflow run as cancelled.
  async cancel(run: string, reason: string = ""): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "UPDATE durable_runs SET status = 'cancelled', cancel_reason = ?, finished_at = ?, updated_at = ? WHERE id = ?",
        [reason.length > 0 ? reason : null, now, now, run.clone()],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't cancel run '" + run + "': " + e.message,
      );
    }
  }

  async finish(run: string): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run("DELETE FROM durable_steps WHERE run = ?", [run.clone()]);
      await db.run("DELETE FROM durable_timers WHERE run = ?", [run.clone()]);
      await db.run("DELETE FROM durable_event_waits WHERE run = ?", [
        run.clone(),
      ]);
      await db.run("DELETE FROM durable_events WHERE run = ?", [run.clone()]);
      await db.run(
        "UPDATE durable_runs SET status = 'completed', finished_at = ?, updated_at = ?, last_error = NULL, cancel_reason = NULL WHERE id = ?",
        [now, now, run.clone()],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't finish run '" + run + "': " + e.message,
      );
    }
  }

  async unfinished(): Promise<string[]> {
    let out: string[] = [];
    try {
      const db = this.#handle();
      const rows = await db.query<{ run: string }>(
        "SELECT id AS run FROM durable_runs WHERE status IN ('pending', 'running') ORDER BY id",
      );
      for (const r of rows) out.push(r.run.clone());
    } catch (e) {
      assert(false, "the durable store can't list its runs: " + e.message);
    }
    return out;
  }

  async scheduleTimer(run: string, step: i64, wakeAt: i64): Promise<i64> {
    let recorded: i64 = wakeAt;
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "INSERT INTO durable_runs (id, name, status, created_at, updated_at) VALUES (?, '', 'running', ?, ?) ON CONFLICT(id) DO UPDATE SET status = 'running', updated_at = excluded.updated_at, finished_at = NULL",
        [run.clone(), now, now],
      );
      await db.run(
        "INSERT OR IGNORE INTO durable_timers (run, step, wake_at, status, created_at) VALUES (?, ?, ?, 'waiting', ?)",
        [run.clone(), step, wakeAt, now],
      );
      const row = await db.queryOne<{ wake_at: i64 }>(
        "SELECT wake_at FROM durable_timers WHERE run = ? AND step = ?",
        [run.clone(), step],
      );
      if (row !== null) recorded = row.wake_at;
    } catch (e) {
      assert(
        false,
        "the durable store can't schedule timer for run '" +
          run +
          "': " +
          e.message,
      );
    }
    return recorded;
  }

  async completeTimer(run: string, step: i64): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "UPDATE durable_timers SET status = 'fired', fired_at = ? WHERE run = ? AND step = ?",
        [now, run.clone(), step],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't complete timer for run '" +
          run +
          "': " +
          e.message,
      );
    }
  }

  async sendEvent(run: string, name: string, payload: string): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "INSERT INTO durable_events (run, name, payload, status, created_at) VALUES (?, ?, ?, 'pending', ?)",
        [run.clone(), name, payload, now],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't send event for run '" +
          run +
          "': " +
          e.message,
      );
    }
  }

  async registerWait(
    run: string,
    step: i64,
    name: string,
    deadline: i64 | null,
  ): Promise<i64 | null> {
    let recorded: i64 | null = deadline;
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "INSERT INTO durable_runs (id, name, status, created_at, updated_at) VALUES (?, '', 'running', ?, ?) ON CONFLICT(id) DO UPDATE SET status = 'running', updated_at = excluded.updated_at, finished_at = NULL",
        [run.clone(), now, now],
      );
      await db.run(
        "INSERT OR IGNORE INTO durable_event_waits (run, step, name, deadline, status, created_at) VALUES (?, ?, ?, ?, 'waiting', ?)",
        [run.clone(), step, name, deadline, now],
      );
      const row = await db.queryOne<{ deadline: i64 | null }>(
        "SELECT deadline FROM durable_event_waits WHERE run = ? AND step = ?",
        [run.clone(), step],
      );
      if (row !== null) recorded = row.deadline;
    } catch (e) {
      assert(
        false,
        "the durable store can't register event wait for run '" +
          run +
          "': " +
          e.message,
      );
    }
    return recorded;
  }

  async pollEvent(
    run: string,
    step: i64,
    name: string,
  ): Promise<string | null> {
    let found: string | null = null;
    try {
      const db = this.#handle();
      const now = Date.now();
      const bound = await db.queryOne<{ payload: string }>(
        "SELECT payload FROM durable_events WHERE run = ? AND step = ? AND status = 'delivered' ORDER BY id ASC LIMIT 1",
        [run.clone(), step],
      );
      if (bound !== null) {
        await db.run(
          "UPDATE durable_event_waits SET status = 'received', resolved_at = COALESCE(resolved_at, ?) WHERE run = ? AND step = ?",
          [now, run.clone(), step],
        );
        return bound.payload.clone();
      }
      const next = await db.queryOne<{ id: i64; payload: string }>(
        "SELECT id, payload FROM durable_events WHERE run = ? AND name = ? AND status = 'pending' ORDER BY id ASC LIMIT 1",
        [run.clone(), name],
      );
      if (next !== null) {
        const claimed = await db.run(
          "UPDATE durable_events SET status = 'delivered', step = ?, delivered_at = ? WHERE id = ? AND status = 'pending'",
          [step, now, next.id],
        );
        if (claimed.changes === 1) {
          await db.run(
            "UPDATE durable_event_waits SET status = 'received', resolved_at = ? WHERE run = ? AND step = ? AND status = 'waiting'",
            [now, run.clone(), step],
          );
          found = next.payload.clone();
        }
      }
    } catch (e) {
      assert(
        false,
        "the durable store can't poll events for run '" +
          run +
          "': " +
          e.message,
      );
    }
    return found;
  }

  async timeoutWait(run: string, step: i64): Promise<void> {
    try {
      const db = this.#handle();
      const now = Date.now();
      await db.run(
        "UPDATE durable_event_waits SET status = 'timed_out', resolved_at = ? WHERE run = ? AND step = ? AND status = 'waiting'",
        [now, run.clone(), step],
      );
    } catch (e) {
      assert(
        false,
        "the durable store can't time out event wait for run '" +
          run +
          "': " +
          e.message,
      );
    }
  }
}

type MemoryTimer = {
  wakeAt: i64;
  fired: boolean;
};

type MemoryWait = {
  name: string;
  deadline: i64 | null;
  status: string;
};

type MemoryEvent = {
  id: i64;
  run: string;
  name: string;
  payload: string;
  status: string;
  step: i64 | null;
};

type MemoryState = {
  runs: Set<string>;
  steps: Map<string, Map<i64, string>>;
  timers: Map<string, Map<i64, MemoryTimer>>;
  waits: Map<string, Map<i64, MemoryWait>>;
  events: MemoryEvent[];
  nextEventId: i64;
};

// An in-memory DurableStore for tests and single-process durable runs.
export class MemoryStore {
  #state: shared<{ data: Lock<MemoryState> }>;

  constructor() {
    this.#state = shared({
      data: new Lock<MemoryState>({
        runs: new Set<string>(),
        steps: new Map<string, Map<i64, string>>(),
        timers: new Map<string, Map<i64, MemoryTimer>>(),
        waits: new Map<string, Map<i64, MemoryWait>>(),
        events: [],
        nextEventId: 1,
      }),
    });
  }

  static #fromShared(state: shared<{ data: Lock<MemoryState> }>): MemoryStore {
    let store = new MemoryStore();
    store.#state = state;
    return store;
  }

  clone(): MemoryStore {
    return MemoryStore.#fromShared(this.#state.clone());
  }

  async steps(run: string): Promise<string[]> {
    return this.#state.data.update((s) => {
      const m = s.steps.get(run);
      if (m === undefined) return [];
      let keys: i64[] = [];
      for (const k of m.keys()) keys.push(k);
      keys.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
      let out: string[] = [];
      for (const k of keys) {
        const v = m.get(k);
        if (v !== undefined) out.push(v.clone());
      }
      return out;
    });
  }

  async record(run: string, step: i64, value: string): Promise<void> {
    this.#state.data.update((s) => {
      s.runs.add(run.clone());
      let m = s.steps.get(run);
      if (m === undefined) {
        let fresh = new Map<i64, string>();
        fresh.set(step, value);
        s.steps.set(run.clone(), fresh);
      } else {
        m.set(step, value);
        s.steps.set(run.clone(), m);
      }
    });
  }

  async finish(run: string): Promise<void> {
    this.#state.data.update((s) => {
      s.runs.delete(run);
      s.steps.delete(run);
      s.timers.delete(run);
      s.waits.delete(run);
      let kept: MemoryEvent[] = [];
      for (const ev of s.events) {
        if (ev.run !== run) kept.push(ev.clone());
      }
      s.events = kept;
    });
  }

  async unfinished(): Promise<string[]> {
    return this.#state.data.update((s) => {
      let out: string[] = [];
      for (const r of s.runs) out.push(r.clone());
      out.sort();
      return out;
    });
  }

  async scheduleTimer(run: string, step: i64, wakeAt: i64): Promise<i64> {
    return this.#state.data.update((s) => {
      s.runs.add(run.clone());
      let m = s.timers.get(run);
      if (m === undefined) {
        let fresh = new Map<i64, MemoryTimer>();
        fresh.set(step, { wakeAt, fired: false });
        s.timers.set(run.clone(), fresh);
        return wakeAt;
      }
      const existing = m.get(step);
      if (existing !== undefined) return existing.wakeAt;
      m.set(step, { wakeAt, fired: false });
      s.timers.set(run.clone(), m);
      return wakeAt;
    });
  }

  async completeTimer(run: string, step: i64): Promise<void> {
    this.#state.data.update((s) => {
      let m = s.timers.get(run);
      if (m === undefined) return;
      const existing = m.get(step);
      if (existing !== undefined) {
        m.set(step, { wakeAt: existing.wakeAt, fired: true });
        s.timers.set(run.clone(), m);
      }
    });
  }

  async sendEvent(run: string, name: string, payload: string): Promise<void> {
    this.#state.data.update((s) => {
      const id = s.nextEventId;
      s.nextEventId = id + 1;
      s.events.push({
        id,
        run: run.clone(),
        name,
        payload,
        status: "pending",
        step: null,
      });
    });
  }

  async registerWait(
    run: string,
    step: i64,
    name: string,
    deadline: i64 | null,
  ): Promise<i64 | null> {
    return this.#state.data.update((s) => {
      s.runs.add(run.clone());
      let m = s.waits.get(run);
      if (m === undefined) {
        let fresh = new Map<i64, MemoryWait>();
        fresh.set(step, { name, deadline, status: "waiting" });
        s.waits.set(run.clone(), fresh);
        return deadline;
      }
      const existing = m.get(step);
      if (existing !== undefined) return existing.deadline;
      m.set(step, { name, deadline, status: "waiting" });
      s.waits.set(run.clone(), m);
      return deadline;
    });
  }

  async pollEvent(
    run: string,
    step: i64,
    name: string,
  ): Promise<string | null> {
    return this.#state.data.update((s) => {
      for (const ev of s.events) {
        if (ev.run === run && ev.step === step && ev.status === "delivered") {
          return ev.payload.clone();
        }
      }
      for (let i: usize = 0; i < s.events.length; i++) {
        if (
          s.events[i]!.run === run &&
          s.events[i]!.name === name &&
          s.events[i]!.status === "pending"
        ) {
          const payload = s.events[i]!.payload.clone();
          s.events[i]!.status = "delivered";
          s.events[i]!.step = step;
          let wm = s.waits.get(run);
          if (wm !== undefined) {
            const w = wm.get(step);
            if (w !== undefined) {
              wm.set(step, {
                name: w.name.clone(),
                deadline: w.deadline,
                status: "received",
              });
              s.waits.set(run.clone(), wm);
            }
          }
          return payload;
        }
      }
      return null;
    });
  }

  async timeoutWait(run: string, step: i64): Promise<void> {
    this.#state.data.update((s) => {
      let wm = s.waits.get(run);
      if (wm === undefined) return;
      const w = wm.get(step);
      if (w !== undefined && w.status === "waiting") {
        wm.set(step, {
          name: w.name.clone(),
          deadline: w.deadline,
          status: "timed_out",
        });
        s.waits.set(run.clone(), wm);
      }
    });
  }
}

// Sends a typed JSON event to a durable run via `store`.
export async function sendEvent<T>(
  store: Dyn<DurableStore>,
  runId: string,
  name: string,
  payload: T,
): Promise<void> {
  unsafe {
    fsh_rt_json_exact();
  }
  const text = JSON.stringify(payload);
  await store.sendEvent(runId, name, text);
}

// One run of a @durable function, by its id in its store: given as the function's first
// argument, it replays the steps the run recorded before, then records each await after them.
export class Durable {
  readonly id: string;
  #store: Dyn<DurableStore>;
  #saved: Lock<string[]>;
  #loaded: Atomic<boolean>;
  #next: Atomic<i64>;

  constructor(store: Dyn<DurableStore>, id: string) {
    this.id = id;
    this.#store = store;
    this.#saved = new Lock<string[]>([]);
    this.#loaded = new Atomic(false);
    this.#next = new Atomic(0);
  }

  // Whether the run recorded its next await before, reading what it recorded the first time.
  async __replaying(): Promise<boolean> {
    if (!this.#loaded.exchange(true)) {
      const steps = await this.#store.steps(this.id);
      this.#saved.update((s) => {
        for (const step of steps) s.push(step.clone());
      });
    }
    const at = this.#next.load();
    return this.#saved.update((s) => at < (s.length as i64));
  }

  // What the next await gave when it was recorded, read back as its type.
  __replayed<T>(): T {
    const at = this.#next.add(1);
    const text = this.#saved.update((s) => s[at as usize]!.clone());
    // Held in an object, as the array's pop would give a recorded null as no value.
    let found: { value: T }[] = [];
    try {
      unsafe {
        fsh_rt_json_exact();
      }
      const value = JSON.parse<T>(text);
      found.push({ value });
    } catch (e) {
      assert(
        false,
        "durable run '" +
          this.id +
          "' recorded a step its code no longer awaits there: " +
          e.message,
      );
    }
    return found.pop()!.value;
  }

  // Records what the next await gave, then gives it on.
  async __recorded<T>(value: T): Promise<T> {
    const at = this.#next.add(1);
    unsafe {
      fsh_rt_json_exact();
    }
    const text = JSON.stringify(value);
    await this.#store.record(this.id, at, text);
    return value;
  }

  // What the next await gives: what the run recorded there before, or else what work gives,
  // recorded. Fish's promises are lazy, so work a run replays never runs.
  async __step<T>(work: Promise<T>): Promise<T> {
    const replaying = await this.__replaying();
    if (replaying) return this.__replayed<T>();
    const value = await work;
    return await this.__recorded<T>(value);
  }

  // The same for an await whose value nothing keeps, recorded as having ended.
  async __pass<T>(work: Promise<T>): Promise<void> {
    const replaying = await this.__replaying();
    if (replaying) {
      this.#next.add(1);
      return;
    }
    await work;
    const at = this.#next.add(1);
    await this.#store.record(this.id, at, "null");
  }

  // The run's arguments: those it recorded first, or else these, recorded.
  async __args<T>(given: T): Promise<T> {
    const replaying = await this.__replaying();
    if (replaying) return this.__replayed<T>();
    return await this.__recorded<T>(given);
  }

  async __finished(): Promise<void> {
    await this.#store.finish(this.id);
  }

  // Sleeps for `ms` milliseconds, persisting the target wake-up timestamp in the store
  // so that if the process restarts before the timer fires, replay waits only the
  // remaining duration (or completes immediately if the target time has passed).
  async sleep(ms: i64): Promise<void> {
    const delay: i64 = ms > 0 ? ms : 0;
    const target: i64 = Date.now() + delay;
    await this.sleepUntil(target);
  }

  // Sleeps until epoch timestamp `timestampMs` (ms), persisting it in the store on first
  // execution so restarts resume with the recorded wake-up time.
  async sleepUntil(timestampMs: i64): Promise<void> {
    const at = this.#next.load();
    const wakeAt = await this.#store.scheduleTimer(this.id, at, timestampMs);
    const remaining = wakeAt - Date.now();
    if (remaining > 0) await sleep(remaining);
    await this.#store.completeTimer(this.id, at);
  }

  // Waits for a named event sent to this run, with an optional timeout persisted as an
  // absolute deadline so both the wait and its timeout survive restarts.
  async waitForEvent<T>(
    name: string,
    options?: WaitEventOptions,
  ): Promise<EventOutcome<T>> {
    const at = this.#next.load();
    let requestedDeadline: i64 | null = null;
    let pollMs: i64 = 15;
    if (options !== undefined) {
      if (options!.timeoutMs !== undefined) {
        const t = options!.timeoutMs!;
        requestedDeadline = Date.now() + (t > 0 ? t : 0);
      }
      if (
        options!.pollIntervalMs !== undefined &&
        options!.pollIntervalMs! > 0
      ) {
        pollMs = options!.pollIntervalMs!;
      }
    }
    const deadline = await this.#store.registerWait(
      this.id,
      at,
      name.clone(),
      requestedDeadline,
    );
    while (true) {
      const payload = await this.#store.pollEvent(this.id, at, name.clone());
      if (payload !== null) {
        let found: { value: T }[] = [];
        try {
          unsafe {
            fsh_rt_json_exact();
          }
          const parsed = JSON.parse<T>(payload);
          found.push({ value: parsed });
        } catch (e) {
          assert(
            false,
            "durable run '" +
              this.id +
              "' received event '" +
              name +
              "' with payload that doesn't match its type: " +
              e.message,
          );
        }
        return { status: "received", value: found.pop()!.value };
      }
      if (deadline !== null) {
        const remaining = deadline - Date.now();
        if (remaining <= 0) {
          await this.#store.timeoutWait(this.id, at);
          return { status: "timeout" };
        }
        const waitSlice = remaining < pollMs ? remaining : pollMs;
        await sleep(waitSlice);
      } else {
        await sleep(pollMs);
      }
    }
  }

  // False, as the condition of the checks the lowering makes that never run: they only type
  // what a run keeps across an await, which has to be Json.
  __never(): boolean {
    return false;
  }
}
