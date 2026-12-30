// Unit tests for node:url's legacy parse, parseWithQuery, format and resolve APIs.
import {
  format,
  parse,
  parseWithQuery,
  resolve,
  Url,
  type UrlFormatInput,
  type UrlQuery,
} from "../../src/std/modules/url.fsh";
import { same } from "./support.fsh";

function str(v: string | null): string {
  return v === null ? "<null>" : v;
}

function flag(v: boolean | null): string {
  if (v === null) return "<null>";
  return v ? "true" : "false";
}

function queryStr(v: Ref<UrlQuery>): string {
  return match (v) {
    case null => "<null>",
    case s: string => s,
    case _rec => "<object>",
  };
}

test("url.parse parses full HTTP/HTTPS URLs with auth, port, query and hash", () => {
  const u = parse("http://user:pass@host.com:8080/p/a/t/h?query=string#hash");
  same(str(u.protocol), "http:", "protocol");
  same(flag(u.slashes), "true", "slashes");
  same(str(u.auth), "user:pass", "auth");
  same(str(u.host), "host.com:8080", "host");
  same(str(u.port), "8080", "port");
  same(str(u.hostname), "host.com", "hostname");
  same(str(u.hash), "#hash", "hash");
  same(str(u.search), "?query=string", "search");
  same(queryStr(u.query), "query=string", "query");
  same(str(u.pathname), "/p/a/t/h", "pathname");
  same(str(u.path), "/p/a/t/h?query=string", "path");
  same(
    u.href,
    "http://user:pass@host.com:8080/p/a/t/h?query=string#hash",
    "href",
  );

  // Lowercases protocol and hostname, encodes IDNA hostnames.
  const upper = parse("HTTPS://EXAMPLE.COM:443/a/b");
  same(str(upper.protocol), "https:", "upper protocol");
  same(str(upper.hostname), "example.com", "upper hostname");
  same(str(upper.host), "example.com:443", "upper host");
  same(upper.href, "https://example.com:443/a/b", "upper href");

  const idn = parse("http://münchen.de/path");
  same(str(idn.hostname), "xn--mnchen-3ya.de", "idn hostname");
  same(idn.href, "http://xn--mnchen-3ya.de/path", "idn href");
});

test("url.parse handles IPv6 hosts, auth variants, file, mailto, data, javascript and ws", () => {
  const v6 = parse("http://[::1]:8080/p?q=1#h");
  same(str(v6.host), "[::1]:8080", "v6 host");
  same(str(v6.hostname), "::1", "v6 hostname");
  same(str(v6.port), "8080", "v6 port");
  same(str(v6.pathname), "/p", "v6 pathname");
  same(v6.href, "http://[::1]:8080/p?q=1#h", "v6 href");

  const v6NoPort = parse("http://[2001:db8::1]/path");
  same(str(v6NoPort.host), "[2001:db8::1]", "v6 no-port host");
  same(str(v6NoPort.hostname), "2001:db8::1", "v6 no-port hostname");
  same(str(v6NoPort.port), "<null>", "v6 no-port port");

  const v6Root = parse("http://[::1]");
  same(str(v6Root.pathname), "/", "v6 root pathname");
  same(v6Root.href, "http://[::1]/", "v6 root href");

  // Auth with multiple '@' uses the last '@' as delimiter.
  const multiAt = parse("http://a@b@c.com/p");
  same(str(multiAt.auth), "a@b", "multi-@ auth");
  same(str(multiAt.hostname), "c.com", "multi-@ hostname");
  same(multiAt.href, "http://a%40b@c.com/p", "multi-@ href");

  const spaceAuth = parse("http://user:pa ss@example.com/p");
  same(str(spaceAuth.auth), "user:pa ss", "space auth decoded");
  same(spaceAuth.href, "http://user:pa%20ss@example.com/p", "space auth href");

  const fileLocal = parse("file:///etc/hosts");
  same(str(fileLocal.protocol), "file:", "file protocol");
  same(flag(fileLocal.slashes), "true", "file slashes");
  same(str(fileLocal.host), "", "file empty host");
  same(str(fileLocal.hostname), "", "file empty hostname");
  same(str(fileLocal.pathname), "/etc/hosts", "file pathname");
  same(fileLocal.href, "file:///etc/hosts", "file href");

  const fileHost = parse("file://localhost/etc/hosts");
  same(str(fileHost.host), "localhost", "file localhost host");
  same(str(fileHost.pathname), "/etc/hosts", "file localhost pathname");

  const mailto = parse("mailto:user@example.com");
  same(str(mailto.protocol), "mailto:", "mailto protocol");
  same(flag(mailto.slashes), "<null>", "mailto slashes");
  same(str(mailto.auth), "user", "mailto auth");
  same(str(mailto.host), "example.com", "mailto host");
  same(str(mailto.pathname), "<null>", "mailto pathname");
  same(mailto.href, "mailto:user@example.com", "mailto href");

  const data = parse("data:text/plain;base64,SGVsbG8=");
  same(str(data.protocol), "data:", "data protocol");
  same(str(data.host), "text", "data host");
  same(str(data.pathname), "/plain;base64,SGVsbG8=", "data pathname");
  same(data.href, "data:text/plain;base64,SGVsbG8=", "data href");

  const js = parse("javascript:alert(1)");
  same(str(js.protocol), "javascript:", "js protocol");
  same(str(js.host), "<null>", "js host");
  same(str(js.pathname), "alert(1)", "js pathname");
  same(js.href, "javascript:alert(1)", "js href");

  const ws = parse("ws://localhost:3000/socket");
  same(str(ws.protocol), "ws:", "ws protocol");
  same(flag(ws.slashes), "true", "ws slashes");
  same(str(ws.host), "localhost:3000", "ws host");
  same(str(ws.pathname), "/socket", "ws pathname");
});

test("url.parse handles relative and protocol-relative URLs with slashesDenoteHost", () => {
  const rel1 = parse("/a/b?c=1#d");
  same(str(rel1.protocol), "<null>", "rel protocol");
  same(str(rel1.host), "<null>", "rel host");
  same(str(rel1.pathname), "/a/b", "rel pathname");
  same(str(rel1.search), "?c=1", "rel search");
  same(str(rel1.path), "/a/b?c=1", "rel path");
  same(str(rel1.hash), "#d", "rel hash");

  const qOnly = parse("?a=1&b=2#h");
  same(str(qOnly.pathname), "<null>", "query-only pathname");
  same(str(qOnly.search), "?a=1&b=2", "query-only search");
  same(str(qOnly.path), "?a=1&b=2", "query-only path");
  same(str(qOnly.hash), "#h", "query-only hash");

  const hOnly = parse("#onlyhash");
  same(str(hOnly.pathname), "<null>", "hash-only pathname");
  same(str(hOnly.path), "<null>", "hash-only path");
  same(str(hOnly.hash), "#onlyhash", "hash-only hash");

  // Without slashesDenoteHost, //example.com/a/b is a pathname.
  const protoRelOff = parse("//example.com/a/b?c=1#d", false, false);
  same(flag(protoRelOff.slashes), "<null>", "slashesDenoteHost=false slashes");
  same(str(protoRelOff.host), "<null>", "slashesDenoteHost=false host");
  same(
    str(protoRelOff.pathname),
    "//example.com/a/b",
    "slashesDenoteHost=false pathname",
  );

  // With slashesDenoteHost=true, //example.com/a/b parses host.
  const protoRelOn = parse("//example.com:8080/a/b?c=1#d", false, true);
  same(str(protoRelOn.protocol), "<null>", "slashesDenoteHost=true protocol");
  same(flag(protoRelOn.slashes), "true", "slashesDenoteHost=true slashes");
  same(str(protoRelOn.host), "example.com:8080", "slashesDenoteHost=true host");
  same(str(protoRelOn.hostname), "example.com", "slashesDenoteHost=true hostname");
  same(str(protoRelOn.port), "8080", "slashesDenoteHost=true port");
  same(str(protoRelOn.pathname), "/a/b", "slashesDenoteHost=true pathname");
  same(protoRelOn.href, "//example.com:8080/a/b?c=1#d", "slashesDenoteHost=true href");

  // Protocol-relative with auth denotes host even when slashesDenoteHost is false.
  const protoRelAuth = parse("//user@host/path", false, false);
  same(flag(protoRelAuth.slashes), "true", "proto-rel auth slashes");
  same(str(protoRelAuth.auth), "user", "proto-rel auth");
  same(str(protoRelAuth.host), "host", "proto-rel auth host");
  same(str(protoRelAuth.pathname), "/path", "proto-rel auth pathname");

  const emptySlashes = parse("//", false, true);
  same(flag(emptySlashes.slashes), "true", "// slashes");
  same(str(emptySlashes.host), "", "// host");
  same(str(emptySlashes.pathname), "<null>", "// pathname");
  same(emptySlashes.href, "//", "// href");
});

test("url.parse(u, true) and parseWithQuery parse query via std:querystring", () => {
  const u = parse(
    "https://example.com/search?x=1&x=2&y=hello%20world&z=a+b#frag",
    true,
  );
  same(str(u.search), "?x=1&x=2&y=hello%20world&z=a+b", "search preserved");
  const matched = match (u.query) {
    case rec: Record<string, string | string[]> => {
      const y = rec["y"];
      const z = rec["z"];
      const x = rec["x"];
      same(typeof y === "string" ? y : "", "hello world", "decoded y");
      same(typeof z === "string" ? z : "", "a b", "plus decoded z");
      const xJoined = match (x) {
        case xs: string[] => xs.join(","),
        case _ => "",
      };
      same(xJoined, "1,2", "repeated key values");
      return true;
    },
    case _ => false,
  };
  assert(matched, "parse(u, true) produces ParsedUrlQuery object");

  // Typed helper parseWithQuery narrows query directly to ParsedUrlQuery.
  const pwq = parseWithQuery("http://example.com/a?k=v&empty=");
  const k = pwq.query["k"];
  const emptyVal = pwq.query["empty"];
  same(typeof k === "string" ? k : "", "v", "parseWithQuery k");
  same(
    typeof emptyVal === "string" ? emptyVal : "bad",
    "",
    "parseWithQuery empty",
  );

  // Missing query or empty string with parseQueryString=true yields empty object {}.
  const noQ = parseWithQuery("http://example.com/a");
  same(String(Object.keys(noQ.query).length), "0", "missing query -> {}");
  const emptyIn = parseWithQuery("");
  same(String(Object.keys(emptyIn.query).length), "0", "empty input -> {}");
});

test("url.parse matches Node behavior on malformed URLs without panicking", () => {
  // Empty string
  const empty = parse("");
  same(str(empty.protocol), "<null>", "empty protocol");
  same(str(empty.host), "<null>", "empty host");
  same(str(empty.pathname), "<null>", "empty pathname");
  same(empty.href, "", "empty href");

  // Leading/trailing whitespace and C0 controls trimmed
  const padded = parse("\u0000\u0001  http://example.com/a  \u001f");
  same(str(padded.protocol), "http:", "padded protocol");
  same(str(padded.host), "example.com", "padded host");
  same(str(padded.pathname), "/a", "padded pathname");
  same(padded.href, "http://example.com/a", "padded href");

  // Bare host and trailing ?, #, ?#, :
  const bare = parse("http://example.com");
  same(str(bare.pathname), "/", "bare host gets /");
  same(bare.href, "http://example.com/", "bare href");

  const trailingQ = parse("http://example.com?");
  same(str(trailingQ.search), "?", "trailing ? search");
  same(queryStr(trailingQ.query), "", "trailing ? query");
  same(trailingQ.href, "http://example.com/?", "trailing ? href");

  const trailingH = parse("http://example.com#");
  same(str(trailingH.hash), "#", "trailing # hash");
  same(trailingH.href, "http://example.com/#", "trailing # href");

  const trailingColon = parse("http://example.com:");
  same(str(trailingColon.host), "example.com", "trailing : host");
  same(str(trailingColon.port), "<null>", "trailing : port");
  same(trailingColon.href, "http://example.com/", "trailing : href");

  // Missing host and missing scheme
  const noHost = parse("http://");
  same(str(noHost.protocol), "http:", "http:// protocol");
  same(flag(noHost.slashes), "true", "http:// slashes");
  same(str(noHost.host), "", "http:// host");
  same(str(noHost.pathname), "<null>", "http:// pathname");
  same(noHost.href, "http://", "http:// href");

  const noScheme = parse("://foo");
  same(str(noScheme.protocol), "<null>", "://foo protocol");
  same(str(noScheme.host), "<null>", "://foo host");
  same(str(noScheme.pathname), "://foo", "://foo pathname");
  same(noScheme.href, "://foo", "://foo href");

  // Non-numeric port and double port
  const badPort = parse("http://example.com:abc/path");
  same(str(badPort.host), "example.com", "non-numeric port host");
  same(str(badPort.port), "<null>", "non-numeric port port");
  same(str(badPort.pathname), "/:abc/path", "non-numeric port pathname");
  same(badPort.href, "http://example.com/:abc/path", "non-numeric port href");

  const doublePort = parse("http://example.com:8080:9090/path");
  same(str(doublePort.host), "example.com:9090", "double port host");
  same(str(doublePort.port), "9090", "double port port");
  same(str(doublePort.pathname), "/:8080/path", "double port pathname");

  // Backslashes in path become '/', in query and hash become '%5C'
  const slashes = parse("http://example.com\\a\\b?c=\\d#e\\f");
  same(str(slashes.host), "example.com", "backslash host");
  same(str(slashes.pathname), "/a/b", "backslash pathname");
  same(str(slashes.search), "?c=%5Cd", "backslash search");
  same(str(slashes.hash), "#e%5Cf", "backslash hash");

  // Unescaped spaces, quotes, brackets, braces, pipes, carets
  const escaped = parse('http://example.com/a b/c<d>e"f`g{h}i|j^k');
  same(
    str(escaped.pathname),
    "/a%20b/c%3Cd%3Ee%22f%60g%7Bh%7Di%7Cj%5Ek",
    "auto-escaped pathname",
  );

  // Tabs/newlines stripped from host, escaped in pathname
  const ctrl = parse("http://a\tb\nc\rd.com/x\ty\nz");
  same(str(ctrl.host), "abcd.com", "ctrl stripped from host");
  same(str(ctrl.pathname), "/x%09y%0Az", "ctrl escaped in pathname");

  // Multiple '?' and '#'
  const multiQH = parse("http://example.com/a?b=1?c=2#d#e");
  same(str(multiQH.pathname), "/a", "multi ?/# pathname");
  same(str(multiQH.search), "?b=1?c=2", "multi ?/# search");
  same(queryStr(multiQH.query), "b=1?c=2", "multi ?/# query");
  same(str(multiQH.hash), "#d#e", "multi ?/# hash");

  // Unclosed IPv6 bracket degrades safely without panicking
  const unclosed1 = parse("http://[invalid/path");
  same(str(unclosed1.protocol), "http:", "unclosed [ protocol");
  same(str(unclosed1.pathname), "/path", "unclosed [ pathname");
  const unclosed2 = parse("http://[::1/path");
  same(str(unclosed2.protocol), "http:", "unclosed ipv6 protocol");
  same(str(unclosed2.pathname), "/path", "unclosed ipv6 pathname");

  // Slashed protocol without '//' keeps host null and puts remainder in pathname
  const noSlashesHttp = parse("http:example.com/path");
  same(str(noSlashesHttp.protocol), "http:", "http: no-slashes protocol");
  same(flag(noSlashesHttp.slashes), "<null>", "http: no-slashes slashes");
  same(str(noSlashesHttp.host), "<null>", "http: no-slashes host");
  same(str(noSlashesHttp.hostname), "<null>", "http: no-slashes hostname");
  same(
    str(noSlashesHttp.pathname),
    "example.com/path",
    "http: no-slashes pathname",
  );
  same(noSlashesHttp.href, "http:example.com/path", "http: no-slashes href");

  // Malformed percent escapes in auth and parsed query degrade safely without panicking
  const badAuthPct = parse("http://user%ZZ:pass%@example.com/p");
  same(str(badAuthPct.auth), "user%ZZ:pass%", "malformed % in auth preserved");
  same(str(badAuthPct.hostname), "example.com", "malformed % auth hostname");

  const badQueryPct = parseWithQuery("http://example.com/p?a=%ZZ&b=foo%");
  const qa = badQueryPct.query["a"];
  const qb = badQueryPct.query["b"];
  same(typeof qa === "string" ? qa : "", "%ZZ", "malformed %ZZ in query");
  same(typeof qb === "string" ? qb : "", "foo%", "trailing % in query");
});

test("url.format handles Url objects, UrlFormatInput precedence and WHATWG URL", () => {
  // Round-trip through parse -> format
  const original = "http://user:pass@host.com:8080/p/a/t/h?query=string#hash";
  const parsed = parse(original);
  same(format(parsed), original, "format(parse(u)) round-trip");
  same(parsed.format(), original, "Url.format() round-trip");

  // Basic components with numeric port and protocol without ':'
  const f1: UrlFormatInput = {
    protocol: "http",
    hostname: "example.com",
    port: 8080,
    pathname: "/a/b",
    search: "?x=1",
    hash: "#h",
  };
  same(format(f1), "http://example.com:8080/a/b?x=1#h", "format full input");

  // host takes precedence over hostname + port
  const f2: UrlFormatInput = {
    protocol: "http:",
    slashes: true,
    auth: "user:pass",
    host: "chosen.com:90",
    hostname: "ignored.com",
    port: 8080,
    pathname: "/p",
  };
  same(
    format(f2),
    "http://user:pass@chosen.com:90/p",
    "host overrides hostname+port",
  );

  // IPv6 hostname wrapped in brackets
  const f3: UrlFormatInput = {
    protocol: "https:",
    hostname: "::1",
    port: "443",
    pathname: "/ipv6",
  };
  same(format(f3), "https://[::1]:443/ipv6", "ipv6 bracket wrapping");

  // Pathname without leading slash gets '/' when slashed
  const f4: UrlFormatInput = {
    protocol: "http:",
    hostname: "example.com",
    pathname: "no-leading-slash",
  };
  same(
    format(f4),
    "http://example.com/no-leading-slash",
    "leading slash added",
  );

  // query object formatted via std:querystring.stringify
  const f5: UrlFormatInput = {
    protocol: "http:",
    hostname: "example.com",
    query: { a: "1", b: ["2", "3"] },
  };
  same(format(f5), "http://example.com?a=1&b=2&b=3", "query object stringified");

  // search takes precedence over query
  const f6: UrlFormatInput = {
    protocol: "http:",
    hostname: "example.com",
    search: "x=1",
    query: { ignored: "yes" },
  };
  same(format(f6), "http://example.com?x=1", "search overrides query");

  // hash without leading '#'
  const f7: UrlFormatInput = {
    protocol: "http:",
    hostname: "example.com",
    hash: "no-hash-prefix",
  };
  same(format(f7), "http://example.com#no-hash-prefix", "hash prefix added");

  // Auth and pathname encoding of reserved characters
  const f8: UrlFormatInput = {
    protocol: "http:",
    auth: "u@1:p/2?3#4",
    hostname: "example.com",
    pathname: "/p?q#h",
  };
  same(
    format(f8),
    "http://u%401:p%2F2%3F3%234@example.com/p%3Fq%23h",
    "auth and pathname escaping",
  );

  // Non-slashed protocols and relative objects
  same(
    format({ protocol: "mailto:", auth: "user", hostname: "example.com" }),
    "mailto:user@example.com",
    "mailto format",
  );
  same(
    format({ protocol: "javascript:", pathname: "alert(1)" }),
    "javascript:alert(1)",
    "javascript format",
  );
  same(
    format({ pathname: "/a/b", search: "?c=1", hash: "#d" }),
    "/a/b?c=1#d",
    "relative format",
  );

  // WHATWG URL formatting + options
  try {
    const whatwg = new URL("https://user:pass@example.com:8443/path?a=1#frag");
    same(
      format(whatwg),
      "https://user:pass@example.com:8443/path?a=1#frag",
      "WHATWG URL default format",
    );
    same(
      format(whatwg, { auth: false, fragment: false, search: false }),
      "https://example.com:8443/path",
      "WHATWG URL options format",
    );
    const whatwgV6 = new URL("http://[::1]:8080/p");
    same(
      format(whatwgV6, { unicode: true }),
      "http://[::1]:8080/p",
      "WHATWG URL unicode fallback for IPv6",
    );
  } catch (e) {
    panic("unexpected URL parse error: " + e.message);
  }
});

test("url.resolve handles dot segments, trailing slashes, queries, hashes and cross-origin", () => {
  same(resolve("/one/two/three", "four"), "/one/two/four", "rel path");
  same(resolve("http://example.com/", "/one"), "http://example.com/one", "abs path");
  same(resolve("http://example.com/one", "/two"), "http://example.com/two", "replace abs path");
  same(resolve("http://example.com/one/two", "three"), "http://example.com/one/three", "sibling");
  same(resolve("http://example.com/one/two/", "three"), "http://example.com/one/two/three", "trailing slash child");
  same(resolve("http://example.com/one/two", "../three"), "http://example.com/three", "parent no trailing slash");
  same(resolve("http://example.com/one/two/", "../three"), "http://example.com/one/three", "parent with trailing slash");
  same(resolve("http://example.com/one/two/three", "../../four"), "http://example.com/four", "double parent");
  same(resolve("http://example.com/one/two", "./three"), "http://example.com/one/three", "dot sibling");
  same(resolve("http://example.com/one/two", "."), "http://example.com/one/", "dot dir");
  same(resolve("http://example.com/one/two", ".."), "http://example.com/", "dotdot root");
  same(resolve("http://example.com/one/two/", ".."), "http://example.com/one/", "dotdot parent dir");
  same(resolve("http://example.com/a/b?x=1#h1", "?y=2"), "http://example.com/a/b?y=2", "query replace");
  same(resolve("http://example.com/a/b?x=1#h1", "#h2"), "http://example.com/a/b?x=1#h2", "hash replace");
  same(resolve("http://example.com/a/b?x=1#h1", ""), "http://example.com/a/b?x=1", "empty drops hash");
  same(resolve("http://example.com/a/b", "//other.com/c"), "http://other.com/c", "protocol-relative");
  same(resolve("http://example.com/a/b", "https://other.com/c"), "https://other.com/c", "cross-scheme");
  same(resolve("http://example.com/a/b/c", "../../../../d"), "http://example.com/d", "clamp at root");
  same(resolve("/a/b/c", "../d"), "/a/d", "rooted relative");
  same(resolve("a/b/c", "../d"), "a/d", "unrooted relative");
  same(resolve("http://example.com/a/b", "c/./d/../e"), "http://example.com/a/c/e", "inline dots");
  same(resolve("http://example.com/a/b", "c/d/."), "http://example.com/a/c/d/", "trailing dot");
  same(resolve("http://example.com/a/b", "c/d/.."), "http://example.com/a/c/", "trailing dotdot");
  same(resolve("mailto:user@example.com", "other@example.org"), "mailto:other@example.org", "mailto resolve");
  same(resolve("file:///a/b/c", "../d"), "file:///a/d", "file resolve");
});
