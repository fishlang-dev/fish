import { Database, type SqliteError } from "std:sqlite";

// Has the next JSON.stringify or JSON.parse keep NaN, the infinities and -0, still as JSON text.
declare function fsh_rt_json_exact(): void;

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
}

// A DurableStore in a SQLite database, its steps in the table durable_steps.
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
  static async open(path: string): Promise<SqliteStore> throws SqliteError {
    const db = await Database.open(path);
    await db.run(
      "CREATE TABLE IF NOT EXISTS durable_steps (run TEXT NOT NULL, step INTEGER NOT NULL, value TEXT NOT NULL, PRIMARY KEY (run, step))",
    );
    return new SqliteStore(db);
  }

  // Another handle on the same database, for a store given to more than one run.
  clone(): SqliteStore {
    return new SqliteStore(this.#handle());
  }

  async steps(run: string): Promise<string[]> {
    let out: string[] = [];
    try {
      const db = this.#handle();
      const rows = await db.query<{ value: string }>(
        "SELECT value FROM durable_steps WHERE run = ? ORDER BY step",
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
      await db.run(
        "INSERT OR REPLACE INTO durable_steps (run, step, value) VALUES (?, ?, ?)",
        [run.clone(), step, value],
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

  async finish(run: string): Promise<void> {
    try {
      const db = this.#handle();
      await db.run("DELETE FROM durable_steps WHERE run = ?", [run.clone()]);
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
        "SELECT DISTINCT run FROM durable_steps ORDER BY run",
      );
      for (const r of rows) out.push(r.run.clone());
    } catch (e) {
      assert(false, "the durable store can't list its runs: " + e.message);
    }
    return out;
  }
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

  // False, as the condition of the checks the lowering makes that never run: they only type
  // what a run keeps across an await, which has to be Json.
  __never(): boolean {
    return false;
  }
}
