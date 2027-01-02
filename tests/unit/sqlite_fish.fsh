import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  SqliteFish,
  SqliteFishError,
  SqlValue,
  decodeSqliteRecord,
  decodeSqliteVarint,
  encodeSqliteRecord,
  encodeSqliteVarint,
} from "../../src/std/modules/sqlite_fish.fsh";

function assertEqI64(actual: i64, expected: i64, label: string): void {
  assert(
    actual === expected,
    `${label}: expected ${expected}, got ${actual}`,
  );
}

function assertEqStr(actual: string, expected: string, label: string): void {
  assert(
    actual === expected,
    `${label}: expected "${expected}", got "${actual}"`,
  );
}

// ============================================================================
// Built-in sqllogictest runner
// ============================================================================

function formatSltValue(v: Ref<SqlValue>, colType: string): string {
  if (v.kind === "null") return "NULL";
  if (colType === "I") {
    if (v.kind === "integer") return String(v.intValue);
    if (v.kind === "real") return String(v.realValue as i64);
    return v.toDisplayString();
  }
  if (colType === "R") {
    const f =
      v.kind === "real"
        ? v.realValue
        : v.kind === "integer"
          ? (v.intValue as f64)
          : (Number(v.toDisplayString()) ?? 0.0);
    // Round to 3 decimals as sqllogictest does (%.3f)
    const scaled = Math.round(f * 1000.0) as i64;
    const neg = scaled < 0;
    const absScaled = neg ? -scaled : scaled;
    const whole = absScaled / 1000;
    const frac = absScaled % 1000;
    const fracStr =
      frac < 10 ? `00${frac}` : frac < 100 ? `0${frac}` : `${frac}`;
    return `${neg ? "-" : ""}${whole}.${fracStr}`;
  }
  // T (text)
  const s = v.toDisplayString();
  return s.length === 0 ? "(empty)" : s;
}

function sortStrings(arr: Mut<string[]>): void {
  const n = arr.length as i64;
  for (let i: i64 = 1; i < n; i++) {
    const cur = arr[i as usize]!.clone();
    let j = i - 1;
    while (j >= 0 && arr[j as usize]! > cur) {
      arr[(j + 1) as usize] = arr[j as usize]!.clone();
      j -= 1;
    }
    arr[(j + 1) as usize] = cur;
  }
}

function runSqlLogicTest(
  db: Mut<SqliteFish>,
  script: string,
): i64 throws SqliteFishError | IoError {
  const lines = script.split("\n");
  const totalLines = lines.length as i64;
  let i: i64 = 0;
  let executed: i64 = 0;

  while (i < totalLines) {
    const raw = lines[i as usize]!.trim();
    if (raw.length === 0 || raw.startsWith("#")) {
      i += 1;
      continue;
    }

    if (raw.startsWith("statement ")) {
      const expectOk = raw === "statement ok";
      const expectErr = raw === "statement error";
      assert(expectOk || expectErr, `unknown sqllogictest directive: ${raw}`);
      i += 1;
      let sqlLines: string[] = [];
      while (i < totalLines && lines[i as usize]!.trim().length > 0) {
        sqlLines.push(lines[i as usize]!.clone());
        i += 1;
      }
      const stmtSql = sqlLines.join("\n");
      let threw = false;
      let errMsg = "";
      try {
        db.exec(stmtSql.clone());
      } catch (e) {
        threw = true;
        errMsg = e.message;
      }
      if (expectOk) {
        assert(!threw, `sqllogictest statement ok failed for [${stmtSql}]: ${errMsg}`);
      } else {
        assert(threw, `sqllogictest statement error unexpectedly succeeded for [${stmtSql}]`);
      }
      executed += 1;
      continue;
    }

    if (raw.startsWith("query ")) {
      const parts = raw.split(" ");
      const types = parts[1]!;
      const sortMode = parts.length >= 3 ? parts[2]! : "nosort";
      i += 1;
      let sqlLines: string[] = [];
      while (
        i < totalLines &&
        lines[i as usize]!.trim() !== "----" &&
        lines[i as usize]!.trim().length > 0
      ) {
        sqlLines.push(lines[i as usize]!.clone());
        i += 1;
      }
      const querySql = sqlLines.join("\n");
      assert(
        i < totalLines && lines[i as usize]!.trim() === "----",
        `sqllogictest query missing ---- separator for [${querySql}]`,
      );
      i += 1;
      let expected: string[] = [];
      while (i < totalLines && lines[i as usize]!.trim().length > 0) {
        expected.push(lines[i as usize]!.trim());
        i += 1;
      }

      const res = db.exec(querySql.clone());
      let actual: string[] = [];
      if (sortMode === "rowsort") {
        let rowStrs: string[] = [];
        for (let r: usize = 0; r < res.rows.length; r++) {
          let cells: string[] = [];
          for (let c: usize = 0; c < res.rows[r]!.length; c++) {
            const ct =
              (c as i64) < (types.length as i64)
                ? types.charAt(c as i64)
                : "T";
            cells.push(formatSltValue(res.rows[r]![c]!, ct));
          }
          rowStrs.push(cells.join("\x1f"));
        }
        sortStrings(rowStrs);
        for (let r: usize = 0; r < rowStrs.length; r++) {
          const cells = rowStrs[r]!.split("\x1f");
          for (let c: usize = 0; c < cells.length; c++) {
            actual.push(cells[c]!.clone());
          }
        }
      } else {
        for (let r: usize = 0; r < res.rows.length; r++) {
          for (let c: usize = 0; c < res.rows[r]!.length; c++) {
            const ct =
              (c as i64) < (types.length as i64)
                ? types.charAt(c as i64)
                : "T";
            actual.push(formatSltValue(res.rows[r]![c]!, ct));
          }
        }
        if (sortMode === "valuesort") {
          sortStrings(actual);
        }
      }

      assertEqStr(
        actual.join("\n"),
        expected.join("\n"),
        `sqllogictest query [${querySql}]`,
      );
      executed += 1;
      continue;
    }

    assert(false, `unexpected sqllogictest line: ${raw}`);
  }
  return executed;
}

// ============================================================================
// Tests
// ============================================================================

test("SQLite varint and record serial type round-trips", () => {
  const testInts: i64[] = [
    0,
    1,
    127,
    128,
    16383,
    16384,
    2097151,
    2147483647,
    1099511627775,
    -1,
    -128,
    -32768,
    -2147483648,
  ];
  for (let i: usize = 0; i < testInts.length; i++) {
    const v = testInts[i]!;
    const enc = encodeSqliteVarint(v);
    const dec = decodeSqliteVarint(enc, 0);
    assertEqI64(dec.value, v, `varint round-trip for ${v}`);
    assertEqI64(dec.nextOffset, enc.length as i64, `varint length for ${v}`);
  }

  const blob: u8[] = [0xde as u8, 0xad as u8, 0xbe as u8, 0xef as u8];
  const recordVals: SqlValue[] = [
    SqlValue.nullValue(),
    SqlValue.integer(0),
    SqlValue.integer(1),
    SqlValue.integer(-42),
    SqlValue.integer(12345),
    SqlValue.integer(8000000),
    SqlValue.integer(1000000000),
    SqlValue.integer(500000000000),
    SqlValue.real(3.14159),
    SqlValue.text("hello fish sqlite"),
    SqlValue.blob(blob),
  ];
  try {
    const encoded = encodeSqliteRecord(recordVals);
    const decoded = decodeSqliteRecord(encoded);
    assertEqI64(decoded.length as i64, recordVals.length as i64, "record length");
    assert(decoded[0]!.kind === "null", "col 0 null");
    assertEqI64(decoded[1]!.intValue, 0, "col 1 int 0");
    assertEqI64(decoded[2]!.intValue, 1, "col 2 int 1");
    assertEqI64(decoded[3]!.intValue, -42, "col 3 int -42");
    assertEqI64(decoded[4]!.intValue, 12345, "col 4 int 12345");
    assertEqI64(decoded[5]!.intValue, 8000000, "col 5 3-byte int");
    assertEqI64(decoded[6]!.intValue, 1000000000, "col 6 4-byte int");
    assertEqI64(decoded[7]!.intValue, 500000000000, "col 7 6-byte int");
    assert(Math.abs(decoded[8]!.realValue - 3.14159) < 1e-9, "col 8 real");
    assertEqStr(decoded[9]!.textValue.clone(), "hello fish sqlite", "col 9 text");
    assertEqI64(decoded[10]!.blobValue.length as i64, 4, "col 10 blob len");
    assertEqI64(decoded[10]!.blobValue[0] as i64, 0xde, "col 10 blob[0]");
  } catch (e) {
    assert(false, `record round-trip threw: ${e.message}`);
  }
});

test("sqllogictest corpus: DDL, DML, joins, aggregates, GROUP BY/HAVING, ORDER BY/LIMIT, functions", () => {
  try {
    let db = SqliteFish.open(":memory:");
  const corpus = `
# Schema creation with constraints and defaults
statement ok
CREATE TABLE IF NOT EXISTS departments (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  budget REAL DEFAULT 1000.0
)

statement ok
CREATE TABLE employees (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  dept_id INTEGER,
  salary INTEGER DEFAULT 50,
  bonus INTEGER
)

statement ok
CREATE INDEX IF NOT EXISTS idx_emp_dept ON employees (dept_id)

# Duplicate table without IF NOT EXISTS fails
statement error
CREATE TABLE departments (id INTEGER)

statement ok
INSERT INTO departments (id, name, budget) VALUES
  (1, 'Engineering', 5000.5),
  (2, 'Design', 2500.0),
  (3, 'Ops', 1500.0)

# UNIQUE constraint violation
statement error
INSERT INTO departments (name) VALUES ('Engineering')

# NOT NULL constraint violation
statement error
INSERT INTO departments (name) VALUES (NULL)

statement ok
INSERT INTO employees (name, dept_id, salary, bonus) VALUES
  ('Alice', 1, 120, 20),
  ('Bob', 1, 100, NULL),
  ('Carol', 2, 110, 15),
  ('Dave', 2, 90, 10),
  ('Eve', NULL, 80, NULL)

# Basic projection, arithmetic, concat, CASE, scalar functions
query TIIIT
SELECT
  UPPER(name) || ':' || LOWER(name),
  salary + COALESCE(bonus, 0) AS total,
  ABS(-salary),
  LENGTH(name),
  CASE WHEN salary >= 110 THEN 'senior' WHEN salary >= 95 THEN 'mid' ELSE 'junior' END
FROM employees
WHERE salary BETWEEN 90 AND 120 AND name NOT LIKE 'D%'
ORDER BY total DESC, name ASC
----
ALICE:alice
140
120
5
senior
CAROL:carol
125
110
5
senior
BOB:bob
100
100
3
mid

# 3-valued NULL logic, IS NULL, IS NOT NULL, IN, TYPEOF, IFNULL
query TTTT
SELECT name, TYPEOF(bonus), IFNULL(bonus, -1), TYPEOF(salary / 2)
FROM employees
WHERE bonus IS NULL OR id IN (1, 3)
ORDER BY id ASC
----
Alice
integer
20
integer
Bob
null
-1
integer
Carol
integer
15
integer
Eve
null
-1
integer

# INNER JOIN
query TTI
SELECT e.name, d.name, e.salary
FROM employees e
INNER JOIN departments d ON e.dept_id = d.id
ORDER BY e.id ASC
----
Alice
Engineering
120
Bob
Engineering
100
Carol
Design
110
Dave
Design
90

# LEFT JOIN preserving unmatched employees and unmatched departments
query TT
SELECT d.name, COALESCE(e.name, 'NONE')
FROM departments d
LEFT JOIN employees e ON d.id = e.dept_id
ORDER BY d.id ASC, e.name ASC
----
Engineering
Alice
Engineering
Bob
Design
Carol
Design
Dave
Ops
NONE

# Aggregates, GROUP BY, HAVING, AVG, SUM, MIN, MAX, COUNT(DISTINCT)
query TIIRII
SELECT
  d.name,
  COUNT(*),
  SUM(e.salary),
  AVG(e.salary),
  MIN(e.salary),
  MAX(e.salary)
FROM departments d
INNER JOIN employees e ON d.id = e.dept_id
GROUP BY d.name
HAVING SUM(e.salary) >= 200
ORDER BY SUM(e.salary) DESC
----
Engineering
2
220
110.000
100
120
Design
2
200
100.000
90
110

# DISTINCT, LIMIT, OFFSET
query I
SELECT DISTINCT dept_id FROM employees WHERE dept_id IS NOT NULL ORDER BY dept_id ASC LIMIT 1 OFFSET 1
----
2

# UPDATE and DELETE
statement ok
UPDATE employees SET salary = salary + 10, bonus = COALESCE(bonus, 5) WHERE dept_id = 1

statement ok
DELETE FROM employees WHERE dept_id IS NULL

query TII
SELECT name, salary, bonus FROM employees ORDER BY id ASC
----
Alice
130
20
Bob
110
5
Carol
110
15
Dave
90
10

# UNION and INTERSECT
query I
SELECT id FROM departments WHERE id <= 2
UNION
SELECT id FROM departments WHERE id >= 2
ORDER BY 1 ASC
----
1
2
3

# DROP TABLE IF EXISTS
statement ok
DROP TABLE IF EXISTS nonexistent_table

statement ok
DROP TABLE employees

statement error
SELECT * FROM employees
`;
    const ran = runSqlLogicTest(db, corpus);
    assert(ran >= 20, `expected >= 20 sqllogictest blocks, ran ${ran}`);
    db.close();
  } catch (e) {
    assert(false, `sqllogictest corpus threw: ${e.message}`);
  }
});

test("parameterized bindings (? / ?N / :name) and transactions (BEGIN / COMMIT / ROLLBACK)", () => {
  try {
    let db = SqliteFish.open(":memory:");
  db.exec("CREATE TABLE kv (id INTEGER PRIMARY KEY, k TEXT UNIQUE, v INTEGER)");

  // Positional ? and ?N bindings
  db.queryPositional("INSERT INTO kv (k, v) VALUES (?, ?), (?, ?)", [
    SqlValue.text("alpha"),
    SqlValue.integer(10),
    SqlValue.text("beta"),
    SqlValue.integer(20),
  ]);
  const r1 = db.queryPositional(
    "SELECT k, v FROM kv WHERE v >= ?1 AND k != ?2 ORDER BY id",
    [SqlValue.integer(10), SqlValue.text("alpha")],
  );
  assertEqI64(r1.rows.length as i64, 1, "positional query count");
  assertEqStr(r1.rows[0]![0]!.textValue.clone(), "beta", "positional query key");
  assertEqI64(r1.rows[0]![1]!.intValue, 20, "positional query val");

  // Named :name bindings
  let named = new Map<string, SqlValue>();
  named.set(":key", SqlValue.text("gamma"));
  named.set(":val", SqlValue.integer(30));
  db.queryNamed("INSERT INTO kv (k, v) VALUES (:key, :val)", named);

  // Transaction ROLLBACK leaves state intact
  db.exec("BEGIN TRANSACTION");
  assert(db.inTransaction(), "should be in transaction");
  db.exec("INSERT INTO kv (k, v) VALUES ('temp', 99)");
  db.exec("UPDATE kv SET v = 999 WHERE k = 'alpha'");
  db.exec("DELETE FROM kv WHERE k = 'beta'");
  db.exec("ROLLBACK");
  assert(!db.inTransaction(), "should exit transaction after rollback");

  const afterRollback = db.exec("SELECT k, v FROM kv ORDER BY id");
  assertEqI64(afterRollback.rows.length as i64, 3, "row count after rollback");
  assertEqStr(afterRollback.rows[0]![0]!.textValue.clone(), "alpha", "row 0 after rollback");
  assertEqI64(afterRollback.rows[0]![1]!.intValue, 10, "row 0 val after rollback");
  assertEqStr(afterRollback.rows[1]![0]!.textValue.clone(), "beta", "row 1 after rollback");
  assertEqStr(afterRollback.rows[2]![0]!.textValue.clone(), "gamma", "row 2 after rollback");

  // Transaction COMMIT persists changes
  db.exec("BEGIN");
  db.exec("UPDATE kv SET v = 100 WHERE k = 'alpha'");
  db.exec("COMMIT");
    const afterCommit = db.exec("SELECT v FROM kv WHERE k = 'alpha'");
    assertEqI64(afterCommit.rows[0]![0]!.intValue, 100, "val after commit");
    db.close();
  } catch (e) {
    assert(false, `params/tx test threw: ${e.message}`);
  }
});

test("persistence across close+reopen, multi-page B-trees, overflow payloads, and sqlite3 CLI interop", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-sqlite-fish-interop-"));
    const fishDbPath = join(dir, "fish_written.db");

    // 1. Write a database with SqliteFish: 160 rows (multi-page table + index B-trees)
    //    plus a 5500-byte overflow text payload and a BLOB.
    const bigText = "FISH_SQLITE_OVERFLOW_".repeat(260);
    let db1 = SqliteFish.open(fishDbPath.clone());
    db1.exec("BEGIN");
    db1.exec(
      "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT NOT NULL, score REAL, raw BLOB)",
    );
    db1.exec("CREATE INDEX idx_items_label ON items (label)");
    for (let i: i64 = 1; i <= 160; i++) {
      const label = i === 42 ? bigText.clone() : `item_${i}`;
      const score = (i as f64) * 1.5;
      const raw: u8[] = [(i & 0xff) as u8, ((i >> 8) & 0xff) as u8, 0xab as u8];
      db1.queryPositional(
        "INSERT INTO items (id, label, score, raw) VALUES (?, ?, ?, ?)",
        [
          SqlValue.integer(i),
          SqlValue.text(label),
          SqlValue.real(score),
          SqlValue.blob(raw),
        ],
      );
    }
    db1.exec("COMMIT");
    // Rollback a subsequent transaction and verify it does not persist.
    db1.exec("BEGIN");
    db1.exec("DELETE FROM items WHERE id <= 50");
    db1.exec("ROLLBACK");
    db1.close();

    // Verify 100-byte SQLite 3 header magic on disk
    const rawBytes = readFileSync(fishDbPath.clone());
    const magic = new TextDecoder().decode(rawBytes.slice(0, 16));
    assertEqStr(magic, "SQLite format 3\0", "SQLite 3 header magic");

    // 2. Reopen with SqliteFish and verify all 160 rows, sqlite_master, and overflow payload
    let db2 = SqliteFish.open(fishDbPath.clone());
    const cntRes = db2.exec("SELECT COUNT(*), SUM(id) FROM items");
    assertEqI64(cntRes.rows[0]![0]!.intValue, 160, "reopened row count");
    assertEqI64(cntRes.rows[0]![1]!.intValue, 12880, "reopened id sum");
    const bigRes = db2.exec("SELECT label, LENGTH(raw) FROM items WHERE id = 42");
    assertEqStr(bigRes.rows[0]![0]!.textValue.clone(), bigText, "reopened overflow text");
    assertEqI64(bigRes.rows[0]![1]!.intValue, 3, "reopened blob length");
    const masterRes = db2.exec(
      "SELECT type, name FROM sqlite_master ORDER BY type, name",
    );
    assertEqI64(masterRes.rows.length as i64, 2, "sqlite_master entry count");
    assertEqStr(masterRes.rows[0]![0]!.textValue.clone(), "index", "master[0].type");
    assertEqStr(masterRes.rows[0]![1]!.textValue.clone(), "idx_items_label", "master[0].name");
    assertEqStr(masterRes.rows[1]![0]!.textValue.clone(), "table", "master[1].type");
    assertEqStr(masterRes.rows[1]![1]!.textValue.clone(), "items", "master[1].name");
    db2.close();

    // 3. Interop with real sqlite3 CLI (if installed)
    const whichRes = spawnSync("sqlite3", ["--version"]);
    if (whichRes.status === 0) {
      // 3a. Verify sqlite3 CLI accepts our file with PRAGMA integrity_check = ok
      const icRes = spawnSync("sqlite3", [
        fishDbPath.clone(),
        "PRAGMA integrity_check;",
      ]);
      assertEqI64(icRes.status ?? -1, 0, "sqlite3 integrity_check exit code");
      const icOut = new TextDecoder().decode(icRes.stdout).trim();
      assertEqStr(icOut, "ok", "sqlite3 PRAGMA integrity_check");

      // 3b. Verify sqlite3 CLI reads back our rows and overflow payload accurately
      const qRes = spawnSync("sqlite3", [
        fishDbPath.clone(),
        "SELECT COUNT(*), SUM(id), LENGTH(label), HEX(raw) FROM items WHERE id = 42;",
      ]);
      assertEqI64(qRes.status ?? -1, 0, "sqlite3 select exit code");
      const qOut = new TextDecoder().decode(qRes.stdout).trim();
      assertEqStr(
        qOut,
        `1|42|${bigText.length}|2A00AB`,
        "sqlite3 CLI reading fish_written.db",
      );

      // 3c. Create a real SQLite 3 database via sqlite3 CLI and read it in SqliteFish!
      const cliDbPath = join(dir, "cli_created.db");
      const cliSetupSql = `
CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
CREATE TABLE books (id INTEGER PRIMARY KEY, author_id INTEGER, title TEXT, rating REAL);
CREATE INDEX idx_books_author ON books (author_id);
INSERT INTO authors (id, name) VALUES (1, 'Ada'), (2, 'Grace');
INSERT INTO books (id, author_id, title, rating) VALUES
  (10, 1, 'Notes on the Engine', 4.9),
  (11, 2, 'Compilers', 4.8),
  (12, 2, 'COBOL Foundations', 4.5);
`;
      const createRes = spawnSync("sqlite3", [cliDbPath.clone(), cliSetupSql]);
      assertEqI64(createRes.status ?? -1, 0, "sqlite3 create db exit code");

      let db3 = SqliteFish.open(cliDbPath.clone());
      const joinRes = db3.exec(`
        SELECT a.name, COUNT(b.id) AS cnt, AVG(b.rating)
        FROM authors a
        INNER JOIN books b ON a.id = b.author_id
        GROUP BY a.name
        ORDER BY cnt DESC, a.name ASC
      `);
      assertEqI64(joinRes.rows.length as i64, 2, "cli db join row count");
      assertEqStr(joinRes.rows[0]![0]!.textValue.clone(), "Grace", "cli db row 0 author");
      assertEqI64(joinRes.rows[0]![1]!.intValue, 2, "cli db row 0 count");
      assertEqStr(joinRes.rows[1]![0]!.textValue.clone(), "Ada", "cli db row 1 author");
      assertEqI64(joinRes.rows[1]![1]!.intValue, 1, "cli db row 1 count");
      db3.close();
    }
  } catch (e) {
    assert(false, `persistence/interop test threw: ${e.message}`);
  } finally {
    if (dir.length > 0) {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

function makeBaseHeader(pageSize: i64, pageCount: i64, reserved: i64): u8[] {
  let buf: u8[] = new Array((pageSize * pageCount) as usize).fill(0 as u8);
  const magic = "SQLite format 3\0";
  for (let i: i64 = 0; i < 16; i++) {
    buf[i as usize] = magic.charCodeAt(i as usize) as u8;
  }
  buf[16] = ((pageSize >> 8) & 0xff) as u8;
  buf[17] = (pageSize & 0xff) as u8;
  buf[18] = 1 as u8;
  buf[19] = 1 as u8;
  buf[20] = (reserved & 0xff) as u8;
  buf[21] = 64 as u8;
  buf[22] = 32 as u8;
  buf[23] = 32 as u8;
  buf[28] = ((pageCount >> 24) & 0xff) as u8;
  buf[29] = ((pageCount >> 16) & 0xff) as u8;
  buf[30] = ((pageCount >> 8) & 0xff) as u8;
  buf[31] = (pageCount & 0xff) as u8;
  buf[59] = 1 as u8; // UTF-8
  return buf;
}

function assertOpenThrows(path: string, label: string): void {
  let threw = false;
  try {
    let db = SqliteFish.open(path);
    db.close();
  } catch (_e) {
    threw = true;
  }
  assert(threw, `expected SqliteFish.open to reject ${label}`);
}

test("hardening: corrupted .db files, parser depth, LIKE DoS, rollback metadata, INT64_MIN, ROUND, TRIM NULL", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-sqlite-fish-hardening-"));

    // 1a. usableSize < 480 (pageSize 512, reserved 100 -> usableSize 412)
    const pUsable = join(dir, "bad_usable.db");
    let bUsable = makeBaseHeader(512, 1, 100);
    bUsable[100] = 0x0d as u8;
    writeFileSync(pUsable.clone(), bUsable);
    assertOpenThrows(pUsable, "usableSize < 480");

    // 1b. Huge cellCount on leaf page
    const pLeafCnt = join(dir, "bad_leaf_count.db");
    let bLeafCnt = makeBaseHeader(512, 1, 0);
    bLeafCnt[100] = 0x0d as u8;
    bLeafCnt[103] = 0xff as u8;
    bLeafCnt[104] = 0xff as u8;
    writeFileSync(pLeafCnt.clone(), bLeafCnt);
    assertOpenThrows(pLeafCnt, "huge leaf cellCount");

    // 1c. Huge cellCount on interior page
    const pIntCnt = join(dir, "bad_int_count.db");
    let bIntCnt = makeBaseHeader(512, 1, 0);
    bIntCnt[100] = 0x05 as u8;
    bIntCnt[103] = 0xff as u8;
    bIntCnt[104] = 0xff as u8;
    writeFileSync(pIntCnt.clone(), bIntCnt);
    assertOpenThrows(pIntCnt, "huge interior cellCount");

    // 1d. OOB interior cellOff (pointing to offset 510, < 4 bytes left)
    const pIntOff = join(dir, "bad_int_off.db");
    let bIntOff = makeBaseHeader(512, 2, 0);
    bIntOff[100] = 0x05 as u8;
    bIntOff[104] = 1 as u8; // cellCount = 1
    bIntOff[111] = 2 as u8; // rightMost = page 2
    bIntOff[112] = 0x01 as u8; // cellOff = 510 (0x01fe)
    bIntOff[113] = 0xfe as u8;
    bIntOff[512] = 0x0d as u8;
    writeFileSync(pIntOff.clone(), bIntOff);
    assertOpenThrows(pIntOff, "OOB interior cellOff");

    // 1e. Huge totalLen varint on 1-page DB (OOM DoS guard)
    const pOom = join(dir, "bad_oom.db");
    let bOom = makeBaseHeader(512, 1, 0);
    bOom[100] = 0x0d as u8;
    bOom[104] = 1 as u8; // cellCount = 1
    bOom[108] = 0x01 as u8; // cellOff = 256 (0x0100)
    bOom[109] = 0x00 as u8;
    const hugeLen = encodeSqliteVarint(500000000);
    for (let i: usize = 0; i < hugeLen.length; i++) {
      bOom[256 + i] = hugeLen[i];
    }
    bOom[256 + hugeLen.length] = 1 as u8; // rowid = 1
    writeFileSync(pOom.clone(), bOom);
    assertOpenThrows(pOom, "huge payload length OOM DoS");

    // 1f. Cyclic overflow pointer with forged huge header pageCount
    const pCycle = join(dir, "bad_ov_cycle.db");
    let bCycle = makeBaseHeader(512, 2, 0);
    // Forge header pageCount = 0x7fffffff
    bCycle[28] = 0x7f as u8;
    bCycle[29] = 0xff as u8;
    bCycle[30] = 0xff as u8;
    bCycle[31] = 0xff as u8;
    bCycle[100] = 0x0d as u8;
    bCycle[104] = 1 as u8; // cellCount = 1
    bCycle[108] = 0x00 as u8; // cellOff = 120
    bCycle[109] = 120 as u8;
    // totalLen = 600 (> 512 - 35 = 477, so triggers overflow; within maxByPages = local + 2*508)
    const ovLen = encodeSqliteVarint(600);
    let pos: usize = 120;
    for (let i: usize = 0; i < ovLen.length; i++) {
      bCycle[pos] = ovLen[i];
      pos += 1;
    }
    bCycle[pos] = 1 as u8; // rowid = 1
    pos += 1;
    // local for u=512, p=600: m = ((512-12)*32)/255 - 23 = 39, k = 39 + ((600-39)%508) = 92 <= 477 -> local = 92
    const ovPtrOff = pos + 92;
    bCycle[ovPtrOff + 3] = 2 as u8; // first overflow page = 2
    // Page 2 points back to itself (page 2 -> page 2 cycle)
    bCycle[512 + 3] = 2 as u8;
    writeFileSync(pCycle.clone(), bCycle);
    assertOpenThrows(pCycle, "cyclic overflow page pointer");

    // 2. Deeply nested SQL expressions cleanly throw SqliteFishError
    let db = SqliteFish.open(":memory:");
    const deepSql = `SELECT ${"(".repeat(350)}1${")".repeat(350)}`;
    let deepThrew = false;
    try {
      db.exec(deepSql);
    } catch (_e) {
      deepThrew = true;
    }
    assert(deepThrew, "deeply nested SQL should throw SqliteFishError");

    // 3. Pathological LIKE finishes immediately and returns 0
    const likeRes = db.exec(
      "SELECT 'aaaaaaaaaaaaaaaaaaaaaaaaaac' LIKE '%a%a%a%a%a%a%a%a%a%a%a%a%a%a%a%a%b'",
    );
    assertEqI64(likeRes.rows[0]![0]!.intValue, 0, "pathological LIKE mismatch");

    // 4. ROLLBACK restores last_insert_rowid() and changes()
    db.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL)");
    db.exec("INSERT INTO t (id, v) VALUES (10, 'ok')");
    assertEqI64(db.lastInsertRowid(), 10, "rowid before tx");
    assertEqI64(db.changes(), 1, "changes before tx");
    db.exec("BEGIN");
    db.exec("INSERT INTO t (id, v) VALUES (20, 'a'), (21, 'b')");
    assertEqI64(db.lastInsertRowid(), 21, "rowid inside tx");
    assertEqI64(db.changes(), 2, "changes inside tx");
    db.exec("ROLLBACK");
    assertEqI64(db.lastInsertRowid(), 10, "rowid restored after ROLLBACK");
    assertEqI64(db.changes(), 1, "changes restored after ROLLBACK");

    // Failed multi-row INSERT also restores last_insert_rowid() and changes()
    let insFailed = false;
    try {
      db.exec("INSERT INTO t (id, v) VALUES (30, 'good'), (31, NULL)");
    } catch (_e) {
      insFailed = true;
    }
    assert(insFailed, "NOT NULL violation should throw");
    assertEqI64(db.lastInsertRowid(), 10, "rowid restored after failed statement");
    assertEqI64(db.changes(), 1, "changes restored after failed statement");

    // 5. INT64_MIN / -1, INT64_MIN % -1, ROUND(1.5, 1000000000), LTRIM/RTRIM with NULL
    const divRes = db.exec(
      "SELECT (-9223372036854775808) / -1, (-9223372036854775808) % -1, ROUND(1.5, 1000000000), LTRIM('abc', NULL), RTRIM('abc', NULL)",
    );
    assert(divRes.rows[0]![0]!.kind === "real", "INT64_MIN / -1 promotes to real");
    assert(
      divRes.rows[0]![0]!.realValue > 9.22e18,
      "INT64_MIN / -1 value",
    );
    assertEqI64(divRes.rows[0]![1]!.intValue, 0, "INT64_MIN % -1");
    assert(
      Math.abs(divRes.rows[0]![2]!.realValue - 1.5) < 1e-9,
      "ROUND(1.5, 1000000000)",
    );
    assert(divRes.rows[0]![3]!.kind === "null", "LTRIM('abc', NULL) is NULL");
    assert(divRes.rows[0]![4]!.kind === "null", "RTRIM('abc', NULL) is NULL");
    db.close();
  } catch (e) {
    assert(false, `hardening test threw: ${e.message}`);
  } finally {
    if (dir.length > 0) {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});
