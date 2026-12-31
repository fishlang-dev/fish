// Tests for process-group stop (`child.stop({ grace })`), cancellation cleanup,
// refusal when sharing this process's group, already-exited handling, and leak freedom.
import {
  killProcessGroup,
  spawn as spawnChild,
  stopProcessGroup,
  type ChildExit,
  type ChildProcess,
} from "../../src/std/modules/child_process-stop.fsh";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";

declare function fsh_rt_kill(pid: i64, signal: i64): i64;

function isPidAlive(pid: i64): boolean {
  if (pid <= 0) return false;
  return unsafe { fsh_rt_kill(pid, 0) } === 0;
}

async function waitForPidFile(
  path: string,
  timeoutMs: i64 = 3000,
): Promise<i64> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (existsSync(path)) {
      try {
        const raw = readFileSync(path, "utf8").trim();
        if (raw.length > 0) {
          const parsed = parseInt(raw, 10) as i64;
          if (parsed > 0) return parsed;
        }
      } catch (_e) {}
    }
    await sleep(15);
  }
  assert(false, "timed out waiting for pid file: " + path);
  return 0;
}

async function waitUntilDead(
  pid: i64,
  timeoutMs: i64 = 2000,
): Promise<boolean> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (!isPidAlive(pid)) return true;
    await sleep(15);
  }
  return !isPidAlive(pid);
}

test(
  "child.stop sends SIGTERM to whole process group and kills grandchild",
  async () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-child-stop-term-"));
      const pidFile = join(dir, "gpid");
      const child = spawnChild(
        "sh",
        ["-c", `sleep 30 & echo $! > "${pidFile}"; wait`],
        { processGroup: true, stdio: "ignore" },
      );
      assert(child.ownGroup, "child should be in its own process group");
      const gpid = await waitForPidFile(pidFile);
      assert(isPidAlive(gpid), "grandchild should be alive before stop()");

      const exit = await child.stop({ grace: 500 });
      assert(exit.code === null, `expected null exit code, got ${exit.code ?? -1}`);
      assert(
        exit.signal === "SIGTERM",
        `expected SIGTERM, got ${exit.signal ?? "null"}`,
      );
      const dead = await waitUntilDead(gpid);
      assert(dead, `grandchild ${gpid} should be dead after SIGTERM stop`);
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 15_000 },
);

test(
  "child.stop escalates to SIGKILL after grace when SIGTERM is ignored",
  async () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-child-stop-kill-"));
      const pidFile = join(dir, "gpid");
      const child = spawnChild(
        "sh",
        ["-c", `trap "" TERM; sleep 30 & echo $! > "${pidFile}"; wait`],
        { processGroup: true, stdio: "ignore" },
      );
      const gpid = await waitForPidFile(pidFile);
      assert(isPidAlive(gpid), "grandchild should be alive before stop()");

      const started = Date.now();
      const exit = await child.stop({ grace: 150 });
      const elapsed = Date.now() - started;

      assert(
        elapsed >= 100,
        `expected grace wait before SIGKILL, elapsed=${elapsed}ms`,
      );
      assert(exit.code === null, `expected null exit code, got ${exit.code ?? -1}`);
      assert(
        exit.signal === "SIGKILL",
        `expected SIGKILL, got ${exit.signal ?? "null"}`,
      );
      const dead = await waitUntilDead(gpid);
      assert(dead, `grandchild ${gpid} should be dead after SIGKILL stop`);
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 15_000 },
);

test(
  "child.stop with grace 0 escalates to SIGKILL immediately (with detached: true)",
  async () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-child-stop-zero-"));
      const pidFile = join(dir, "gpid");
      const child = spawnChild(
        "sh",
        ["-c", `trap "" TERM; sleep 30 & echo $! > "${pidFile}"; wait`],
        { detached: true, stdio: "ignore" },
      );
      assert(child.ownGroup, "detached child should be in its own group");
      const gpid = await waitForPidFile(pidFile);
      assert(isPidAlive(gpid), "grandchild should be alive before stop()");

      const exit = await child.stop({ grace: 0 });
      assert(exit.code === null, `expected null exit code, got ${exit.code ?? -1}`);
      assert(
        exit.signal === "SIGKILL",
        `expected SIGKILL, got ${exit.signal ?? "null"}`,
      );
      const dead = await waitUntilDead(gpid);
      assert(dead, `grandchild ${gpid} should be dead after grace 0 stop`);
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 15_000 },
);

test(
  "child.stop refuses a child sharing this process's group",
  async () => {
    try {
      const child = spawnChild("sleep", ["5"], { stdio: "ignore" });
      assert(!child.ownGroup, "default spawn shares this process's group");

      let stopErrorCode = "";
      let stopErrorMsg = "";
      try {
        const _exit = await child.stop({ grace: 50 });
        assert(false, "child.stop() should have refused shared process group");
      } catch (e) {
        stopErrorCode = e.code;
        stopErrorMsg = e.message;
      }
      assert(
        stopErrorCode === "EINVAL",
        `expected EINVAL, got ${stopErrorCode}: ${stopErrorMsg}`,
      );
      assert(
        stopErrorMsg.includes("process group"),
        `expected clear error message, got: ${stopErrorMsg}`,
      );

      let guardErrorCode = "";
      try {
        const _guard = child.stopOnCancel({ grace: 50 });
        assert(false, "stopOnCancel() should have refused shared process group");
      } catch (e) {
        guardErrorCode = e.code;
      }
      assert(
        guardErrorCode === "EINVAL",
        `expected EINVAL, got ${guardErrorCode}`,
      );

      // Clean up the child normally (without killing our own process group).
      child.kill("SIGKILL");
      const _code = await child.exited;
    } catch (e) {
      assert(false, e.message);
    }
  },
  { timeout: 10_000 },
);

test(
  "child.stop rejects negative grace and returns exit status for already-exited child",
  async () => {
    try {
      const child = spawnChild("sh", ["-c", "exit 42"], {
        processGroup: true,
        stdio: "ignore",
      });

      let badGraceCode = "";
      try {
        const _exit = await child.stop({ grace: -10 });
        assert(false, "negative grace should throw");
      } catch (e) {
        badGraceCode = e.code;
      }
      assert(
        badGraceCode === "ERR_INVALID_ARG_VALUE",
        `expected ERR_INVALID_ARG_VALUE, got ${badGraceCode}`,
      );

      const rawCode = await child.exited;
      assert(rawCode === 42, `expected exit code 42, got ${rawCode}`);

      const first = await child.stop({ grace: 500 });
      assert(first.code === 42, `expected code 42, got ${first.code ?? -1}`);
      assert(
        first.signal === null,
        `expected null signal, got ${first.signal ?? "null"}`,
      );

      const second = await child.stop({ grace: 500 });
      assert(
        second.code === 42,
        `expected code 42 on repeat, got ${second.code ?? -1}`,
      );
      assert(
        second.signal === null,
        `expected null signal on repeat, got ${second.signal ?? "null"}`,
      );
    } catch (e) {
      assert(false, e.message);
    }
  },
  { timeout: 10_000 },
);

async function awaitStopForRace(
  child: Ref<ChildProcess>,
  grace: i64,
): Promise<boolean> {
  try {
    const _r = await child.stop({ grace });
  } catch (_e) {}
  return true;
}

async function sleepForRace(ms: i64): Promise<boolean> {
  await sleep(ms);
  return false;
}

test(
  "cancelling a task awaiting child.stop still completes SIGTERM -> SIGKILL escalation",
  async () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-child-stop-cancel-"));
      const pidFile = join(dir, "gpid");
      const child = spawnChild(
        "sh",
        ["-c", `trap "" TERM; sleep 30 & echo $! > "${pidFile}"; wait`],
        { processGroup: true, stdio: "ignore" },
      );
      const gpid = await waitForPidFile(pidFile);
      assert(isPidAlive(gpid), "grandchild should be alive");

      // Drop the awaiting future after 30ms, well before the 150ms grace expires.
      const finishedBeforeTimeout = await Promise.race([
        awaitStopForRace(child, 150),
        sleepForRace(30),
      ]);
      assert(
        !finishedBeforeTimeout,
        "timeout should cancel the caller awaiting stop() mid-grace",
      );

      // The detached stop task must still escalate to SIGKILL and reap the child.
      const _code = await child.exited;
      assert(
        child.signalCode === "SIGKILL",
        `expected SIGKILL after cancelled stop(), got ${child.signalCode ?? "null"}`,
      );
      const dead = await waitUntilDead(gpid);
      assert(dead, `grandchild ${gpid} should be dead after cancelled stop()`);
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 15_000 },
);

async function guardedTask(pidFile: string): Promise<void> {
  try {
    const child = spawnChild(
      "sh",
      ["-c", `trap "" TERM; sleep 30 & echo $! > "${pidFile}"; wait`],
      { processGroup: true, stdio: "ignore" },
    );
    using _guard = child.stopOnCancel({ grace: 120 });
    await sleep(10_000);
  } catch (_e) {}
}

test(
  "cancelling a task with using child.stopOnCancel stops child and grandchild",
  async () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-child-stop-guard-"));
      const pidFile = join(dir, "gpid");
      const task = spawn(guardedTask(pidFile));
      const gpid = await waitForPidFile(pidFile);
      assert(isPidAlive(gpid), "grandchild should be alive while task runs");

      task.abort();
      const dead = await waitUntilDead(gpid, 3000);
      assert(dead, `grandchild ${gpid} should be dead after task.abort()`);
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 15_000 },
);

test(
  "spawn with AbortSignal stops child process group when signal aborts",
  async () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-child-stop-signal-"));
      const pidFile = join(dir, "gpid");
      const controller = new AbortController();
      const child = spawnChild(
        "sh",
        ["-c", `trap "" TERM; sleep 30 & echo $! > "${pidFile}"; wait`],
        {
          processGroup: true,
          stdio: "ignore",
          signal: controller.signal,
          stopGrace: 120,
        },
      );
      const gpid = await waitForPidFile(pidFile);
      assert(isPidAlive(gpid), "grandchild should be alive before abort");

      controller.abort();
      const _code = await child.exited;
      assert(
        child.signalCode === "SIGKILL",
        `expected SIGKILL after AbortSignal, got ${child.signalCode ?? "null"}`,
      );
      const dead = await waitUntilDead(gpid);
      assert(dead, `grandchild ${gpid} should be dead after AbortSignal`);
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 15_000 },
);

async function neverExit(): Promise<ChildExit> {
  return { code: 0, signal: null };
}

test(
  "killProcessGroup and stopProcessGroup reject unsafe pgid values without signalling",
  async () => {
    const unsafePgids: i64[] = [0, -1, 1, 2147483648, 4294967296];
    for (const bad of unsafePgids) {
      const errNo = killProcessGroup(bad, "SIGKILL");
      assert(
        errNo === 22,
        `expected EINVAL (22) from killProcessGroup(${bad}), got ${errNo}`,
      );

      let caughtCode = "";
      try {
        const _res = await stopProcessGroup(
          bad,
          () => neverExit(),
          () => false,
          { grace: 10 },
        );
        assert(false, `stopProcessGroup(${bad}) should have thrown`);
      } catch (e) {
        caughtCode = e.code;
      }
      assert(
        caughtCode === "EINVAL",
        `expected EINVAL from stopProcessGroup(${bad}), got ${caughtCode}`,
      );
    }
  },
  { timeout: 10_000 },
);
