// case: url_parts
// Each part of a parsed URL, read through its getters.
function main(): void throws TypeError {
  const u = new URL("HTTPS://user:p%40ss@Example.COM:8443/a/./b/../c d?q=1&r#top");
  console.log(u.href);
  console.log(u.origin, u.protocol, u.username, u.password);
  console.log(u.host, u.hostname, u.port);
  console.log(u.pathname, u.search, u.hash);
  console.log(u.toString() === u.href, u.toJSON() === u.href);
  const plain = new URL("http://example.com:80");
  console.log(plain.href, plain.port.length, plain.search.length, plain.hash.length);
  const opaque = new URL("mailto:someone@example.com");
  console.log(opaque.origin, opaque.host.length, opaque.pathname);
}
// expect: https://user:p%40ss@example.com:8443/a/c%20d?q=1&r#top
// expect: https://example.com:8443 https: user p%40ss
// expect: example.com:8443 example.com 8443
// expect: /a/c%20d ?q=1&r #top
// expect: true true
// expect: http://example.com/ 0 0 0
// expect: null 0 someone@example.com
// case: url_relative
// A relative URL against a base, given as a string or as a URL.
function main(): void throws TypeError {
  console.log(new URL("../api?x=1", "https://example.com/docs/guide/").href);
  const base = new URL("https://example.com/docs/guide/page#s");
  console.log(new URL("/root", base.clone()).href);
  console.log(new URL("?only", base.clone()).href);
  console.log(new URL("//other.org/x", base.clone()).href);
  console.log(new URL("#frag", base).href);
  console.log(new URL("file.txt", "file:///C:/dir/").href);
}
// expect: https://example.com/docs/api?x=1
// expect: https://example.com/root
// expect: https://example.com/docs/guide/page?only
// expect: https://other.org/x
// expect: https://example.com/docs/guide/page#frag
// expect: file:///C:/dir/file.txt
// case: url_parse_and_can_parse
// URL.parse gives null and URL.canParse false for what isn't a URL.
function main() {
  console.log(URL.parse("not a url") === null, URL.canParse("not a url"));
  console.log(URL.parse("/relative") === null, URL.canParse("/relative", "http://h"));
  const u = URL.parse("http://h/x");
  if (u !== null) console.log(u.pathname);
  console.log(URL.canParse("http://[::1"), URL.canParse("http://h:65536"));
}
// expect: true false
// expect: true true
// expect: /x
// expect: false false
// case: url_type_error
// A bad URL throws a TypeError, which instanceof tells apart.
function check(input: string): string throws TypeError {
  return new URL(input).href;
}
function main() {
  try {
    console.log(check("http://ok/"));
    console.log(check("http://exa mple.com/"));
  } catch (e) {
    if (e instanceof TypeError) console.log(e.name + ":", e.message);
  }
}
// expect: http://ok/
// expect: TypeError: Invalid URL
// case: url_hosts
// IPv4 in any numeric form and IPv6 come out normalized.
function main(): void throws TypeError {
  console.log(new URL("http://0x7f.1/").hostname, new URL("http://2130706433/").hostname, new URL("http://0300.0250.0.1/").hostname);
  console.log(new URL("http://[0:0:0:0:0:0:0:1]:8080/").host, new URL("http://[2001:DB8:0:0:1:0:0:1]/").hostname);
  console.log(new URL("http://[::ffff:192.168.0.1]/").hostname);
  console.log(URL.canParse("http://1.2.3.256/"), URL.canParse("http://[1:2:3:4:5:6:7:8:9]/"));
}
// expect: 127.0.0.1 127.0.0.1 192.168.0.1
// expect: [::1]:8080 [2001:db8::1:0:0:1]
// expect: [::ffff:c0a8:1]
// expect: false false
// case: url_international_domain
// expect: https://xn--bcher-kva.example:8080/stra%C3%9Fe?q=%C3%BC xn--bcher-kva.example xn--bcher-kva.example:8080 https://xn--bcher-kva.example:8080
// expect: xn--bcher-kva.example xn--d1acufc.xn--p1ai
// expect: Invalid URL
// expect: /caf%C3%A9
// A host outside ASCII is mapped and written as Punycode, as UTS #46 and the URL Standard have it;
// an "xn--" label that isn't valid Punycode fails.
function main(): void throws TypeError {
  const u = new URL("https://Bücher.example:8080/straße?q=ü");
  console.log(u.href, u.hostname, u.host, u.origin);
  console.log(new URL("http://xn--bcher-kva.example/").hostname, new URL("http://ДОМЕН.рф").hostname);
  try {
    console.log(new URL("https://xn--/").href);
  } catch (e) {
    console.log(e.message);
  }
  const path = URL.parse("https://example.com/café");
  if (path !== null) console.log(path.pathname);
}
// case: url_search_params
// Each method of URLSearchParams, from a query string or from pairs.
function main() {
  let p = new URLSearchParams("?a=1&b=x+y&a=2&c=caf%C3%A9&d&=e&%zz=%41");
  console.log(p.get("a"), p.get("b"), p.get("c"), p.get("d"), p.get(""), p.get("%zz"));
  console.log(p.get("missing") === null, p.getAll("a").join(","), p.has("d"), p.has("a", "2"), p.has("a", "3"), p.size);
  p.append("a", "3");
  p.set("b", "one & two");
  p.delete("c");
  p.delete("a", "2");
  console.log(p.toString());
  p.sort();
  console.log(p.keys().join(","), p.values().join(","));
  p.forEach((value: string, name: string) => { console.log(name + "=" + value); });
  for (const [name, value] of p.entries()) console.log(name, value);
  const pairs: [string, string][] = [["sp ace", "\u00e9/?&="], ["*-._", "~!'()"]];
  const q = new URLSearchParams(pairs);
  console.log(q.toString(), new URLSearchParams().toString().length);
}
// expect: 1 x y café  e A
// expect: true 1,2 true true false 7
// expect: a=1&b=one+%26+two&d=&=e&%25zz=A&a=3
// expect: ,%zz,a,a,b,d e,A,1,3,one & two,
// expect: =e
// expect: %zz=A
// expect: a=1
// expect: a=3
// expect: b=one & two
// expect: d=
// expect:  e
// expect: %zz A
// expect: a 1
// expect: a 3
// expect: b one & two
// expect: d 
// expect: sp+ace=%C3%A9%2F%3F%26%3D&*-._=%7E%21%27%28%29 0
// case: url_search_params_live
// A URL's searchParams change its search and href, and the last one deleted clears search.
function main(): void throws TypeError {
  let url = new URL("https://example.com/list?page=2#top");
  url.searchParams.set("page", "3");
  url.searchParams.append("q", "a b");
  url.searchParams.append("a", "1");
  console.log(url.search, url.href);
  url.searchParams.sort();
  console.log(url.search);
  url.searchParams.delete("page");
  url.searchParams.delete("q");
  url.searchParams.delete("a");
  console.log(url.search.length, url.href);
  const empty = new URL("http://h/?");
  console.log(empty.href, empty.search.length, empty.searchParams.size);
  // Parsed as written, until a param changes.
  let raw = new URL("http://h/?a=%7e&b=c d");
  console.log(raw.search, raw.searchParams.get("a"));
  raw.searchParams.set("b", "e");
  console.log(raw.search);
}
// expect: ?page=3&q=a+b&a=1 https://example.com/list?page=3&q=a+b&a=1#top
// expect: ?a=1&page=3&q=a+b
// expect: 0 https://example.com/list#top
// expect: http://h/? 0 0
// expect: ?a=%7e&b=c%20d ~
// expect: ?a=%7E&b=e
// case: url_search_params_read_only
// A URL's searchParams change in place, even through a const, but can't be replaced.
function main(): void throws TypeError {
  const url = new URL("http://h/?a=1");
  url.searchParams.append("b", "2");
  console.log(url.href);
  url.searchParams = new URLSearchParams("c=3");
}
// error: cannot assign to 'searchParams' because it is a read-only property
// case: url_search_params_link_hidden
// The link between params and their URL can't be reached from a program.
function main() {
  const p = new URLSearchParams("a=1");
  console.log(p.__urlChanged);
}
// error: property '__urlChanged' does not exist on type 'URLSearchParams'
// case: url_clone
// A URL and its params clone into copies that change apart.
function main(): void throws TypeError {
  const base = new URL("http://h/dir/page?a=1");
  base.searchParams.set("a", "2");
  const copy = base.clone();
  copy.searchParams.append("b", "3");
  console.log(base.href, copy.href);
  console.log(new URL("other", base.clone()).href, new URL("?q", base).href);
  const p = new URLSearchParams("x=1");
  const q = p.clone();
  q.append("y", "2");
  console.log(p.toString(), q.toString());
}
// expect: http://h/dir/page?a=2 http://h/dir/page?a=2&b=3
// expect: http://h/dir/other http://h/dir/page?q
// expect: x=1 x=1&y=2
// case: url_own_type_error
// expect: TypeError Invalid URL
// expect: mine
// std's URL still throws std's TypeError in a program with its own.
class TypeError { describe(): string { return "mine"; } }
function main() {
  try {
    const u = new URL("nope");
    console.log(u.href);
  } catch (e) {
    console.log(e.name, e.message);
  }
  console.log(new TypeError().describe());
}
// case: url_own_const
// expect: 7 a=1
// A program's own URL constant is the one it names, beside std's URLSearchParams.
const URL = 7;
function main() {
  console.log(URL, new URLSearchParams("a=1").toString());
}
// case: url_own_const_http
// expect: 7 200
// A program's own URL constant works beside the HTTP library.
const URL = 7;
async function main(): Promise<void> {
  console.log(URL, new Response("hi").status);
}
// case: url_own_const_type_error
// expect: TypeError Invalid URL 5
// std's URL still throws std's TypeError in a program with a TypeError constant of its own.
const TypeError = 5;
function main() {
  try {
    const u = new URL("nope");
    console.log(u.href);
  } catch (e) {
    console.log(e.name, e.message, TypeError);
  }
}
// case: url_search_params_from_pairs
// expect: a=1&b=2
// expect: 2
function main() {
  const p = new URLSearchParams([["a", "1"], ["b", "2"]]);
  console.log(p.toString());
  console.log(p.get("b"));
}
// case: url_file_urls
// expect: file:///tmp/a%20b%23c%3Fd%25e%5Cf/%C3%A9
// expect: file:///x/y/
// expect: /tmp/a b#c/é
// expect: /tmp/a b#c?d%e\f/é
// expect: true
// expect: The URL must be of scheme file
// expect: File URL path must not include encoded / characters
// expect: URI malformed
import { fileURLToPath, pathToFileURL } from "node:url";
import { dirname } from "node:path";
function main() throws TypeError {
  console.log(pathToFileURL("/tmp/a b#c?d%e\\f/é").href);
  console.log(pathToFileURL("/x/y/").href);
  console.log(fileURLToPath("file:///tmp/a%20b%23c/%C3%A9"));
  console.log(fileURLToPath(pathToFileURL("/tmp/a b#c?d%e\\f/é")));
  console.log(fileURLToPath(import.meta.url).endsWith("/url_file_urls.fsh") && dirname(import.meta.path) === import.meta.dir);
  for (const u of ["http://x/y", "file:///a%2Fb", "file:///a%FF"]) {
    try {
      fileURLToPath(u);
    } catch (e) {
      console.log(e.message);
    }
  }
}
// case: url_search_params_for_each_live
// expect: a 1 2 1
// expect: b 2 3 1
// expect: c 3 3 1
// expect: a=1&b=2&c=3
// forEach runs over the live list, as WHATWG URL's does: the callback reads the pairs, and a
// pair it appends is visited and kept.
function main() {
  const p = new URLSearchParams("a=1&b=2");
  p.forEach((value: string, name: string) => {
    console.log(name, value, p.size, p.get("a") ?? "none");
    if (name === "a") p.append("c", "3");
  });
  console.log(p.toString());
}
// case: url_search_params_inputs
// expect: a 1
// expect: b x y
// expect: a=1&b=x+y a=1&b=x+y&c=3
// expect: k=v z=9
// expect: [ [ 'a', '1' ], [ 'b', 'x y' ], [ 'c', '3' ] ]
// URLSearchParams takes a record, written in place or held, and other params, and iterates its pairs.
function main() {
  const p = new URLSearchParams({ a: "1", b: "x y" });
  for (const [name, value] of p) console.log(name, value);
  let q = new URLSearchParams(p.clone());
  q.append("c", "3");
  console.log(p.toString(), q.toString());
  const held: Record<string, string> = { z: "9" };
  console.log(new URLSearchParams({ k: "v" }).toString(), new URLSearchParams(held).toString());
  console.log([...q]);
}
// case: url_setters
// expect: https://user:pw@example.com:8080/a/b?x=1#top
// expect: ws: 8080
// expect: ws://a%20b:p%40ss@example.com:8080/a/b?x=1#top
// expect: other.org:9000 other.org 9000
// expect: other.org:9000
// expect: new.net:443 3
// expect: 12
// expect: 12
// expect: x.io
// expect: /c%20d/%3Fe%23f
// expect: /
// expect: #sec%20tion
// expect: ws://a%20b:p%40ss@x.io/
// Each part of a URL written through its setter, as WHATWG URL writes it: a value a setter
// refuses, such as a special scheme's change to a non-special one, leaves the URL as it was.
function main() throws TypeError {
  let u = new URL("http://user:pw@example.com:8080/a/b?x=1#top");
  u.protocol = "https";
  console.log(u.href);
  u.protocol = "foo";
  u.protocol = "ws:junk";
  console.log(u.protocol, u.port);
  u.username = "a b";
  u.password = "p@ss";
  console.log(u.href);
  u.host = "other.org:9000/ignored";
  console.log(u.host, u.hostname, u.port);
  u.hostname = "h.net:1";
  console.log(u.host);
  u.hostname = "NEW.net";
  u.port = "443";
  console.log(u.host, u.port.length);
  u.port = "12ab";
  console.log(u.port);
  u.port = "99999";
  console.log(u.port);
  u.port = "";
  u.host = "x.io:70000";
  console.log(u.host);
  u.pathname = "c d/?e#f";
  console.log(u.pathname);
  u.pathname = "";
  console.log(u.pathname);
  u.search = "";
  u.hash = "#sec tion";
  console.log(u.hash);
  u.hash = "";
  console.log(u.href);
}
// case: url_setters_query
// expect: ?q=a%20b&r=2 a b
// expect: ?q=a+b&r=2&s=3
// expect: http://h/p 0
// expect: http://fresh.dev/p?k=v#h v
// expect: http://fresh.dev/p?k=v#h
// Setting search or href gives the params the new query's pairs, and changing them again
// makes them the query.
function main() throws TypeError {
  let u = new URL("http://h/p?x=1");
  u.search = "?q=a b&r=2";
  console.log(u.search, u.searchParams.get("q") ?? "");
  u.searchParams.append("s", "3");
  console.log(u.search);
  u.search = "";
  console.log(u.href, u.searchParams.size);
  u.href = "http://fresh.dev/p?k=v#h";
  console.log(u.href, u.searchParams.get("k") ?? "");
  u.href = "not a url";
  console.log(u.href);
}
// case: url_setters_other_schemes
// expect: mailto:a@b.c
// expect: file:///tmp/x
// expect: file://srv/tmp/x
// expect: http://srv/tmp/x
// expect: foo:///p
// expect: foo://
// expect: foo:///q
// An opaque path takes no path or host; a file URL no port or user, and localhost as no host;
// a non-special URL's host can be empty.
function main() throws TypeError {
  let m = new URL("mailto:a@b.c");
  m.pathname = "x";
  m.host = "h";
  console.log(m.href);
  let f = new URL("file:///tmp/x");
  f.host = "localhost";
  console.log(f.href);
  f.host = "srv";
  console.log(f.href);
  f.port = "8";
  f.username = "u";
  f.protocol = "http";
  console.log(f.href);
  let n = new URL("foo://h/p");
  n.host = "";
  console.log(n.href);
  n.pathname = "";
  console.log(n.href);
  n.pathname = "q";
  console.log(n.href);
}
// case: url_const_in_tasks
// expect: 0
// expect: http://a.b/c?d=1&e=22
const API = new URL("http://a.b/c?d=1&e=22");
const LOST = new Atomic<i64>(0);
async function w(): Promise<void> {
  for (let i = 0; i < 500; i++)
    if (API.searchParams.get("e") !== "22" || API.host !== "a.b") LOST.add(1);
}
async function main(): Promise<void> throws TaskPanic {
  const a = spawn(w());
  const b = spawn(w());
  await a.join();
  await b.join();
  console.log(LOST.load());
  console.log(API.href);
}
// case: url_const_in_a_route
// expect: https://api.example.com/v1?k=1
const API = new URL("https://api.example.com/v1?k=1");
async function main(): Promise<void> {
  let app = new Router();
  app.get("/", async (_r) => new Response(API.href));
  const r = await app.handle(new Request("http://h/"));
  console.log(await r.text());
}
// case: url_search_params_shared_by_tasks
// expect: 201
const SEEN = new URLSearchParams("a=1");
async function w(n: i64): Promise<void> {
  for (let i = 0; i < 100; i++) SEEN.append("n", String(n));
}
async function main(): Promise<void> throws TaskPanic {
  const a = spawn(w(1));
  const b = spawn(w(2));
  await a.join();
  await b.join();
  console.log(SEEN.size);
}
// case: url_search_params_changed_while_iterated
// expect: a 1
// expect: b 2
// expect: ax 1
// expect: b=2&ax=1&cx=9
// expect: 6
// The callback runs with the pairs unlocked, so it may read and change them.
function main() {
  const p = new URLSearchParams("a=1&b=2");
  p.forEach((value, name) => {
    console.log(name, value);
    if (name === "a") p.append("ax", value);
    if (name === "ax") p.delete("a");
    if (p.size === 2) p.append("cx", "9");
  });
  console.log(p.toString());
  for (const [name, value] of p) p.append(name, value);
  console.log(p.size);
}
// case: url_search_params_utf16_sort
// expect: emoji,bmp
// URLSearchParams.sort() orders keys by UTF-16 code units: U+1F600 (0xD83D 0xDE00) sorts before
// U+F8FF (0xF8FF), opposite to UTF-8 byte order.
function main() {
  let p = new URLSearchParams();
  p.append("\uF8FF", "bmp");
  p.append("\u{1F600}", "emoji");
  p.sort();
  console.log(p.values().join(","));
}
