import { createHmac, timingSafeEqual } from "crypto";

// How a provider signs its webhooks: github's X-Hub-Signature-256, stripe's Stripe-Signature,
// slack's X-Slack-Signature, shopify's X-Shopify-Hmac-Sha256, and standard for Standard Webhooks
// (Svix and those built on it), whose secret is whsec_ and base64.
export type WebhookProvider = "github" | "stripe" | "slack" | "shopify" | "standard";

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
function signed(algorithm: "sha1" | "sha256", key: string | u8[], parts: Ref<(string | u8[])[]>, encoding: "hex" | "base64"): string {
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
export function verifyWebhook(options: WebhookOptions, headers: Ref<Headers>, body: Ref<u8[]>, now: i64 = Date.now()): boolean {
  const secret = options.secret;
  const tolerance = options.toleranceSec ?? 300;
  const provider = options.provider;
  if (provider === "github") return prefixed(headers.get("x-hub-signature-256"), "sha256=", signed("sha256", secret, [body.clone()], "hex"));
  if (provider === "shopify") return prefixed(headers.get("x-shopify-hmac-sha256"), "", signed("sha256", secret, [body.clone()], "base64"));
  if (provider === "stripe") return stripe(secret, headers.get("stripe-signature") ?? "", body, now, tolerance);
  if (provider === "slack") {
    const ts = headers.get("x-slack-request-timestamp") ?? "";
    if (!fresh(ts, now, tolerance)) return false;
    return prefixed(headers.get("x-slack-signature"), "v0=", signed("sha256", secret, ["v0:" + ts + ":", body.clone()], "hex"));
  }
  if (provider === "standard") return standard(secret, headers, body, now, tolerance);
  const expected = signed(options.algorithm ?? "sha256", secret, [body.clone()], options.encoding ?? "hex");
  return prefixed(headers.get(options.header ?? "x-signature"), options.prefix ?? "", expected);
}

function prefixed(given: string | null, prefix: string, expected: string): boolean {
  if (given === null || !given.startsWith(prefix)) return false;
  return same(given.slice(prefix.length as i64), expected);
}

// Stripe-Signature is t=<seconds>,v1=<hex>[,v1=<hex>...], over "<t>.<body>"; any v1 may match, as
// one is sent per active secret while a secret is rolled.
function stripe(secret: string, header: string, body: Ref<u8[]>, now: i64, tolerance: i64): boolean {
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
function standard(secret: string, headers: Ref<Headers>, body: Ref<u8[]>, now: i64, tolerance: i64): boolean {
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
  const expected = signed("sha256", key, [id + "." + ts + ".", body.clone()], "base64");
  let ok = false;
  for (const item of (headers.get("webhook-signature") ?? "").split(" ")) {
    if (item.startsWith("v1,")) ok = same(item.slice(3), expected) || ok;
  }
  return ok;
}

// A Router middleware answering 401 to a webhook whose signature doesn't verify, without running
// the route. The body is read to check it and left in place for the route to read.
export function webhook(options: WebhookOptions): (req: Request, next: (req: Request) => Promise<Response>) => Promise<Response> {
  return async (req, next) => {
    let r = req;
    const body = await r.bytes();
    r.__setBody(body.clone());
    if (verifyWebhook(options.clone(), r.headers, body)) return await next(r);
    return new Response("Invalid signature", { status: 401 });
  };
}
