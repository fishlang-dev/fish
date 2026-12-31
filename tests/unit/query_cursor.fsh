// Unit tests for cursor pagination in std:query: keyset SQL generation parity on Postgres and
// SQLite (mixed directions and explicit NULLS FIRST / NULLS LAST), live SQLite multi-page
// iteration including NULLs and concurrent inserts before the cursor, HMAC-SHA256 cursor signing
// and tampering/ordering-mismatch rejection, and validation of unique tie-breakers and limits.
import { Database, SqliteError } from "std:sqlite";
import {
  CursorError,
  Kysely,
  type CursorPage,
} from "../../src/std/modules/query.fsh";

type ItemRow = {
  id: i64;
  score: i64 | null;
  title: string;
  active: i64;
};

type TagRow = {
  id: i64;
  itemId: i64;
  label: string;
};

type DB = {
  item: ItemRow;
  tag: TagRow;
};

const SECRET = "0123456789abcdef0123456789abcdef";
const OTHER_SECRET = "fedcba9876543210fedcba9876543210";

async function seedItems(): Promise<Database> throws SqliteError {
  const sqlite = await Database.open(":memory:");
  await sqlite.run(
    "create table item (id integer primary key, score integer, title text not null, active integer not null)",
  );
  await sqlite.run(
    "create table tag (id integer primary key, itemId integer not null, label text not null)",
  );
  const rows: ItemRow[] = [
    { id: 1, score: 100, title: "alpha", active: 1 },
    { id: 2, score: 100, title: "beta", active: 1 },
    { id: 3, score: 50, title: "gamma", active: 1 },
    { id: 4, score: 50, title: "delta", active: 0 },
    { id: 5, score: 20, title: "epsilon", active: 1 },
    { id: 6, score: null, title: "zeta", active: 1 },
    { id: 7, score: null, title: "eta", active: 1 },
  ];
  for (const r of rows) {
    await sqlite.run(
      "insert into item (id, score, title, active) values (?, ?, ?, ?)",
      [r.id, r.score, r.title, r.active],
    );
  }
  await sqlite.run("insert into tag (id, itemId, label) values (?, ?, ?)", [
    10,
    1,
    "top",
  ]);
  await sqlite.run("insert into tag (id, itemId, label) values (?, ?, ?)", [
    11,
    3,
    "mid",
  ]);
  return sqlite;
}

function expectCursorError(fn: () => void throws CursorError, code: string): void {
  let caught = "";
  try {
    fn();
  } catch (e) {
    if (e instanceof CursorError) caught = e.code;
  }
  assert(
    caught === code,
    "expected CursorError('" + code + "'), got '" + caught + "'",
  );
}

test("multi-page ASC and DESC iteration on SQLite", async () => {
  try {
    const sqlite = await seedItems();
    const db = new Kysely<DB>({ dialect: "sqlite", cursorSecret: SECRET });

    // ASC by id, page size 3 over 7 rows -> [1,2,3], [4,5,6], [7]
    let ascIds: i64[] = [];
    let cursor: string | null = null;
    let pages: i64 = 0;
    while (true) {
      const pq = db
        .selectFrom("item")
        .select(["id", "title"])
        .orderBy("id", "asc", { unique: true })
        .limit(3)
        .after(cursor);
      const page: CursorPage<{ id: i64; title: string }> =
        await pq.execute(sqlite);
      pages += 1;
      for (const r of page.rows) ascIds.push(r.id);
      if (!page.hasMore) {
        assert(page.nextCursor === null, "final page has null nextCursor");
        break;
      }
      assert(page.nextCursor !== null, "non-final page has nextCursor");
      cursor = page.nextCursor;
    }
    assert(pages === 3, "expected 3 ASC pages");
    assert(
      ascIds.join(",") === "1,2,3,4,5,6,7",
      "ASC order: " + ascIds.join(","),
    );

    // DESC by id, page size 2 over 7 rows -> [7,6], [5,4], [3,2], [1]
    let descIds: i64[] = [];
    cursor = null;
    pages = 0;
    while (true) {
      const pq = db
        .selectFrom("item")
        .select(["id"])
        .orderBy("id", "desc", { unique: true })
        .limit(2)
        .after(cursor);
      const page = await pq.execute(sqlite);
      pages += 1;
      for (const r of page.rows) descIds.push(r.id);
      if (!page.hasMore) {
        assert(page.nextCursor === null, "final DESC page has null nextCursor");
        break;
      }
      cursor = page.nextCursor;
    }
    assert(pages === 4, "expected 4 DESC pages");
    assert(
      descIds.join(",") === "7,6,5,4,3,2,1",
      "DESC order: " + descIds.join(","),
    );
    await sqlite.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("mixed directions and NULLS LAST / NULLS FIRST on SQLite", async () => {
  try {
    const sqlite = await seedItems();
    const db = new Kysely<DB>({ dialect: "sqlite", cursorSecret: SECRET });

    // score DESC NULLS LAST (default), id ASC:
    // (100,1), (100,2), (50,3), (50,4), (20,5), (null,6), (null,7)
    let idsLast: i64[] = [];
    let cursor: string | null = null;
    while (true) {
      const pq = db
        .selectFrom("item")
        .select(["id", "score"])
        .orderBy("score", "desc")
        .orderBy("id", "asc", { unique: true })
        .limit(2)
        .after(cursor);
      const page = await pq.execute(sqlite);
      for (const r of page.rows) idsLast.push(r.id);
      if (!page.hasMore) break;
      cursor = page.nextCursor;
    }
    assert(
      idsLast.join(",") === "1,2,3,4,5,6,7",
      "mixed DESC NULLS LAST + id ASC: " + idsLast.join(","),
    );

    // score ASC NULLS FIRST, id DESC:
    // (null,7), (null,6), (20,5), (50,4), (50,3), (100,2), (100,1)
    let idsFirst: i64[] = [];
    cursor = null;
    while (true) {
      const pq = db
        .selectFrom("item")
        .select(["id", "score"])
        .orderBy("score", "asc", { nulls: "first" })
        .orderBy("id", "desc", { unique: true })
        .limit(2)
        .after(cursor);
      const page = await pq.execute(sqlite);
      for (const r of page.rows) idsFirst.push(r.id);
      if (!page.hasMore) break;
      cursor = page.nextCursor;
    }
    assert(
      idsFirst.join(",") === "7,6,5,4,3,2,1",
      "mixed ASC NULLS FIRST + id DESC: " + idsFirst.join(","),
    );

    // score DESC NULLS FIRST, id ASC:
    // (null,6), (null,7), (100,1), (100,2), (50,3), (50,4), (20,5)
    let idsDescFirst: i64[] = [];
    cursor = null;
    while (true) {
      const pq = db
        .selectFrom("item")
        .select(["id", "score"])
        .orderBy("score", "desc", { nulls: "first" })
        .orderBy("id", "asc", { unique: true })
        .limit(2)
        .after(cursor);
      const page = await pq.execute(sqlite);
      for (const r of page.rows) idsDescFirst.push(r.id);
      if (!page.hasMore) break;
      cursor = page.nextCursor;
    }
    assert(
      idsDescFirst.join(",") === "6,7,1,2,3,4,5",
      "mixed DESC NULLS FIRST + id ASC: " + idsDescFirst.join(","),
    );
    await sqlite.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("no skipped or repeated rows when rows are inserted or deleted before cursor", async () => {
  try {
    const sqlite = await seedItems();
    const db = new Kysely<DB>({ dialect: "sqlite", cursorSecret: SECRET });

    // Page 1: score DESC NULLS LAST, id ASC -> (100,1), (100,2)
    const q1 = db
      .selectFrom("item")
      .select(["id", "score"])
      .orderBy("score", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(null);
    const p1 = await q1.execute(sqlite);
    assert(p1.rows.length === 2, "page 1 has 2 rows");
    assert(p1.rows[0]!.id === 1 && p1.rows[1]!.id === 2, "page 1 is ids 1,2");
    assert(p1.hasMore && p1.nextCursor !== null, "page 1 hasMore");

    // Insert two higher-ranked rows BEFORE the cursor (offset would repeat id=2 and id=1!).
    await sqlite.run(
      "insert into item (id, score, title, active) values (100, 999, 'new1', 1)",
    );
    await sqlite.run(
      "insert into item (id, score, title, active) values (101, 500, 'new2', 1)",
    );

    // Page 2 must resume cleanly at id=3,4 with zero repeats and zero skips.
    const q2 = db
      .selectFrom("item")
      .select(["id", "score"])
      .orderBy("score", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(p1.nextCursor);
    const p2 = await q2.execute(sqlite);
    assert(p2.rows.length === 2, "page 2 has 2 rows");
    assert(p2.rows[0]!.id === 3 && p2.rows[1]!.id === 4, "page 2 is ids 3,4");

    // Delete an already-seen row before the cursor (offset would skip id=5!).
    await sqlite.run("delete from item where id = 1");

    const q3 = db
      .selectFrom("item")
      .select(["id", "score"])
      .orderBy("score", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(p2.nextCursor);
    const p3 = await q3.execute(sqlite);
    assert(p3.rows.length === 2, "page 3 has 2 rows");
    assert(p3.rows[0]!.id === 5 && p3.rows[1]!.id === 6, "page 3 is ids 5,6");

    const q4 = db
      .selectFrom("item")
      .select(["id", "score"])
      .orderBy("score", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(p3.nextCursor);
    const p4 = await q4.execute(sqlite);
    assert(p4.rows.length === 1 && p4.rows[0]!.id === 7, "page 4 is id 7");
    assert(!p4.hasMore && p4.nextCursor === null, "page 4 is final");
    await sqlite.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("where filter, exact-multiple page size, empty result, and qualified join columns", async () => {
  try {
    const sqlite = await seedItems();
    const db = new Kysely<DB>({ dialect: "sqlite", cursorSecret: SECRET });

    // Active rows: ids 1,2,3,5,6,7 (6 rows, exact multiple of limit 3)
    const q1 = db
      .selectFrom("item")
      .select(["id", "score"])
      .where("active", "=", 1)
      .orderBy("score", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(3)
      .after(null);
    const p1 = await q1.execute(sqlite);
    assert(p1.rows.length === 3 && p1.hasMore && p1.nextCursor !== null, "p1");

    const q2 = db
      .selectFrom("item")
      .select(["id", "score"])
      .where("active", "=", 1)
      .orderBy("score", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(3)
      .after(p1.nextCursor);
    const p2 = await q2.execute(sqlite);
    assert(p2.rows.length === 3, "p2 has 3 rows");
    assert(!p2.hasMore && p2.nextCursor === null, "exact multiple ends cleanly");
    assert(
      p2.rows.map((r) => r.id).join(",") === "5,6,7",
      "p2 ids are 5,6,7",
    );

    // Empty result
    const qEmpty = db
      .selectFrom("item")
      .select(["id"])
      .where("active", "=", 99)
      .orderBy("id", "asc", { unique: true })
      .limit(5)
      .after(null);
    const empty = await qEmpty.execute(sqlite);
    assert(
      empty.rows.length === 0 && !empty.hasMore && empty.nextCursor === null,
      "empty page",
    );

    // Qualified column name with leftJoin
    const qj1 = db
      .selectFrom("item")
      .leftJoin("tag", "tag.itemId", "item.id")
      .select(["item.id", "tag.label"])
      .orderBy("item.id", "asc", { unique: true })
      .limit(2)
      .after(null);
    const j1 = await qj1.execute(sqlite);
    assert(
      j1.rows.length === 2 && j1.hasMore && j1.nextCursor !== null,
      "join p1",
    );
    const qj2 = db
      .selectFrom("item")
      .leftJoin("tag", "tag.itemId", "item.id")
      .select(["item.id", "tag.label"])
      .orderBy("item.id", "asc", { unique: true })
      .limit(2)
      .after(j1.nextCursor);
    const j2 = await qj2.execute(sqlite);
    assert(j2.rows[0]!.id === 3 && j2.rows[0]!.label === "mid", "join p2");
    await sqlite.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("Postgres and SQLite SQL generation parity for mixed directions and NULLs", () => {
  try {
    const pg = new Kysely<DB>({ dialect: "postgres", cursorSecret: SECRET });
    const lite = new Kysely<DB>({ dialect: "sqlite", cursorSecret: SECRET });

    // Mint cursor on Postgres and inspect SQL for both dialects with non-null key
    const pgFirst = pg
      .selectFrom("item")
      .select(["id", "score"])
      .where("active", "=", 1)
      .orderBy("score", "desc", { nulls: "last" })
      .orderBy("id", "asc", { unique: true })
      .limit(10)
      .after(null);
    assert(
      pgFirst.sql ===
        'select "id", "score" from "item" where "active" = $1 order by "score" desc nulls last, "id" asc nulls last limit $2',
      "pg first page sql: " + pgFirst.sql,
    );
    assert(pgFirst.parameters.length === 2, "pg first page has 2 params");

    const cursorNonNull = pgFirst.cursorFor({ id: 2, score: 100 });
    const pgSecond = pg
      .selectFrom("item")
      .select(["id", "score"])
      .where("active", "=", 1)
      .orderBy("score", "desc", { nulls: "last" })
      .orderBy("id", "asc", { unique: true })
      .limit(10)
      .after(cursorNonNull);
    const liteSecond = lite
      .selectFrom("item")
      .select(["id", "score"])
      .where("active", "=", 1)
      .orderBy("score", "desc", { nulls: "last" })
      .orderBy("id", "asc", { unique: true })
      .limit(10)
      .after(cursorNonNull);

    assert(
      pgSecond.sql ===
        'select "id", "score" from "item" where ("active" = $1) and ((("score" < $2 or "score" is null) or ("score" = $3 and ("id" > $4 or "id" is null)))) order by "score" desc nulls last, "id" asc nulls last limit $5',
      "pg second sql: " + pgSecond.sql,
    );
    assert(
      liteSecond.sql ===
        'select "id", "score" from "item" where ("active" = ?) and ((("score" < ? or "score" is null) or ("score" = ? and ("id" > ? or "id" is null)))) order by "score" desc nulls last, "id" asc nulls last limit ?',
      "sqlite second sql: " + liteSecond.sql,
    );
    assert(
      pgSecond.parameters.length === 5 && liteSecond.parameters.length === 5,
      "both dialects have 5 parameters",
    );

    // NULL cursor value with NULLS LAST simplifies away impossible strict branch
    const cursorNullLast = pgFirst.cursorFor({ id: 6, score: null });
    const pgNullLast = pg
      .selectFrom("item")
      .select(["id", "score"])
      .where("active", "=", 1)
      .orderBy("score", "desc", { nulls: "last" })
      .orderBy("id", "asc", { unique: true })
      .limit(10)
      .after(cursorNullLast);
    assert(
      pgNullLast.sql ===
        'select "id", "score" from "item" where ("active" = $1) and (("score" is null and ("id" > $2 or "id" is null))) order by "score" desc nulls last, "id" asc nulls last limit $3',
      "pg null-last sql: " + pgNullLast.sql,
    );

    // NULL cursor value with NULLS FIRST emits `is not null` strict branch
    const pgFirstNullsFirst = pg
      .selectFrom("item")
      .select(["id", "score"])
      .orderBy("score", "asc", { nulls: "first" })
      .orderBy("id", "desc", { nulls: "first", unique: true })
      .limit(5)
      .after(null);
    const cursorNullFirst = pgFirstNullsFirst.cursorFor({ id: 7, score: null });
    const pgAfterNullFirst = pg
      .selectFrom("item")
      .select(["id", "score"])
      .orderBy("score", "asc", { nulls: "first" })
      .orderBy("id", "desc", { nulls: "first", unique: true })
      .limit(5)
      .after(cursorNullFirst);
    const liteAfterNullFirst = lite
      .selectFrom("item")
      .select(["id", "score"])
      .orderBy("score", "asc", { nulls: "first" })
      .orderBy("id", "desc", { nulls: "first", unique: true })
      .limit(5)
      .after(cursorNullFirst);
    assert(
      pgAfterNullFirst.sql ===
        'select "id", "score" from "item" where ("score" is not null or ("score" is null and "id" < $1)) order by "score" asc nulls first, "id" desc nulls first limit $2',
      "pg null-first sql: " + pgAfterNullFirst.sql,
    );
    assert(
      liteAfterNullFirst.sql ===
        'select "id", "score" from "item" where ("score" is not null or ("score" is null and "id" < ?)) order by "score" asc nulls first, "id" desc nulls first limit ?',
      "sqlite null-first sql: " + liteAfterNullFirst.sql,
    );
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("cursor tampering, wrong secret, malformed cursor, and ordering mismatch are refused", () => {
  try {
    const db = new Kysely<DB>({ dialect: "postgres", cursorSecret: SECRET });
    const base = db
      .selectFrom("item")
      .select(["id", "score", "title"])
      .orderBy("score", "desc", { nulls: "last" })
      .orderBy("id", "asc", { unique: true })
      .limit(5);

    const pq = base.after(null);
    const valid = pq.cursorFor({ id: 2, score: 100, title: "beta" });

    // Flip a character in the body -> signature error
    const dot = valid.indexOf(".");
    const body = valid.slice(0, dot);
    const sig = valid.slice(dot + 1);
    const flippedBody =
      (body[0] === "A" ? "B" : "A") + body.slice(1) + "." + sig;
    expectCursorError(() => {
      base.after(flippedBody);
    }, "signature");

    // Flip a character in the signature -> signature error
    const flippedSig =
      body + "." + (sig[0] === "A" ? "B" : "A") + sig.slice(1);
    expectCursorError(() => {
      base.after(flippedSig);
    }, "signature");

    // Verify with another secret -> signature error
    expectCursorError(() => {
      base.after(valid, { secret: OTHER_SECRET });
    }, "signature");

    // Malformed cursors -> malformed error
    expectCursorError(() => {
      base.after("");
    }, "malformed");
    expectCursorError(() => {
      base.after("no-dot-here");
    }, "malformed");
    expectCursorError(() => {
      base.after("abc.short");
    }, "malformed");

    // Different direction -> order error
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id", "score", "title"])
        .orderBy("score", "asc", { nulls: "last" })
        .orderBy("id", "asc", { unique: true })
        .limit(5)
        .after(valid);
    }, "order");

    // Different nulls order -> order error
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id", "score", "title"])
        .orderBy("score", "desc", { nulls: "first" })
        .orderBy("id", "asc", { unique: true })
        .limit(5)
        .after(valid);
    }, "order");

    // Different column -> order error
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id", "score", "title"])
        .orderBy("title", "desc", { nulls: "last" })
        .orderBy("id", "asc", { unique: true })
        .limit(5)
        .after(valid);
    }, "order");

    // Different table -> order error
    expectCursorError(() => {
      db.selectFrom("tag")
        .select(["id", "label"])
        .orderBy("label", "desc", { nulls: "last" })
        .orderBy("id", "asc", { unique: true })
        .limit(5)
        .after(valid);
    }, "order");
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("missing orderBy, unique tie-breaker, limit, offset conflict, and bad secret are refused", () => {
  try {
    const db = new Kysely<DB>({ dialect: "sqlite", cursorSecret: SECRET });

    // No orderBy
    expectCursorError(() => {
      db.selectFrom("item").select(["id"]).limit(5).after(null);
    }, "query");

    // orderBy without unique tie-breaker
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id", "score"])
        .orderBy("score", "desc")
        .orderBy("id", "asc")
        .limit(5)
        .after(null);
    }, "query");

    // Missing limit
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id"])
        .orderBy("id", "asc", { unique: true })
        .after(null);
    }, "query");

    // Non-positive limit
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id"])
        .orderBy("id", "asc", { unique: true })
        .limit(0)
        .after(null);
    }, "query");

    // Overflowing limit (i64::MAX cannot compute limit + 1)
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id"])
        .orderBy("id", "asc", { unique: true })
        .limit(9223372036854775807)
        .after(null);
    }, "query");

    // Combining offset() with after()
    expectCursorError(() => {
      db.selectFrom("item")
        .select(["id"])
        .orderBy("id", "asc", { unique: true })
        .limit(5)
        .offset(10)
        .after(null);
    }, "query");

    // Missing secret
    const noSecretDb = new Kysely<DB>({ dialect: "sqlite" });
    expectCursorError(() => {
      noSecretDb
        .selectFrom("item")
        .select(["id"])
        .orderBy("id", "asc", { unique: true })
        .limit(5)
        .after(null);
    }, "key");

    // Short secret (< 16 bytes)
    expectCursorError(() => {
      noSecretDb
        .selectFrom("item")
        .select(["id"])
        .orderBy("id", "asc", { unique: true })
        .limit(5)
        .after(null, { secret: "too-short" });
    }, "key");

    // Missing orderBy column in row when building cursor
    const pq = db
      .selectFrom("item")
      .select(["title"])
      .orderBy("id", "asc", { unique: true })
      .limit(5)
      .after(null);
    expectCursorError(() => {
      pq.cursorFor({ title: "alpha" });
    }, "query");
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("3-column mixed ordering, string keys, u8[] secret, compile/fromRows flow, and backwards-compatible compile", async () => {
  try {
    const sqlite = await seedItems();
    const keyBytes = new TextEncoder().encode(SECRET);
    const db = new Kysely<DB>({ dialect: "sqlite", cursorSecret: keyBytes });

    // Backwards-compatible compile() without after() does not inject nulls last.
    const plain = db
      .selectFrom("item")
      .select(["id", "title"])
      .orderBy("title", "desc")
      .limit(3)
      .compile();
    assert(
      plain.sql ===
        'select "id", "title" from "item" order by "title" desc limit ?',
      "plain compile sql: " + plain.sql,
    );

    // 3-column mixed ordering: active DESC, score ASC NULLS FIRST, title DESC, id ASC (unique)
    // Using compile() + sqlite.query() + fromRows() manual flow
    let seen: i64[] = [];
    let cursor: string | null = null;
    while (true) {
      const pq = db
        .selectFrom("item")
        .select(["id", "active", "score", "title"])
        .orderBy("active", "desc")
        .orderBy("score", "asc", { nulls: "first" })
        .orderBy("title", "desc")
        .orderBy("id", "asc", { unique: true })
        .limit(2)
        .after(cursor);
      const compiled = pq.compile();
      const raw = await sqlite.query<{
        id: i64;
        active: i64;
        score: i64 | null;
        title: string;
      }>(compiled.sql, compiled.parameters);
      const page = pq.fromRows(raw);
      for (const r of page.rows) seen.push(r.id);
      if (!page.hasMore) {
        assert(page.nextCursor === null, "final page nextCursor is null");
        break;
      }
      cursor = page.nextCursor;
    }
    // active=1: (null,zeta,6), (null,eta,7), (20,epsilon,5), (50,gamma,3), (100,beta,2), (100,alpha,1)
    // active=0: (50,delta,4)
    assert(
      seen.join(",") === "6,7,5,3,2,1,4",
      "3-column mixed order: " + seen.join(","),
    );

    // All-null cursor with NULLS LAST yields impossible predicate `1 = 0`
    const nullOnly = db
      .selectFrom("item")
      .select(["score"])
      .orderBy("score", "asc", { nulls: "last", unique: true })
      .limit(2)
      .after(null);
    const nullRow: { score: i64 | null } = { score: null };
    const nullCur = nullOnly.cursorFor(nullRow);
    const afterAllNull = db
      .selectFrom("item")
      .select(["score"])
      .orderBy("score", "asc", { nulls: "last", unique: true })
      .limit(2)
      .after(nullCur);
    assert(
      afterAllNull.sql ===
        'select "score" from "item" where 1 = 0 order by "score" asc nulls last limit ?',
      "all-null cursor sql: " + afterAllNull.sql,
    );
    await sqlite.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

type BigRow = {
  id: i64;
  weight: f64;
  token: u8[];
};
type BoolRow = {
  id: i64;
  flag: boolean;
};
type BigDB = { big: BigRow; flags: BoolRow };

test("64-bit i64 keys beyond 2^53 - 1, plus f64, boolean, and u8[] cursor keys", async () => {
  try {
    const sqlite = await Database.open(":memory:");
    await sqlite.run(
      "create table big (id integer primary key, weight real not null, token blob not null)",
    );
    // Consecutive 64-bit Snowflake-style IDs that would collide if rounded through f64!
    const ids: i64[] = [
      7234567890123456789,
      7234567890123456790,
      7234567890123456791,
      7234567890123456792,
    ];
    for (let i: usize = 0; i < ids.length; i++) {
      const b: u8[] = [1 as u8, (i as u8) + (10 as u8)];
      await sqlite.run(
        "insert into big (id, weight, token) values (?, ?, ?)",
        [ids[i]!, (i as f64) + 0.5, b],
      );
    }

    const db = new Kysely<BigDB>({ dialect: "sqlite", cursorSecret: SECRET });

    // Paginate 1 row at a time over consecutive >2^53 i64 IDs without skipping or repeating.
    let seenIds: string[] = [];
    let cursor: string | null = null;
    while (true) {
      const pq = db
        .selectFrom("big")
        .select(["id"])
        .orderBy("id", "asc", { unique: true })
        .limit(1)
        .after(cursor);
      const page = await pq.execute(sqlite);
      for (const r of page.rows) seenIds.push(String(r.id));
      if (!page.hasMore) break;
      cursor = page.nextCursor;
    }
    assert(
      seenIds.join(",") ===
        "7234567890123456789,7234567890123456790,7234567890123456791,7234567890123456792",
      "64-bit i64 pagination lost precision: " + seenIds.join(","),
    );

    // Paginate by f64 weight + u8[] token + i64 id in SQLite.
    let seenMixed: string[] = [];
    cursor = null;
    while (true) {
      const pq = db
        .selectFrom("big")
        .select(["id", "weight", "token"])
        .orderBy("weight", "desc")
        .orderBy("token", "asc")
        .orderBy("id", "asc", { unique: true })
        .limit(2)
        .after(cursor);
      const page = await pq.execute(sqlite);
      for (const r of page.rows) seenMixed.push(String(r.id));
      if (!page.hasMore) break;
      cursor = page.nextCursor;
    }
    assert(
      seenMixed.join(",") ===
        "7234567890123456792,7234567890123456791,7234567890123456790,7234567890123456789",
      "f64/u8[] cursor pagination: " + seenMixed.join(","),
    );

    // Verify boolean + 64-bit i64 cursor round-trip (Postgres dialect).
    const pg = new Kysely<BigDB>({ dialect: "postgres", cursorSecret: SECRET });
    const pgBoolFirst = pg
      .selectFrom("flags")
      .select(["id", "flag"])
      .orderBy("flag", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(null);
    const boolRow: BoolRow = { id: 7234567890123456789, flag: true };
    const boolCur = pgBoolFirst.cursorFor(boolRow);
    const pgBoolNext = pg
      .selectFrom("flags")
      .select(["id", "flag"])
      .orderBy("flag", "desc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(boolCur);
    assert(pgBoolNext.parameters.length === 4, "bool cursor has 4 params");
    assert(pgBoolNext.parameters[0] === true, "bool param 0 is true");
    assert(
      pgBoolNext.parameters[2] === 7234567890123456789,
      "i64 param 2 kept exact 64-bit value",
    );

    // Verify round-trip of valid f64 cursor values cleanly.
    const pqFloat = db
      .selectFrom("big")
      .select(["id", "weight"])
      .orderBy("weight", "asc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(null);
    const validFloat: { id: i64; weight: f64 } = {
      id: 7234567890123456789,
      weight: 1.5,
    };
    const floatCur = pqFloat.cursorFor(validFloat);
    const afterFloat = db
      .selectFrom("big")
      .select(["id", "weight"])
      .orderBy("weight", "asc")
      .orderBy("id", "asc", { unique: true })
      .limit(2)
      .after(floatCur);
    assert(afterFloat.parameters.length === 4, "float cursor has 4 params");

    await sqlite.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});
