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
