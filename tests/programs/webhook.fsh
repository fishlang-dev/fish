// case: webhook_providers
// expect: github true false
// expect: stripe true false false
// expect: slack true false false
// expect: shopify true false
// expect: standard true false false
// expect: generic true false
// Each provider's signature checks out with its secret and fails with another secret, another
// body or a timestamp past the tolerance. GitHub's is the example from its documentation.
import { createHmac } from "crypto";
import { verifyWebhook } from "std:webhook";

function h(pairs: string[]): Headers {
  let out = new Headers();
  for (let i: usize = 0; i + 1 < pairs.length; i += 2) out.set(pairs[i], pairs[i + 1]);
  return out;
}

function sig(key: string | u8[], text: string, encoding: "hex" | "base64"): string {
  return createHmac("sha256", key).update(text).digest(encoding);
}

function main() {
  const body = new TextEncoder().encode("Hello, World!");
  const now: i64 = 1700000000000;
  const gh = h(["x-hub-signature-256", "sha256=757107ea0eb2509fc211221cce984b8a37570b6d7586c22c46f4379c8b043e17"]);
  console.log("github", verifyWebhook({ secret: "It's a Secret to Everybody", provider: "github" }, gh, body), verifyWebhook({ secret: "wrong", provider: "github" }, gh, body));
  const st = h(["stripe-signature", "t=1700000000,v1=00,v1=" + sig("s", "1700000000.Hello, World!", "hex")]);
  console.log("stripe", verifyWebhook({ secret: "s", provider: "stripe" }, st, body, now), verifyWebhook({ secret: "s", provider: "stripe" }, st, body, now + 301000), verifyWebhook({ secret: "s", provider: "stripe", toleranceSec: 10 }, st, body, now - 11000));
  const sl = h(["x-slack-request-timestamp", "1700000000", "x-slack-signature", "v0=" + sig("s", "v0:1700000000:Hello, World!", "hex")]);
  console.log("slack", verifyWebhook({ secret: "s", provider: "slack" }, sl, body, now), verifyWebhook({ secret: "t", provider: "slack" }, sl, body, now), verifyWebhook({ secret: "s", provider: "slack" }, sl, body, now + 600000));
  const sh = h(["x-shopify-hmac-sha256", sig("s", "Hello, World!", "base64")]);
  console.log("shopify", verifyWebhook({ secret: "s", provider: "shopify" }, sh, body), verifyWebhook({ secret: "s", provider: "shopify" }, sh, new TextEncoder().encode("x")));
  const key = new TextEncoder().encode("0123456789abcdef");
  const secret = "whsec_" + key.toBase64();
  const sw = h(["webhook-id", "msg_1", "webhook-timestamp", "1700000000", "webhook-signature", "v1,bad v1," + sig(key, "msg_1.1700000000.Hello, World!", "base64")]);
  console.log("standard", verifyWebhook({ secret, provider: "standard" }, sw, body, now), verifyWebhook({ secret: "whsec_!!", provider: "standard" }, sw, body, now), verifyWebhook({ secret, provider: "standard" }, h(["webhook-id", "msg_2", "webhook-timestamp", "1700000000", "webhook-signature", sw.get("webhook-signature") ?? ""]), body, now));
  const gen = h(["x-sig", "sha1=" + createHmac("sha1", "k").update("Hello, World!").digest("hex")]);
  console.log("generic", verifyWebhook({ secret: "k", header: "x-sig", prefix: "sha1=", algorithm: "sha1" }, gen, body), verifyWebhook({ secret: "k" }, gen, body));
}
// case: webhook_missing_headers
// expect: false false false false false
// A webhook with no signature, or a timestamp that isn't whole seconds, never verifies.
import { verifyWebhook } from "std:webhook";
function main() {
  const body = new TextEncoder().encode("{}");
  const none = new Headers();
  let odd = new Headers();
  odd.set("stripe-signature", "t=17e8,v1=00");
  console.log(verifyWebhook({ secret: "s", provider: "github" }, none, body), verifyWebhook({ secret: "s", provider: "stripe" }, none, body), verifyWebhook({ secret: "s", provider: "stripe" }, odd, body), verifyWebhook({ secret: "s", provider: "slack" }, none, body), verifyWebhook({ secret: "s" }, none, body));
}
// case: webhook_router
// expect: 200 got Hello, World!
// expect: 401 Invalid signature
// expect: route ran 1
// The middleware answers 401 without running the route, and leaves the body for the route to read.
import { webhook } from "std:webhook";
async function post(app: Ref<Router>, body: string): Promise<void> {
  let headers = new Headers();
  headers.set("x-hub-signature-256", "sha256=757107ea0eb2509fc211221cce984b8a37570b6d7586c22c46f4379c8b043e17");
  const res = await app.handle(new Request("http://h/hook", { method: "POST", headers, body }));
  const text = await res.text();
  console.log(res.status, text);
}

async function main(): Promise<void> {
  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let app = new Router();
  app.use(webhook({ secret: "It's a Secret to Everybody", provider: "github" }));
  app.post("/hook", async (req) => {
    seen.n.add(1);
    const text = await req.text();
    return new Response("got " + text);
  });
  await post(app, "Hello, World!");
  await post(app, "Hello, World?");
  console.log("route ran", ran.n.load());
}

// case: webhook_sender
// expect: verified true true
// expect: verified true true
// expect: delivered 2 500 204
// expect: failed 3 0 true 2
// expect: skipped 0
// expect: true
// A message is signed as Standard Webhooks signs it, so verifyWebhook's "standard" provider takes
// it, and retried until a 2xx; an endpoint whose messages fail every attempt disableAfter times in a
// row is disabled, and what is sent to it then is skipped, until it is enabled again.
import { WebhookSender, verifyWebhook } from "std:webhook";
const SECRET = "whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw";
async function main(): Promise<void> throws IoError | AbortError | TypeError {
  const hits = shared({ n: new Atomic(0) });
  const seen = hits.clone();
  let app = new Router();
  app.post("/ok", async (req) => {
    let r = req;
    const body = await r.bytes();
    console.log("verified", verifyWebhook({ secret: SECRET, provider: "standard" }, r.headers, body), r.headers.get("webhook-id")!.startsWith("msg_"));
    return new Response("", { status: seen.n.add(1) === 0 ? 500 : 204 });
  });
  app.post("/down", async (_req) => new Response("", { status: 503 }));
  const found = shared({ port: new Atomic(0) });
  const at = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { at.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  const sender = new WebhookSender({ retryDelaysMs: [10, 10], disableAfter: 2 });
  sender.addEndpoint("ok", { url: base + "/ok", secret: SECRET });
  sender.addEndpoint("down", { url: base + "/down", secret: SECRET });
  const a = await sender.send("ok", "user.created", "{\"id\":1}");
  const b = await sender.send("down", "user.created", "{}");
  await sender.send("down", "user.created", "{}");
  await sender.idle();
  const ma = sender.message(a)!;
  console.log(ma.state, ma.attempts.length, ma.attempts[0]!.status, ma.attempts[1]!.status);
  const mb = sender.message(b)!;
  const down = sender.endpoint("down")!;
  console.log(mb.state, mb.attempts.length, mb.attempts[0]!.status === 503 ? 0 : 1, down.disabled, down.failures);
  const d = await sender.send("down", "user.created", "{}");
  const skipped = sender.message(d)!;
  console.log(skipped.state, skipped.attempts.length);
  sender.enable("down");
  console.log(!sender.endpoint("down")!.disabled);
}
// case: webhook_replay_and_prefixes
// Standard Webhooks enforces the replay window, non-empty webhook-id, v1, prefix, and numeric
// timestamps; GitHub and Slack require their signature prefixes.
// expect: std-ok true
// expect: std-old false
// expect: std-future false
// expect: std-empty-id false
// expect: std-bad-ver false
// expect: std-bad-ts false
// expect: gh-noprefix false
// expect: slack-noprefix false
import { createHmac } from "crypto";
import { verifyWebhook } from "std:webhook";

function hdrs(pairs: string[]): Headers {
  let out = new Headers();
  for (let i: usize = 0; i + 1 < pairs.length; i += 2) out.set(pairs[i], pairs[i + 1]);
  return out;
}

function main() {
  const body = new TextEncoder().encode("Hello, World!");
  const now: i64 = 1700000000000;
  const key = new TextEncoder().encode("0123456789abcdef");
  const secret = "whsec_" + key.toBase64();
  const validSig = createHmac("sha256", key.clone()).update("msg_1.1700000000.Hello, World!").digest("base64");
  const sw = hdrs(["webhook-id", "msg_1", "webhook-timestamp", "1700000000", "webhook-signature", "v1," + validSig.clone()]);
  console.log("std-ok", verifyWebhook({ secret: secret.clone(), provider: "standard" }, sw, body, now));
  console.log("std-old", verifyWebhook({ secret: secret.clone(), provider: "standard" }, sw, body, now + 301000));
  console.log("std-future", verifyWebhook({ secret: secret.clone(), provider: "standard" }, sw, body, now - 301000));
  const emptyIdSig = createHmac("sha256", key.clone()).update(".1700000000.Hello, World!").digest("base64");
  const swEmpty = hdrs(["webhook-id", "", "webhook-timestamp", "1700000000", "webhook-signature", "v1," + emptyIdSig]);
  console.log("std-empty-id", verifyWebhook({ secret: secret.clone(), provider: "standard" }, swEmpty, body, now));
  const swBadVer = hdrs(["webhook-id", "msg_1", "webhook-timestamp", "1700000000", "webhook-signature", "v2," + validSig]);
  console.log("std-bad-ver", verifyWebhook({ secret: secret.clone(), provider: "standard" }, swBadVer, body, now));
  const swBadTs = hdrs(["webhook-id", "msg_1", "webhook-timestamp", "abc", "webhook-signature", "v1," + createHmac("sha256", key).update("msg_1.abc.Hello, World!").digest("base64")]);
  console.log("std-bad-ts", verifyWebhook({ secret: secret.clone(), provider: "standard" }, swBadTs, body, now));
  const ghNoPrefix = hdrs(["x-hub-signature-256", "757107ea0eb2509fc211221cce984b8a37570b6d7586c22c46f4379c8b043e17"]);
  console.log("gh-noprefix", verifyWebhook({ secret: "It's a Secret to Everybody", provider: "github" }, ghNoPrefix, body));
  const slNoPrefix = hdrs(["x-slack-request-timestamp", "1700000000", "x-slack-signature", createHmac("sha256", "s").update("v0:1700000000:Hello, World!").digest("hex")]);
  console.log("slack-noprefix", verifyWebhook({ secret: "s", provider: "slack" }, slNoPrefix, body, now));
}
