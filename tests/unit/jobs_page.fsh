// Job queue inspection and retry page (std:jobs): lists waiting, running, and dead jobs over
// SqliteQueue and PostgresQueue, enforces auth before reading payloads, escapes HTML in all
// user-controlled fields, and protects dead-job retry forms against CSRF.
import { Database, SqliteQueue } from "std:sqlite";
import { testClient } from "std:testclient";
import {
  __clampListLimit,
  __jobState,
  jobsPage,
  mountJobsPage,
  type __RawJobRow,
  type JobQueue,
  type JobSummary,
} from "../../src/std/modules/jobs.fsh";
import { STD_MODULES } from "../../src/std.fsh";

// Wraps the stage-0 SqliteQueue and its Database so unit tests can exercise jobsPage against a
// real fish_jobs SQLite table and SqliteQueue.retry before stage-1 embeds the updated std:sqlite.
class TestSqliteJobQueue {
  private db: Database;
  private retryCount: shared<{ n: i64 }>;

  constructor(db: Database, retryCount: shared<{ n: i64 }>) {
    this.db = db;
    this.retryCount = retryCount;
  }

  clone(this: Ref<this>): TestSqliteJobQueue {
    return new TestSqliteJobQueue(this.db.clone(), this.retryCount.clone());
  }

  async listJobs(
    this: Ref<this>,
    queue?: string,
    limit?: i64,
  ): Promise<JobSummary[] | Error> {
    try {
      const now = Date.now();
      const cap = __clampListLimit(limit);
      const baseSql =
        "SELECT id, queue, payload, CASE WHEN state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?) THEN 'dead' WHEN state = 'ready' AND claim IS NOT NULL AND run_at > ? THEN 'running' ELSE 'waiting' END AS state, attempts, max_attempts AS maxAttempts, run_at AS runAt, coalesce(last_error, '') AS lastError FROM fish_jobs";
      let rows: __RawJobRow[] = [];
      if (queue !== undefined && queue.length > 0) {
        rows = await this.db.query<__RawJobRow>(
          baseSql + " WHERE queue = ? ORDER BY id LIMIT ?",
          [now, now, queue, cap],
        );
      } else {
        rows = await this.db.query<__RawJobRow>(
          baseSql + " ORDER BY id LIMIT ?",
          [now, now, cap],
        );
      }
      let out: JobSummary[] = [];
      for (const r of rows) {
        out.push({
          id: r.id,
          queue: r.queue.clone(),
          payload: r.payload.clone(),
          state: __jobState(r.state),
          attempts: r.attempts,
          maxAttempts: r.maxAttempts,
          runAt: r.runAt,
          lastError: r.lastError.clone(),
        });
      }
      return out;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async retryJob(
    this: Ref<this>,
    id: i64,
    queue?: string,
  ): Promise<boolean | Error> {
    try {
      const now = Date.now();
      let ok = false;
      if (queue !== undefined && queue.length > 0) {
        const out = await this.db.run(
          "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = ?, claim = NULL, last_error = NULL WHERE id = ? AND queue = ? AND (state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?))",
          [now, id, queue, now],
        );
        ok = out.changes > 0;
      } else {
        const q = await SqliteQueue.open(this.db.clone());
        ok = await q.retry(id);
        if (!ok) {
          const out = await this.db.run(
            "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = ?, claim = NULL, last_error = NULL WHERE id = ? AND state = 'ready' AND attempts >= max_attempts AND run_at <= ?",
            [now, id, now],
          );
          ok = out.changes > 0;
        }
      }
      if (ok) {
        this.retryCount.update((c) => {
          c.n += 1;
        });
      }
      return ok;
    } catch (e) {
      return new Error(e.message);
    }
  }
}

function extractCsrfCookie(res: Ref<Response>): string {
  const cookies = res.cookies.toSetCookieHeaders();
  for (const c of cookies) {
    if (c.startsWith("jobs_csrf=")) return c.split(";")[0]!;
  }
  return "";
}

function extractCsrfToken(html: Ref<string>): string {
  const marker = 'name="_csrf" value="';
  const at = html.indexOf(marker);
  if (at < 0) return "";
  const start = at + (marker.length as i64);
  const end = html.indexOf('"', start);
  if (end < 0) return "";
  return html.slice(start, end);
}

async function tokenAuth(req: Request): Promise<boolean> {
  return req.headers.get("authorization") === "Bearer ops-secret";
}

function authHeaders(token: string, cookie: string = ""): Headers {
  let h = new Headers();
  if (token !== "") h.set("authorization", "Bearer " + token);
  if (cookie !== "") h.set("cookie", cookie);
  return h;
}

function formHeaders(token: string, cookie: string): Headers {
  let h = authHeaders(token, cookie);
  h.set("content-type", "application/x-www-form-urlencoded");
  return h;
}

test("std:jobs, std:sqlite, and std:postgres expose JobQueue and jobsPage", () => {
  const jobsSrc = STD_MODULES["jobs"] ?? "";
  const sqliteSrc = STD_MODULES["sqlite"] ?? "";
  const pgSrc = STD_MODULES["postgres"] ?? "";
  assert(jobsSrc.includes("export function jobsPage"), "std:jobs exports jobsPage");
  assert(
    jobsSrc.includes("export function mountJobsPage"),
    "std:jobs exports mountJobsPage",
  );
  assert(
    jobsSrc.includes("export interface JobQueue"),
    "std:jobs exports JobQueue interface",
  );
  assert(
    sqliteSrc.includes("async listJobs(") &&
      sqliteSrc.includes("async retryJob("),
    "SqliteQueue implements JobQueue",
  );
  assert(
    pgSrc.includes("async listJobs(") &&
      pgSrc.includes("async retryJob(") &&
      pgSrc.includes("ADD COLUMN IF NOT EXISTS claim TEXT") &&
      pgSrc.includes("claim IS NOT NULL AND run_at > now()") &&
      pgSrc.includes("LIMIT $2"),
    "PostgresQueue implements bounded JobQueue with claim tracking",
  );
});

test("auth check is enforced before reading payloads on GET and POST", async () => {
  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 60_000,
    });
    await rawQueue.enqueue("emails", "top-secret-payload-xyz");

    const adapter = new TestSqliteJobQueue(db, shared({ n: 0 }));
    let authCalls = shared({ n: 0 });
    const callsRef = authCalls.clone();
    const page = jobsPage<TestSqliteJobQueue>(adapter, {
      auth: async (req: Request): Promise<boolean> => {
        callsRef.update((c) => {
          c.n += 1;
        });
        return req.headers.get("authorization") === "Bearer ops-secret";
      },
      csrfSecret: "test-secret-auth",
    });
    const client = testClient(page);

    const unauthGet = await client.get("/jobs");
    assert(unauthGet.status === 401, "missing auth returns 401");
    const unauthBody = await unauthGet.text();
    assert(
      !unauthBody.includes("top-secret-payload-xyz"),
      "unauthorized GET must not leak job payloads",
    );
    assert(
      unauthGet.headers.get("cache-control") === "no-store",
      "unauthorized response sets cache-control: no-store",
    );

    const wrongGet = await client.get("/jobs", {
      headers: authHeaders("wrong-token"),
    });
    assert(wrongGet.status === 401, "wrong token returns 401");

    const unauthPost = await client.post("/jobs/retry", {
      headers: formHeaders("", ""),
      body: "id=1&_csrf=fake",
    });
    assert(unauthPost.status === 401, "unauthorized POST returns 401");

    const okGet = await client.get("/jobs", {
      headers: authHeaders("ops-secret"),
    });
    assert(okGet.status === 200, "authorized GET returns 200");
    const okBody = await okGet.text();
    assert(
      okBody.includes("top-secret-payload-xyz"),
      "authorized GET shows job payload",
    );
    assert(
      authCalls.update((c) => c.n) === 4,
      "auth check ran on every request",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("lists waiting, running, and dead jobs with attempts, timestamps, and lastError", async () => {
  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 60_000,
    });

    // 1) Dead job: fails twice (maxAttempts: 2)
    const deadId = await rawQueue.enqueue("emails", '{"to":"dead@example.com"}', {
      maxAttempts: 2,
    });
    const c1 = await rawQueue.claim("emails");
    assert(c1 !== null && c1.id === deadId, "claim attempt 1");
    await rawQueue.fail(c1!, "smtp timeout");
    const c2 = await rawQueue.claim("emails");
    assert(c2 !== null && c2.id === deadId, "claim attempt 2");
    await rawQueue.fail(c2!, "mailbox full");

    // 2) Running job: claimed and still within its lease
    const runId = await rawQueue.enqueue("emails", '{"to":"running@example.com"}', {
      maxAttempts: 3,
    });
    const runningJob = await rawQueue.claim("emails");
    assert(runningJob !== null && runningJob.id === runId, "claim running job");

    // 3) Waiting job: enqueued and not yet claimed
    const waitId = await rawQueue.enqueue("emails", '{"to":"waiting@example.com"}', {
      maxAttempts: 5,
    });

    const adapter = new TestSqliteJobQueue(db, shared({ n: 0 }));
    const page = jobsPage<TestSqliteJobQueue>(adapter, {
      auth: async (req: Request) => await tokenAuth(req),
      csrfSecret: "test-secret-list",
    });
    const client = testClient(page);
    const res = await client.get("/jobs", {
      headers: authHeaders("ops-secret"),
    });
    assert(res.status === 200, "GET /jobs returns 200");
    assert(
      res.headers.get("x-frame-options") === "DENY",
      "sets x-frame-options: DENY",
    );
    assert(
      res.headers.get("x-content-type-options") === "nosniff",
      "sets x-content-type-options: nosniff",
    );

    const html = await res.text();
    assert(
      html.includes("1 waiting, 1 running, 1 dead"),
      "summary counts waiting, running, and dead jobs",
    );
    assert(
      html.includes("ui-monospace,SFMono-Regular,Menlo,monospace"),
      "shares monospace inspector styling",
    );
    assert(
      html.includes("background:#fafafa") && html.includes("background:#f0f0f0"),
      "shares inspector color palette",
    );

    const waitingStart = html.indexOf('<section id="waiting">');
    const runningStart = html.indexOf('<section id="running">');
    const deadStart = html.indexOf('<section id="dead">');
    assert(
      waitingStart >= 0 &&
        runningStart > waitingStart &&
        deadStart > runningStart,
      "renders waiting, running, and dead sections in order",
    );

    const waitingHtml = html.slice(waitingStart, runningStart);
    const runningHtml = html.slice(runningStart, deadStart);
    const deadHtml = html.slice(deadStart);

    assert(
      waitingHtml.includes("waiting@example.com") &&
        waitingHtml.includes("0/5") &&
        waitingHtml.includes(String(waitId)),
      "waiting section shows waiting job with attempts",
    );
    assert(
      runningHtml.includes("running@example.com") &&
        runningHtml.includes("1/3") &&
        runningHtml.includes(String(runId)),
      "running section shows running job with attempts",
    );
    assert(
      deadHtml.includes("dead@example.com") &&
        deadHtml.includes("2/2") &&
        deadHtml.includes("mailbox full") &&
        deadHtml.includes('action="/jobs/retry"') &&
        deadHtml.includes('name="id" value="' + String(deadId) + '"'),
      "dead section shows dead job, lastError, and retry form",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("HTML-escapes XSS payloads in queue name, payload, and lastError", async () => {
  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 60_000,
    });

    const xssQueue = 'q<script>alert("q")</script>';
    const xssPayload = '<img src=x onerror="alert(1)"> & \'quotes\'';
    const xssError = '<svg onload="alert(2)"><b>err</b>';

    const id = await rawQueue.enqueue(xssQueue.clone(), xssPayload, {
      maxAttempts: 1,
    });
    const claimed = await rawQueue.claim(xssQueue);
    assert(claimed !== null && claimed.id === id, "claimed xss job");
    await rawQueue.fail(claimed!, xssError);

    const adapter = new TestSqliteJobQueue(db, shared({ n: 0 }));
    const page = jobsPage<TestSqliteJobQueue>(adapter, {
      auth: async (req: Request) => await tokenAuth(req),
      title: 'Jobs <script>alert("t")</script>',
      csrfSecret: "test-secret-xss",
    });
    const client = testClient(page);
    const res = await client.get("/jobs", {
      headers: authHeaders("ops-secret"),
    });
    assert(res.status === 200, "GET returns 200");
    const html = await res.text();

    assert(!html.includes("<script>alert"), "no raw <script> tags in HTML");
    assert(!html.includes("<img src=x"), "no raw <img> tag in HTML");
    assert(!html.includes("<svg onload"), "no raw <svg> tag in HTML");
    assert(
      html.includes("&lt;script&gt;alert(&quot;q&quot;)&lt;/script&gt;"),
      "queue name is escaped",
    );
    assert(
      html.includes(
        "&lt;img src=x onerror=&quot;alert(1)&quot;&gt; &amp; &#39;quotes&#39;",
      ),
      "payload is escaped",
    );
    assert(
      html.includes(
        "&lt;svg onload=&quot;alert(2)&quot;&gt;&lt;b&gt;err&lt;/b&gt;",
      ),
      "lastError is escaped",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("CSRF protection guards retry POST and valid retry moves dead job back to waiting", async () => {
  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 60_000,
    });
    const verifyQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 60_000,
    });

    const deadId = await rawQueue.enqueue("work", "retry-me", {
      maxAttempts: 1,
    });
    const claimed = await rawQueue.claim("work");
    assert(claimed !== null && claimed.id === deadId, "claim job");
    await rawQueue.fail(claimed!, "boom");

    const retries = shared({ n: 0 });
    const adapter = new TestSqliteJobQueue(db, retries.clone());
    let app = new Router();
    mountJobsPage<TestSqliteJobQueue>(app, adapter, {
      auth: async (req: Request) => await tokenAuth(req),
      basePath: "/ops/jobs",
      csrfSecret: "test-secret-csrf",
    });
    const client = testClient(app);

    // Fetch page to obtain signed CSRF cookie and form token
    const getRes = await client.get("/ops/jobs", {
      headers: authHeaders("ops-secret"),
    });
    assert(getRes.status === 200, "GET /ops/jobs returns 200");
    const cookie = extractCsrfCookie(getRes);
    const html = await getRes.text();
    const csrf = extractCsrfToken(html);
    assert(
      cookie.length > 0 && csrf.length > 0,
      "received CSRF cookie and token",
    );

    // 1) POST without CSRF cookie -> 403
    const noCookie = await client.post("/ops/jobs/retry", {
      headers: formHeaders("ops-secret", ""),
      body: "id=" + String(deadId) + "&_csrf=" + encodeURIComponent(csrf),
    });
    assert(noCookie.status === 403, "missing CSRF cookie rejected with 403");

    // 2) POST without _csrf field -> 403
    const noField = await client.post("/ops/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=" + String(deadId),
    });
    assert(noField.status === 403, "missing _csrf token rejected with 403");

    // 3) POST with wrong _csrf token -> 403
    const wrongToken = await client.post("/ops/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=" + String(deadId) + "&_csrf=wrong-token-value",
    });
    assert(wrongToken.status === 403, "wrong _csrf token rejected with 403");

    // 4) POST with tampered cookie signature -> 403
    const tamperedCookie = cookie + "tampered";
    const badSig = await client.post("/ops/jobs/retry", {
      headers: formHeaders("ops-secret", tamperedCookie),
      body: "id=" + String(deadId) + "&_csrf=" + encodeURIComponent(csrf),
    });
    assert(badSig.status === 403, "tampered CSRF cookie rejected with 403");

    // Job must still be dead after all rejected attempts
    const stillDead = await verifyQueue.dead("work");
    assert(stillDead.length === 1, "rejected retries did not revive dead job");

    // 5) POST with invalid id -> 400
    const badId = await client.post("/ops/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=abc&_csrf=" + encodeURIComponent(csrf),
    });
    assert(badId.status === 400, "non-numeric job id returns 400");

    // 6) POST with non-existent dead job id -> 404
    const missingId = await client.post("/ops/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=999999&_csrf=" + encodeURIComponent(csrf),
    });
    assert(missingId.status === 404, "unknown dead job id returns 404");

    // 7) Valid POST retries dead job through queue.retry and redirects 303
    const okPost = await client.post("/ops/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=" + String(deadId) + "&_csrf=" + encodeURIComponent(csrf),
    });
    assert(okPost.status === 303, "valid retry returns 303 redirect");
    assert(
      okPost.headers.get("location") === "/ops/jobs",
      "redirects back to /ops/jobs",
    );
    assert(
      retries.update((c) => c.n) === 1,
      "retry invoked queue.retry exactly once",
    );

    // Dead list is now empty, and the job is back in waiting with attempts reset
    const deadAfter = await verifyQueue.dead("work");
    assert(deadAfter.length === 0, "dead job removed from dead letters");

    const afterRes = await client.get("/ops/jobs", {
      headers: authHeaders("ops-secret", cookie),
    });
    const afterHtml = await afterRes.text();
    assert(
      afterHtml.includes("1 waiting, 0 running, 0 dead"),
      "retried job is now listed under waiting",
    );

    const reclaimed = await verifyQueue.claim("work");
    assert(
      reclaimed !== null && reclaimed.id === deadId && reclaimed.attempts === 1,
      "retried job can be claimed again with reset attempts",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("queue option scopes the page and cannot be bypassed via query string", async () => {
  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone());
    await rawQueue.enqueue("alpha", "alpha-job");
    await rawQueue.enqueue("beta", "beta-job");

    const adapter = new TestSqliteJobQueue(db, shared({ n: 0 }));
    const scoped = jobsPage<TestSqliteJobQueue>(adapter, {
      auth: async (req: Request) => await tokenAuth(req),
      queue: "alpha",
      csrfSecret: "test-secret-scope",
    });
    const client = testClient(scoped);

    const res = await client.get("/jobs?queue=beta", {
      headers: authHeaders("ops-secret"),
    });
    assert(res.status === 200, "GET returns 200");
    const html = await res.text();
    assert(html.includes("alpha-job"), "scoped queue shows alpha jobs");
    assert(
      !html.includes("beta-job"),
      "query string cannot bypass options.queue scope",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("scoped page rejects cross-queue retry with 404 without reviving other queue's job", async () => {
  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 60_000,
    });
    const verifyQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 60_000,
    });

    const alphaId = await rawQueue.enqueue("alpha", "alpha-dead", {
      maxAttempts: 1,
    });
    const alphaJob = await rawQueue.claim("alpha");
    assert(alphaJob !== null, "claim alpha");
    await rawQueue.fail(alphaJob!, "alpha err");

    const betaId = await rawQueue.enqueue("beta", "beta-dead", {
      maxAttempts: 1,
    });
    const betaJob = await rawQueue.claim("beta");
    assert(betaJob !== null, "claim beta");
    await rawQueue.fail(betaJob!, "beta err");

    const adapter = new TestSqliteJobQueue(db, shared({ n: 0 }));
    const scoped = jobsPage<TestSqliteJobQueue>(adapter, {
      auth: async (req: Request) => await tokenAuth(req),
      queue: "alpha",
      csrfSecret: "test-secret-idor",
    });
    const client = testClient(scoped);

    const getRes = await client.get("/jobs", {
      headers: authHeaders("ops-secret"),
    });
    assert(getRes.status === 200, "GET /jobs returns 200");
    const cookie = extractCsrfCookie(getRes);
    const csrf = extractCsrfToken(await getRes.text());

    // Attempting to retry beta's dead job from the alpha-scoped page must return 404
    const crossRetry = await client.post("/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=" + String(betaId) + "&_csrf=" + encodeURIComponent(csrf),
    });
    assert(
      crossRetry.status === 404,
      "cross-queue retry returns 404 on scoped page",
    );
    const betaDead = await verifyQueue.dead("beta");
    assert(
      betaDead.length === 1 && betaDead[0]!.id === betaId,
      "beta dead job was not revived by alpha-scoped page",
    );

    // Retrying alpha's own dead job succeeds
    const ownRetry = await client.post("/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=" + String(alphaId) + "&_csrf=" + encodeURIComponent(csrf),
    });
    assert(ownRetry.status === 303, "same-queue retry succeeds with 303");
    const alphaDead = await verifyQueue.dead("alpha");
    assert(alphaDead.length === 0, "alpha dead job was revived");
  } catch (e) {
    assert(false, e.message);
  }
});

test("listJobs respects limit option and clamps bounds", async () => {
  assert(__clampListLimit(undefined) === 200, "default limit is 200");
  assert(__clampListLimit(0) === 1, "limit < 1 clamps to 1");
  assert(__clampListLimit(-50) === 1, "negative limit clamps to 1");
  assert(__clampListLimit(5000) === 1000, "limit > 1000 clamps to 1000");
  assert(__clampListLimit(42) === 42, "in-range limit preserved");

  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone());
    await rawQueue.enqueue("q", "item-1");
    await rawQueue.enqueue("q", "item-2");
    await rawQueue.enqueue("q", "item-3");
    await rawQueue.enqueue("q", "item-4");
    await rawQueue.enqueue("q", "item-5");

    const adapter = new TestSqliteJobQueue(db, shared({ n: 0 }));
    const page = jobsPage<TestSqliteJobQueue>(adapter, {
      auth: async (req: Request) => await tokenAuth(req),
      limit: 2,
      csrfSecret: "test-secret-limit",
    });
    const client = testClient(page);

    const res = await client.get("/jobs", {
      headers: authHeaders("ops-secret"),
    });
    assert(res.status === 200, "GET /jobs returns 200");
    const html = await res.text();
    assert(
      html.includes("2 waiting, 0 running, 0 dead"),
      "page lists at most options.limit jobs",
    );
    assert(
      html.includes("item-1") && html.includes("item-2"),
      "first 2 jobs are shown",
    );
    assert(
      !html.includes("item-3") && !html.includes("item-5"),
      "jobs beyond options.limit are not fetched",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("lapsed-lease dead job is listed under dead and can be retried", async () => {
  try {
    const db = await Database.open(":memory:");
    const rawQueue = await SqliteQueue.open(db.clone(), {
      backoff: 0,
      lease: 0,
    });
    const id = await rawQueue.enqueue("lapsed", "lease-expired-job", {
      maxAttempts: 1,
    });
    // Claim with lease=0 so attempts == max_attempts and run_at <= now immediately
    const claimed = await rawQueue.claim("lapsed");
    assert(claimed !== null && claimed.id === id, "claimed job");

    const adapter = new TestSqliteJobQueue(db, shared({ n: 0 }));
    const page = jobsPage<TestSqliteJobQueue>(adapter, {
      auth: async (req: Request) => await tokenAuth(req),
      csrfSecret: "test-secret-lapsed",
    });
    const client = testClient(page);

    const getRes = await client.get("/jobs", {
      headers: authHeaders("ops-secret"),
    });
    assert(getRes.status === 200, "GET returns 200");
    const cookie = extractCsrfCookie(getRes);
    const html = await getRes.text();
    const csrf = extractCsrfToken(html);
    assert(
      html.includes("0 waiting, 0 running, 1 dead"),
      "lapsed-lease job is shown as dead",
    );

    const retryRes = await client.post("/jobs/retry", {
      headers: formHeaders("ops-secret", cookie),
      body: "id=" + String(id) + "&_csrf=" + encodeURIComponent(csrf),
    });
    assert(
      retryRes.status === 303,
      "retrying a lapsed-lease dead job succeeds with 303",
    );
  } catch (e) {
    assert(false, e.message);
  }
});
