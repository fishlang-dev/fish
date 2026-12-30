// Unit tests for node:worker_threads: module registration, capabilities, main-thread context,
// MessageChannel/MessagePort, Worker spawning over Unix-socket JSON IPC, compiler lowering in
// workers.fsh, and explicit refusals for SharedArrayBuffer, transferList, eval, and
// moveMessagePortToContext.
import { chmodSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { parse } from "../../src/parser.fsh";
import { STD_MODULES, STD_VALUES, stdModule } from "../../src/std.fsh";
import {
  getEnvironmentData,
  isMainThread,
  isMarkedAsUntransferable,
  markAsUntransferable,
  MessageChannel,
  moveMessagePortToContext,
  parentPort,
  receiveMessageOnPort,
  setEnvironmentData,
  SHARE_ENV,
  SharedArrayBuffer,
  threadId,
  Worker,
  workerData,
} from "../../src/std/modules/worker_threads.fsh";
import {
  findNodeWorkerEntry,
  lowerNodeWorkers,
  nodeWorkerCalls,
  startNodeWorkers,
} from "../../src/workers.fsh";
import { removed, same, scratch } from "./support.fsh";

test("node:worker_threads registration, STD_VALUES, and capabilities", () => {
  assert(
    STD_MODULES["worker_threads"] !== undefined,
    "worker_threads registered in STD_MODULES",
  );
  assert(
    STD_VALUES["worker_threads"] !== undefined,
    "worker_threads registered in STD_VALUES",
  );
  same(
    stdModule("node:worker_threads") ?? "",
    "worker_threads",
    "node: specifier",
  );
  same(
    stdModule("std:worker_threads") ?? "",
    "worker_threads",
    "std: specifier",
  );
  same(stdModule("worker_threads") ?? "", "worker_threads", "bare specifier");

  const pureMembers = [
    "MessageChannel",
    "MessagePort",
    "isMainThread",
    "threadId",
    "workerData",
    "parentPort",
    "SHARE_ENV",
    "receiveMessageOnPort",
    "getEnvironmentData",
    "setEnvironmentData",
    "markAsUntransferable",
    "isMarkedAsUntransferable",
    "moveMessagePortToContext",
    "SharedArrayBuffer",
  ];
  for (const name of pureMembers) {
    const needs = moduleNeeds("worker_threads", name);
    assert(needs !== undefined && needs.length === 0, `${name} should be pure`);
  }

  const workerNeeds = moduleNeeds("worker_threads", "Worker");
  assert(
    workerNeeds !== undefined &&
      workerNeeds.length === 1 &&
      workerNeeds[0] === "spawn",
    "Worker requires spawn capability",
  );
  const allNeeds = moduleNeeds("worker_threads", "*");
  assert(
    allNeeds !== undefined &&
      allNeeds.length === 1 &&
      allNeeds[0] === "spawn",
    "* requires spawn capability",
  );
});

test("node:worker_threads main-thread context values", () => {
  assert(isMainThread() === true, "isMainThread on main thread");
  assert(threadId() === 0, "threadId on main thread is 0");
  assert(workerData() === null, "workerData on main thread is null");
  assert(parentPort() === null, "parentPort on main thread is null");
  assert(SHARE_ENV().length > 0, "SHARE_ENV sentinel is non-empty");
});

test("MessageChannel bidirectional postMessage, on, once, receiveMessageOnPort, for await, close", async () => {
  try {
    const ch = new MessageChannel<string>();
    const gotOn = shared<{ lock: Lock<string[]> }>({
      lock: new Lock<string[]>([]),
    });
    const gotOnce = shared<{ lock: Lock<string[]> }>({
      lock: new Lock<string[]>([]),
    });
    const closedCount = shared<{ count: Atomic<i64> }>({
      count: new Atomic<i64>(0),
    });

    // Messages posted before attaching on("message") are buffered and delivered on attach.
    ch.port1.postMessage("early");
    const gotOnRef = gotOn.clone();
    ch.port2.on(
      "message",
      move (msg) => {
        gotOnRef.lock.update((xs) => {
          xs.push(msg);
        });
      },
    );
    ch.port1.postMessage("second");
    const onSnap = gotOn.lock.update((xs): string[] => xs.clone());
    assert(
      onSnap.length === 2 && onSnap[0] === "early" && onSnap[1] === "second",
      "on(message) receives buffered and live messages",
    );

    // once("message") fires only once; subsequent messages remain queued.
    const gotOnceRef = gotOnce.clone();
    ch.port1.once(
      "message",
      move (msg) => {
        gotOnceRef.lock.update((xs) => {
          xs.push(msg);
        });
      },
    );
    ch.port2.postMessage("reply1");
    ch.port2.postMessage("reply2");
    const onceSnap = gotOnce.lock.update((xs): string[] => xs.clone());
    assert(
      onceSnap.length === 1 && onceSnap[0] === "reply1",
      "once(message) fires once",
    );

    const synced = receiveMessageOnPort(ch.port1);
    assert(
      synced !== undefined && synced.message === "reply2",
      "receiveMessageOnPort pops queued message",
    );
    assert(
      receiveMessageOnPort(ch.port1) === undefined,
      "receiveMessageOnPort returns undefined when empty",
    );

    // Empty transferList is accepted.
    const emptyList: string[] = [];
    ch.port1.postMessage("empty-ok", emptyList);
    const onSnap2 = gotOn.lock.update((xs): string[] => xs.clone());
    assert(
      onSnap2.length === 3 && onSnap2[2] === "empty-ok",
      "empty transferList allowed",
    );

    // close() is idempotent, fires peer close listeners, and postMessage on a closed port never panics.
    const peerClosedCount = shared<{ count: Atomic<i64> }>({
      count: new Atomic<i64>(0),
    });
    const closedRef = closedCount.clone();
    ch.port1.onClose(
      move () => {
        closedRef.count.add(1);
      },
    );
    const peerClosedRef = peerClosedCount.clone();
    ch.port2.onClose(
      move () => {
        peerClosedRef.count.add(1);
      },
    );
    ch.port1.close();
    ch.port1.close();
    ch.port1.postMessage("after-close");
    ch.port2.close();
    ch.port2.close();
    assert(closedCount.count.load() === 1, "close listener fires once");
    assert(
      peerClosedCount.count.load() === 1,
      "peer close listener fires once when port1 closes",
    );

    // for await drains messages and terminates cleanly on peer close.
    const ch2 = new MessageChannel<i64>();
    const sender = ch2.port1.clone();
    spawn(async () => {
      try {
        sender.postMessage(10);
        sender.postMessage(20);
        sender.postMessage(30);
      } catch (_e) {}
      sender.close();
    });
    let sum: i64 = 0;
    for await (const n of ch2.port2) {
      sum += n;
    }
    assert(sum === 60, "for await sums 10 + 20 + 30");

    // Environment data and untransferable helpers.
    markAsUntransferable(ch2.port1);
    assert(
      isMarkedAsUntransferable(ch2.port1) === true,
      "values are marked untransferable",
    );
    setEnvironmentData("greeting", "hello");
    assert(getEnvironmentData("greeting") === "hello", "environment data round-trip");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("node:worker_threads refuses SharedArrayBuffer, transferList, eval, and moveMessagePortToContext", () => {
  const ch = new MessageChannel<string>();

  let refusedPortTransfer = false;
  try {
    ch.port1.postMessage("nope", [ch.port2]);
  } catch (e) {
    refusedPortTransfer =
      e instanceof TypeError && e.message.includes("transferList");
  }
  assert(refusedPortTransfer, "MessagePort.postMessage refuses transferList");

  let refusedSab = false;
  try {
    const _sab = new SharedArrayBuffer(16);
  } catch (e) {
    refusedSab =
      e instanceof TypeError && e.message.includes("SharedArrayBuffer");
  }
  assert(refusedSab, "SharedArrayBuffer refused with TypeError");

  let refusedMove = false;
  try {
    moveMessagePortToContext(ch.port1, {});
  } catch (e) {
    refusedMove =
      e instanceof TypeError && e.message.includes("moveMessagePortToContext");
  }
  assert(refusedMove, "moveMessagePortToContext refused with TypeError");

  let refusedWorkerTransfer = false;
  try {
    const _w = new Worker("./worker.fsh", { transferList: [1] });
  } catch (e) {
    refusedWorkerTransfer =
      e instanceof TypeError && e.message.includes("transferList");
  }
  assert(refusedWorkerTransfer, "new Worker refuses transferList");

  let refusedEval = false;
  try {
    const _w = new Worker("1 + 1", { eval: true });
  } catch (e) {
    refusedEval = e instanceof TypeError && e.message.includes("eval");
  }
  assert(refusedEval, "new Worker refuses eval: true");
});

test("workers.fsh lowers new Worker(literal, options) and builds child dispatch", () => {
  try {
    let ids: { last: usize } = { last: 0 };
    let mainStmts = parse(
      `import { Worker } from "node:worker_threads";
async function main(): Promise<void> {
  const w = new Worker("./job.fsh", { workerData: { n: 5 } });
  const _e = new Worker("1 + 1", { eval: true });
  await w.terminate();
}
`,
      ids,
    );
    const calls = nodeWorkerCalls(mainStmts);
    assert(calls.length === 1 && calls[0]!.path === "./job.fsh", "finds literal Worker path and skips eval");

    lowerNodeWorkers(ids, mainStmts, calls, [0]);
    const firstStmt = mainStmts.shift()!;
    assert(
      firstStmt.kind === "import" && firstStmt.module === "./job.fsh",
      "prepends side-effect import for worker module",
    );
    mainStmts.unshift(firstStmt);

    let workerStmts = parse(
      `import { parentPort, workerData } from "node:worker_threads";
async function main(): Promise<void> {
  if (parentPort !== null) parentPort.postMessage(workerData);
}
`,
      ids,
    );
    const entry = findNodeWorkerEntry(workerStmts, 2, 5);
    assert(
      entry !== undefined &&
        entry.num === 5 &&
        entry.name === "main" &&
        entry.async === true &&
        entry.params === 0,
      "findNodeWorkerEntry preserves assigned worker number num",
    );

    startNodeWorkers(ids, mainStmts, [entry!], 1);
    let sawNum5 = false;
    for (const s of mainStmts) {
      if (s.kind === "function" && s.name === "main" && s.body !== undefined) {
        for (const firstBody of s.body!) {
          if (
            firstBody.kind === "if" &&
            firstBody.cond.kind === "binary" &&
            firstBody.cond.right.kind === "int" &&
            firstBody.cond.right.value === 5n
          ) {
            sawNum5 = true;
          }
          break;
        }
      }
    }
    assert(
      sawNum5,
      "startNodeWorkers dispatches against entry.num rather than array index",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test(
  "new Worker spawns real child process with workerData, postMessage, for await, on(message), and terminate",
  async () => {
    const dir = scratch("fish-wt-real-");
    const computeScript = join(dir, "compute.py");
    const echoScript = join(dir, "echo.py");
    try {
      writeFileSync(
        computeScript,
        `#!/usr/bin/env python3
import json, os, socket, sys

sock_path = os.environ["FISH_NODE_WORKER_SOCKET"]
tid = int(os.environ["FISH_NODE_WORKER_THREAD_ID"])
data = json.loads(os.environ.get("FISH_NODE_WORKER_DATA", "null"))
env_data = json.loads(os.environ.get("FISH_NODE_WORKER_ENV_DATA", "{}") or "{}")

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sock_path)
f_in = s.makefile("r", encoding="utf-8")
f_out = s.makefile("w", encoding="utf-8")

factor = data["factor"]
f_out.write(json.dumps({
    "kind": "init",
    "tid": tid,
    "factor": factor,
    "envVal": json.loads(env_data["envKey"]) if "envKey" in env_data else None,
}) + "\\n")
f_out.flush()

for line in f_in:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    n = msg["n"]
    if n == 0:
        break
    f_out.write(json.dumps({"kind": "result", "value": n * factor}) + "\\n")
    f_out.flush()

f_out.close()
f_in.close()
s.close()
sys.exit(0)
`,
      );
      writeFileSync(
        echoScript,
        `#!/usr/bin/env python3
import json, os, socket

sock_path = os.environ["FISH_NODE_WORKER_SOCKET"]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sock_path)
f_in = s.makefile("r", encoding="utf-8")
f_out = s.makefile("w", encoding="utf-8")

for line in f_in:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    f_out.write(json.dumps({"echo": msg}) + "\\n")
    f_out.flush()
`,
      );
      chmodSync(computeScript, 0o755);
      chmodSync(echoScript, 0o755);

      setEnvironmentData("envKey", "propagated");

      // 1. Compute worker: workerData + postMessage + for await + clean exit 0.
      const w = new Worker<Json, { factor: i64 }>(computeScript, {
        workerData: { factor: 7 },
      });
      assert(w.threadId > 0, "worker threadId > 0");

      const exitCodes = shared<{ lock: Lock<i64[]> }>({
        lock: new Lock<i64[]>([]),
      });
      const onlineCount = shared<{ count: Atomic<i64> }>({
        count: new Atomic<i64>(0),
      });
      const exitCodesRef = exitCodes.clone();
      w.onExit(
        move (code) => {
          exitCodesRef.lock.update((xs) => {
            xs.push(code);
          });
        },
      );
      const onlineRef = onlineCount.clone();
      w.onOnline(
        move () => {
          onlineRef.count.add(1);
        },
      );

      // postMessage refuses non-empty transferList.
      let refusedPost = false;
      try {
        w.postMessage({ n: 1 }, [1]);
      } catch (e) {
        refusedPost =
          e instanceof TypeError && e.message.includes("transferList");
      }
      assert(refusedPost, "Worker.postMessage refuses transferList");

      w.postMessage({ n: 6 });
      w.postMessage({ n: 0 });

      let sawInit = false;
      let results: i64[] = [];
      for await (const msg of w) {
        if (msg.kind === "init") {
          sawInit =
            ((msg.tid as number) as i64) === w.threadId &&
            ((msg.factor as number) as i64) === 7 &&
            msg.envVal === "propagated";
        } else if (msg.kind === "result") {
          results.push((msg.value as number) as i64);
        }
      }
      const code1 = await w.terminate();
      assert(sawInit, "worker received workerData, threadId, and envData");
      assert(
        results.length === 1 && results[0] === 42,
        "worker computed 6 * 7 = 42",
      );
      assert(code1 === 0, "worker exited cleanly with 0");
      const exitSnap = exitCodes.lock.update((xs): i64[] => xs.clone());
      assert(
        exitSnap.length === 1 && exitSnap[0] === 0,
        "onExit fired with 0",
      );
      assert(onlineCount.count.load() === 1, "onOnline fired once");

      // 2. Echo worker: on("message") + terminate().
      const w2 = new Worker(echoScript);
      assert(w2.threadId > w.threadId, "monotonic threadId");
      const gotReply = new Channel<boolean>(1);
      const gotReplySend = gotReply.clone();
      w2.on(
        "message",
        move (msg) => {
          if (msg.echo === "ping") {
            gotReplySend.trySend(true);
            gotReplySend.close();
          }
        },
      );
      w2.postMessage("ping");
      const ok = await gotReply.receive();
      assert(ok === true, "echo worker replied via on(message)");
      const code2 = await w2.terminate();
      assert(code2 >= 0, "terminate returned exit code");
    } catch (e) {
      removed(dir);
      assert(false, `unexpected error: ${e.message}`);
    }
    removed(dir);
  },
  { timeout: 60_000 },
);
