// os: darwin
// os: linux
// expect: tty ok
// expect: stream ok
// expect: resize ok
// expect: kill group ok
// expect: close drop ok
// expect: errors ok
import { openPty } from "std:pty";
import { spawnSync } from "std:child_process";

declare function kill(pid: i32, sig: i32): i32;

async function testTtyAndOptions(): Promise<void> throws IoError {
  const env: { [name: string]: string } = {
    PATH: process.env.PATH ?? "/usr/bin:/bin",
    PTY_TEST_VAR: "fish_pty_ok",
  };
  using pty = openPty(
    "/bin/sh",
    [
      "-c",
      "test -t 0 && test -t 1 && echo TTY_YES; stty size; echo ENV=$PTY_TEST_VAR; pwd",
    ],
    {
      cwd: "/tmp",
      env,
      cols: 100,
      rows: 30,
    },
  );
  assert(pty.pid > 1, "pty pid should be positive");
  let output = "";
  const dec = new TextDecoder();
  for await (const chunk of pty) {
    output += dec.decode(chunk);
  }
  const exited = await pty.exited;
  assert(
    exited.code === 0,
    "expected exit code 0, got " + String(exited.code ?? -1),
  );
  assert(exited.signal === null, "expected null signal");
  assert(output.includes("TTY_YES"), "expected child to see tty: " + output);
  assert(
    output.includes("30 100"),
    "expected initial stty size 30 100: " + output,
  );
  assert(
    output.includes("ENV=fish_pty_ok"),
    "expected env var in child: " + output,
  );
  assert(output.includes("/tmp"), "expected cwd /tmp in child: " + output);
  console.log("tty ok");
}

async function testLiveStreamAndWrite(): Promise<void> throws IoError {
  using pty = openPty(
    "/bin/sh",
    ["-c", "stty -echo; echo READY; read line; echo GOT:$line"],
    { cols: 80, rows: 24 },
  );
  let output = "";
  let sent = false;
  const dec = new TextDecoder();
  for await (const chunk of pty) {
    output += dec.decode(chunk);
    if (!sent && output.includes("READY")) {
      sent = true;
      const written = await pty.write("hello-from-parent\n");
      assert(written === 18, "expected 18 bytes written");
    }
  }
  const exited = await pty.exited;
  assert(exited.code === 0, "expected exit code 0");
  assert(
    output.includes("GOT:hello-from-parent"),
    "expected interactive response: " + output,
  );
  console.log("stream ok");
}

async function testResize(): Promise<void> throws IoError {
  using pty = openPty(
    "/bin/sh",
    ["-c", "stty -echo; echo READY; read _; stty size"],
    { cols: 80, rows: 24 },
  );
  let output = "";
  let resized = false;
  const dec = new TextDecoder();
  for await (const chunk of pty) {
    output += dec.decode(chunk);
    if (!resized && output.includes("READY")) {
      resized = true;
      pty.resize(132, 42);
      await pty.write("\n");
    }
  }
  const exited = await pty.exited;
  assert(exited.code === 0, "expected exit code 0 after resize");
  assert(
    output.includes("42 132"),
    "expected resized stty size 42 132: " + output,
  );
  console.log("resize ok");
}

async function testKillProcessGroup(): Promise<void> throws IoError {
  using pty = openPty("/bin/sh", ["-c", "sleep 60 & echo CHILD:$!; wait"], {
    cols: 80,
    rows: 24,
  });
  let output = "";
  let childPid: i64 = 0;
  const dec = new TextDecoder();
  for await (const chunk of pty) {
    output += dec.decode(chunk);
    if (childPid === 0) {
      const m = /CHILD:(\d+)/.exec(output);
      if (m !== null) {
        childPid = parseInt(m[1]) ?? 0;
        pty.kill("SIGTERM");
      }
    }
  }
  const exited = await pty.exited;
  assert(childPid > 1, "expected background child pid");
  assert(
    exited.signal === "SIGTERM" || exited.code === 143,
    "expected SIGTERM exit, got code=" +
      String(exited.code ?? -1) +
      " signal=" +
      (exited.signal ?? "null"),
  );
  // Wait briefly for the background process in the killed process group to be gone.
  let alive = true;
  for (let i = 0; i < 20; i++) {
    if (unsafe { kill(childPid as i32, 0) } !== 0) {
      alive = false;
      break;
    }
    await sleep(10);
  }
  assert(!alive, "expected background child in process group to be terminated");
  console.log("kill group ok");
}

async function testCloseAndNoFdLeak(): Promise<void> throws IoError {
  {
    using pty = openPty("/bin/sh", ["-c", "sleep 30"], { cols: 80, rows: 24 });
    // Spawn another unrelated child while the PTY is open: FD_CLOEXEC prevents descriptor leak.
    const other = spawnSync("/bin/sh", ["-c", "echo OTHER_OK"]);
    assert(other.status === 0, "unrelated child should succeed");
    pty.kill("SIGKILL");
    pty.close();
    assert(pty.closed, "expected pty.closed to be true after close()");
    // Closing a second time must be a safe no-op.
    pty.close();
    const exited = await pty.exited;
    assert(
      exited.signal === "SIGKILL" || exited.code !== null,
      "expected exited to resolve after kill+close",
    );
  }
  console.log("close drop ok");
}

async function testErrors(): Promise<void> {
  let emptyFailed = false;
  try {
    const _p = openPty("");
  } catch (e) {
    emptyFailed = e.code === "EINVAL";
  }
  assert(emptyFailed, "expected empty command to throw EINVAL");

  let sizeFailed = false;
  try {
    const _p = openPty("/bin/true", [], { cols: 0, rows: 24 });
  } catch (e) {
    sizeFailed = e.code === "EINVAL";
  }
  assert(sizeFailed, "expected invalid cols to throw EINVAL");
  console.log("errors ok");
}

async function main(): Promise<void> throws IoError {
  await testTtyAndOptions();
  await testLiveStreamAndWrite();
  await testResize();
  await testKillProcessGroup();
  await testCloseAndNoFdLeak();
  await testErrors();
}
