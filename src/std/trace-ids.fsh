// Request IDs, and the ids and environment reads tracing, fetch and error reports share: every
// program that serves gets these, traced or not.
declare function fsh_rt_trace_ids(out: MutPtr<i64>, count: i64): void;
declare function fsh_rt_trace_env(name: Ptr<u8>): Ptr<u8>;
declare function fsh_rt_log_get(): i64;
declare function fsh_rt_log_set(request: i64): void;

// The request IDs of the requests being served, keyed by the number the task holding one carries,
// which only a number fits in.
// ponytail: a handler that panics leaves its entry behind; remove it where serve catches the
// panic if a server that panics often grows.
const __logIds = new Lock<Map<i64, string>>(new Map<i64, string>());
const __logNext = new Atomic(0);

// Whether a client's x-request-id is one to keep: visible ASCII, at most 128 characters.
function __logUsable(id: string): boolean {
  if (id.length === 0 || id.length > 128) return false;
  for (let i: usize = 0; i < id.length; i++) {
    const c = id.charCodeAt(i) as i64;
    if (c < 33 || c > 126) return false;
  }
  return true;
}

// Makes id the current task's request ID, giving the number it is kept under.
function __logBegin(id: string): i64 {
  const n = __logNext.add(1) + 1;
  __logIds.update((m) => {
    m.set(n, id);
  });
  unsafe {
    fsh_rt_log_set(n);
  }
  return n;
}

function __logEnd(n: i64): void {
  __logIds.update((m) => {
    m.delete(n);
  });
  unsafe {
    fsh_rt_log_set(0);
  }
}

// The request ID of the request the current task serves, or "" outside one.
function __logRequest(): string {
  const n = unsafe { fsh_rt_log_get() };
  if (n === 0) return "";
  return __logIds.update((m): string => {
    const id = m.get(n);
    return id === null ? "" : id.clone();
  });
}

function __traceFresh(): i64[] {
  let fresh: i64[] = [0, 0, 0];
  unsafe {
    fsh_rt_trace_ids(mutPtrOf(fresh[0]), 3);
  }
  return fresh;
}

function __traceEnv(name: string): string {
  const value = unsafe { fsh_rt_trace_env(cString(name)) };
  if (unsafe { value.isNull() }) return "";
  return unsafe { fromCString(value) };
}

// Each word as sixteen lowercase hex digits, as OTLP and traceparent write ids.
function __traceHex(words: Ref<i64[]>): string {
  const digits = new TextEncoder().encode("0123456789abcdef");
  let out: u8[] = [];
  for (const w of words)
    for (let shift: i64 = 60; shift >= 0; shift -= 4)
      out.push(digits[((w >> shift) & 15) as usize]);
  return new TextDecoder().decode(out);
}
