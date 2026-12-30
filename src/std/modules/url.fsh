import { platform } from "std:os";
import { resolve as resolvePath } from "std:path";
import {
  parse as parseQueryString,
  stringify as stringifyQuery,
  type ParsedUrlQuery,
  type ParsedUrlQueryInput,
} from "std:querystring";

// The path made absolute and percent-encoded where a URL's path can't hold it as written, with
// '%', '\', '[', ']', '^', '|', '~' and tabs and newlines encoded too, as Node encodes them. A
// trailing slash stays.
export function pathToFileURL(path: string): URL {
  let resolved = resolvePath(path);
  if (path.endsWith("/") && !resolved.endsWith("/")) resolved = resolved + "/";
  const bytes = new TextEncoder().encode(resolved);
  const hex = "0123456789ABCDEF";
  let out = "file://";
  for (const b of bytes) {
    const c = b as i64;
    if (
      c <= 32 ||
      c >= 127 ||
      c === 34 ||
      c === 35 ||
      c === 37 ||
      c === 60 ||
      c === 62 ||
      c === 63 ||
      c === 91 ||
      c === 92 ||
      c === 93 ||
      c === 94 ||
      c === 96 ||
      (c >= 123 && c <= 126)
    ) {
      out = out + "%" + hex[(c >> 4) as usize] + hex[(c & 15) as usize];
    } else out = out + String.fromCharCode(c as u16);
  }
  try {
    return new URL(out);
  } catch (_e) {
    assert(false, "a file URL built from a path always parses");
    return pathToFileURL("/");
  }
}

// The path a file: URL names, decoded. A host, an encoded '/' or a scheme other than file: is
// refused.
export function fileURLToPath(url: string | URL): string throws TypeError {
  const u = typeof url === "string" ? new URL(url) : url;
  if (u.protocol !== "file:")
    throw new TypeError("The URL must be of scheme file");
  if (u.hostname !== "")
    throw new TypeError(
      'File URL host must be "localhost" or empty on ' + platform(),
    );
  const pathname = u.pathname;
  if (pathname.includes("%2f") || pathname.includes("%2F"))
    throw new TypeError("File URL path must not include encoded / characters");
  const bytes = new TextEncoder().encode(pathname);
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    const high = i + 2 < bytes.length ? hexDigit(bytes[i + 1]) : -1;
    const low = i + 2 < bytes.length ? hexDigit(bytes[i + 2]) : -1;
    if (bytes[i] !== 37) {
      if (bytes[i] === 0)
        throw new TypeError("File URL path must not include NUL bytes");
      out.push(bytes[i]);
      i += 1;
    } else if (high < 0 || low < 0) throw new TypeError("URI malformed");
    else {
      const b = (high * 16 + low) as u8;
      if (b === 0)
        throw new TypeError("File URL path must not include NUL bytes");
      out.push(b);
      i += 3;
    }
  }
  // Bytes that aren't UTF-8 decode to U+FFFD, so they don't encode back to themselves.
  const decoded = new TextDecoder().decode(out);
  const again = new TextEncoder().encode(decoded);
  if (again.length !== out.length) throw new TypeError("URI malformed");
  for (let k: usize = 0; k < out.length; k++)
    if (again[k] !== out[k]) throw new TypeError("URI malformed");
  return decoded;
}

function hexDigit(b: u8): i64 {
  const c = b as i64;
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 65 && c <= 70) return c - 55;
  if (c >= 97 && c <= 102) return c - 87;
  return -1;
}

// A domain as a URL's host holds it, each label outside ASCII as Punycode, or "" when it can't be
// a host.
export function domainToASCII(domain: string): string {
  return __idnToAscii(domain);
}

// A domain with each "xn--" label decoded from Punycode, or "" when it can't be a host.
export function domainToUnicode(domain: string): string {
  return __idnToUnicode(domain);
}

// Legacy Node URL API: Url, parse, format and resolve.

export type UrlQuery = string | ParsedUrlQuery | null;

export class Url {
  protocol: string | null = null;
  slashes: boolean | null = null;
  auth: string | null = null;
  host: string | null = null;
  port: string | null = null;
  hostname: string | null = null;
  hash: string | null = null;
  search: string | null = null;
  query: UrlQuery = null;
  pathname: string | null = null;
  path: string | null = null;
  href: string = "";

  format(): string {
    return formatLegacyUrl(this);
  }

  resolve(relative: string): string {
    return resolve(this.href, relative);
  }
}

export type UrlWithParsedQuery = {
  protocol: string | null;
  slashes: boolean | null;
  auth: string | null;
  host: string | null;
  port: string | null;
  hostname: string | null;
  hash: string | null;
  search: string | null;
  query: ParsedUrlQuery;
  pathname: string | null;
  path: string | null;
  href: string;
};

export type UrlFormatInput = {
  protocol?: string | null;
  slashes?: boolean | null;
  auth?: string | null;
  host?: string | null;
  port?: string | i64 | null;
  hostname?: string | null;
  hash?: string | null;
  search?: string | null;
  query?: string | ParsedUrlQueryInput | null;
  pathname?: string | null;
  path?: string | null;
  href?: string | null;
};

export type UrlObject = UrlFormatInput;

export type FormatOptions = {
  auth?: boolean;
  fragment?: boolean;
  search?: boolean;
  unicode?: boolean;
};

function isSlashedProtocol(proto: string): boolean {
  const lower = proto.toLowerCase();
  return (
    lower === "http:" ||
    lower === "https:" ||
    lower === "ftp:" ||
    lower === "gopher:" ||
    lower === "file:" ||
    lower === "http" ||
    lower === "https" ||
    lower === "ftp" ||
    lower === "gopher" ||
    lower === "file"
  );
}

function isHostlessProtocol(proto: string): boolean {
  const lower = proto.toLowerCase();
  return lower === "javascript:" || lower === "javascript";
}

function trimUrlControls(s: string): string {
  const n = s.length as i64;
  let start: i64 = 0;
  while (start < n) {
    const c = s.charCodeAt(start as usize) as i64;
    if (c <= 32 || c === 0xfeff) start += 1;
    else break;
  }
  let end: i64 = n;
  while (end > start) {
    const c = s.charCodeAt((end - 1) as usize) as i64;
    if (c <= 32 || c === 0xfeff) end -= 1;
    else break;
  }
  return s.slice(start, end);
}

function isAsciiAlpha(c: i64): boolean {
  return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

function isProtoChar(c: i64): boolean {
  return (
    isAsciiAlpha(c) ||
    (c >= 48 && c <= 57) ||
    c === 43 ||
    c === 45 ||
    c === 46
  );
}

// Extracts a leading scheme such as "http:" if present; returns "" otherwise.
function extractProtocol(s: string): string {
  const n = s.length as i64;
  if (n === 0 || !isAsciiAlpha(s.charCodeAt(0) as i64)) return "";
  let i: i64 = 1;
  while (i < n) {
    const c = s.charCodeAt(i as usize) as i64;
    if (c === 58) return s.slice(0, i + 1);
    if (!isProtoChar(c)) return "";
    i += 1;
  }
  return "";
}

// Checks whether a protocol-relative string like "//user@host/path" carries auth before any slash.
function hasProtocolRelativeAuth(rest: string): boolean {
  const n = rest.length as i64;
  if (n < 5) return false;
  if (rest.charCodeAt(0) !== 47 || rest.charCodeAt(1) !== 47) return false;
  let i: i64 = 2;
  let sawUser = false;
  while (i < n) {
    const c = rest.charCodeAt(i as usize) as i64;
    if (c === 47) return false;
    if (c === 64) {
      if (!sawUser) return false;
      // Need at least one non-'/' non-'@' char after '@'
      if (i + 1 >= n) return false;
      const next = rest.charCodeAt((i + 1) as usize) as i64;
      return next !== 47 && next !== 64;
    }
    sawUser = true;
    i += 1;
  }
  return false;
}

// Percent-escapes characters Node's legacy url.parse auto-escapes in path, query and hash.
function autoEscape(str: string): string {
  const hex = "0123456789ABCDEF";
  let out = "";
  const n = str.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const c = str.charCodeAt(i as usize) as i64;
    if (
      c === 9 ||
      c === 10 ||
      c === 13 ||
      c === 32 ||
      c === 34 ||
      c === 39 ||
      c === 60 ||
      c === 62 ||
      c === 92 ||
      c === 94 ||
      c === 96 ||
      c === 123 ||
      c === 124 ||
      c === 125
    ) {
      out += "%" + hex[(c >> 4) as usize] + hex[(c & 15) as usize];
    } else {
      out += str.slice(i, i + 1);
    }
  }
  return out;
}

function decodePercentFallback(str: string): string {
  const bytes = new TextEncoder().encode(str);
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    const high = i + 2 < bytes.length ? hexDigit(bytes[i + 1]) : -1;
    const low = i + 2 < bytes.length ? hexDigit(bytes[i + 2]) : -1;
    if (bytes[i] === 37 && high >= 0 && low >= 0) {
      out.push((high * 16 + low) as u8);
      i += 3;
    } else {
      out.push(bytes[i]);
      i += 1;
    }
  }
  return new TextDecoder().decode(out);
}

function encodeAuth(auth: string): string {
  const hex = "0123456789ABCDEF";
  let out = "";
  let keptColon = false;
  for (const b of new TextEncoder().encode(auth)) {
    const c = b as i64;
    if (c === 58 && !keptColon) {
      keptColon = true;
      out += ":";
      continue;
    }
    const kept =
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c === 33 ||
      (c >= 39 && c <= 42) ||
      c === 45 ||
      c === 46 ||
      c === 95 ||
      c === 126;
    if (kept) {
      out += String.fromCharCode(c as u16);
    } else {
      out += "%" + hex[(c >> 4) as usize] + hex[(c & 15) as usize];
    }
  }
  return out;
}

function stripHostTabsAndNewlines(s: string): string {
  let out = "";
  const n = s.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const c = s.charCodeAt(i as usize) as i64;
    if (c !== 9 && c !== 10 && c !== 13) out += s.slice(i, i + 1);
  }
  return out;
}

function isNonHostChar(c: i64): boolean {
  return (
    c <= 32 ||
    c === 34 ||
    c === 39 ||
    c === 58 ||
    c === 59 ||
    c === 60 ||
    c === 62 ||
    c === 92 ||
    c === 94 ||
    c === 96 ||
    c === 123 ||
    c === 124 ||
    c === 125 ||
    c === 127
  );
}

function hasNonAscii(s: string): boolean {
  const n = s.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    if ((s.charCodeAt(i as usize) as i64) > 127) return true;
  }
  return false;
}

function parseCore(
  urlString: string,
  slashesDenoteHost: boolean,
): { url: Url; rawQuery: string | null } {
  let out = new Url();
  let rest = trimUrlControls(urlString);
  if (rest.length === 0) {
    out.href = "";
    return { url: out, rawQuery: null };
  }

  const rawProto = extractProtocol(rest);
  let lowerProto = "";
  if (rawProto.length > 0) {
    lowerProto = rawProto.toLowerCase();
    out.protocol = lowerProto;
    rest = rest.slice(rawProto.length as i64);
  }

  const slashedProto = lowerProto.length > 0 && isSlashedProtocol(lowerProto);
  const hostless = lowerProto.length > 0 && isHostlessProtocol(lowerProto);

  let slashes = false;
  if (rest.length >= 2) {
    const c0 = rest.charCodeAt(0) as i64;
    const c1 = rest.charCodeAt(1) as i64;
    const twoSlashes =
      (c0 === 47 && c1 === 47) ||
      (slashedProto &&
        (c0 === 47 || c0 === 92) &&
        (c1 === 47 || c1 === 92));
    if (
      twoSlashes &&
      (slashesDenoteHost ||
        lowerProto.length > 0 ||
        hasProtocolRelativeAuth(rest))
    ) {
      slashes = true;
      out.slashes = true;
      rest = rest.slice(2);
    }
  }

  if (!hostless && (slashes || (lowerProto.length > 0 && !slashedProto))) {
    // Find host end: first '/', '?', '#' (or '\' for slashed protocols).
    let hostEnd: i64 = rest.length as i64;
    for (let i: i64 = 0; i < (rest.length as i64); i++) {
      const c = rest.charCodeAt(i as usize) as i64;
      if (c === 47 || c === 63 || c === 35 || (slashedProto && c === 92)) {
        hostEnd = i;
        break;
      }
    }
    let hostPart = rest.slice(0, hostEnd);
    rest = rest.slice(hostEnd);

    // Split auth on the last '@' in hostPart.
    const atIdx = hostPart.lastIndexOf("@");
    if (atIdx >= 0) {
      out.auth = decodePercentFallback(hostPart.slice(0, atIdx));
      hostPart = hostPart.slice(atIdx + 1);
    }

    hostPart = stripHostTabsAndNewlines(hostPart);

    if (hostPart.startsWith("[")) {
      const closeIdx = hostPart.indexOf("]");
      if (closeIdx >= 0) {
        const inner = hostPart.slice(1, closeIdx).toLowerCase();
        const after = hostPart.slice(closeIdx + 1);
        out.hostname = inner;
        if (after.startsWith(":")) {
          const portPart = after.slice(1);
          let allDigits = true;
          for (let i: i64 = 0; i < (portPart.length as i64); i++) {
            const c = portPart.charCodeAt(i as usize) as i64;
            if (c < 48 || c > 57) {
              allDigits = false;
              break;
            }
          }
          if (allDigits) {
            if (portPart.length > 0) {
              out.port = portPart;
              out.host = "[" + inner + "]:" + portPart;
            } else {
              out.host = "[" + inner + "]";
            }
          } else {
            rest = after + rest;
            out.host = "[" + inner + "]";
          }
        } else if (after.length > 0) {
          rest = after + rest;
          out.host = "[" + inner + "]";
        } else {
          out.host = "[" + inner + "]";
        }
      } else {
        // Malformed unclosed IPv6 bracket: degrade safely without panicking.
        const lowered = hostPart.toLowerCase();
        out.hostname = lowered;
        out.host = lowered;
      }
    } else {
      // Extract trailing :digits port if present.
      const lastColon = hostPart.lastIndexOf(":");
      if (lastColon >= 0) {
        const maybePort = hostPart.slice(lastColon + 1);
        let allDigits = true;
        for (let i: i64 = 0; i < (maybePort.length as i64); i++) {
          const c = maybePort.charCodeAt(i as usize) as i64;
          if (c < 48 || c > 57) {
            allDigits = false;
            break;
          }
        }
        if (allDigits) {
          if (maybePort.length > 0) out.port = maybePort;
          hostPart = hostPart.slice(0, lastColon);
        }
      }

      // If any invalid host char remains (such as ':abc' or ':8080'), move it to pathname.
      let badIdx: i64 = -1;
      for (let i: i64 = 0; i < (hostPart.length as i64); i++) {
        if (isNonHostChar(hostPart.charCodeAt(i as usize) as i64)) {
          badIdx = i;
          break;
        }
      }
      if (badIdx >= 0) {
        rest = hostPart.slice(badIdx) + rest;
        hostPart = hostPart.slice(0, badIdx);
      }

      let hostname = hostPart.toLowerCase();
      if (hostname.length > 0 && hasNonAscii(hostname)) {
        const ascii = domainToASCII(hostname);
        if (ascii.length > 0) hostname = ascii;
      }
      out.hostname = hostname;
      out.host = out.port !== null ? hostname + ":" + out.port! : hostname;
    }
  }

  // Extract #hash.
  const hashIdx = rest.indexOf("#");
  if (hashIdx >= 0) {
    out.hash = autoEscape(rest.slice(hashIdx));
    rest = rest.slice(0, hashIdx);
  }

  // Extract ?search and query.
  let rawQuery: string | null = null;
  const queryIdx = rest.indexOf("?");
  if (queryIdx >= 0) {
    const escapedQ = autoEscape(rest.slice(queryIdx + 1));
    out.search = "?" + escapedQ;
    rawQuery = escapedQ;
    rest = rest.slice(0, queryIdx);
  }

  // Pathname.
  if (slashedProto) rest = rest.replaceAll("\\", "/");
  rest = autoEscape(rest);

  const hasNonEmptyHost = out.host !== null && out.host!.length > 0;
  if (rest.length === 0) {
    if (slashedProto && hasNonEmptyHost) out.pathname = "/";
    else out.pathname = null;
  } else {
    if (slashedProto && hasNonEmptyHost && !rest.startsWith("/")) {
      out.pathname = "/" + rest;
    } else {
      out.pathname = rest;
    }
  }

  if (out.pathname !== null || out.search !== null) {
    out.path = (out.pathname ?? "") + (out.search ?? "");
  } else {
    out.path = null;
  }

  out.query = rawQuery;
  out.href = formatLegacyUrl(out);
  return { url: out, rawQuery };
}

// Node's legacy url.parse(urlString, parseQueryString, slashesDenoteHost).
export function parse(
  urlString: string,
  parseQuery: boolean = false,
  slashesDenoteHost: boolean = false,
): Url {
  let { url, rawQuery } = parseCore(urlString, slashesDenoteHost);
  if (parseQuery) {
    url.query = parseQueryString(rawQuery ?? "");
  }
  return url;
}

// Typed helper for url.parse(u, true, slashesDenoteHost) with query narrowed to ParsedUrlQuery.
export function parseWithQuery(
  urlString: string,
  slashesDenoteHost: boolean = false,
): UrlWithParsedQuery {
  const { url, rawQuery } = parseCore(urlString, slashesDenoteHost);
  return {
    protocol: url.protocol,
    slashes: url.slashes,
    auth: url.auth,
    host: url.host,
    port: url.port,
    hostname: url.hostname,
    hash: url.hash,
    search: url.search,
    query: parseQueryString(rawQuery ?? ""),
    pathname: url.pathname,
    path: url.path,
    href: url.href,
  };
}

function formatParts(
  inProtocol: string | null,
  inSlashes: boolean | null,
  inAuth: string | null,
  inHost: string | null,
  inHostname: string | null,
  inPort: string | null,
  inPathname: string | null,
  inSearch: string | null,
  inQueryStr: string | null,
  inHash: string | null,
): string {
  let auth = "";
  if (inAuth !== null && inAuth.length > 0) {
    auth = encodeAuth(inAuth) + "@";
  }

  let protocol = inProtocol ?? "";
  if (protocol.length > 0 && !protocol.endsWith(":")) {
    protocol = protocol + ":";
  }

  let hasHost = false;
  let host = "";
  if (inHost !== null) {
    hasHost = true;
    host = inHost;
  } else if (inHostname !== null) {
    hasHost = true;
    host =
      inHostname.includes(":") &&
      !(inHostname.startsWith("[") && inHostname.endsWith("]"))
        ? "[" + inHostname + "]"
        : inHostname;
    if (inPort !== null && inPort.length > 0) {
      host = host + ":" + inPort;
    }
  }

  let search = "";
  if (inSearch !== null) {
    if (inSearch.length > 0) {
      search = inSearch.startsWith("?") ? inSearch : "?" + inSearch;
    }
  } else if (inQueryStr !== null && inQueryStr.length > 0) {
    search = inQueryStr.startsWith("?") ? inQueryStr : "?" + inQueryStr;
  }

  let pathname = inPathname ?? "";
  const slashedProto = protocol.length > 0 && isSlashedProtocol(protocol);
  const useSlashes =
    inSlashes === true || ((protocol.length === 0 || slashedProto) && hasHost);

  if (useSlashes) {
    if (pathname.length > 0 && !pathname.startsWith("/")) {
      pathname = "/" + pathname;
    }
    host = "//" + auth + host;
  } else if (hasHost) {
    host = auth + host;
  } else if (auth.length > 0) {
    host = auth;
  }

  if (pathname.length > 0) {
    pathname = pathname.replaceAll("?", "%3F").replaceAll("#", "%23");
  }
  if (search.length > 0) {
    search = search.replaceAll("#", "%23");
  }

  let hash = inHash ?? "";
  if (hash.length > 0 && !hash.startsWith("#")) {
    hash = "#" + hash;
  }

  return protocol + host + pathname + search + hash;
}

function queryToString(q: Ref<UrlQuery>): string | null {
  return match (q) {
    case null => null,
    case s: string => s,
    case rec: ParsedUrlQuery => {
      let input: ParsedUrlQueryInput = {};
      for (const [k, v] of Object.entries(rec)) {
        input[k] = v.clone();
      }
      return stringifyQuery(input);
    },
  };
}

function formatLegacyUrl(u: Ref<Url>): string {
  const qStr = u.search !== null ? null : queryToString(u.query);
  return formatParts(
    u.protocol,
    u.slashes,
    u.auth,
    u.host,
    u.hostname,
    u.port,
    u.pathname,
    u.search,
    qStr,
    u.hash,
  );
}

function formatWhatwgUrl(u: Ref<URL>, options?: FormatOptions): string {
  const showAuth = options?.auth ?? true;
  const showFragment = options?.fragment ?? true;
  const showSearch = options?.search ?? true;
  const showUnicode = options?.unicode ?? false;
  if (showAuth && showFragment && showSearch && !showUnicode) {
    return u.href;
  }
  let out = u.protocol;
  const hasAuthority =
    u.host.length > 0 || u.username.length > 0 || u.password.length > 0;
  if (hasAuthority || u.protocol === "file:") {
    out = out + "//";
    if (showAuth && (u.username.length > 0 || u.password.length > 0)) {
      out = out + u.username;
      if (u.password.length > 0) out = out + ":" + u.password;
      out = out + "@";
    }
    let h = u.hostname;
    if (showUnicode && u.hostname.length > 0) {
      const unicodeHost = domainToUnicode(u.hostname);
      if (unicodeHost.length > 0) h = unicodeHost;
    }
    out += h;
    if (u.port.length > 0) out = out + ":" + u.port;
  }
  out = out + u.pathname;
  if (showSearch) out = out + u.search;
  if (showFragment) out = out + u.hash;
  return out;
}

// Node's legacy url.format(urlObject, options?). Accepts a legacy Url, UrlFormatInput or WHATWG URL.
export function format(
  urlObject: Ref<Url | UrlFormatInput | URL>,
  options?: FormatOptions,
): string {
  if (urlObject instanceof URL) {
    return formatWhatwgUrl(urlObject, options);
  }
  if (urlObject instanceof Url) {
    return formatLegacyUrl(urlObject);
  }
  const portVal = urlObject.port;
  const portStr: string | null =
    portVal === undefined
      ? null
      : typeof portVal === "string"
        ? portVal
        : String(portVal);
  let qStr: string | null = null;
  if (urlObject.search === undefined) {
    if (urlObject.query !== undefined) {
      qStr =
        typeof urlObject.query === "string"
          ? urlObject.query
          : stringifyQuery(urlObject.query.clone());
    }
  }
  return formatParts(
    urlObject.protocol ?? null,
    urlObject.slashes ?? null,
    urlObject.auth ?? null,
    urlObject.host ?? null,
    urlObject.hostname ?? null,
    portStr,
    urlObject.pathname ?? null,
    urlObject.search ?? null,
    qStr,
    urlObject.hash ?? null,
  );
}

function normalizeDotSegments(path: string, rooted: boolean): string {
  const parts = path.split("/");
  const lastRaw = parts.length > 0 ? parts[parts.length - 1]! : "";
  const trailingDot = lastRaw === "." || lastRaw === "..";
  let stack: string[] = [];
  for (const seg of parts) {
    if (seg === "" || seg === ".") {
      continue;
    }
    if (seg === "..") {
      if (stack.length > 0 && stack[stack.length - 1]! !== "..") {
        stack.pop();
      } else if (!rooted) {
        stack.push("..");
      }
    } else {
      stack.push(seg);
    }
  }
  const trailingSlash =
    trailingDot || (path.length > 0 && path.endsWith("/"));
  let out = stack.join("/");
  if (rooted) {
    out = "/" + out;
    if (trailingSlash && !out.endsWith("/")) out = out + "/";
  } else {
    if (out.length === 0) {
      out = trailingSlash ? "/" : "";
    } else if (trailingSlash && !out.endsWith("/")) {
      out = out + "/";
    }
  }
  return out;
}

// Node's legacy url.resolve(from, to).
export function resolve(from: string, to: string): string {
  let base = parse(from, false, true);
  let rel = parse(to, false, true);

  // Empty target returns base without hash.
  if (rel.href.length === 0) {
    base.hash = null;
    base.href = formatLegacyUrl(base);
    return base.href;
  }

  // Target with a scheme replaces base (normalizing dot segments if slashed).
  if (rel.protocol !== null) {
    if (
      rel.pathname !== null &&
      (rel.slashes === true || isSlashedProtocol(rel.protocol!))
    ) {
      rel.pathname = normalizeDotSegments(rel.pathname!, true);
    }
    rel.href = formatLegacyUrl(rel);
    return rel.href;
  }

  // Protocol-relative target inherits base.protocol.
  if (rel.slashes === true) {
    rel.protocol = base.protocol;
    if (rel.pathname !== null) {
      rel.pathname = normalizeDotSegments(rel.pathname!, true);
    }
    rel.href = formatLegacyUrl(rel);
    return rel.href;
  }

  // No pathname in target: query-only or hash-only update.
  if (rel.pathname === null) {
    if (rel.search !== null) {
      base.search = rel.search;
      base.query = rel.query;
      base.hash = rel.hash;
    } else if (rel.hash !== null) {
      base.hash = rel.hash;
    } else {
      base.hash = null;
    }
    base.href = formatLegacyUrl(base);
    return base.href;
  }

  // Non-slashed scheme with host and no pathname (e.g. mailto:user@example.com + other@example.org).
  if (
    base.protocol !== null &&
    base.slashes !== true &&
    base.host !== null &&
    base.pathname === null
  ) {
    const targetPath = rel.pathname!;
    const atIdx = targetPath.lastIndexOf("@");
    if (atIdx >= 0) {
      base.auth = decodePercentFallback(targetPath.slice(0, atIdx));
      base.host = targetPath.slice(atIdx + 1);
      base.hostname = base.host;
      base.port = null;
    } else {
      base.auth = null;
      base.host = targetPath;
      base.hostname = targetPath;
      base.port = null;
    }
    base.search = rel.search;
    base.query = rel.query;
    base.hash = rel.hash;
    base.href = formatLegacyUrl(base);
    return base.href;
  }

  const relPath = rel.pathname!;
  const hasAuthority = base.slashes === true || base.host !== null;
  const basePath = base.pathname ?? "";
  const rooted =
    hasAuthority || basePath.startsWith("/") || relPath.startsWith("/");

  let merged = "";
  if (relPath.startsWith("/")) {
    merged = relPath;
  } else {
    const lastSlash = basePath.lastIndexOf("/");
    const dir = lastSlash >= 0 ? basePath.slice(0, lastSlash + 1) : "";
    merged = dir + relPath;
  }

  base.pathname = normalizeDotSegments(merged, rooted);
  base.search = rel.search;
  base.query = rel.query;
  base.hash = rel.hash;
  base.href = formatLegacyUrl(base);
  return base.href;
}

// Global WHATWG URL classes, also exported from node:url.
export { URL, URLSearchParams, URLPattern };
