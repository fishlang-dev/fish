// Unit tests for std:worker's workerPool: compiler lowering, option validation, capabilities,
// concurrent typed job execution, worker crash replacement, retryOnCrash (capped at 1 retry),
// per-job timeout with hung worker replacement, and graceful drain on shutdown.
import { chmodSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { CompileError } from "../../src/diag.fsh";
import { parse } from "../../src/parser.fsh";
import {
  __workerPoolWithCommand,
  workerPool,
  WorkerError,
  type WorkerChannel,
} from "../../src/std/modules/worker.fsh";
import {
  lowerWorkerSpawns,
  startWorkers,
  workerCalls,
} from "../../src/workers.fsh";
import { removed, scratch } from "./support.fsh";

type PoolJob = {
  kind: "square" | "crash" | "crashOnce" | "sleep";
  n: i64;
  delayMs: i64;
  marker: string;
};

type PoolResult = {
  value: i64;
  workerPid: i64;
};

const noopWorker = async (
  _ch: WorkerChannel<PoolResult, PoolJob>,
): Promise<void> => {};

function writeWorkerScript(dir: string): string throws IoError {
  const script = join(dir, "pool_worker.py");
  writeFileSync(
    script,
    `#!/usr/bin/env python3
import json, os, socket, sys, time

sock_path = os.environ["FISH_WORKER_SOCKET"]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sock_path)
f_in = s.makefile("r", encoding="utf-8")
f_out = s.makefile("w", encoding="utf-8")

for line in f_in:
    line = line.strip()
    if not line:
        continue
    job = json.loads(line)
    kind = job["kind"]
    n = job["n"]
    if kind == "crash":
        sys.exit(42)
    elif kind == "crashOnce":
        marker = job["marker"]
        if marker and not os.path.exists(marker):
            with open(marker, "w", encoding="utf-8") as mf:
                mf.write("crashed")
            sys.exit(43)
        f_out.write(json.dumps({"value": n * n, "workerPid": os.getpid()}) + "\\n")
        f_out.flush()
    elif kind == "sleep":
        time.sleep(job["delayMs"] / 1000.0)
        f_out.write(json.dumps({"value": n * 2, "workerPid": os.getpid()}) + "\\n")
        f_out.flush()
    else:
        f_out.write(json.dumps({"value": n * n, "workerPid": os.getpid()}) + "\\n")
        f_out.flush()

f_out.close()
f_in.close()
s.close()
sys.exit(0)
`,
  );
  chmodSync(script, 0o755);
  return script;
}

test("workers.fsh lowers workerPool(literal, options?) and rejects non-literal paths", () => {
  try {
    let ids: { last: usize } = { last: 0 };
    let stmts = parse(
      `import { workerPool, workerPool as makePool } from "std:worker";
async function main(): Promise<void> {
  const a = await workerPool<i64, i64>("./job.fsh");
  const b = await makePool<i64, i64>("./job.fsh", { size: 2, timeoutMs: 500 });
}
`,
      ids,
    );
    const calls = workerCalls(stmts);
    assert(
      calls.length === 2,
      "finds both workerPool and aliased makePool calls",
    );
    assert(
      calls[0]!.path === "./job.fsh" && calls[1]!.path === "./job.fsh",
      "extracts literal paths in order",
    );

    lowerWorkerSpawns(ids, stmts, calls, [0, 0]);
    const firstStmt = stmts.shift()!;
    assert(
      firstStmt.kind === "import" && firstStmt.module === "./job.fsh",
      "prepends import of worker module once",
    );
    stmts.unshift(firstStmt);
    startWorkers(ids, stmts, [2], 1);

    let badIds: { last: usize } = { last: 0 };
    let badStmts = parse(
      `import { workerPool } from "std:worker";
async function main(): Promise<void> {
  const p = "./job.fsh";
  const a = await workerPool<i64, i64>(p, { size: 2 });
}
`,
      badIds,
    );
    let refused = false;
    try {
      workerCalls(badStmts);
    } catch (e) {
      refused = e instanceof CompileError && e.message.includes("workerPool");
    }
    assert(refused, "rejects non-literal workerPool path with CompileError");

    const needs = moduleNeeds("worker", "workerPool");
    assert(
      needs !== undefined && needs.length === 1 && needs[0] === "spawn",
      "std:worker workerPool requires spawn capability",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("workerPool validates size and timeoutMs options", async () => {
  let badSize = false;
  try {
    const _p = await workerPool<PoolJob, PoolResult>(0, noopWorker, {
      size: 0,
    });
  } catch (e) {
    badSize = e instanceof TypeError;
  }
  assert(badSize, "rejects size: 0 with TypeError");

  let negSize = false;
  try {
    const _p = await workerPool<PoolJob, PoolResult>(0, noopWorker, {
      size: -2,
    });
  } catch (e) {
    negSize = e instanceof TypeError;
  }
  assert(negSize, "rejects negative size with TypeError");

  let badTimeout = false;
  try {
    const _p = await workerPool<PoolJob, PoolResult>(0, noopWorker, {
      size: 1,
      timeoutMs: 0,
    });
  } catch (e) {
    badTimeout = e instanceof TypeError;
  }
  assert(badTimeout, "rejects timeoutMs: 0 with TypeError");
});

test(
  "workerPool runs concurrent typed jobs across 2 workers",
  async () => {
    const dir = scratch("fish-wpool-conc-");
    try {
      const script = writeWorkerScript(dir);
      const pool = await __workerPoolWithCommand<PoolJob, PoolResult>(
        [script],
        0,
        { size: 2 },
      );
      assert(pool.size === 2, "pool reports size 2");
      assert(!pool.closed, "pool is open initially");

      // Run 4 sleeping jobs concurrently across 2 workers; should use 2 distinct worker PIDs.
      const results = await Promise.all([
        pool.run({ kind: "sleep", n: 10, delayMs: 80, marker: "" }),
        pool.run({ kind: "sleep", n: 20, delayMs: 80, marker: "" }),
        pool.run({ kind: "sleep", n: 30, delayMs: 80, marker: "" }),
        pool.submit({ kind: "sleep", n: 40, delayMs: 80, marker: "" }),
      ]);
      assert(results.length === 4, "all 4 jobs returned");
      assert(
        results[0]!.value === 20 &&
          results[1]!.value === 40 &&
          results[2]!.value === 60 &&
          results[3]!.value === 80,
        "typed results match expected values",
      );
      let pids = new Set<i64>();
      for (const r of results) pids.add(r.workerPid);
      assert(pids.size === 2, "jobs ran across both worker processes");

      // Validate per-job timeoutMs <= 0 is rejected.
      let badRunTimeout = false;
      try {
        await pool.run(
          { kind: "square", n: 5, delayMs: 0, marker: "" },
          { timeoutMs: 0 },
        );
      } catch (e) {
        badRunTimeout = e instanceof TypeError;
      }
      assert(badRunTimeout, "run() rejects timeoutMs <= 0 with TypeError");

      await pool.close();
      assert(pool.closed, "pool is closed after close()");
    } catch (e) {
      removed(dir);
      assert(false, `unexpected error: ${e.message}`);
    }
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "workerPool fails crashed job by default and replaces dead worker",
  async () => {
    const dir = scratch("fish-wpool-crash-");
    try {
      const script = writeWorkerScript(dir);
      const pool = await __workerPoolWithCommand<PoolJob, PoolResult>(
        [script],
        0,
        { size: 1 },
      );

      const before = await pool.run({
        kind: "square",
        n: 5,
        delayMs: 0,
        marker: "",
      });
      assert(before.value === 25, "initial job succeeds");
      const firstPid = before.workerPid;

      let crashed = false;
      let exitCode: i64 | null = null;
      try {
        await pool.run({ kind: "crash", n: 1, delayMs: 0, marker: "" });
      } catch (e) {
        if (e instanceof WorkerError) {
          crashed = e.code === "WORKER_CRASHED";
          exitCode = e.exitCode;
        }
      }
      assert(crashed, "crashed job fails with WorkerError WORKER_CRASHED");
      assert(exitCode === 42, "WorkerError reports exit code 42");

      // Subsequent job runs on the replacement worker with a new PID.
      const after = await pool.run({
        kind: "square",
        n: 9,
        delayMs: 0,
        marker: "",
      });
      assert(after.value === 81, "subsequent job succeeds after crash");
      assert(
        after.workerPid !== firstPid,
        "dead worker was replaced with a new process",
      );

      await pool.close();
    } catch (e) {
      removed(dir);
      assert(false, `unexpected error: ${e.message}`);
    }
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "workerPool retryOnCrash retries once on replacement worker and caps poison jobs",
  async () => {
    const dir = scratch("fish-wpool-retry-");
    const marker = join(dir, "crashed-once");
    try {
      const script = writeWorkerScript(dir);
      const pool = await __workerPoolWithCommand<PoolJob, PoolResult>(
        [script],
        0,
        { size: 1 },
      );

      const before = await pool.run({
        kind: "square",
        n: 3,
        delayMs: 0,
        marker: "",
      });
      const firstPid = before.workerPid;

      // Transient crash succeeds on retry with a new worker process.
      const recovered = await pool.run(
        { kind: "crashOnce", n: 7, delayMs: 0, marker },
        { retryOnCrash: true },
      );
      assert(recovered.value === 49, "retryOnCrash recovers transient crash");
      assert(
        recovered.workerPid !== firstPid,
        "retried job ran on replacement worker",
      );

      // Poison job that always crashes fails after 1 retry rather than looping forever.
      let poisonFailed = false;
      try {
        await pool.run(
          { kind: "crash", n: 1, delayMs: 0, marker: "" },
          { retryOnCrash: true },
        );
      } catch (e) {
        poisonFailed =
          e instanceof WorkerError && e.code === "WORKER_CRASHED";
      }
      assert(poisonFailed, "poison job fails after capped retry");

      // Pool still healthy afterwards.
      const finalRes = await pool.run({
        kind: "square",
        n: 4,
        delayMs: 0,
        marker: "",
      });
      assert(finalRes.value === 16, "pool remains healthy after poison job");

      await pool.close();
    } catch (e) {
      removed(dir);
      assert(false, `unexpected error: ${e.message}`);
    }
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "workerPool enforces per-job timeout and replaces hung worker",
  async () => {
    const dir = scratch("fish-wpool-timeout-");
    try {
      const script = writeWorkerScript(dir);
      const pool = await __workerPoolWithCommand<PoolJob, PoolResult>(
        [script],
        0,
        { size: 1, timeoutMs: 150 },
      );

      const before = await pool.run({
        kind: "square",
        n: 6,
        delayMs: 0,
        marker: "",
      });
      assert(before.value === 36, "fast job succeeds under timeout");
      const firstPid = before.workerPid;

      let timedOut = false;
      try {
        await pool.run({ kind: "sleep", n: 1, delayMs: 5000, marker: "" });
      } catch (e) {
        timedOut = e instanceof WorkerError && e.code === "WORKER_TIMEOUT";
      }
      assert(timedOut, "slow job fails with WorkerError WORKER_TIMEOUT");

      // Replacement worker handles subsequent jobs promptly.
      const after = await pool.run({
        kind: "square",
        n: 8,
        delayMs: 0,
        marker: "",
      });
      assert(after.value === 64, "subsequent job succeeds after timeout");
      assert(
        after.workerPid !== firstPid,
        "hung worker was killed and replaced with a new process",
      );

      await pool.close();
    } catch (e) {
      removed(dir);
      assert(false, `unexpected error: ${e.message}`);
    }
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "workerPool drains in-flight and queued jobs on shutdown and rejects new submissions",
  async () => {
    const dir = scratch("fish-wpool-drain-");
    try {
      const script = writeWorkerScript(dir);
      const pool = await __workerPoolWithCommand<PoolJob, PoolResult>(
        [script],
        0,
        { size: 2 },
      );

      // Queue 4 jobs across 2 workers (2 in-flight, 2 queued).
      const p1 = pool.clone();
      const p2 = pool.clone();
      const p3 = pool.clone();
      const p4 = pool.clone();
      const j1 = spawn(async () => {
        return await p1.run({ kind: "sleep", n: 1, delayMs: 120, marker: "" });
      });
      const j2 = spawn(async () => {
        return await p2.run({ kind: "sleep", n: 2, delayMs: 120, marker: "" });
      });
      const j3 = spawn(async () => {
        return await p3.run({ kind: "sleep", n: 3, delayMs: 120, marker: "" });
      });
      const j4 = spawn(async () => {
        return await p4.run({ kind: "sleep", n: 4, delayMs: 120, marker: "" });
      });

      // Let all 4 jobs enter the pool (2 running, 2 queued) before initiating shutdown.
      await sleep(30);

      // Start draining while jobs are still running/queued.
      const pClose = pool.clone();
      const shuttingDown = spawn(async () => {
        await pClose.shutdown();
      });
      await sleep(20);
      assert(pool.closed, "pool reports closed as soon as shutdown starts");

      // New submissions after shutdown begins are rejected immediately.
      let rejected = false;
      try {
        await pool.run({ kind: "square", n: 10, delayMs: 0, marker: "" });
      } catch (e) {
        rejected = e instanceof WorkerError && e.code === "WORKER_CLOSED";
      }
      assert(
        rejected,
        "submissions after shutdown are rejected with WORKER_CLOSED",
      );

      // All 4 previously submitted jobs complete cleanly before shutdown resolves.
      const r1 = await j1;
      const r2 = await j2;
      const r3 = await j3;
      const r4 = await j4;
      assert(
        r1.value === 2 &&
          r2.value === 4 &&
          r3.value === 6 &&
          r4.value === 8,
        "all in-flight and queued jobs drained cleanly",
      );

      await shuttingDown;
      // Calling close/drain again is idempotent.
      await pool.drain();
      await pool.close();
    } catch (e) {
      removed(dir);
      assert(false, `unexpected error: ${e.message}`);
    }
    removed(dir);
  },
  { timeout: 60_000 },
);
