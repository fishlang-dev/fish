declare function fsh_rt_metrics_resident_memory_bytes(): i64;
declare function fsh_rt_metrics_cpu_seconds(): f64;
declare function fsh_rt_metrics_open_fds(): i64;
declare function fsh_rt_metrics_max_fds(): i64;
declare function fsh_rt_metrics_start_time_seconds(): f64;
declare function fsh_rt_metrics_live_tasks(): i64;
declare function fsh_rt_metrics_busy_workers(): i64;
declare function fsh_rt_metrics_total_workers(): i64;

// One series of a family: its label values in the family's label order, "" for one not given, a
// counter's or gauge's value, and a histogram's count per bucket, the last past every bound, with
// the sum of what it observed.
type __metricsSeries = {
  labels: string[];
  value: f64;
  counts: i64[];
  sum: f64;
};
// kind is "counter", "gauge" or "histogram"; index finds a series by its label values joined.
type __metricsFamily = {
  name: string;
  help: string;
  kind: string;
  labelNames: string[];
  buckets: f64[];
  index: Map<string, i64>;
  series: __metricsSeries[];
};

// Every family registered, in the order they were, which is the order they are rendered in.
const __metricsHeld = new Lock<__metricsFamily[]>([]);
// The places of serve's own two families, once its first request registers them.
const __metricsServing = new Lock<i64[]>([]);

// Prometheus's own default buckets, in seconds.
const __metricsBuckets: f64[] = [
  0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10,
];

// A metric name matches [a-zA-Z_:][a-zA-Z0-9_:]*, and a label name the same without colons.
function __metricsValid(name: string, label: boolean): boolean {
  if (name.length === 0) return false;
  for (let i: usize = 0; i < name.length; i++) {
    const c = name.charCodeAt(i) as i64;
    const letter =
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c === 95 ||
      (!label && c === 58);
    if (!letter && (i === 0 || c < 48 || c > 57)) return false;
  }
  return true;
}

// Registers a family and gives its place; bounds are a histogram's buckets, null for the default
// ones or any other kind. A bad name or bucket list, or a name registered already, panics, as
// prom-client throws for each.
function __metricsRegister(
  name: string,
  help: string,
  kind: string,
  named: string[] | null,
  bounds: f64[] | null,
): i64 {
  let labelNames: string[] = [];
  if (named !== null) labelNames = named;
  // A histogram not given buckets gets Prometheus's defaults.
  let buckets: f64[] = [];
  if (bounds !== null) buckets = bounds;
  else if (kind === "histogram") buckets = __metricsBuckets.clone();
  assert(
    __metricsValid(name, false),
    "invalid metric name: " + JSON.stringify(name),
  );
  for (const l of labelNames) {
    assert(
      __metricsValid(l, true) && !l.startsWith("__"),
      "invalid label name: " + JSON.stringify(l),
    );
    assert(
      kind !== "histogram" || l !== "le",
      "a histogram can't have a label named le",
    );
  }
  for (let i: usize = 1; i < buckets.length; i++)
    assert(
      buckets[i - 1] < buckets[i],
      "histogram buckets must be in increasing order",
    );
  const taken = name.clone();
  const place = __metricsHeld.update((fs): i64 => {
    for (const f of fs) if (f.name === taken) return -1;
    fs.push({
      name: name,
      help: help,
      kind: kind,
      labelNames: labelNames,
      buckets: buckets,
      index: new Map<string, i64>(),
      series: [],
    });
    return (fs.length as i64) - 1;
  });
  assert(
    place >= 0,
    "a metric with the name " + taken + " has already been registered",
  );
  return place;
}

// Records value in the series labels names in family: how is "inc" adding it, "set" setting it, or
// "observe" counting it in its bucket. A label the family wasn't registered with panics.
function __metricsRecord(
  family: i64,
  labels: Ref<Record<string, string>>,
  how: string,
  value: f64,
): void {
  let given: string[][] = [];
  for (const [k, v] of Object.entries(labels)) given.push([k, v]);
  const bad = __metricsHeld.update((fs): string => {
    const f = family as usize;
    let values: string[] = [];
    for (const _ of fs[f].labelNames) values.push("");
    for (const pair of given) {
      const at = fs[f].labelNames.indexOf(pair[0]);
      if (at < 0) return pair[0].clone();
      values[at as usize] = pair[1].clone();
    }
    const key = values.join("\u0000");
    let s = fs[f].index.get(key) ?? -1;
    if (s < 0) {
      s = fs[f].series.length as i64;
      fs[f].index.set(key, s);
      let counts: i64[] = [];
      if (fs[f].kind === "histogram")
        for (let i: usize = 0; i <= fs[f].buckets.length; i++) counts.push(0);
      fs[f].series.push({ labels: values, value: 0, counts: counts, sum: 0 });
    }
    const at = s as usize;
    if (how === "set") fs[f].series[at].value = value;
    else if (how === "inc") fs[f].series[at].value += value;
    else {
      let b: usize = 0;
      while (b < fs[f].buckets.length && value > fs[f].buckets[b]) b++;
      fs[f].series[at].counts[b] += 1;
      fs[f].series[at].sum += value;
    }
    return "";
  });
  assert(
    bad === "",
    "label " + JSON.stringify(bad) + " wasn't registered with this metric",
  );
}

// A sample value as Prometheus writes one.
function __metricsNumber(x: f64): string {
  if (x !== x) return "NaN";
  if (x > 1.7976931348623157e308) return "+Inf";
  if (x < -1.7976931348623157e308) return "-Inf";
  return String(x);
}

function __metricsEscape(s: string, quoted: boolean): string {
  let out = s.replaceAll("\\", "\\\\").replaceAll("\n", "\\n");
  return quoted ? out.replaceAll('"', '\\"') : out;
}

// {name="value",...} for the labels given a value, with le last when there is one; "" for none.
function __metricsLabels(
  names: Ref<string[]>,
  values: Ref<string[]>,
  le: string,
): string {
  let parts: string[] = [];
  for (let i: usize = 0; i < names.length; i++) {
    if (values[i].length > 0)
      parts.push(names[i] + '="' + __metricsEscape(values[i], true) + '"');
  }
  if (le.length > 0) parts.push('le="' + le + '"');
  return parts.length === 0 ? "" : "{" + parts.join(",") + "}";
}

function __metricsRuntimeLine(
  name: string,
  help: string,
  kind: string,
  value: f64,
): string {
  return (
    "# HELP " +
    name +
    " " +
    help +
    "\n# TYPE " +
    name +
    " " +
    kind +
    "\n" +
    name +
    " " +
    __metricsNumber(value) +
    "\n"
  );
}

// On-demand process and scheduler health metrics, queried outside the metrics lock.
function __metricsRuntimeRender(): string {
  const rss = unsafe { fsh_rt_metrics_resident_memory_bytes() };
  const cpu = unsafe { fsh_rt_metrics_cpu_seconds() };
  const openFds = unsafe { fsh_rt_metrics_open_fds() };
  const maxFds = unsafe { fsh_rt_metrics_max_fds() };
  const startTime = unsafe { fsh_rt_metrics_start_time_seconds() };
  const liveTasks = unsafe { fsh_rt_metrics_live_tasks() };
  const busyWorkers = unsafe { fsh_rt_metrics_busy_workers() };
  const totalWorkers = unsafe { fsh_rt_metrics_total_workers() };
  let out = "";
  out += __metricsRuntimeLine(
    "process_resident_memory_bytes",
    "Resident memory size in bytes.",
    "gauge",
    rss as f64,
  );
  out += __metricsRuntimeLine(
    "process_cpu_seconds_total",
    "Total user and system CPU time spent in seconds.",
    "counter",
    cpu,
  );
  if (openFds >= 0) {
    out += __metricsRuntimeLine(
      "process_open_fds",
      "Number of open file descriptors.",
      "gauge",
      openFds as f64,
    );
  }
  out += __metricsRuntimeLine(
    "process_max_fds",
    "Maximum number of open file descriptors.",
    "gauge",
    maxFds as f64,
  );
  out += __metricsRuntimeLine(
    "process_start_time_seconds",
    "Start time of the process since unix epoch in seconds.",
    "gauge",
    startTime,
  );
  out += __metricsRuntimeLine(
    "fish_runtime_tasks_live",
    "Number of live tasks in the Fish runtime.",
    "gauge",
    liveTasks as f64,
  );
  out += __metricsRuntimeLine(
    "fish_runtime_workers_busy",
    "Number of worker threads currently polling a task.",
    "gauge",
    busyWorkers as f64,
  );
  out += __metricsRuntimeLine(
    "fish_runtime_workers_total",
    "Total number of worker threads in the Fish runtime.",
    "gauge",
    totalWorkers as f64,
  );
  return out;
}

// Every family in the text exposition format, version 0.0.4.
function __metricsRender(includeRuntime: boolean): string {
  let out = __metricsHeld.update((fs): string => {
    let text = "";
    for (const f of fs) {
      text +=
        "# HELP " +
        f.name +
        " " +
        __metricsEscape(f.help, false) +
        "\n# TYPE " +
        f.name +
        " " +
        f.kind +
        "\n";
      for (const s of f.series) {
        if (f.kind !== "histogram") {
          text +=
            f.name +
            __metricsLabels(f.labelNames, s.labels, "") +
            " " +
            __metricsNumber(s.value) +
            "\n";
          continue;
        }
        let total: i64 = 0;
        for (let b: usize = 0; b <= f.buckets.length; b++) {
          total += s.counts[b];
          const le =
            b < f.buckets.length ? __metricsNumber(f.buckets[b]) : "+Inf";
          text +=
            f.name +
            "_bucket" +
            __metricsLabels(f.labelNames, s.labels, le) +
            " " +
            String(total) +
            "\n";
        }
        text +=
          f.name +
          "_sum" +
          __metricsLabels(f.labelNames, s.labels, "") +
          " " +
          __metricsNumber(s.sum) +
          "\n";
        text +=
          f.name +
          "_count" +
          __metricsLabels(f.labelNames, s.labels, "") +
          " " +
          String(total) +
          "\n";
      }
    }
    return text;
  });
  if (includeRuntime) out += __metricsRuntimeRender();
  return out;
}

function __metricsRuntimeOtlpItem(
  name: string,
  help: string,
  kind: string,
  value: f64,
  start: i64,
  now: i64,
): string {
  const point =
    '{"attributes":[],"startTimeUnixNano":"' +
    String(start) +
    '","timeUnixNano":"' +
    String(now) +
    '","asDouble":' +
    JSON.stringify(value) +
    "}";
  const data = '"dataPoints":[' + point + "]";
  const shape =
    kind === "counter"
      ? '"sum":{"aggregationTemporality":2,"isMonotonic":true,' + data + "}"
      : '"gauge":{' + data + "}";
  return (
    '{"name":' +
    JSON.stringify(name) +
    ',"description":' +
    JSON.stringify(help) +
    "," +
    shape +
    "}"
  );
}

function __metricsRuntimeOtlp(start: i64, now: i64): string[] {
  const rss = unsafe { fsh_rt_metrics_resident_memory_bytes() };
  const cpu = unsafe { fsh_rt_metrics_cpu_seconds() };
  const openFds = unsafe { fsh_rt_metrics_open_fds() };
  const maxFds = unsafe { fsh_rt_metrics_max_fds() };
  const startTime = unsafe { fsh_rt_metrics_start_time_seconds() };
  const liveTasks = unsafe { fsh_rt_metrics_live_tasks() };
  const busyWorkers = unsafe { fsh_rt_metrics_busy_workers() };
  const totalWorkers = unsafe { fsh_rt_metrics_total_workers() };
  let out: string[] = [];
  out.push(
    __metricsRuntimeOtlpItem(
      "process_resident_memory_bytes",
      "Resident memory size in bytes.",
      "gauge",
      rss as f64,
      start,
      now,
    ),
  );
  out.push(
    __metricsRuntimeOtlpItem(
      "process_cpu_seconds_total",
      "Total user and system CPU time spent in seconds.",
      "counter",
      cpu,
      start,
      now,
    ),
  );
  if (openFds >= 0) {
    out.push(
      __metricsRuntimeOtlpItem(
        "process_open_fds",
        "Number of open file descriptors.",
        "gauge",
        openFds as f64,
        start,
        now,
      ),
    );
  }
  out.push(
    __metricsRuntimeOtlpItem(
      "process_max_fds",
      "Maximum number of open file descriptors.",
      "gauge",
      maxFds as f64,
      start,
      now,
    ),
  );
  out.push(
    __metricsRuntimeOtlpItem(
      "process_start_time_seconds",
      "Start time of the process since unix epoch in seconds.",
      "gauge",
      startTime,
      start,
      now,
    ),
  );
  out.push(
    __metricsRuntimeOtlpItem(
      "fish_runtime_tasks_live",
      "Number of live tasks in the Fish runtime.",
      "gauge",
      liveTasks as f64,
      start,
      now,
    ),
  );
  out.push(
    __metricsRuntimeOtlpItem(
      "fish_runtime_workers_busy",
      "Number of worker threads currently polling a task.",
      "gauge",
      busyWorkers as f64,
      start,
      now,
    ),
  );
  out.push(
    __metricsRuntimeOtlpItem(
      "fish_runtime_workers_total",
      "Total number of worker threads in the Fish runtime.",
      "gauge",
      totalWorkers as f64,
      start,
      now,
    ),
  );
  return out;
}

// Every family as OTLP's JSON metrics, joined by commas: counters as monotonic cumulative sums,
// gauges as gauges and histograms with their buckets' own counts. start and now are Unix
// nanoseconds, the cumulative series' start and this export's time.
function __metricsOtlp(start: i64, now: i64): string {
  let out = __metricsHeld.update((fs): string[] => {
    let items: string[] = [];
    for (const f of fs) {
      let points: string[] = [];
      for (const s of f.series) {
        let attributes: string[] = [];
        for (let i: usize = 0; i < f.labelNames.length; i++) {
          if (s.labels[i].length > 0)
            attributes.push(
              '{"key":' +
                JSON.stringify(f.labelNames[i]) +
                ',"value":{"stringValue":' +
                JSON.stringify(s.labels[i]) +
                "}}",
            );
        }
        let point =
          '{"attributes":[' +
          attributes.join(",") +
          '],"startTimeUnixNano":"' +
          String(start) +
          '","timeUnixNano":"' +
          String(now) +
          '"';
        if (f.kind !== "histogram")
          point += ',"asDouble":' + JSON.stringify(s.value);
        else {
          let total: i64 = 0;
          let counts: string[] = [];
          for (const c of s.counts) {
            total += c;
            counts.push('"' + String(c) + '"');
          }
          point +=
            ',"count":"' +
            String(total) +
            '","sum":' +
            JSON.stringify(s.sum) +
            ',"bucketCounts":[' +
            counts.join(",") +
            '],"explicitBounds":' +
            JSON.stringify(f.buckets);
        }
        points.push(point + "}");
      }
      const data = '"dataPoints":[' + points.join(",") + "]";
      const shape =
        f.kind === "counter"
          ? '"sum":{"aggregationTemporality":2,"isMonotonic":true,' + data + "}"
          : f.kind === "gauge"
            ? '"gauge":{' + data + "}"
            : '"histogram":{"aggregationTemporality":2,' + data + "}";
      items.push(
        '{"name":' +
          JSON.stringify(f.name) +
          ',"description":' +
          JSON.stringify(f.help) +
          "," +
          shape +
          "}",
      );
    }
    return items;
  });
  for (const item of __metricsRuntimeOtlp(start, now)) out.push(item);
  return out.join(",");
}

// When serve began a request, in milliseconds.
function __metricsStart(): f64 {
  return performance.now();
}

// Counts a request serve answered, observes how long it took and adds what it cost, labelled by
// method and status alone: a path label would let a scan of random paths grow the series without
// bound. cost is __costNow's, empty for none.
function __metricsServed(
  method: string,
  status: i64,
  began: f64,
  cost: Ref<i64[]>,
): void {
  const seconds = (performance.now() - began) / 1000;
  const places = __metricsServing.update((p): i64[] => {
    if (p.length === 0) {
      p.push(
        __metricsRegister(
          "http_requests_total",
          "Requests served, by method and status.",
          "counter",
          ["method", "status"],
          [],
        ),
      );
      p.push(
        __metricsRegister(
          "http_request_duration_seconds",
          "Time from a request's head to its handler's response, by method and status.",
          "histogram",
          ["method", "status"],
          null,
        ),
      );
      p.push(
        __metricsRegister(
          "http_request_cpu_seconds_total",
          "CPU time requests' tasks spent until each answered, by method and status.",
          "counter",
          ["method", "status"],
          [],
        ),
      );
      p.push(
        __metricsRegister(
          "http_request_allocations_total",
          "Allocations requests' tasks made until each answered, by method and status.",
          "counter",
          ["method", "status"],
          [],
        ),
      );
      p.push(
        __metricsRegister(
          "http_request_allocated_bytes_total",
          "Bytes requests' tasks allocated until each answered, by method and status.",
          "counter",
          ["method", "status"],
          [],
        ),
      );
    }
    return p.clone();
  });
  let labels: Record<string, string> = {};
  labels["method"] = method;
  labels["status"] = String(status);
  __metricsRecord(places[0], labels, "inc", 1);
  __metricsRecord(places[1], labels, "observe", seconds);
  if (cost.length === 4) {
    __metricsRecord(places[2], labels, "inc", (cost[3] as f64) / 1e9);
    __metricsRecord(places[3], labels, "inc", cost[1] as f64);
    __metricsRecord(places[4], labels, "inc", cost[0] as f64);
  }
}
