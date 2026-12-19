import { createHmac, randomUUID, timingSafeEqual } from "crypto";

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
    let r = req;
    const body = await r.bytes();
    r.__setBody(body.clone());
    if (verifyWebhook(options.clone(), r.headers, body)) return await next(r);
    return new Response("Invalid signature", { status: 401 });
  };
}

// An endpoint webhooks go to, and its Standard Webhooks secret: whsec_ and base64, as
// verifyWebhook's "standard" provider reads it.
export type WebhookEndpoint = { url: string; secret: string };

// retryDelaysMs is how long to wait before each retry, Standard Webhooks' schedule by default (5s,
// 5m, 30m, 2h, 5h, 10h, 10h); disableAfter is how many messages in a row may fail every attempt
// before their endpoint is disabled, 5 by default; timeoutMs bounds each attempt, 15000 by default.
export type WebhookSenderOptions = {
  retryDelaysMs?: i64[];
  disableAfter?: i64;
  timeoutMs?: i64;
};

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

type Endpoint = { url: string; key: u8[]; disabled: boolean; failures: i64 };
type Sending = {
  endpoints: Lock<Map<string, Endpoint>>;
  messages: Lock<Map<string, WebhookMessage>>;
  pending: Atomic<i64>;
  delays: i64[];
  disableAfter: i64;
  timeoutMs: i64;
};

// Outbound webhooks: each message is signed as Standard Webhooks signs them and delivered by a task
// of its own, retried on a non-2xx or a failure, with every attempt recorded. Clones share it.
// ponytail: messages and attempts are kept in memory for the life of the program, and a task waits
// out each message's retries; keep them in std:jobs' tables if deliveries must survive a restart.
export class WebhookSender {
  #state: shared<Sending>;

  constructor(options: WebhookSenderOptions = {}) {
    this.#state = shared<Sending>({
      endpoints: new Lock(new Map<string, Endpoint>()),
      messages: new Lock(new Map<string, WebhookMessage>()),
      pending: new Atomic(0),
      delays: options.retryDelaysMs ?? [
        5000, 300000, 1800000, 7200000, 18000000, 36000000, 36000000,
      ],
      disableAfter: options.disableAfter ?? 5,
      timeoutMs: options.timeoutMs ?? 15000,
    });
  }

  clone(): WebhookSender {
    let s = new WebhookSender();
    s.#state = this.#state.clone();
    return s;
  }

  // Adds the endpoint under name, or replaces it, enabled. A secret that isn't base64 throws.
  addEndpoint(name: string, endpoint: WebhookEndpoint): void throws TypeError {
    const encoded = endpoint.secret.startsWith("whsec_")
      ? endpoint.secret.slice(6)
      : endpoint.secret;
    const key = u8.fromBase64(encoded);
    this.#state.endpoints.update((m) => {
      m.set(name, { url: endpoint.url, key, disabled: false, failures: 0 });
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

  // Enables a disabled endpoint again, its count of failures cleared.
  enable(name: string): void {
    this.#state.endpoints.update((m) => {
      const e = m.get(name);
      if (e !== undefined)
        m.set(name, {
          url: e.url.clone(),
          key: e.key.clone(),
          disabled: false,
          failures: 0,
        });
    });
  }

  // Queues payload, a JSON text, for the endpoint named, giving the message's id. A message for a
  // disabled endpoint is recorded as skipped and not sent; an endpoint never added throws.
  async send(
    name: string,
    eventType: string,
    payload: string,
  ): Promise<string> throws TypeError {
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

  // The message with id, as it stands, or null for none.
  message(id: string): WebhookMessage | null {
    return this.#state.messages.update((m): WebhookMessage | null => {
      const found = m.get(id);
      return found === undefined ? null : found.clone();
    });
  }

  // Resolves once no message is pending.
  async idle(): Promise<void> {
    while (this.#state.pending.load() > 0) await sleep(5);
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
