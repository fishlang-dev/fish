import { createHmac, randomUUID, timingSafeEqual } from "crypto";
import type { Job } from "std:jobs";
import { Database, SqliteError, SqliteQueue } from "std:sqlite";
import { Pool, PostgresError, PostgresQueue } from "std:postgres";

// How a provider signs its webhooks: github's X-Hub-Signature-256, stripe's Stripe-Signature,
// slack's X-Slack-Signature, shopify's X-Shopify-Hmac-Sha256, and standard for Standard Webhooks
// (Svix and those built on it), whose secret is whsec_ and base64.
export type WebhookProvider =
  "github" | "stripe" | "slack" | "shopify" | "standard";

// With no provider, an HMAC of the body alone: header holds it (x-signature by default) after
// prefix, in encoding. toleranceSec is how far a signed timestamp may be from now, 300 by default.
export type WebhookOptions = {
  secret: string;
  provider?: WebhookProvider;
  header?: string;
  prefix?: string;
  algorithm?: "sha1" | "sha256";
  encoding?: "hex" | "base64";
  toleranceSec?: i64;
};

// The text of an HMAC over parts, one after another.
function signed(
  algorithm: "sha1" | "sha256",
  key: string | u8[],
  parts: Ref<(string | u8[])[]>,
  encoding: "hex" | "base64",
): string {
  let h = createHmac(algorithm, key);
  for (const p of parts) h.update(p.clone());
  return h.digest(encoding);
}

// Whether given is expected, compared in constant time; only a length that differs answers early,
// and the expected length is no secret.
function same(given: string, expected: string): boolean {
  const a = new TextEncoder().encode(given);
  const b = new TextEncoder().encode(expected);
  return a.length === b.length && timingSafeEqual(a, b);
}

// Whether a timestamp in whole seconds is within tolerance of now, in milliseconds.
function fresh(ts: string, now: i64, toleranceSec: i64): boolean {
  if (!/^[0-9]{1,12}$/.test(ts)) return false;
  const sec = parseInt(ts) ?? -1;
  const diff = now / 1000 - sec;
  return diff <= toleranceSec && -diff <= toleranceSec;
}

// Whether a webhook's headers and raw body carry a valid signature for options' secret, at now in
// milliseconds.
export function verifyWebhook(
  options: WebhookOptions,
  headers: Ref<Headers>,
  body: Ref<u8[]>,
  now: i64 = Date.now(),
): boolean {
  const secret = options.secret;
  const tolerance = options.toleranceSec ?? 300;
  const provider = options.provider;
  if (provider === "github")
    return prefixed(
      headers.get("x-hub-signature-256"),
      "sha256=",
      signed("sha256", secret, [body.clone()], "hex"),
    );
  if (provider === "shopify")
    return prefixed(
      headers.get("x-shopify-hmac-sha256"),
      "",
      signed("sha256", secret, [body.clone()], "base64"),
    );
  if (provider === "stripe")
    return stripe(
      secret,
      headers.get("stripe-signature") ?? "",
      body,
      now,
      tolerance,
    );
  if (provider === "slack") {
    const ts = headers.get("x-slack-request-timestamp") ?? "";
    if (!fresh(ts, now, tolerance)) return false;
    return prefixed(
      headers.get("x-slack-signature"),
      "v0=",
      signed("sha256", secret, ["v0:" + ts + ":", body.clone()], "hex"),
    );
  }
  if (provider === "standard")
    return standard(secret, headers, body, now, tolerance);
  const expected = signed(
    options.algorithm ?? "sha256",
    secret,
    [body.clone()],
    options.encoding ?? "hex",
  );
  return prefixed(
    headers.get(options.header ?? "x-signature"),
    options.prefix ?? "",
    expected,
  );
}

function prefixed(
  given: string | null,
  prefix: string,
  expected: string,
): boolean {
  if (given === null || !given.startsWith(prefix)) return false;
  return same(given.slice(prefix.length as i64), expected);
}

// Stripe-Signature is t=<seconds>,v1=<hex>[,v1=<hex>...], over "<t>.<body>"; any v1 may match, as
// one is sent per active secret while a secret is rolled.
function stripe(
  secret: string,
  header: string,
  body: Ref<u8[]>,
  now: i64,
  tolerance: i64,
): boolean {
  let t = "";
  let sigs: string[] = [];
  for (const item of header.split(",")) {
    const at = item.indexOf("=");
    if (at < 0) continue;
    const k = item.slice(0, at).trim();
    const v = item.slice(at + 1).trim();
    if (k === "t") t = v;
    else if (k === "v1") sigs.push(v);
  }
  if (!fresh(t, now, tolerance)) return false;
  const expected = signed("sha256", secret, [t + ".", body.clone()], "hex");
  let ok = false;
  for (const s of sigs) ok = same(s, expected) || ok;
  return ok;
}

// Standard Webhooks: webhook-signature is space-separated v1,<base64> over "<id>.<timestamp>.<body>",
// keyed by the secret's bytes after whsec_.
function standard(
  secret: string,
  headers: Ref<Headers>,
  body: Ref<u8[]>,
  now: i64,
  tolerance: i64,
): boolean {
  const id = headers.get("webhook-id") ?? "";
  const ts = headers.get("webhook-timestamp") ?? "";
  if (id === "" || !fresh(ts, now, tolerance)) return false;
  const encoded = secret.startsWith("whsec_") ? secret.slice(6) : secret;
  let key: u8[] = [];
  try {
    key = u8.fromBase64(encoded);
  } catch (e) {
    return false;
  }
  const expected = signed(
    "sha256",
    key,
    [id + "." + ts + ".", body.clone()],
    "base64",
  );
  let ok = false;
  for (const item of (headers.get("webhook-signature") ?? "").split(" ")) {
    if (item.startsWith("v1,")) ok = same(item.slice(3), expected) || ok;
  }
  return ok;
}

// A Router middleware answering 401 to a webhook whose signature doesn't verify, without running
// the route. The body is read to check it and left in place for the route to read.
export function webhook(
  options: WebhookOptions,
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  return async (req, next) => {
    const copy = req.clone();
    const body = await copy.bytes();
    if (verifyWebhook(options.clone(), req.headers, body)) return await next(req);
    return new Response("Invalid signature", { status: 401 });
  };
}

// An endpoint webhooks go to, and its Standard Webhooks secret: whsec_ and base64, as
// verifyWebhook's "standard" provider reads it.
export type WebhookEndpoint = { url: string; secret: string };

// One delivery attempt: when it started in milliseconds since the epoch, the response's status, 0
// when there was none, and the error that stopped it, "" for none.
export type WebhookAttempt = {
  at: i64;
  status: i64;
  error: string;
  durationMs: f64;
};

// A message and what became of it: pending while attempts remain, delivered on a 2xx, failed once
// every attempt failed, skipped when its endpoint was disabled.
export type WebhookMessage = {
  id: string;
  endpoint: string;
  eventType: string;
  state: string;
  attempts: WebhookAttempt[];
};

// An endpoint's state: whether it is disabled, and how many messages in a row failed.
export type WebhookEndpointState = {
  url: string;
  disabled: boolean;
  failures: i64;
};

// One persisted webhook endpoint, including its secret for signing and consecutive failure count.
export type StoredWebhookEndpoint = {
  name: string;
  url: string;
  secret: string;
  disabled: boolean;
  failures: i64;
};

// One persisted webhook message, including its payload for delivery and attempt history.
export type StoredWebhookMessage = {
  id: string;
  endpoint: string;
  eventType: string;
  payload: string;
  state: string;
  attempts: WebhookAttempt[];
};

// Options for opening a SQLite or Postgres webhook store. queue names the std:jobs queue used for
// webhook deliveries ("fish:webhook" by default); leaseMs bounds how long a worker holds a claimed
// delivery before another worker may pick it up (60000 by default).
export type WebhookStoreOptions = {
  queue?: string;
  leaseMs?: i64;
};

// Durable storage for WebhookSender: endpoints, messages, delivery attempts, and the std:jobs
// queue that schedules retries and shares deliveries across copies of a service.
export interface WebhookStore {
  putEndpoint(name: string, url: string, secret: string): Promise<null | Error>;
  getEndpoint(name: string): Promise<StoredWebhookEndpoint | null | Error>;
  enableEndpoint(name: string): Promise<null | Error>;
  recordEndpointSuccess(name: string): Promise<null | Error>;
  recordEndpointFailure(name: string, disableAfter: i64): Promise<null | Error>;
  createMessage(
    id: string,
    endpoint: string,
    eventType: string,
    payload: string,
    state: string,
    maxAttempts: i64,
  ): Promise<null | Error>;
  getMessage(id: string): Promise<StoredWebhookMessage | null | Error>;
  recordAttempt(
    messageId: string,
    attempt: WebhookAttempt,
  ): Promise<null | Error>;
  setMessageState(id: string, state: string): Promise<null | Error>;
  claimJob(): Promise<Job | null | Error>;
  completeJob(job: Job): Promise<boolean | Error>;
  rescheduleJob(job: Job, delayMs: i64, error: string): Promise<boolean | Error>;
  failJob(job: Job, error: string): Promise<boolean | Error>;
  pendingCount(): Promise<i64 | Error>;
}

// retryDelaysMs is how long to wait before each retry, Standard Webhooks' schedule by default (5s,
// 5m, 30m, 2h, 5h, 10h, 10h); disableAfter is how many messages in a row may fail every attempt
// before their endpoint is disabled, 5 by default; timeoutMs bounds each attempt, 15000 by default.
// When store is given, endpoints, messages, attempts, and delivery jobs are persisted in SQLite or
// Postgres through std:jobs' tables so deliveries survive restarts and are shared across instances.
export type WebhookSenderOptions = {
  retryDelaysMs?: i64[];
  disableAfter?: i64;
  timeoutMs?: i64;
  store?: Dyn<WebhookStore>;
  pollIntervalMs?: i64;
  autoStart?: boolean;
};

const DEFAULT_WEBHOOK_QUEUE = "fish:webhook";
const DEFAULT_WEBHOOK_LEASE_MS: i64 = 60_000;

const SQLITE_WEBHOOK_SCHEMA =
  "PRAGMA busy_timeout = 5000;\n" +
  "CREATE TABLE IF NOT EXISTS fish_webhook_endpoints (" +
  "name TEXT PRIMARY KEY, " +
  "url TEXT NOT NULL, " +
  "secret TEXT NOT NULL, " +
  "disabled INTEGER NOT NULL DEFAULT 0, " +
  "failures INTEGER NOT NULL DEFAULT 0);\n" +
  "CREATE TABLE IF NOT EXISTS fish_webhook_messages (" +
  "id TEXT PRIMARY KEY, " +
  "endpoint TEXT NOT NULL, " +
  "event_type TEXT NOT NULL, " +
  "payload TEXT NOT NULL, " +
  "state TEXT NOT NULL, " +
  "created_at INTEGER NOT NULL);\n" +
  "CREATE INDEX IF NOT EXISTS fish_webhook_messages_state_idx " +
  "ON fish_webhook_messages (state, created_at);\n" +
  "CREATE TABLE IF NOT EXISTS fish_webhook_attempts (" +
  "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
  "message_id TEXT NOT NULL, " +
  "at INTEGER NOT NULL, " +
  "status INTEGER NOT NULL, " +
  "error TEXT NOT NULL, " +
  "duration_ms REAL NOT NULL);\n" +
  "CREATE INDEX IF NOT EXISTS fish_webhook_attempts_message_idx " +
  "ON fish_webhook_attempts (message_id, id)";

const PG_WEBHOOK_SCHEMA =
  "CREATE TABLE IF NOT EXISTS fish_webhook_endpoints (" +
  "name TEXT PRIMARY KEY, " +
  "url TEXT NOT NULL, " +
  "secret TEXT NOT NULL, " +
  "disabled BOOLEAN NOT NULL DEFAULT FALSE, " +
  "failures BIGINT NOT NULL DEFAULT 0);\n" +
  "CREATE TABLE IF NOT EXISTS fish_webhook_messages (" +
  "id TEXT PRIMARY KEY, " +
  "endpoint TEXT NOT NULL, " +
  "event_type TEXT NOT NULL, " +
  "payload TEXT NOT NULL, " +
  "state TEXT NOT NULL, " +
  "created_at BIGINT NOT NULL);\n" +
  "CREATE INDEX IF NOT EXISTS fish_webhook_messages_state_idx " +
  "ON fish_webhook_messages (state, created_at);\n" +
  "CREATE TABLE IF NOT EXISTS fish_webhook_attempts (" +
  "id BIGSERIAL PRIMARY KEY, " +
  "message_id TEXT NOT NULL, " +
  "at BIGINT NOT NULL, " +
  "status BIGINT NOT NULL, " +
  "error TEXT NOT NULL, " +
  "duration_ms DOUBLE PRECISION NOT NULL);\n" +
  "CREATE INDEX IF NOT EXISTS fish_webhook_attempts_message_idx " +
  "ON fish_webhook_attempts (message_id, id)";

function validateStoreOptions(
  options: Ref<WebhookStoreOptions>,
): { queueName: string; leaseMs: i64 } throws TypeError {
  const queueName = options.queue ?? DEFAULT_WEBHOOK_QUEUE;
  if (queueName.length === 0)
    throw new TypeError("webhook store queue name must not be empty");
  const leaseMs = options.leaseMs ?? DEFAULT_WEBHOOK_LEASE_MS;
  if (leaseMs < 0)
    throw new TypeError("webhook store leaseMs can't be negative");
  return { queueName, leaseMs };
}

function validateEndpointName(name: Ref<string>): void throws TypeError {
  if (name.length === 0)
    throw new TypeError("webhook endpoint name must not be empty");
}

function validateEndpointUrl(url: Ref<string>): void throws TypeError {
  const lower = url.toLowerCase();
  const isHttps = lower.startsWith("https://");
  const isHttp = lower.startsWith("http://");
  if (!isHttp && !isHttps)
    throw new TypeError(
      "webhook endpoint url must start with http:// or https://",
    );
  const rest = url.slice(isHttps ? 8 : 7);
  if (
    rest.length === 0 ||
    rest.startsWith("/") ||
    rest.startsWith("?") ||
    rest.startsWith("#")
  )
    throw new TypeError("webhook endpoint url must include a host");
  for (let i: i64 = 0; i < (url.length as i64); i++) {
    const code = url.charCodeAt(i as usize);
    if (code <= 32 || code === 127)
      throw new TypeError(
        "webhook endpoint url must not contain control characters or spaces",
      );
  }
}

function decodeSecret(secret: Ref<string>): u8[] throws TypeError {
  const encoded = secret.startsWith("whsec_") ? secret.slice(6) : secret.clone();
  return u8.fromBase64(encoded);
}

type SqliteEndpointRow = {
  name: string;
  url: string;
  secret: string;
  disabled: i64;
  failures: i64;
};

type PgEndpointRow = {
  name: string;
  url: string;
  secret: string;
  disabled: boolean;
  failures: i64;
};

type RawMessageRow = {
  id: string;
  endpoint: string;
  eventType: string;
  payload: string;
  state: string;
};

type CountRow = { n: i64 };

type SqliteStoreState = {
  db: Database;
  leaseMs: i64;
  queueName: string;
};

// A WebhookStore backed by SQLite and std:jobs' SqliteQueue (fish_jobs).
// Holds its database inside shared state so instances have no disposer of their own and can be
// passed as Dyn<WebhookStore> to WebhookSender.
export class SqliteWebhookStore {
  #state: shared<SqliteStoreState>;

  private constructor(db: Database, leaseMs: i64, queueName: string) {
    this.#state = shared<SqliteStoreState>({ db, leaseMs, queueName });
  }

  static async open(
    db: Database,
    options: WebhookStoreOptions = {},
  ): Promise<SqliteWebhookStore> throws SqliteError | TypeError {
    const cfg = validateStoreOptions(options);
    await SqliteQueue.open(db.clone(), { lease: cfg.leaseMs });
    await db.exec(SQLITE_WEBHOOK_SCHEMA);
    return new SqliteWebhookStore(db, cfg.leaseMs, cfg.queueName);
  }

  clone(this: Ref<this>): SqliteWebhookStore {
    const db = this.#state.update((s) => s.db.clone());
    const leaseMs = this.#state.update((s) => s.leaseMs);
    const queueName = this.#state.update((s) => s.queueName.clone());
    return new SqliteWebhookStore(db, leaseMs, queueName);
  }

  async queue(this: Ref<this>): Promise<SqliteQueue> throws SqliteError | TypeError {
    const db = this.#db();
    const leaseMs = this.#state.update((s) => s.leaseMs);
    return await SqliteQueue.open(db, { lease: leaseMs });
  }

  #db(): Database {
    return this.#state.update((s) => s.db.clone());
  }

  async #queue(): Promise<SqliteQueue> throws SqliteError | TypeError {
    const db = this.#db();
    const leaseMs = this.#state.update((s) => s.leaseMs);
    return await SqliteQueue.open(db, { lease: leaseMs });
  }

  #queueName(): string {
    return this.#state.update((s) => s.queueName.clone());
  }

  async putEndpoint(
    name: string,
    url: string,
    secret: string,
  ): Promise<null | Error> {
    try {
      validateEndpointName(name);
      validateEndpointUrl(url);
      decodeSecret(secret);
      const db = this.#db();
      await db.run(
        "INSERT INTO fish_webhook_endpoints (name, url, secret, disabled, failures) VALUES (?, ?, ?, 0, 0) ON CONFLICT(name) DO UPDATE SET url = excluded.url, secret = excluded.secret",
        [name, url, secret],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async getEndpoint(
    name: string,
  ): Promise<StoredWebhookEndpoint | null | Error> {
    try {
      const db = this.#db();
      const row = await db.queryOne<SqliteEndpointRow>(
        "SELECT name, url, secret, disabled, failures FROM fish_webhook_endpoints WHERE name = ?",
        [name],
      );
      if (row === null) return null;
      return {
        name: row.name.clone(),
        url: row.url.clone(),
        secret: row.secret.clone(),
        disabled: row.disabled !== 0,
        failures: row.failures,
      };
    } catch (e) {
      return new Error(e.message);
    }
  }

  async enableEndpoint(name: string): Promise<null | Error> {
    try {
      const db = this.#db();
      await db.run(
        "UPDATE fish_webhook_endpoints SET disabled = 0, failures = 0 WHERE name = ?",
        [name],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async recordEndpointSuccess(name: string): Promise<null | Error> {
    try {
      const db = this.#db();
      await db.run(
        "UPDATE fish_webhook_endpoints SET failures = 0 WHERE name = ?",
        [name],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async recordEndpointFailure(
    name: string,
    disableAfter: i64,
  ): Promise<null | Error> {
    try {
      const db = this.#db();
      await db.run(
        "UPDATE fish_webhook_endpoints SET failures = failures + 1, disabled = CASE WHEN failures + 1 >= ? THEN 1 ELSE disabled END WHERE name = ?",
        [disableAfter, name],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async createMessage(
    id: string,
    endpoint: string,
    eventType: string,
    payload: string,
    state: string,
    maxAttempts: i64,
  ): Promise<null | Error> {
    try {
      const db = this.#db();
      await db.run(
        "INSERT INTO fish_webhook_messages (id, endpoint, event_type, payload, state, created_at) VALUES (?, ?, ?, ?, ?, ?)",
        [id.clone(), endpoint, eventType, payload, state.clone(), Date.now()],
      );
      if (state === "pending") {
        const q = await this.#queue();
        const attempts = maxAttempts < 1 ? 1 : maxAttempts;
        await q.enqueue(this.#queueName(), id, { maxAttempts: attempts });
      }
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async getMessage(id: string): Promise<StoredWebhookMessage | null | Error> {
    try {
      const db = this.#db();
      const row = await db.queryOne<RawMessageRow>(
        "SELECT id, endpoint, event_type AS eventType, payload, state FROM fish_webhook_messages WHERE id = ?",
        [id.clone()],
      );
      if (row === null) return null;
      const attempts = await db.query<WebhookAttempt>(
        "SELECT at, status, error, duration_ms AS durationMs FROM fish_webhook_attempts WHERE message_id = ? ORDER BY id",
        [id],
      );
      return {
        id: row.id.clone(),
        endpoint: row.endpoint.clone(),
        eventType: row.eventType.clone(),
        payload: row.payload.clone(),
        state: row.state.clone(),
        attempts,
      };
    } catch (e) {
      return new Error(e.message);
    }
  }

  async recordAttempt(
    messageId: string,
    attempt: WebhookAttempt,
  ): Promise<null | Error> {
    try {
      const db = this.#db();
      await db.run(
        "INSERT INTO fish_webhook_attempts (message_id, at, status, error, duration_ms) VALUES (?, ?, ?, ?, ?)",
        [messageId, attempt.at, attempt.status, attempt.error, attempt.durationMs],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async setMessageState(id: string, state: string): Promise<null | Error> {
    try {
      const db = this.#db();
      await db.run("UPDATE fish_webhook_messages SET state = ? WHERE id = ?", [
        state,
        id,
      ]);
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async claimJob(): Promise<Job | null | Error> {
    try {
      const q = await this.#queue();
      return await q.claim(this.#queueName());
    } catch (e) {
      return new Error(e.message);
    }
  }

  async completeJob(job: Job): Promise<boolean | Error> {
    try {
      const q = await this.#queue();
      return await q.complete(job);
    } catch (e) {
      return new Error(e.message);
    }
  }

  async rescheduleJob(
    job: Job,
    delayMs: i64,
    error: string,
  ): Promise<boolean | Error> {
    try {
      const safeDelay = delayMs < 0 ? 0 : delayMs;
      const due = Date.now() + safeDelay;
      const db = this.#db();
      const out = await db.run(
        "UPDATE fish_jobs SET run_at = ?, claim = NULL, last_error = ? WHERE id = ? AND attempts = ? AND state = 'ready'",
        [due, error, job.id, job.attempts],
      );
      return out.changes > 0;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async failJob(job: Job, error: string): Promise<boolean | Error> {
    try {
      const q = await this.#queue();
      return await q.fail(job, error);
    } catch (e) {
      return new Error(e.message);
    }
  }

  async pendingCount(): Promise<i64 | Error> {
    try {
      const db = this.#db();
      const row = await db.queryOne<CountRow>(
        "SELECT count(*) AS n FROM fish_jobs WHERE queue = ? AND state = 'ready'",
        [this.#queueName()],
      );
      return row !== null ? row.n : 0;
    } catch (e) {
      return new Error(e.message);
    }
  }
}

type PostgresStoreState = {
  pool: Pool;
  queue: PostgresQueue;
  queueName: string;
};

// A WebhookStore backed by Postgres and std:jobs' PostgresQueue (fish_jobs).
// Workers on any number of pools and machines may claim deliveries at once via SKIP LOCKED.
export class PostgresWebhookStore {
  #state: shared<PostgresStoreState>;

  private constructor(pool: Pool, queue: PostgresQueue, queueName: string) {
    this.#state = shared<PostgresStoreState>({ pool, queue, queueName });
  }

  static async open(
    pool: Pool,
    options: WebhookStoreOptions = {},
  ): Promise<PostgresWebhookStore> throws
    PostgresError | IoError | AbortError | TypeError {
    const cfg = validateStoreOptions(options);
    const queue = await PostgresQueue.open(pool.clone(), {
      lease: cfg.leaseMs,
    });
    await pool.exec(PG_WEBHOOK_SCHEMA);
    return new PostgresWebhookStore(pool, queue, cfg.queueName);
  }

  clone(this: Ref<this>): PostgresWebhookStore {
    const pool = this.#state.update((s) => s.pool.clone());
    const queue = this.#state.update((s) => s.queue.clone());
    const queueName = this.#state.update((s) => s.queueName.clone());
    return new PostgresWebhookStore(pool, queue, queueName);
  }

  queue(this: Ref<this>): PostgresQueue {
    return this.#state.update((s) => s.queue.clone());
  }

  #pool(): Pool {
    return this.#state.update((s) => s.pool.clone());
  }

  #queue(): PostgresQueue {
    return this.#state.update((s) => s.queue.clone());
  }

  #queueName(): string {
    return this.#state.update((s) => s.queueName.clone());
  }

  async putEndpoint(
    name: string,
    url: string,
    secret: string,
  ): Promise<null | Error> {
    try {
      validateEndpointName(name);
      validateEndpointUrl(url);
      decodeSecret(secret);
      const pool = this.#pool();
      await pool.execute(
        "INSERT INTO fish_webhook_endpoints (name, url, secret, disabled, failures) VALUES ($1, $2, $3, FALSE, 0) ON CONFLICT(name) DO UPDATE SET url = EXCLUDED.url, secret = EXCLUDED.secret",
        [name, url, secret],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async getEndpoint(
    name: string,
  ): Promise<StoredWebhookEndpoint | null | Error> {
    try {
      const pool = this.#pool();
      const row = await pool.queryOne<PgEndpointRow>(
        "SELECT name, url, secret, disabled, failures FROM fish_webhook_endpoints WHERE name = $1",
        [name],
      );
      if (row === null) return null;
      return {
        name: row.name.clone(),
        url: row.url.clone(),
        secret: row.secret.clone(),
        disabled: row.disabled,
        failures: row.failures,
      };
    } catch (e) {
      return new Error(e.message);
    }
  }

  async enableEndpoint(name: string): Promise<null | Error> {
    try {
      const pool = this.#pool();
      await pool.execute(
        "UPDATE fish_webhook_endpoints SET disabled = FALSE, failures = 0 WHERE name = $1",
        [name],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async recordEndpointSuccess(name: string): Promise<null | Error> {
    try {
      const pool = this.#pool();
      await pool.execute(
        "UPDATE fish_webhook_endpoints SET failures = 0 WHERE name = $1",
        [name],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async recordEndpointFailure(
    name: string,
    disableAfter: i64,
  ): Promise<null | Error> {
    try {
      const pool = this.#pool();
      await pool.execute(
        "UPDATE fish_webhook_endpoints SET failures = failures + 1, disabled = CASE WHEN failures + 1 >= $1 THEN TRUE ELSE disabled END WHERE name = $2",
        [disableAfter, name],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async createMessage(
    id: string,
    endpoint: string,
    eventType: string,
    payload: string,
    state: string,
    maxAttempts: i64,
  ): Promise<null | Error> {
    try {
      const pool = this.#pool();
      await pool.execute(
        "INSERT INTO fish_webhook_messages (id, endpoint, event_type, payload, state, created_at) VALUES ($1, $2, $3, $4, $5, $6)",
        [id.clone(), endpoint, eventType, payload, state.clone(), Date.now()],
      );
      if (state === "pending") {
        const q = this.#queue();
        const attempts = maxAttempts < 1 ? 1 : maxAttempts;
        await q.enqueue(this.#queueName(), id, { maxAttempts: attempts });
      }
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async getMessage(id: string): Promise<StoredWebhookMessage | null | Error> {
    try {
      const pool = this.#pool();
      const row = await pool.queryOne<RawMessageRow>(
        'SELECT id, endpoint, event_type AS "eventType", payload, state FROM fish_webhook_messages WHERE id = $1',
        [id.clone()],
      );
      if (row === null) return null;
      const attempts = await pool.query<WebhookAttempt>(
        'SELECT at, status, error, duration_ms AS "durationMs" FROM fish_webhook_attempts WHERE message_id = $1 ORDER BY id',
        [id],
      );
      return {
        id: row.id.clone(),
        endpoint: row.endpoint.clone(),
        eventType: row.eventType.clone(),
        payload: row.payload.clone(),
        state: row.state.clone(),
        attempts,
      };
    } catch (e) {
      return new Error(e.message);
    }
  }

  async recordAttempt(
    messageId: string,
    attempt: WebhookAttempt,
  ): Promise<null | Error> {
    try {
      const pool = this.#pool();
      await pool.execute(
        "INSERT INTO fish_webhook_attempts (message_id, at, status, error, duration_ms) VALUES ($1, $2, $3, $4, $5)",
        [messageId, attempt.at, attempt.status, attempt.error, attempt.durationMs],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async setMessageState(id: string, state: string): Promise<null | Error> {
    try {
      const pool = this.#pool();
      await pool.execute(
        "UPDATE fish_webhook_messages SET state = $1 WHERE id = $2",
        [state, id],
      );
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async claimJob(): Promise<Job | null | Error> {
    try {
      const q = this.#queue();
      return await q.claim(this.#queueName());
    } catch (e) {
      return new Error(e.message);
    }
  }

  async completeJob(job: Job): Promise<boolean | Error> {
    try {
      const q = this.#queue();
      return await q.complete(job);
    } catch (e) {
      return new Error(e.message);
    }
  }

  async rescheduleJob(
    job: Job,
    delayMs: i64,
    error: string,
  ): Promise<boolean | Error> {
    try {
      const safeDelay = delayMs < 0 ? 0 : delayMs;
      const pool = this.#pool();
      const updated = await pool.execute(
        "UPDATE fish_jobs SET run_at = now() + make_interval(secs => $3::bigint / 1000.0), claim = NULL, last_error = $4 WHERE id = $1 AND attempts = $2 AND state = 'ready'",
        [job.id, job.attempts, safeDelay, error],
      );
      return updated > 0;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async failJob(job: Job, error: string): Promise<boolean | Error> {
    try {
      const q = this.#queue();
      return await q.fail(job, error);
    } catch (e) {
      return new Error(e.message);
    }
  }

  async pendingCount(): Promise<i64 | Error> {
    try {
      const pool = this.#pool();
      const row = await pool.queryOne<CountRow>(
        "SELECT count(*)::bigint AS n FROM fish_jobs WHERE queue = $1 AND state = 'ready'",
        [this.#queueName()],
      );
      return row !== null ? row.n : 0;
    } catch (e) {
      return new Error(e.message);
    }
  }
}

type Endpoint = {
  url: string;
  secret: string;
  key: u8[];
  disabled: boolean;
  failures: i64;
  synced: boolean;
};

type Sending = {
  endpoints: Lock<Map<string, Endpoint>>;
  pendingEnables: Lock<string[]>;
  messages: Lock<Map<string, WebhookMessage>>;
  pending: Atomic<i64>;
  delays: i64[];
  disableAfter: i64;
  timeoutMs: i64;
  store: Dyn<WebhookStore> | null;
  pollIntervalMs: i64;
  autoStart: boolean;
  stopped: Atomic<i64>;
  workerRunning: Atomic<i64>;
  inFlight: Atomic<i64>;
};

// Outbound webhooks: each message is signed as Standard Webhooks signs them and delivered with
// retries on a non-2xx or failure, with every attempt recorded and one stable webhook-id across
// retries. In-memory delivery is the default; passing a SqliteWebhookStore or PostgresWebhookStore
// persists endpoints, messages, attempts, and retry jobs in std:jobs' tables so deliveries survive
// restarts and are shared between copies of a service. Clones share the sender's state.
export class WebhookSender {
  #state: shared<Sending>;

  constructor(options: WebhookSenderOptions = {}) {
    const rawPoll = options.pollIntervalMs ?? 50;
    const pollIntervalMs: i64 = rawPoll < 5 ? 5 : rawPoll;
    const store: Dyn<WebhookStore> | null =
      options.store !== undefined ? options.store : null;
    this.#state = shared<Sending>({
      endpoints: new Lock(new Map<string, Endpoint>()),
      pendingEnables: new Lock<string[]>([]),
      messages: new Lock(new Map<string, WebhookMessage>()),
      pending: new Atomic(0),
      delays: options.retryDelaysMs ?? [
        5000, 300000, 1800000, 7200000, 18000000, 36000000, 36000000,
      ],
      disableAfter: options.disableAfter ?? 5,
      timeoutMs: options.timeoutMs ?? 15000,
      store,
      pollIntervalMs,
      autoStart: options.autoStart ?? true,
      stopped: new Atomic(0),
      workerRunning: new Atomic(0),
      inFlight: new Atomic(0),
    });
  }

  clone(): WebhookSender {
    let s = new WebhookSender({ autoStart: false });
    s.#state = this.#state.clone();
    return s;
  }

  // Starts the background delivery worker loop when backed by a store. No-op in memory mode or
  // if already running.
  async start(): Promise<void> {
    if (this.#state.store === null) return;
    await flushPendingEnables(this.#state.clone());
    if (this.#state.workerRunning.compareExchange(0, 1) !== 0) return;
    this.#state.stopped.store(0);
    spawn(workerLoop(this.#state.clone()));
  }

  // Signals the background delivery worker loop to stop.
  stop(): void {
    this.#state.stopped.store(1);
  }

  // Stops the background delivery worker loop and waits for any in-flight delivery to finish.
  async close(): Promise<void> {
    this.#state.stopped.store(1);
    while (
      this.#state.workerRunning.load() > 0 ||
      this.#state.inFlight.load() > 0
    ) {
      await sleep(5);
    }
  }

  // Adds the endpoint under name, or replaces it. Throws TypeError for an empty name, an invalid
  // URL, or a secret that isn't valid base64. In durable mode, the endpoint is flushed to the
  // store on the next send or via registerEndpoint.
  addEndpoint(name: string, endpoint: WebhookEndpoint): void throws TypeError {
    validateEndpointName(name);
    validateEndpointUrl(endpoint.url);
    const key = decodeSecret(endpoint.secret);
    const synced = this.#state.store === null;
    this.#state.endpoints.update((m) => {
      m.set(name, {
        url: endpoint.url,
        secret: endpoint.secret,
        key,
        disabled: false,
        failures: 0,
        synced,
      });
    });
  }

  // Adds or updates the endpoint and persists it immediately when backed by a store.
  async registerEndpoint(
    name: string,
    endpoint: WebhookEndpoint,
  ): Promise<void> throws TypeError {
    validateEndpointName(name);
    validateEndpointUrl(endpoint.url);
    const key = decodeSecret(endpoint.secret);
    if (this.#state.store !== null) {
      const saved = await this.#state.store!.putEndpoint(
        name.clone(),
        endpoint.url.clone(),
        endpoint.secret.clone(),
      );
      if (saved instanceof Error) throw new TypeError(saved.message);
    }
    this.#state.endpoints.update((m) => {
      m.set(name, {
        url: endpoint.url,
        secret: endpoint.secret,
        key,
        disabled: false,
        failures: 0,
        synced: true,
      });
    });
  }

  endpoint(name: string): WebhookEndpointState | null {
    return this.#state.endpoints.update((m): WebhookEndpointState | null => {
      const e = m.get(name);
      return e === undefined
        ? null
        : { url: e.url.clone(), disabled: e.disabled, failures: e.failures };
    });
  }

  // Reads the endpoint's state, from the durable store when configured or from memory otherwise.
  async getEndpoint(name: string): Promise<WebhookEndpointState | null> {
    if (this.#state.store !== null) {
      const found = await this.#state.store!.getEndpoint(name);
      if (found instanceof Error || found === null) return null;
      return {
        url: found.url.clone(),
        disabled: found.disabled,
        failures: found.failures,
      };
    }
    return this.endpoint(name);
  }

  // Enables a disabled endpoint again, its count of failures cleared. In durable mode, prefer
  // enableEndpoint() to await persistence; sync enable() queues the change for the next async op.
  enable(name: string): void {
    this.#state.endpoints.update((m) => {
      const e = m.get(name);
      if (e !== undefined)
        m.set(name.clone(), {
          url: e.url.clone(),
          secret: e.secret.clone(),
          key: e.key.clone(),
          disabled: false,
          failures: 0,
          synced: e.synced,
        });
    });
    if (this.#state.store !== null) {
      this.#state.pendingEnables.update((arr) => {
        arr.push(name.clone());
      });
    }
  }

  // Enables a disabled endpoint again and awaits persistence when backed by a store.
  async enableEndpoint(name: string): Promise<void> {
    this.#state.endpoints.update((m) => {
      const e = m.get(name);
      if (e !== undefined)
        m.set(name.clone(), {
          url: e.url.clone(),
          secret: e.secret.clone(),
          key: e.key.clone(),
          disabled: false,
          failures: 0,
          synced: e.synced,
        });
    });
    if (this.#state.store !== null) {
      await this.#state.store!.enableEndpoint(name);
    }
  }

  // Queues payload, a JSON text, for the endpoint named, giving the message's id. A message for a
  // disabled endpoint is recorded as skipped and not sent; an endpoint never added throws.
  async send(
    name: string,
    eventType: string,
    payload: string,
  ): Promise<string> throws TypeError {
    if (this.#state.store !== null) {
      await flushPendingEnables(this.#state.clone());
      const pendingSync = this.#state.endpoints.update(
        (m): { url: string; secret: string } | null => {
          const e = m.get(name);
          if (e === undefined || e.synced) return null;
          return { url: e.url.clone(), secret: e.secret.clone() };
        },
      );
      if (pendingSync !== null) {
        const saved = await this.#state.store!.putEndpoint(
          name.clone(),
          pendingSync.url,
          pendingSync.secret,
        );
        if (saved instanceof Error) throw new TypeError(saved.message);
        this.#state.endpoints.update((m) => {
          const e = m.get(name);
          if (e !== undefined) {
            let next = e.clone();
            next.synced = true;
            m.set(name.clone(), next);
          }
        });
      }
      const found = await this.#state.store!.getEndpoint(name.clone());
      if (found instanceof Error) throw new TypeError(found.message);
      if (found === null)
        throw new TypeError(
          "no webhook endpoint named " + JSON.stringify(name),
        );
      const id = "msg_" + randomUUID().replaceAll("-", "");
      const state = found.disabled ? "skipped" : "pending";
      const maxAttempts: i64 = (this.#state.delays.length as i64) + 1;
      const created = await this.#state.store!.createMessage(
        id.clone(),
        name,
        eventType,
        payload,
        state,
        maxAttempts,
      );
      if (created instanceof Error) throw new TypeError(created.message);
      if (this.#state.autoStart && this.#state.stopped.load() === 0) {
        await this.start();
      }
      return id;
    }

    const found = this.endpoint(name);
    if (found === null)
      throw new TypeError("no webhook endpoint named " + JSON.stringify(name));
    const id = "msg_" + randomUUID().replaceAll("-", "");
    const state = found.disabled ? "skipped" : "pending";
    this.#state.messages.update((m) => {
      m.set(id.clone(), {
        id: id.clone(),
        endpoint: name.clone(),
        eventType: eventType.clone(),
        state: state.clone(),
        attempts: [],
      });
    });
    if (state === "pending") {
      this.#state.pending.add(1);
      spawn(deliver(this.#state.clone(), id.clone(), name, payload));
    }
    return id;
  }

  // The message with id, as it stands in memory, or null for none.
  message(id: string): WebhookMessage | null {
    return this.#state.messages.update((m): WebhookMessage | null => {
      const found = m.get(id);
      return found === undefined ? null : found.clone();
    });
  }

  // The message with id, from the durable store when configured or from memory otherwise.
  async getMessage(id: string): Promise<WebhookMessage | null> {
    if (this.#state.store !== null) {
      const found = await this.#state.store!.getMessage(id);
      if (found instanceof Error || found === null) return null;
      return {
        id: found.id.clone(),
        endpoint: found.endpoint.clone(),
        eventType: found.eventType.clone(),
        state: found.state.clone(),
        attempts: found.attempts.clone(),
      };
    }
    return this.message(id);
  }

  // Claims and delivers at most one due durable webhook job. Returns true if a job was claimed
  // and processed, false if none was due or if running in memory mode.
  async processOnce(): Promise<boolean> {
    if (this.#state.store === null) return false;
    return await deliverJob(this.#state.clone());
  }

  // Resolves once no message is pending.
  async idle(): Promise<void> {
    if (this.#state.store === null) {
      while (this.#state.pending.load() > 0) await sleep(5);
      return;
    }
    await flushPendingEnables(this.#state.clone());
    if (this.#state.autoStart && this.#state.stopped.load() === 0) {
      await this.start();
    }
    while (true) {
      if (
        this.#state.workerRunning.load() === 0 &&
        this.#state.stopped.load() === 0
      ) {
        const worked = await deliverJob(this.#state.clone());
        if (worked) continue;
      }
      const inFlight = this.#state.inFlight.load();
      const pending = await this.#state.store!.pendingCount();
      if (inFlight === 0 && !(pending instanceof Error) && pending === 0) {
        return;
      }
      await sleep(10);
    }
  }
}

async function flushPendingEnables(state: shared<Sending>): Promise<void> {
  if (state.store === null) return;
  const names = state.pendingEnables.update((arr): string[] => {
    let out: string[] = [];
    while (arr.length > 0) out.push(arr.pop()!);
    return out;
  });
  for (const name of names) {
    await state.store!.enableEndpoint(name);
  }
}

async function workerLoop(state: shared<Sending>): Promise<void> {
  try {
    while (state.stopped.load() === 0) {
      const worked = await deliverJob(state.clone());
      if (!worked && state.stopped.load() === 0) {
        await sleep(state.pollIntervalMs);
      }
    }
  } finally {
    state.workerRunning.store(0);
  }
}

async function deliverJob(state: shared<Sending>): Promise<boolean> {
  if (state.store === null) return false;
  const claimed = await state.store!.claimJob();
  if (claimed instanceof Error || claimed === null) return false;
  const job = claimed;
  state.inFlight.add(1);
  try {
    const foundMsg = await state.store!.getMessage(job.payload.clone());
    if (foundMsg instanceof Error) {
      await state.store!.rescheduleJob(job, state.pollIntervalMs, foundMsg.message);
      return true;
    }
    if (foundMsg === null) {
      await state.store!.completeJob(job);
      return true;
    }
    const msg = foundMsg;
    const foundEp = await state.store!.getEndpoint(msg.endpoint.clone());
    if (foundEp instanceof Error) {
      await state.store!.rescheduleJob(job, state.pollIntervalMs, foundEp.message);
      return true;
    }
    if (foundEp === null || foundEp.disabled) {
      const finalState = msg.attempts.length === 0 ? "skipped" : "failed";
      await state.store!.setMessageState(msg.id.clone(), finalState);
      await state.store!.completeJob(job);
      return true;
    }
    const ep = foundEp;
    let key: u8[] = [];
    try {
      validateEndpointUrl(ep.url);
      key = decodeSecret(ep.secret);
    } catch (e) {
      await state.store!.setMessageState(msg.id.clone(), "failed");
      await state.store!.failJob(job, e.message);
      return true;
    }
    const target: Endpoint = {
      url: ep.url.clone(),
      secret: ep.secret.clone(),
      key,
      disabled: ep.disabled,
      failures: ep.failures,
      synced: true,
    };
    const attempt = await attemptOnce(
      target,
      msg.id.clone(),
      msg.payload.clone(),
      state.timeoutMs,
    );
    await state.store!.recordAttempt(msg.id.clone(), attempt.clone());
    const delivered = attempt.status >= 200 && attempt.status < 300;
    if (delivered) {
      await state.store!.recordEndpointSuccess(msg.endpoint.clone());
      await state.store!.setMessageState(msg.id.clone(), "delivered");
      await state.store!.completeJob(job);
      return true;
    }
    const errText =
      attempt.error.length > 0
        ? attempt.error.clone()
        : "HTTP " + String(attempt.status);
    if (job.attempts < job.maxAttempts) {
      const delayIdx = (job.attempts - 1) as usize;
      const delayMs: i64 =
        delayIdx < state.delays.length ? state.delays[delayIdx] : 0;
      await state.store!.rescheduleJob(job, delayMs, errText);
    } else {
      await state.store!.recordEndpointFailure(
        msg.endpoint.clone(),
        state.disableAfter,
      );
      await state.store!.setMessageState(msg.id.clone(), "failed");
      await state.store!.failJob(job, errText);
    }
    return true;
  } finally {
    state.inFlight.sub(1);
  }
}

async function deliver(
  state: shared<Sending>,
  id: string,
  name: string,
  payload: string,
): Promise<void> {
  let delivered = false;
  for (let n: i64 = 0; n <= (state.delays.length as i64) && !delivered; n++) {
    if (n > 0) await sleep(state.delays[(n - 1) as usize]);
    const target = state.endpoints.update((m): Endpoint | null => {
      const e = m.get(name);
      return e === undefined || e.disabled ? null : e.clone();
    });
    if (target === null) break;
    const attempt = await attemptOnce(target!, id, payload, state.timeoutMs);
    delivered = attempt.status >= 200 && attempt.status < 300;
    state.messages.update((m) => {
      const msg = m.get(id);
      if (msg === undefined) return;
      let next = msg.clone();
      next.attempts.push(attempt.clone());
      m.set(id.clone(), next);
    });
  }
  const disableAfter = state.disableAfter;
  state.endpoints.update((m) => {
    const e = m.get(name);
    if (e === undefined) return;
    let next = e.clone();
    next.failures = delivered ? 0 : next.failures + 1;
    if (next.failures >= disableAfter) next.disabled = true;
    m.set(name.clone(), next);
  });
  state.messages.update((m) => {
    const msg = m.get(id);
    if (msg === undefined) return;
    let next = msg.clone();
    next.state = delivered ? "delivered" : "failed";
    m.set(id.clone(), next);
  });
  state.pending.sub(1);
}

async function attemptOnce(
  target: Endpoint,
  id: string,
  payload: string,
  timeoutMs: i64,
): Promise<WebhookAttempt> {
  const at = Date.now();
  const began = performance.now();
  const timestamp = String(at / 1000);
  let headers = new Headers();
  headers.set("content-type", "application/json");
  headers.set("webhook-id", id.clone());
  headers.set("webhook-timestamp", timestamp.clone());
  const signedParts: (string | u8[])[] = [id + "." + timestamp + "." + payload];
  headers.set(
    "webhook-signature",
    "v1," + signed("sha256", target.key.clone(), signedParts, "base64"),
  );
  try {
    const res = await fetch(target.url, {
      method: "POST",
      headers,
      body: payload,
      signal: AbortSignal.timeout(timeoutMs),
    });
    await res.text();
    return {
      at,
      status: res.status,
      error: "",
      durationMs: performance.now() - began,
    };
  } catch (e) {
    return {
      at,
      status: 0,
      error: e.message.clone(),
      durationMs: performance.now() - began,
    };
  }
}
