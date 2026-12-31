// std:query: grouping, aggregates, distinct, OR conditions, onConflict, and returning
// across Postgres SQL generation and live SQLite execution.

// case: query_groupby_aggregates_postgres
// expect: select "dept", count(*) as "headcount", count(distinct "role") as "roles", sum("salary") as "total_salary", avg("salary") as "avg_salary", min("salary") as "min_salary", max("salary") as "max_salary" from "employee" where "active" = $1 group by "dept" having count(*) >= $2 and sum("salary") > $3 order by "total_salary" desc
// expect: [ 1, 2, 100 ]
// expect: select distinct "dept" from "employee" order by "dept" asc
// expect: select distinct on ("dept") "dept", "name" from "employee" order by "dept" asc, "salary" desc
import { Kysely } from "std:query";
type Employee = {
  id: i64;
  name: string;
  dept: string;
  role: string;
  salary: i64;
  active: i64;
};
type DB = { employee: Employee };
function main(): void throws TypeError {
  const pg = new Kysely<DB>({ dialect: "postgres" });
  const q = pg
    .selectFrom("employee")
    .select(["dept"])
    .selectCount("*", "headcount")
    .selectCountDistinct("role", "roles")
    .selectSum("salary", "total_salary")
    .selectAvg("salary", "avg_salary")
    .selectMin("salary", "min_salary")
    .selectMax("salary", "max_salary")
    .where("active", "=", 1)
    .groupBy(["dept"])
    .havingCount("*", ">=", 2)
    .havingSum("salary", ">", 100)
    .orderBy("total_salary", "desc")
    .compile();
  console.log(q.sql);
  console.log(q.parameters);

  const d = pg
    .selectFrom("employee")
    .distinct()
    .select(["dept"])
    .orderBy("dept", "asc")
    .compile();
  console.log(d.sql);

  const don = pg
    .selectFrom("employee")
    .distinctOn(["dept"])
    .select(["dept", "name"])
    .orderBy("dept", "asc")
    .orderBy("salary", "desc")
    .compile();
  console.log(don.sql);
}

// case: query_or_conditions_and_onconflict_postgres
// expect: select "id", "name" from "employee" where "active" = $1 and ("dept" = $2 or "salary" >= $3)
// expect: [ 1, 'eng', 200 ]
// expect: select "id", "name" from "employee" where "active" = $1 and ("dept" = $2 or "salary" >= $3)
// expect: [ 1, 'eng', 200 ]
// expect: select "id", "name" from "employee" where "active" = $1 and (("dept" = $2 and "role" = $3) or "salary" >= $4)
// expect: [ 1, 'eng', 'dev', 200 ]
// expect: select "id", "name" from "employee" where "dept" = $1 or "role" = $2
// expect: [ 'ops', "admin' OR 1=1 --" ]
// expect: insert into "employee" ("active", "dept", "id", "name", "role", "salary") values ($1, $2, $3, $4, $5, $6) on conflict ("id") do nothing returning "id", "name"
// expect: insert into "employee" ("active", "dept", "id", "name", "role", "salary") values ($1, $2, $3, $4, $5, $6) on conflict ("id") do update set "name" = $7, "salary" = $8 returning *
// expect: [ 1, 'eng', 1, 'Ann', 'lead', 150, 'Ann Updated', 175 ]
// expect: insert into "employee" ("active", "dept", "id", "name", "role", "salary") values ($1, $2, $3, $4, $5, $6) on conflict ("id") do update set "name" = excluded."name", "salary" = excluded."salary" returning "id"
// expect: update "employee" set "salary" = $1 where "dept" = $2 or "role" = $3 returning "id", "salary"
// expect: delete from "employee" where "active" = $1 returning *
import { Kysely } from "std:query";
type Employee = {
  id: i64;
  name: string;
  dept: string;
  role: string;
  salary: i64;
  active: i64;
};
type DB = { employee: Employee };
function main(): void throws TypeError {
  const pg = new Kysely<DB>({ dialect: "postgres" });

  const q1 = pg
    .selectFrom("employee")
    .select(["id", "name"])
    .where("active", "=", 1)
    .whereOr((eb) => eb.where("dept", "=", "eng").or("salary", ">=", 200))
    .compile();
  console.log(q1.sql);
  console.log(q1.parameters);

  const q1And = pg
    .selectFrom("employee")
    .select(["id", "name"])
    .where("active", "=", 1)
    .whereAnd((eb) => eb.where("dept", "=", "eng").or("salary", ">=", 200))
    .compile();
  console.log(q1And.sql);
  console.log(q1And.parameters);

  const q1Mixed = pg
    .selectFrom("employee")
    .select(["id", "name"])
    .where("active", "=", 1)
    .whereAnd((eb) =>
      eb
        .where("dept", "=", "eng")
        .where("role", "=", "dev")
        .or("salary", ">=", 200),
    )
    .compile();
  console.log(q1Mixed.sql);
  console.log(q1Mixed.parameters);

  const q2 = pg
    .selectFrom("employee")
    .select(["id", "name"])
    .where("dept", "=", "ops")
    .orWhere("role", "=", "admin' OR 1=1 --")
    .compile();
  console.log(q2.sql);
  console.log(q2.parameters);

  const insNothing = pg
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
    .returning(["id", "name"])
    .compile();
  console.log(insNothing.sql);

  const insUpdate = pg
    .insertInto("employee")
    .values({
      id: 1,
      name: "Ann",
      dept: "eng",
      role: "lead",
      salary: 150,
      active: 1,
    })
    .onConflict((oc) =>
      oc.column("id").doUpdateSet({ name: "Ann Updated", salary: 175 }),
    )
    .returningAll()
    .compile();
  console.log(insUpdate.sql);
  console.log(insUpdate.parameters);

  const insExcl = pg
    .insertInto("employee")
    .values({
      id: 1,
      name: "Ann",
      dept: "eng",
      role: "lead",
      salary: 150,
      active: 1,
    })
    .onConflict((oc) =>
      oc.columns(["id"]).doUpdateSetExcluded(["name", "salary"]),
    )
    .returning(["id"])
    .compile();
  console.log(insExcl.sql);

  const upd = pg
    .updateTable("employee")
    .set({ salary: 200 })
    .where("dept", "=", "eng")
    .orWhere("role", "=", "lead")
    .returning(["id", "salary"])
    .compile();
  console.log(upd.sql);

  const del = pg
    .deleteFrom("employee")
    .where("active", "=", 0)
    .returningAll()
    .compile();
  console.log(del.sql);
}

// case: query_sqlite_groupby_returning_live
// expect: eng 3 2 450 150 100 200
// expect: sales 2 2 220 110 100 120
// expect: distinct:eng,ops,sales
// expect: or:Ann,Bo,Dan
// expect: insert_ret:6:Fay
// expect: conflict_nothing:null
// expect: conflict_update:6:Fay2:180
// expect: conflict_excl:6:Fay3:185
// expect: update_ret:6:190
// expect: delete_ret:6:Fay3
// expect: empty_throw:ok
// expect: distinctOn_sqlite:ok
import { Kysely } from "std:query";
import { Database, SqliteError } from "std:sqlite";
import { DatabaseError, RowError } from "std:db";
type Employee = {
  id: i64;
  name: string;
  dept: string;
  role: string;
  salary: i64;
  active: i64;
};
type DB = { employee: Employee };
async function main(): Promise<void> throws
  SqliteError | DatabaseError | IoError | RowError | TypeError {
  const sqlite = await Database.open(":memory:");
  await sqlite.run(
    "create table employee (id integer primary key, name text not null, dept text not null, role text not null, salary integer not null, active integer not null)",
  );
  const db = new Kysely<DB>({ dialect: "sqlite" });
  const seed = db
    .insertInto("employee")
    .values({
      id: 1,
      name: "Ann",
      dept: "eng",
      role: "dev",
      salary: 100,
      active: 1,
    })
    .values({
      id: 2,
      name: "Bo",
      dept: "eng",
      role: "dev",
      salary: 150,
      active: 1,
    })
    .values({
      id: 3,
      name: "Cy",
      dept: "eng",
      role: "lead",
      salary: 200,
      active: 1,
    })
    .values({
      id: 4,
      name: "Dan",
      dept: "sales",
      role: "rep",
      salary: 100,
      active: 1,
    })
    .values({
      id: 5,
      name: "Eve",
      dept: "sales",
      role: "lead",
      salary: 120,
      active: 1,
    })
    .values({
      id: 9,
      name: "Gus",
      dept: "ops",
      role: "rep",
      salary: 80,
      active: 0,
    });
  await seed.execute(sqlite);

  // groupBy + aggregates + having + orderBy alias
  const groupedQ = db
    .selectFrom("employee")
    .select(["dept"])
    .selectFn((eb) => eb.fn.countAll().as("headcount"))
    .selectFn((eb) => eb.fn.count("role").distinct().as("roles"))
    .selectSum("salary", "total")
    .selectAvg("salary", "avgSal")
    .selectMin("salary", "minSal")
    .selectMax("salary", "maxSal")
    .where("active", "=", 1)
    .groupBy(["dept"])
    .havingFn((eb) => eb.fn.countAll(), ">=", 2)
    .havingSum("salary", ">", 200)
    .orderBy("total", "desc");
  const grouped = await groupedQ.execute(sqlite);
  for (const r of grouped) {
    console.log(
      r.dept,
      r.headcount,
      r.roles,
      r.total,
      r.avgSal,
      r.minSal,
      r.maxSal,
    );
  }

  // distinct
  const deptsQ = db
    .selectFrom("employee")
    .distinct()
    .select(["dept"])
    .orderBy("dept", "asc");
  const depts = await deptsQ.execute(sqlite);
  console.log("distinct:" + depts.map((r) => r.dept).join(","));

  // grouped OR condition
  const matchedQ = db
    .selectFrom("employee")
    .select(["name"])
    .where("active", "=", 1)
    .whereOr((eb) => eb.where("role", "=", "dev").or("name", "=", "Dan"))
    .orderBy("id", "asc");
  const matched = await matchedQ.execute(sqlite);
  console.log("or:" + matched.map((r) => r.name).join(","));

  // insert + returning
  const insQ = db
    .insertInto("employee")
    .values({
      id: 6,
      name: "Fay",
      dept: "ops",
      role: "lead",
      salary: 160,
      active: 1,
    })
    .returning(["id", "name"]);
  const inserted = await insQ.executeTakeFirstOrThrow(sqlite);
  console.log("insert_ret:" + String(inserted.id) + ":" + inserted.name);

  // onConflict doNothing + returning (no row returned on conflict)
  const skipQ = db
    .insertInto("employee")
    .values({
      id: 6,
      name: "FayDup",
      dept: "ops",
      role: "lead",
      salary: 160,
      active: 1,
    })
    .onConflict((oc) => oc.column("id").doNothing())
    .returning(["id", "name"]);
  const skipped = await skipQ.executeTakeFirst(sqlite);
  console.log("conflict_nothing:" + (skipped === null ? "null" : skipped.name));

  // onConflict doUpdateSet + returningAll
  const upsertQ = db
    .insertInto("employee")
    .values({
      id: 6,
      name: "Fay2",
      dept: "ops",
      role: "lead",
      salary: 180,
      active: 1,
    })
    .onConflict((oc) =>
      oc.column("id").doUpdateSet({ name: "Fay2", salary: 180 }),
    )
    .returningAll();
  const upserted = await upsertQ.executeTakeFirstOrThrow(sqlite);
  console.log(
    "conflict_update:" +
      String(upserted.id) +
      ":" +
      upserted.name +
      ":" +
      String(upserted.salary),
  );

  // onConflict doUpdateSetExcluded + returning
  const upsertExclQ = db
    .insertInto("employee")
    .values({
      id: 6,
      name: "Fay3",
      dept: "ops",
      role: "lead",
      salary: 185,
      active: 1,
    })
    .onConflict((oc) => oc.column("id").doUpdateSetExcluded(["name", "salary"]))
    .returning(["id", "name", "salary"]);
  const upsertedExcl = await upsertExclQ.executeTakeFirstOrThrow(sqlite);
  console.log(
    "conflict_excl:" +
      String(upsertedExcl.id) +
      ":" +
      upsertedExcl.name +
      ":" +
      String(upsertedExcl.salary),
  );

  // update + returning
  const updQ = db
    .updateTable("employee")
    .set({ salary: 190 })
    .where("id", "=", 6)
    .returning(["id", "salary"]);
  const updated = await updQ.executeTakeFirstOrThrow(sqlite);
  console.log(
    "update_ret:" + String(updated.id) + ":" + String(updated.salary),
  );

  // delete + returningAll
  const delQ = db.deleteFrom("employee").where("id", "=", 6).returningAll();
  const deleted = await delQ.executeTakeFirstOrThrow(sqlite);
  console.log("delete_ret:" + String(deleted.id) + ":" + deleted.name);

  // executeTakeFirstOrThrow throws RowError on empty result
  let threwRow = false;
  try {
    const emptyQ = db
      .selectFrom("employee")
      .select(["id"])
      .where("id", "=", 999);
    await emptyQ.executeTakeFirstOrThrow(sqlite);
  } catch (e) {
    if (e instanceof RowError) threwRow = true;
  }
  console.log("empty_throw:" + (threwRow ? "ok" : "fail"));

  // distinctOn throws TypeError on sqlite
  let threwDistinctOn = false;
  try {
    db.selectFrom("employee").distinctOn(["dept"]).select(["dept"]).compile();
  } catch (e) {
    if (e instanceof TypeError) threwDistinctOn = true;
  }
  console.log("distinctOn_sqlite:" + (threwDistinctOn ? "ok" : "fail"));
}

// case: query_groupby_unlisted_column_error
// error: selected non-aggregated columns must appear in groupBy
import { Kysely } from "std:query";
type Employee = { id: i64; name: string; dept: string; salary: i64 };
type DB = { employee: Employee };
function main() {
  const db = new Kysely<DB>({ dialect: "postgres" });
  console.log(
    db
      .selectFrom("employee")
      .select(["dept", "name"])
      .selectCount("id", "n")
      .groupBy(["dept"])
      .compile().sql,
  );
}
