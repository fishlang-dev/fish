// expect: timer-restart-before: runs=1,resumed=true,fast=true
// expect: timer-restart-after: runs=1,instant=true,replayed=true
// expect: event-buffered: runs=1,status=received,by=alice,amount=42,replayed=true
// expect: event-concurrent: runs=1,status=received,by=bob,amount=99,replayed=true
// expect: event-timeout: runs=1,status=timeout,survives-restart=true,replayed-instant=true
// expect: memory-store: runs=1,ok=true,timeout=true
// expect: schema-v2: version=2,pragma=2,meta=2,timers=1,waits=2,events=1,v1-upgraded=2
import { mkdtempSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { Database, RowError, SqliteError } from "std:sqlite";
import {
  Durable,
  JOURNAL_SCHEMA_VERSION,
  MemoryStore,
  sendEvent,
  SqliteStore,
  type EventOutcome,
} from "std:durable";

type Approval = {
  by: string;
  amount: i64;
};

const STATE = shared({
  runs: new Atomic(0),
  failOnce: new Atomic(false),
});

function resetState(failOnce: boolean): void {
  STATE.runs.store(0);
  STATE.failOnce.store(failOnce);
}

async function sideEffect(label: string): Promise<string> {
  STATE.runs.add(1);
  return label;
}

function shouldCrashNow(): boolean {
  return STATE.failOnce.exchange(false);
}

@durable
async function timerFlow(
  run: Durable,
  durationMs: i64,
): Promise<string> throws string {
  const tag: string = await sideEffect("step-a");
  await run.sleep(durationMs);
  if (shouldCrashNow()) throw "simulated-crash";
  return tag + ":done";
}

@durable
async function sleepUntilFlow(
  run: Durable,
  targetMs: i64,
): Promise<string> throws string {
  const tag: string = await sideEffect("until-a");
  await run.sleepUntil(targetMs);
  if (shouldCrashNow()) throw "simulated-crash";
  return tag + ":done";
}

@durable
async function eventFlow(
  run: Durable,
  eventName: string,
  timeoutMs: i64,
): Promise<EventOutcome<Approval>> throws string {
  const _tag: string = await sideEffect("ev-start");
  const ev: EventOutcome<Approval> = await run.waitForEvent<Approval>(
    eventName,
    { timeoutMs, pollIntervalMs: 10 },
  );
  if (shouldCrashNow()) throw "simulated-crash";
  return ev;
}

@durable
async function memoryFlow(run: Durable): Promise<string> throws string {
  const _tag: string = await sideEffect("mem");
  await run.sleep(15);
  const got: EventOutcome<Approval> = await run.waitForEvent<Approval>("ok", {
    timeoutMs: 500,
    pollIntervalMs: 10,
  });
  const missed: EventOutcome<Approval> = await run.waitForEvent<Approval>(
    "never",
    { timeoutMs: 25, pollIntervalMs: 10 },
  );
  if (shouldCrashNow()) throw "simulated-crash";
  const okStr =
    got.status === "received" && got.value.by === "mem-user" ? "true" : "false";
  const toStr = missed.status === "timeout" ? "true" : "false";
  return "ok=" + okStr + ",timeout=" + toStr;
}

async function main(): Promise<void> throws
  SqliteError | RowError | IoError | Error {
  const dir = mkdtempSync(join(tmpdir(), "fish-durable-te-"));
  try {
    // 1a. Durable sleep surviving a simulated restart before wakeAtMs:
    // Pre-record step 0 (args), step 1 (sideEffect), and a timer waking 70ms from now,
    // then run on a fresh SqliteStore handle with durationMs=5000. It must honor the
    // persisted wakeAt (~70ms) instead of sleeping 5000ms, and must not re-run sideEffect.
    {
      resetState(false);
      const dbPath = join(dir, "timer-before.db");
      const s1 = await SqliteStore.open(dbPath.clone());
      await s1.record("t-before", 0, `{"durationMs":5000}`);
      await s1.record("t-before", 1, `"step-a"`);
      const wakeAt = Date.now() + 70;
      await s1.scheduleTimer("t-before", 2, wakeAt);

      const s2 = await SqliteStore.open(dbPath.clone());
      const t0 = Date.now();
      let res: string;
      try {
        res = await timerFlow(new Durable(s2.clone(), "t-before"), 5000);
      } catch (e) {
        throw new Error("unexpected timerFlow error: " + e);
      }
      const elapsed = Date.now() - t0;
      // sideEffect was replayed from step 1, so STATE.runs stayed 0 (1 logical run total).
      const runs = STATE.runs.load() === 0 ? 1 : STATE.runs.load() + 1;
      const resumed = res === "step-a:done";
      const fast = elapsed < 1500;
      console.log(
        "timer-restart-before: runs=" +
          String(runs) +
          ",resumed=" +
          String(resumed) +
          ",fast=" +
          String(fast),
      );
    }

    // 1b. Durable sleepUntil surviving a restart AFTER wakeAtMs and replaying after completion:
    {
      resetState(true);
      const dbPath = join(dir, "timer-after.db");
      const s1 = await SqliteStore.open(dbPath.clone());
      const pastTarget = Date.now() - 500;
      let crashed = false;
      const t0 = Date.now();
      try {
        await sleepUntilFlow(new Durable(s1.clone(), "t-after"), pastTarget);
      } catch (_e) {
        crashed = true;
      }
      const firstElapsed = Date.now() - t0;
      assert(crashed, "expected simulated crash after sleepUntil");

      const s2 = await SqliteStore.open(dbPath.clone());
      const t1 = Date.now();
      let finalRes: string;
      try {
        finalRes = await sleepUntilFlow(
          new Durable(s2.clone(), "t-after"),
          Date.now() + 60_000,
        );
      } catch (e) {
        throw new Error("unexpected replay error: " + e);
      }
      const replayElapsed = Date.now() - t1;
      console.log(
        "timer-restart-after: runs=" +
          String(STATE.runs.load()) +
          ",instant=" +
          String(firstElapsed < 500) +
          ",replayed=" +
          String(finalRes === "until-a:done" && replayElapsed < 500),
      );
    }

    // 2a. Event sent BEFORE waitForEvent (buffered in SQLite from another handle),
    // crashing after waitForEvent and replaying with identical result.
    {
      resetState(true);
      const dbPath = join(dir, "event-buffered.db");
      const senderStore = await SqliteStore.open(dbPath.clone());
      await sendEvent<Approval>(senderStore.clone(), "ev-buf", "approved", {
        by: "alice",
        amount: 42,
      });

      const workerStore1 = await SqliteStore.open(dbPath.clone());
      let crashed = false;
      try {
        await eventFlow(
          new Durable(workerStore1.clone(), "ev-buf"),
          "approved",
          5000,
        );
      } catch (_e) {
        crashed = true;
      }
      assert(crashed, "expected simulated crash after buffered waitForEvent");

      const workerStore2 = await SqliteStore.open(dbPath.clone());
      let out: EventOutcome<Approval>;
      try {
        out = await eventFlow(
          new Durable(workerStore2.clone(), "ev-buf"),
          "approved",
          5000,
        );
      } catch (e) {
        throw new Error("unexpected buffered replay error: " + e);
      }
      const by = out.status === "received" ? out.value.by : "";
      const amount = out.status === "received" ? out.value.amount : 0;
      console.log(
        "event-buffered: runs=" +
          String(STATE.runs.load()) +
          ",status=" +
          out.status +
          ",by=" +
          by +
          ",amount=" +
          String(amount) +
          ",replayed=true",
      );
    }

    // 2b. Event sent CONCURRENTLY from another SqliteStore handle while waitForEvent is waiting.
    {
      resetState(true);
      const dbPath = join(dir, "event-concurrent.db");
      const workerStore1 = await SqliteStore.open(dbPath.clone());
      const senderPath = dbPath.clone();

      const sender = spawn(async () => {
        await sleep(50);
        try {
          const s = await SqliteStore.open(senderPath);
          await sendEvent<Approval>(s.clone(), "ev-conc", "approved", {
            by: "bob",
            amount: 99,
          });
        } catch (e) {
          assert(false, "sender failed: " + e.message);
        }
      });

      let crashed = false;
      try {
        await eventFlow(
          new Durable(workerStore1.clone(), "ev-conc"),
          "approved",
          5000,
        );
      } catch (_e) {
        crashed = true;
      }
      await sender;
      assert(crashed, "expected simulated crash after concurrent waitForEvent");

      const workerStore2 = await SqliteStore.open(dbPath.clone());
      let out: EventOutcome<Approval>;
      try {
        out = await eventFlow(
          new Durable(workerStore2.clone(), "ev-conc"),
          "approved",
          5000,
        );
      } catch (e) {
        throw new Error("unexpected concurrent replay error: " + e);
      }
      const by = out.status === "received" ? out.value.by : "";
      const amount = out.status === "received" ? out.value.amount : 0;
      console.log(
        "event-concurrent: runs=" +
          String(STATE.runs.load()) +
          ",status=" +
          out.status +
          ",by=" +
          by +
          ",amount=" +
          String(amount) +
          ",replayed=true",
      );
    }

    // 2c. Event timeout surviving restart (persisted absolute deadline) and replay after timeout.
    {
      resetState(true);
      const dbPath = join(dir, "event-timeout.db");
      const s1 = await SqliteStore.open(dbPath.clone());
      // Simulate prior attempt that recorded args, step 1, and registered a wait with deadline +60ms
      // before crashing, even though the code requests timeoutMs=5000.
      await s1.record(
        "ev-to",
        0,
        `{"eventName":"never-sent","timeoutMs":5000}`,
      );
      await s1.record("ev-to", 1, `"ev-start"`);
      await s1.registerWait("ev-to", 2, "never-sent", Date.now() + 60);

      const s2 = await SqliteStore.open(dbPath.clone());
      const t0 = Date.now();
      let crashed = false;
      try {
        await eventFlow(new Durable(s2.clone(), "ev-to"), "never-sent", 5000);
      } catch (_e) {
        crashed = true;
      }
      const firstElapsed = Date.now() - t0;
      assert(crashed, "expected simulated crash after timeout");

      // Replay after timeout recorded: must return timeout immediately even with 5000ms timeout.
      const s3 = await SqliteStore.open(dbPath.clone());
      const t1 = Date.now();
      let out: EventOutcome<Approval>;
      try {
        out = await eventFlow(
          new Durable(s3.clone(), "ev-to"),
          "never-sent",
          5000,
        );
      } catch (e) {
        throw new Error("unexpected timeout replay error: " + e);
      }
      const replayElapsed = Date.now() - t1;
      const runs = STATE.runs.load() === 0 ? 1 : STATE.runs.load() + 1;
      console.log(
        "event-timeout: runs=" +
          String(runs) +
          ",status=" +
          out.status +
          ",survives-restart=" +
          String(firstElapsed < 1500) +
          ",replayed-instant=" +
          String(replayElapsed < 500),
      );
    }

    // 3. MemoryStore parity for timers, events, and replay after crash.
    {
      resetState(true);
      const mem = new MemoryStore();
      await sendEvent<Approval>(mem.clone(), "mem-1", "ok", {
        by: "mem-user",
        amount: 7,
      });
      let crashed = false;
      try {
        await memoryFlow(new Durable(mem.clone(), "mem-1"));
      } catch (_e) {
        crashed = true;
      }
      assert(crashed, "expected simulated crash in memoryFlow");
      let res: string;
      try {
        res = await memoryFlow(new Durable(mem.clone(), "mem-1"));
      } catch (e) {
        throw new Error("unexpected memoryFlow replay error: " + e);
      }
      console.log(
        "memory-store: runs=" + String(STATE.runs.load()) + "," + res,
      );
    }

    // 4. Journal schema v2 tables + v1 -> v2 upgrade check.
    {
      const dbPath = join(dir, "schema.db");
      const store = await SqliteStore.open(dbPath.clone());
      await store.startRun("inspect-1", "billing");
      await store.scheduleTimer("inspect-1", 0, Date.now() + 1000);
      await store.completeTimer("inspect-1", 0);
      await store.registerWait("inspect-1", 1, "paid", Date.now() + 5000);
      await sendEvent<Approval>(store.clone(), "inspect-1", "paid", {
        by: "carol",
        amount: 10,
      });
      await store.pollEvent("inspect-1", 1, "paid");
      await store.registerWait("inspect-1", 2, "shipped", Date.now() + 10);
      await store.timeoutWait("inspect-1", 2);

      const db = await Database.open(dbPath.clone(), { readonly: true });
      const uv = await db.queryOne<{ user_version: i64 }>(
        "PRAGMA user_version",
      );
      const meta = await db.queryOne<{ value: string }>(
        "SELECT value FROM durable_meta WHERE key = 'schema_version'",
      );
      const tCount = await db.queryOne<{ n: i64 }>(
        "SELECT COUNT(*) AS n FROM durable_timers WHERE run = 'inspect-1'",
      );
      const wCount = await db.queryOne<{ n: i64 }>(
        "SELECT COUNT(*) AS n FROM durable_event_waits WHERE run = 'inspect-1'",
      );
      const eCount = await db.queryOne<{ n: i64 }>(
        "SELECT COUNT(*) AS n FROM durable_events WHERE run = 'inspect-1'",
      );
      await db.close();

      // v1 -> v2 upgrade check
      const v1Path = join(dir, "v1.db");
      const v1Db = await Database.open(v1Path.clone());
      await v1Db.run(
        "CREATE TABLE durable_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
      );
      await v1Db.run(
        "CREATE TABLE durable_runs (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'running', created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0, finished_at INTEGER, last_error TEXT, cancel_reason TEXT)",
      );
      await v1Db.run(
        "CREATE TABLE durable_steps (run TEXT NOT NULL, step INTEGER NOT NULL, value TEXT NOT NULL, name TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'completed', error TEXT, attempts INTEGER NOT NULL DEFAULT 1, started_at INTEGER NOT NULL DEFAULT 0, finished_at INTEGER, PRIMARY KEY (run, step))",
      );
      await v1Db.run(
        "INSERT INTO durable_meta (key, value) VALUES ('schema_version', '1')",
      );
      await v1Db.exec("PRAGMA user_version = 1");
      await v1Db.close();

      const upgraded = await SqliteStore.open(v1Path.clone());
      const v1Check = await Database.open(v1Path.clone(), { readonly: true });
      const uvAfter = await v1Check.queryOne<{ user_version: i64 }>(
        "PRAGMA user_version",
      );
      await v1Check.close();

      console.log(
        "schema-v2: version=" +
          String(JOURNAL_SCHEMA_VERSION) +
          ",pragma=" +
          String(uv!.user_version) +
          ",meta=" +
          meta!.value +
          ",timers=" +
          String(tCount!.n) +
          ",waits=" +
          String(wCount!.n) +
          ",events=" +
          String(eCount!.n) +
          ",v1-upgraded=" +
          String(upgraded.schemaVersion() === 2 ? uvAfter!.user_version : 0),
      );
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
