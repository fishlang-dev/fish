// Unit tests for async exec and execFile in node:child_process and lint rule G14.
import {
  exec,
  execFile,
  ExecException,
  type ExecOptions,
  type ExecResult,
} from "../../src/std/modules/child_process-exec.fsh";
import { explainRule, LINT_RULES } from "../../src/lintrules.fsh";
import { shellExecHits } from "../../src/needless.fsh";
import { parse } from "../../src/parser.fsh";
import { RULES } from "../../src/rules.fsh";
import { STD_MODULES } from "../../src/std.fsh";
import { same } from "./support.fsh";

async function mustExecFile(
  file: string,
  args: string[] = [],
  options: ExecOptions = {},
): Promise<ExecResult> {
  try {
    return await execFile(file, args, options);
  } catch (e) {
    assert(false, `unexpected execFile error: ${e.message}`);
    return { stdout: "", stderr: "" };
  }
}

async function mustExec(
  command: string,
  options: ExecOptions = {},
): Promise<ExecResult> {
  try {
    return await exec(command, options);
  } catch (e) {
    assert(false, `unexpected exec error: ${e.message}`);
    return { stdout: "", stderr: "" };
  }
}

test("child_process std bundle includes exec and execFile and excludes fork", () => {
  const src = STD_MODULES["child_process"] ?? "";
  assert(src.includes("export async function exec("), "exports exec");
  assert(src.includes("export async function execFile("), "exports execFile");
  assert(!src.includes("export function fork("), "fork stays out");
});

test(
  "execFile captures stdout and stderr without invoking a shell",
  async () => {
    const ok = await mustExecFile("echo", ["hello", "world"]);
    same(ok.stdout, "hello world\n", "stdout");
    same(ok.stderr, "", "stderr");

    // Spaces and shell metacharacters must be passed literally, never interpreted by a shell.
    const meta = await mustExecFile("printf", [
      "%s|%s|%s",
      "a b",
      "$(echo nope); echo injected",
      "$HOME > /dev/null",
    ]);
    same(
      meta.stdout,
      "a b|$(echo nope); echo injected|$HOME > /dev/null",
      "metacharacters passed literally",
    );
    same(meta.stderr, "", "no stderr");

    // Both stdout and stderr captured.
    const both = await mustExecFile("/bin/sh", [
      "-c",
      "printf out; printf err >&2",
    ]);
    same(both.stdout, "out", "captured stdout");
    same(both.stderr, "err", "captured stderr");

    // Concurrent execFile calls must not inherit each other's pipe write-ends or hang.
    const [c1, c2, c3] = await Promise.all([
      mustExecFile("/bin/sh", ["-c", "sleep 0.1; printf slow"]),
      mustExecFile("printf", ["fast-1"]),
      mustExecFile("printf", ["fast-2"]),
    ]);
    same(c1.stdout, "slow", "concurrent slow child");
    same(c2.stdout, "fast-1", "concurrent fast-1 child");
    same(c3.stdout, "fast-2", "concurrent fast-2 child");
  },
  { timeout: 30_000 },
);

test(
  "execFile honors cwd, env, stdio, and encoding options",
  async () => {
    const inRoot = await mustExecFile("pwd", [], {
      cwd: "/",
      encoding: "utf8",
    });
    same(inRoot.stdout.trim(), "/", "cwd /");

    const withEnv = await mustExecFile("printenv", ["FISH_EXEC_TEST_VAR"], {
      env: { FISH_EXEC_TEST_VAR: "hello-env" },
    });
    same(withEnv.stdout, "hello-env\n", "env passed to child");

    const ignored = await mustExecFile("echo", ["silent"], {
      stdio: "ignore",
    });
    same(ignored.stdout, "", "stdio ignore suppresses captured stdout");
    same(ignored.stderr, "", "stdio ignore suppresses captured stderr");

    let badEncoding = false;
    try {
      await execFile("echo", ["hi"], { encoding: "latin1" });
    } catch (e) {
      badEncoding = e.message.includes("Unknown or unsupported encoding");
    }
    assert(badEncoding, "unsupported encoding should throw");
  },
  { timeout: 30_000 },
);

test(
  "execFile rejects with ExecException on non-zero exit and timeout, and IoError on missing binary",
  async () => {
    let failed = false;
    try {
      await execFile("/bin/sh", [
        "-c",
        "printf partial; printf boom >&2; exit 7",
      ]);
    } catch (e) {
      if (e instanceof ExecException) {
        failed = true;
        same(`${e.code ?? -1}`, "7", "exit code");
        assert(e.signal === null, "no signal on normal exit");
        same(e.stdout, "partial", "error stdout");
        same(e.stderr, "boom", "error stderr");
        assert(
          e.message.includes("Command failed"),
          `unexpected message: ${e.message}`,
        );
      }
    }
    assert(failed, "non-zero exit should throw ExecException");

    let timedOut = false;
    try {
      await execFile("sleep", ["5"], { timeout: 100, killSignal: "SIGKILL" });
    } catch (e) {
      if (e instanceof ExecException) {
        timedOut = true;
        assert(e.killed, "timed out process should be marked killed");
        assert(e.code === null, "timed out process has null exit code");
        same(e.signal ?? "", "SIGKILL", "killSignal honored");
        assert(
          e.message.includes("timed out"),
          `unexpected timeout message: ${e.message}`,
        );
      }
    }
    assert(timedOut, "timeout should throw ExecException");

    let missing = false;
    try {
      await execFile("no-such-fish-exec-binary-xyz", []);
    } catch (e) {
      if (e instanceof IoError) {
        missing = e.code === "ENOENT";
      }
    }
    assert(missing, "missing binary should throw IoError ENOENT");

    let exceeded = false;
    try {
      await execFile("printf", ["0123456789abcdef"], { maxBuffer: 8 });
    } catch (e) {
      if (e instanceof IoError) {
        exceeded = e.code === "ERR_CHILD_PROCESS_STDIO_MAXBUFFER";
      }
    }
    assert(exceeded, "maxBuffer overflow should throw maxBuffer IoError");

    // Unbounded noisy child without a timeout must be killed promptly once maxBuffer is exceeded.
    let noisyExceeded = false;
    const startMs = Date.now();
    try {
      await execFile(
        "/bin/sh",
        ["-c", "while true; do printf '0123456789'; done"],
        { maxBuffer: 128 },
      );
    } catch (e) {
      if (e instanceof IoError) {
        noisyExceeded = e.code === "ERR_CHILD_PROCESS_STDIO_MAXBUFFER";
      }
    }
    const elapsedMs = Date.now() - startMs;
    assert(noisyExceeded, "noisy child should throw maxBuffer IoError");
    assert(
      elapsedMs < 5000,
      `noisy child took too long to terminate: ${elapsedMs}ms`,
    );

    // Empty shell option must not invoke a shell.
    const emptyShell = await mustExecFile("printf", ["%s", "$(echo nope)"], {
      shell: "",
    });
    same(
      emptyShell.stdout,
      "$(echo nope)",
      "empty shell string does not invoke shell",
    );
  },
  { timeout: 30_000 },
);

test(
  "exec runs shell commands with pipes, redirects, timeout, and non-zero exit",
  async () => {
    const piped = await mustExec("printf 'one\\ntwo\\nthree\\n' | wc -l");
    same(piped.stdout.trim(), "3", "pipe through shell");
    same(piped.stderr, "", "no stderr");

    const arith = await mustExec("printf '%d' $((6 * 7))");
    same(arith.stdout, "42", "shell arithmetic");

    const redirected = await mustExec("printf 'err-msg' >&2");
    same(redirected.stdout, "", "redirected stdout empty");
    same(redirected.stderr, "err-msg", "redirected stderr captured");

    let failed = false;
    try {
      await exec("printf 'before'; printf 'nope' >&2; exit 5");
    } catch (e) {
      if (e instanceof ExecException) {
        failed = true;
        same(`${e.code ?? -1}`, "5", "exec exit code");
        same(e.stdout, "before", "exec error stdout");
        same(e.stderr, "nope", "exec error stderr");
      }
    }
    assert(failed, "exec non-zero exit should throw ExecException");

    let timedOut = false;
    try {
      await exec("sleep 5", { timeout: 100 });
    } catch (e) {
      if (e instanceof ExecException) {
        timedOut = true;
        assert(e.killed, "exec timeout marks killed");
        assert(e.signal !== null, "exec timeout records signal");
      }
    }
    assert(timedOut, "exec timeout should throw ExecException");
  },
  { timeout: 30_000 },
);

function lintExec(src: string) {
  let ids = { last: 0 as usize };
  try {
    return shellExecHits(parse(src, ids));
  } catch (e) {
    assert(false, `parse failed: ${e.message}`);
    return [];
  }
}

test("lint rule G14 flags child_process exec calls and steers toward execFile", () => {
  assert(RULES.includes("G14"), "G14 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "G14"),
    "G14 is in LINT_RULES",
  );
  const explanation = explainRule("G14");
  assert(
    explanation !== undefined && explanation.includes("execFile"),
    "G14 has an explanation mentioning execFile",
  );

  // Fires on static and dynamic exec(...) from node:child_process.
  const direct = lintExec(`
import { exec, execFile } from "node:child_process";
async function run(name: string) {
  await exec("ls -la");
  await exec(\`echo \${name}\`);
  await execFile("ls", ["-la"]);
}
`);
  same(`${direct.length}`, "2", "two exec calls flagged, execFile not flagged");
  same(direct[0]!.rule, "G14", "first hit rule");
  same(direct[0]!.key ?? "", "needless.shellExec", "static command key");
  same(direct[1]!.rule, "G14", "second hit rule");
  same(
    direct[1]!.key ?? "",
    "needless.shellExecDynamic",
    "dynamic command key",
  );

  // Fires on aliased and namespace imports from std:child_process and child_process.
  const aliased = lintExec(`
import { exec as runShell } from "std:child_process";
import * as cp from "child_process";
async function go(arg: string) {
  await runShell("echo hi");
  await cp.exec(arg);
  await cp.execFile("echo", [arg]);
}
`);
  same(`${aliased.length}`, "2", "aliased and namespace exec flagged");
  same(aliased[0]!.key ?? "", "needless.shellExec", "aliased static key");
  same(
    aliased[1]!.key ?? "",
    "needless.shellExecDynamic",
    "namespace dynamic key",
  );

  // Does not fire on execFile alone or unrelated exec methods.
  const clean = lintExec(`
import { execFile } from "node:child_process";
async function safe() {
  const m = /foo/.exec("foobar");
  await execFile("echo", [m !== null ? "yes" : "no"]);
}
`);
  same(`${clean.length}`, "0", "execFile and regex.exec are not flagged");
});
