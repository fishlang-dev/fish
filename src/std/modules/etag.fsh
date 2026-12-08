import { hash } from "crypto";

// weak: false gives strong ETags, as Express's app.set("etag", "strong") does.
export type EtagOptions = { weak?: boolean };

// The ETag of a body, as Express's etag package writes it: the length in hex, then the first 27
// characters of the SHA-1's base64.
export function etagOf(body: Ref<u8[]>, weak: boolean = true): string {
  const digest = hash("sha1", body.clone(), "base64").slice(0, 27);
  const tag = "\"" + (body.length as i64).toString(16) + "-" + digest + "\"";
  return weak ? "W/" + tag : tag;
}

// Whether a request already holds the response tagged tag, as Express's fresh package decides: a
// GET or HEAD whose If-None-Match names it, compared weakly, or is *, and that doesn't ask past
// caches with Cache-Control: no-cache.
function fresh(method: string, asked: string | null, cache: string | null, tag: string): boolean {
  if ((method !== "GET" && method !== "HEAD") || asked === null) return false;
  if (cache !== null) {
    for (const part of cache.split(",")) if (part.trim().toLowerCase() === "no-cache") return false;
  }
  const own = tag.startsWith("W/") ? tag.slice(2) : tag;
  for (const each of asked.split(",")) {
    const t = each.trim();
    if (t === "*" || t === own || t === "W/" + own) return true;
  }
  return false;
}

// The headers RFC 9110 has a 304 keep from the 200 it stands for.
const KEPT = ["cache-control", "content-location", "date", "etag", "expires", "vary"];

// A Router middleware tagging each whole body with an ETag, weak by default, and answering a GET
// or HEAD whose If-None-Match names it with an empty 304. A tag the handler set is kept; a
// streamed body, whose bytes aren't known until it is sent, and a bodiless status get none.
export function etag(options: EtagOptions = {}): (req: Request, next: (req: Request) => Promise<Response>) => Promise<Response> {
  const weak = options.weak ?? true;
  return async (req, next) => {
    const method = req.method.clone();
    const asked = req.headers.get("if-none-match");
    const cache = req.headers.get("cache-control");
    let res = await next(req);
    if (res.status < 200 || res.status === 204 || res.status === 304) return res;
    let tag = res.headers.get("etag");
    if (tag === null) {
      if (res.__streamed()) return res;
      const made = etagOf(res.__bytes(), weak);
      res.headers.set("etag", made.clone());
      tag = made;
    }
    if (res.status >= 300 || !fresh(method, asked, cache, tag)) return res;
    let headers = new Headers();
    for (const name of KEPT) {
      const value = res.headers.get(name);
      if (value !== null) headers.set(name, value);
    }
    return new Response(null, { status: 304, headers });
  };
}
