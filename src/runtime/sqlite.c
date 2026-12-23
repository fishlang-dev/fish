
#include <limits.h>
#include <pthread.h>
#include <sqlite3.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// A transaction Database.begin began or is about to, counted: its Transaction, each statement run
// in it and the connection it is open on hold a count. gone is set once nobody will end it, by a
// thread that may not hold the connection's lock. undone says a rollback ended it. handed is set
// once begin's caller has the Transaction: until then another task's statement can't know of it,
// so it steps aside for one, begun saying whether SQLite has it open.
typedef struct {
  int64_t refs;
  int32_t gone, undone, handed, begun;
} fsh_sqlite_tx;

// A connection, counted: each Database sharing it, each statement made from it and each job
// running on it holds a count, and the last release closes it. db is NULL once close() has run.
// lock is held for a whole statement's run, so tasks sharing a connection take turns at it.
// error is the runtime's own message for the last failure, or NULL when SQLite holds it. before
// is the connection's total changes as a run began. open is the transaction Database.begin has
// open on it, and abandoned is set when that one may be gone, for whoever has the lock to see.
typedef struct {
  sqlite3 *db;
  pthread_mutex_t lock;
  int64_t refs;
  const char *error;
  int before;
  fsh_sqlite_tx *open;
  int32_t abandoned;
} fsh_sqlite_db;

// A statement, counted like its connection, which it holds a count of, the transaction it may run
// in alone, or NULL, and the JSON of a row.
typedef struct {
  fsh_sqlite_db *db;
  fsh_sqlite_tx *tx;
  sqlite3_stmt *stmt;
  int64_t refs;
  char *row;
  size_t length, cap;
} fsh_sqlite_stmt;

// Handles cross to Fish as integers: a blocking task may hold a number, never a raw pointer.
static fsh_sqlite_db *fsh_sqlite_db_of(int64_t handle) { return (fsh_sqlite_db *)(intptr_t)handle; }
static fsh_sqlite_stmt *fsh_sqlite_stmt_of(int64_t handle) { return (fsh_sqlite_stmt *)(intptr_t)handle; }
static fsh_sqlite_tx *fsh_sqlite_tx_of(int64_t handle) { return (fsh_sqlite_tx *)(intptr_t)handle; }

static void *fsh_sqlite_grow(void *p, size_t n) {
  void *q = realloc(p, n ? n : 1);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

// A connection not yet opened, so its owner exists before the blocking task that opens it.
int64_t fsh_rt_sqlite_database(void) {
  fsh_sqlite_db *d = fsh_sqlite_grow(NULL, sizeof *d);
  d->db = NULL;
  d->refs = 1;
  d->error = NULL;
  d->before = 0;
  d->open = NULL;
  d->abandoned = 0;
  pthread_mutex_init(&d->lock, NULL);
  return (int64_t)(intptr_t)d;
}

int64_t fsh_rt_sqlite_transaction(void) {
  fsh_sqlite_tx *t = fsh_sqlite_grow(NULL, sizeof *t);
  *t = (fsh_sqlite_tx){ 1, 0, 0, 0, 0 };
  return (int64_t)(intptr_t)t;
}

void fsh_rt_sqlite_transaction_release(int64_t handle) {
  fsh_sqlite_tx *t = fsh_sqlite_tx_of(handle);
  if (t && __atomic_sub_fetch(&t->refs, 1, __ATOMIC_ACQ_REL) == 0) free(t);
}

// With the lock held: the transaction open on the connection has ended.
static void fsh_sqlite_ended(fsh_sqlite_db *d) {
  fsh_sqlite_tx *t = d->open;
  d->open = NULL;
  fsh_rt_sqlite_transaction_release((int64_t)(intptr_t)t);
}

static int fsh_sqlite_handed(fsh_sqlite_tx *t) { return __atomic_load_n(&t->handed, __ATOMIC_SEQ_CST); }

// SQLite rolled back, by a statement's failure or the program's own SQL. A transaction not yet
// handed over has ended with it: a COMMIT to step aside would end whatever the program begins
// next, and its owner would run its statements outside one.
static void fsh_sqlite_rolled_back(void *db) {
  fsh_sqlite_db *d = db;
  if (d->open && !fsh_sqlite_handed(d->open)) d->open->begun = 0;
}

// With the lock held: ends a transaction not yet handed over, which holds nothing, as no statement
// has run in it. By COMMIT, since a ROLLBACK would undo a RETURNING another task is still reading.
static void fsh_sqlite_step_aside(fsh_sqlite_db *d) {
  // The program's own COMMIT ends it with no rollback to hear of.
  if (d->open->begun && (sqlite3_get_autocommit(d->db) || sqlite3_exec(d->db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK)) d->open->begun = 0;
}

// With the lock held: rolls back the open transaction, giving SQLite's result code. One a failed
// statement or the program's own SQL ended before is only forgotten.
static int fsh_sqlite_undo(fsh_sqlite_db *d) {
  if (!fsh_sqlite_handed(d->open)) fsh_sqlite_step_aside(d);
  if (!d->open->begun) {
    d->open->undone = 1;
    fsh_sqlite_ended(d);
    return SQLITE_OK;
  }
  // One that couldn't step aside is tried again as the next statement takes the lock.
  if (!fsh_sqlite_handed(d->open)) return SQLITE_BUSY;
  int rc = sqlite3_exec(d->db, "ROLLBACK", NULL, NULL, NULL);
  if (rc == SQLITE_OK) d->open->undone = 1;
  if (sqlite3_get_autocommit(d->db)) fsh_sqlite_ended(d);
  return rc & 0xff;
}

// With the lock held: rolls back a transaction nobody will end, so no statement but its own ever
// runs inside it.
static void fsh_sqlite_sweep(fsh_sqlite_db *d) {
  __atomic_store_n(&d->abandoned, 0, __ATOMIC_SEQ_CST);
  if (d->db && d->open && __atomic_load_n(&d->open->gone, __ATOMIC_SEQ_CST)) fsh_sqlite_undo(d);
}

// Gives the lock back. A transaction abandoned while it was held is rolled back here, since the
// thread that abandoned it didn't wait: before the unlock, or after it for one that found the lock
// still held just past the sweep. Whoever has taken it since sweeps in its turn.
static void fsh_sqlite_give(fsh_sqlite_db *d) {
  do {
    fsh_sqlite_sweep(d);
    pthread_mutex_unlock(&d->lock);
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
  } while (__atomic_load_n(&d->abandoned, __ATOMIC_SEQ_CST) && pthread_mutex_trylock(&d->lock) == 0);
}

// Begin's caller has the Transaction, so statements run inside it from here on.
void fsh_rt_sqlite_hand_over(int64_t transaction) {
  __atomic_store_n(&fsh_sqlite_tx_of(transaction)->handed, 1, __ATOMIC_SEQ_CST);
}

// Marks the transaction for whoever takes the lock next to roll back, as the caller's own job will.
void fsh_rt_sqlite_forsake(int64_t transaction) {
  __atomic_store_n(&fsh_sqlite_tx_of(transaction)->gone, 1, __ATOMIC_SEQ_CST);
}

// Says nobody will end the transaction, never waiting for the connection: a BEGIN not run yet
// won't, a statement of it still queued is refused, and one open is rolled back now, or by the
// statement running as it ends.
// ponytail: on an idle connection the ROLLBACK runs on the calling thread; undoing a transaction
// that spilled many pages reads them back there, so hand it to the pool if that ever shows.
void fsh_rt_sqlite_abandon(int64_t handle, int64_t transaction) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  fsh_rt_sqlite_forsake(transaction);
  __atomic_store_n(&d->abandoned, 1, __ATOMIC_SEQ_CST);
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
  if (pthread_mutex_trylock(&d->lock) == 0) fsh_sqlite_give(d);
}

// Opens the file at path, made if it isn't there unless readonly, or a database in memory for
// ":memory:". A connection another holds waits up to timeout milliseconds for it rather than
// failing at once.
int64_t fsh_rt_sqlite_open(int64_t handle, const char *path, int64_t readonly, int64_t timeout, int64_t wal) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  int flags = readonly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE;
  int rc = sqlite3_open_v2(path, &d->db, flags | SQLITE_OPEN_FULLMUTEX, NULL);
  if (rc == SQLITE_OK) sqlite3_rollback_hook(d->db, fsh_sqlite_rolled_back, d);
  if (rc == SQLITE_OK) sqlite3_busy_timeout(d->db, timeout > INT_MAX ? INT_MAX : (int)timeout);
  if (rc == SQLITE_OK && wal) rc = sqlite3_exec(d->db, "pragma journal_mode = wal", NULL, NULL, NULL);
  return rc & 0xff;
}

// The last failure's message, read before the connection's lock is given back.
const char *fsh_rt_sqlite_error(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  return d->error ? d->error : sqlite3_errmsg(d->db);
}

void fsh_rt_sqlite_retain(int64_t handle) {
  __atomic_add_fetch(&fsh_sqlite_db_of(handle)->refs, 1, __ATOMIC_RELAXED);
}

void fsh_rt_sqlite_release(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  if (__atomic_sub_fetch(&d->refs, 1, __ATOMIC_ACQ_REL) != 0) return;
  sqlite3_close_v2(d->db);
  fsh_sqlite_ended(d);
  pthread_mutex_destroy(&d->lock);
  free(d);
}

// Closes the connection for every holder. Statements still open keep SQLite's half alive until
// they are finalized, as sqlite3_close_v2 arranges, but run nothing more.
void fsh_rt_sqlite_close(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  pthread_mutex_lock(&d->lock);
  sqlite3_close_v2(d->db);
  d->db = NULL;
  fsh_sqlite_give(d);
}

int64_t fsh_rt_sqlite_statement(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_grow(NULL, sizeof *s);
  s->db = fsh_sqlite_db_of(handle);
  s->tx = NULL;
  s->stmt = NULL;
  s->refs = 1;
  s->row = NULL;
  s->length = 0;
  s->cap = 0;
  fsh_rt_sqlite_retain(handle);
  return (int64_t)(intptr_t)s;
}

// A statement that runs inside the transaction or not at all.
int64_t fsh_rt_sqlite_statement_in(int64_t handle, int64_t transaction) {
  int64_t made = fsh_rt_sqlite_statement(handle);
  fsh_sqlite_tx *t = fsh_sqlite_tx_of(transaction);
  __atomic_add_fetch(&t->refs, 1, __ATOMIC_RELAXED);
  fsh_sqlite_stmt_of(made)->tx = t;
  return made;
}

void fsh_rt_sqlite_statement_retain(int64_t handle) {
  __atomic_add_fetch(&fsh_sqlite_stmt_of(handle)->refs, 1, __ATOMIC_RELAXED);
}

void fsh_rt_sqlite_finalize(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  pthread_mutex_lock(&s->db->lock);
  sqlite3_finalize(s->stmt);
  s->stmt = NULL;
  fsh_sqlite_give(s->db);
}

void fsh_rt_sqlite_statement_release(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (__atomic_sub_fetch(&s->refs, 1, __ATOMIC_ACQ_REL) != 0) return;
  // ponytail: a statement dropped unclosed while another task's statement runs on its connection
  // waits for that run on the thread dropping it; hand the finalize to the running job if a
  // program ever stalls there. One closed, or made for a single run, never waits.
  if (s->stmt) fsh_rt_sqlite_finalize(handle);
  free(s->row);
  fsh_rt_sqlite_transaction_release((int64_t)(intptr_t)s->tx);
  fsh_rt_sqlite_release((int64_t)(intptr_t)s->db);
  free(s);
}

// Takes the connection for one statement's run, which fsh_rt_sqlite_unlock ends whether or not
// this refused it.
int64_t fsh_rt_sqlite_lock(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_stmt_of(handle)->db;
  pthread_mutex_lock(&d->lock);
  fsh_sqlite_sweep(d);
  d->error = NULL;
  if (!d->db) {
    d->error = "the database is closed; open it again with Database.open";
    return SQLITE_MISUSE;
  }
  if (d->open && !fsh_sqlite_handed(d->open)) fsh_sqlite_step_aside(d);
  // One that stepped aside takes its place again, unless the program's own SQL has a transaction.
  else if (d->open && !d->open->begun && sqlite3_get_autocommit(d->db)) d->open->begun = sqlite3_exec(d->db, "BEGIN", NULL, NULL, NULL) == SQLITE_OK;
  d->before = sqlite3_total_changes(d->db);
  return SQLITE_OK;
}

// Ends a run: a statement made for it alone is finalized (1), and any other reset (0), so that one
// stopped at its first row holds no lock on the database's file. An iteration between chunks keeps
// its place (2), and its read lock on the file with it.
void fsh_rt_sqlite_unlock(int64_t handle, int64_t finalize) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (finalize == 1) {
    sqlite3_finalize(s->stmt);
    s->stmt = NULL;
  } else if (finalize == 0 && s->stmt) sqlite3_reset(s->stmt);
  fsh_sqlite_give(s->db);
}

// Whether the statement may run now: one of a transaction that has ended would commit alone.
static int fsh_sqlite_inside(fsh_sqlite_stmt *s) {
  if (!s->tx || (s->db->open == s->tx && s->tx->begun)) return 1;
  s->db->error = s->db->open == s->tx ? "cannot start a transaction within a transaction" : "the transaction has ended; begin another with Database.begin";
  return 0;
}

// Begins the statement's transaction, unless whoever asked for it has gone.
int64_t fsh_rt_sqlite_begin(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  fsh_sqlite_db *d = s->db;
  if (__atomic_load_n(&s->tx->gone, __ATOMIC_SEQ_CST)) return SQLITE_ABORT;
  if (d->open && !d->open->begun) {
    d->error = "cannot start a transaction within a transaction";
    return SQLITE_ERROR;
  }
  int rc = sqlite3_exec(d->db, "BEGIN", NULL, NULL, NULL);
  if (rc != SQLITE_OK) return rc & 0xff;
  // One still marked open was ended by SQLite or the program's own SQL, as BEGIN went through.
  fsh_sqlite_ended(d);
  __atomic_add_fetch(&s->tx->refs, 1, __ATOMIC_RELAXED);
  d->open = s->tx;
  d->open->begun = 1;
  return SQLITE_OK;
}

int64_t fsh_rt_sqlite_commit(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (!fsh_sqlite_inside(s)) return SQLITE_MISUSE;
  int rc = sqlite3_exec(s->db->db, "COMMIT", NULL, NULL, NULL);
  if (rc == SQLITE_OK) fsh_sqlite_ended(s->db);
  return rc & 0xff;
}

// Reports how the rollback of an abandoned transaction went, taking the lock having run it.
int64_t fsh_rt_sqlite_rollback(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (s->tx->undone) return SQLITE_OK;
  if (s->db->open == s->tx) return fsh_sqlite_undo(s->db);
  s->db->error = "cannot rollback - no transaction is active";
  return SQLITE_ERROR;
}

// Rolls back what a script that failed left open. idle is fsh_rt_sqlite_idle's answer from before
// the script, so a transaction it didn't begin is left alone.
void fsh_rt_sqlite_restore(int64_t handle, int64_t idle) {
  sqlite3 *db = fsh_sqlite_stmt_of(handle)->db->db;
  if (idle && db && !sqlite3_get_autocommit(db)) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
}

// Whether no transaction is open on the connection.
int64_t fsh_rt_sqlite_idle(int64_t handle) {
  sqlite3 *db = fsh_sqlite_stmt_of(handle)->db->db;
  return db && sqlite3_get_autocommit(db);
}

int64_t fsh_rt_sqlite_prepare(int64_t handle, const char *sql, int64_t length) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  fsh_sqlite_db *d = s->db;
  if (!fsh_sqlite_inside(s)) return SQLITE_MISUSE;
  if (length > INT_MAX) {
    d->error = "the SQL is longer than SQLite reads";
    return SQLITE_TOOBIG;
  }
  const char *tail = NULL;
  int rc = sqlite3_prepare_v2(d->db, sql, (int)length, &s->stmt, &tail);
  if (rc != SQLITE_OK) return rc & 0xff;
  if (!s->stmt) {
    d->error = "the SQL holds no statement";
    return SQLITE_ERROR;
  }
  // SQLite compiles the first statement and stops, so a second would be dropped unsaid. One that
  // doesn't compile is a second all the same: it may name a table the first has yet to make.
  sqlite3_stmt *second = NULL;
  rc = sqlite3_prepare_v2(d->db, tail, (int)(sql + length - tail), &second, NULL);
  if (rc == SQLITE_OK && !second) return SQLITE_OK;
  d->error = "the SQL holds more than one statement; run each with a call of its own";
  sqlite3_finalize(second);
  sqlite3_finalize(s->stmt);
  s->stmt = NULL;
  return SQLITE_ERROR;
}

// Runs every statement in sql, stopping at the first that fails, under the lock a run holds.
int64_t fsh_rt_sqlite_exec(int64_t handle, const char *sql) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (!fsh_sqlite_inside(s)) return SQLITE_MISUSE;
  return sqlite3_exec(s->db->db, sql, NULL, NULL, NULL) & 0xff;
}

// Readies a statement kept from an earlier run for another, its parameters all NULL again.
int64_t fsh_rt_sqlite_reset(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (!s->stmt) {
    s->db->error = "the statement is closed; prepare it again";
    return SQLITE_MISUSE;
  }
  sqlite3_reset(s->stmt);
  sqlite3_clear_bindings(s->stmt);
  return SQLITE_OK;
}

int64_t fsh_rt_sqlite_parameters(int64_t handle) {
  return sqlite3_bind_parameter_count(fsh_sqlite_stmt_of(handle)->stmt);
}

// A parameter's name as the SQL writes it, ":id" or "$id", or "" for one written as ?.
const char *fsh_rt_sqlite_parameter_name(int64_t handle, int64_t at) {
  const char *name = sqlite3_bind_parameter_name(fsh_sqlite_stmt_of(handle)->stmt, (int)at);
  return name ? name : "";
}

int64_t fsh_rt_sqlite_bind_null(int64_t handle, int64_t at) {
  return sqlite3_bind_null(fsh_sqlite_stmt_of(handle)->stmt, (int)at) & 0xff;
}

int64_t fsh_rt_sqlite_bind_integer(int64_t handle, int64_t at, int64_t value) {
  return sqlite3_bind_int64(fsh_sqlite_stmt_of(handle)->stmt, (int)at, value) & 0xff;
}

int64_t fsh_rt_sqlite_bind_double(int64_t handle, int64_t at, double value) {
  return sqlite3_bind_double(fsh_sqlite_stmt_of(handle)->stmt, (int)at, value) & 0xff;
}

// SQLite copies the bytes, as the caller's last only as long as the call.
int64_t fsh_rt_sqlite_bind_text(int64_t handle, int64_t at, const char *text, int64_t length) {
  return sqlite3_bind_text64(fsh_sqlite_stmt_of(handle)->stmt, (int)at, text, (sqlite3_uint64)length, SQLITE_TRANSIENT, SQLITE_UTF8) & 0xff;
}

int64_t fsh_rt_sqlite_bind_blob(int64_t handle, int64_t at, const uint8_t *data, int64_t length) {
  return sqlite3_bind_blob64(fsh_sqlite_stmt_of(handle)->stmt, (int)at, data, (sqlite3_uint64)length, SQLITE_TRANSIENT) & 0xff;
}

// SQLITE_ROW at a row, SQLITE_DONE past the last, or what went wrong.
int64_t fsh_rt_sqlite_step(int64_t handle) {
  return sqlite3_step(fsh_sqlite_stmt_of(handle)->stmt) & 0xff;
}

static void fsh_sqlite_put(fsh_sqlite_stmt *s, const char *bytes, size_t n) {
  if (s->length + n > s->cap) {
    s->cap = (s->length + n) * 2;
    s->row = fsh_sqlite_grow(s->row, s->cap);
  }
  memcpy(s->row + s->length, bytes, n);
  s->length += n;
}

static void fsh_sqlite_put_text(fsh_sqlite_stmt *s, const unsigned char *text, size_t n) {
  fsh_sqlite_put(s, "\"", 1);
  for (size_t i = 0; i < n; i++) {
    unsigned char c = text[i];
    char escaped[8];
    if (c == '"' || c == '\\') {
      escaped[0] = '\\';
      escaped[1] = (char)c;
      fsh_sqlite_put(s, escaped, 2);
    } else if (c < 0x20) fsh_sqlite_put(s, escaped, (size_t)snprintf(escaped, sizeof escaped, "\\u%04x", c));
    else fsh_sqlite_put(s, (const char *)&c, 1);
  }
  fsh_sqlite_put(s, "\"", 1);
}

// The row the statement is at as a JSON object keyed by column name: an INTEGER and a REAL as
// numbers, TEXT as a string, a BLOB as an array of its bytes and NULL as null. The text is the
// statement's, good until its next row.
const char *fsh_rt_sqlite_row(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  char number[32];
  s->length = 0;
  fsh_sqlite_put(s, "{", 1);
  int columns = sqlite3_column_count(s->stmt);
  for (int i = 0; i < columns; i++) {
    if (i > 0) fsh_sqlite_put(s, ",", 1);
    const char *name = sqlite3_column_name(s->stmt, i);
    if (!name) name = "";
    fsh_sqlite_put_text(s, (const unsigned char *)name, strlen(name));
    fsh_sqlite_put(s, ":", 1);
    switch (sqlite3_column_type(s->stmt, i)) {
      case SQLITE_INTEGER:
        fsh_sqlite_put(s, number, (size_t)snprintf(number, sizeof number, "%lld", (long long)sqlite3_column_int64(s->stmt, i)));
        break;
      case SQLITE_FLOAT: {
        double value = sqlite3_column_double(s->stmt, i);
        // JSON has no infinity, so one is written as a number past any f64, which reads back as it.
        if (value - value != 0) fsh_sqlite_put(s, value > 0 ? "1e999" : "-1e999", value > 0 ? 5 : 6);
        else fsh_sqlite_put(s, number, (size_t)snprintf(number, sizeof number, "%.17g", value));
        break;
      }
      case SQLITE_TEXT: {
        const unsigned char *text = sqlite3_column_text(s->stmt, i);
        fsh_sqlite_put_text(s, text, (size_t)sqlite3_column_bytes(s->stmt, i));
        break;
      }
      case SQLITE_BLOB: {
        const uint8_t *data = sqlite3_column_blob(s->stmt, i);
        int length = sqlite3_column_bytes(s->stmt, i);
        fsh_sqlite_put(s, "[", 1);
        for (int b = 0; b < length; b++) fsh_sqlite_put(s, number, (size_t)snprintf(number, sizeof number, b > 0 ? ",%d" : "%d", data[b]));
        fsh_sqlite_put(s, "]", 1);
        break;
      }
      default:
        fsh_sqlite_put(s, "null", 4);
    }
  }
  // The NUL after the brace goes in with it, as Fish reads the row as a C string.
  fsh_sqlite_put(s, "}", 2);
  return s->row;
}

// How many rows the run inserted, updated or deleted: SQLite keeps the last such statement's
// count, so a run that changed nothing is told apart by the connection's total.
// ponytail: SQLite's int counts, which wrap past 2^31 rows; sqlite3_changes64 once every
// system SQLite is 3.37 or newer.
int64_t fsh_rt_sqlite_changes(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_stmt_of(handle)->db;
  return sqlite3_total_changes(d->db) == d->before ? 0 : sqlite3_changes(d->db);
}

int64_t fsh_rt_sqlite_last_insert_rowid(int64_t handle) {
  return sqlite3_last_insert_rowid(fsh_sqlite_stmt_of(handle)->db->db);
}
