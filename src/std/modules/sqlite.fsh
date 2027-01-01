import { hash, randomBytes } from "crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeFileAtomicSync,
  writeFileSync,
} from "std:fs";
import { dirname, join as __replicateJoin } from "std:path";
import { S3Client, S3Error, type S3Options } from "std:s3";
import type { CompiledQuery, QueryValue } from "std:query";
import { DatabaseError, type DbValue, type Dialect } from "std:db";
import {
  __migrationOrder,
  __migrationScript,
  type Migration,
  type MigrationError,
} from "std:migrations";
import {
  __clampListLimit,
  __jobSettings,
  __jobState,
  __nextCronSlot,
  __queueSettings,
  __repeatSlotKey,
  __resolvedRepeatKey,
  __retryDelay,
  __LEASE_LAPSED,
  __claimToken,
  type __RawJobRow,
  type DeadJob,
  type EnqueueOptions,
  type Job,
  type JobSettings,
  type JobSummary,
  type QueueOptions,
  type QueueSettings,
  type RepeatOptions,
} from "std:jobs";
declare function fsh_rt_sqlite_database(): i64;
declare function fsh_rt_sqlite_open(
  db: i64,
  path: Ptr<u8>,
  readonly: i64,
  timeout: i64,
  wal: i64,
): i64;
declare function fsh_rt_sqlite_exec(statement: i64, sql: Ptr<u8>): i64;
declare function fsh_rt_sqlite_idle(statement: i64): i64;
declare function fsh_rt_sqlite_restore(statement: i64, idle: i64): void;
declare function fsh_rt_sqlite_transaction(): i64;
declare function fsh_rt_sqlite_transaction_release(transaction: i64): void;
declare function fsh_rt_sqlite_abandon(db: i64, transaction: i64): void;
declare function fsh_rt_sqlite_forsake(transaction: i64): void;
declare function fsh_rt_sqlite_begin(statement: i64): i64;
declare function fsh_rt_sqlite_commit(statement: i64): i64;
declare function fsh_rt_sqlite_rollback(statement: i64): i64;
declare function fsh_rt_sqlite_error(db: i64): Ptr<u8>;
declare function fsh_rt_sqlite_retain(db: i64): void;
declare function fsh_rt_sqlite_release(db: i64): void;
declare function fsh_rt_sqlite_close(db: i64): void;
declare function fsh_rt_sqlite_statement(db: i64): i64;
declare function fsh_rt_sqlite_statement_beside(statement: i64): i64;
declare function fsh_rt_sqlite_statement_in(db: i64, transaction: i64): i64;
declare function fsh_rt_sqlite_statement_retain(statement: i64): void;
declare function fsh_rt_sqlite_statement_release(statement: i64): void;
declare function fsh_rt_sqlite_finalize(statement: i64): void;
declare function fsh_rt_sqlite_lock(statement: i64): i64;
declare function fsh_rt_sqlite_unlock(statement: i64, finalize: i64): i64;
declare function fsh_rt_sqlite_writes(statement: i64): i64;
declare function fsh_rt_sqlite_prepare(
  statement: i64,
  sql: Ptr<u8>,
  length: i64,
): i64;
declare function fsh_rt_sqlite_reset(statement: i64): i64;
declare function fsh_rt_sqlite_parameters(statement: i64): i64;
declare function fsh_rt_sqlite_parameter_name(statement: i64, at: i64): Ptr<u8>;
declare function fsh_rt_sqlite_bind_null(statement: i64, at: i64): i64;
declare function fsh_rt_sqlite_bind_integer(
  statement: i64,
  at: i64,
  value: i64,
): i64;
declare function fsh_rt_sqlite_bind_double(
  statement: i64,
  at: i64,
  value: f64,
): i64;
declare function fsh_rt_sqlite_bind_text(
  statement: i64,
  at: i64,
  text: Ptr<u8>,
  length: i64,
): i64;
declare function fsh_rt_sqlite_bind_blob(
  statement: i64,
  at: i64,
  data: Ptr<u8>,
  length: i64,
): i64;
declare function fsh_rt_sqlite_step(statement: i64): i64;
declare function fsh_rt_sqlite_row(statement: i64): Ptr<u8>;
declare function fsh_rt_sqlite_changes(statement: i64): i64;
declare function fsh_rt_sqlite_last_insert_rowid(statement: i64): i64;
declare function fsh_rt_sqlite_backup_new(db: i64): i64;
declare function fsh_rt_sqlite_backup_retain(backup: i64): void;
declare function fsh_rt_sqlite_backup_init(backup: i64, path: Ptr<u8>): i64;
declare function fsh_rt_sqlite_backup_step(backup: i64, pages: i64): i64;
declare function fsh_rt_sqlite_backup_remaining(backup: i64): i64;
declare function fsh_rt_sqlite_backup_total(backup: i64): i64;
declare function fsh_rt_sqlite_backup_error(backup: i64): Ptr<u8>;
declare function fsh_rt_sqlite_backup_finish(backup: i64): i64;
declare function fsh_rt_sqlite_backup_release(backup: i64): void;

// A value a statement's ?, ?1 or :name can take: a boolean is bound as 0 or 1, bytes as a BLOB.
export type SqlValue = null | boolean | i64 | f64 | string | u8[];

// A statement's parameters: in order, or by name from a Map whose keys are the names written as
// :name, $name or @name in the SQL, without that first character.
export type SqlParams = SqlValue[] | Map<string, SqlValue>;

// What SQLite said went wrong, with its primary result code: 1 for bad SQL, 19 for a constraint.
export class SqliteError extends Error {
  code: i64;
  constructor(message: string, code: i64) {
    super(message);
    this.name = "SqliteError";
    this.code = code;
  }
}

// A row that can't be read as the type asked for: a column it needs is missing, null where the
// field can't be, or of another type.
export class RowError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "RowError";
  }
}

// How Database.open connects: readonly opens without writing or making the file, busyTimeout is how
// many milliseconds a call waits for a lock another connection holds, or for a transaction open on
// this Database (5000 when not given, and 0 fails at once), wal puts the database in
// write-ahead-log mode, and replicate ships its write-ahead log and snapshots to object storage.
export type OpenOptions = {
  readonly?: boolean;
  busyTimeout?: i64;
  wal?: boolean;
  replicate?: string | ReplicateOptions;
};

// What a statement that reads no rows did: how many rows it inserted, updated or deleted, and the
// rowid of the connection's last insert.
export type RunResult = { changes: i64; lastInsertRowid: i64 };

// Progress reported after each online backup step: how many pages remain to be copied and the
// source database's current total page count.
export type BackupProgress = { remaining: i64; total: i64 };

// Options for Database.backup: pagesPerStep is how many pages each blocking step copies (default
// 100), pauseMs is the pause between steps so writers can run (default 5), and progress is called
// on the async task after each step.
export type BackupOptions = {
  pagesPerStep?: i64;
  pauseMs?: i64;
  progress?: (p: BackupProgress) => void throws Error;
};

// A run's rows, each as the JSON the runtime wrote it as, and its counts.
type Outcome = { rows: string[]; changes: i64; lastInsertRowid: i64 };

// A caller waiting for its turn on a connection, alone when it is to begin a transaction, and the
// channel that says its turn has come.
type Waiter = { alone: boolean; ready: Channel<boolean> };

// Who runs on a connection: statements made through its Database, any number of them, which take
// the runtime's lock one by one, or a single transaction, in the order they asked. Turns are
// numbered, those waiting from first on, in waiting from its index from on: null is one given up.
// holder is the transaction's turn, or 0, and holds how many hold it. due has the turns let in, the
// last of them at since, that their callers have yet to take.
type Line = {
  waiting: (Waiter | null)[];
  from: usize;
  first: i64;
  last: i64;
  running: i64;
  holder: i64;
  holds: i64;
  due: Set<i64>;
  since: f64;
  closed: boolean;
};

type Turns = shared<{ line: Lock<Line>; timeout: i64; slots: Semaphore }>;

function newTurns(timeout: i64): Turns {
  return shared({
    line: new Lock<Line>({
      waiting: [],
      from: 0,
      first: 1,
      last: 0,
      running: 0,
      holder: 0,
      holds: 0,
      due: new Set<i64>(),
      since: 0,
      closed: false,
    }),
    timeout,
    slots: new Semaphore(1),
  });
}

function mayRun(l: Ref<Line>, alone: boolean): boolean {
  return l.closed || (l.holder === 0 && !(alone && l.running > 0));
}

function admit(l: Mut<Line>, turn: i64, alone: boolean): void {
  if (!alone) l.running += 1;
  else if (!l.closed) {
    l.holder = turn;
    l.holds = 1;
  }
}

function waits(l: Ref<Line>, turn: i64): boolean {
  return l.from < l.waiting.length && turn >= l.first;
}

// Takes a turn, giving its number, and the channel to wait on when it hasn't come.
function join(
  l: Mut<Line>,
  alone: boolean,
): { number: i64; ready: Channel<boolean> | null } {
  l.last += 1;
  const number = l.last;
  if (l.from === l.waiting.length) {
    if (mayRun(l, alone)) {
      admit(l, number, alone);
      return { number, ready: null };
    }
    l.waiting = [];
    l.from = 0;
    l.first = number;
  }
  const ready = new Channel<boolean>(1);
  l.waiting.push({ alone, ready: ready.clone() });
  return { number, ready };
}

// Takes the place at i out of the line.
function vacate(l: Mut<Line>, i: usize): Waiter | null {
  let out = l.waiting.splice(i as i64, 1, null);
  return out.pop() ?? null;
}

// Lets in whoever is first in line and may run now.
function advance(l: Mut<Line>): void {
  while (l.from < l.waiting.length) {
    const at = l.from;
    const alone = l.waiting[at]?.alone;
    if (alone !== undefined && !mayRun(l, alone)) break;
    const w = vacate(l, at);
    if (w !== null) {
      const turn = l.first;
      admit(l, turn, w.alone);
      l.due.add(turn);
      l.since = performance.now();
      w.ready.trySend(true);
    }
    l.from += 1;
    l.first += 1;
  }
  if (l.from >= 64 && l.from * 2 > l.waiting.length) {
    l.waiting.splice(0, l.from as i64);
    l.from = 0;
  }
}

// Takes back the turns let in that no caller has taken for ms, as one in a generator nobody is
// asking for its next row can't, so they don't keep out those behind. Their callers join again.
function reclaim(l: Mut<Line>, ms: i64): void {
  if (l.due.size === 0 || performance.now() - l.since < (ms as f64)) return;
  if (l.due.has(l.holder)) l.holder = 0;
  else l.running -= l.due.size as i64;
  l.due.clear();
  advance(l);
}

// A turn on a connection, waited for or come, given up or ended as it is dropped. The jobs run in a
// transaction hold clones of its turn, which so outlives a caller that stopped waiting for them.
class Turn {
  #turns: Turns;
  #number: i64;
  #alone: boolean;
  #taken: boolean;

  constructor(turns: Turns, number: i64, alone: boolean, taken: boolean) {
    this.#turns = turns;
    this.#number = number;
    this.#alone = alone;
    this.#taken = taken;
  }

  // Another hold on a transaction's turn.
  clone(): Turn {
    return (
      held(this.#turns, this.#number) ??
      new Turn(this.#turns.clone(), this.#number, true, true)
    );
  }

  // Where the transaction's turn is, for a statement prepared on it.
  place(calls: Calls): Inside {
    return new Inside(this.#turns.clone(), this.#number, calls);
  }

  // Takes the turn when it has come. True says to wait on, and null that it came and was taken back.
  take(this: Mut<this>): boolean | null {
    const n = this.#number;
    const waiting = this.#turns.line.update((l) =>
      waits(l, n) ? true : l.due.delete(n) ? false : null,
    );
    this.#taken = waiting === false;
    return waiting;
  }

  // A job has run. over says the transaction has ended, by whatever it ran, so the connection is
  // the next one's.
  ran(over: boolean): void {
    if (!over) return;
    this.#turns.line.update((l) => {
      if (l.holder !== this.#number) return;
      l.holder = 0;
      advance(l);
    });
  }

  [Symbol.dispose](this: Mut<this>): void {
    const n = this.#number;
    this.#turns.line.update((l) => {
      if (waits(l, n)) {
        const at = l.from + ((n - l.first) as usize);
        vacate(l, at);
      } else if (!this.#taken && !l.due.delete(n)) return;
      else if (!this.#alone) l.running -= 1;
      else if (l.holder === n) {
        l.holds -= 1;
        if (l.holds === 0) l.holder = 0;
      }
      advance(l);
    });
  }
}

// Another hold on the turn of the transaction numbered so, or null once it has ended.
function held(turns: Ref<Turns>, number: i64): Turn | null {
  const open = turns.line.update((l) => {
    if (l.holder !== number) return false;
    l.holds += 1;
    return true;
  });
  return open ? new Turn(turns.clone(), number, true, true) : null;
}

// A transaction's one permit, for its calls and those of the statements prepared on it.
type Calls = shared<{ slots: Semaphore }>;

// The transaction a statement was prepared on. It holds no turn, so a statement kept after the
// transaction neither keeps the connection from the next nor runs in it.
class Inside {
  #turns: Turns;
  #number: i64;
  #calls: Calls;

  constructor(turns: Turns, number: i64, calls: Calls) {
    this.#turns = turns;
    this.#number = number;
    this.#calls = calls;
  }

  clone(): Inside {
    return new Inside(this.#turns.clone(), this.#number, this.#calls.clone());
  }

  // Waits for the transaction's calls made before this one.
  async enter(this: Ref<this>): Promise<Entry> throws SqliteError {
    const permit = await this.#calls.slots.acquire();
    const turn = held(this.#turns, this.#number);
    if (turn === null) throw ended();
    return { turn, permit };
  }
}

// What a prepared statement's run holds: its turn, and a permit for a call in a transaction.
type Entry = { turn: Turn; permit: Permit | null };

function ended(): SqliteError {
  return new SqliteError(
    "the transaction has ended; begin another with Database.begin",
    21,
  );
}

async function comes(ready: Ref<Channel<boolean>>, ms: i64): Promise<void> {
  await Promise.race([ready.receive(), sleep(ms)]);
}

// Waits for the caller's turn, alone to begin a transaction, holding no thread, and refuses it once
// it has waited busyTimeout with a transaction open. Statements end by themselves, so a begin waits
// for those running however long they take.
async function entered(
  turns: Turns,
  alone: boolean,
): Promise<Turn> throws SqliteError {
  let ms = turns.timeout;
  while (true) {
    const { number, ready } = turns.line.update((l) => join(l, alone));
    let turn = new Turn(turns.clone(), number, alone, ready === null);
    if (ready === null) return turn;
    while (true) {
      await comes(ready, ms);
      const waiting = turn.take();
      if (waiting === false) return turn;
      if (waiting === null) break;
      // A busyTimeout of 0 would otherwise ask again without a pause.
      ms = Math.max(turns.timeout, 10);
      const locked = turns.line.update((l) => {
        reclaim(l, ms);
        return l.holder !== 0 && waits(l, number);
      });
      if (locked)
        throw new SqliteError(
          "database is locked: this waited " +
            String(turns.timeout) +
            " ms for a transaction open on the same Database; run it on the transaction, or end that first",
          5,
        );
    }
  }
}

// The handles a Statement is made from. A class of this module's own, so that only prepare can
// make a Statement: a number passed for a handle would be read as an address.
class Prepared {
  db: i64;
  statement: i64;
  turns: Turns | Inside;
  // A hidden field, so an object literal can't stand in for one.
  readonly #made: boolean = true;
  constructor(db: i64, statement: i64, turns: Turns | Inside) {
    this.db = db;
    this.statement = statement;
    this.turns = turns;
  }
}

function failure(db: i64, code: i64): SqliteError {
  return new SqliteError(unsafe { fromCString(fsh_rt_sqlite_error(db)) }, code);
}

// Text as bytes with a NUL after them, so a pointer can be taken to empty text too.
function terminated(text: string): u8[] {
  let bytes = new TextEncoder().encode(text);
  bytes.push(0);
  return bytes;
}

function bind(statement: i64, at: i64, p: Ref<SqlValue>): i64 {
  if (p === null) return unsafe { fsh_rt_sqlite_bind_null(statement, at) };
  if (typeof p === "boolean")
    return unsafe { fsh_rt_sqlite_bind_integer(statement, at, p ? 1 : 0) };
  if (typeof p === "string") {
    const bytes = terminated(p);
    return unsafe {
      fsh_rt_sqlite_bind_text(
        statement,
        at,
        ptrOf(bytes[0]),
        (bytes.length as i64) - 1,
      )
    };
  }
  if (typeof p === "number") {
    if (!__holdsFloat(p))
      return unsafe { fsh_rt_sqlite_bind_integer(statement, at, p as i64) };
    // SQLite stores NaN as NULL.
    return unsafe { fsh_rt_sqlite_bind_double(statement, at, p as f64) };
  }
  const none: u8[] = [0 as u8];
  return p.length === 0
    ? unsafe { fsh_rt_sqlite_bind_blob(statement, at, ptrOf(none[0]), 0) }
    : unsafe {
        fsh_rt_sqlite_bind_blob(statement, at, ptrOf(p[0]), p.length as i64)
      };
}

// Binds params to a statement just compiled or reset, giving the failure back as stepped does.
function bound(
  db: i64,
  statement: i64,
  params: Ref<SqlParams>,
): SqliteError | null {
  const takes = unsafe { fsh_rt_sqlite_parameters(statement) };
  if (params instanceof Map) return boundByName(db, statement, takes, params);
  const given = params.length as i64;
  if (takes !== given)
    return new SqliteError(
      "the statement takes " +
        String(takes) +
        (takes === 1 ? " parameter" : " parameters") +
        ", but " +
        String(given) +
        (given === 1 ? " was" : " were") +
        " given",
      25,
    );
  let at: i64 = 1;
  for (const p of params) {
    const code = bind(statement, at, p);
    if (code !== 0) return failure(db, code);
    at += 1;
  }
  return null;
}

// Binds each named parameter from the Map's value for its name. A parameter with no name, a name
// the Map lacks, or a key no parameter has is refused, as SQLite would bind NULL or ignore it.
function boundByName(
  db: i64,
  statement: i64,
  takes: i64,
  params: Ref<Map<string, SqlValue>>,
): SqliteError | null {
  let used = new Set<string>();
  for (let at: i64 = 1; at <= takes; at++) {
    const name = unsafe {
      fromCString(fsh_rt_sqlite_parameter_name(statement, at))
    };
    if (name.length === 0 || name.startsWith("?"))
      return new SqliteError(
        "parameter " +
          String(at) +
          " has no name for a Map to give it a value by; write it as :name or $name, or pass the values in an array",
        25,
      );
    const key = name.slice(1);
    if (!params.has(key))
      return new SqliteError(
        "no value is given for the statement's parameter " +
          name +
          "; the Map needs the key '" +
          key +
          "'",
        25,
      );
    const p = params.get(key);
    const code = bind(statement, at, p);
    if (code !== 0) return failure(db, code);
    used.add(key);
  }
  for (const [key, _p] of params) {
    if (!used.has(key))
      return new SqliteError(
        "the statement has no parameter named '" +
          key +
          "'; a Map's keys are the names written after ':', '$' or '@'",
        25,
      );
  }
  return null;
}

// Binds params and steps the statement to its end, or to its first row when one is wanted,
// keeping the rows wanted: -1 for all, 0 for none. It holds the connection's lock, so it gives
// its failure back rather than throwing past the unlock.
function stepped(
  db: i64,
  statement: i64,
  params: Ref<SqlParams>,
  wanted: i64,
  out: Mut<Outcome>,
): SqliteError | null {
  const failed = bound(db, statement, params);
  if (failed !== null) return failed;
  while (true) {
    const code = unsafe { fsh_rt_sqlite_step(statement) };
    if (code === 101) break;
    if (code !== 100) return failure(db, code);
    if (wanted === 0) continue;
    out.rows.push(unsafe { fromCString(fsh_rt_sqlite_row(statement)) });
    if (wanted === 1) break;
  }
  out.changes = unsafe { fsh_rt_sqlite_changes(statement) };
  out.lastInsertRowid = unsafe { fsh_rt_sqlite_last_insert_rowid(statement) };
  return null;
}

// Holds a statement's lock and job reference, unlocking and releasing on normal exit, throw, or
// panic unwind, and reporting the transaction state to any Turn waiting on it.
class StatementLock {
  statement: i64;
  mode: i64;
  turn: Turn | null;
  constructor(statement: i64, mode: i64, turn: Turn | null = null) {
    this.statement = statement;
    this.mode = mode;
    this.turn = turn;
  }
  [Symbol.dispose](this: Mut<this>) {
    const over = unsafe { fsh_rt_sqlite_unlock(this.statement, this.mode) };
    unsafe {
      fsh_rt_sqlite_statement_release(this.statement);
    }
    if (this.turn !== null) this.turn.ran(over !== 0);
  }
}

// One run, on the blocking pool: the statement is compiled from sql first, and finalized after,
// when it is given, and otherwise is one prepared before. The job holds a count of the statement,
// released here, so a caller that stops waiting can't close the connection under it, its turn on
// the connection, and a permit for a call in a transaction, so the next waits for it all the same.
function work(
  db: i64,
  statement: i64,
  sql: string | null,
  params: Ref<SqlParams>,
  wanted: i64,
  turn: Turn | null = null,
  _permit: Permit | null = null,
): Outcome throws SqliteError {
  let out: Outcome = { rows: [], changes: 0, lastInsertRowid: 0 };
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  using _guard = new StatementLock(statement, sql === null ? 0 : 1, turn);
  if (code === 0) {
    if (sql === null) code = unsafe { fsh_rt_sqlite_reset(statement) };
    else {
      const text = terminated(sql);
      code = unsafe {
        fsh_rt_sqlite_prepare(
          statement,
          ptrOf(text[0]),
          (text.length as i64) - 1,
        )
      };
    }
  }
  const failed =
    code !== 0
      ? failure(db, code)
      : stepped(db, statement, params, wanted, out);
  if (failed !== null) throw failed;
  return out;
}

function compile(
  db: i64,
  statement: i64,
  sql: string,
  _turn: Turn | null = null,
  _permit: Permit | null = null,
): void throws SqliteError {
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  using _guard = new StatementLock(statement, 0, null);
  if (code === 0) {
    const text = terminated(sql);
    code = unsafe {
      fsh_rt_sqlite_prepare(statement, ptrOf(text[0]), (text.length as i64) - 1)
    };
  }
  const failed = code !== 0 ? failure(db, code) : null;
  if (failed !== null) throw failed;
}

function connect(
  db: i64,
  path: string,
  readonly: boolean,
  timeout: i64,
  wal: boolean,
): void throws SqliteError {
  const name = terminated(path);
  const code = unsafe {
    fsh_rt_sqlite_open(
      db,
      ptrOf(name[0]),
      readonly ? 1 : 0,
      timeout,
      wal ? 1 : 0,
    )
  };
  const failed = code !== 0 ? failure(db, code) : null;
  unsafe {
    fsh_rt_sqlite_release(db);
  }
  if (failed !== null) throw failed;
}

// Runs a script of statements on a statement handle of its own, which holds the connection's lock
// and is freed after. A script that is a whole transaction is rolled back here if it fails, so no
// other statement runs inside what it left open and no caller has to be there to end it.
function script(
  db: i64,
  statement: i64,
  sql: string,
  whole: boolean = false,
  turn: Turn | null = null,
  _permit: Permit | null = null,
): void throws SqliteError {
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  using _guard = new StatementLock(statement, 1, turn);
  const idle = unsafe { fsh_rt_sqlite_idle(statement) };
  if (code === 0) {
    const text = terminated(sql);
    code = unsafe { fsh_rt_sqlite_exec(statement, ptrOf(text[0])) };
  }
  const failed = code !== 0 ? failure(db, code) : null;
  if (failed !== null && whole)
    unsafe {
      fsh_rt_sqlite_restore(statement, idle);
    }
  if (failed !== null) throw failed;
}

type Step = "begin" | "commit" | "rollback";

// Begins or ends the transaction the statement was made in, as one job.
function step(
  db: i64,
  statement: i64,
  what: Step,
  turn: Turn,
  _permit: Permit | null,
): void throws SqliteError {
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  using _guard = new StatementLock(statement, 1, turn);
  if (code === 0) {
    if (what === "begin") code = unsafe { fsh_rt_sqlite_begin(statement) };
    else if (what === "commit")
      code = unsafe { fsh_rt_sqlite_commit(statement) };
    else code = unsafe { fsh_rt_sqlite_rollback(statement) };
  }
  const failed = code !== 0 ? failure(db, code) : null;
  if (failed !== null) throw failed;
}

// Closes the connection, then lets in everyone waiting for it, to be told so.
function disconnect(db: i64, turns: Turns | null = null): void {
  unsafe {
    fsh_rt_sqlite_close(db);
  }
  if (turns !== null)
    turns.line.update((l) => {
      l.closed = true;
      advance(l);
    });
  unsafe {
    fsh_rt_sqlite_release(db);
  }
}

function finalize(statement: i64): void {
  unsafe {
    fsh_rt_sqlite_finalize(statement);
  }
  unsafe {
    fsh_rt_sqlite_statement_release(statement);
  }
}

type BackupStepResult = {
  code: i64;
  remaining: i64;
  total: i64;
  error: string;
};

class BackupHandle {
  handle: i64;
  finished: boolean = false;
  constructor(handle: i64) {
    this.handle = handle;
  }
  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_backup_release(this.handle);
    }
  }
}

function backupInit(backup: i64, destPath: string): void throws SqliteError {
  const bytes = terminated(destPath);
  const code = unsafe { fsh_rt_sqlite_backup_init(backup, ptrOf(bytes[0])) };
  const err =
    code !== 0
      ? new SqliteError(
          unsafe { fromCString(fsh_rt_sqlite_backup_error(backup)) },
          code,
        )
      : null;
  unsafe {
    fsh_rt_sqlite_backup_release(backup);
  }
  if (err !== null) throw err;
}

function backupStep(backup: i64, pages: i64): BackupStepResult {
  const code = unsafe { fsh_rt_sqlite_backup_step(backup, pages) };
  const remaining = unsafe { fsh_rt_sqlite_backup_remaining(backup) };
  const total = unsafe { fsh_rt_sqlite_backup_total(backup) };
  const error =
    code !== 0 && code !== 101 && code !== 5 && code !== 6
      ? unsafe { fromCString(fsh_rt_sqlite_backup_error(backup)) }
      : "";
  unsafe {
    fsh_rt_sqlite_backup_release(backup);
  }
  return { code, remaining, total, error };
}

function backupFinish(backup: i64): void throws SqliteError {
  const code = unsafe { fsh_rt_sqlite_backup_finish(backup) };
  const err =
    code !== 0
      ? new SqliteError(
          unsafe { fromCString(fsh_rt_sqlite_backup_error(backup)) },
          code,
        )
      : null;
  unsafe {
    fsh_rt_sqlite_backup_release(backup);
  }
  if (err !== null) throw err;
}

function backupNonce(): string {
  const bytes = randomBytes(8);
  const hex = "0123456789abcdef";
  let out = "";
  for (const b of bytes) {
    const v = b as i64;
    out += hex[(v >> 4) as usize] + hex[(v & 15) as usize];
  }
  return out;
}

function removeBackupStaging(tmpPath: Ref<string>): void {
  const paths: string[] = [
    tmpPath.clone(),
    tmpPath + "-wal",
    tmpPath + "-shm",
    tmpPath + "-journal",
  ];
  for (const p of paths) {
    try {
      unlinkSync(p);
    } catch (_e) {}
  }
}

function removeBackupSidecars(tmpPath: Ref<string>): void {
  const paths: string[] = [
    tmpPath + "-wal",
    tmpPath + "-shm",
    tmpPath + "-journal",
  ];
  for (const p of paths) {
    try {
      unlinkSync(p);
    } catch (_e) {}
  }
}

// Runs sql once, on a statement made for it that the job finalizes and frees.
async function once(
  db: i64,
  statement: i64,
  sql: string,
  params: SqlParams,
  wanted: i64,
  turn: Turn,
  permit: Permit | null = null,
): Promise<Outcome> throws SqliteError {
  let traced = __traceQuery("sqlite", sql.clone());
  try {
    const out = await spawnBlocking(() =>
      work(db, statement, sql, params, wanted, turn, permit),
    );
    __traceDone(traced, null);
    return out;
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

// Runs every statement in sql, on a statement made for it that the job frees.
async function scripted(
  db: i64,
  statement: i64,
  sql: string,
  whole: boolean,
  turn: Turn,
  permit: Permit | null = null,
): Promise<void> throws SqliteError {
  let traced = __traceQuery("sqlite", sql.clone());
  try {
    await spawnBlocking(() => script(db, statement, sql, whole, turn, permit));
    __traceDone(traced, null);
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

// SQLite reads a script up to a NUL, which would drop what follows unsaid.
function checked(sql: string): string throws SqliteError {
  if (sql.includes("\0"))
    throw new SqliteError("the SQL can't hold a NUL character", 1);
  return sql;
}

function given(parameters: Ref<QueryValue[]>): SqlValue[] {
  let params: SqlValue[] = [];
  for (const p of parameters) params.push(p.clone());
  return params;
}

function made(db: i64): i64 {
  return unsafe { fsh_rt_sqlite_statement(db) };
}

// Runs a prepared statement again, the job holding a count of it while it runs. sql is its text,
// for its span.
async function again(
  db: i64,
  statement: i64,
  sql: string,
  params: SqlParams,
  wanted: i64,
  entry: Entry,
): Promise<Outcome> throws SqliteError {
  const { turn, permit } = entry;
  unsafe {
    fsh_rt_sqlite_statement_retain(statement);
  }
  let traced = __traceQuery("sqlite", sql);
  try {
    const out = await spawnBlocking(() =>
      work(db, statement, null, params, wanted, turn, permit),
    );
    __traceDone(traced, null);
    return out;
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

function rowsAs<T>(rows: Ref<string[]>): T[] throws RowError {
  let out: T[] = [];
  for (const json of rows) out.push(rowAs<T>(json));
  return out;
}

function rowAs<T>(json: Ref<string>): T throws RowError {
  try {
    return JSON.parse<T>(json);
  } catch (e) {
    throw new RowError(rowMessage(e.message, json));
  }
}

// What one step of an iteration read: up to 64 rows, or all of a write's, and whether the statement
// is done.
type Chunk = { rows: string[]; done: boolean };

// One chunk of an iteration, on the blocking pool: the first, given sql, compiles the statement
// and binds params. The connection's lock is held only while stepping; between chunks the statement
// keeps its place, and once done, or failed, it is finalized. One that writes gives every row in
// its first chunk, which SQLite holds by then anyway: part read, it would still be open as a
// transaction began, and be undone with it. The job's count of the statement is released here, as
// work's is.
function chunk(
  db: i64,
  statement: i64,
  sql: string | null,
  params: Ref<SqlParams>,
  turn: Turn,
  _permit: Permit | null,
): Chunk throws SqliteError {
  let out: Chunk = { rows: [], done: false };
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  using guard = new StatementLock(statement, 1, turn);
  if (code === 0 && sql !== null) {
    const text = terminated(sql);
    code = unsafe {
      fsh_rt_sqlite_prepare(statement, ptrOf(text[0]), (text.length as i64) - 1)
    };
  }
  let failed =
    code !== 0
      ? failure(db, code)
      : sql !== null
        ? bound(db, statement, params)
        : null;
  const whole =
    failed === null && unsafe { fsh_rt_sqlite_writes(statement) } !== 0;
  while (failed === null && !out.done && (whole || out.rows.length < 64)) {
    const step = unsafe { fsh_rt_sqlite_step(statement) };
    if (step === 101) out.done = true;
    else if (step === 100)
      out.rows.push(unsafe { fromCString(fsh_rt_sqlite_row(statement)) });
    else failed = failure(db, step);
  }
  if (failed === null && !out.done) guard.mode = 2;
  if (failed !== null) throw failed;
  return out;
}

// An iteration's statement, released when the iteration ends or is dropped early: the last count
// finalizes it, ending its read of the database.
class Cursor {
  statement: i64;
  constructor(statement: i64) {
    this.statement = statement;
  }
  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_statement_release(this.statement);
    }
  }
}

// A JSON reading error put in terms of columns: "missing field 'x' at $" is column x missing,
// and "... at $.x" is about column x, which may be a null its field can't hold.
function rowMessage(message: string, json: string): string {
  if (message.startsWith("missing field ")) {
    const end = message.lastIndexOf(" at ");
    return (
      "the row has no column " +
      message.slice("missing field ".length as i64, end) +
      ", which the type reads"
    );
  }
  const at = message.indexOf(" at $.");
  if (at < 0) return "the row can't be read: " + message;
  const column = message.slice(at + 6);
  if (json.includes(JSON.stringify(column) + ":null"))
    return (
      "column '" +
      column +
      "' is null, which its field can't hold; type it 'T | null'"
    );
  return "column '" + column + "': " + message.slice(0, at);
}

// A connection to one database, running one statement at a time. Each call runs on the blocking
// pool, so a slow statement holds no worker. Clones share the connection, which closes when the
// last of them is dropped, or at close(). While a transaction begin gave is open, every other call
// on any of them, or on a Statement of theirs, waits for it to end, holding no thread, behind any
// begin asked for before it. One that has waited busyTimeout with a transaction open throws, and
// never runs: a task that has one open runs its statements on the transaction, as no other call of
// its own can go ahead of it. A BEGIN sent as SQL is the connection's instead: what any task runs
// until its COMMIT or ROLLBACK runs inside it, so tasks sharing a Database use begin.
export class Database {
  private handle: i64;
  private turns: Turns;
  private replica: Replicator | null;

  private constructor(
    handle: i64,
    turns: Turns,
    replica: Replicator | null = null,
  ) {
    this.handle = handle;
    this.turns = turns;
    this.replica = replica;
  }

  // The database in the file at path, made when it isn't there unless readonly, or one in memory
  // for ":memory:".
  static async open(
    path: string,
    options: OpenOptions = {},
  ): Promise<Database> throws SqliteError {
    if (path.includes("\0"))
      throw new SqliteError("a database's path can't hold a NUL character", 14);
    const timeout = options.busyTimeout ?? 5000;
    if (timeout < 0)
      throw new SqliteError(
        "busyTimeout can't be negative; give 0 to fail at once on a lock",
        21,
      );
    const readonly = options.readonly === true;
    let replicator: Replicator | null = null;
    let intervalMs: i64 = 0;
    if (options.replicate !== undefined) {
      const prepared = await prepareReplicator(
        path,
        readonly,
        options.replicate!,
      );
      replicator = prepared.replicator;
      intervalMs = prepared.intervalMs;
    }
    const wal = options.wal === true || replicator !== null;
    const handle = unsafe { fsh_rt_sqlite_database() };
    const db = new Database(handle, newTurns(timeout), replicator);
    unsafe {
      fsh_rt_sqlite_retain(handle);
    }
    await spawnBlocking(() => connect(handle, path, readonly, timeout, wal));
    if (db.replica !== null) {
      await db.exec(
        "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;",
      );
      if (intervalMs > 0)
        await startReplicatorInterval(db.replica.clone(), intervalMs);
    }
    return db;
  }

  // Restores a replicated database from object storage to targetPath, optionally at a point in
  // time specified by options.at (Unix milliseconds or ISO-8601 string).
  static async restore(
    targetPath: string,
    source: string | ReplicateOptions,
    options: RestoreOptions = {},
  ): Promise<RestoreResult> throws SqliteError {
    return await restoreFromReplica(targetPath, source, options);
  }

  // Ships the base snapshot (if needed) and any unshipped WAL frames to object storage.
  async sync(this: Ref<this>): Promise<SyncResult> throws SqliteError {
    if (this.replica === null)
      throw new SqliteError(
        "replication is not enabled on this Database; pass { replicate } to Database.open",
        21,
      );
    return await syncReplicator(this.replica);
  }

  // Ships any unshipped WAL frames first (when replication is enabled), runs
  // PRAGMA wal_checkpoint(TRUNCATE), and uploads a new compacted snapshot generation.
  async checkpoint(
    this: Ref<this>,
  ): Promise<CheckpointResult> throws SqliteError {
    if (this.replica === null) {
      let busy: i64 = 0;
      let log: i64 = 0;
      let checkpointed: i64 = 0;
      try {
        const row = await this.queryOne<{
          busy: i64;
          log: i64;
          checkpointed: i64;
        }>("PRAGMA wal_checkpoint(TRUNCATE)");
        if (row !== null) {
          busy = row.busy;
          log = row.log;
          checkpointed = row.checkpointed;
        }
      } catch (e) {
        if (e instanceof SqliteError) throw e;
        throw new SqliteError(e.message, 1);
      }
      return { busy, log, checkpointed, generation: 0 };
    }
    return await checkpointReplicator(this, this.replica);
  }

  // Copies this live database to path using SQLite's online backup API, stepping a few pages at a
  // time on the blocking pool so concurrent writers proceed between steps. The copy is staged at a
  // sibling temporary path and renamed into place only once complete; any failure removes the
  // staging file and leaves any existing file at path untouched.
  async backup(
    this: Ref<this>,
    path: string,
    options: BackupOptions = {},
  ): Promise<void> throws SqliteError | Error {
    if (path.length === 0 || path.includes("\0"))
      throw new SqliteError(
        "a backup path can't be empty or hold a NUL character",
        14,
      );
    const pagesPerStep = options.pagesPerStep ?? 100;
    if (pagesPerStep <= 0)
      throw new SqliteError("pagesPerStep must be a positive integer", 21);
    const pauseMs = options.pauseMs ?? 5;
    if (pauseMs < 0) throw new SqliteError("pauseMs can't be negative", 21);
    const tmpPath = path + ".tmp-" + String(process.pid) + "-" + backupNonce();
    using bk = new BackupHandle(
      unsafe { fsh_rt_sqlite_backup_new(this.handle) },
    );
    const handle = bk.handle;
    const busyTimeout = this.turns.timeout;
    const onProgress = options.progress;
    try {
      unsafe {
        fsh_rt_sqlite_backup_retain(handle);
      }
      await spawnBlocking(() => backupInit(handle, tmpPath.clone()));
      let busySince: f64 = -1;
      while (true) {
        unsafe {
          fsh_rt_sqlite_backup_retain(handle);
        }
        const res = await spawnBlocking(() => backupStep(handle, pagesPerStep));
        if (res.code === 0) {
          busySince = -1;
          if (onProgress !== undefined) {
            onProgress({ remaining: res.remaining, total: res.total });
          }
          if (pauseMs > 0) await sleep(pauseMs);
          continue;
        }
        if (res.code === 101) {
          if (onProgress !== undefined) {
            onProgress({ remaining: res.remaining, total: res.total });
          }
          break;
        }
        if (res.code === 5 || res.code === 6) {
          if (busySince < 0) busySince = performance.now();
          if (performance.now() - busySince >= (busyTimeout as f64))
            throw new SqliteError(
              res.code === 5
                ? "database is locked"
                : "database table is locked",
              res.code,
            );
          await sleep(Math.max(pauseMs, 5));
          continue;
        }
        throw new SqliteError(
          res.error.length > 0 ? res.error : "SQLite backup failed",
          res.code,
        );
      }
      unsafe {
        fsh_rt_sqlite_backup_retain(handle);
      }
      bk.finished = true;
      await spawnBlocking(() => backupFinish(handle));
      removeBackupSidecars(tmpPath);
      try {
        renameSync(tmpPath, path);
      } catch (e) {
        throw new SqliteError(
          "failed to move backup into place: " + e.message,
          10,
        );
      }
    } catch (e) {
      if (!bk.finished) {
        bk.finished = true;
        try {
          unsafe {
            fsh_rt_sqlite_backup_retain(handle);
          }
          await spawnBlocking(() => backupFinish(handle));
        } catch (_finishErr) {}
      }
      removeBackupStaging(tmpPath);
      throw e;
    }
  }

  // Runs every statement in sql in order, stopping at the first that fails; those before it stay
  // done, and rows any of them give are dropped.
  async exec(this: Ref<this>, sql: string): Promise<void> throws SqliteError {
    const text = checked(sql);
    const turn = await entered(this.turns.clone(), false);
    const permit = await this.turns.slots.acquire();
    await scripted(this.handle, made(this.handle), text, false, turn, permit);
  }

  // Runs a script that is one transaction, from its BEGIN to its COMMIT, and undoes it if any of
  // it fails. A BEGIN refused because another transaction is open leaves that one as it is.
  async __whole(
    this: Ref<this>,
    sql: string,
  ): Promise<void> throws SqliteError {
    const text = checked(sql);
    const turn = await entered(this.turns.clone(), false);
    const permit = await this.turns.slots.acquire();
    await scripted(this.handle, made(this.handle), text, true, turn, permit);
  }

  // The rows sql gives, each read by column name into a T.
  async query<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T[]> throws SqliteError | RowError {
    const out = await this.once(sql, params, -1);
    return rowsAs<T>(out.rows);
  }

  // The rows a query std:query compiled gives, typed by what it selected.
  async executeQuery<T>(
    this: Ref<this>,
    q: Ref<CompiledQuery<T>>,
  ): Promise<T[]> throws SqliteError | RowError {
    return await this.query<T>(q.sql, given(q.parameters));
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T | null> throws SqliteError | RowError {
    const out = await this.once(sql, params, 1);
    let rows = rowsAs<T>(out.rows);
    return rows.pop();
  }

  // Runs sql for what it changes; rows it gives are dropped.
  async run(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<RunResult> throws SqliteError {
    const out = await this.once(sql, params, 0);
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  // Applies each migration the table fish_migrations doesn't record, made when it is missing, in
  // version order, each in a BEGIN IMMEDIATE transaction of its own that records it, and gives
  // the names applied. A migration that fails is rolled back, with its record, and thrown, its
  // message naming it; one another connection applied first is passed over.
  async migrate(
    this: Ref<this>,
    migrations: Ref<Migration[]>,
  ): Promise<string[]> throws SqliteError | RowError | MigrationError {
    const order = __migrationOrder(migrations);
    await this.exec(
      "CREATE TABLE IF NOT EXISTS fish_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)",
    );
    const recorded = await this.query<{ version: i64 }>(
      "SELECT version FROM fish_migrations",
    );
    let applied: string[] = [];
    for (const m of order) {
      if (recorded.some((r) => r.version === m.version)) continue;
      try {
        await this.__whole(__migrationScript("BEGIN IMMEDIATE", m));
        applied.push(m.name.clone());
      } catch (e) {
        const raced = await this.query<{ version: i64 }>(
          "SELECT version FROM fish_migrations WHERE version = ?",
          [m.version],
        );
        if (raced.length > 0) continue;
        throw new SqliteError(
          "the migration '" + m.name + "' failed: " + e.message,
          e.code,
        );
      }
    }
    return applied;
  }

  // std:db's Database, whose query, queryOne, execute and exec call these, the error as a value.
  dialect(): Dialect {
    return "sqlite";
  }

  async rowsJson(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<string[] | DatabaseError | IoError> {
    try {
      const out = await this.once(sql, params, -1);
      return out.rows;
    } catch (e) {
      return new DatabaseError(e.message, String(e.code));
    }
  }

  async changes(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<i64 | DatabaseError | IoError> {
    try {
      const out = await this.once(sql, params, 0);
      return out.changes;
    } catch (e) {
      return new DatabaseError(e.message, String(e.code));
    }
  }

  async script(
    this: Ref<this>,
    sql: string,
  ): Promise<DatabaseError | IoError | null> {
    try {
      await this.exec(sql);
      return null;
    } catch (e) {
      return new DatabaseError(e.message, String(e.code));
    }
  }

  private async once(
    this: Ref<this>,
    sql: string,
    params: SqlParams,
    wanted: i64,
  ): Promise<Outcome> throws SqliteError {
    const turn = await entered(this.turns.clone(), false);
    const permit = await this.turns.slots.acquire();
    return await once(
      this.handle,
      made(this.handle),
      sql,
      params,
      wanted,
      turn,
      permit,
    );
  }

  // A transaction on this connection, begun once the statements and transactions asked for before
  // it are done, as a deferred one, so its first write takes the database's write lock. A caller
  // that stops waiting drops the Transaction made here first, so a BEGIN that runs after it, or ran
  // before, is undone.
  async begin(this: Ref<this>): Promise<Transaction> throws SqliteError {
    const turn = await entered(this.turns.clone(), true);
    const db = this.handle;
    const id = unsafe { fsh_rt_sqlite_transaction() };
    const tx = new Transaction(
      this.clone(),
      new Connection(db, id, turn.clone()),
    );
    const statement = unsafe { fsh_rt_sqlite_statement_in(db, id) };
    await spawnBlocking(() => step(db, statement, "begin", turn, null));
    return tx;
  }

  // sql compiled once, to run many times with new parameters.
  async prepare(
    this: Ref<this>,
    sql: string,
  ): Promise<Statement> throws SqliteError {
    const turn = await entered(this.turns.clone(), false);
    const permit = await this.turns.slots.acquire();
    const db = this.handle;
    const statement = unsafe { fsh_rt_sqlite_statement(db) };
    const made = new Statement(
      new Prepared(db, statement, this.turns.clone()),
      sql.clone(),
    );
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    await spawnBlocking(() => compile(db, statement, sql, turn, permit));
    return made;
  }

  // Closes the connection for every clone, rolling back a transaction open on it; a call on any of
  // them after this throws, as does one waiting for that transaction. When replication is enabled,
  // any unshipped WAL frames are flushed before disconnecting.
  async close(this: Ref<this>): Promise<void> {
    if (this.replica !== null) {
      await closeReplicator(this.replica);
    }
    const db = this.handle;
    const turns = this.turns.clone();
    unsafe {
      fsh_rt_sqlite_retain(db);
    }
    await spawnBlocking(() => disconnect(db, turns));
  }

  clone(): Database {
    unsafe {
      fsh_rt_sqlite_retain(this.handle);
    }
    return new Database(
      this.handle,
      this.turns.clone(),
      this.replica !== null ? this.replica.clone() : null,
    );
  }

  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_release(this.handle);
    }
  }
}

// A connection's handle and a transaction's, which only begin can give a Transaction: a number
// passed for a handle would be read as an address.
class Connection {
  db: i64;
  transaction: i64;
  turn: Turn;
  // A hidden field, so an object literal can't stand in for one.
  readonly #made: boolean = true;
  constructor(db: i64, transaction: i64, turn: Turn) {
    this.db = db;
    this.transaction = transaction;
    this.turn = turn;
  }
}

// A savepoint's name, which goes into the SQL as it is, so only an identifier's letters are taken.
function savepointName(name: string): string throws TypeError {
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name))
    throw new TypeError(
      "a savepoint's name is letters, digits and underscores, not starting with a digit, so '" +
        name +
        "' can't be one",
    );
  return name;
}

// Statements inside a transaction Database.begin began, until commit or rollback, after which a
// call throws. It has the Database's one connection to itself: a statement made through the Database
// or a clone waits for it to end. So awaiting one here, or a task or helper that makes one, before it
// ends gets nowhere: that statement throws once it has waited busyTimeout. Run it on the
// transaction, passed to the helper in place of the Database. 'await using' one rolls it back at the
// end of its scope unless it was committed, and one dropped unfinished is rolled back as it drops.
// Its calls run one at a time, in the order they were made. One whose caller stops waiting once it
// has started still runs to its end, and the next waits for it, unless the transaction ends before
// the connection is free for it; one given up while calls before it are running never runs.
export class Transaction {
  private db: Database;
  private handle: i64;
  private id: i64;
  private turn: Turn;
  private calls: Calls;
  private open: boolean = true;

  constructor(db: Database, from: Connection) {
    this.db = db;
    this.handle = from.db;
    this.id = from.transaction;
    this.turn = from.turn.clone();
    this.calls = shared({ slots: new Semaphore(1) });
  }

  // The rows sql gives, each read by column name into a T.
  async query<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T[]> throws SqliteError | RowError {
    const out = await this.once(sql, params, -1);
    return rowsAs<T>(out.rows);
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T | null> throws SqliteError | RowError {
    const out = await this.once(sql, params, 1);
    let rows = rowsAs<T>(out.rows);
    return rows.pop();
  }

  // The rows a query std:query compiled gives, typed by what it selected.
  async executeQuery<T>(
    this: Ref<this>,
    q: Ref<CompiledQuery<T>>,
  ): Promise<T[]> throws SqliteError | RowError {
    return await this.query<T>(q.sql, given(q.parameters));
  }

  // Runs sql for what it changes; rows it gives are dropped.
  async run(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<RunResult> throws SqliteError {
    const out = await this.once(sql, params, 0);
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  // sql compiled once, to run in the transaction many times with new parameters, or to iterate. A
  // call on it once the transaction has ended throws.
  async prepare(
    this: Ref<this>,
    sql: string,
  ): Promise<Statement> throws SqliteError {
    this.ongoing();
    const inside = this.turn.place(this.calls.clone());
    const { turn, permit } = await inside.enter();
    const db = this.handle;
    const statement = this.made();
    const made = new Statement(
      new Prepared(db, statement, inside),
      sql.clone(),
    );
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    await spawnBlocking(() => compile(db, statement, sql, turn, permit));
    return made;
  }

  // Runs every statement in sql in order, stopping at the first that fails.
  async exec(this: Ref<this>, sql: string): Promise<void> throws SqliteError {
    this.ongoing();
    const text = checked(sql);
    const permit = await this.calls.slots.acquire();
    await scripted(
      this.handle,
      this.made(),
      text,
      false,
      this.turn.clone(),
      permit,
    );
  }

  // Marks a point rollbackTo can undo the transaction back to, keeping what came before it.
  async savepoint(
    this: Ref<this>,
    name: string,
  ): Promise<void> throws SqliteError | TypeError {
    await this.exec("SAVEPOINT " + savepointName(name));
  }

  // Undoes what ran since the savepoint, which stays.
  async rollbackTo(
    this: Ref<this>,
    name: string,
  ): Promise<void> throws SqliteError | TypeError {
    await this.exec("ROLLBACK TO SAVEPOINT " + savepointName(name));
  }

  // Forgets a savepoint and those after it, keeping what ran since.
  async release(
    this: Ref<this>,
    name: string,
  ): Promise<void> throws SqliteError | TypeError {
    await this.exec("RELEASE SAVEPOINT " + savepointName(name));
  }

  // Makes what the transaction did last. A COMMIT that fails, as one waiting too long for a lock
  // does, leaves the transaction open, to commit again or roll back.
  async commit(this: Mut<this>): Promise<void> throws SqliteError {
    this.ongoing();
    const permit = await this.calls.slots.acquire();
    const db = this.handle;
    const statement = this.made();
    const turn = this.turn.clone();
    await spawnBlocking(() => step(db, statement, "commit", turn, permit));
    this.open = false;
  }

  // Undoes everything the transaction did. It is undone before the connection runs anything else,
  // even when the caller stops waiting for it.
  async rollback(this: Mut<this>): Promise<void> throws SqliteError {
    this.ongoing();
    this.open = false;
    const db = this.handle;
    const statement = this.made();
    unsafe {
      fsh_rt_sqlite_forsake(this.id);
    }
    const turn = this.turn.clone();
    await spawnBlocking(() => step(db, statement, "rollback", turn, null));
  }

  // What 'await using' a transaction awaits at the end of its scope: a rollback, unless it ended.
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    if (!this.open) return;
    try {
      await this.rollback();
    } catch (_e) {}
  }

  // Never waits for the connection: a statement it is running rolls the transaction back as it ends.
  [Symbol.dispose](this: Mut<this>): void {
    if (this.open) {
      this.open = false;
      unsafe {
        fsh_rt_sqlite_abandon(this.handle, this.id);
      }
    }
    unsafe {
      fsh_rt_sqlite_transaction_release(this.id);
    }
  }

  private async once(
    this: Ref<this>,
    sql: string,
    params: SqlParams,
    wanted: i64,
  ): Promise<Outcome> throws SqliteError {
    this.ongoing();
    const permit = await this.calls.slots.acquire();
    return await once(
      this.handle,
      this.made(),
      sql,
      params,
      wanted,
      this.turn.clone(),
      permit,
    );
  }

  private made(this: Ref<this>): i64 {
    return unsafe { fsh_rt_sqlite_statement_in(this.handle, this.id) };
  }

  private ongoing(this: Ref<this>): void throws SqliteError {
    if (!this.open) throw ended();
  }
}

// A statement compiled by prepare, run with all, get or run as often as wanted.
export class Statement {
  private db: i64;
  private handle: i64;
  private sql: string;
  private turns: Turns | Inside;

  constructor(from: Prepared, sql: string) {
    this.turns = from.turns.clone();
    this.db = from.db;
    this.handle = from.statement;
    this.sql = sql;
  }

  // Every row the statement gives with params, each read by column name into a T.
  async all<T>(
    this: Ref<this>,
    params: SqlParams = [],
  ): Promise<T[]> throws SqliteError | RowError {
    const out = await this.again(params, -1);
    return rowsAs<T>(out.rows);
  }

  // The first row the statement gives with params as a T, or null when it gives none.
  async get<T>(
    this: Ref<this>,
    params: SqlParams = [],
  ): Promise<T | null> throws SqliteError | RowError {
    const out = await this.again(params, 1);
    let rows = rowsAs<T>(out.rows);
    return rows.pop();
  }

  // Runs the statement with params for what it changes; rows it gives are dropped.
  async run(
    this: Ref<this>,
    params: SqlParams = [],
  ): Promise<RunResult> throws SqliteError {
    const out = await this.again(params, 0);
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  private async again(
    this: Ref<this>,
    params: SqlParams,
    wanted: i64,
  ): Promise<Outcome> throws SqliteError {
    const entry = await this.enter();
    return await again(
      this.db,
      this.handle,
      this.sql.clone(),
      params,
      wanted,
      entry,
    );
  }

  private async enter(this: Ref<this>): Promise<Entry> throws SqliteError {
    const turns = this.turns.clone();
    if (turns instanceof Inside) return await turns.enter();
    const turn = await entered(turns.clone(), false);
    const permit = await turns.slots.acquire();
    return { turn, permit };
  }

  // The rows the statement gives with params, each read into a T as it is stepped, 64 at a time on
  // the blocking pool, so a large result is never held whole. The iteration runs a statement of its
  // own compiled from the same SQL, so running this one meanwhile can't move its place; leaving it
  // early, as a break out of 'for await' does, finalizes it. One that writes, as an INSERT with
  // RETURNING does, has all its rows read at the first.
  async *iterate<T>(
    this: Ref<this>,
    params: SqlParams = [],
  ): AsyncGenerator<T> throws SqliteError | RowError {
    const db = this.db;
    let cursor = new Cursor(
      unsafe { fsh_rt_sqlite_statement_beside(this.handle) },
    );
    const statement = cursor.statement;
    const sql = this.sql.clone();
    const { turn, permit } = await this.enter();
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    let out = await spawnBlocking(() =>
      chunk(db, statement, sql, params, turn, permit),
    );
    while (true) {
      let rows = out.rows;
      rows.reverse();
      while (true) {
        const json = rows.pop();
        if (json === null) break;
        yield rowAs<T>(json);
      }
      if (out.done) break;
      const { turn, permit } = await this.enter();
      unsafe {
        fsh_rt_sqlite_statement_retain(statement);
      }
      out = await spawnBlocking(() =>
        chunk(db, statement, null, [], turn, permit),
      );
    }
  }

  // Frees the compiled statement; a call on it after this throws.
  async close(this: Ref<this>): Promise<void> {
    const statement = this.handle;
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    await spawnBlocking(() => finalize(statement));
  }

  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_statement_release(this.handle);
    }
  }
}

const SQLITE_CREATE_TABLE =
  "CREATE TABLE IF NOT EXISTS fish_jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, queue TEXT NOT NULL, payload TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'ready', attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL, run_at INTEGER NOT NULL, claim TEXT, last_error TEXT, priority INTEGER NOT NULL DEFAULT 0, unique_key TEXT, cron TEXT, tz TEXT, repeat_key TEXT)";

const SQLITE_INDEXES =
  "CREATE INDEX IF NOT EXISTS fish_jobs_due ON fish_jobs (queue, run_at) WHERE state = 'ready';\nCREATE INDEX IF NOT EXISTS fish_jobs_priority_due ON fish_jobs (queue, priority DESC, run_at, id) WHERE state = 'ready';\nCREATE INDEX IF NOT EXISTS fish_jobs_claim ON fish_jobs (claim);\nCREATE UNIQUE INDEX IF NOT EXISTS fish_jobs_unique_active ON fish_jobs (queue, unique_key) WHERE state = 'ready' AND unique_key IS NOT NULL";

const ENQUEUE =
  "INSERT INTO fish_jobs (queue, payload, max_attempts, run_at, priority, unique_key, cron, tz, repeat_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (queue, unique_key) WHERE state = 'ready' AND unique_key IS NOT NULL DO NOTHING";

const SQLITE_FIND_UNIQUE =
  "SELECT id FROM fish_jobs WHERE queue = ? AND unique_key = ? AND state = 'ready' LIMIT 1";

type SqlitePreparedJob = {
  params: SqlValue[];
  uniqueKey: string | null;
};

type SqliteClaimedRow = {
  id: i64;
  queue: string;
  payload: string;
  attempts: i64;
  maxAttempts: i64;
  priority: i64;
  uniqueKey: string | null;
  cron: string | null;
  tz: string | null;
  repeatKey: string | null;
};

async function upgradeSqliteJobsSchema(
  db: Ref<Database>,
): Promise<void> throws SqliteError {
  await db.exec(SQLITE_CREATE_TABLE);
  let existing = new Set<string>();
  try {
    const cols = await db.query<{ name: string }>(
      "PRAGMA table_info(fish_jobs)",
    );
    for (const c of cols) existing.add(c.name.clone());
  } catch (e) {
    if (e instanceof SqliteError) throw e;
    throw new SqliteError(e.message, 1);
  }
  const migrations: [string, string][] = [
    ["claim", "ALTER TABLE fish_jobs ADD COLUMN claim TEXT"],
    [
      "priority",
      "ALTER TABLE fish_jobs ADD COLUMN priority INTEGER NOT NULL DEFAULT 0",
    ],
    ["unique_key", "ALTER TABLE fish_jobs ADD COLUMN unique_key TEXT"],
    ["cron", "ALTER TABLE fish_jobs ADD COLUMN cron TEXT"],
    ["tz", "ALTER TABLE fish_jobs ADD COLUMN tz TEXT"],
    ["repeat_key", "ALTER TABLE fish_jobs ADD COLUMN repeat_key TEXT"],
  ];
  for (const m of migrations) {
    if (!existing.has(m[0])) {
      try {
        await db.exec(m[1].clone());
      } catch (e) {
        if (!e.message.includes("duplicate column name")) throw e;
      }
    }
  }
  await db.exec(SQLITE_INDEXES);
}

function prepareSqliteJob(
  queue: Ref<string>,
  payload: Ref<string>,
  options: Ref<EnqueueOptions>,
): SqlitePreparedJob throws TypeError {
  const o: JobSettings = __jobSettings(options);
  const baseMs = Date.now() + o.delay;
  let runAt = baseMs;
  let uniqueKey = o.uniqueKey;
  let repeatKey = o.repeatKey;
  if (o.cron !== null) {
    const tzStr = o.tz ?? "utc";
    runAt = __nextCronSlot(o.cron, baseMs, tzStr.clone());
    const rk = __resolvedRepeatKey(
      o.cron,
      tzStr,
      payload,
      repeatKey,
      uniqueKey,
    );
    uniqueKey = __repeatSlotKey(rk, runAt);
    repeatKey = rk;
  }
  const params: SqlValue[] = [
    queue.clone(),
    payload.clone(),
    o.maxAttempts,
    runAt,
    o.priority,
    uniqueKey === null ? null : uniqueKey.clone(),
    o.cron === null ? null : o.cron.clone(),
    o.tz === null ? null : o.tz.clone(),
    repeatKey === null ? null : repeatKey.clone(),
  ];
  return { params, uniqueKey };
}

function quoted(text: Ref<string>): string {
  return "'" + text.replaceAll("'", "''") + "'";
}

// The claim as one script: SQLite has no SKIP LOCKED, so the job is chosen and marked inside one
// BEGIN IMMEDIATE transaction, which holds the write lock from its start, and run as one exec, so
// no other task on the connection runs a statement inside it.
function claimScript(
  queue: Ref<string>,
  now: i64,
  lease: i64,
  claim: Ref<string>,
): string {
  const q = quoted(queue);
  return (
    "BEGIN IMMEDIATE;\nUPDATE fish_jobs SET state = 'dead', last_error = '" +
    __LEASE_LAPSED +
    "' WHERE queue = " +
    q +
    " AND state = 'ready' AND attempts >= max_attempts AND run_at <= " +
    String(now) +
    ";\nUPDATE fish_jobs SET attempts = attempts + 1, run_at = " +
    String(now + lease) +
    ", claim = " +
    quoted(claim) +
    " WHERE id = (SELECT id FROM fish_jobs WHERE queue = " +
    q +
    " AND state = 'ready' AND attempts < max_attempts AND run_at <= " +
    String(now) +
    " ORDER BY priority DESC, run_at, id LIMIT 1);\nCOMMIT"
  );
}

// Options for SqliteQueue.enqueue: the shared delay, maxAttempts, priority, uniqueKey, and
// repeating cron fields, plus an optional open Transaction to insert the job inside.
export type SqliteEnqueueOptions =
  | EnqueueOptions
  | {
      delay?: i64;
      maxAttempts?: i64;
      priority?: i64;
      uniqueKey?: string;
      cron?: string;
      tz?: string;
      repeatKey?: string;
      tx: Ref<Transaction>;
    };

// A queue of jobs in the SQLite table fish_jobs. Connections in many processes may claim from it
// at once, taking turns at SQLite's write lock; each due job goes to one of them.
export class SqliteQueue {
  private db: Database;
  private options: QueueSettings;

  private constructor(db: Database, options: QueueSettings) {
    this.db = db;
    this.options = options;
  }

  // The queue in db, making fish_jobs when it is missing and upgrading older schemas in place.
  static async open(
    db: Database,
    options: QueueOptions = {},
  ): Promise<SqliteQueue> throws SqliteError | TypeError {
    const s = __queueSettings(options);
    await upgradeSqliteJobsSchema(db);
    return new SqliteQueue(db, s);
  }

  // Another handle on the same database and queue settings.
  clone(this: Ref<this>): SqliteQueue {
    return new SqliteQueue(this.db.clone(), this.options.clone());
  }

  // Adds a job to queue and gives its id. When options includes an open tx, inserts the job on
  // that transaction so it commits or rolls back with whatever else tx wrote. When uniqueKey
  // matches an active (waiting or running) job in the same queue, skips inserting a duplicate and
  // returns that active job's id.
  async enqueue(
    this: Ref<this>,
    queue: string,
    payload: string,
    options: SqliteEnqueueOptions = {},
  ): Promise<i64> throws SqliteError | TypeError {
    if ("tx" in options) {
      const base: EnqueueOptions = {
        delay: options.delay,
        maxAttempts: options.maxAttempts,
        priority: options.priority,
        uniqueKey: options.uniqueKey,
        cron: options.cron,
        tz: options.tz,
        repeatKey: options.repeatKey,
      };
      return await this.enqueueIn(options.tx, queue, payload, base);
    }
    const prepared = prepareSqliteJob(queue, payload, options);
    for (let attempt: i64 = 0; attempt < 3; attempt++) {
      const out = await this.db.run(ENQUEUE, prepared.params.clone());
      if (out.changes > 0) return out.lastInsertRowid;
      if (prepared.uniqueKey === null) return out.lastInsertRowid;
      try {
        const existing = await this.db.queryOne<{ id: i64 }>(
          SQLITE_FIND_UNIQUE,
          [queue.clone(), prepared.uniqueKey.clone()],
        );
        if (existing !== null) return existing.id;
      } catch (e) {
        if (e instanceof SqliteError) throw e;
        throw new SqliteError(e.message, 1);
      }
    }
    throw new SqliteError("failed to enqueue unique job after retries", 19);
  }

  // Adds a job to queue as part of tx, a transaction of the queue's database, and gives its id: the
  // job is there to claim once tx commits, with whatever else tx wrote, and never if it doesn't.
  async enqueueIn(
    this: Ref<this>,
    tx: Ref<Transaction>,
    queue: string,
    payload: string,
    options: EnqueueOptions = {},
  ): Promise<i64> throws SqliteError | TypeError {
    const prepared = prepareSqliteJob(queue, payload, options);
    for (let attempt: i64 = 0; attempt < 3; attempt++) {
      const out = await tx.run(ENQUEUE, prepared.params.clone());
      if (out.changes > 0) return out.lastInsertRowid;
      if (prepared.uniqueKey === null) return out.lastInsertRowid;
      try {
        const existing = await tx.queryOne<{ id: i64 }>(SQLITE_FIND_UNIQUE, [
          queue.clone(),
          prepared.uniqueKey.clone(),
        ]);
        if (existing !== null) return existing.id;
      } catch (e) {
        if (e instanceof SqliteError) throw e;
        throw new SqliteError(e.message, 1);
      }
    }
    throw new SqliteError("failed to enqueue unique job after retries", 19);
  }

  // Schedules a repeating job on a five-field cron expression. Guarantees at-most-once enqueue
  // per scheduled slot across concurrent callers or replicas.
  async repeat(
    this: Ref<this>,
    queue: string,
    payload: string,
    cron: string,
    options: RepeatOptions = {},
  ): Promise<i64> throws SqliteError | TypeError {
    const opts: EnqueueOptions = {
      maxAttempts: options.maxAttempts,
      priority: options.priority,
      tz: options.tz,
      repeatKey: options.repeatKey,
      uniqueKey: options.uniqueKey,
      cron,
    };
    return await this.enqueue(queue, payload, opts);
  }

  // Removes pending (unclaimed) scheduled slots for a repeating job identified by repeatKey.
  async unrepeat(
    this: Ref<this>,
    queue: string,
    repeatKey: string,
  ): Promise<i64> throws SqliteError {
    const out = await this.db.run(
      "DELETE FROM fish_jobs WHERE queue = ? AND repeat_key = ? AND state = 'ready' AND claim IS NULL",
      [queue, repeatKey],
    );
    return out.changes;
  }

  // The highest-priority, oldest due job of queue, claimed for the queue's lease, or null when
  // none is due. For a repeating job on its first attempt, automatically schedules the next future
  // cron slot with at-most-once deduplication.
  async claim(
    this: Ref<this>,
    queue: string,
  ): Promise<Job | null> throws SqliteError | RowError {
    const now = Date.now();
    const claim = __claimToken();
    await this.db.__whole(claimScript(queue, now, this.options.lease, claim));
    const row = await this.db.queryOne<SqliteClaimedRow>(
      "SELECT id, queue, payload, attempts, max_attempts AS maxAttempts, priority, unique_key AS uniqueKey, cron, tz, repeat_key AS repeatKey FROM fish_jobs WHERE claim = ?",
      [claim],
    );
    if (row === null) return null;
    if (row.attempts === 1 && row.cron !== null && row.repeatKey !== null) {
      try {
        const tzOpt = row.tz === null ? undefined : row.tz.clone();
        let nextSlot = __nextCronSlot(row.cron, now, tzOpt);
        let nextUniqueKey = __repeatSlotKey(row.repeatKey, nextSlot);
        if (row.uniqueKey !== null && nextUniqueKey === row.uniqueKey) {
          const tzOpt2 = row.tz === null ? undefined : row.tz.clone();
          nextSlot = __nextCronSlot(row.cron, nextSlot, tzOpt2);
          nextUniqueKey = __repeatSlotKey(row.repeatKey, nextSlot);
        }
        await this.db.run(ENQUEUE, [
          row.queue.clone(),
          row.payload.clone(),
          row.maxAttempts,
          nextSlot,
          row.priority,
          nextUniqueKey,
          row.cron.clone(),
          row.tz === null ? null : row.tz.clone(),
          row.repeatKey.clone(),
        ]);
      } catch (_e) {
        // Ignore invalid stored cron or transient conflict so claim still returns the claimed job.
      }
    }
    return {
      id: row.id,
      queue: row.queue,
      payload: row.payload,
      attempts: row.attempts,
      maxAttempts: row.maxAttempts,
    };
  }

  // Ends a job that ran. False when its lease ran out and another worker claimed it again.
  async complete(
    this: Ref<this>,
    job: Ref<Job>,
  ): Promise<boolean> throws SqliteError {
    const out = await this.db.run(
      "DELETE FROM fish_jobs WHERE id = ? AND attempts = ? AND state = 'ready'",
      [job.id, job.attempts],
    );
    return out.changes > 0;
  }

  // Retries a job that failed after the backoff, or once it has used its attempts moves it to the
  // dead letters, keeping error. False when its lease ran out and another worker claimed it again.
  async fail(
    this: Ref<this>,
    job: Ref<Job>,
    error: string,
  ): Promise<boolean> throws SqliteError {
    if (job.attempts >= job.maxAttempts) {
      const out = await this.db.run(
        "UPDATE fish_jobs SET state = 'dead', claim = NULL, last_error = ? WHERE id = ? AND attempts = ? AND state = 'ready'",
        [error, job.id, job.attempts],
      );
      return out.changes > 0;
    }
    const due = Date.now() + __retryDelay(this.options.backoff, job.attempts);
    const out = await this.db.run(
      "UPDATE fish_jobs SET run_at = ?, claim = NULL, last_error = ? WHERE id = ? AND attempts = ? AND state = 'ready'",
      [due, error, job.id, job.attempts],
    );
    return out.changes > 0;
  }

  // queue's dead letters, oldest first.
  async dead(
    this: Ref<this>,
    queue: string,
  ): Promise<DeadJob[]> throws SqliteError | RowError {
    return await this.db.query<DeadJob>(
      "SELECT id, queue, payload, attempts, coalesce(last_error, '') AS error FROM fish_jobs WHERE queue = ? AND state = 'dead' ORDER BY id",
      [queue],
    );
  }

  // Puts a dead letter (including a lapsed last-attempt lease) back in its queue, due now with
  // its attempts reset. When queue is given, refuses to retry a job in another queue.
  async retry(
    this: Ref<this>,
    id: i64,
    queue?: string,
  ): Promise<boolean> throws SqliteError {
    const now = Date.now();
    if (queue !== undefined && queue.length > 0) {
      const out = await this.db.run(
        "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = ?, claim = NULL, last_error = NULL WHERE id = ? AND queue = ? AND (state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?))",
        [now, id, queue, now],
      );
      return out.changes > 0;
    }
    const out = await this.db.run(
      "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = ?, claim = NULL, last_error = NULL WHERE id = ? AND (state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?))",
      [now, id, now],
    );
    return out.changes > 0;
  }

  // Lists waiting, running, and dead jobs (optionally filtered to one queue), oldest first,
  // bounded by limit (default 200, max 1000).
  async listJobs(
    this: Ref<this>,
    queue?: string,
    limit?: i64,
  ): Promise<JobSummary[] | Error> {
    try {
      const now = Date.now();
      const cap = __clampListLimit(limit);
      const baseSql =
        "SELECT id, queue, payload, CASE WHEN state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?) THEN 'dead' WHEN state = 'ready' AND claim IS NOT NULL AND run_at > ? THEN 'running' ELSE 'waiting' END AS state, attempts, max_attempts AS maxAttempts, run_at AS runAt, coalesce(last_error, '') AS lastError FROM fish_jobs";
      let rows: __RawJobRow[] = [];
      if (queue !== undefined && queue.length > 0) {
        rows = await this.db.query<__RawJobRow>(
          baseSql + " WHERE queue = ? ORDER BY id LIMIT ?",
          [now, now, queue, cap],
        );
      } else {
        rows = await this.db.query<__RawJobRow>(
          baseSql + " ORDER BY id LIMIT ?",
          [now, now, cap],
        );
      }
      let out: JobSummary[] = [];
      for (const r of rows) {
        out.push({
          id: r.id,
          queue: r.queue.clone(),
          payload: r.payload.clone(),
          state: __jobState(r.state),
          attempts: r.attempts,
          maxAttempts: r.maxAttempts,
          runAt: r.runAt,
          lastError: r.lastError.clone(),
        });
      }
      return out;
    } catch (e) {
      return new Error(e.message);
    }
  }

  // Retries a dead job by id through this queue's own retry method, optionally scoped to queue.
  async retryJob(
    this: Ref<this>,
    id: i64,
    queue?: string,
  ): Promise<boolean | Error> {
    try {
      return await this.retry(id, queue);
    } catch (e) {
      return new Error(e.message);
    }
  }
}

// What bun:sqlite's synchronous Database and Statement run on, called on the caller's thread.
export {
  connect as __connect,
  work as __work,
  compile as __compile,
  script as __script,
  disconnect as __disconnect,
  finalize as __finalize,
  rowsAs as __rowsAs,
};
