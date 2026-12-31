// std:query MySQL dialect and std:mysql MysqlQueue: backtick quoting, upsert translation,
// RETURNING/distinctOn refusal, inserted ids, and job queue lifecycle over MySQL wire protocol.

// case: query_mysql_sql_generation
// expect: select `dept`, count(*) as `headcount`, count(distinct `role`) as `roles`, sum(`salary`) as `total_salary`, avg(`salary`) as `avg_salary`, min(`salary`) as `min_salary`, max(`salary`) as `max_salary` from `employee` where `active` = ? and (`dept` = ? or `salary` >= ?) group by `dept` having count(*) >= ? and sum(`salary`) > ? order by `total_salary` desc limit ? offset ?
// expect: [1,"eng",200,2,100,10,5]
// expect: select `weird``col`, `team`.`team``name` from `my``table` inner join `team` on `team`.`id` = `my``table`.`team_id` where `weird``col` = ? order by `weird``col` is null asc, `weird``col` asc
// expect: [ "x' OR 1=1 --" ]
// expect: insert ignore into `employee` (`active`, `dept`, `id`, `name`, `role`, `salary`) values (?, ?, ?, ?, ?, ?)
// expect: insert ignore into `employee` (`active`, `dept`, `id`, `name`, `role`, `salary`) values (?, ?, ?, ?, ?, ?)
// expect: insert into `employee` (`active`, `dept`, `id`, `name`, `role`, `salary`) values (?, ?, ?, ?, ?, ?) on duplicate key update `name` = ?, `salary` = ?
// expect: [ 1, 'eng', 1, 'Ann', 'lead', 150, 'Ann Updated', 175 ]
// expect: insert into `employee` (`active`, `dept`, `id`, `name`, `role`, `salary`) values (?, ?, ?, ?, ?, ?) on duplicate key update `name` = values(`name`), `salary` = values(`salary`)
// expect: update `employee` set `salary` = ? where `dept` = ? or `role` = ?
// expect: delete from `employee` where `active` = ?
// expect: distinctOn_mysql:TypeError
// expect: returning_insert:TypeError
// expect: returning_update:TypeError
// expect: returning_delete:TypeError
// expect: returningAll_insert:TypeError
import { Kysely } from "std:query";

type Employee = {
  id: i64;
  name: string;
  dept: string;
  role: string;
  salary: i64;
  active: i64;
};

type WeirdTable = {
  "weird`col": string;
  team_id: i64;
};

type Team = {
  id: i64;
  "team`name": string;
};

type DB = {
  employee: Employee;
  "my`table": WeirdTable;
  team: Team;
};

function main(): void throws TypeError {
  const mysql = new Kysely<DB>({ dialect: "mysql" });

  const grouped = mysql
    .selectFrom("employee")
    .select(["dept"])
    .selectCount("*", "headcount")
    .selectCountDistinct("role", "roles")
    .selectSum("salary", "total_salary")
    .selectAvg("salary", "avg_salary")
    .selectMin("salary", "min_salary")
    .selectMax("salary", "max_salary")
    .where("active", "=", 1)
    .whereOr((eb) => eb.where("dept", "=", "eng").or("salary", ">=", 200))
    .groupBy(["dept"])
    .havingCount("*", ">=", 2)
    .havingSum("salary", ">", 100)
    .orderBy("total_salary", "desc")
    .limit(10)
    .offset(5)
    .compile();
  console.log(grouped.sql);
  console.log(JSON.stringify(grouped.parameters));

  const escaped = mysql
    .selectFrom("my`table")
    .innerJoin("team", "team.id", "my`table.team_id")
    .select(["weird`col", "team.team`name"])
    .where("weird`col", "=", "x' OR 1=1 --")
    .orderBy("weird`col", "asc", { nulls: "last" })
    .compile();
  console.log(escaped.sql);
  console.log(escaped.parameters);

  const insIgnoreWithTarget = mysql
    .insertInto("employee")
    .values({
      id: 1,
      name: "Ann",
      dept: "eng",
      role: "lead",
      salary: 150,
      active: 1,
    })
    .onConflict((oc) => oc.column("id").doNothing())
    .compile();
  console.log(insIgnoreWithTarget.sql);

  const insIgnoreNoTarget = mysql
    .insertInto("employee")
    .values({
      id: 1,
      name: "Ann",
      dept: "eng",
      role: "lead",
      salary: 150,
      active: 1,
    })
    .onConflict((oc) => oc.doNothing())
    .compile();
  console.log(insIgnoreNoTarget.sql);

  const insUpsertVals = mysql
    .insertInto("employee")
    .values({
      id: 1,
      name: "Ann",
      dept: "eng",
      role: "lead",
      salary: 150,
      active: 1,
    })
    .onConflict((oc) => oc.doUpdateSet({ name: "Ann Updated", salary: 175 }))
    .compile();
  console.log(insUpsertVals.sql);
  console.log(insUpsertVals.parameters);

  const insUpsertExcl = mysql
    .insertInto("employee")
    .values({
      id: 1,
      name: "Ann",
      dept: "eng",
      role: "lead",
      salary: 150,
      active: 1,
    })
    .onConflict((oc) => oc.column("id").doUpdateSetExcluded(["name", "salary"]))
    .compile();
  console.log(insUpsertExcl.sql);

  const upd = mysql
    .updateTable("employee")
    .set({ salary: 200 })
    .where("dept", "=", "eng")
    .orWhere("role", "=", "lead")
    .compile();
  console.log(upd.sql);

  const del = mysql.deleteFrom("employee").where("active", "=", 0).compile();
  console.log(del.sql);

  try {
    mysql
      .selectFrom("employee")
      .distinctOn(["dept"])
      .select(["dept"])
      .compile();
    console.log("distinctOn_mysql:fail");
  } catch (e) {
    console.log("distinctOn_mysql:" + e.name);
  }

  try {
    mysql
      .insertInto("employee")
      .values({
        id: 1,
        name: "Ann",
        dept: "eng",
        role: "lead",
        salary: 150,
        active: 1,
      })
      .returning(["id"])
      .compile();
    console.log("returning_insert:fail");
  } catch (e) {
    console.log("returning_insert:" + e.name);
  }

  try {
    mysql
      .updateTable("employee")
      .set({ salary: 200 })
      .where("id", "=", 1)
      .returning(["id"])
      .compile();
    console.log("returning_update:fail");
  } catch (e) {
    console.log("returning_update:" + e.name);
  }

  try {
    mysql
      .deleteFrom("employee")
      .where("id", "=", 1)
      .returning(["id"])
      .compile();
    console.log("returning_delete:fail");
  } catch (e) {
    console.log("returning_delete:" + e.name);
  }

  try {
    mysql
      .insertInto("employee")
      .values({
        id: 1,
        name: "Ann",
        dept: "eng",
        role: "lead",
        salary: 150,
        active: 1,
      })
      .returningAll()
      .compile();
    console.log("returningAll_insert:fail");
  } catch (e) {
    console.log("returningAll_insert:" + e.name);
  }
}

// case: mysql_queue_and_insert_id_wire
// expect: runQuery:1:101
// expect: executeInsertId:102
// expect: priority:urgent,high,def,low
// expect: unique_dedup:true
// expect: unique_other_queue:true
// expect: unique_after_complete:true
// expect: skip_locked_seen:true
// expect: retry_then_dead:1:boom1:2:boom2
// expect: revived:true:revive-me
// expect: repeat_dedup:true
// expect: repeat_next_scheduled:true
// expect: unrepeat:1
// expect: closed:ok
import { sha256 } from "std:crypto";
import { Kysely } from "std:query";
import { MysqlError, MysqlQueue, Pool, RowError } from "std:mysql";
import { DatabaseError, RowError as DbRowError } from "std:db";

const PASSWORD = "secret";

function le(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = 0; i < width; i++) out.push(((n >> (8 * i)) & 255) as u8);
  return out;
}

function getLe(b: Ref<u8[]>, at: i64, width: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = width - 1; i >= 0; i--)
    n = (n << 8) | (b[(at + i) as usize] as i64);
  return n;
}

function add(out: Mut<u8[]>, more: Ref<u8[]>) {
  for (const b of more) out.push(b);
}

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function putLenenc(out: Mut<u8[]>, n: i64) {
  if (n < 251) out.push(n as u8);
  else if (n < 65536) {
    out.push(0xfc);
    add(out, le(n, 2));
  } else if (n < 16777216) {
    out.push(0xfd);
    add(out, le(n, 3));
  } else {
    out.push(0xfe);
    add(out, le(n, 8));
  }
}

function getLenenc(b: Ref<u8[]>, at: i64): [i64, i64] {
  const first = b[at as usize] as i64;
  if (first < 0xfb) return [first, at + 1];
  const width: i64 = first === 0xfc ? 2 : first === 0xfd ? 3 : 8;
  return [getLe(b, at + 1, width), at + 1 + width];
}

function lenenc(bytes: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  putLenenc(out, bytes.length as i64);
  add(out, bytes);
  return out;
}

function text(s: string): u8[] {
  return lenenc(new TextEncoder().encode(s));
}

function xor(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < a.length; i++) out.push(a[i] ^ b[i]);
  return out;
}

function joined(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out = a.clone();
  add(out, b);
  return out;
}

function cachingSha2(salt: Ref<u8[]>): u8[] {
  const stage1 = sha256(PASSWORD);
  return xor(stage1, sha256(joined(sha256(stage1.clone()), salt)));
}

function ok(affected: i64, insertId: i64, status: i64): u8[] {
  let out: u8[] = [0];
  putLenenc(out, affected);
  putLenenc(out, insertId);
  add(out, le(status, 2));
  add(out, le(0, 2));
  return out;
}

function eof(status: i64): u8[] {
  let out: u8[] = [0xfe, 0, 0];
  add(out, le(status, 2));
  return out;
}

function column(
  name: string,
  type: i64,
  flags: i64,
  charset: i64,
  length: i64,
): u8[] {
  let out = text("def");
  add(out, text("app"));
  add(out, text("fish_jobs"));
  add(out, text("fish_jobs"));
  add(out, text(name));
  add(out, text(name));
  out.push(0x0c);
  add(out, le(charset, 2));
  add(out, le(length, 4));
  out.push(type as u8);
  add(out, le(flags, 2));
  out.push(0);
  add(out, le(0, 2));
  return out;
}

type ParamVal =
  { kind: "null" } | { kind: "int"; v: i64 } | { kind: "str"; v: string };

function decodeParams(p: Ref<u8[]>, count: i64): ParamVal[] {
  let out: ParamVal[] = [];
  if (count === 0) return out;
  const bitmap = (count + 7) / 8;
  const types = 10 + bitmap + 1;
  let at = types + 2 * count;
  for (let i: i64 = 0; i < count; i++) {
    if ((((p[(10 + i / 8) as usize] as i64) >> (i % 8)) & 1) === 1) {
      out.push({ kind: "null" });
      continue;
    }
    const t = p[(types + 2 * i) as usize] as i64;
    if (t === 8) {
      out.push({ kind: "int", v: getLe(p, at, 8) });
      at += 8;
    } else if (t === 1) {
      out.push({ kind: "int", v: p[at as usize] as i64 });
      at += 1;
    } else {
      const [len, start] = getLenenc(p, at);
      const s = new TextDecoder().decode(p.slice(start, start + len));
      out.push({ kind: "str", v: s });
      at = start + len;
    }
  }
  return out;
}

function pStr(params: Ref<ParamVal[]>, idx: usize): string {
  const v = params[idx]!.clone();
  return v.kind === "str" ? v.v.clone() : "";
}

function pStrOrNull(params: Ref<ParamVal[]>, idx: usize): string | null {
  const v = params[idx]!.clone();
  return v.kind === "str" ? v.v.clone() : null;
}

function pInt(params: Ref<ParamVal[]>, idx: usize): i64 {
  const v = params[idx]!.clone();
  return v.kind === "int" ? v.v : 0;
}

function countPlaceholders(sql: Ref<string>): i64 {
  let n: i64 = 0;
  for (const c of sql) {
    if (c === "?") n += 1;
  }
  return n;
}

type StoredJob = {
  id: i64;
  queue: string;
  payload: string;
  state: string;
  attempts: i64;
  maxAttempts: i64;
  runAt: i64;
  claim: string | null;
  lastError: string | null;
  priority: i64;
  uniqueKey: string | null;
  cron: string | null;
  tz: string | null;
  repeatKey: string | null;
};

type ServerState = {
  jobs: StoredJob[];
  nextJobId: i64;
  nextItemId: i64;
  lastInsertId: i64;
  sawSkipLocked: boolean;
};

function binRow(cols: (i64 | string | null)[]): u8[] {
  const count = cols.length as i64;
  const bitmapLen = (count + 9) / 8;
  let bitmap: u8[] = new Array(bitmapLen).fill(0 as u8);
  let body: u8[] = [];
  for (let i: i64 = 0; i < count; i++) {
    const val = cols[i as usize];
    if (val === null) {
      const bit = i + 2;
      bitmap[(bit / 8) as usize] =
        bitmap[(bit / 8) as usize] | (((1 as i64) << (bit % 8)) as u8);
    } else if (typeof val === "number") {
      add(body, le(val, 8));
    } else {
      add(body, text(val));
    }
  }
  let out: u8[] = [0];
  add(out, bitmap);
  add(out, body);
  return out;
}

class Session {
  conn: TcpStream;
  buffer: u8[] = [];
  seq: i64 = 0;
  inTransaction: boolean = false;
  constructor(conn: TcpStream) {
    this.conn = conn;
  }

  status(this: Ref<this>): i64 {
    return this.inTransaction ? 3 : 2;
  }

  async next(
    this: Mut<this>,
  ): Promise<u8[] | null> throws IoError | AbortError {
    while (
      (this.buffer.length as i64) < 4 ||
      (this.buffer.length as i64) < 4 + getLe(this.buffer, 0, 3)
    ) {
      const got = await this.conn.read(65536);
      if (got.length === 0) return null;
      add(this.buffer, got);
    }
    const length = getLe(this.buffer, 0, 3);
    this.seq = (this.buffer[3] as i64) + 1;
    const payload = this.buffer.slice(4, 4 + length);
    this.buffer.splice(0, 4 + length);
    return payload;
  }

  async send(
    this: Mut<this>,
    payloads: u8[][],
  ): Promise<void> throws IoError | AbortError {
    let out: u8[] = [];
    for (const p of payloads) {
      add(out, le(p.length as i64, 3));
      out.push(this.seq as u8);
      this.seq += 1;
      add(out, p);
    }
    await this.conn.write(out);
  }
}

async function login(
  s: Mut<Session>,
): Promise<boolean> throws IoError | AbortError {
  let hello: u8[] = [10];
  add(hello, cstring("8.0.36-queue-fake"));
  add(hello, le(1, 4));
  const salt: u8[] = [
    10, 47, 74, 111, 75, 73, 34, 48, 88, 76, 114, 74, 37, 13, 3, 80, 82, 2, 23,
    21,
  ];
  add(hello, salt.slice(0, 8));
  hello.push(0);
  const caps: i64 =
    1 |
    2 |
    4 |
    8 |
    0x200 |
    0x2000 |
    0x8000 |
    0x10000 |
    0x20000 |
    0x40000 |
    0x80000 |
    0x200000;
  add(hello, le(caps & 0xffff, 2));
  hello.push(45);
  add(hello, le(2, 2));
  add(hello, le(caps >> 16, 2));
  hello.push(21);
  for (let i = 0; i < 10; i++) hello.push(0);
  add(hello, salt.slice(8, 20));
  hello.push(0);
  add(hello, cstring("caching_sha2_password"));
  s.seq = 0;
  await s.send([hello]);
  const response = await s.next();
  if (response === null) return false;
  let at: i64 = 32;
  while (response[at as usize] !== 0) at++;
  at += 1;
  const n = response[at as usize] as i64;
  const token = response.slice(at + 1, at + 1 + n);
  if (token.toHex() !== cachingSha2(salt).toHex()) return false;
  await s.send([[1, 3]]);
  await s.send([ok(0, 0, 2)]);
  return true;
}

function sendRows(colDefs: u8[][], dataRows: u8[][], status: i64): u8[][] {
  let replies: u8[][] = [[colDefs.length as u8]];
  for (const c of colDefs) replies.push(c.clone());
  replies.push(eof(status));
  for (const r of dataRows) replies.push(r.clone());
  replies.push(eof(status));
  return replies;
}

async function serving(
  session: Session,
  store: shared<ServerState>,
): Promise<void> {
  let s = session;
  try {
    const allowed = await login(s);
    if (!allowed) return;
    let stmts: string[] = [];
    while (true) {
      const p = await s.next();
      if (p === null) return;
      const cmd = p[0];
      if (cmd === 0x01) return;
      if (cmd === 0x03) {
        const sql = new TextDecoder().decode(p.slice(1));
        if (sql === "BEGIN") s.inTransaction = true;
        else if (sql === "COMMIT" || sql === "ROLLBACK")
          s.inTransaction = false;
        await s.send([ok(0, 0, s.status())]);
        continue;
      }
      if (cmd === 0x16) {
        const sql = new TextDecoder().decode(p.slice(1));
        stmts.push(sql.clone());
        const takes = countPlaceholders(sql);
        let first: u8[] = [0];
        add(first, le(stmts.length as i64, 4));
        add(first, le(0, 2));
        add(first, le(takes, 2));
        first.push(0);
        add(first, le(0, 2));
        let replies: u8[][] = [first];
        if (takes > 0) {
          for (let i: i64 = 0; i < takes; i++)
            replies.push(column("?", 253, 0, 63, 0));
          replies.push(eof(2));
        }
        await s.send(replies);
        continue;
      }
      if (cmd === 0x17) {
        const stmtId = getLe(p, 1, 4);
        const sql = stmts[(stmtId - 1) as usize].clone();
        const takes = countPlaceholders(sql);
        const params = decodeParams(p, takes);
        const status = s.status();

        if (sql.startsWith("insert into `items`")) {
          const id = store.update((st) => {
            const next = st.nextItemId;
            st.nextItemId += 1;
            st.lastInsertId = next;
            return next;
          });
          await s.send([ok(1, id, status)]);
          continue;
        }

        if (sql === "select last_insert_id() as id") {
          const id = store.update((st) => st.lastInsertId);
          await s.send(
            sendRows([column("id", 8, 0, 63, 20)], [binRow([id])], status),
          );
          continue;
        }

        if (sql.startsWith("INSERT IGNORE INTO fish_jobs")) {
          const res: i64[] = store.update((st) => {
            const q = pStr(params, 0);
            const payload = pStr(params, 1);
            const maxAttempts = pInt(params, 2);
            const runAt = pInt(params, 3);
            const priority = pInt(params, 4);
            const uniqueKey = pStrOrNull(params, 5);
            const cron = pStrOrNull(params, 6);
            const tz = pStrOrNull(params, 7);
            const repeatKey = pStrOrNull(params, 8);
            if (uniqueKey !== null) {
              for (const j of st.jobs) {
                if (
                  j.queue === q &&
                  j.state === "ready" &&
                  j.uniqueKey !== null &&
                  j.uniqueKey === uniqueKey
                ) {
                  return [0, 0];
                }
              }
            }
            const id = st.nextJobId;
            st.nextJobId += 1;
            st.jobs.push({
              id,
              queue: q,
              payload,
              state: "ready",
              attempts: 0,
              maxAttempts,
              runAt,
              claim: null,
              lastError: null,
              priority,
              uniqueKey,
              cron,
              tz,
              repeatKey,
            });
            return [1, id];
          });
          await s.send([ok(res[0], res[1], status)]);
          continue;
        }

        if (
          sql.startsWith(
            "SELECT id FROM fish_jobs WHERE queue = ? AND unique_key = ?",
          )
        ) {
          const found = store.update((st) => {
            const q = pStr(params, 0);
            const uk = pStr(params, 1);
            for (const j of st.jobs) {
              if (
                j.queue === q &&
                j.state === "ready" &&
                j.uniqueKey !== null &&
                j.uniqueKey === uk
              ) {
                return j.id;
              }
            }
            return -1;
          });
          const rows: u8[][] = found >= 0 ? [binRow([found])] : [];
          await s.send(sendRows([column("id", 8, 0, 63, 20)], rows, status));
          continue;
        }

        if (
          sql.startsWith(
            "UPDATE fish_jobs SET state = 'dead', claim = NULL, last_error = ? WHERE queue = ?",
          )
        ) {
          const affected = store.update((st) => {
            const msg = pStr(params, 0);
            const q = pStr(params, 1);
            const now = pInt(params, 2);
            let n: i64 = 0;
            for (let i: usize = 0; i < st.jobs.length; i++) {
              let j = st.jobs[i]!.clone();
              if (
                j.queue === q &&
                j.state === "ready" &&
                j.attempts >= j.maxAttempts &&
                j.runAt <= now
              ) {
                j.state = "dead";
                j.claim = null;
                j.lastError = msg.clone();
                st.jobs[i] = j;
                n += 1;
              }
            }
            return n;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        if (sql.includes("FOR UPDATE SKIP LOCKED")) {
          const picked: StoredJob | null = store.update((st) => {
            st.sawSkipLocked = true;
            const q = pStr(params, 0);
            const now = pInt(params, 1);
            let bestIdx: i64 = -1;
            for (let i: i64 = 0; i < (st.jobs.length as i64); i++) {
              const j = st.jobs[i as usize]!.clone();
              if (
                j.queue !== q ||
                j.state !== "ready" ||
                j.attempts >= j.maxAttempts ||
                j.runAt > now
              )
                continue;
              if (bestIdx < 0) {
                bestIdx = i;
              } else {
                const b = st.jobs[bestIdx as usize]!.clone();
                if (
                  j.priority > b.priority ||
                  (j.priority === b.priority && j.runAt < b.runAt) ||
                  (j.priority === b.priority &&
                    j.runAt === b.runAt &&
                    j.id < b.id)
                ) {
                  bestIdx = i;
                }
              }
            }
            return bestIdx >= 0 ? st.jobs[bestIdx as usize]!.clone() : null;
          });
          const cols = [
            column("id", 8, 0, 63, 20),
            column("queue", 253, 0, 45, 255),
            column("payload", 253, 0, 45, 4000),
            column("attempts", 8, 0, 63, 20),
            column("maxAttempts", 8, 0, 63, 20),
            column("priority", 8, 0, 63, 20),
            column("uniqueKey", 253, 0, 45, 255),
            column("cron", 253, 0, 45, 255),
            column("tz", 253, 0, 45, 128),
            column("repeatKey", 253, 0, 45, 255),
          ];
          let rows: u8[][] = [];
          if (picked !== null) {
            rows.push(
              binRow([
                picked.id,
                picked.queue,
                picked.payload,
                picked.attempts,
                picked.maxAttempts,
                picked.priority,
                picked.uniqueKey,
                picked.cron,
                picked.tz,
                picked.repeatKey,
              ]),
            );
          }
          await s.send(sendRows(cols, rows, status));
          continue;
        }

        if (sql.startsWith("UPDATE fish_jobs SET attempts = attempts + 1")) {
          const affected = store.update((st) => {
            const newRunAt = pInt(params, 0);
            const claim = pStr(params, 1);
            const id = pInt(params, 2);
            for (let i: usize = 0; i < st.jobs.length; i++) {
              let j = st.jobs[i]!.clone();
              if (j.id === id) {
                j.attempts += 1;
                j.runAt = newRunAt;
                j.claim = claim.clone();
                st.jobs[i] = j;
                return 1;
              }
            }
            return 0;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        if (sql.startsWith("DELETE FROM fish_jobs WHERE id = ?")) {
          const affected = store.update((st) => {
            const id = pInt(params, 0);
            const attempts = pInt(params, 1);
            for (let i: usize = 0; i < st.jobs.length; i++) {
              const j = st.jobs[i]!.clone();
              if (
                j.id === id &&
                j.attempts === attempts &&
                j.state === "ready"
              ) {
                st.jobs.splice(i as i64, 1);
                return 1;
              }
            }
            return 0;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        if (
          sql.startsWith(
            "UPDATE fish_jobs SET state = 'dead', claim = NULL, last_error = ? WHERE id = ?",
          )
        ) {
          const affected = store.update((st) => {
            const errMsg = pStr(params, 0);
            const id = pInt(params, 1);
            const attempts = pInt(params, 2);
            for (let i: usize = 0; i < st.jobs.length; i++) {
              let j = st.jobs[i]!.clone();
              if (
                j.id === id &&
                j.attempts === attempts &&
                j.state === "ready"
              ) {
                j.state = "dead";
                j.claim = null;
                j.lastError = errMsg.clone();
                st.jobs[i] = j;
                return 1;
              }
            }
            return 0;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        if (
          sql.startsWith(
            "UPDATE fish_jobs SET run_at = ?, claim = NULL, last_error = ? WHERE id = ?",
          )
        ) {
          const affected = store.update((st) => {
            const due = pInt(params, 0);
            const errMsg = pStr(params, 1);
            const id = pInt(params, 2);
            const attempts = pInt(params, 3);
            for (let i: usize = 0; i < st.jobs.length; i++) {
              let j = st.jobs[i]!.clone();
              if (
                j.id === id &&
                j.attempts === attempts &&
                j.state === "ready"
              ) {
                j.runAt = due;
                j.claim = null;
                j.lastError = errMsg.clone();
                st.jobs[i] = j;
                return 1;
              }
            }
            return 0;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        if (
          sql.startsWith(
            "SELECT id, queue, payload, attempts, COALESCE(last_error, '') AS error FROM fish_jobs",
          )
        ) {
          const deadRows = store.update((st) => {
            const q = pStr(params, 0);
            let out: u8[][] = [];
            for (const j of st.jobs) {
              if (j.queue === q && j.state === "dead") {
                out.push(
                  binRow([
                    j.id,
                    j.queue.clone(),
                    j.payload.clone(),
                    j.attempts,
                    j.lastError ?? "",
                  ]),
                );
              }
            }
            return out;
          });
          const cols = [
            column("id", 8, 0, 63, 20),
            column("queue", 253, 0, 45, 255),
            column("payload", 253, 0, 45, 4000),
            column("attempts", 8, 0, 63, 20),
            column("error", 253, 0, 45, 4000),
          ];
          await s.send(sendRows(cols, deadRows, status));
          continue;
        }

        if (
          sql.startsWith("UPDATE fish_jobs SET state = 'ready', attempts = 0")
        ) {
          const affected = store.update((st) => {
            const now = pInt(params, 0);
            const id = pInt(params, 1);
            for (let i: usize = 0; i < st.jobs.length; i++) {
              let j = st.jobs[i]!.clone();
              if (j.id === id && j.state === "dead") {
                j.state = "ready";
                j.attempts = 0;
                j.runAt = now;
                j.claim = null;
                j.lastError = null;
                st.jobs[i] = j;
                return 1;
              }
            }
            return 0;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        if (
          sql.startsWith(
            "DELETE FROM fish_jobs WHERE queue = ? AND repeat_key = ?",
          )
        ) {
          const affected = store.update((st) => {
            const q = pStr(params, 0);
            const rk = pStr(params, 1);
            let n: i64 = 0;
            let kept: StoredJob[] = [];
            for (const j of st.jobs) {
              if (
                j.queue === q &&
                j.repeatKey !== null &&
                j.repeatKey === rk &&
                j.state === "ready" &&
                j.claim === null
              ) {
                n += 1;
              } else {
                kept.push(j.clone());
              }
            }
            st.jobs = kept;
            return n;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        if (sql.startsWith("UPDATE fish_jobs SET run_at = 0 WHERE id = ?")) {
          const affected = store.update((st) => {
            const id = pInt(params, 0);
            for (let i: usize = 0; i < st.jobs.length; i++) {
              let j = st.jobs[i]!.clone();
              if (j.id === id) {
                j.runAt = 0;
                st.jobs[i] = j;
                return 1;
              }
            }
            return 0;
          });
          await s.send([ok(affected, 0, status)]);
          continue;
        }

        await s.send([ok(0, 0, status)]);
      }
    }
  } catch (_e) {
    return;
  }
}

async function startMockMysql(
  store: shared<ServerState>,
): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(accepting(listener, store));
  return port;
}

async function accepting(
  listener: TcpListener,
  store: shared<ServerState>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(new Session(conn), store.clone()));
    } catch (_e) {
      return;
    }
  }
}

type ItemDB = { items: { id: i64; name: string } };

async function main(): Promise<void> throws
  | MysqlError
  | RowError
  | DatabaseError
  | DbRowError
  | IoError
  | AbortError
  | TypeError {
  const store = shared<ServerState>({
    jobs: [],
    nextJobId: 1,
    nextItemId: 101,
    lastInsertId: 0,
    sawSkipLocked: false,
  });
  const port = await startMockMysql(store.clone());
  const pool = await Pool.connect(
    "mysql://app:secret@127.0.0.1:" + String(port) + "/app?max=1",
  );

  // 1. std:query MySQL insert -> insertId via Pool.runQuery and executeInsertId
  const qb = new Kysely<ItemDB>({ dialect: "mysql" });
  const compiledIns = qb
    .insertInto("items")
    .values({ name: "alpha" })
    .compile();
  const runRes = await pool.runQuery(compiledIns);
  console.log(
    "runQuery:" + String(runRes.affectedRows) + ":" + String(runRes.insertId),
  );
  const ins2 = qb.insertInto("items").values({ name: "beta" });
  const id2 = await ins2.executeInsertId(pool);
  console.log("executeInsertId:" + String(id2));

  // 2. MysqlQueue priority ordering
  const queue = await MysqlQueue.open(pool.clone(), { backoff: 0 });
  await queue.enqueue("work", "low", { priority: -5 });
  await queue.enqueue("work", "def");
  await queue.enqueue("work", "high", { priority: 10 });
  let tx = await pool.begin();
  await queue.enqueue("work", "urgent", { tx: tx, priority: 20 });
  await tx.commit();

  let order: string[] = [];
  while (true) {
    const job = await queue.claim("work");
    if (job === null) break;
    order.push(job.payload.clone());
    await queue.complete(job);
  }
  console.log("priority:" + order.join(","));

  // 3. Unique key deduplication
  const u1 = await queue.enqueue("mail", "first", { uniqueKey: "order:42" });
  const uDup = await queue.enqueue("mail", "dup", { uniqueKey: "order:42" });
  console.log("unique_dedup:" + String(u1 === uDup));
  const uOther = await queue.enqueue("sms", "sms", { uniqueKey: "order:42" });
  console.log("unique_other_queue:" + String(uOther !== u1));
  const claimedMail = await queue.claim("mail");
  if (claimedMail !== null) await queue.complete(claimedMail);
  const uAfter = await queue.enqueue("mail", "second", {
    uniqueKey: "order:42",
  });
  console.log("unique_after_complete:" + String(uAfter !== u1));
  const c2 = await queue.claim("mail");
  if (c2 !== null) await queue.complete(c2);

  // Verify FOR UPDATE SKIP LOCKED was used
  const sawSkip = store.update((st) => st.sawSkipLocked);
  console.log("skip_locked_seen:" + String(sawSkip));

  // 4. Retry backoff + dead-lettering + retry revival
  const failId = await queue.enqueue("flaky", "revive-me", { maxAttempts: 2 });
  const a1 = await queue.claim("flaky");
  if (a1 !== null) await queue.fail(a1, "boom1");
  const a2 = await queue.claim("flaky");
  if (a2 !== null) await queue.fail(a2, "boom2");
  const deadJobs = await queue.dead("flaky");
  console.log(
    "retry_then_dead:" +
      String(a1 !== null ? a1.attempts : 0) +
      ":boom1:" +
      String(deadJobs.length === 1 ? deadJobs[0]!.attempts : 0) +
      ":" +
      (deadJobs.length === 1 ? deadJobs[0]!.error : "none"),
  );
  const revived = await queue.retry(failId);
  const revivedJob = await queue.claim("flaky");
  console.log(
    "revived:" +
      String(revived) +
      ":" +
      (revivedJob !== null ? revivedJob.payload : "null"),
  );
  if (revivedJob !== null) await queue.complete(revivedJob);

  // 5. Repeating cron jobs + unrepeat
  const r1 = await queue.repeat("reports", "nightly", "*/5 * * * *", {
    repeatKey: "nightly-report",
    tz: "UTC",
    priority: 7,
  });
  const rDup = await queue.enqueue("reports", "nightly", {
    cron: "*/5 * * * *",
    repeatKey: "nightly-report",
    tz: "UTC",
    priority: 7,
  });
  console.log("repeat_dedup:" + String(r1 === rDup));
  await pool.execute("UPDATE fish_jobs SET run_at = 0 WHERE id = ?", [r1]);
  const rClaimed = await queue.claim("reports");
  const reportCount = store.update((st) => {
    let n: i64 = 0;
    for (const j of st.jobs) {
      if (j.queue === "reports") n += 1;
    }
    return n;
  });
  console.log("repeat_next_scheduled:" + String(reportCount === 2));
  if (rClaimed !== null) await queue.complete(rClaimed);
  const removed = await queue.unrepeat("reports", "nightly-report");
  console.log("unrepeat:" + String(removed));

  await queue.close();
  console.log("closed:ok");
}
