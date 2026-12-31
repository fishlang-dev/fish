// expect: argv_default: ok=true
// expect: argv_net_port: ok=true
// expect: refusals: count=22 docker_calls=0
// expect: exec_stream: live=true has_i=true out=chunk1|chunk2 err=err1|err2 code=7
// expect: exec_timeout: timed_out=true fast_out_ok=true fast_timed_out=false
// expect: logs: text_ok=true flags_ok=true stream_ok=true
// expect: dispose: close_rm=1 closed_exec_err=true using_rm=1 timeout_rm=1
// Tests std:services startContainer(), Container.exec(), Container.logs(), Container.logsStream(),
// safe-by-default flags, hard security refusals, and idempotent disposal using a fake docker
// binary on PATH so no live Docker daemon is required.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { spawnSync } from "std:child_process";
import {
  ServiceError,
  startContainer,
  type StartContainerOptions,
} from "std:services";

const FAKE_DOCKER = `#!/bin/sh
LOG="$FAKE_DOCKER_LOG"
case "$1" in
  run)
    printf 'RUN:' >> "$LOG"
    for a in "$@"; do
      printf ' %s' "$a" >> "$LOG"
    done
    printf '\\n' >> "$LOG"
    n=1
    if [ -f "$FAKE_DOCKER_SEQ" ]; then
      n=$(cat "$FAKE_DOCKER_SEQ")
      n=$((n + 1))
    fi
    printf '%s' "$n" > "$FAKE_DOCKER_SEQ"
    printf 'cid-fake-%s\\n' "$n"
    exit 0
    ;;
  exec)
    printf 'EXEC:' >> "$LOG"
    for a in "$@"; do
      printf ' %s' "$a" >> "$LOG"
    done
    printf '\\n' >> "$LOG"
    shift
    while [ $# -gt 0 ]; do
      case "$1" in
        -i|--workdir=*|--user=*) shift ;;
        -e) shift; shift ;;
        *) break ;;
      esac
    done
    cid="$1"
    shift
    cmd="$1"
    shift
    case "$cmd" in
      stream-live)
        printf 'chunk1\\n'
        printf 'err1\\n' >&2
        read gate
        printf 'chunk2\\n'
        printf 'err2\\n' >&2
        exit 7
        ;;
      slow)
        sleep 10
        exit 0
        ;;
      *)
        printf 'ran:%s:%s\\n' "$cid" "$cmd"
        exit 0
        ;;
    esac
    ;;
  logs)
    printf 'LOGS:' >> "$LOG"
    for a in "$@"; do
      printf ' %s' "$a" >> "$LOG"
    done
    printf '\\n' >> "$LOG"
    printf 'boot ok\\n'
    printf 'warn line\\n' >&2
    exit 0
    ;;
  rm)
    printf 'RM:' >> "$LOG"
    for a in "$@"; do
      printf ' %s' "$a" >> "$LOG"
    done
    printf '\\n' >> "$LOG"
    exit 0
    ;;
  *)
    printf 'unexpected docker subcommand: %s\\n' "$1" >&2
    exit 2
    ;;
esac
`;

async function readLog(path: string): Promise<string> {
  const p = path.clone();
  return await spawnBlocking(() => {
    try {
      return new TextDecoder().decode(readFileSync(p));
    } catch (_e) {
      return "";
    }
  });
}

async function clearLog(path: string): Promise<void> throws IoError {
  const p = path.clone();
  await spawnBlocking(() => writeFileSync(p, ""));
}

function countLinesMatching(text: string, needle: string): i64 {
  let count: i64 = 0;
  for (const line of text.split("\n")) {
    if (line.includes(needle)) count = count + 1;
  }
  return count;
}

async function expectTypeError(options: StartContainerOptions): Promise<i64> {
  try {
    const c = await startContainer(options);
    await c.close();
    return 0;
  } catch (e) {
    if (e instanceof TypeError) return 1;
    return 0;
  }
}

async function collect(stream: Dyn<AsyncGenerator<string>>): Promise<string> {
  let parts: string[] = [];
  for await (const chunk of stream) parts.push(chunk);
  return parts.join("");
}

class EnvCleanup {
  readonly dir: string;
  readonly prevPath: string;
  constructor(dir: string, prevPath: string) {
    this.dir = dir;
    this.prevPath = prevPath;
  }
  [Symbol.dispose](): void {
    process.env.PATH = this.prevPath;
    try {
      rmSync(this.dir, { recursive: true, force: true });
    } catch (_e) {}
  }
}

async function main(): Promise<void> throws IoError | ServiceError | TypeError {
  const dir = await spawnBlocking(() =>
    mkdtempSync("/tmp/fish-svc-container-"),
  );
  const binDir = `${dir}/bin`;
  const logFile = `${dir}/docker.log`;
  const seqFile = `${dir}/docker.seq`;
  const fakeDocker = `${binDir}/docker`;
  const prevPath = process.env.PATH ?? "";
  using _cleanup = new EnvCleanup(dir.clone(), prevPath.clone());

  const binDirCopy = binDir.clone();
  const fakeDockerCopy = fakeDocker.clone();
  const logFileCopy = logFile.clone();
  const sockLink = `${dir}/sock-link`;
  const sockLinkCopy = sockLink.clone();
  await spawnBlocking(() => {
    const _mk = spawnSync("mkdir", ["-p", binDirCopy]);
    writeFileSync(fakeDockerCopy, FAKE_DOCKER);
    writeFileSync(logFileCopy, "");
    const _ch = spawnSync("chmod", ["+x", fakeDockerCopy]);
    const _ln = spawnSync("ln", ["-s", "/var/run/docker.sock", sockLinkCopy]);
  });

  process.env.FAKE_DOCKER_LOG = logFile;
  process.env.FAKE_DOCKER_SEQ = seqFile;
  process.env.PATH = `${binDir}:${prevPath}`;

  // 1. Default safe argv: --network=none, :ro by default, :rw only when readOnly: false,
  //    resource limits, env, workdir, no -p when no ports given, no --privileged.
  const c1 = await startContainer({
    image: "alpine:3",
    mounts: [
      { source: "/host/src", target: "/work" },
      { source: "/host/out", target: "/out", readOnly: false },
    ],
    cpus: 1.5,
    memory: "256m",
    pidsLimit: 64,
    workdir: "/work",
    env: { FOO: "bar" },
    command: ["sleep", "60"],
  });
  const runLog1 = await readLog(logFile);
  const defaultOk =
    runLog1.includes("RUN: run -d --label fish.services=") &&
    runLog1.includes(" --network=none ") &&
    runLog1.includes(" --cpus=1.5 ") &&
    runLog1.includes(" --memory=256m ") &&
    runLog1.includes(" --pids-limit=64 ") &&
    runLog1.includes(" --workdir=/work ") &&
    runLog1.includes(" -v /host/src:/work:ro ") &&
    runLog1.includes(" -v /host/out:/out:rw ") &&
    runLog1.includes(" -e FOO=bar ") &&
    runLog1.includes(" alpine:3 sleep 60") &&
    !runLog1.includes(" -p ") &&
    !runLog1.includes("--privileged");
  console.log(`argv_default: ok=${defaultOk}`);
  await c1.close();

  // 2. Explicit network and port publishing.
  await clearLog(logFile);
  const c2 = await startContainer({
    image: "alpine:3",
    network: "app-net",
    ports: [{ container: 8080, host: 18080 }],
  });
  const c3 = await startContainer({
    image: "alpine:3",
    network: true,
  });
  const runLog2 = await readLog(logFile);
  const netPortOk =
    runLog2.includes(" --network=app-net ") &&
    runLog2.includes(" -p 127.0.0.1:18080:8080 ") &&
    countLinesMatching(runLog2, "--network=none") === 0;
  console.log(`argv_net_port: ok=${netPortOk}`);
  await c2.close();
  await c3.close();

  // 3. Hard security refusals: none should invoke docker.
  await clearLog(logFile);
  let refused: i64 = 0;
  refused =
    refused + (await expectTypeError({ image: "alpine:3", privileged: true }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [
        { source: "/var/run/docker.sock", target: "/var/run/docker.sock" },
      ],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "/tmp/a", target: "/run/DOCKER.SOCK" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "/var/run", target: "/mnt" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "/var/run/", target: "/mnt" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "/run", target: "/mnt" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "/", target: "/mnt" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "/var/run/../run", target: "/mnt" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: sockLink, target: "/mnt/sock" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "/tmp/a:rw", target: "/work" }],
    }));
  refused =
    refused +
    (await expectTypeError({
      image: "alpine:3",
      mounts: [{ source: "-v", target: "/work" }],
    }));
  refused = refused + (await expectTypeError({ image: "" }));
  refused = refused + (await expectTypeError({ image: "--privileged" }));
  refused = refused + (await expectTypeError({ image: "alpine\0:3" }));
  refused =
    refused + (await expectTypeError({ image: "alpine:3", name: "--bad" }));
  refused =
    refused + (await expectTypeError({ image: "alpine:3", network: "--host" }));
  refused = refused + (await expectTypeError({ image: "alpine:3", cpus: 0 }));
  refused =
    refused + (await expectTypeError({ image: "alpine:3", cpus: -0.5 }));
  refused =
    refused + (await expectTypeError({ image: "alpine:3", memory: "0m" }));
  refused =
    refused + (await expectTypeError({ image: "alpine:3", memory: "bogus" }));
  refused =
    refused + (await expectTypeError({ image: "alpine:3", pidsLimit: 0 }));
  refused =
    refused + (await expectTypeError({ image: "alpine:3", timeoutMs: 0 }));
  const refusalCalls = countLinesMatching(await readLog(logFile), "RUN:");
  console.log(`refusals: count=${refused} docker_calls=${refusalCalls}`);

  // 4. Streaming exec(): chunk1 arrives before exit while gated on stdin, stderr streams too.
  await clearLog(logFile);
  const c4 = await startContainer({ image: "alpine:3" });
  const proc = c4.exec("stream-live", []);
  let sawLive = false;
  let outParts: string[] = [];
  const errTask = spawn(collect(proc.stderr));
  for await (const chunk of proc.stdout) {
    outParts.push(chunk);
    if (!sawLive && outParts.join("").includes("chunk1\n")) {
      sawLive = proc.exitCode === null;
      await proc.endStdin("go\n");
    }
  }
  const errText = await errTask;
  const exitCode = await proc.exited;
  const execLog = await readLog(logFile);
  const hasI = execLog.includes(`EXEC: exec -i ${c4.id} stream-live`);
  const outLines = outParts.join("").trim().split("\n").join("|");
  const errLines = errText.trim().split("\n").join("|");
  console.log(
    `exec_stream: live=${sawLive} has_i=${hasI} out=${outLines} err=${errLines} code=${exitCode}`,
  );

  // 5. Exec timeout stops the process and sets timedOut; fast exec with long timeout
  //    where only stdout is drained does not leak the timer or falsely set timedOut.
  const slowProc = c4.exec("slow", [], { timeoutMs: 120 });
  const slowRes = await slowProc.collect();
  const fastProc = c4.exec("fast", [], { timeoutMs: 30000 });
  let fastOut = "";
  for await (const chunk of fastProc.stdout) fastOut = fastOut + chunk;
  const fastOutOk = fastOut.includes(`ran:${c4.id}:fast`);
  console.log(
    `exec_timeout: timed_out=${slowRes.timedOut} fast_out_ok=${fastOutOk} fast_timed_out=${fastProc.timedOut}`,
  );

  // 6. logs() and logsStream().
  await clearLog(logFile);
  const logText = await c4.logs({
    tail: 10,
    timestamps: true,
    since: "5m",
  });
  const logsArgv = await readLog(logFile);
  const textOk = logText.includes("boot ok") && logText.includes("warn line");
  const flagsOk =
    logsArgv.includes("LOGS: logs") &&
    logsArgv.includes(" --timestamps ") &&
    logsArgv.includes(" --tail=10 ") &&
    logsArgv.includes(" --since=5m ") &&
    logsArgv.includes(` ${c4.id}`);
  const streamProc = c4.logsStream({ follow: true });
  let streamed = "";
  for await (const chunk of streamProc.stdout) streamed = streamed + chunk;
  const _streamCode = await streamProc.exited;
  const streamOk = streamed.includes("boot ok");
  console.log(
    `logs: text_ok=${textOk} flags_ok=${flagsOk} stream_ok=${streamOk}`,
  );

  // 7. Disposal: idempotent close(), using scope, and container timeoutMs.
  await clearLog(logFile);
  await c4.close();
  await c4.close();
  const closeRm = countLinesMatching(
    await readLog(logFile),
    `RM: rm -f ${c4.id}`,
  );
  let closedExecErr = false;
  try {
    const _p = c4.exec("echo", ["hi"]);
  } catch (e) {
    if (e instanceof ServiceError) closedExecErr = true;
  }

  await clearLog(logFile);
  let scopedId: string;
  {
    using scoped = await startContainer({ image: "alpine:3" });
    scopedId = scoped.id.clone();
  }
  const usingRm = countLinesMatching(
    await readLog(logFile),
    `RM: rm -f ${scopedId}`,
  );

  await clearLog(logFile);
  const timed = await startContainer({ image: "alpine:3", timeoutMs: 120 });
  await sleep(300);
  const timeoutRm = countLinesMatching(
    await readLog(logFile),
    `RM: rm -f ${timed.id}`,
  );
  await timed.close();
  console.log(
    `dispose: close_rm=${closeRm} closed_exec_err=${closedExecErr} using_rm=${usingRm} timeout_rm=${timeoutRm}`,
  );
}
