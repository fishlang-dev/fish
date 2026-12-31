// Tracing: the spans serve and the std:trace module record, std:log's filter and entries, and their
// export to an OTLP collector, in a program that imports std:trace, std:log or std:metrics. Every
// name here is one no program writes; the modules hold the public ones.
declare function fsh_rt_trace_get(out: MutPtr<i64>): void;
declare function fsh_rt_trace_set(words: Ptr<i64>): void;
declare function fsh_rt_unix_nanos(): i64;

type __traceAttribute = { key: string; value: string | i64 | boolean };
type __traceEvent = { name: string; time: i64; attributes: __traceAttribute[] };
// A span as it is exported: its trace id's two halves, its own id and its parent's, 0 for a
// root, and flags whose low bit says the trace is sampled. Times are Unix nanoseconds. status is
// OTLP's code, 0 unset, 1 ok and 2 error, and message goes with an error.
type __traceRecord = {
  name: string;
  hi: i64;
  lo: i64;
  id: i64;
  parent: i64;
  flags: i64;
  kind: i64;
  start: i64;
  end: i64;
  attributes: __traceAttribute[];
  events: __traceEvent[];
  status: i64;
  message: string;
};
// logs are std:log's entries as OTLP log records, sent with the spans to the same collector unless
// OTEL_LOGS_EXPORTER is "none", as std:metrics' families are every metricsEvery milliseconds,
// OTEL_METRIC_EXPORT_INTERVAL's, unless OTEL_METRICS_EXPORTER is. started is when the settings were
// first read, the start of every cumulative metric.
type __traceSettings = {
  endpoint: string;
  service: string;
  delay: i64;
  armed: boolean;
  timer: i64;
  spans: __traceRecord[];
  logs: string[];
  logsOn: boolean;
  metricsOn: boolean;
  metricsEvery: i64;
  started: i64;
};
// Where an endpoint's spans are posted.
type __traceTarget = {
  host: string;
  port: i64;
  authority: string;
  path: string;
};

// 0 until the settings are first read, then 1 while tracing is off, 2 while spans go to a collector,
// 3 while they are printed and 4 while they are kept for takeSpans, so a span site in a program that
// doesn't trace costs one load.
const __traceMode = new Atomic(0);
// Sampler kind from OTEL_TRACES_SAMPLER or configureTracing:
// 0 parentbased_always_on (default), 1 always_on, 2 always_off, 3 traceidratio,
// 4 parentbased_always_off, 5 parentbased_traceidratio.
const __traceSamplerKind = new Atomic(0);
// Threshold in [0, 2^53] for traceidratio and parentbased_traceidratio, compared against the low
// 53 bits of the trace ID so the decision is deterministic across services.
const __TRACE_RATIO_MASK: i64 = 9007199254740991;
const __TRACE_RATIO_SCALE: i64 = 9007199254740992;
const __TRACE_RATIO_SCALE_F: f64 = 9007199254740992.0;
const __traceSamplerThreshold = new Atomic(9007199254740992);
// The delay is the OpenTelemetry batch processor's default, five seconds.
const __traceHeld = new Lock<__traceSettings>({
  endpoint: "",
  service: "",
  delay: 5000,
  armed: false,
  timer: 0,
  spans: [],
  logs: [],
  logsOn: true,
  metricsOn: true,
  metricsEvery: 60000,
  started: 0,
});

const __logLevels = ["debug", "info", "warn", "error", "off"];
// FISH_LOG's directives, as env_logger reads RUST_LOG's, and FISH_LOG_SAMPLE's share of request
// logs kept, read once. Levels index __logLevels.
type __logFilter = {
  read: boolean;
  least: i64;
  modules: string[];
  levels: i64[];
  sample: f64;
};
const __logHeld = new Lock<__logFilter>({
  read: false,
  least: 1,
  modules: [],
  levels: [],
  sample: 1,
});

function __logParse(spec: string, sample: string): __logFilter {
  let filter: __logFilter = {
    read: true,
    least: 1,
    modules: [],
    levels: [],
    sample: 1,
  };
  for (const part of spec.split(",")) {
    const d = part.trim();
    if (d.length === 0) continue;
    const eq = d.indexOf("=");
    const level = __logLevels.indexOf(
      (eq < 0 ? d : d.slice(eq + 1)).trim().toLowerCase(),
    );
    if (eq < 0 && level >= 0) filter.least = level;
    else if (eq < 0) {
      filter.modules.push(d);
      filter.levels.push(0);
    } else if (level >= 0) {
      filter.modules.push(d.slice(0, eq).trim());
      filter.levels.push(level);
    }
  }
  const rate = Number(sample);
  if (sample.trim().length > 0 && rate !== null && rate! >= 0 && rate! <= 1)
    filter.sample = rate!;
  return filter;
}

// Whether an entry at level from module ("" for none) is written: the longest directive naming
// the module, or a module it is under as "db" is over "db.pool", decides, and the default where
// none does.
function __logOn(level: i64, module: string): boolean {
  return __logHeld.update((f): boolean => {
    if (!f.read) {
      const parsed = __logParse(
        __traceEnv("FISH_LOG"),
        __traceEnv("FISH_LOG_SAMPLE"),
      );
      f.read = true;
      f.least = parsed.least;
      f.modules = parsed.modules;
      f.levels = parsed.levels;
      f.sample = parsed.sample;
    }
    let least = f.least;
    let named: usize = 0;
    for (let i: usize = 0; i < f.modules.length; i++) {
      const m = f.modules[i];
      if (m.length >= named && (module === m || module.startsWith(m + "."))) {
        least = f.levels[i];
        named = m.length;
      }
    }
    return level >= least && level < 4;
  });
}

// Writes one entry, {"ts", "level", "module"?, "msg", "requestId"?, ...fields}, to stderr. An
// object's fields go into the entry; any other JSON value goes in as "fields".
function __logWrite(
  level: i64,
  module: string,
  message: string,
  fields: string,
): void {
  let line =
    '{"ts":' +
    JSON.stringify(new Date().toISOString()) +
    ',"level":"' +
    __logLevels[level as usize] +
    '"';
  if (module.length > 0) line += ',"module":' + JSON.stringify(module);
  line += ',"msg":' + JSON.stringify(message);
  const id = __logRequest();
  if (id.length > 0) line += ',"requestId":' + JSON.stringify(id);
  __traceLog(level, module, message, id, fields);
  __errorsBreadcrumbLog(level, module.clone(), message.clone());
  if (fields.startsWith("{")) {
    if (fields.length > 2)
      line += "," + fields.slice(1, (fields.length as i64) - 1);
  } else if (fields.length > 0) line += ',"fields":' + fields;
  console.error(line + "}");
}

// serve's log of a request it answered, at debug under "http", so off unless FISH_LOG turns it on:
// FISH_LOG_SAMPLE's share of them is kept, and every 5xx.
function __logServed(
  method: string,
  path: string,
  status: i64,
  began: f64,
  cost: Ref<i64[]>,
): void {
  if (!__logOn(0, "http")) return;
  const sample = __logHeld.update((f): f64 => f.sample);
  if (status < 500 && (sample <= 0 || Math.random() >= sample)) return;
  const ms = Math.round((performance.now() - began) * 1000) / 1000;
  // What it cost, as std:metrics' cost() gives it, when serve counted it.
  const spent =
    cost.length === 4
      ? ',"cpuMs":' +
        String(Math.round((cost[3] as f64) / 1000) / 1000) +
        ',"allocations":' +
        String(cost[1]) +
        ',"allocatedBytes":' +
        String(cost[0]) +
        ',"tasks":' +
        String(cost[2])
      : "";
  __logWrite(
    0,
    "http",
    "request",
    '{"method":' +
      JSON.stringify(method) +
      ',"path":' +
      JSON.stringify(path) +
      ',"status":' +
      String(status) +
      ',"durationMs":' +
      String(ms) +
      spent +
      "}",
  );
}

// The current context: a trace id's halves, the current span's id and its flags, all 0 outside
// any span. It belongs to the task, so it follows one through its awaits.
function __traceWords(): i64[] {
  let words: i64[] = [0, 0, 0, 0];
  unsafe {
    fsh_rt_trace_get(mutPtrOf(words[0]));
  }
  return words;
}

function __traceEnter(words: Ref<i64[]>): void {
  unsafe {
    fsh_rt_trace_set(ptrOf(words[0]));
  }
}

function __traceNow(): i64 {
  return unsafe { fsh_rt_unix_nanos() };
}

// The context a W3C traceparent header carries, "00-<trace id>-<parent id>-<flags>" in
// lowercase hex, or null for anything else, an all-zero id included.
function __traceParent(header: string): i64[] | null {
  if (header.length !== 55) return null;
  // The trace id's halves, the parent id, the flags and the version.
  let words: i64[] = [0, 0, 0, 0, 0];
  for (let i: usize = 0; i < 55; i++) {
    const c = header.charCodeAt(i) as i64;
    if (i === 2 || i === 35 || i === 52) {
      if (c !== 45) return null;
      continue;
    }
    const d = c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 102 ? c - 87 : -1;
    if (d < 0) return null;
    const at: usize = i < 2 ? 4 : i < 19 ? 0 : i < 35 ? 1 : i < 52 ? 2 : 3;
    words[at] = (words[at] << 4) | d;
  }
  if (words[4] === 255 || (words[0] === 0 && words[1] === 0) || words[2] === 0)
    return null;
  return [words[0], words[1], words[2], words[3] & 1];
}

// Where an endpoint's batches go: "<endpoint>/v1/<signal>" over plain HTTP, or null for an
// endpoint that isn't an http:// URL of a host, an optional port and an optional path.
function __traceTargetOf(endpoint: string): __traceTarget | null {
  if (!endpoint.startsWith("http://")) return null;
  const rest = endpoint.slice(7);
  const slash = rest.indexOf("/");
  const authority = slash < 0 ? rest : rest.slice(0, slash);
  let base = slash < 0 ? "" : rest.slice(slash);
  while (base.endsWith("/")) base = base.slice(0, (base.length as i64) - 1);
  for (let i = 0; i < base.length; i++) {
    const c = base.charCodeAt(i) as i64;
    if (c <= 32 || c === 35 || c === 63 || c >= 127) return null;
  }
  if (!Http1.isHost(authority)) return null;
  let host = authority;
  let port: i64 = 80;
  const colon = authority.lastIndexOf(":");
  if (colon > authority.lastIndexOf("]")) {
    host = authority.slice(0, colon);
    port = Http1.digits(authority.slice(colon + 1));
    if (port < 0 || port > 65535) return null;
  }
  // An IPv6 host connects without the brackets it has in a URL.
  if (host.startsWith("[")) host = host.slice(1, (host.length as i64) - 1);
  return { host: host, port: port, authority: authority, path: base };
}

function __traceSamplerKindOf(name: string): i64 {
  const s = name.trim().toLowerCase();
  if (s.length === 0 || s === "parentbased_always_on") return 0;
  if (s === "always_on") return 1;
  if (s === "always_off") return 2;
  if (s === "traceidratio") return 3;
  if (s === "parentbased_always_off") return 4;
  if (s === "parentbased_traceidratio") return 5;
  console.error(
    "tracing: unknown OTEL_TRACES_SAMPLER '" +
      name +
      "'; using parentbased_always_on",
  );
  return 0;
}

function __traceSamplerThresholdOf(arg: f64 | null, envArg: string): i64 {
  let ratio: f64 = 1.0;
  if (arg !== null) {
    ratio = arg!;
  } else {
    const raw = envArg.trim();
    if (raw.length > 0) {
      const parsed = Number(raw);
      if (parsed === null) return __TRACE_RATIO_SCALE;
      ratio = parsed!;
    }
  }
  if (ratio !== ratio) return __TRACE_RATIO_SCALE;
  if (ratio <= 0.0) return 0;
  if (ratio >= 1.0) return __TRACE_RATIO_SCALE;
  return Math.floor(ratio * __TRACE_RATIO_SCALE_F) as i64;
}

// Decides whether a span is sampled (1) or dropped (0), following the active sampler.
function __traceSample(lo: i64, hasParent: boolean, parentFlags: i64): i64 {
  const kind = __traceSamplerKind.load();
  if (hasParent && (kind === 0 || kind === 4 || kind === 5))
    return parentFlags & 1;
  if (kind === 0 || kind === 1) return 1;
  if (kind === 2 || kind === 4) return 0;
  const threshold = __traceSamplerThreshold.load();
  if (threshold <= 0) return 0;
  if (threshold >= __TRACE_RATIO_SCALE) return 1;
  return (lo & __TRACE_RATIO_MASK) < threshold ? 1 : 0;
}

// Takes the settings, tracing on when they name an endpoint spans can be posted to, or the console
// exporter, as OTEL_TRACES_EXPORTER does: "console" prints spans, "none" turns tracing off,
// "memory" keeps them for std:trace's takeSpans, and anything else is "otlp". The first read of the environment gives way to a configureTracing that
// got there before it.
function __traceApply(
  endpoint: string,
  service: string,
  delay: i64,
  exporter: string,
  sampler: string,
  samplerArg: f64 | null,
  envSamplerArg: string,
  first: boolean,
): void {
  const otlp =
    exporter !== "console" && exporter !== "none" && exporter !== "memory";
  const usable =
    !otlp || endpoint.length === 0 || __traceTargetOf(endpoint) !== null;
  if (!usable)
    console.error(
      "tracing is off: its endpoint '" +
        endpoint +
        "' isn't an http:// URL of a collector; give one like 'http://localhost:4318' in OTEL_EXPORTER_OTLP_ENDPOINT or configureTracing's 'endpoint'",
    );
  const logs = __traceEnv("OTEL_LOGS_EXPORTER") !== "none";
  const metrics = __traceEnv("OTEL_METRICS_EXPORTER") !== "none";
  const every = Http1.digits(__traceEnv("OTEL_METRIC_EXPORT_INTERVAL"));
  const samplerKind = __traceSamplerKindOf(sampler);
  const samplerThreshold = __traceSamplerThresholdOf(samplerArg, envSamplerArg);
  __traceHeld.update((s) => {
    if (first && __traceMode.load() !== 0) return;
    if (s.started === 0) s.started = __traceNow();
    s.logsOn = logs;
    s.metricsOn = metrics;
    if (every > 0) s.metricsEvery = every;
    s.endpoint = usable && otlp ? endpoint : "";
    s.service = service;
    if (delay >= 0) s.delay = delay;
    __traceSamplerKind.store(samplerKind);
    __traceSamplerThreshold.store(samplerThreshold);
    __traceMode.store(
      exporter === "console"
        ? 3
        : exporter === "memory"
          ? 4
          : s.endpoint.length > 0
            ? 2
            : 1,
    );
  });
}

function __traceConfigure(
  endpoint: string | null,
  service: string | null,
  delay: i64 | null,
  exporter: string | null,
  sampler: string | null,
  samplerArg: f64 | null,
): void {
  __traceApply(
    endpoint ?? __traceEnv("OTEL_EXPORTER_OTLP_ENDPOINT"),
    service ?? __traceEnv("OTEL_SERVICE_NAME"),
    delay ?? -1,
    exporter ?? __traceEnv("OTEL_TRACES_EXPORTER"),
    sampler ?? __traceEnv("OTEL_TRACES_SAMPLER"),
    samplerArg,
    __traceEnv("OTEL_TRACES_SAMPLER_ARG"),
    false,
  );
}

// Whether tracing is on. The environment is read once, the first time anything asks.
function __traceOn(): boolean {
  const mode = __traceMode.load();
  if (mode !== 0) return mode >= 2;
  __traceApply(
    __traceEnv("OTEL_EXPORTER_OTLP_ENDPOINT"),
    __traceEnv("OTEL_SERVICE_NAME"),
    -1,
    __traceEnv("OTEL_TRACES_EXPORTER"),
    __traceEnv("OTEL_TRACES_SAMPLER"),
    null,
    __traceEnv("OTEL_TRACES_SAMPLER_ARG"),
    true,
  );
  return __traceMode.load() >= 2;
}

// Begins a span under a parent context, a new trace when that names no span, and makes it the
// current one. When sampling drops the span, it skips timestamping and keeps no name or
// attributes, while still entering the trace context so child spans and outgoing traceparent
// headers keep the trace ID and unsampled flag consistent.
function __traceBegin(
  name: string,
  kind: i64,
  parent: Ref<i64[]>,
): __traceRecord {
  const fresh = __traceFresh();
  const root = parent[2] === 0;
  // An id of 0 stands for no span.
  const id = fresh[2] === 0 ? 1 : fresh[2];
  const hi = root ? fresh[0] : parent[0];
  const lo = root ? fresh[1] : parent[1];
  const flags = __traceSample(lo, !root, parent[3]);
  const sampled = (flags & 1) !== 0;
  const record: __traceRecord = {
    name: sampled ? name : "",
    hi: hi,
    lo: lo,
    id: id,
    parent: parent[2],
    flags: flags,
    kind: kind,
    start: sampled ? __traceNow() : 0,
    end: 0,
    attributes: [],
    events: [],
    status: 0,
    message: "",
  };
  __traceEnter([hi, lo, id, flags]);
  return record;
}

// Ends a span: it joins the batch, and a timer is set to send the batch when none is waiting, or
// it is printed when spans go to the console. A span of a trace its caller didn't sample is not
// exported.
function __traceFinish(record: __traceRecord): void {
  if ((record.flags & 1) === 0) return;
  let done = record;
  done.end = __traceNow();
  if (__traceMode.load() === 3) {
    console.error(__traceLine(done));
    return;
  }
  const delay = __traceHeld.update((s) => {
    // ponytail: a batch holds 2048 spans, the OpenTelemetry queue's default, and drops the rest;
    // send early when it fills if a busy server loses spans between timers.
    if (s.spans.length >= 2048) return -1;
    s.spans.push(done);
    // Kept spans wait for takeSpans, not a timer.
    return __traceMode.load() === 4 ? -1 : __traceArmed(s);
  });
  __traceArm(delay);
}

// The batch's delay, once, when nothing has set a timer to send it yet; -1 otherwise.
function __traceArmed(s: Mut<__traceSettings>): i64 {
  if (s.armed) return -1;
  s.armed = true;
  return s.delay;
}

function __traceArm(delay: i64): void {
  if (delay < 0) return;
  const timer = setTimeout(async () => {
    await __traceSend();
  }, delay);
  __traceHeld.update((s) => {
    s.timer = timer;
  });
}

const __TRACE_JSON_MAX_DEPTH: i64 = 64;

type __traceJsonParser = {
  src: string;
  pos: usize;
  ok: boolean;
};

function __traceJsonWs(p: Mut<__traceJsonParser>): void {
  const len = p.src.length;
  while (p.pos < len) {
    const c = p.src.charCodeAt(p.pos) as i64;
    if (c !== 32 && c !== 9 && c !== 10 && c !== 13) break;
    p.pos += 1;
  }
}

function __traceJsonHex(c: i64): boolean {
  return (
    (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
  );
}

function __traceJsonFitsI64(raw: string): boolean {
  const neg = raw.startsWith("-");
  const start: usize = neg ? 1 : 0;
  const len = raw.length - start;
  if (len < 19) return true;
  if (len > 19) return false;
  const limit = neg ? "9223372036854775808" : "9223372036854775807";
  for (let i: usize = 0; i < 19; i++) {
    const a = raw.charCodeAt(start + i) as i64;
    const b = limit.charCodeAt(i) as i64;
    if (a !== b) return a < b;
  }
  return true;
}

// Reads and validates one JSON string literal, returning the raw quoted slice so valid escapes
// are preserved verbatim without double-escaping.
function __traceJsonString(p: Mut<__traceJsonParser>): string {
  const len = p.src.length;
  if (p.pos >= len || (p.src.charCodeAt(p.pos) as i64) !== 34) {
    p.ok = false;
    return "";
  }
  const start = p.pos;
  p.pos += 1;
  while (p.pos < len) {
    const c = p.src.charCodeAt(p.pos) as i64;
    if (c === 34) {
      p.pos += 1;
      return p.src.slice(start as i64, p.pos as i64);
    }
    if (c < 32) {
      p.ok = false;
      return "";
    }
    if (c === 92) {
      p.pos += 1;
      if (p.pos >= len) {
        p.ok = false;
        return "";
      }
      const esc = p.src.charCodeAt(p.pos) as i64;
      if (
        esc === 34 ||
        esc === 92 ||
        esc === 47 ||
        esc === 98 ||
        esc === 102 ||
        esc === 110 ||
        esc === 114 ||
        esc === 116
      ) {
        p.pos += 1;
      } else if (esc === 117) {
        if (p.pos + 4 >= len) {
          p.ok = false;
          return "";
        }
        for (let k: usize = 1; k <= 4; k++) {
          if (!__traceJsonHex(p.src.charCodeAt(p.pos + k) as i64)) {
            p.ok = false;
            return "";
          }
        }
        p.pos += 5;
      } else {
        p.ok = false;
        return "";
      }
    } else {
      p.pos += 1;
    }
  }
  p.ok = false;
  return "";
}

function __traceJsonNumber(
  p: Mut<__traceJsonParser>,
  out: Mut<string[]>,
): void {
  const len = p.src.length;
  const start = p.pos;
  if (p.pos < len && (p.src.charCodeAt(p.pos) as i64) === 45) p.pos += 1;
  if (p.pos >= len) {
    p.ok = false;
    return;
  }
  const first = p.src.charCodeAt(p.pos) as i64;
  if (first === 48) {
    p.pos += 1;
  } else if (first >= 49 && first <= 57) {
    p.pos += 1;
    while (p.pos < len) {
      const d = p.src.charCodeAt(p.pos) as i64;
      if (d < 48 || d > 57) break;
      p.pos += 1;
    }
  } else {
    p.ok = false;
    return;
  }
  let isFloat = false;
  if (p.pos < len && (p.src.charCodeAt(p.pos) as i64) === 46) {
    isFloat = true;
    p.pos += 1;
    const fracStart = p.pos;
    while (p.pos < len) {
      const d = p.src.charCodeAt(p.pos) as i64;
      if (d < 48 || d > 57) break;
      p.pos += 1;
    }
    if (p.pos === fracStart) {
      p.ok = false;
      return;
    }
  }
  if (p.pos < len) {
    const e = p.src.charCodeAt(p.pos) as i64;
    if (e === 101 || e === 69) {
      isFloat = true;
      p.pos += 1;
      if (p.pos < len) {
        const sign = p.src.charCodeAt(p.pos) as i64;
        if (sign === 43 || sign === 45) p.pos += 1;
      }
      const expStart = p.pos;
      while (p.pos < len) {
        const d = p.src.charCodeAt(p.pos) as i64;
        if (d < 48 || d > 57) break;
        p.pos += 1;
      }
      if (p.pos === expStart) {
        p.ok = false;
        return;
      }
    }
  }
  const raw = p.src.slice(start as i64, p.pos as i64);
  if (!isFloat && __traceJsonFitsI64(raw)) {
    const digits = raw === "-0" ? "0" : raw;
    out.push('{"intValue":"' + digits + '"}');
  } else {
    out.push('{"doubleValue":' + raw + "}");
  }
}

// Iteratively skips a container that exceeds the recursion limit and encodes its raw JSON slice
// as a stringValue so pathological nesting cannot overflow the call stack.
function __traceJsonSkipContainer(
  p: Mut<__traceJsonParser>,
  out: Mut<string[]>,
): void {
  const len = p.src.length;
  const start = p.pos;
  const first = p.src.charCodeAt(p.pos) as i64;
  let stack: i64[] = [first === 123 ? 125 : 93];
  p.pos += 1;
  while (p.pos < len && stack.length > 0) {
    const c = p.src.charCodeAt(p.pos) as i64;
    if (c === 34) {
      __traceJsonString(p);
      if (!p.ok) return;
    } else if (c === 123) {
      stack.push(125);
      p.pos += 1;
    } else if (c === 91) {
      stack.push(93);
      p.pos += 1;
    } else if (c === 125 || c === 93) {
      const want = stack.pop();
      if (want === null || want !== c) {
        p.ok = false;
        return;
      }
      p.pos += 1;
    } else {
      p.pos += 1;
    }
  }
  if (stack.length !== 0) {
    p.ok = false;
    return;
  }
  out.push(
    '{"stringValue":' +
      JSON.stringify(p.src.slice(start as i64, p.pos as i64)) +
      "}",
  );
}

// Encodes one JSON value as an OTLP JSON AnyValue.
function __traceJsonValue(
  p: Mut<__traceJsonParser>,
  out: Mut<string[]>,
  depth: i64,
): void {
  __traceJsonWs(p);
  const len = p.src.length;
  if (p.pos >= len) {
    p.ok = false;
    return;
  }
  const c = p.src.charCodeAt(p.pos) as i64;
  if (c === 34) {
    const s = __traceJsonString(p);
    if (!p.ok) return;
    out.push('{"stringValue":' + s + "}");
    return;
  }
  if (c === 123) {
    if (depth >= __TRACE_JSON_MAX_DEPTH) {
      __traceJsonSkipContainer(p, out);
      return;
    }
    p.pos += 1;
    __traceJsonWs(p);
    out.push('{"kvlistValue":{"values":[');
    if (p.pos < len && (p.src.charCodeAt(p.pos) as i64) === 125) {
      p.pos += 1;
      out.push("]}}");
      return;
    }
    let first = true;
    while (p.pos < len) {
      if (!first) out.push(",");
      first = false;
      __traceJsonWs(p);
      const key = __traceJsonString(p);
      if (!p.ok) return;
      __traceJsonWs(p);
      if (p.pos >= len || (p.src.charCodeAt(p.pos) as i64) !== 58) {
        p.ok = false;
        return;
      }
      p.pos += 1;
      out.push('{"key":' + key + ',"value":');
      __traceJsonValue(p, out, depth + 1);
      if (!p.ok) return;
      out.push("}");
      __traceJsonWs(p);
      if (p.pos >= len) {
        p.ok = false;
        return;
      }
      const sep = p.src.charCodeAt(p.pos) as i64;
      if (sep === 44) {
        p.pos += 1;
      } else if (sep === 125) {
        p.pos += 1;
        out.push("]}}");
        return;
      } else {
        p.ok = false;
        return;
      }
    }
    p.ok = false;
    return;
  }
  if (c === 91) {
    if (depth >= __TRACE_JSON_MAX_DEPTH) {
      __traceJsonSkipContainer(p, out);
      return;
    }
    p.pos += 1;
    __traceJsonWs(p);
    out.push('{"arrayValue":{"values":[');
    if (p.pos < len && (p.src.charCodeAt(p.pos) as i64) === 93) {
      p.pos += 1;
      out.push("]}}");
      return;
    }
    let first = true;
    while (p.pos < len) {
      if (!first) out.push(",");
      first = false;
      __traceJsonValue(p, out, depth + 1);
      if (!p.ok) return;
      __traceJsonWs(p);
      if (p.pos >= len) {
        p.ok = false;
        return;
      }
      const sep = p.src.charCodeAt(p.pos) as i64;
      if (sep === 44) {
        p.pos += 1;
      } else if (sep === 93) {
        p.pos += 1;
        out.push("]}}");
        return;
      } else {
        p.ok = false;
        return;
      }
    }
    p.ok = false;
    return;
  }
  if (
    c === 116 &&
    p.pos + 4 <= len &&
    p.src.slice(p.pos as i64, (p.pos + 4) as i64) === "true"
  ) {
    p.pos += 4;
    out.push('{"boolValue":true}');
    return;
  }
  if (
    c === 102 &&
    p.pos + 5 <= len &&
    p.src.slice(p.pos as i64, (p.pos + 5) as i64) === "false"
  ) {
    p.pos += 5;
    out.push('{"boolValue":false}');
    return;
  }
  if (
    c === 110 &&
    p.pos + 4 <= len &&
    p.src.slice(p.pos as i64, (p.pos + 4) as i64) === "null"
  ) {
    p.pos += 4;
    out.push("{}");
    return;
  }
  if (c === 45 || (c >= 48 && c <= 57)) {
    __traceJsonNumber(p, out);
    return;
  }
  p.ok = false;
}

// Appends OTLP KeyValue attributes for a log entry's serialized fields: each top-level key of a
// JSON object becomes its own typed attribute, any other valid JSON value goes under "fields",
// and malformed input falls back to a single "fields" stringValue attribute.
function __traceLogFields(attributes: Mut<string[]>, fields: string): void {
  let p: __traceJsonParser = { src: fields, pos: 0, ok: true };
  __traceJsonWs(p);
  const len = p.src.length;
  if (p.pos >= len) return;
  if ((p.src.charCodeAt(p.pos) as i64) === 123) {
    p.pos += 1;
    __traceJsonWs(p);
    let parsed: string[] = [];
    if (p.pos < len && (p.src.charCodeAt(p.pos) as i64) === 125) {
      p.pos += 1;
      __traceJsonWs(p);
      if (p.pos === len) return;
      p.ok = false;
    } else {
      let closed = false;
      while (p.pos < len) {
        __traceJsonWs(p);
        const key = __traceJsonString(p);
        if (!p.ok) break;
        __traceJsonWs(p);
        if (p.pos >= len || (p.src.charCodeAt(p.pos) as i64) !== 58) {
          p.ok = false;
          break;
        }
        p.pos += 1;
        let valOut: string[] = [];
        __traceJsonValue(p, valOut, 1);
        if (!p.ok) break;
        parsed.push('{"key":' + key + ',"value":' + valOut.join("") + "}");
        __traceJsonWs(p);
        if (p.pos >= len) {
          p.ok = false;
          break;
        }
        const sep = p.src.charCodeAt(p.pos) as i64;
        if (sep === 44) {
          p.pos += 1;
        } else if (sep === 125) {
          p.pos += 1;
          __traceJsonWs(p);
          closed = true;
          break;
        } else {
          p.ok = false;
          break;
        }
      }
      if (!closed || p.pos !== len) p.ok = false;
    }
    if (p.ok) {
      for (const attr of parsed) attributes.push(attr);
      return;
    }
  } else {
    let valOut: string[] = [];
    __traceJsonValue(p, valOut, 0);
    __traceJsonWs(p);
    if (p.ok && p.pos === len) {
      attributes.push('{"key":"fields","value":' + valOut.join("") + "}");
      return;
    }
  }
  attributes.push(
    '{"key":"fields","value":{"stringValue":' + JSON.stringify(fields) + "}}",
  );
}

// A std:log entry as an OTLP log record, joining the batch while spans go to a collector: its level
// as OTLP's severity, its message as the body, its module, request ID and each field as typed OTLP
// attributes, and the current span's ids.
function __traceLog(
  level: i64,
  module: string,
  message: string,
  request: string,
  fields: string,
): void {
  if (!__traceOn() || __traceMode.load() !== 2) return;
  const words = __traceWords();
  const now = String(__traceNow());
  let record =
    '{"timeUnixNano":"' +
    now +
    '","observedTimeUnixNano":"' +
    now +
    '","severityNumber":' +
    String(level * 4 + 5) +
    ',"severityText":"' +
    __logLevels[level as usize].toUpperCase() +
    '","body":{"stringValue":' +
    JSON.stringify(message) +
    '},"attributes":[';
  let attributes: string[] = [];
  if (module.length > 0)
    attributes.push(
      '{"key":"module","value":{"stringValue":' + JSON.stringify(module) + "}}",
    );
  if (request.length > 0)
    attributes.push(
      '{"key":"request.id","value":{"stringValue":' +
        JSON.stringify(request) +
        "}}",
    );
  if (fields.length > 0) __traceLogFields(attributes, fields);
  record += attributes.join(",") + "]";
  if (words[2] !== 0)
    record +=
      ',"traceId":"' +
      __traceHex([words[0], words[1]]) +
      '","spanId":"' +
      __traceHex([words[2]]) +
      '"';
  record += "}";
  const delay = __traceHeld.update((s) => {
    if (!s.logsOn || s.logs.length >= 2048) return -1;
    s.logs.push(record);
    return __traceArmed(s);
  });
  __traceArm(delay);
}

// The spans the "memory" exporter kept since the last take, in the order they ended.
function __traceTake(): __traceRecord[] {
  return __traceHeld.update((s): __traceRecord[] => s.spans.splice(0));
}

// Sends std:metrics' families every metricsEvery milliseconds while a server runs, until it stops,
// when its drain sends them a last time.
async function __traceMetricsEvery(stop: AbortSignal): Promise<void> {
  if (!__traceOn() || __traceMode.load() !== 2) return;
  const every = __traceHeld.update((s): i64 =>
    s.metricsOn ? s.metricsEvery : 0,
  );
  if (every <= 0) return;
  while (true) {
    try {
      await sleep(every, stop.clone());
    } catch (_e) {
      return;
    }
    await __traceSend();
  }
}

// Ends a span opened by the std:trace module, whose parent becomes current again unless
// another span has taken its place since.
function __traceEnd(record: __traceRecord, prior: Ref<i64[]>): void {
  const now = __traceWords();
  if (now[2] === record.id && now[0] === record.hi && now[1] === record.lo)
    __traceEnter(prior);
  __traceFinish(record);
}

// A request's server span, current so the handler's task inherits it: under the caller's span
// when a traceparent header names one, a new trace otherwise.
function __traceRequest(req: Ref<Request>): __traceRecord {
  const given = req.headers.get("traceparent");
  const remote = given !== null ? __traceParent(given) : null;
  let record = __traceBegin(req.method, 2, remote ?? [0, 0, 0, 0]);
  if ((record.flags & 1) !== 0) {
    record.attributes.push({ key: "http.request.method", value: req.method });
    record.attributes.push({ key: "url.path", value: req.path });
  }
  return record;
}

// Ends a request's span, if it has one, with the status its response goes out with.
function __traceServed(open: Mut<__traceRecord[]>, status: i64): void {
  const record = open.pop();
  if (record === null) return;
  if ((record.flags & 1) === 0) return;
  let done = record;
  done.attributes.push({ key: "http.response.status_code", value: status });
  __traceFinish(done);
}

// Attributes as OTLP's JSON, each value under the name of its type.
function __traceAttributesJson(
  out: Mut<string[]>,
  attributes: Ref<__traceAttribute[]>,
): void {
  out.push('"attributes":[');
  for (let j = 0; j < attributes.length; j++) {
    const a: Ref<__traceAttribute> = attributes[j];
    const v = a.value;
    if (j > 0) out.push(",");
    out.push('{"key":' + JSON.stringify(a.key) + ',"value":');
    if (typeof v === "string")
      out.push('{"stringValue":' + JSON.stringify(v) + "}}");
    else if (typeof v === "boolean")
      out.push('{"boolValue":' + (v ? "true" : "false") + "}}");
    else out.push('{"intValue":"' + String(v) + '"}}');
  }
  out.push("]");
}

// A batch as OTLP's JSON: ids in hex, times as decimal strings, each attribute by its type, and
// events and a status only where a span has them.
// A finished span as one line for the console exporter: its trace id, its id, its parent's or
// "root", its name, how long it took in milliseconds, its attributes, and its error when it failed.
function __traceLine(s: Ref<__traceRecord>): string {
  const took = s.end - s.start;
  let out =
    "span " +
    __traceHex([s.hi, s.lo]) +
    " " +
    __traceHex([s.id]) +
    " <- " +
    (s.parent === 0 ? "root" : __traceHex([s.parent])) +
    " " +
    JSON.stringify(s.name) +
    " " +
    String(took / 1000000) +
    "." +
    String((took / 1000) % 1000).padStart(3, "0") +
    "ms";
  for (let j = 0; j < s.attributes.length; j++) {
    const a: Ref<__traceAttribute> = s.attributes[j];
    const v = a.value;
    out += " " + a.key + "=";
    if (typeof v === "string") out += JSON.stringify(v);
    else if (typeof v === "boolean") out += v ? "true" : "false";
    else out += String(v);
  }
  if (s.status === 2) out += " error=" + JSON.stringify(s.message);
  return out;
}

// A batch as OTLP's JSON: ids in hex, times as decimal strings, each attribute by its type.
function __traceJson(spans: Ref<__traceRecord[]>, service: string): string {
  let out: string[] = [
    '{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":' +
      JSON.stringify(service.length > 0 ? service : "unknown_service") +
      '}}]},"scopeSpans":[{"scope":{"name":"fish"},"spans":[',
  ];
  for (let i = 0; i < spans.length; i++) {
    const s: Ref<__traceRecord> = spans[i];
    if (i > 0) out.push(",");
    out.push(
      '{"traceId":"' +
        __traceHex([s.hi, s.lo]) +
        '","spanId":"' +
        __traceHex([s.id]) +
        '",',
    );
    if (s.parent !== 0)
      out.push('"parentSpanId":"' + __traceHex([s.parent]) + '",');
    out.push(
      '"name":' +
        JSON.stringify(s.name) +
        ',"kind":' +
        String(s.kind) +
        ',"startTimeUnixNano":"' +
        String(s.start) +
        '","endTimeUnixNano":"' +
        String(s.end) +
        '",',
    );
    __traceAttributesJson(out, s.attributes);
    if (s.events.length > 0) {
      out.push(',"events":[');
      for (let j = 0; j < s.events.length; j++) {
        const e: Ref<__traceEvent> = s.events[j];
        if (j > 0) out.push(",");
        out.push(
          '{"timeUnixNano":"' +
            String(e.time) +
            '","name":' +
            JSON.stringify(e.name) +
            ",",
        );
        __traceAttributesJson(out, e.attributes);
        out.push("}");
      }
      out.push("]");
    }
    if (s.status !== 0)
      out.push(
        ',"status":{"code":' +
          String(s.status) +
          (s.status === 2 ? ',"message":' + JSON.stringify(s.message) : "") +
          "}",
      );
    out.push("}");
  }
  out.push("]}]}]}");
  return out.join("");
}

// Posts a batch to the collector's /v1/<signal> over HTTP/1.1, giving up after ten seconds.
async function __tracePost(
  to: __traceTarget,
  signal: string,
  body: string,
): Promise<void> throws IoError | AbortError {
  const bytes = new TextEncoder().encode(body);
  let sent = new TextEncoder().encode(
    "POST " +
      to.path +
      "/v1/" +
      signal +
      " HTTP/1.1\r\nhost: " +
      to.authority +
      "\r\ncontent-type: application/json\r\ncontent-length: " +
      String(bytes.length) +
      "\r\nconnection: close\r\n\r\n",
  );
  for (const b of bytes) sent.push(b);
  const limit = AbortSignal.timeout(10000);
  const conn = await TcpStream.connect(to.host, to.port, limit.clone());
  await conn.write(sent, limit.clone());
  await Http1.receive(conn, false, limit);
}

// Sends what is buffered now, as the batch timer does when it fires: spans, log records, and
// std:metrics' families as they stand. A batch that can't be delivered is dropped: a collector
// that is down mustn't make the program hold what it sends.
async function __traceSend(): Promise<void> {
  if (__traceMode.load() === 4) return;
  const batch = __traceHeld.update((s) => {
    s.armed = false;
    return {
      spans: s.spans.splice(0),
      logs: s.logs.splice(0),
      endpoint: s.endpoint,
      service: s.service,
      timer: s.timer,
      metricsOn: s.metricsOn,
      started: s.started,
    };
  });
  // A timer still waiting has nothing left to send, and would keep the program running.
  clearTimeout(batch.timer);
  const to = __traceTargetOf(batch.endpoint);
  if (to === null) return;
  const resource =
    '{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":' +
    JSON.stringify(
      batch.service.length > 0 ? batch.service : "unknown_service",
    ) +
    "}}]},";
  const metrics = batch.metricsOn
    ? __metricsOtlp(batch.started, __traceNow())
    : "";
  try {
    if (batch.spans.length > 0)
      await __tracePost(
        to.clone(),
        "traces",
        __traceJson(batch.spans, batch.service),
      );
  } catch (_e) {}
  try {
    if (batch.logs.length > 0)
      await __tracePost(
        to.clone(),
        "logs",
        '{"resourceLogs":[' +
          resource +
          '"scopeLogs":[{"scope":{"name":"fish"},"logRecords":[' +
          batch.logs.join(",") +
          "]}]}]}",
      );
  } catch (_e) {}
  try {
    if (metrics.length > 0)
      await __tracePost(
        to,
        "metrics",
        '{"resourceMetrics":[' +
          resource +
          '"scopeMetrics":[{"scope":{"name":"fish"},"metrics":[' +
          metrics +
          "]}]}]}",
      );
  } catch (_e) {}
}
