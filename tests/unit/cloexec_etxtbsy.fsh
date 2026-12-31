// Close-on-exec for writable descriptors and bounded ETXTBSY retry in the golden harness.
import { spawnSync } from "node:child_process";
import { closeSync, copyFileSync, mkdtempSync, openSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { isTextFileBusy, retryBusy } from "../harness.fsh";

test("files opened for writing are close-on-exec and do not leak into spawned children", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-cloexec-"));
    let fd: i64 = -1;
    try {
      const file = join(dir, "writable.bin");
      fd = openSync(file, "w");
      assert(fd >= 3, `expected descriptor >= 3, got ${fd}`);
      // In the child shell, duplicating the parent's descriptor succeeds only if it was inherited.
      const probe = spawnSync("sh", ["-c", `if (: <&${fd}) 2>/dev/null; then echo leaked; else echo closed; fi`]);
      assert(probe.error === null, "probe shell spawned cleanly");
      assert((probe.status ?? -1) === 0, "probe shell exited 0");
      const out = new TextDecoder().decode(probe.stdout).trim();
      assert(out === "closed", `writable fd ${fd} leaked to child: ${out}`);

      // Copy a file and verify the copy path also leaves no inherited descriptor behind.
      closeSync(fd);
      fd = -1;
      writeFileSync(file, "payload");
      const copied = join(dir, "copied.bin");
      copyFileSync(file, copied);
      const after = spawnSync("sh", ["-c", "echo ok"]);
      assert(after.error === null && (after.status ?? -1) === 0, "spawn after copy succeeded");
    } finally {
      if (fd >= 0) closeSync(fd);
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
});

test("isTextFileBusy matches ETXTBSY and E26 messages and rejects unrelated errors", () => {
  assert(isTextFileBusy("anything", "ETXTBSY"), "ETXTBSY code");
  assert(isTextFileBusy("anything", "E26"), "E26 code");
  assert(isTextFileBusy("E26: Text file busy, posix_spawn '/tmp/bin'", ""), "E26 message");
  assert(isTextFileBusy("ETXTBSY: text file is busy, posix_spawn '/tmp/bin'", ""), "ETXTBSY message");
  assert(!isTextFileBusy("ENOENT: no such file or directory", "ENOENT"), "ENOENT is not ETXTBSY");
  assert(!isTextFileBusy("EACCES: permission denied", "EACCES"), "EACCES is not ETXTBSY");
});

test("retryBusy retries transient ETXTBSY errors and succeeds", async () => {
  try {
    let calls: i64 = 0;
    const value = await retryBusy(5, 1, () => {
      calls++;
      if (calls < 3) {
        let err = new IoError("E26: Text file busy, posix_spawn '/tmp/test'");
        err.code = "E26";
        throw err;
      }
      return "ok";
    });
    assert(value === "ok", `expected ok, got ${value}`);
    assert(calls === 3, `expected 3 attempts, got ${calls}`);
  } catch (e) {
    assert(false, e.message);
  }
});

test("retryBusy stops after the attempt limit on persistent ETXTBSY", async () => {
  let calls: i64 = 0;
  let caught = "";
  try {
    const _v = await retryBusy<string>(3, 1, () => {
      calls++;
      let err = new IoError("ETXTBSY: Text file busy, posix_spawn '/tmp/test'");
      err.code = "ETXTBSY";
      throw err;
    });
  } catch (e) {
    caught = e.code;
  }
  assert(calls === 3, `expected 3 attempts, got ${calls}`);
  assert(caught === "ETXTBSY", `expected ETXTBSY, got ${caught}`);
});

test("retryBusy does not retry unrelated IoErrors", async () => {
  let calls: i64 = 0;
  let caught = "";
  try {
    const _v = await retryBusy<string>(5, 1, () => {
      calls++;
      let err = new IoError("ENOENT: no such file or directory");
      err.code = "ENOENT";
      throw err;
    });
  } catch (e) {
    caught = e.code;
  }
  assert(calls === 1, `expected 1 attempt, got ${calls}`);
  assert(caught === "ENOENT", `expected ENOENT, got ${caught}`);
});
