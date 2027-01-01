import { hmac, randomBytes, timingSafeEqual } from "std:crypto";

declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;
declare function fsh_rt_utc_offset(at: i64): i64;
declare function fsh_rt_zone_offset(name: Ptr<u8>, length: i64, at: i64): i64;

// Jobs in a database table, fish_jobs, made when a queue opens and finds it missing: std:postgres's
// PostgresQueue claims them with FOR UPDATE SKIP LOCKED, std:sqlite's SqliteQueue inside a
// BEGIN IMMEDIATE transaction. A job is tried until it completes or its attempts are spent, then
// kept as a dead letter with its last error.

// A job a worker claimed: run it, then complete or fail it. attempts counts this one.
export type Job = {
  id: i64;
  queue: string;
  payload: string;
  attempts: i64;
  maxAttempts: i64;
};

// A job that used up its attempts, with the error its last one failed with.
export type DeadJob = {
  id: i64;
  queue: string;
  payload: string;
  attempts: i64;
  error: string;
};

// How long a claim hides a job before another worker may claim it again (ms, default five
// minutes), and the first retry's delay (ms, default a second), doubling with each attempt up to
// an hour.
export type QueueOptions = { lease?: i64; backoff?: i64 };

// How long a job waits before it is due (ms, default none), how many times it may be tried
// (default 5), its priority (default 0; higher priority claimed first), an optional uniqueKey
// that deduplicates active (waiting or running) jobs in the same queue, and optional repeating
// cron schedule fields.
export type EnqueueOptions = {
  delay?: i64;
  maxAttempts?: i64;
  priority?: i64;
  uniqueKey?: string;
  cron?: string;
  tz?: string;
  repeatKey?: string;
};

// Options for scheduling a repeating cron job.
export type RepeatOptions = {
  maxAttempts?: i64;
  priority?: i64;
  tz?: string;
  repeatKey?: string;
  uniqueKey?: string;
};

// A queue's options with their defaults filled in.
export type QueueSettings = { lease: i64; backoff: i64 };

const MAX_BACKOFF: i64 = 3_600_000;

// The error a job whose lease ran out on its last attempt is dead-lettered with.
export const __LEASE_LAPSED = "its lease ran out on its last attempt";

export function __queueSettings(
  options: Ref<QueueOptions>,
): QueueSettings throws TypeError {
  const lease = options.lease ?? 300_000;
  const backoff = options.backoff ?? 1000;
  if (lease < 0) throw new TypeError("a queue's lease can't be negative");
  if (backoff < 0) throw new TypeError("a queue's backoff can't be negative");
  return { lease, backoff };
}

export type JobSettings = {
  delay: i64;
  maxAttempts: i64;
  priority: i64;
  uniqueKey: string | null;
  cron: string | null;
  tz: string | null;
  repeatKey: string | null;
};

type JobCron = {
  minutes: boolean[];
  hours: boolean[];
  days: boolean[];
  months: boolean[];
  weekdays: boolean[];
  dayStar: boolean;
  weekdayStar: boolean;
};

function jobCronIsUtc(zone: Ref<string>): boolean {
  const u = zone.toUpperCase();
  return u === "UTC" || u === "ETC/UTC" || u === "GMT" || u === "Z";
}

function jobCronZoneOffsetMaybe(zone: Ref<string>, ms: i64): i64 | undefined {
  const name = new TextEncoder().encode(zone.clone());
  const at = (ms - (((ms % 1000) + 1000) % 1000)) / 1000;
  const none: i64 = 1000000000;
  const seconds =
    name.length === 0
      ? none
      : unsafe { fsh_rt_zone_offset(ptrOf(name[0]), name.length as i64, at) };
  if (seconds === none) return undefined;
  return seconds * 1000;
}

function jobCronCheckZone(
  timezone: string | undefined,
): string throws TypeError {
  if (timezone === undefined || jobCronIsUtc(timezone)) return "utc";
  if (timezone === "local") return "local";
  if (jobCronZoneOffsetMaybe(timezone, 0) === undefined)
    throw new TypeError(
      'unknown timezone "' +
        timezone +
        '": expected "utc", "local", or an IANA time zone name',
    );
  return timezone;
}

function jobCronZoneOffset(zone: Ref<string>, ms: i64): i64 {
  if (zone === "utc") return 0;
  if (zone === "local") return 1000 * unsafe { fsh_rt_utc_offset(ms / 1000) };
  const offset = jobCronZoneOffsetMaybe(zone, ms);
  return offset ?? 0;
}

function jobCronValue(text: string, names: Ref<string[]>, first: i64): i64 {
  const named = names.indexOf(text.toUpperCase());
  if (named >= 0) return named + first;
  if (text.length === 0 || text.length > 4) return -1;
  let n: i64 = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i) as i64;
    if (c < 48 || c > 57) return -1;
    n = n * 10 + c - 48;
  }
  return n;
}

function jobCronField(
  expression: Ref<string>,
  field: string,
  what: string,
  min: i64,
  max: i64,
  names: Ref<string[]>,
): boolean[] throws TypeError {
  let out: boolean[] = new Array(max + 1).fill(false);
  for (const part of field.split(",")) {
    const slash = part.indexOf("/");
    const range = slash < 0 ? part : part.slice(0, slash);
    const step = slash < 0 ? 1 : jobCronValue(part.slice(slash + 1), [], 0);
    let lo = min;
    let hi = max;
    if (range !== "*") {
      const dash = range.indexOf("-");
      lo = jobCronValue(dash < 0 ? range : range.slice(0, dash), names, min);
      hi =
        dash >= 0
          ? jobCronValue(range.slice(dash + 1), names, min)
          : slash >= 0
            ? max
            : lo;
    }
    if (lo < min || hi > max || lo > hi || step < 1)
      throw new TypeError(
        'in the cron expression "' +
          expression +
          '", the ' +
          what +
          " field takes values from " +
          String(min) +
          " to " +
          String(max) +
          ', so "' +
          part +
          "\" isn't one",
      );
    for (let v = lo; v <= hi; v += step) out[v as usize] = true;
  }
  return out;
}

function jobCronParse(expression: Ref<string>): JobCron throws TypeError {
  const fields = expression
    .replaceAll("\t", " ")
    .split(" ")
    .filter((f) => f.length > 0);
  if (fields.length !== 5)
    throw new TypeError(
      'a cron expression has five fields, minute hour day-of-month month weekday, as in "*/5 * * * *", so "' +
        expression +
        "\" isn't one",
    );
  const minutes = jobCronField(expression, fields[0], "minute", 0, 59, []);
  const hours = jobCronField(expression, fields[1], "hour", 0, 23, []);
  const days = jobCronField(expression, fields[2], "day-of-month", 1, 31, []);
  const months = jobCronField(
    expression,
    fields[3],
    "month",
    1,
    12,
    "JAN,FEB,MAR,APR,MAY,JUN,JUL,AUG,SEP,OCT,NOV,DEC".split(","),
  );
  let weekdays = jobCronField(
    expression,
    fields[4],
    "weekday",
    0,
    7,
    "SUN,MON,TUE,WED,THU,FRI,SAT".split(","),
  );
  if (weekdays[7]) weekdays[0] = true;
  const dayStar = fields[2].startsWith("*");
  const weekdayStar = fields[4].startsWith("*");
  if (!dayStar && weekdayStar) {
    let first: i64 = 1;
    while (!days[first as usize]) first++;
    const lengths = [0, 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    let comes = false;
    for (let m: i64 = 1; m <= 12; m++)
      if (months[m as usize] && lengths[m as usize] >= first) comes = true;
    if (!comes)
      throw new TypeError(
        'the cron expression "' +
          expression +
          '" never runs: no month it chooses has day ' +
          String(first),
      );
  }
  return { minutes, hours, days, months, weekdays, dayStar, weekdayStar };
}

function jobCronDay(cron: Ref<JobCron>, day: i64, weekday: i64): boolean {
  const byDay = cron.days[day as usize];
  const byWeekday = cron.weekdays[weekday as usize];
  return cron.dayStar || cron.weekdayStar
    ? byDay && byWeekday
    : byDay || byWeekday;
}

function jobCronWall(cron: Ref<JobCron>, after: i64): i64 {
  let t = (after / 60000 + 1) * 60000;
  while (true) {
    const d = new Date(t);
    const month = (d.getUTCMonth() as i64) + 1;
    const day = d.getUTCDate() as i64;
    const weekday = d.getUTCDay() as i64;
    const hour = d.getUTCHours() as i64;
    const minute = d.getUTCMinutes() as i64;
    if (!cron.months[month as usize] || !jobCronDay(cron, day, weekday))
      t = (t / 86400000 + 1) * 86400000;
    else if (!cron.hours[hour as usize]) t = (t / 3600000 + 1) * 3600000;
    else if (!cron.minutes[minute as usize]) t += 60000;
    else return t;
  }
}

function jobCronResolveWall(wall: i64, zone: Ref<string>): i64 {
  const o0 = jobCronZoneOffset(zone, wall);
  const t0 = wall - o0;
  const halfDay: i64 = 43200000;
  const oBefore = jobCronZoneOffset(zone, t0 - halfDay);
  const oAfter = jobCronZoneOffset(zone, t0 + halfDay);
  if (oBefore === oAfter) return wall - oBefore;
  const tBefore = wall - oBefore;
  const tAfter = wall - oAfter;
  const validBefore = jobCronZoneOffset(zone, tBefore) === oBefore;
  const validAfter = jobCronZoneOffset(zone, tAfter) === oAfter;
  if (validBefore && validAfter) return tBefore < tAfter ? tBefore : tAfter;
  if (validBefore) return tBefore;
  if (validAfter) return tAfter;
  let lo = (tAfter < tBefore ? tAfter : tBefore) / 1000;
  let hi = (tAfter < tBefore ? tBefore : tAfter) / 1000;
  const startOffset = jobCronZoneOffset(zone, lo * 1000);
  while (hi - lo > 1) {
    const mid = lo + (hi - lo) / 2;
    if (jobCronZoneOffset(zone, mid * 1000) === startOffset) lo = mid;
    else hi = mid;
  }
  const trans = hi * 1000;
  const rem = ((trans % 60000) + 60000) % 60000;
  return rem === 0 ? trans : trans + (60000 - rem);
}

function jobCronNextChecked(
  cron: Ref<JobCron>,
  after: i64,
  zone: Ref<string>,
): i64 {
  if (zone === "utc") return jobCronWall(cron, after);
  let cursor = after + jobCronZoneOffset(zone, after);
  while (true) {
    const wall = jobCronWall(cron, cursor);
    const at = jobCronResolveWall(wall, zone);
    if (at > after) return at;
    cursor = wall;
  }
}

export function __jobSettings(
  options: Ref<EnqueueOptions>,
): JobSettings throws TypeError {
  const delay = options.delay ?? 0;
  const maxAttempts = options.maxAttempts ?? 5;
  const priority = options.priority ?? 0;
  if (delay < 0) throw new TypeError("a job's delay can't be negative");
  if (maxAttempts < 1)
    throw new TypeError("a job needs maxAttempts of at least 1");
  let uniqueKey: string | null = null;
  if (options.uniqueKey !== undefined) {
    if (options.uniqueKey.length === 0)
      throw new TypeError("a job's uniqueKey can't be empty");
    uniqueKey = options.uniqueKey.clone();
  }
  let cron: string | null = null;
  let tz: string | null = null;
  let repeatKey: string | null = null;
  if (options.cron !== undefined) {
    if (options.cron.length === 0)
      throw new TypeError("a job's cron expression can't be empty");
    jobCronParse(options.cron);
    cron = options.cron.clone();
    tz = jobCronCheckZone(options.tz);
  } else if (options.tz !== undefined) {
    tz = jobCronCheckZone(options.tz);
  }
  if (options.repeatKey !== undefined) {
    if (options.repeatKey.length === 0)
      throw new TypeError("a job's repeatKey can't be empty");
    repeatKey = options.repeatKey.clone();
  }
  return { delay, maxAttempts, priority, uniqueKey, cron, tz, repeatKey };
}

// Computes the next UTC epoch timestamp (ms) matching cron after afterMs in tz (default UTC).
export function __nextCronSlot(
  cron: Ref<string>,
  afterMs: i64,
  tz: string | undefined,
): i64 throws TypeError {
  const parsed = jobCronParse(cron);
  const zone = jobCronCheckZone(tz);
  return jobCronNextChecked(parsed, afterMs, zone);
}

// Deterministic per-slot unique key for a repeating job so multiple replicas enqueue each
// scheduled slot at most once.
export function __repeatSlotKey(repeatKey: Ref<string>, slotMs: i64): string {
  return "repeat:" + repeatKey + ":" + String(slotMs);
}

// Resolves a stable repeat key for a repeating job from explicit repeatKey, uniqueKey, or
// the schedule and payload.
export function __resolvedRepeatKey(
  cron: Ref<string>,
  tz: Ref<string>,
  payload: Ref<string>,
  repeatKey: Ref<string | null>,
  uniqueKey: Ref<string | null>,
): string {
  if (repeatKey !== null) return repeatKey.clone();
  if (uniqueKey !== null) return uniqueKey.clone();
  return cron + "|" + tz + "|" + payload;
}

// The delay before the retry after attempt n: backoff, doubled for each attempt after the first.
export function __retryDelay(backoff: i64, attempts: i64): i64 {
  let delay = backoff;
  for (let i: i64 = 1; i < attempts && delay < MAX_BACKOFF; i++)
    delay = delay * 2;
  return delay < MAX_BACKOFF ? delay : MAX_BACKOFF;
}

// A random token naming one claim, in hex.
export function __claimToken(): string {
  let bytes: u8[] = new Array(16).fill(0 as u8);
  unsafe {
    fsh_rt_random_fill(mutPtrOf(bytes[0]), 16);
  }
  let out = "";
  for (const b of bytes) out += (b as i64).toString(16).padStart(2, "0");
  return out;
}

// The lifecycle state of a job shown on the queue page.
export type JobState = "waiting" | "running" | "dead";

// One job row shown on the queue page, across waiting, running, and dead states.
export type JobSummary = {
  id: i64;
  queue: string;
  payload: string;
  state: JobState;
  attempts: i64;
  maxAttempts: i64;
  runAt: i64;
  lastError: string;
};

export type __RawJobRow = {
  id: i64;
  queue: string;
  payload: string;
  state: string;
  attempts: i64;
  maxAttempts: i64;
  runAt: i64;
  lastError: string;
};

export function __jobState(raw: Ref<string>): JobState {
  if (raw === "running") return "running";
  if (raw === "dead") return "dead";
  return "waiting";
}

export const __DEFAULT_LIST_LIMIT: i64 = 200;
export const __MAX_LIST_LIMIT: i64 = 1000;

export function __clampListLimit(limit: i64 | undefined): i64 {
  const raw = limit ?? __DEFAULT_LIST_LIMIT;
  if (raw < 1) return 1;
  if (raw > __MAX_LIST_LIMIT) return __MAX_LIST_LIMIT;
  return raw;
}

// Common inspection and retry interface implemented by PostgresQueue and SqliteQueue.
export interface JobQueue {
  listJobs(queue?: string, limit?: i64): Promise<JobSummary[] | Error>;
  retryJob(id: i64, queue?: string): Promise<boolean | Error>;
}

// Authorization check for the job queue page. Return true to allow access; false denies with 401.
export type JobsPageAuth = (req: Request) => Promise<boolean>;

// Configuration for jobsPage and mountJobsPage. auth is required because the page displays job payloads.
export type JobsPageOptions = {
  auth: JobsPageAuth;
  basePath?: string;
  queue?: string;
  title?: string;
  limit?: i64;
  csrfSecret?: string;
  csrfCookieName?: string;
};

function escapeHtml(s: Ref<string>): string {
  let out = "";
  for (let i: i64 = 0; i < (s.length as i64); i++) {
    const ch = s.charAt(i);
    if (ch === "&") out += "&amp;";
    else if (ch === "<") out += "&lt;";
    else if (ch === ">") out += "&gt;";
    else if (ch === '"') out += "&quot;";
    else if (ch === "'") out += "&#39;";
    else out += ch;
  }
  return out;
}

function normalizeBasePath(raw: string | undefined): string {
  if (raw === undefined || raw === "" || raw === "/") return "";
  let p = raw.startsWith("/") ? raw.clone() : "/" + raw;
  while (p.length > 1 && p.endsWith("/")) p = p.slice(0, (p.length as i64) - 1);
  return p === "/" ? "" : p;
}

function queryParamsOf(url: Ref<string>): URLSearchParams {
  const q = url.indexOf("?");
  if (q < 0) return new URLSearchParams("");
  const hash = url.indexOf("#", q);
  const raw = hash < 0 ? url.slice(q + 1) : url.slice(q + 1, hash);
  return new URLSearchParams(raw);
}

function signCsrfToken(token: Ref<string>, secret: Ref<string>): string {
  const sig = hmac("sha256", secret.clone(), token.clone()).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
  return token + "." + sig;
}

function verifyCsrfCookie(
  cookieVal: string | null,
  secret: Ref<string>,
): string | null {
  if (cookieVal === null) return null;
  const dot = cookieVal.lastIndexOf(".");
  if (dot <= 0) return null;
  const token = cookieVal.slice(0, dot);
  const sig = cookieVal.slice(dot + 1);
  const expected = hmac("sha256", secret.clone(), token.clone()).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
  const a = new TextEncoder().encode(sig);
  const b = new TextEncoder().encode(expected);
  if (a.length !== b.length) return null;
  return timingSafeEqual(a, b) ? token : null;
}

function ensureCsrfToken(
  req: Ref<Request>,
  secret: Ref<string>,
  cookieName: Ref<string>,
): { token: string; setCookie: string | null } {
  const existing = verifyCsrfCookie(
    req.cookies.get(cookieName.clone()),
    secret,
  );
  if (existing !== null) return { token: existing, setCookie: null };
  const token = randomBytes(32).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
  return { token: token.clone(), setCookie: signCsrfToken(token, secret) };
}

function checkCsrfSubmission(
  req: Ref<Request>,
  form: Ref<FormData | null>,
  secret: Ref<string>,
  cookieName: Ref<string>,
): boolean {
  const expected = verifyCsrfCookie(
    req.cookies.get(cookieName.clone()),
    secret,
  );
  if (expected === null) return false;
  let given = req.headers.get("x-csrf-token");
  if (given === null && form !== null) {
    const val = form.get("_csrf");
    if (typeof val === "string") given = val;
  }
  if (given === null) return false;
  const a = new TextEncoder().encode(given);
  const b = new TextEncoder().encode(expected);
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}

function htmlResponse(
  html: string,
  status: i64 = 200,
  csrfCookieName?: string,
  csrfCookieVal?: string | null,
  basePath?: string,
): Response {
  let headers = new Headers();
  headers.set("content-type", "text/html; charset=utf-8");
  headers.set("x-content-type-options", "nosniff");
  headers.set("x-frame-options", "DENY");
  headers.set("cache-control", "no-store");
  let res = new Response(html, { status, headers });
  if (
    csrfCookieName !== undefined &&
    csrfCookieVal !== undefined &&
    csrfCookieVal !== null
  ) {
    const cookiePath =
      basePath !== undefined && basePath.length > 0 ? basePath : "/";
    res.cookies.set(csrfCookieName, csrfCookieVal, {
      path: cookiePath,
      httpOnly: true,
      sameSite: "lax",
    });
  }
  return res;
}

function redirectResponse(location: string, status: i64 = 303): Response {
  let headers = new Headers();
  headers.set("location", location);
  headers.set("cache-control", "no-store");
  return new Response("", { status, headers });
}

function formatRunAt(ms: i64): string {
  return new Date(ms).toISOString();
}

function renderSection(
  heading: string,
  sectionId: string,
  jobs: Ref<JobSummary[]>,
  withRetry: boolean,
  retryAction: Ref<string>,
  csrfToken: Ref<string>,
): string {
  let out =
    '<section id="' +
    escapeHtml(sectionId) +
    '"><h2>' +
    escapeHtml(heading) +
    " (" +
    String(jobs.length) +
    ")</h2><table><thead><tr>" +
    "<th>ID</th><th>Queue</th><th>Attempts</th><th>Run At</th><th>Payload</th><th>Last Error</th>";
  if (withRetry) out += "<th>Action</th>";
  out += "</tr></thead><tbody>";
  if (jobs.length === 0) {
    const cols = withRetry ? "7" : "6";
    out +=
      '<tr><td class="empty" colspan="' +
      cols +
      '">No ' +
      escapeHtml(sectionId) +
      " jobs.</td></tr>";
  } else {
    for (const j of jobs) {
      const idStr = String(j.id);
      const attemptsStr = String(j.attempts) + "/" + String(j.maxAttempts);
      const runAtStr = formatRunAt(j.runAt);
      const errHtml =
        j.lastError.length > 0
          ? '<span class="err">' + escapeHtml(j.lastError) + "</span>"
          : "-";
      out +=
        "<tr>" +
        "<td>" +
        escapeHtml(idStr) +
        "</td>" +
        "<td>" +
        escapeHtml(j.queue) +
        "</td>" +
        "<td>" +
        escapeHtml(attemptsStr) +
        "</td>" +
        "<td>" +
        escapeHtml(runAtStr) +
        "</td>" +
        "<td><pre><code>" +
        escapeHtml(j.payload) +
        "</code></pre></td>" +
        "<td>" +
        errHtml +
        "</td>";
      if (withRetry) {
        out +=
          '<td><form method="POST" action="' +
          escapeHtml(retryAction) +
          '">' +
          '<input type="hidden" name="_csrf" value="' +
          escapeHtml(csrfToken) +
          '">' +
          '<input type="hidden" name="id" value="' +
          escapeHtml(idStr) +
          '">' +
          '<button type="submit">Retry</button>' +
          "</form></td>";
      }
      out += "</tr>";
    }
  }
  out += "</tbody></table></section>";
  return out;
}

function renderJobsPage(
  title: Ref<string>,
  queueFilter: Ref<string>,
  waiting: Ref<JobSummary[]>,
  running: Ref<JobSummary[]>,
  dead: Ref<JobSummary[]>,
  retryAction: Ref<string>,
  csrfToken: Ref<string>,
): string {
  const scopeNote =
    queueFilter.length > 0 ? " (queue: " + queueFilter + ")" : "";
  const summary =
    String(waiting.length) +
    " waiting, " +
    String(running.length) +
    " running, " +
    String(dead.length) +
    " dead" +
    scopeNote;
  return (
    "<!doctype html>\n" +
    '<html lang="en"><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    "<title>" +
    escapeHtml(title) +
    "</title>" +
    "<style>" +
    "body{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;margin:20px;color:#111;background:#fafafa}" +
    "h1{font-size:16px;margin:0 0 8px}" +
    "h2{font-size:14px;margin:18px 0 8px}" +
    "p{font-size:12px;color:#555;margin:0 0 12px}" +
    "table{border-collapse:collapse;width:100%;font-size:13px;background:#fff;margin-bottom:16px}" +
    "th,td{border:1px solid #ddd;padding:6px 8px;text-align:left;vertical-align:top}" +
    "th{background:#f0f0f0}" +
    "pre,code{font-family:inherit;margin:0;white-space:pre-wrap;word-break:break-word}" +
    "button{font-family:inherit;font-size:12px;padding:3px 8px;border:1px solid #bbb;background:#fff;color:#111;cursor:pointer}" +
    "button:hover{background:#f0f0f0}" +
    ".err{color:#991b1b}" +
    ".empty{color:#666;font-style:italic}" +
    "</style></head><body>" +
    "<h1>" +
    escapeHtml(title) +
    "</h1>" +
    '<p id="meta">' +
    escapeHtml(summary) +
    "</p>" +
    renderSection(
      "Waiting",
      "waiting",
      waiting,
      false,
      retryAction,
      csrfToken,
    ) +
    renderSection(
      "Running",
      "running",
      running,
      false,
      retryAction,
      csrfToken,
    ) +
    renderSection("Dead", "dead", dead, true, retryAction, csrfToken) +
    "</body></html>\n"
  );
}

type JobsPageState<Q extends JobQueue> = {
  queue: Q;
  basePath: string;
  queueFilter: string;
  title: string;
  limit: i64;
  auth: JobsPageAuth;
  csrfSecret: string;
  csrfCookieName: string;
};

function queueHandle<Q extends JobQueue>(
  state: Ref<shared<JobsPageState<Q>>>,
): Q {
  return state.update((v) => v.queue.clone());
}

async function authorize<Q extends JobQueue>(
  state: shared<JobsPageState<Q>>,
  req: Request,
): Promise<Response | null> {
  const ok = await state.auth(req.clone());
  if (ok) return null;
  return htmlResponse(
    "<!doctype html><html><body><h1>401 Unauthorized</h1><p>Authentication required.</p></body></html>",
    401,
  );
}

// Builds a Router serving an inspection and retry page over a PostgresQueue or SqliteQueue.
// Lists waiting, running, and dead jobs with attempts and last error, and provides a CSRF-protected
// form to retry dead jobs through the queue's own retry method. Refuses construction without an
// auth check because the page displays job payloads.
export function jobsPage<Q extends JobQueue>(
  queue: Q,
  options: JobsPageOptions,
): Router throws TypeError {
  if (typeof options.auth !== "function") {
    throw new TypeError("jobsPage requires an auth check");
  }
  const basePath = normalizeBasePath(options.basePath ?? "/jobs");
  const queueFilter = options.queue ?? "";
  const title = options.title ?? "Fish Job Queue";
  const limit = __clampListLimit(options.limit);
  const csrfSecret =
    options.csrfSecret !== undefined && options.csrfSecret.length > 0
      ? options.csrfSecret.clone()
      : randomBytes(32).toBase64({ alphabet: "base64url", omitPadding: true });
  const csrfCookieName = options.csrfCookieName ?? "jobs_csrf";

  const bp = basePath.clone();
  const root = shared<JobsPageState<Q>>({
    queue,
    basePath,
    queueFilter,
    title,
    limit,
    auth: options.auth,
    csrfSecret,
    csrfCookieName,
  });

  let router = new Router();

  {
    const state = root.clone();
    const listHandler = async (req: Request): Promise<Response> => {
      const denied = await authorize<Q>(state.clone(), req.clone());
      if (denied !== null) return denied;
      const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
      const qs = queryParamsOf(req.url);
      const activeQueue =
        state.queueFilter.length > 0
          ? state.queueFilter.clone()
          : (qs.get("queue") ?? "").trim();

      const qh = queueHandle<Q>(state);
      let result: JobSummary[] | Error = [];
      if (activeQueue.length > 0) {
        result = await qh.listJobs(activeQueue.clone(), state.limit);
      } else {
        result = await qh.listJobs(undefined, state.limit);
      }
      if (result instanceof Error) {
        return htmlResponse(
          "<!doctype html><html><body><h1>500 Error</h1><p>" +
            escapeHtml(result.message) +
            "</p></body></html>",
          500,
        );
      }

      let waiting: JobSummary[] = [];
      let running: JobSummary[] = [];
      let dead: JobSummary[] = [];
      for (const job of result) {
        if (job.state === "running") running.push(job.clone());
        else if (job.state === "dead") dead.push(job.clone());
        else waiting.push(job.clone());
      }

      const retryAction = state.basePath + "/retry";
      const html = renderJobsPage(
        state.title,
        activeQueue,
        waiting,
        running,
        dead,
        retryAction,
        csrf.token,
      );
      return htmlResponse(
        html,
        200,
        state.csrfCookieName.clone(),
        csrf.setCookie,
        state.basePath.clone(),
      );
    };

    const rootPath = bp === "" ? "/" : bp.clone();
    router.get(rootPath, listHandler.clone());
    if (bp !== "") {
      router.get(bp + "/", listHandler);
    }
  }

  {
    const state = root.clone();
    router.post(bp + "/retry", async (req: Request): Promise<Response> => {
      const denied = await authorize<Q>(state.clone(), req.clone());
      if (denied !== null) return denied;

      let form: FormData | null = null;
      try {
        const copy = req.clone();
        form = await copy.formData();
      } catch (_e) {}

      if (
        !checkCsrfSubmission(req, form, state.csrfSecret, state.csrfCookieName)
      ) {
        return htmlResponse(
          "<!doctype html><html><body><h1>403 Forbidden</h1><p>Invalid CSRF token.</p></body></html>",
          403,
        );
      }

      let rawId = "";
      if (form !== null) {
        const val = form.get("id");
        if (typeof val === "string") rawId = val.trim();
      }
      if (!/^\d+$/.test(rawId)) {
        return htmlResponse(
          "<!doctype html><html><body><h1>400 Bad Request</h1><p>Invalid job id.</p></body></html>",
          400,
        );
      }
      const jobId = parseInt(rawId);
      if (jobId === null || jobId <= 0) {
        return htmlResponse(
          "<!doctype html><html><body><h1>400 Bad Request</h1><p>Invalid job id.</p></body></html>",
          400,
        );
      }

      const qh = queueHandle<Q>(state);
      let retried: boolean | Error = false;
      if (state.queueFilter.length > 0) {
        retried = await qh.retryJob(jobId, state.queueFilter.clone());
      } else {
        retried = await qh.retryJob(jobId);
      }
      if (retried instanceof Error) {
        return htmlResponse(
          "<!doctype html><html><body><h1>500 Error</h1><p>" +
            escapeHtml(retried.message) +
            "</p></body></html>",
          500,
        );
      }
      if (!retried) {
        return htmlResponse(
          "<!doctype html><html><body><h1>404 Not Found</h1><p>Dead job not found.</p></body></html>",
          404,
        );
      }

      const dest = state.basePath === "" ? "/" : state.basePath.clone();
      return redirectResponse(dest, 303);
    });
  }

  return router;
}

// Mounts the job queue page routes onto an existing Router.
export function mountJobsPage<Q extends JobQueue>(
  app: Mut<Router>,
  queue: Q,
  options: JobsPageOptions,
): void throws TypeError {
  const child = jobsPage(queue, options);
  app.route("/", child);
}
