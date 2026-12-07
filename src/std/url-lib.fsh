
function __urlSpecial(scheme: string): boolean {
  return scheme === "http" || scheme === "https" || scheme === "ws" || scheme === "wss" || scheme === "ftp" || scheme === "file";
}

// Code points as a string.
function __urlString(points: Ref<i64[]>): string {
  let out: u8[] = [];
  for (const c of points) __urlPut(out, c, "none");
  return __urlText(out);
}

// Whether the code points from i start with a Windows drive letter ending there or before a
// '/', '\', '?' or '#'.
function __urlStartsWithDrive(input: Ref<i64[]>, i: i64): boolean {
  const second = __urlAt(input, i + 1);
  if (!__urlAlpha(__urlAt(input, i)) || (second !== 58 && second !== 124)) return false;
  const third = __urlAt(input, i + 2);
  return third === -1 || third === 47 || third === 92 || third === 63 || third === 35;
}

// The URL Standard's basic URL parser, without a state override: a URL record, or the message
// of the TypeError for an input that isn't a URL.
function __urlParse(raw: string, base: __urlRecord | null): __urlRecord | string {
  const failure = "Invalid URL";
  const input = __urlInput(raw);
  const hasBase = base !== null;
  const b = base ?? __urlEmpty();
  let url = __urlEmpty();
  // The parser's states, as the URL Standard names them.
  const SCHEME_START = 0;
  const SCHEME = 1;
  const NO_SCHEME = 2;
  const FILE = 3;
  const SPECIAL_RELATIVE_OR_AUTHORITY = 4;
  const SPECIAL_AUTHORITY_SLASHES = 5;
  const PATH_OR_AUTHORITY = 6;
  const OPAQUE_PATH = 7;
  const FRAGMENT = 8;
  const RELATIVE = 9;
  const SPECIAL_AUTHORITY_IGNORE_SLASHES = 10;
  const AUTHORITY = 11;
  const PATH = 12;
  const RELATIVE_SLASH = 13;
  const QUERY = 14;
  const PATH_START = 17;
  const FILE_SLASH = 18;
  const FILE_HOST = 19;
  let state = SCHEME_START;
  // The code points read for a scheme, authority, host or port.
  let buffer: i64[] = [];
  // What the parser writes, as bytes, made strings at the end: the path segment being read, an
  // opaque path, the query, the fragment, and the user name and password.
  let segment: u8[] = [];
  let opaque: u8[] = [];
  let query: u8[] = [];
  let fragment: u8[] = [];
  let username: u8[] = [];
  let password: u8[] = [];
  let opaqueRead = false;
  let queryRead = false;
  let atSign = false;
  let passwordToken = false;
  let special = false;
  let p: i64 = 0;
  while (true) {
    const c = __urlAt(input, p);
    // '/', or '\' in a special URL, which the parser takes for one.
    const slash = c === 47 || (special && c === 92);
    if (state === SCHEME_START) {
      if (__urlAlpha(c)) {
        buffer.push(c | 32);
        state = SCHEME;
      } else {
        state = NO_SCHEME;
        p--;
      }
    } else if (state === SCHEME) {
      if (__urlAlpha(c) || __urlDigit(c) || c === 43 || c === 45 || c === 46) {
        buffer.push(__urlAlpha(c) ? c | 32 : c);
      } else if (c === 58) {
        url.scheme = __urlString(buffer);
        special = __urlSpecial(url.scheme);
        buffer = [];
        if (url.scheme === "file") state = FILE;
        else if (__urlSpecial(url.scheme) && hasBase && b.scheme === url.scheme) state = SPECIAL_RELATIVE_OR_AUTHORITY;
        else if (__urlSpecial(url.scheme)) state = SPECIAL_AUTHORITY_SLASHES;
        else if (__urlAt(input, p + 1) === 47) {
          state = PATH_OR_AUTHORITY;
          p++;
        } else {
          url.opaque = true;
          opaqueRead = true;
          state = OPAQUE_PATH;
        }
      } else {
        buffer = [];
        state = NO_SCHEME;
        p = -1;
      }
    } else if (state === NO_SCHEME) {
      if (!hasBase || (b.opaque && c !== 35)) return failure;
      if (b.opaque) {
        url.scheme = b.scheme.clone();
      special = __urlSpecial(url.scheme);
        special = __urlSpecial(url.scheme);
        url.path = b.path.clone();
        url.opaque = true;
        url.query = b.query.clone();
        url.hasQuery = b.hasQuery;
        url.hasFragment = true;
        state = FRAGMENT;
      } else {
        state = b.scheme === "file" ? FILE : RELATIVE;
        p--;
      }
    } else if (state === SPECIAL_RELATIVE_OR_AUTHORITY) {
      if (c === 47 && __urlAt(input, p + 1) === 47) {
        state = SPECIAL_AUTHORITY_IGNORE_SLASHES;
        p++;
      } else {
        state = RELATIVE;
        p--;
      }
    } else if (state === PATH_OR_AUTHORITY) {
      if (c === 47) state = AUTHORITY;
      else {
        state = PATH;
        p--;
      }
    } else if (state === RELATIVE) {
      url.scheme = b.scheme.clone();
      special = __urlSpecial(url.scheme);
      if (c === 47 || (__urlSpecial(url.scheme) && c === 92)) state = RELATIVE_SLASH;
      else {
        url.username = b.username.clone();
        url.password = b.password.clone();
        url.host = b.host.clone();
        url.hasHost = b.hasHost;
        url.port = b.port;
        url.path = b.path.clone();
        url.query = b.query.clone();
        url.hasQuery = b.hasQuery;
        if (c === 63) {
          queryRead = true;
          state = QUERY;
        } else if (c === 35) {
          url.hasFragment = true;
          state = FRAGMENT;
        } else if (c !== -1) {
          url.query = "";
          url.hasQuery = false;
          __urlShorten(url);
          state = PATH;
          p--;
        }
      }
    } else if (state === RELATIVE_SLASH) {
      if (special && (c === 47 || c === 92)) state = SPECIAL_AUTHORITY_IGNORE_SLASHES;
      else if (c === 47) state = AUTHORITY;
      else {
        url.username = b.username.clone();
        url.password = b.password.clone();
        url.host = b.host.clone();
        url.hasHost = b.hasHost;
        url.port = b.port;
        state = PATH;
        p--;
      }
    } else if (state === SPECIAL_AUTHORITY_SLASHES) {
      state = SPECIAL_AUTHORITY_IGNORE_SLASHES;
      if (c === 47 && __urlAt(input, p + 1) === 47) p++;
      else p--;
    } else if (state === SPECIAL_AUTHORITY_IGNORE_SLASHES) {
      if (c !== 47 && c !== 92) {
        state = AUTHORITY;
        p--;
      }
    } else if (state === AUTHORITY) {
      if (c === 64) {
        // A second '@' was part of the user info.
        if (atSign) {
          if (passwordToken) __urlPut(password, 64, "userinfo");
          else __urlPut(username, 64, "userinfo");
        }
        atSign = true;
        for (const point of buffer) {
          if (point === 58 && !passwordToken) {
            passwordToken = true;
            continue;
          }
          if (passwordToken) __urlPut(password, point, "userinfo");
          else __urlPut(username, point, "userinfo");
        }
        buffer = [];
      } else if (c === -1 || slash || c === 63 || c === 35) {
        if (atSign && buffer.length === 0) return failure;
        const error = __urlHostPort(buffer, url, special);
        if (error.length > 0) return error;
        buffer = [];
        state = PATH_START;
        p--;
      } else buffer.push(c);
    } else if (state === FILE) {
      url.scheme = "file";
      special = __urlSpecial(url.scheme);
      url.host = "";
      url.hasHost = true;
      if (c === 47 || c === 92) state = FILE_SLASH;
      else if (hasBase && b.scheme === "file") {
        url.host = b.host.clone();
        url.hasHost = b.hasHost;
        url.path = b.path.clone();
        url.query = b.query.clone();
        url.hasQuery = b.hasQuery;
        if (c === 63) {
          queryRead = true;
          state = QUERY;
        } else if (c === 35) {
          url.hasFragment = true;
          state = FRAGMENT;
        } else if (c !== -1) {
          url.query = "";
          url.hasQuery = false;
          if (!__urlStartsWithDrive(input, p)) __urlShorten(url);
          else url.path = [];
          state = PATH;
          p--;
        }
      } else {
        state = PATH;
        p--;
      }
    } else if (state === FILE_SLASH) {
      if (c === 47 || c === 92) state = FILE_HOST;
      else {
        if (hasBase && b.scheme === "file") {
          url.host = b.host.clone();
          url.hasHost = b.hasHost;
          if (!__urlStartsWithDrive(input, p) && b.path.length > 0 && __urlDrive(b.path[0], true)) url.path.push(b.path[0].clone());
        }
        state = PATH;
        p--;
      }
    } else if (state === FILE_HOST) {
      if (c === -1 || c === 47 || c === 92 || c === 63 || c === 35) {
        p--;
        // A drive letter isn't a host: it starts the path.
        if (buffer.length === 2 && __urlAlpha(buffer[0]) && (buffer[1] === 58 || buffer[1] === 124)) {
          for (const d of buffer) segment.push(d as u8);
          buffer = [];
          state = PATH;
        } else if (buffer.length === 0) {
          url.host = "";
          url.hasHost = true;
          state = PATH_START;
        } else {
          const host = __urlHostOf(buffer, true);
          if (host.error.length > 0) return host.error;
          url.host = host.host === "localhost" ? "" : host.host;
          url.hasHost = true;
          buffer = [];
          state = PATH_START;
        }
      } else buffer.push(c);
    } else if (state === PATH_START) {
      if (special) {
        state = PATH;
        if (c !== 47 && c !== 92) p--;
      } else if (c === 63) {
        queryRead = true;
        state = QUERY;
      } else if (c === 35) {
        url.hasFragment = true;
        state = FRAGMENT;
      } else if (c !== -1) {
        state = PATH;
        if (c !== 47) p--;
      }
    } else if (state === PATH) {
      p = __urlReadPath(input, p, url, segment, special);
      segment = [];
      const end = __urlAt(input, p);
      if (end === 63) {
        queryRead = true;
        state = QUERY;
      } else if (end === 35) {
        url.hasFragment = true;
        state = FRAGMENT;
      }
    } else if (state === OPAQUE_PATH) {
      if (c === 63) {
        queryRead = true;
        state = QUERY;
      } else if (c === 35) {
        url.hasFragment = true;
        state = FRAGMENT;
      } else if (c === 32) {
        const next = __urlAt(input, p + 1);
        if (next === 63 || next === 35) __urlPutByte(opaque, 32, true);
        else opaque.push(32);
      } else if (c !== -1) __urlPut(opaque, c, "c0");
    } else if (state === QUERY) {
      if (c === 35) {
        url.hasFragment = true;
        state = FRAGMENT;
      } else if (c !== -1) __urlPut(query, c, special ? "specialQuery" : "query");
    } else if (state === FRAGMENT) {
      if (c !== -1) __urlPut(fragment, c, "fragment");
    }
    if (p >= (input.length as i64)) break;
    p++;
  }
  if (opaqueRead) url.path = [__urlText(opaque)];
  if (queryRead) {
    url.query = __urlText(query);
    url.hasQuery = true;
  }
  url.fragment = __urlText(fragment);
  if (atSign) {
    url.username = __urlText(username);
    url.password = __urlText(password);
  }
  return url;
}

// A request's path: its URL's pathname, with a relative URL read against http://localhost. One
// that isn't a URL has the empty path, which no route matches; the server answers such a
// request 400 before making it.
function __urlRequestPath(url: string): string {
  const base = __urlParse("http://localhost/", null);
  const parsed = __urlParse(url, typeof base === "string" ? null : base);
  return typeof parsed === "string" ? "" : __urlPathText(parsed);
}

// Where an http: or https: URL points, for fetch: its record, or why it can't be fetched.
function __urlFetchTarget(url: string): __urlRecord | string {
  const parsed = __urlParse(url, null);
  if (typeof parsed === "string") return parsed.startsWith("Invalid URL: ") ? parsed.slice(13) : "it isn't a valid URL";
  if (parsed.scheme !== "http" && parsed.scheme !== "https") return "only http: and https: URLs are supported";
  if (parsed.username.length > 0 || parsed.password.length > 0) return "a URL can't hold a user name or password";
  if (parsed.port === 0) return "the port isn't a number from 1 to 65535";
  return parsed;
}

// A URL written out, with the query its params hold now.
function __urlHref(url: Ref<__urlRecord>, query: string | null, fragment: boolean): string {
  let out = url.scheme + ":";
  if (url.hasHost) {
    out = out + "//";
    if (url.username.length > 0 || url.password.length > 0) {
      out = out + url.username;
      if (url.password.length > 0) out = out + ":" + url.password;
      out = out + "@";
    }
    out = out + url.host;
    if (url.port >= 0) out = out + ":" + String(url.port);
  } else if (!url.opaque && url.path.length > 1 && url.path[0].length === 0) out = out + "/.";
  out = out + __urlPathText(url);
  if (query !== null) out = out + "?" + query;
  if (fragment && url.hasFragment) out = out + "#" + url.fragment;
  return out;
}

function __urlOrigin(url: Ref<__urlRecord>): string {
  const s = url.scheme;
  if (s === "blob") {
    const inner = __urlParse(__urlPathText(url), null);
    if (typeof inner === "string" || (inner.scheme !== "http" && inner.scheme !== "https")) return "null";
    return __urlOrigin(inner);
  }
  if (s !== "http" && s !== "https" && s !== "ws" && s !== "wss" && s !== "ftp") return "null";
  return s + "://" + url.host + (url.port >= 0 ? ":" + String(url.port) : "");
}

// A WHATWG URL. Its parts are read through getters. Its query is the one parsed until its
// searchParams change, and then theirs, so a change made there shows in search and href.
class URL {
  private url: __urlRecord;
  readonly searchParams: URLSearchParams;

  constructor(url: string, base?: string | URL) throws TypeError {
    let from: __urlRecord | null = null;
    if (base !== null) {
      if (typeof base === "string") {
        const parsed = __urlParse(base, null);
        if (typeof parsed === "string") throw new TypeError(parsed);
        from = parsed;
      } else from = base.record();
    }
    const parsed = __urlParse(url, from);
    if (typeof parsed === "string") throw new TypeError(parsed);
    const params = new URLSearchParams(parsed.query.clone());
    this.url = parsed;
    this.searchParams = params;
  }

  static parse(url: string, base?: string | URL): URL | null {
    try {
      return new URL(url, base);
    } catch (e) {
      return null;
    }
  }

  static canParse(url: string, base?: string | URL): boolean {
    return URL.parse(url, base) !== null;
  }

  // The query now: none once changed params are empty.
  private query(): string | null {
    if (this.searchParams.__urlChanged.get()) {
      const text = this.searchParams.toString();
      return text.length === 0 ? null : text;
    }
    return this.url.hasQuery ? this.url.query.clone() : null;
  }

  // The record with the query it has now.
  private record(): __urlRecord {
    let r = this.url.clone();
    const q = this.query();
    r.hasQuery = q !== null;
    r.query = q ?? "";
    return r;
  }

  get href(): string { return __urlHref(this.url, this.query(), true); }
  get origin(): string { return __urlOrigin(this.url); }
  get protocol(): string { return this.url.scheme + ":"; }
  get username(): string { return this.url.username; }
  get password(): string { return this.url.password; }
  get host(): string { return this.url.port >= 0 ? this.url.host + ":" + String(this.url.port) : this.url.host; }
  get hostname(): string { return this.url.host; }
  get port(): string { return this.url.port >= 0 ? String(this.url.port) : ""; }
  get pathname(): string { return __urlPathText(this.url); }
  get search(): string {
    const q = this.query();
    if (q === null || q.length === 0) return "";
    return "?" + q;
  }
  get hash(): string { return this.url.fragment.length > 0 ? "#" + this.url.fragment : ""; }

  // The setters follow the URL Standard's: each parses its value as the basic parser does from
  // that part's state with a state override, and a value it refuses leaves the URL as it was.
  // The standard has href throw for one that isn't a URL, but an accessor can't throw.
  set href(value: string) {
    const parsed = __urlParse(value, null);
    if (typeof parsed === "string") return;
    this.searchParams.__urlReset(parsed.query.clone());
    this.url = parsed;
  }

  set protocol(value: string) {
    let points = __urlSetterPoints(value);
    points.push(58);
    if (!__urlAlpha(points[0])) return;
    let scheme: i64[] = [];
    for (const c of points) {
      if (c === 58) break;
      if (!__urlAlpha(c) && !__urlDigit(c) && c !== 43 && c !== 45 && c !== 46) return;
      scheme.push(__urlAlpha(c) ? c | 32 : c);
    }
    const next = __urlString(scheme);
    if (__urlSpecial(next) !== __urlSpecial(this.url.scheme)) return;
    if (next === "file" && (this.url.username.length > 0 || this.url.password.length > 0 || this.url.port >= 0)) return;
    if (this.url.scheme === "file" && this.url.host.length === 0) return;
    if (this.url.port === __urlDefaultPort(next)) this.url.port = -1;
    this.url.scheme = next;
  }

  set username(value: string) {
    if (!this.holdsCredentials()) return;
    this.url.username = __urlEncoded(value, "userinfo");
  }

  set password(value: string) {
    if (!this.holdsCredentials()) return;
    this.url.password = __urlEncoded(value, "userinfo");
  }

  set host(value: string) { this.setHost(value, true); }
  set hostname(value: string) { this.setHost(value, false); }

  set port(value: string) {
    if (!this.holdsCredentials()) return;
    if (value.length === 0) {
      this.url.port = -1;
      return;
    }
    this.setPort(__urlSetterPoints(value), 0);
  }

  set pathname(value: string) {
    if (this.url.opaque) return;
    const special = __urlSpecial(this.url.scheme);
    // With a state override '?' and '#' don't end the path, so they are escaped as the path
    // percent-encode set escapes them.
    let input: i64[] = [];
    for (const c of __urlSetterPoints(value)) {
      if (c === 63 || c === 35) {
        input.push(37);
        input.push(c === 63 ? 51 : 50);
        input.push(c === 63 ? 70 : 51);
      } else input.push(c);
    }
    const path: string[] = [];
    this.url.path = path;
    if (input.length === 0 && !special) {
      if (!this.url.hasHost) this.url.path.push("");
      return;
    }
    const first = __urlAt(input, 0);
    const begun: u8[] = [];
    __urlReadPath(input, first === 47 || (special && first === 92) ? 1 : 0, this.url, begun, special);
  }

  set search(value: string) {
    if (value.length === 0) {
      this.url.query = "";
      this.url.hasQuery = false;
      this.searchParams.__urlReset("");
      return;
    }
    const set = __urlSpecial(this.url.scheme) ? "specialQuery" : "query";
    let out: u8[] = [];
    for (const c of __urlSetterPoints(value.startsWith("?") ? value.slice(1) : value)) __urlPut(out, c, set);
    this.url.query = __urlText(out);
    this.url.hasQuery = true;
    this.searchParams.__urlReset(this.url.query.clone());
  }

  set hash(value: string) {
    if (value.length === 0) {
      this.url.fragment = "";
      this.url.hasFragment = false;
      return;
    }
    let out: u8[] = [];
    for (const c of __urlSetterPoints(value.startsWith("#") ? value.slice(1) : value)) __urlPut(out, c, "fragment");
    this.url.fragment = __urlText(out);
    this.url.hasFragment = true;
  }

  // Whether the URL can have a user name, password and port: a host that isn't empty, outside file.
  private holdsCredentials(): boolean {
    return this.url.hasHost && this.url.host.length > 0 && this.url.scheme !== "file";
  }

  // The host state with a state override, then for host the port state: a host and port set,
  // unless the value is refused before them.
  private setHost(this: Mut<this>, value: string, withPort: boolean) {
    if (this.url.opaque) return;
    const points = __urlSetterPoints(value);
    const special = __urlSpecial(this.url.scheme);
    const file = this.url.scheme === "file";
    const n = points.length as i64;
    let end: i64 = 0;
    let colon = false;
    let brackets = false;
    while (end < n) {
      const c = points[end as usize];
      if (c === 47 || c === 63 || c === 35 || (special && c === 92)) break;
      if (c === 58 && !brackets && !file) {
        colon = true;
        break;
      }
      if (c === 91) brackets = true;
      else if (c === 93) brackets = false;
      end++;
    }
    if (colon && !withPort) return;
    if (end === 0 && !file) {
      if (special || colon) return;
      if (this.url.username.length > 0 || this.url.password.length > 0 || this.url.port >= 0) return;
    }
    const host = __urlHostOf(points.slice(0, end), special);
    if (host.error.length > 0) return;
    this.url.host = file && host.host === "localhost" ? "" : host.host;
    this.url.hasHost = true;
    if (colon) this.setPort(points, end + 1);
  }

  // The port state with a state override over points from start: the digits there, up to the
  // first that isn't one, unless there are none or they pass 65535.
  private setPort(this: Mut<this>, points: Ref<i64[]>, start: i64) {
    let port: i64 = -1;
    for (let i = start; i < (points.length as i64); i++) {
      const d = points[i as usize];
      if (!__urlDigit(d)) break;
      port = (port < 0 ? 0 : port) * 10 + (d - 48);
      if (port > 65535) return;
    }
    if (port >= 0) this.url.port = port === __urlDefaultPort(this.url.scheme) ? -1 : port;
  }

  toString(): string { return this.href; }
  toJSON(): string { return this.href; }

  // A copy with params of its own. The standard makes a URL's href parse back to the same URL.
  clone(): URL {
    return URL.parse(this.href)!;
  }
}

// Appends text as application/x-www-form-urlencoded writes a name or value.
function __urlFormPut(out: Mut<u8[]>, text: string) {
  for (const c of __urlPoints(text)) {
    if (c === 32) out.push(43);
    else __urlPut(out, c, __urlAlpha(c) || __urlDigit(c) || c === 42 || c === 45 || c === 46 || c === 95 ? "none" : "form");
  }
}

// A form-urlencoded name or value read back: '+' as a space, then percent escapes as UTF-8.
function __urlFormDecode(text: string): string {
  const bytes = new TextEncoder().encode(text.replaceAll("+", " "));
  return __urlText(__urlPercentDecode(bytes));
}

// A setter's value as the parser reads it: its tabs and newlines dropped.
function __urlSetterPoints(value: string): i64[] {
  let out: i64[] = [];
  for (const c of __urlPoints(value)) {
    if (c !== 9 && c !== 10 && c !== 13) out.push(c);
  }
  return out;
}

// A string with each code point in a percent-encode set escaped.
function __urlEncoded(value: string, set: string): string {
  let out: u8[] = [];
  for (const c of __urlPoints(value)) __urlPut(out, c, set);
  return __urlText(out);
}

// An application/x-www-form-urlencoded string's names and values, each name then its value.
function __urlFormPairs(text: string): string[] {
  let pairs: string[] = [];
  for (const pair of text.split("&")) {
    if (pair.length === 0) continue;
    const eq = pair.indexOf("=");
    pairs.push(__urlFormDecode(eq >= 0 ? pair.slice(0, eq) : pair));
    pairs.push(eq >= 0 ? __urlFormDecode(pair.slice(eq + 1)) : "");
  }
  return pairs;
}

// Whether a sorts before b by UTF-16 code units, as JavaScript compares strings.
function __urlBefore(a: string, b: string): boolean {
  const n = a.length < b.length ? a.length : b.length;
  for (let i = 0; i < n; i++) {
    const x = a.charCodeAt(i);
    const y = b.charCodeAt(i);
    if (x !== y) return x < y;
  }
  return a.length < b.length;
}

// A URL's query as name and value pairs, or form data on its own. The pairs sit in a Cell, so
// a URL's searchParams change in place while the URL keeps them read-only.
class URLSearchParams {
  // Each name, then its value.
  private pairs: Cell<string[]> = new Cell<string[]>([]);
  // Whether the pairs have changed, which makes them the query of the URL they belong to.
  __urlChanged: Cell<boolean> = new Cell<boolean>(false);

  constructor(init?: string | [string, string][] | URLSearchParams | Record<string, string>) {
    let pairs: string[] = [];
    if (init !== null) {
      if (typeof init === "string") pairs = __urlFormPairs(init.startsWith("?") ? init.slice(1) : init);
      else if (init instanceof URLSearchParams) {
        for (const [name, value] of init.entries()) {
          pairs.push(name);
          pairs.push(value);
        }
      } else if (Array.isArray(init)) {
        for (const [name, value] of init) {
          pairs.push(name);
          pairs.push(value);
        }
      } else {
        for (const [name, value] of Object.entries(init)) {
          pairs.push(name);
          pairs.push(value);
        }
      }
    }
    this.pairs.set(pairs);
  }

  *[Symbol.iterator](): Generator<[string, string]> {
    for (const [name, value] of this.entries()) yield [name, value];
  }

  // Takes the pairs of a query set on the URL these belong to, which stand until they change.
  __urlReset(query: string) {
    this.pairs.set(__urlFormPairs(query));
    this.__urlChanged.set(false);
  }

  get size(): i64 {
    const pairs = this.pairs.replace([]);
    const n = (pairs.length / 2) as i64;
    this.pairs.set(pairs);
    return n;
  }

  append(name: string, value: string) {
    let pairs = this.pairs.replace([]);
    pairs.push(name);
    pairs.push(value);
    this.changed(pairs);
  }

  // Drops every pair with the name, or only those also holding the value given.
  delete(name: string, value?: string) {
    const pairs = this.pairs.replace([]);
    let kept: string[] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name && (value === null || pairs[i + 1] === value)) continue;
      kept.push(pairs[i]);
      kept.push(pairs[i + 1]);
    }
    this.changed(kept);
  }

  get(name: string): string | null {
    const pairs = this.pairs.replace([]);
    let found: string | null = null;
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name) {
        found = pairs[i + 1];
        break;
      }
    }
    this.pairs.set(pairs);
    return found;
  }

  getAll(name: string): string[] {
    const pairs = this.pairs.replace([]);
    let out: string[] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name) out.push(pairs[i + 1]);
    }
    this.pairs.set(pairs);
    return out;
  }

  has(name: string, value?: string): boolean {
    const pairs = this.pairs.replace([]);
    let found = false;
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name && (value === null || pairs[i + 1] === value)) found = true;
    }
    this.pairs.set(pairs);
    return found;
  }

  // The first pair with the name takes the value, and the rest with it go.
  set(name: string, value: string) {
    const pairs = this.pairs.replace([]);
    let kept: string[] = [];
    let found = false;
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] !== name) {
        kept.push(pairs[i]);
        kept.push(pairs[i + 1]);
      } else if (!found) {
        found = true;
        kept.push(name.clone());
        kept.push(value.clone());
      }
    }
    if (!found) {
      kept.push(name);
      kept.push(value);
    }
    this.changed(kept);
  }

  // Orders the pairs by name, by UTF-16 code units, keeping pairs of one name in their order.
  sort() {
    const pairs = this.pairs.replace([]);
    const count = (pairs.length / 2) as i64;
    let order: i64[] = [];
    for (let i: i64 = 0; i < count; i++) {
      let j = i;
      while (j > 0 && __urlBefore(pairs[(2 * i) as usize], pairs[(2 * order[(j - 1) as usize]) as usize])) j--;
      order.splice(j, 0, i);
    }
    let sorted: string[] = [];
    for (const i of order) {
      sorted.push(pairs[(2 * i) as usize]);
      sorted.push(pairs[(2 * i + 1) as usize]);
    }
    this.changed(sorted);
  }

  toString(): string {
    const pairs = this.pairs.replace([]);
    let out: u8[] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (i > 0) out.push(38);
      __urlFormPut(out, pairs[i]);
      out.push(61);
      __urlFormPut(out, pairs[i + 1]);
    }
    this.pairs.set(pairs);
    return __urlText(out);
  }

  // Over the live list, as WHATWG URL iterates: the pairs are back in place while the callback
  // runs, so it reads and changes them, and a pair it appends is visited.
  forEach(callback: (value: string, name: string) => void) {
    for (let i: usize = 0; ; i += 2) {
      const pairs = this.pairs.replace([]);
      if (i + 1 >= pairs.length) {
        this.pairs.set(pairs);
        return;
      }
      const name = pairs[i];
      const value = pairs[i + 1];
      this.pairs.set(pairs);
      callback(value, name);
    }
  }

  entries(): [string, string][] {
    const pairs = this.pairs.replace([]);
    let out: [string, string][] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) out.push([pairs[i], pairs[i + 1]]);
    this.pairs.set(pairs);
    return out;
  }

  keys(): string[] { return this.every(0); }
  values(): string[] { return this.every(1); }

  // Every name, or every value.
  private every(at: usize): string[] {
    const pairs = this.pairs.replace([]);
    let out: string[] = [];
    for (let i: usize = at; i < pairs.length; i += 2) out.push(pairs[i]);
    this.pairs.set(pairs);
    return out;
  }

  // A copy whose pairs change apart from these.
  clone(): URLSearchParams {
    const pairs = this.pairs.replace([]);
    const copy = new URLSearchParams();
    copy.pairs.set(pairs.clone());
    copy.__urlChanged.set(this.__urlChanged.get());
    this.pairs.set(pairs);
    return copy;
  }

  private changed(pairs: string[]) {
    this.pairs.set(pairs);
    this.__urlChanged.set(true);
  }
}
