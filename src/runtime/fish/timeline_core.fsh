// Pure-Fish implementation of the runtime timeline Trace Event JSON writer
// (matching src/runtime/timeline.c) and allocation profiler / leak report
// formatter (matching src/runtime/profile.c).

// Chrome Trace Event phases: standard duration/complete/instant/counter phases
// plus async span and metadata phases emitted by the scheduler timeline.
export type TracePhase = "B" | "E" | "X" | "i" | "C" | "b" | "e" | "M";

export type TraceArgValue =
  | { kind: "str"; value: string }
  | { kind: "int"; value: i64 }
  | { kind: "float"; value: f64 }
  | { kind: "bool"; value: boolean };

export type TraceArg = {
  key: string;
  value: TraceArgValue;
};

export type TraceEvent = {
  ph: TracePhase;
  name: string;
  cat: string;
  pid: i64;
  tid: i64;
  tsUs: f64;
  durUs?: f64;
  scope?: string;
  id?: string;
  args: TraceArg[];
};

export function argStr(key: string, value: string): TraceArg {
  return { key, value: { kind: "str", value } };
}

export function argInt(key: string, value: i64): TraceArg {
  return { key, value: { kind: "int", value } };
}

export function argFloat(key: string, value: f64): TraceArg {
  return { key, value: { kind: "float", value } };
}

export function argBool(key: string, value: boolean): TraceArg {
  return { key, value: { kind: "bool", value } };
}

const HEX_LOWER = "0123456789abcdef";

function hex4(code: u32): string {
  const d0 = HEX_LOWER.charAt(((code >> 12) & 0xf) as i64);
  const d1 = HEX_LOWER.charAt(((code >> 8) & 0xf) as i64);
  const d2 = HEX_LOWER.charAt(((code >> 4) & 0xf) as i64);
  const d3 = HEX_LOWER.charAt((code & 0xf) as i64);
  return `${d0}${d1}${d2}${d3}`;
}

// Encodes `s` as a JSON string literal, escaping quotes, backslashes, and
// ASCII control characters (< 0x20) as `\u00xx` to match src/runtime/timeline.c.
export function jsonEscapeString(s: string): string {
  let out = '"';
  let start: usize = 0;
  for (let i: usize = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code === 34 || code === 92) {
      if (i > start) out += s.slice(start as i64, i as i64);
      out += code === 34 ? '\\"' : "\\\\";
      start = i + 1;
    } else if (code < 32) {
      if (i > start) out += s.slice(start as i64, i as i64);
      out += `\\u${hex4(code as u32)}`;
      start = i + 1;
    }
  }
  if (start < s.length) out += s.slice(start as i64);
  out += '"';
  return out;
}

function formatMicros(us: f64): string {
  if (!Number.isFinite(us)) return "0.000";
  return us.toFixed(3);
}

function formatArgValue(v: Ref<TraceArgValue>): string {
  if (v.kind === "str") return jsonEscapeString(v.value);
  if (v.kind === "int") return `${v.value}`;
  if (v.kind === "bool") return v.value ? "true" : "false";
  if (!Number.isFinite(v.value)) return "0";
  return `${v.value}`;
}

// Serializes a single Chrome Trace Event as a compact JSON object line.
export function formatTraceEvent(ev: Ref<TraceEvent>): string {
  let out = `{"ph":${jsonEscapeString(ev.ph)},"ts":${formatMicros(ev.tsUs)},"pid":${ev.pid},"tid":${ev.tid},"name":${jsonEscapeString(ev.name)}`;
  if (ev.cat !== "") out += `,"cat":${jsonEscapeString(ev.cat)}`;
  if (ev.durUs !== undefined) out += `,"dur":${formatMicros(ev.durUs!)}`;
  if (ev.scope !== undefined && ev.scope! !== "")
    out += `,"s":${jsonEscapeString(ev.scope!)}`;
  if (ev.id !== undefined && ev.id! !== "")
    out += `,"id":${jsonEscapeString(ev.id!)}`;
  if (ev.args.length > 0) {
    out += ',"args":{';
    for (let i: usize = 0; i < ev.args.length; i++) {
      const a: Ref<TraceArg> = ev.args[i]!;
      if (i > 0) out += ",";
      out += `${jsonEscapeString(a.key)}:${formatArgValue(a.value)}`;
    }
    out += "}";
  }
  out += "}";
  return out;
}

function pollResultName(result: i32, preempted: boolean): string {
  if (result === 0 && preempted) return "preempted";
  if (result === 0) return "pending";
  if (result === 1) return "ready";
  if (result === 2) return "threw";
  if (result === 3) return "panicked";
  if (result === 4) return "aborted";
  return "unknown";
}

function taskLabel(taskId: i64, taskName: string): string {
  return taskName !== "" ? taskName : `task ${taskId}`;
}

// Buffered Chrome Trace Event writer. Records thread metadata and trace events
// relative to the first event timestamp, then serializes either as the object
// envelope used by src/runtime/timeline.c or as a top-level JSON array.
export class TraceWriter {
  pid: i64;
  originNs: i64;
  hasOrigin: boolean;
  events: string[];
  eventCount: i64;
  written: boolean;
  threadNames: Map<i64, string>;

  constructor(pid: i64 = 1) {
    this.pid = pid;
    this.originNs = 0;
    this.hasOrigin = false;
    this.events = [];
    this.eventCount = 0;
    this.written = false;
    this.threadNames = new Map<i64, string>();
  }

  setOrigin(this: Mut<this>, ns: i64): void {
    this.originNs = ns;
    this.hasOrigin = true;
  }

  private relativeUs(this: Mut<this>, tsNs: i64): f64 {
    if (!this.hasOrigin) {
      this.originNs = tsNs;
      this.hasOrigin = true;
    }
    return ((tsNs - this.originNs) as f64) / 1000.0;
  }

  registerThread(this: Mut<this>, tid: i64, name: string): void {
    if (this.written) return;
    if (this.threadNames.has(tid)) return;
    const label = name !== "" ? name : `thread ${tid}`;
    this.threadNames.set(tid, label);
    const meta = `{"name":"thread_name","ph":"M","pid":${this.pid},"tid":${tid},"args":{"name":${jsonEscapeString(label)}}}`;
    this.events.push(meta);
    this.eventCount += 1;
  }

  writeEvent(this: Mut<this>, ev: TraceEvent): boolean {
    if (this.written) return false;
    this.events.push(formatTraceEvent(ev));
    this.eventCount += 1;
    return true;
  }

  writeBegin(
    this: Mut<this>,
    name: string,
    cat: string,
    tid: i64,
    tsNs: i64,
    args: TraceArg[] = [],
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(tsNs);
    return this.writeEvent({
      ph: "B",
      name,
      cat,
      pid: this.pid,
      tid,
      tsUs,
      args,
    });
  }

  writeEnd(
    this: Mut<this>,
    name: string,
    cat: string,
    tid: i64,
    tsNs: i64,
    args: TraceArg[] = [],
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(tsNs);
    return this.writeEvent({
      ph: "E",
      name,
      cat,
      pid: this.pid,
      tid,
      tsUs,
      args,
    });
  }

  writeComplete(
    this: Mut<this>,
    name: string,
    cat: string,
    tid: i64,
    tsNs: i64,
    durNs: i64,
    args: TraceArg[] = [],
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(tsNs);
    const durUs = (durNs as f64) / 1000.0;
    return this.writeEvent({
      ph: "X",
      name,
      cat,
      pid: this.pid,
      tid,
      tsUs,
      durUs,
      args,
    });
  }

  writeInstant(
    this: Mut<this>,
    name: string,
    cat: string,
    tid: i64,
    tsNs: i64,
    scope: string = "t",
    args: TraceArg[] = [],
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(tsNs);
    return this.writeEvent({
      ph: "i",
      name,
      cat,
      pid: this.pid,
      tid,
      tsUs,
      scope,
      args,
    });
  }

  writeCounter(
    this: Mut<this>,
    name: string,
    cat: string,
    tid: i64,
    tsNs: i64,
    args: TraceArg[] = [],
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(tsNs);
    return this.writeEvent({
      ph: "C",
      name,
      cat,
      pid: this.pid,
      tid,
      tsUs,
      args,
    });
  }

  // Scheduler spawn event pair matching fsh_tl_spawn in src/runtime/timeline.c.
  writeSpawn(
    this: Mut<this>,
    taskId: i64,
    taskName: string,
    spawnSite: string,
    blocking: boolean,
    tid: i64,
    createdNs: i64,
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(createdNs);
    this.writeEvent({
      ph: "i",
      name: "spawn",
      cat: "spawn",
      pid: this.pid,
      tid,
      tsUs,
      scope: "t",
      args: [argInt("task", taskId), argStr("site", spawnSite)],
    });
    return this.writeEvent({
      ph: "b",
      name: taskLabel(taskId, taskName),
      cat: "task",
      pid: this.pid,
      tid,
      tsUs,
      id: `${taskId}`,
      args: [argBool("blocking", blocking)],
    });
  }

  // Scheduler poll event matching fsh_tl_poll in src/runtime/timeline.c.
  writePoll(
    this: Mut<this>,
    taskId: i64,
    taskName: string,
    polls: i64,
    result: i32,
    preempted: boolean,
    tid: i64,
    beganNs: i64,
    endedNs: i64,
  ): boolean {
    if (this.written) return false;
    const how = pollResultName(result, preempted);
    const label = taskLabel(taskId, taskName);
    const tsUs = this.relativeUs(beganNs);
    const durUs = ((endedNs - beganNs) as f64) / 1000.0;
    this.writeEvent({
      ph: "X",
      name: label,
      cat: "poll",
      pid: this.pid,
      tid,
      tsUs,
      durUs,
      args: [
        argInt("task", taskId),
        argInt("poll", polls),
        argStr("result", how),
      ],
    });
    if (result !== 0) {
      const endUs = this.relativeUs(endedNs);
      this.writeEvent({
        ph: "e",
        name: label,
        cat: "task",
        pid: this.pid,
        tid,
        tsUs: endUs,
        id: `${taskId}`,
        args: [argStr("result", how)],
      });
    }
    return true;
  }

  // Scheduler wake event matching fsh_tl_wake in src/runtime/timeline.c.
  writeWake(
    this: Mut<this>,
    taskId: i64,
    taskName: string,
    tid: i64,
    atNs: i64,
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(atNs);
    return this.writeEvent({
      ph: "i",
      name: "wake",
      cat: "wake",
      pid: this.pid,
      tid,
      tsUs,
      scope: "t",
      args: [argInt("task", taskId), argStr("to", taskLabel(taskId, taskName))],
    });
  }

  // Reactor I/O wait span matching fsh_tl_io in src/runtime/timeline.c.
  writeIo(
    this: Mut<this>,
    taskId: i64,
    fd: i32,
    writing: boolean,
    starting: boolean,
    closing: boolean,
    tid: i64,
    atNs: i64,
  ): boolean {
    if (this.written) return false;
    const tsUs = this.relativeUs(atNs);
    const op = writing ? "write" : "read";
    let args: TraceArg[] = [argInt("task", taskId)];
    if (!starting) args.push(argStr("ended", closing ? "closed" : "ready"));
    return this.writeEvent({
      ph: starting ? "b" : "e",
      name: `${op} fd ${fd}`,
      cat: "io",
      pid: this.pid,
      tid,
      tsUs,
      id: `io ${taskId}`,
      args,
    });
  }

  // Serializes as Chrome Trace Event object format matching src/runtime/timeline.c.
  toJson(): string {
    const body = this.events.join(",\n");
    return `{"traceEvents":[\n${body}\n],"displayTimeUnit":"ms"}\n`;
  }

  // Serializes as a standalone JSON array `[...]\n`.
  toArrayJson(): string {
    if (this.events.length === 0) return "[]\n";
    return `[\n${this.events.join(",\n")}\n]\n`;
  }

  count(): i64 {
    return this.eventCount;
  }

  markWritten(this: Mut<this>): void {
    this.written = true;
  }

  clear(this: Mut<this>): void {
    this.originNs = 0;
    this.hasOrigin = false;
    this.events = [];
    this.eventCount = 0;
    this.written = false;
    this.threadNames = new Map<i64, string>();
  }
}

// Allocation site statistics matching src/runtime/profile.c and scripts/memsites.fsh.
export type AllocSite = {
  site: string;
  name: string;
  liveCount: i64;
  liveBytes: i64;
  totalCount: i64;
  totalBytes: i64;
};

// Copy site statistics matching fsh_copy_report in src/runtime/profile.c.
export type CopySite = {
  site: string;
  name: string;
  count: i64;
  bytes: i64;
  cloned: i64;
};

// Aggregated allocation snapshot.
export type ProfileSnapshot = {
  sites: AllocSite[];
  totalCount: i64;
  totalBytes: i64;
};

function compareAllocSite(a: Ref<AllocSite>, b: Ref<AllocSite>): i32 {
  if (a.liveBytes !== b.liveBytes) return a.liveBytes > b.liveBytes ? -1 : 1;
  if (a.liveCount !== b.liveCount) return a.liveCount > b.liveCount ? -1 : 1;
  if (a.site !== b.site) return a.site < b.site ? -1 : 1;
  if (a.name !== b.name) return a.name < b.name ? -1 : 1;
  return 0;
}

function compareCopySite(a: Ref<CopySite>, b: Ref<CopySite>): i32 {
  if (a.bytes !== b.bytes) return a.bytes > b.bytes ? -1 : 1;
  if (a.count !== b.count) return a.count > b.count ? -1 : 1;
  if (a.site !== b.site) return a.site < b.site ? -1 : 1;
  if (a.name !== b.name) return a.name < b.name ? -1 : 1;
  return 0;
}

// Formats a byte count using binary IEC units (B, KiB, MiB, GiB).
export function formatBytes(bytes: i64): string {
  const neg = bytes < 0;
  const abs: i64 = neg ? -bytes : bytes;
  const prefix = neg ? "-" : "";
  if (abs < 1024) return `${prefix}${abs} B`;
  const kib = (abs as f64) / 1024.0;
  if (abs < 1048576) return `${prefix}${kib.toFixed(1)} KiB`;
  const mib = (abs as f64) / 1048576.0;
  if (abs < 1073741824) return `${prefix}${mib.toFixed(1)} MiB`;
  const gib = (abs as f64) / 1073741824.0;
  return `${prefix}${gib.toFixed(1)} GiB`;
}

// Groups duplicate `(site, name)` entries, sums their live and total counts/bytes,
// and sorts descending by live bytes.
export function makeProfileSnapshot(
  rawSites: Ref<AllocSite[]>,
): ProfileSnapshot {
  let index = new Map<string, usize>();
  let grouped: AllocSite[] = [];
  let totalCount: i64 = 0;
  let totalBytes: i64 = 0;
  for (let i: usize = 0; i < rawSites.length; i++) {
    const s: Ref<AllocSite> = rawSites[i]!;
    totalCount += s.liveCount;
    totalBytes += s.liveBytes;
    const key = `${s.site}\u0000${s.name}`;
    const existing = index.get(key);
    if (existing === undefined) {
      index.set(key, grouped.length);
      grouped.push({
        site: s.site,
        name: s.name,
        liveCount: s.liveCount,
        liveBytes: s.liveBytes,
        totalCount: s.totalCount,
        totalBytes: s.totalBytes,
      });
    } else {
      grouped[existing!]!.liveCount += s.liveCount;
      grouped[existing!]!.liveBytes += s.liveBytes;
      grouped[existing!]!.totalCount += s.totalCount;
      grouped[existing!]!.totalBytes += s.totalBytes;
    }
  }
  grouped.sort((a, b) => compareAllocSite(a, b));
  return { sites: grouped, totalCount, totalBytes };
}

// Sums allocation sites per function name, clearing `site`, sorted by live bytes descending.
export function aggregateByFunction(sites: Ref<AllocSite[]>): AllocSite[] {
  let index = new Map<string, usize>();
  let out: AllocSite[] = [];
  for (let i: usize = 0; i < sites.length; i++) {
    const s: Ref<AllocSite> = sites[i]!;
    const fnName = s.name === "" ? "<runtime>" : s.name;
    const existing = index.get(fnName);
    if (existing === undefined) {
      index.set(fnName, out.length);
      out.push({
        site: "",
        name: fnName,
        liveCount: s.liveCount,
        liveBytes: s.liveBytes,
        totalCount: s.totalCount,
        totalBytes: s.totalBytes,
      });
    } else {
      out[existing!]!.liveCount += s.liveCount;
      out[existing!]!.liveBytes += s.liveBytes;
      out[existing!]!.totalCount += s.totalCount;
      out[existing!]!.totalBytes += s.totalBytes;
    }
  }
  out.sort((a, b) => compareAllocSite(a, b));
  return out;
}

// Returns the top `limit` sites sorted by live bytes descending.
export function topSites(sites: Ref<AllocSite[]>, limit: usize): AllocSite[] {
  let sorted: AllocSite[] = [];
  for (let i: usize = 0; i < sites.length; i++) {
    const s: Ref<AllocSite> = sites[i]!;
    sorted.push({
      site: s.site,
      name: s.name,
      liveCount: s.liveCount,
      liveBytes: s.liveBytes,
      totalCount: s.totalCount,
      totalBytes: s.totalBytes,
    });
  }
  sorted.sort((a, b) => compareAllocSite(a, b));
  if (limit === 0 || sorted.length <= limit) return sorted;
  return sorted.slice(0, limit as i64);
}

function formatWhere(site: string, name: string): string {
  if (name === "" || name === "<runtime>") return "at <runtime>";
  if (site !== "") return `at ${site} in ${name}`;
  return `in ${name}`;
}

// Formats the leak report matching fsh_leak_report in src/runtime/profile.c.
// When `topN` is provided and smaller than the site count, truncates and notes
// how many remaining sites were omitted.
export function formatLeakReport(
  snapshot: Ref<ProfileSnapshot>,
  topN?: usize,
): string {
  const n = snapshot.totalCount;
  const total = snapshot.totalBytes;
  const allocWord = n === 1 ? "allocation" : "allocations";
  const byteWord = total === 1 ? "byte" : "bytes";
  let out = `fish: leaked ${n} ${allocWord} (${total} ${byteWord})\n`;
  if (n === 0 && total === 0) return out;
  const ranked = topSites(snapshot.sites, 0);
  const limit =
    topN !== undefined && topN! > 0 && topN! < ranked.length
      ? topN!
      : ranked.length;
  for (let i: usize = 0; i < limit; i++) {
    const g: Ref<AllocSite> = ranked[i]!;
    const gAlloc = g.liveCount === 1 ? "allocation" : "allocations";
    const gByte = g.liveBytes === 1 ? "byte" : "bytes";
    out += `  ${g.liveCount} ${gAlloc}, ${g.liveBytes} ${gByte}, ${formatWhere(g.site, g.name)}\n`;
  }
  if (limit < ranked.length) {
    const rest = ranked.length - limit;
    const siteWord = rest === 1 ? "site" : "sites";
    out += `  ... and ${rest} more ${siteWord}\n`;
  }
  return out;
}

function formatSiteTable(
  title: string,
  rows: Ref<AllocSite[]>,
  topN: usize,
): string {
  let out = `\n${title}\n${"bytes".padStart(14)}${"count".padStart(11)}  where\n`;
  const limit = topN > 0 && topN < rows.length ? topN : rows.length;
  for (let i: usize = 0; i < limit; i++) {
    const r: Ref<AllocSite> = rows[i]!;
    const where =
      r.site === ""
        ? r.name === ""
          ? "<runtime>"
          : r.name
        : `${r.site} in ${r.name === "" ? "<runtime>" : r.name}`;
    out += `${`${r.liveBytes}`.padStart(14)}${`${r.liveCount}`.padStart(11)}  ${where}\n`;
  }
  if (limit < rows.length) {
    out += `${"".padStart(25)}  and ${rows.length - limit} more\n`;
  }
  return out;
}

// Formats a human-readable allocation site summary with by-function and by-site
// tables matching scripts/memsites.fsh.
export function formatSiteReport(
  snapshot: Ref<ProfileSnapshot>,
  topN: usize = 30,
): string {
  const byFn = aggregateByFunction(snapshot.sites);
  const bySite = topSites(snapshot.sites, 0);
  const allocWord = snapshot.totalCount === 1 ? "allocation" : "allocations";
  const siteWord = bySite.length === 1 ? "site" : "sites";
  let out = `live: ${snapshot.totalCount} ${allocWord}, ${snapshot.totalBytes} bytes (${formatBytes(snapshot.totalBytes)}), at ${bySite.length} ${siteWord}\n`;
  if (bySite.length === 0) return out;
  out += formatSiteTable("by function", byFn, topN);
  out += formatSiteTable("by site", bySite, topN);
  return out;
}

// Formats the copy-site report matching fsh_copy_report in src/runtime/profile.c.
export function formatCopyReport(
  copies: Ref<CopySite[]>,
  topN?: usize,
): string {
  let index = new Map<string, usize>();
  let grouped: CopySite[] = [];
  let totalCount: i64 = 0;
  let totalBytes: i64 = 0;
  for (let i: usize = 0; i < copies.length; i++) {
    const c: Ref<CopySite> = copies[i]!;
    totalCount += c.count;
    totalBytes += c.bytes;
    const key = `${c.site}\u0000${c.name}`;
    const existing = index.get(key);
    if (existing === undefined) {
      index.set(key, grouped.length);
      grouped.push({
        site: c.site,
        name: c.name,
        count: c.count,
        bytes: c.bytes,
        cloned: c.cloned,
      });
    } else {
      grouped[existing!]!.count += c.count;
      grouped[existing!]!.bytes += c.bytes;
      grouped[existing!]!.cloned += c.cloned;
    }
  }
  grouped.sort((a, b) => compareCopySite(a, b));
  let out = `fish: copied ${totalCount} times (${totalBytes} bytes)\n`;
  const limit =
    topN !== undefined && topN! > 0 && topN! < grouped.length
      ? topN!
      : grouped.length;
  for (let i: usize = 0; i < limit; i++) {
    const g: Ref<CopySite> = grouped[i]!;
    out += `  ${g.count} copies, ${g.bytes} bytes, ${g.cloned} cloned, ${formatWhere(g.site, g.name)}\n`;
  }
  if (limit < grouped.length) {
    const rest = grouped.length - limit;
    const siteWord = rest === 1 ? "site" : "sites";
    out += `  ... and ${rest} more ${siteWord}\n`;
  }
  return out;
}
