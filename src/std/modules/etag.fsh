import { hash } from "crypto";

// weak: false gives strong ETags, as Express's app.set("etag", "strong") does.
export type EtagOptions = { weak?: boolean };

// The ETag of a body, as Express's etag package writes it: the length in hex, then the first 27
// characters of the SHA-1's base64.
export function etagOf(body: Ref<u8[]>, weak: boolean = true): string {
  const digest = hash("sha1", body.clone(), "base64").slice(0, 27);
  const tag = '"' + (body.length as i64).toString(16) + "-" + digest + '"';
  return weak ? "W/" + tag : tag;
}

// Whether a request already holds the response tagged tag, as Express's fresh package decides: a
// GET or HEAD whose If-None-Match names it, compared weakly, or is *, and that doesn't ask past
// caches with Cache-Control: no-cache.
function fresh(
  method: string,
  asked: string | null,
  cache: string | null,
  tag: string,
): boolean {
  if ((method !== "GET" && method !== "HEAD") || asked === null) return false;
  if (cache !== null) {
    for (const part of cache.split(","))
      if (part.trim().toLowerCase() === "no-cache") return false;
  }
  const own = tag.startsWith("W/") ? tag.slice(2) : tag;
  for (const each of asked.split(",")) {
    const t = each.trim();
    if (t === "*" || t === own || t === "W/" + own) return true;
  }
  return false;
}

// The headers RFC 9110 has a 304 keep from the 200 it stands for.
const KEPT = [
  "cache-control",
  "content-location",
  "date",
  "etag",
  "expires",
  "vary",
];

// A Router middleware tagging each whole body with an ETag, weak by default, and answering a GET
// or HEAD whose If-None-Match names it with an empty 304. A tag the handler set is kept; a
// streamed body, whose bytes aren't known until it is sent, and a bodiless status get none.
export function etag(
  options: EtagOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const weak = options.weak ?? true;
  return async (req, next) => {
    const method = req.method.clone();
    const asked = req.headers.get("if-none-match");
    const cache = req.headers.get("cache-control");
    let res = await next(req);
    if (res.status < 200 || res.status === 204 || res.status === 304)
      return res;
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

// A resource as it is now, for precondition: its current ETag and when it last changed, in
// milliseconds or as a Date; an etag of null, or none given, for a resource that doesn't exist.
export type CurrentResource = { etag?: string; lastModified?: i64 | Date };

// The 412 Precondition Failed a write gets when its preconditions don't hold for the resource as
// it is now, as RFC 9110 evaluates them, or null when the write may go ahead: If-Match must name
// the current ETag, compared strongly, or be * for a resource that exists; with no If-Match,
// If-Unmodified-Since must not be before the last change, compared in whole seconds. A date that
// doesn't parse is ignored, as the RFC says.
export function precondition(
  req: Ref<Request>,
  current: CurrentResource,
): Response | null {
  const tag = current.etag;
  const match = req.headers.get("if-match");
  if (match !== null) {
    if (tag !== null && strongMatch(match, tag.clone())) return null;
    return failed(tag);
  }
  const since = req.headers.get("if-unmodified-since");
  const changed = current.lastModified;
  if (since === null || changed === null) return null;
  const at = Date.parse(since);
  if (at === undefined) return null;
  const ms = changed instanceof Date ? changed.getTime() : changed;
  // Last-Modified is written in whole seconds, so the change is compared at that precision.
  const whole = ms - (((ms % 1000) + 1000) % 1000);
  return whole > at ? failed(tag) : null;
}

// Whether an If-Match list is *, or names a strong tag equal to the current one.
function strongMatch(list: string, tag: string): boolean {
  if (list.trim() === "*") return true;
  if (tag.startsWith("W/")) return false;
  for (const each of list.split(",")) if (each.trim() === tag) return true;
  return false;
}

function failed(tag: string | null): Response {
  let res = new Response("Precondition Failed\n", { status: 412 });
  if (tag !== null) res.headers.set("etag", tag);
  return res;
}
