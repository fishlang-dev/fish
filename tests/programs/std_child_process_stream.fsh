// expect: live: line1_before_exit=true lines=line1|line2 code=0
// expect: utf8: split_ok=true no_fffd=true eof_flush=true code=0
// expect: concurrent: out=163840 err=163840 code=0
// expect: slow_and_break: slow_len=131072 slow_code=0 break_code=0
// expect: unread: code=0
// expect: deferred_attach: stdin_len=98304 stdin_code=0 signal_len=98304 signal_code=0
// expect: compat: response=hello-response exec=exec-ok sync=sync-ok
// Tests streaming stdout/stderr on std:child_process spawn: live arrival before child exit,
// multi-byte UTF-8 sequences split across reads and truncated at EOF, concurrent >128KB stdout
// and stderr without deadlock, bounded slow-reader backpressure and early break, unread >128KB
// output draining cleanly, and unchanged exec / spawnSync / Response(child.stdout) compatibility.
import {
  exec,
  ExecException,
  spawn,
  spawnSync,
  type ChildProcess,
} from "std:child_process";

async function collect(stream: Dyn<AsyncGenerator<string>>): Promise<string> {
  let parts: string[] = [];
  for await (const chunk of stream) parts.push(chunk);
  return parts.join("");
}

async function testLiveArrival(): Promise<void> throws IoError {
  const child = spawn("sh", [
    "-c",
    "printf 'line1\\n'; read gate; printf 'line2\\n'",
  ]);
  let sawLine1BeforeExit = false;
  let all = "";
  for await (const chunk of child.stdout) {
    all = all + chunk;
    if (!sawLine1BeforeExit && all.includes("line1\n")) {
      sawLine1BeforeExit = child.exitCode === null;
      await child.stdin.end("go\n");
    }
  }
  const code = await child.exited;
  const lines = all.trim().split("\n").join("|");
  console.log(
    `live: line1_before_exit=${sawLine1BeforeExit} lines=${lines} code=${code}`,
  );
}

async function feedUtf8Gates(
  child: Ref<ChildProcess>,
): Promise<i64> throws IoError {
  await sleep(30);
  await child.stdin.write("1\n");
  await sleep(30);
  await child.stdin.end("2\n");
  return 2;
}

async function testUtf8Split(): Promise<void> throws IoError {
  // Emit a 4-byte emoji (U+1F600: F0 9F 98 80) and a 3-byte CJK char (U+9B5A: E9 AD 9A)
  // split mid-sequence across separate writes gated by stdin so each half arrives in its own read.
  const child = spawn("sh", [
    "-c",
    "printf '\\360\\237'; read a; printf '\\230\\200\\351\\255'; read b; printf '\\232'",
  ]);
  const [out, sent] = await Promise.all([
    collect(child.stdout),
    feedUtf8Gates(child),
  ]);
  const code = await child.exited;
  const splitOk = out === "\u{1F600}\u9B5A" && sent === 2;
  const noFffd = !out.includes("\uFFFD");

  // Incomplete trailing UTF-8 lead bytes at EOF must flush to U+FFFD cleanly.
  const trunc = spawn("sh", ["-c", "printf 'ok\\360\\237'"]);
  const truncOut = await collect(trunc.stdout);
  const truncCode = await trunc.exited;
  const eofFlush = truncOut === "ok\uFFFD" && truncCode === 0;

  console.log(
    `utf8: split_ok=${splitOk} no_fffd=${noFffd} eof_flush=${eofFlush} code=${code}`,
  );
}

async function testConcurrentLarge(): Promise<void> throws IoError {
  // Write 160KB (163840 bytes) to stdout and 160KB (163840 bytes) to stderr interleaved.
  const script =
    "chunk=$(printf '%01024d' 0); i=0; while [ $i -lt 160 ]; do printf '%s' \"$chunk\"; printf '%s' \"$chunk\" >&2; i=$((i+1)); done";
  const child = spawn("sh", ["-c", script]);
  const [out, err] = await Promise.all([
    collect(child.stdout),
    collect(child.stderr),
  ]);
  const code = await child.exited;
  console.log(`concurrent: out=${out.length} err=${err.length} code=${code}`);
}

async function testSlowReaderAndEarlyBreak(): Promise<void> throws IoError {
  // Slow reader consuming 128KB (131072 bytes) with small pauses between chunks.
  const script =
    "chunk=$(printf '%01024d' 0); i=0; while [ $i -lt 128 ]; do printf '%s' \"$chunk\"; i=$((i+1)); done";
  const slow = spawn("sh", ["-c", script]);
  let slowLen: usize = 0;
  let chunks = 0;
  for await (const chunk of slow.stdout) {
    slowLen = slowLen + chunk.length;
    chunks = chunks + 1;
    if (chunks <= 3) await sleep(10);
  }
  const slowCode = await slow.exited;

  // Early break after the first chunk of a >128KB stream must not panic or hang the child.
  const early = spawn("sh", ["-c", script]);
  for await (const _chunk of early.stdout) {
    break;
  }
  const breakCode = await early.exited;

  console.log(
    `slow_and_break: slow_len=${slowLen} slow_code=${slowCode} break_code=${breakCode}`,
  );
}

async function testUnreadOutput(): Promise<void> throws IoError {
  // Child writes >128KB to both stdout and stderr; parent reads neither stream and only awaits exited.
  const script =
    "chunk=$(printf '%01024d' 0); i=0; while [ $i -lt 160 ]; do printf '%s' \"$chunk\"; printf '%s' \"$chunk\" >&2; i=$((i+1)); done";
  const child = spawn("sh", ["-c", script]);
  const code = await child.exited;
  console.log(`unread: code=${code}`);
}

async function testDeferredAttachNoDrop(): Promise<void> throws IoError {
  // await child.stdin.end(...) followed by reading >64 KiB from child.stdout must drop zero bytes.
  const stdinScript =
    "read gate; chunk=$(printf '%01024d' 0); i=0; while [ $i -lt 96 ]; do printf '%s' \"$chunk\"; i=$((i+1)); done";
  const c1 = spawn("sh", ["-c", stdinScript]);
  await c1.stdin.end("go\n");
  await sleep(30);
  const out1 = await collect(c1.stdout);
  const code1 = await c1.exited;

  // spawn(..., { signal }) with >64 KiB output read after a short delay must drop zero bytes.
  const ac = new AbortController();
  const sigScript =
    "chunk=$(printf '%01024d' 0); i=0; while [ $i -lt 96 ]; do printf '%s' \"$chunk\"; i=$((i+1)); done";
  const c2 = spawn("sh", ["-c", sigScript], { signal: ac.signal });
  await sleep(30);
  const out2 = await collect(c2.stdout);
  const code2 = await c2.exited;

  console.log(
    `deferred_attach: stdin_len=${out1.length} stdin_code=${code1} signal_len=${out2.length} signal_code=${code2}`,
  );
}

async function testCompat(): Promise<void> throws IoError | ExecException {
  const child = spawn("echo", ["hello-response"]);
  const resp = new Response(child.stdout);
  const respText = (await resp.text()).trim();
  const _code = await child.exited;

  const execRes = await exec("echo exec-ok");
  const syncRes = await spawnBlocking(() => spawnSync("echo", ["sync-ok"]));
  const syncText = new TextDecoder().decode(syncRes.stdout).trim();

  console.log(
    `compat: response=${respText} exec=${execRes.stdout.trim()} sync=${syncText}`,
  );
}

async function main(): Promise<void> throws IoError | ExecException {
  await testLiveArrival();
  await testUtf8Split();
  await testConcurrentLarge();
  await testSlowReaderAndEarlyBreak();
  await testUnreadOutput();
  await testDeferredAttachNoDrop();
  await testCompat();
}
