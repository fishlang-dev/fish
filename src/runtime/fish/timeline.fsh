// C-ABI Fish runtime unit for the runtime timeline Trace Event writer,
// matching src/runtime/timeline.c. Exports only C-ABI fsh_rt_timeline_* symbols
// so this module compiles cleanly as a standalone runtime object
// (`--lib --runtime-unit-obj --emit-obj`).
import { writeFileSync } from "std:fs";
import { argInt, TraceWriter } from "./timeline_core.fsh";

const TIMELINE_LOCK = new Lock<TraceWriter>(new TraceWriter(1));

function readUtf8Bytes(p: Ptr<u8>, len: i64): string {
  if (len <= 0 || unsafe { p.isNull() }) return "";
  let bytes: u8[] = [];
  for (let i: i64 = 0; i < len; i++) {
    bytes.push(unsafe { p.offset(i).read() });
  }
  return new TextDecoder().decode(bytes);
}

function instantScopeName(scope: i32): string {
  if (scope === 1) return "p";
  if (scope === 2) return "g";
  return "t";
}

// Resets the global timeline buffer for a new trace session under `pid`.
export function fsh_rt_timeline_reset(pid: i64): void {
  TIMELINE_LOCK.update((w) => {
    w.clear();
    w.pid = pid > 0 ? pid : 1;
  });
}

// Records a Chrome Trace Event thread_name metadata event for `tid`.
export function fsh_rt_timeline_set_thread_name(
  tid: i64,
  name: Ptr<u8>,
  nameLen: i64,
): void {
  const label = readUtf8Bytes(name, nameLen);
  TIMELINE_LOCK.update((w) => {
    w.registerThread(tid, label);
  });
}

// Records a duration-begin (`B`) event. Returns 1 if recorded, 0 if already flushed.
export function fsh_rt_timeline_begin(
  name: Ptr<u8>,
  nameLen: i64,
  cat: Ptr<u8>,
  catLen: i64,
  tid: i64,
  tsNs: i64,
): i32 {
  const evName = readUtf8Bytes(name, nameLen);
  const evCat = readUtf8Bytes(cat, catLen);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeBegin(evName, evCat, tid, tsNs);
  });
  return ok ? 1 : 0;
}

// Records a duration-end (`E`) event. Returns 1 if recorded, 0 if already flushed.
export function fsh_rt_timeline_end(
  name: Ptr<u8>,
  nameLen: i64,
  cat: Ptr<u8>,
  catLen: i64,
  tid: i64,
  tsNs: i64,
): i32 {
  const evName = readUtf8Bytes(name, nameLen);
  const evCat = readUtf8Bytes(cat, catLen);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeEnd(evName, evCat, tid, tsNs);
  });
  return ok ? 1 : 0;
}

// Records a complete (`X`) event. Returns 1 if recorded, 0 if already flushed.
export function fsh_rt_timeline_complete(
  name: Ptr<u8>,
  nameLen: i64,
  cat: Ptr<u8>,
  catLen: i64,
  tid: i64,
  tsNs: i64,
  durNs: i64,
): i32 {
  const evName = readUtf8Bytes(name, nameLen);
  const evCat = readUtf8Bytes(cat, catLen);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeComplete(evName, evCat, tid, tsNs, durNs);
  });
  return ok ? 1 : 0;
}

// Records an instant (`i`) event (`scope`: 0=thread, 1=process, 2=global).
export function fsh_rt_timeline_instant(
  name: Ptr<u8>,
  nameLen: i64,
  cat: Ptr<u8>,
  catLen: i64,
  tid: i64,
  tsNs: i64,
  scope: i32,
): i32 {
  const evName = readUtf8Bytes(name, nameLen);
  const evCat = readUtf8Bytes(cat, catLen);
  const sc = instantScopeName(scope);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeInstant(evName, evCat, tid, tsNs, sc);
  });
  return ok ? 1 : 0;
}

// Records a counter (`C`) event with a single integer metric.
export function fsh_rt_timeline_counter(
  name: Ptr<u8>,
  nameLen: i64,
  cat: Ptr<u8>,
  catLen: i64,
  tid: i64,
  tsNs: i64,
  key: Ptr<u8>,
  keyLen: i64,
  value: i64,
): i32 {
  const evName = readUtf8Bytes(name, nameLen);
  const evCat = readUtf8Bytes(cat, catLen);
  const argKey = readUtf8Bytes(key, keyLen);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeCounter(evName, evCat, tid, tsNs, [argInt(argKey, value)]);
  });
  return ok ? 1 : 0;
}

// Records a scheduler task spawn pair matching fsh_tl_spawn in src/runtime/timeline.c.
export function fsh_rt_timeline_spawn(
  taskId: i64,
  name: Ptr<u8>,
  nameLen: i64,
  site: Ptr<u8>,
  siteLen: i64,
  blocking: i32,
  tid: i64,
  createdNs: i64,
): i32 {
  const taskName = readUtf8Bytes(name, nameLen);
  const spawnSite = readUtf8Bytes(site, siteLen);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeSpawn(
      taskId,
      taskName,
      spawnSite,
      blocking !== 0,
      tid,
      createdNs,
    );
  });
  return ok ? 1 : 0;
}

// Records a scheduler task poll event matching fsh_tl_poll in src/runtime/timeline.c.
export function fsh_rt_timeline_poll(
  taskId: i64,
  name: Ptr<u8>,
  nameLen: i64,
  polls: i64,
  result: i32,
  preempted: i32,
  tid: i64,
  beganNs: i64,
  endedNs: i64,
): i32 {
  const taskName = readUtf8Bytes(name, nameLen);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writePoll(
      taskId,
      taskName,
      polls,
      result,
      preempted !== 0,
      tid,
      beganNs,
      endedNs,
    );
  });
  return ok ? 1 : 0;
}

// Records a scheduler task wake event matching fsh_tl_wake in src/runtime/timeline.c.
export function fsh_rt_timeline_wake(
  taskId: i64,
  name: Ptr<u8>,
  nameLen: i64,
  tid: i64,
  atNs: i64,
): i32 {
  const taskName = readUtf8Bytes(name, nameLen);
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeWake(taskId, taskName, tid, atNs);
  });
  return ok ? 1 : 0;
}

// Records a reactor I/O wait span event matching fsh_tl_io in src/runtime/timeline.c.
export function fsh_rt_timeline_io(
  taskId: i64,
  fd: i32,
  writing: i32,
  starting: i32,
  closing: i32,
  tid: i64,
  atNs: i64,
): i32 {
  let ok = false;
  TIMELINE_LOCK.update((w) => {
    ok = w.writeIo(
      taskId,
      fd,
      writing !== 0,
      starting !== 0,
      closing !== 0,
      tid,
      atNs,
    );
  });
  return ok ? 1 : 0;
}

// Returns the number of events currently buffered in the timeline writer.
export function fsh_rt_timeline_event_count(): i64 {
  let n: i64 = 0;
  TIMELINE_LOCK.update((w) => {
    n = w.count();
  });
  return n;
}

// Flushes the buffered Chrome Trace Event JSON to `path` (or FISH_TRACE_RUNTIME /
// `trace.<pid>.json` when `path` is empty), marks the trace written, and releases
// buffered event lines. Returns 1 on success, 0 on write failure.
export function fsh_rt_timeline_flush(path: Ptr<u8>, pathLen: i64): i32 {
  let target = readUtf8Bytes(path, pathLen);
  let payload = "";
  let pid: i64 = 1;
  TIMELINE_LOCK.update((w) => {
    pid = w.pid;
    payload = w.toJson();
    w.clear();
    w.markWritten();
  });
  if (target === "") {
    const envPath = process.env["FISH_TRACE_RUNTIME"];
    if (envPath !== undefined && envPath! !== "") target = envPath!;
    else target = `trace.${pid}.json`;
  }
  try {
    writeFileSync(target, payload);
    return 1;
  } catch (_e) {
    return 0;
  }
}
