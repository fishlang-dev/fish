// case: durable_records_then_replays
// expect: record 0 {"amount":3,"to":"ann"}
// expect: charging 3
// expect: record 1 300
// expect: emailing ann
// expect: record 2 null
// expect: finish
// expect: charged 300 to ann
// expect: emailing bob
// expect: record 2 null
// expect: finish
// expect: charged 500 to bob
import { Durable } from "std:durable";

type Kept = shared<{ steps: Lock<string[]> }>;

// A store for one run at a time, printing what it is asked to keep.
class Memory {
  kept: Kept;
  constructor(kept: Kept) {
    this.kept = kept;
  }
  async steps(_run: string): Promise<string[]> {
    return this.kept.steps.update((s) => s.clone());
  }
  async record(_run: string, step: i64, value: string): Promise<void> {
    console.log("record", step, value);
    this.kept.steps.update((s) => {
      s.push(value);
    });
  }
  async finish(_run: string): Promise<void> {
    console.log("finish");
  }
  async unfinished(): Promise<string[]> {
    return [];
  }
  async scheduleTimer(_run: string, _step: i64, wakeAt: i64): Promise<i64> {
    return wakeAt;
  }
  async completeTimer(_run: string, _step: i64): Promise<void> {}
  async sendEvent(
    _run: string,
    _name: string,
    _payload: string,
  ): Promise<void> {}
  async registerWait(
    _run: string,
    _step: i64,
    _name: string,
    deadline: i64 | null,
  ): Promise<i64 | null> {
    return deadline;
  }
  async pollEvent(
    _run: string,
    _step: i64,
    _name: string,
  ): Promise<string | null> {
    return null;
  }
  async timeoutWait(_run: string, _step: i64): Promise<void> {}
}

async function charge(amount: i64): Promise<i64> {
  console.log("charging", amount);
  return amount * 100;
}

async function email(to: string): Promise<void> {
  console.log("emailing", to);
}

@durable
async function order(run: Durable, amount: i64, to: string): Promise<string> {
  const cents: i64 = await charge(amount);
  await email(to);
  return "charged " + String(cents) + " to " + to;
}

async function main(): Promise<void> {
  const fresh: Kept = shared({ steps: new Lock<string[]>([]) });
  const first = await order(new Durable(new Memory(fresh), "o-1"), 3, "ann");
  console.log(first);
  // A run a crash stopped after its charge: its arguments and the charge come back from the
  // record, so only the email runs.
  const stopped: Kept = shared({
    steps: new Lock<string[]>(['{"amount":5,"to":"bob"}', "500"]),
  });
  const resumed = await order(new Durable(new Memory(stopped), "o-2"), 0, "");
  console.log(resumed);
}
// case: durable_loop_assign_and_sqlite
// expect: step 1
// expect: step 2
// expect: step 3
// expect: total 6
// expect: unfinished []
// expect: one
// expect: caught stop
// expect: unfinished ["r-1"]
// expect: caught stop
import { Durable, SqliteStore } from "std:durable";
import type { SqliteError } from "std:sqlite";

async function stepOf(n: i64): Promise<i64> {
  console.log("step", n);
  return n;
}

async function one(): Promise<i64> {
  console.log("one");
  return 1;
}

@durable
async function sum(run: Durable, count: i64): Promise<i64> {
  let total: i64 = 0;
  for (let i: i64 = 1; i <= count; i++) {
    let got: i64 = 0;
    got = await stepOf(i);
    total += got;
  }
  return total;
}

@durable
async function risky(run: Durable): Promise<i64> throws string {
  const a: i64 = await one();
  if (a > 0) throw "stop";
  return a;
}

async function main(): Promise<void> throws SqliteError {
  const store = await SqliteStore.open(":memory:");
  const total = await sum(new Durable(store.clone(), "s-1"), 3);
  console.log("total", total);
  const before = await store.unfinished();
  console.log("unfinished", JSON.stringify(before));
  try {
    await risky(new Durable(store.clone(), "r-1"));
  } catch (e) {
    console.log("caught", e);
  }
  const after = await store.unfinished();
  console.log("unfinished", JSON.stringify(after));
  // The second try replays what 'one' gave, so it doesn't run again.
  try {
    await risky(new Durable(store.clone(), "r-1"));
  } catch (e) {
    console.log("caught", e);
  }
}
// case: durable_null_steps_replay
// expect: work
// expect: null {"id":1,"note":null,"next":{"n":null}} [1,null] null {"kind":"b","y":null} true null for null
// expect: caught stop
// expect: null {"id":1,"note":null,"next":{"n":null}} [1,null] null {"kind":"b","y":null} true null for null
// expect: caught stop
import { Durable, SqliteStore } from "std:durable";
import type { SqliteError } from "std:sqlite";

type Row = { id: i64; note: string | null; next: { n: i64 | null } | null };
type Shape = { kind: "a"; x: i64 } | { kind: "b"; y: string | null } | null;

async function nobody(): Promise<string | null> {
  return null;
}
async function row(): Promise<Row> {
  return { id: 1, note: null, next: { n: null } };
}
async function list(): Promise<(i64 | null)[]> {
  return [1, null];
}
async function noShape(): Promise<Shape> {
  return null;
}
async function shape(): Promise<Shape> {
  return { kind: "b", y: null };
}
async function missing(): Promise<string | undefined> {
  return undefined;
}
async function work(): Promise<void> {
  console.log("work");
}

@durable
async function flow(
  run: Durable,
  who: string | null,
): Promise<string | null> throws string {
  const hit: string | null = await nobody();
  const r: Row = await row();
  const l: (i64 | null)[] = await list();
  const none: Shape = await noShape();
  const s: Shape = await shape();
  const gone: string | undefined = await missing();
  await work();
  let last: string | null = "start";
  last = await nobody();
  console.log(
    hit,
    JSON.stringify(r),
    JSON.stringify(l),
    JSON.stringify(none),
    JSON.stringify(s),
    gone === undefined,
    last,
    "for",
    who,
  );
  if (l.length > 0) throw "stop";
  return await nobody();
}

async function main(): Promise<void> throws SqliteError {
  const store = await SqliteStore.open(":memory:");
  for (const who of [null, "a later caller"]) {
    try {
      await flow(new Durable(store.clone(), "r"), who);
    } catch (e) {
      console.log("caught", e);
    }
  }
}
// case: durable_floats_json_cannot_write_replay
// expect: NaN true [Infinity,-Infinity,NaN,0.5,null] NaN -Infinity [NaN,"2e999"] NaN 1e+300 for Infinity
// expect: caught stop
// expect: NaN true [Infinity,-Infinity,NaN,0.5,null] NaN -Infinity [NaN,"2e999"] NaN 1e+300 for Infinity
// expect: caught stop
// expect: recorded: {"limit":1e999}|2e999|-0|[1e999,-1e999,2e999,0.5,null]|{"at":{"x":2e999},"low":-1e999}|[2e999,"2e999"]|1e+300
// expect: null null 0 Infinity
// expect: caught old null
import { Durable, SqliteStore } from "std:durable";
import type { SqliteError } from "std:sqlite";

type Point = { at: { x: f64 | null }; low: f32 };

async function give<T>(value: T): Promise<T> {
  return value;
}
function shown(x: f64 | null): string {
  return x === null ? "null" : String(x);
}

@durable
async function flow(run: Durable, limit: f64): Promise<void> throws string {
  const nan: f64 = await give(0.0 / 0.0);
  const zero: f64 = await give(-0.0);
  const list: (f64 | null)[] = await give<(f64 | null)[]>([
    1.0 / 0.0,
    -1.0 / 0.0,
    0.0 / 0.0,
    0.5,
    null,
  ]);
  const point: Point = await give<Point>({
    at: { x: 0.0 / 0.0 },
    low: -1.0 / 0.0,
  });
  const mixed: (f64 | string)[] = await give<(f64 | string)[]>([
    0.0 / 0.0,
    "2e999",
  ]);
  const big: f64 = await give(1e300);
  const [a, b] = [mixed[0], mixed[1]];
  const both =
    (typeof a === "string" ? "text" : String(a)) +
    ',"' +
    (typeof b === "string" ? b : "number") +
    '"';
  console.log(
    nan,
    1.0 / zero < 0.0,
    "[" + list.map(shown).join(",") + "]",
    shown(point.at.x),
    point.low,
    "[" + both + "]",
    nan,
    big,
    "for",
    limit,
  );
  throw "stop";
}

@durable
async function older(run: Durable): Promise<void> throws string {
  const x: f64 | null = await give<f64 | null>(1.0);
  throw "old " + shown(x);
}

async function main(): Promise<void> throws SqliteError {
  const store = await SqliteStore.open(":memory:");
  for (const limit of [1.0 / 0.0, 2.0]) {
    try {
      await flow(new Durable(store.clone(), "r"), limit);
    } catch (e) {
      console.log("caught", e);
    }
  }
  const steps = await store.steps("r");
  console.log("recorded:", steps.join("|"));
  // JSON itself is as it was, and so is a run recorded with its null for NaN.
  let read = 0.0;
  try {
    read = JSON.parse<f64>("2e999");
  } catch (e) {
    console.log(e.message);
  }
  console.log(
    JSON.stringify(0.0 / 0.0),
    JSON.stringify(1.0 / 0.0),
    JSON.stringify(-0.0),
    read,
  );
  await store.record("old", 0, "null");
  try {
    await older(new Durable(store.clone(), "old"));
  } catch (e) {
    console.log("caught", e);
  }
}
// case: durable_not_async
// error: '@durable' marks an async function, whose awaits it records
import { Durable } from "std:durable";
@durable
function f(run: Durable): void {}
function main() {}
// case: durable_without_run
// error: 'f' takes its run first, a 'Durable' from std:durable
@durable
async function f(n: i64): Promise<void> {
  console.log(n);
}
function main() {}
// case: durable_untyped_await
// error: write the type of 'x', as in 'const x: T = await ...'
import { Durable } from "std:durable";
async function g(): Promise<i64> {
  return 1;
}
@durable
async function f(run: Durable): Promise<void> {
  const x = await g();
  console.log(x);
}
function main() {}
// case: durable_nested_await
// error: in a @durable function, an await is a statement of its own
import { Durable } from "std:durable";
async function g(): Promise<i64> {
  return 1;
}
@durable
async function f(run: Durable): Promise<void> {
  console.log(await g());
}
function main() {}
// case: durable_local_not_json
// error: values of type 'P' can't be written as JSON
import { Durable } from "std:durable";
class P {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
}
async function g(): Promise<void> {}
@durable
async function f(run: Durable): Promise<void> {
  const p = new P(1);
  await g();
  console.log(p.n);
}
function main() {}
// case: durable_step_order_and_finish_isolation
// steps() returns recorded values ordered by step number, and finish(run) deletes only that run.
// expect: ordered a,b,c
// expect: a-after 0 b-after 2
// expect: unfinished ["run-b"]
import { SqliteStore } from "std:durable";
import type { SqliteError } from "std:sqlite";

async function main(): Promise<void> throws SqliteError {
  const store = await SqliteStore.open(":memory:");
  await store.record("run-a", 2, "c");
  await store.record("run-a", 0, "a");
  await store.record("run-a", 1, "b");
  await store.record("run-b", 0, "x");
  await store.record("run-b", 1, "y");
  const ordered = await store.steps("run-a");
  console.log("ordered", ordered.join(","));
  await store.finish("run-a");
  const aAfter = await store.steps("run-a");
  const bAfter = await store.steps("run-b");
  const left = await store.unfinished();
  console.log("a-after", aAfter.length, "b-after", bAfter.length);
  console.log("unfinished", JSON.stringify(left));
}
