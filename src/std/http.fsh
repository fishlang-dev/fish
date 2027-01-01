// What a Headers can be made from, as the Fetch standard's HeadersInit: another Headers, name and
// value pairs, or an object of names to values.
type HeadersInit = Headers | [string, string][] | Record<string, string>;

class Headers {
  names: string[] = [];
  __values: string[] = [];

  constructor(init?: HeadersInit) {
    if (init === null) return;
    if (init instanceof Headers) {
      for (let i = 0; i < init.names.length; i++)
        this.append(init.names[i], init.__values[i]);
    } else if (Array.isArray(init)) {
      for (const [name, value] of init) this.append(name, value);
    } else {
      for (const [name, value] of Object.entries(init))
        this.append(name, value);
    }
  }

  get(name: string): string | null {
    const key = name.toLowerCase();
    let found = "";
    let any = false;
    for (let i = 0; i < this.names.length; i++) {
      if (this.names[i] === key) {
        found = any ? found + ", " + this.__values[i] : this.__values[i];
        any = true;
      }
    }
    if (any) return found;
    return null;
  }

  has(name: string): boolean {
    const key = name.toLowerCase();
    for (let i = 0; i < this.names.length; i++) {
      if (this.names[i] === key) return true;
    }
    return false;
  }

  set(this: Mut<this>, name: string, value: string) {
    this.delete(name);
    this.append(name, value);
  }

  append(this: Mut<this>, name: string, value: string) {
    this.names.push(name.toLowerCase());
    this.__values.push(value);
  }

  // In place, from the end, so a name that isn't there costs one pass and copies nothing.
  delete(this: Mut<this>, name: string) {
    const key = name.toLowerCase();
    for (let i = (this.names.length as i64) - 1; i >= 0; i--) {
      if (this.names[i as usize] === key) {
        this.names.splice(i, 1);
        this.__values.splice(i, 1);
      }
    }
  }

  forEach(callback: (value: string, name: string) => void) {
    for (let i = 0; i < this.names.length; i++)
      callback(this.__values[i], this.names[i]);
  }

  // Each Set-Cookie value on its own, in the order they were added, since joining them with commas
  // would break the dates their Expires attributes hold.
  getSetCookie(): string[] {
    let out: string[] = [];
    for (let i = 0; i < this.names.length; i++)
      if (this.names[i] === "set-cookie") out.push(this.__values[i]);
    return out;
  }

  // The pairs as the Fetch standard iterates them: names sorted, each name's values joined with
  // ", " as get gives them, except Set-Cookie's, which stay one pair each.
  // ponytail: sorts and joins on each call, quadratic in the number of headers, which is small.
  *entries(): Generator<[string, string]> {
    let sorted: string[] = [];
    for (const name of this.names)
      if (!sorted.includes(name)) sorted.push(name);
    sorted.sort();
    for (const name of sorted) {
      if (name === "set-cookie") {
        for (const value of this.getSetCookie()) yield [name, value];
      } else {
        yield [name, this.get(name)!];
      }
    }
  }

  *keys(): Generator<string> {
    for (const [name, _value] of this.entries()) yield name;
  }

  *values(): Generator<string> {
    for (const [_name, value] of this.entries()) yield value;
  }

  *[Symbol.iterator](): Generator<[string, string]> {
    yield* this.entries();
  }
}

// A cookie's attributes. maxAge is in seconds and expires a Date or milliseconds
// since the epoch, as Date.now() gives.
type CookieInit = {
  path?: string;
  domain?: string;
  maxAge?: i64;
  expires?: i64 | Date;
  secure?: boolean;
  httpOnly?: boolean;
  sameSite?: "strict" | "lax" | "none";
  partitioned?: boolean;
};

// Cookies by name: read from a Cookie header as RFC 6265 reads one, the
// first of a repeated name kept, and changed by set and delete, each change a Set-Cookie line
// a response sends.
class CookieMap {
  #cookies: Map<string, string> = new Map();
  // The latest Set-Cookie line for each name changed, in the order they were first changed.
  #changed: string[] = [];
  #lines: string[] = [];

  constructor(header?: string) {
    if (header === null) return;
    for (const part of header.split(";")) {
      const eq = part.indexOf("=");
      if (eq < 0) continue;
      const name = part.slice(0, eq).trim();
      if (name.length === 0 || this.#cookies.has(name)) continue;
      let value = part.slice(eq + 1).trim();
      if (value.length >= 2 && value.startsWith('"') && value.endsWith('"'))
        value = value.slice(1, -1);
      const decoded = value.includes("%") ? __urlDecodeStrict(value) : value;
      this.#cookies.set(name, decoded ?? value);
    }
  }

  get(name: string): string | null {
    return this.#cookies.get(name);
  }

  has(name: string): boolean {
    return this.#cookies.has(name);
  }

  get size(): i64 {
    return this.#cookies.size as i64;
  }

  forEach(callback: (value: string, name: string) => void) {
    for (const [name, value] of this.#cookies) callback(value, name);
  }

  // Name and value pairs, names alone and values alone, in the order the cookies were read or set.
  *entries(): Generator<[string, string]> {
    for (const [name, value] of this.#cookies) yield [name, value];
  }

  *keys(): Generator<string> {
    for (const name of this.#cookies.keys()) yield name;
  }

  *values(): Generator<string> {
    for (const value of this.#cookies.values()) yield value;
  }

  *[Symbol.iterator](): Generator<[string, string]> {
    yield* this.entries();
  }

  // Sets a cookie, by default with path '/' and SameSite=Lax. A name must be an HTTP
  // token and a path or domain printable ASCII without ';'; the value is percent-encoded as
  // encodeURIComponent does, so nothing in it can end the cookie or the header.
  set(this: Mut<this>, name: string, value: string, options?: CookieInit) {
    const line = __cookieLine(name, value, options);
    // Deleted first, so a cookie set again comes last.
    this.#cookies.delete(name);
    this.#cookies.set(name, value);
    this.#change(name, line);
  }

  // Removes a cookie, telling the client to drop its copy at the path and domain given.
  delete(
    this: Mut<this>,
    name: string,
    options?: { path?: string; domain?: string },
  ) {
    let path: string | null = null;
    let domain: string | null = null;
    if (options !== null) {
      path = options.path;
      domain = options.domain;
    }
    const line = __cookieLine(name, "", {
      path: path,
      domain: domain,
      expires: 0,
      maxAge: 0,
    });
    this.#cookies.delete(name);
    this.#change(name, line);
  }

  #change(this: Mut<this>, name: string, line: string) {
    for (let i = 0; i < this.#changed.length; i++) {
      if (this.#changed[i] === name) {
        this.#lines[i] = line;
        return;
      }
    }
    this.#changed.push(name);
    this.#lines.push(line);
  }

  // The Set-Cookie header values the changes make, one per cookie.
  toSetCookieHeaders(): string[] {
    return this.#lines.clone();
  }
}

// A cookie a CookieJar holds, as RFC 6265's storage model keeps one: expires in milliseconds since
// the epoch, or 0 for one kept as long as the jar; order counts the cookies stored, so older ones
// are sent first.
type __jarCookie = {
  name: string;
  value: string;
  domain: string;
  hostOnly: boolean;
  path: string;
  secure: boolean;
  expires: i64;
  order: i64;
};

// Cookies kept from the Set-Cookie headers of the responses fetch gets with it as cookieJar, and
// sent back in the Cookie header of each request to a URL they match, as RFC 6265 has a user
// agent do. Its clones share its cookies, so give fetch one: fetch(url, { cookieJar: jar.clone() }).
class CookieJar {
  #held: shared<{ cookies: Lock<__jarCookie[]>; count: Atomic<i64> }>;

  constructor() {
    const none: __jarCookie[] = [];
    this.#held = shared({ cookies: new Lock(none), count: new Atomic(0) });
  }

  clone(): CookieJar {
    let copy = new CookieJar();
    copy.#held = this.#held.clone();
    return copy;
  }

  // Stores the cookie a Set-Cookie header from a response to url sets, replacing one of the same
  // name, domain and path; one already expired removes that cookie. A line RFC 6265 has ignored,
  // or a URL that isn't http: or https:, changes nothing.
  setCookie(line: string, url: string): void {
    const at = __jarUrl(url);
    if (at === null) return;
    const now = Date.now();
    const cookie = __jarParse(
      line,
      at.host.clone(),
      at.path.clone(),
      now,
      this.#held.count.add(1),
    );
    if (cookie === null) return;
    this.#held.cookies.update((all) => {
      let order = cookie.order;
      for (let i = (all.length as i64) - 1; i >= 0; i--) {
        const same =
          all[i as usize].name === cookie.name &&
          all[i as usize].domain === cookie.domain &&
          all[i as usize].path === cookie.path;
        if (same) {
          order = all[i as usize].order;
          all.splice(i, 1);
        }
      }
      if (cookie.expires === 0 || cookie.expires > now)
        all.push({
          name: cookie.name.clone(),
          value: cookie.value.clone(),
          domain: cookie.domain.clone(),
          hostOnly: cookie.hostOnly,
          path: cookie.path.clone(),
          secure: cookie.secure,
          expires: cookie.expires,
          order: order,
        });
    });
  }

  // The Cookie header a request to url sends: the cookies matching its host and path that haven't
  // expired, a Secure one only over https:, longer paths first and then older ones, as RFC 6265
  // orders them; "" when none match.
  getCookieString(url: string): string {
    const at = __jarUrl(url);
    if (at === null) return "";
    const host = at.host.clone();
    const path = at.path.clone();
    const secure = at.secure;
    const now = Date.now();
    let matched = this.#held.cookies.update(
      (all): { length: i64; order: i64; pair: string }[] => {
        for (let i = (all.length as i64) - 1; i >= 0; i--) {
          if (all[i as usize].expires !== 0 && all[i as usize].expires <= now)
            all.splice(i, 1);
        }
        let out: { length: i64; order: i64; pair: string }[] = [];
        for (const c of all) {
          const there = c.hostOnly
            ? host === c.domain
            : __jarDomainMatch(host, c.domain);
          if (there && __jarPathMatch(path, c.path) && (secure || !c.secure))
            out.push({
              length: c.path.length as i64,
              order: c.order,
              pair: c.name + "=" + c.value,
            });
        }
        return out;
      },
    );
    matched.sort((a, b) =>
      a.length !== b.length ? b.length - a.length : a.order - b.order,
    );
    return matched.map((c) => c.pair.clone()).join("; ");
  }

  // Removes every cookie held in the jar.
  clear(): void {
    this.#held.cookies.update((all) => {
      all.splice(0);
    });
  }
}

// The cookie a Set-Cookie line sets for a response from host at path, or null when RFC 6265 has it
// ignored: no name, or a Domain the host isn't within. With no public suffix list, a Domain
// without a dot other than the host itself is refused in its place, so a response can't set a
// cookie for a whole top-level domain.
function __jarParse(
  line: string,
  host: string,
  path: string,
  now: i64,
  order: i64,
): __jarCookie | null {
  const parts = line.split(";");
  const eq = parts[0].indexOf("=");
  if (eq < 0) return null;
  const name = parts[0].slice(0, eq).trim();
  if (name.length === 0) return null;
  let domain = "";
  let cookiePath = "";
  let secure = false;
  let age: i64 | null = null;
  let dated: i64 | null = null;
  for (let i = 1; i < parts.length; i++) {
    const at = parts[i].indexOf("=");
    const key = (at < 0 ? parts[i] : parts[i].slice(0, at))
      .trim()
      .toLowerCase();
    const value = at < 0 ? "" : parts[i].slice(at + 1).trim();
    if (key === "expires") dated = __jarDate(value);
    else if (key === "max-age") {
      const n = Http1.digits(value.startsWith("-") ? value.slice(1) : value);
      if (n >= 0) age = value.startsWith("-") ? 0 : n;
    } else if (key === "domain" && value.length > 0)
      domain = (value.startsWith(".") ? value.slice(1) : value).toLowerCase();
    else if (key === "path") cookiePath = value.startsWith("/") ? value : "";
    else if (key === "secure") secure = true;
  }
  // Max-Age wins over Expires, and a time at or before the epoch has passed already.
  let expires: i64 = 0;
  if (age !== null) expires = age <= 0 ? 1 : now + age * 1000;
  else if (dated !== null) expires = dated <= 0 ? 1 : dated;
  const hostOnly = domain.length === 0;
  if (hostOnly) domain = host;
  else if (
    !__jarDomainMatch(host, domain) ||
    (!domain.includes(".") && domain !== host)
  )
    return null;
  if (cookiePath.length === 0) {
    const slash = path.lastIndexOf("/");
    cookiePath = slash <= 0 ? "/" : path.slice(0, slash);
  }
  return {
    name: name,
    value: parts[0].slice(eq + 1).trim(),
    domain: domain,
    hostOnly: hostOnly,
    path: cookiePath,
    secure: secure,
    expires: expires,
    order: order,
  };
}

// Whether host is domain or a name under it; an IP address is only itself.
function __jarDomainMatch(host: string, domain: string): boolean {
  if (host === domain) return true;
  if (!host.endsWith("." + domain) || host.startsWith("[")) return false;
  const last = host.slice(host.lastIndexOf(".") + 1);
  return Http1.digits(last) < 0;
}

// Whether a request's path is within a cookie's: the same, or below it at a "/".
function __jarPathMatch(path: string, cookie: string): boolean {
  if (path === cookie) return true;
  if (!path.startsWith(cookie)) return false;
  return (
    cookie.endsWith("/") || path.slice(cookie.length as i64).startsWith("/")
  );
}

// The time an Expires attribute names, read as RFC 6265 reads a cookie date: from its tokens, the
// first time of day, day of the month, month name and year found, a two-digit year 70 to 99 in the
// 1900s and below 70 in the 2000s; null when one is missing or out of range.
function __jarDate(text: string): i64 | null {
  let clock: i64[] = [];
  let day: i64 = -1;
  let month: i64 = -1;
  let year: i64 = -1;
  const months = [
    "jan",
    "feb",
    "mar",
    "apr",
    "may",
    "jun",
    "jul",
    "aug",
    "sep",
    "oct",
    "nov",
    "dec",
  ];
  for (const token of __jarTokens(text)) {
    const pieces = token.split(":");
    if (clock.length === 0 && pieces.length === 3) {
      const h = Http1.digits(pieces[0]);
      const m = Http1.digits(pieces[1]);
      const s = Http1.digits(__jarLeadingDigits(pieces[2]));
      if (
        h >= 0 &&
        m >= 0 &&
        s >= 0 &&
        pieces[0].length <= 2 &&
        pieces[1].length <= 2
      ) {
        clock = [h, m, s];
        continue;
      }
    }
    const digits = __jarLeadingDigits(token);
    if (day < 0 && digits.length >= 1 && digits.length <= 2) {
      day = Http1.digits(digits);
      continue;
    }
    if (month < 0 && token.length >= 3) {
      const found = months.indexOf(token.slice(0, 3).toLowerCase());
      if (found >= 0) {
        month = found as i64;
        continue;
      }
    }
    if (year < 0 && digits.length >= 2 && digits.length <= 4)
      year = Http1.digits(digits);
  }
  if (year >= 70 && year <= 99) year += 1900;
  else if (year >= 0 && year <= 69) year += 2000;
  if (
    clock.length === 0 ||
    day < 1 ||
    day > 31 ||
    month < 0 ||
    year < 1601 ||
    clock[0] > 23 ||
    clock[1] > 59 ||
    clock[2] > 59
  )
    return null;
  return Date.UTC(year, month, day, clock[0], clock[1], clock[2]);
}

// A cookie date's tokens: the runs of letters, digits and colons between its delimiters.
function __jarTokens(text: string): string[] {
  let out: string[] = [];
  let current = "";
  for (let i: usize = 0; i < text.length; i++) {
    const c = text.charCodeAt(i) as i64;
    if ((c >= 48 && c <= 58) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122))
      current = current + text.charAt(i as i64);
    else if (current.length > 0) {
      out.push(current);
      current = "";
    }
  }
  if (current.length > 0) out.push(current);
  return out;
}

// The digits a token starts with.
function __jarLeadingDigits(token: string): string {
  let n: usize = 0;
  while (
    n < token.length &&
    (token.charCodeAt(n) as i64) >= 48 &&
    (token.charCodeAt(n) as i64) <= 57
  )
    n++;
  return token.slice(0, n as i64);
}

// A request's cookies, which can be read but not changed: a change goes on the response, through
// res.cookies.
class RequestCookies {
  #cookies: CookieMap;
  constructor(header: string) {
    this.#cookies = new CookieMap(header);
  }
  get(name: string): string | null {
    return this.#cookies.get(name);
  }
  has(name: string): boolean {
    return this.#cookies.has(name);
  }
  get size(): i64 {
    return this.#cookies.size;
  }
  forEach(callback: (value: string, name: string) => void) {
    this.#cookies.forEach(callback);
  }
  *entries(): Generator<[string, string]> {
    yield* this.#cookies.entries();
  }
  *keys(): Generator<string> {
    yield* this.#cookies.keys();
  }
  *values(): Generator<string> {
    yield* this.#cookies.values();
  }
  *[Symbol.iterator](): Generator<[string, string]> {
    yield* this.#cookies.entries();
  }
}

// A Set-Cookie header's value: the cookie, then its attributes in the order Bun writes them.
function __cookieLine(
  name: string,
  value: string,
  options: CookieInit | null,
): string {
  assert(
    Http1.isToken(name),
    "a cookie's name must be an HTTP token, of letters, digits and !#$%&'*+-.^_|~, so '" +
      name +
      "' can't be one",
  );
  let out = new TextEncoder().encode(name + "=");
  for (const c of __urlPoints(value)) {
    const kept =
      __urlAlpha(c) ||
      __urlDigit(c) ||
      c === 33 ||
      (c >= 39 && c <= 42) ||
      c === 45 ||
      c === 46 ||
      c === 95 ||
      c === 126;
    __urlPut(out, c, kept ? "none" : "form");
  }
  let line = new TextDecoder().decode(out);
  let path = "/";
  let sameSite = "Lax";
  if (options !== null) {
    const domain = options.domain;
    if (domain !== null && domain.length > 0)
      line = line + "; Domain=" + __cookieAttribute(name, "domain", domain);
    const p = options.path;
    if (p !== null) path = __cookieAttribute(name, "path", p);
    const s = options.sameSite;
    if (s !== null)
      sameSite = s === "strict" ? "Strict" : s === "none" ? "None" : "Lax";
  }
  if (path.length > 0) line = line + "; Path=" + path;
  if (options !== null) {
    const expires = options.expires;
    if (expires !== null) {
      const ms = expires instanceof Date ? expires.getTime() : expires;
      // An HTTP date has a four-digit year, so 0000-01-01 to 9999-12-31 can be written.
      assert(
        ms >= -62167219200000 && ms <= 253402300799999,
        "cookie '" +
          name +
          "' can't expire at " +
          String(ms) +
          "; give a time within the years 0000 to 9999",
      );
      line = line + "; Expires=" + new Date(ms).toUTCString();
    }
    const maxAge = options.maxAge;
    if (maxAge !== null) line = line + "; Max-Age=" + String(maxAge);
    if (options.secure === true) line = line + "; Secure";
    if (options.httpOnly === true) line = line + "; HttpOnly";
    if (options.partitioned === true) line = line + "; Partitioned";
  }
  return line + "; SameSite=" + sameSite;
}

// A path or domain, which a ';' would end and a control character could break out of the header.
function __cookieAttribute(
  name: string,
  attribute: string,
  value: string,
): string {
  for (let i = 0; i < value.length; i++) {
    const c = value.charCodeAt(i) as i64;
    assert(
      c >= 32 && c < 127 && c !== 59,
      "cookie '" +
        name +
        "' can't have a " +
        attribute +
        " holding ';', a control character or a character outside ASCII",
    );
  }
  return value;
}

// unix is a socket path to send the request over in place of the URL's host and port; tls.ca is
// PEM certificates an https: server's is verified against in place of the system's; tls.cert and
// tls.key are the client's PEM certificate chain and unencrypted key, for mutual TLS; and
// tls.insecure skips verifying the server at all, saying so on stderr.
type RequestInit = {
  method?: string;
  headers?: HeadersInit;
  body?: string | u8[] | ReadableStream<u8[]> | FormData | URLSearchParams;
  signal?: AbortSignal;
  unix?: string;
  tls?: { ca?: string; cert?: string; key?: string; insecure?: boolean };
  keepalive?: boolean;
  redirect?: "follow" | "manual" | "error";
  cookieJar?: CookieJar;
  maxResponseBytes?: i64;
};

// A body given as text or bytes, as the bytes sent.
function __httpBody(body: string | u8[]): u8[] {
  return typeof body === "string" ? new TextEncoder().encode(body) : body;
}

declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// A request's body as the bytes sent. Form data and URL-encoded pairs set the Content-Type the
// Fetch standard gives them when the headers have none.
function __httpRequestBody(
  body: string | u8[] | FormData | URLSearchParams,
  headers: Mut<Headers>,
): u8[] {
  if (body instanceof URLSearchParams) {
    if (!headers.has("content-type"))
      headers.set(
        "content-type",
        "application/x-www-form-urlencoded;charset=UTF-8",
      );
    return new TextEncoder().encode(body.toString());
  }
  if (body instanceof FormData) {
    // A random boundary, as browsers choose one, so no field's bytes can hold it by chance.
    let random: u8[] = new Array(12).fill(0 as u8);
    unsafe {
      fsh_rt_random_fill(mutPtrOf(random[0]), 12);
    }
    let boundary = "----FishFormBoundary";
    const hex = "0123456789abcdef";
    for (const b of random) {
      const high = (b >> 4) as i64;
      const low = (b & 15) as i64;
      boundary = boundary + hex.slice(high, high + 1) + hex.slice(low, low + 1);
    }
    if (!headers.has("content-type"))
      headers.set("content-type", "multipart/form-data; boundary=" + boundary);
    return body.__multipart(boundary);
  }
  return __httpBody(body);
}

// A blob, as the File API's: immutable bytes and their media type.
class Blob {
  type: string;
  #bytes: u8[];

  constructor(parts?: (string | u8[] | Blob)[], options?: { type?: string }) {
    let bytes: u8[] = [];
    if (parts !== null) {
      for (const part of parts) {
        if (typeof part === "string") {
          for (const b of new TextEncoder().encode(part)) bytes.push(b);
        } else if (part instanceof Blob) {
          for (const b of part.#bytes) bytes.push(b);
        } else for (const b of part) bytes.push(b);
      }
    }
    this.type = __blobType(options?.type ?? "");
    this.#bytes = bytes;
  }

  get size(): i64 {
    return this.#bytes.length as i64;
  }

  async bytes(): Promise<u8[]> {
    return this.#bytes.clone();
  }

  // The bytes as UTF-8 text, each malformed sequence as U+FFFD.
  async text(): Promise<string> {
    return new TextDecoder().decode(this.#bytes);
  }

  // The bytes from start up to end, each counted from the end when negative and kept within the
  // size, typed contentType or "".
  slice(start?: i64, end?: i64, contentType?: string): Blob {
    const size = this.#bytes.length as i64;
    const from = __blobAt(start ?? 0, size);
    const to = __blobAt(end ?? size, size);
    let out = new Blob([], { type: contentType ?? "" });
    for (let i = from; i < to; i++) out.#bytes.push(this.#bytes[i as usize]);
    return out;
  }

  clone(): Blob {
    let copy = new Blob([], { type: this.type });
    copy.#bytes = this.#bytes.clone();
    return copy;
  }
}

// A Blob's type as the File API keeps one: lower case, or "" when it holds a character outside
// U+0020 to U+007E.
function __blobType(type: string): string {
  for (let i = 0; i < type.length; i++) {
    const c = type.charCodeAt(i);
    if (c < 0x20 || c > 0x7e) return "";
  }
  return type.toLowerCase();
}

function __blobAt(at: i64, size: i64): i64 {
  if (at < 0) return Math.max(size + at, 0);
  return Math.min(at, size);
}

// A file, as the File API's: its name, its media type in lower case, and its bytes.
class File {
  name: string;
  type: string;
  #bytes: u8[];

  constructor(
    parts: (string | u8[])[],
    name: string,
    options?: { type?: string },
  ) {
    let bytes: u8[] = [];
    for (const part of parts) {
      if (typeof part === "string") {
        for (const b of new TextEncoder().encode(part)) bytes.push(b);
      } else for (const b of part) bytes.push(b);
    }
    let type = "";
    if (options !== null) {
      const given = options.type;
      if (given !== null) type = given.toLowerCase();
    }
    this.name = name;
    this.type = type;
    this.#bytes = bytes;
  }

  get size(): i64 {
    return this.#bytes.length as i64;
  }

  async bytes(): Promise<u8[]> {
    return this.#bytes.clone();
  }

  __bytes(this: Ref<this>): Ref<u8[]> {
    return this.#bytes;
  }

  // The bytes as UTF-8 text, each malformed sequence as U+FFFD.
  async text(): Promise<string> {
    return new TextDecoder().decode(this.#bytes);
  }

  clone(): File {
    let copy = new File([], this.name, { type: this.type });
    copy.#bytes = this.#bytes.clone();
    return copy;
  }
}

type FormDataEntryValue = string | File;

// A form's fields in the order they came, as the Fetch standard's FormData: each a name and a
// string or a File, a name appearing any number of times.
class FormData {
  #names: string[] = [];
  #values: FormDataEntryValue[] = [];

  append(this: Mut<this>, name: string, value: FormDataEntryValue) {
    this.#names.push(name);
    this.#values.push(value);
  }

  // The first value with the name, or null.
  get(name: string): FormDataEntryValue | null {
    for (let i: usize = 0; i < this.#names.length; i++) {
      if (this.#names[i] === name) return __formValue(this.#values[i]);
    }
    return null;
  }

  getAll(name: string): FormDataEntryValue[] {
    let out: FormDataEntryValue[] = [];
    for (let i: usize = 0; i < this.#names.length; i++) {
      if (this.#names[i] === name) out.push(__formValue(this.#values[i]));
    }
    return out;
  }

  has(name: string): boolean {
    return this.#names.includes(name);
  }

  *entries(): Generator<[string, FormDataEntryValue]> {
    for (let i: usize = 0; i < this.#names.length; i++)
      yield [this.#names[i], __formValue(this.#values[i])];
  }

  *[Symbol.iterator](): Generator<[string, FormDataEntryValue]> {
    for (const entry of this.entries()) yield entry;
  }

  // The fields as a multipart/form-data body between the boundary's delimiters.
  __multipart(this: Ref<this>, boundary: string): u8[] {
    let out: u8[] = [];
    for (let i: usize = 0; i < this.#names.length; i++)
      __formPart(out, boundary, this.#names[i], this.#values[i]);
    __formPush(out, "--" + boundary + "--\r\n");
    return out;
  }
}

// One field of a multipart/form-data body, as the HTML standard encodes it and undici writes it:
// the name and a filename with line breaks and quotes escaped, a string's line breaks as CR LF,
// and a file's type, application/octet-stream when it has none.
function __formPart(
  out: Mut<u8[]>,
  boundary: string,
  name: string,
  value: Ref<FormDataEntryValue>,
) {
  const head =
    "--" +
    boundary +
    '\r\nContent-Disposition: form-data; name="' +
    __formEscape(name) +
    '"';
  if (typeof value === "string") {
    __formPush(
      out,
      head +
        "\r\n\r\n" +
        value
          .replaceAll("\r\n", "\n")
          .replaceAll("\r", "\n")
          .replaceAll("\n", "\r\n") +
        "\r\n",
    );
    return;
  }
  const type = value.type.length > 0 ? value.type : "application/octet-stream";
  __formPush(
    out,
    head +
      '; filename="' +
      __formEscape(value.name) +
      '"\r\nContent-Type: ' +
      type +
      "\r\n\r\n",
  );
  for (const b of value.__bytes()) out.push(b);
  __formPush(out, "\r\n");
}

function __formEscape(name: string): string {
  return name
    .replaceAll("\n", "%0A")
    .replaceAll("\r", "%0D")
    .replaceAll('"', "%22");
}

function __formPush(out: Mut<u8[]>, text: string) {
  for (const b of new TextEncoder().encode(text)) out.push(b);
}

function __formValue(value: Ref<FormDataEntryValue>): FormDataEntryValue {
  if (typeof value === "string") return value;
  return value.clone();
}

// A field of req.query<T>()'s type: its name, the text it reads ("string", "integer", "float" or
// "boolean"), whether it takes every value of a repeated key, and whether it may be left out.
type __QueryField = {
  name: string;
  kind: string;
  many: boolean;
  empty: boolean;
};

// The fields of T as req.query<T>() reads them; comptime answers each call while compiling.
function __queryFields<T>(): __QueryField[] {
  assert(false, "__queryFields runs only while compiling");
  return [];
}

// One query value as the JSON its field's kind reads, or a TypeError naming the parameter.
function __queryValue(
  name: string,
  kind: string,
  value: string,
): string throws TypeError {
  if (kind === "string") return JSON.stringify(value);
  let ok = false;
  let json = value;
  let expected = "";
  if (kind === "boolean") {
    ok = value === "true" || value === "false";
    expected = "true or false";
  } else if (kind === "integer") {
    const m = /^([+-]?)0*([0-9]+)$/.exec(value);
    if (m !== null) {
      ok = true;
      json = (m[1] === "-" ? "-" : "") + m[2]!;
    }
    expected = "an integer";
  } else {
    const n = value.trim() === "" ? null : Number(value);
    if (n !== null && Number.isFinite(n!)) {
      ok = true;
      json = JSON.stringify(n!);
    }
    expected = "a number";
  }
  if (!ok)
    throw new TypeError(
      "query parameter '" +
        name +
        "': expected " +
        expected +
        ", got " +
        JSON.stringify(value),
    );
  return json;
}

// A URL's query read into a JSON object of the fields, each from the parameter of its name: an
// array from every value, anything else from the first; one left out is null, or [] for an array,
// when its field allows, and otherwise a TypeError.
function __queryJson(
  url: string,
  fields: Ref<__QueryField[]>,
): string throws TypeError {
  let end = url.indexOf("#");
  if (end < 0) end = url.length as i64;
  const at = url.indexOf("?");
  const params = new URLSearchParams(
    at < 0 || at > end ? "" : url.slice(at + 1, end),
  );
  let parts: string[] = [];
  for (const f of fields) {
    const given = params.getAll(f.name);
    let value = "";
    if (f.many) {
      let items: string[] = [];
      for (const g of given) items.push(__queryValue(f.name, f.kind, g));
      value =
        given.length === 0 && f.empty ? "null" : "[" + items.join(",") + "]";
    } else if (given.length > 0) value = __queryValue(f.name, f.kind, given[0]);
    else if (f.empty) value = "null";
    else throw new TypeError("query parameter '" + f.name + "' is missing");
    parts.push(JSON.stringify(f.name) + ":" + value);
  }
  return "{" + parts.join(",") + "}";
}

// A body as form data, as the Fetch standard's formData() reads one: URL-encoded pairs, or a
// multipart/form-data body's parts, a part naming a filename becoming a File and any other its
// UTF-8 text. Any other content type, or a malformed body, is a TypeError.
// ponytail: the delimiter is found by a byte-at-a-time search; a body of hundreds of megabytes
// would want a two-way search.
function __urlFormData(text: Ref<string>): FormData {
  let form = new FormData();
  const pairs = __urlFormPairs(text);
  for (let i: usize = 0; i + 1 < pairs.length; i += 2)
    form.append(pairs[i], pairs[i + 1]);
  return form;
}

function __formData(type: string, body: Ref<u8[]>): FormData throws TypeError {
  const essence = type.split(";")[0].trim().toLowerCase();
  if (essence === "application/x-www-form-urlencoded")
    return __urlFormData(new TextDecoder().decode(body));
  let form = new FormData();
  if (essence !== "multipart/form-data")
    throw new TypeError(
      "formData() reads an application/x-www-form-urlencoded or multipart/form-data body, but the content type is " +
        (essence.length > 0 ? "'" + essence + "'" : "missing"),
    );
  const boundary = __formParam(type, "boundary");
  if (boundary === null || boundary.length === 0 || boundary.length > 70)
    throw new TypeError(
      "a multipart/form-data body needs a boundary of 1 to 70 characters in its content type",
    );
  const delimiter = new TextEncoder().encode("\r\n--" + boundary);
  // The first delimiter may open the body, with no line break before it.
  let at = __formFind(body, delimiter, 0, 2);
  if (at < 0)
    throw new TypeError(
      "the multipart/form-data body has no part delimited by its boundary",
    );
  at += (delimiter.length as i64) - 2;
  while (true) {
    if (__formAt(body, at) === 45 && __formAt(body, at + 1) === 45) return form;
    if (__formAt(body, at) !== 13 || __formAt(body, at + 1) !== 10)
      throw new TypeError(
        "a multipart/form-data delimiter isn't followed by a line break",
      );
    at += 2;
    const end = Http1.headEnd(body, at);
    if (end < 0)
      throw new TypeError("a multipart/form-data part's headers don't end");
    let disposition: string | null = null;
    let partType = "text/plain";
    for (const line of new TextDecoder()
      .decode(Http1.take(body, at, end))
      .split("\r\n")) {
      const colon = line.indexOf(":");
      if (colon < 0) continue;
      const name = line.slice(0, colon).trim().toLowerCase();
      const value = line.slice(colon + 1).trim();
      if (name === "content-disposition") disposition = value;
      else if (name === "content-type") partType = value;
    }
    const next = __formFind(body, delimiter, end + 4, 0);
    if (next < 0)
      throw new TypeError(
        "a multipart/form-data part isn't closed by the boundary",
      );
    const content = Http1.take(body, end + 4, next);
    if (
      disposition === null ||
      disposition.split(";")[0].trim().toLowerCase() !== "form-data"
    )
      throw new TypeError(
        "a multipart/form-data part has no Content-Disposition: form-data header",
      );
    const field = __formParam(disposition, "name");
    if (field === null)
      throw new TypeError(
        "a multipart/form-data part's Content-Disposition has no name",
      );
    const filename = __formParam(disposition, "filename");
    if (filename !== null)
      form.append(field, new File([content], filename, { type: partType }));
    else form.append(field, new TextDecoder().decode(content));
    at = next + (delimiter.length as i64);
  }
}

// The byte at i, or -1 past the end.
function __formAt(bytes: Ref<u8[]>, i: i64): i64 {
  return i >= 0 && i < (bytes.length as i64) ? (bytes[i as usize] as i64) : -1;
}

// Where needle's bytes past skip first appear in bytes from from on, or -1.
function __formFind(
  bytes: Ref<u8[]>,
  needle: Ref<u8[]>,
  from: i64,
  skip: i64,
): i64 {
  const n = bytes.length as i64;
  const m = (needle.length as i64) - skip;
  for (let i = from; i + m <= n; i++) {
    let j: i64 = 0;
    while (j < m && bytes[(i + j) as usize] === needle[(skip + j) as usize])
      j++;
    if (j === m) return i;
  }
  return -1;
}

// A header's parameter after its first ';', as in 'form-data; name="a"', its quotes taken off,
// or null when it has none. A quoted value runs to the next quote, as the Fetch standard reads
// one: browsers write a quote inside it as %22.
function __formParam(header: string, wanted: string): string | null {
  const n = header.length as i64;
  let i = header.indexOf(";") as i64;
  if (i < 0) return null;
  while (i < n) {
    i++;
    let eq = i;
    while (
      eq < n &&
      header.charCodeAt(eq as usize) !== 61 &&
      header.charCodeAt(eq as usize) !== 59
    )
      eq++;
    const name = header.slice(i, eq).trim().toLowerCase();
    let value = "";
    i = eq;
    if (i < n && header.charCodeAt(i as usize) === 61) {
      i++;
      while (i < n && header.charCodeAt(i as usize) === 32) i++;
      if (i < n && header.charCodeAt(i as usize) === 34) {
        let close = header.indexOf('"', i + 1) as i64;
        if (close < 0) close = n;
        value = header.slice(i + 1, close);
        i = close + 1;
        while (i < n && header.charCodeAt(i as usize) !== 59) i++;
      } else {
        let end = i;
        while (end < n && header.charCodeAt(end as usize) !== 59) end++;
        value = header.slice(i, end).trim();
        i = end;
      }
    }
    if (name === wanted) return value;
  }
  return null;
}

type __SessionState = {
  id: string;
  values: Map<string, string>;
  open: boolean;
  changed: boolean;
  destroyed: boolean;
  spare: string;
};

// A request's session: string values by name, which std:session's session middleware loads before
// the route runs and saves after. Copies share one session, so the middleware sees what the route
// changed on the request it was handed.
class Session {
  #state: shared<{ s: Lock<__SessionState> }> = shared({
    s: new Lock<__SessionState>({
      id: "",
      values: new Map<string, string>(),
      open: false,
      changed: false,
      destroyed: false,
      spare: "",
    }),
  });

  // An open session under id, and the ID regenerate() moves it to.
  static __open(
    id: string,
    values: Map<string, string>,
    spare: string,
  ): Session {
    let s = new Session();
    s.#state.s.update((st) => {
      st.id = id;
      st.values = values;
      st.open = true;
      st.spare = spare;
    });
    return s;
  }

  // What the route left: the ID, the values, and whether it changed or destroyed them.
  __close(this: Ref<this>): {
    id: string;
    values: Map<string, string>;
    changed: boolean;
    destroyed: boolean;
  } {
    return this.#state.s.update((st) => ({
      id: st.id.clone(),
      values: st.values.clone(),
      changed: st.changed,
      destroyed: st.destroyed,
    }));
  }

  clone(): Session {
    let s = new Session();
    s.#state = this.#state.clone();
    return s;
  }

  private static opened(st: Ref<__SessionState>) {
    assert(
      st.open,
      "req.session needs std:session's session() middleware on the Router",
    );
  }

  get id(): string {
    return this.#state.s.update((st) => {
      Session.opened(st);
      return st.id.clone();
    });
  }

  get(name: string): string | null {
    return this.#state.s.update((st) => {
      Session.opened(st);
      return st.values.get(name);
    });
  }

  has(name: string): boolean {
    return this.#state.s.update((st) => {
      Session.opened(st);
      return st.values.has(name);
    });
  }

  set(name: string, value: string) {
    this.#state.s.update((st) => {
      Session.opened(st);
      st.values.set(name, value);
      st.changed = true;
    });
  }

  delete(name: string) {
    this.#state.s.update((st) => {
      Session.opened(st);
      if (st.values.delete(name)) st.changed = true;
    });
  }

  // Moves the session to a new ID with no values, as after signing in, so an ID an attacker
  // planted before it is worth nothing after.
  regenerate() {
    this.#state.s.update((st) => {
      Session.opened(st);
      st.id = st.spare.clone();
      st.values = new Map<string, string>();
      st.changed = true;
    });
  }

  // Removes the session from the store and its cookie from the client.
  destroy() {
    this.#state.s.update((st) => {
      Session.opened(st);
      st.values = new Map<string, string>();
      st.destroyed = true;
    });
  }
}

class Request {
  method: string;
  url: string;
  path: string;
  headers: Headers;
  // The body's bytes; read through body, text(), bytes() or json().
  #body: u8[];
  // A body given as a stream, at most one, read into #body when the request is sent or read. The
  // stream's generator is held rather than the stream, since a class field naming a ReadableStream
  // instance makes it before its type parameter is bound. Shared with the copy fetch sends, and
  // once the request is cloned, the bytes read are kept in read. taken is 1 once body handed the
  // stream out.
  #bytes: shared<{
    s: Lock<Dyn<AsyncGenerator<u8[]>>[]>;
    read: Lock<u8[][]>;
    cloned: Atomic<i64>;
    taken: Atomic<i64>;
  }>;
  // What a body given as a stream comes from.
  #origin: __streamOrigin = { failed: [], ready: false };
  // 1 once the body is read; shared with the stream body hands out, which sets it on its first pull.
  #used: shared<__bodyUse> = shared<__bodyUse>({ n: new Atomic(0) });
  signal: AbortSignal;
  // The :params a Router's route took from the path, as name then value.
  params: string[] = [];
  // The client's address as serve saw it: the peer's, or with trustProxy the one X-Forwarded-For
  // names past the trusted proxies; "" for a request made in the program or over a unix socket.
  remoteAddr: string = "";
  // The verified client certificate presented during the TLS handshake, or null when none was
  // presented or the connection is plain HTTP.
  clientCertificate: ClientCertificate | null = null;
  // What fetch does with a redirect: follows it, returns it, or fails.
  redirect: "follow" | "manual" | "error" = "follow";
  // The session std:session's session middleware opened for the request.
  session: Session = new Session();
  // The user an auth middleware put on the request, as JSON, so it reads back as whatever type
  // the middleware's verifier gave; "" for none.
  #user: string = "";
  // The CSP nonce std:security's securityHeaders({ nonce: true }) generated for the request;
  // "" for none.
  #cspNonce: string = "";
  // The validation error cap and custom response hook attached by Router.dispatch.
  #validationLimit: i64 = 50;
  #validationHook: ValidationErrorHandler[];

  // Given a Request in place of init, the new one takes its method, headers, body, signal and
  // redirect, as the Fetch standard's does.
  constructor(url: string, init?: RequestInit | Request) {
    this.url = url;
    this.path = __urlRequestPath(url);
    let method = "GET";
    let headers = new Headers();
    let signal = new AbortController().signal;
    let bytes: u8[] = [];
    let streams: Dyn<AsyncGenerator<u8[]>>[] = [];
    let origin: __streamOrigin = { failed: [], ready: false };
    let redirect: "follow" | "manual" | "error" = "follow";
    let given: Request | null = null;
    if (init instanceof Request) given = init;
    else if (init !== null) {
      const m = init.method;
      if (m !== null) method = m.toUpperCase();
      const h = init.headers;
      if (h instanceof Headers) headers = h;
      else if (h !== null) headers = new Headers(h);
      const b = init.body;
      if (b instanceof ReadableStream) {
        origin = b.__origin();
        streams.push(b.__values());
      } else if (b !== null) bytes = __httpRequestBody(b, headers);
      const s = init.signal;
      if (s !== null) signal = s;
      const r = init.redirect;
      if (r !== null) redirect = r;
    }
    this.method = method;
    this.redirect = redirect;
    this.headers = headers;
    this.#body = bytes;
    const read: u8[][] = [];
    this.#bytes = shared({
      s: new Lock(streams),
      read: new Lock(read),
      cloned: new Atomic(0),
      taken: new Atomic(0),
    });
    this.signal = signal;
    this.#origin = origin;
    const validationHook: ValidationErrorHandler[] = [];
    this.#validationHook = validationHook;
    if (given !== null) this.__take(given);
  }

  // Another request's method, headers, signal, redirect and, when it has one, body.
  __take(this: Mut<this>, from: Request) {
    assert(
      !from.__spent(),
      "this Request's body has been read or taken, so another request can't send it; clone the request first",
    );
    if (from.__streaming() || from.#body.length > 0 || from.kept() !== null) {
      this.#body = from.#body;
      this.#bytes = from.#bytes;
      this.#origin = from.#origin;
      this.#used = shared<__bodyUse>({ n: new Atomic(0) });
    }
    this.method = from.method;
    this.headers = from.headers;
    this.signal = from.signal;
    this.redirect = from.redirect;
  }

  // Whether the body was a stream that is gone: read to its end, or handed out by body.
  __spent(this: Ref<this>): boolean {
    if (this.__streaming() || this.#body.length > 0) return false;
    if (this.#used.n.load() === 0 && this.#bytes.taken.load() === 0)
      return false;
    return this.kept() === null;
  }

  // A copy of the request, as it is now: its path as a middleware may have rewritten it, its
  // :params, and a body each copy can read in full. A streamed body is teed, as Fetch does.
  clone(): Request {
    let copy = this.__sharing();
    const given = this.#bytes.s.update((s) => s.pop());
    if (given === null) return copy;
    // A stream made here has no reader yet, so tee doesn't throw.
    try {
      const [kept, other] = ReadableStream.__of(
        __streamDyn(given),
        this.#origin.clone(),
      ).tee();
      const chunks = kept.__values();
      this.#bytes.s.update((s) => {
        s.push(chunks);
      });
      copy.__ownBytes(other);
    } catch (_e) {}
    return copy;
  }

  // A cloned request's own branch of the body the two had as one stream.
  private __ownBytes(this: Mut<this>, body: ReadableStream<u8[]>) {
    this.#origin = body.__origin();
    const streams: Dyn<AsyncGenerator<u8[]>>[] = [body.__values()];
    const read: u8[][] = [];
    this.#bytes = shared({
      s: new Lock(streams),
      read: new Lock(read),
      cloned: new Atomic(1),
      taken: new Atomic(0),
    });
  }

  // A copy whose streamed body is this request's own, for whichever of the two reads it first, as
  // fetch sends it: teeing it would hold all of an upload for the other.
  __sharing(): Request {
    this.#bytes.cloned.store(1);
    let copy = new Request(this.url, {
      method: this.method,
      headers: this.headers.clone(),
      signal: this.signal.clone(),
    });
    copy.path = this.path;
    copy.params = this.params.clone();
    copy.remoteAddr = this.remoteAddr;
    copy.clientCertificate =
      this.clientCertificate !== null ? this.clientCertificate.clone() : null;
    copy.redirect = this.redirect;
    copy.session = this.session.clone();
    copy.#user = this.#user.clone();
    copy.#cspNonce = this.#cspNonce.clone();
    copy.#validationLimit = this.#validationLimit;
    copy.#validationHook = this.#validationHook.map((h) => h.clone());
    copy.#body = this.#body.clone();
    copy.#bytes = this.#bytes.clone();
    copy.#origin = this.#origin.clone();
    return copy;
  }

  // The bytes a copy of this request read from the stream they share, or null.
  private kept(this: Ref<this>): u8[] | null {
    return this.#bytes.read.update((r) => (r.length > 0 ? r[0].clone() : null));
  }

  // Keeps a streamed body's bytes for the other copies, when there are any.
  private keep(this: Ref<this>, bytes: Ref<u8[]>) {
    if (this.#bytes.cloned.load() === 0) return;
    const held = bytes.clone();
    this.#bytes.read.update((r) => {
      r.push(held);
    });
  }

  __setBody(
    this: Mut<this>,
    body: string | u8[] | ReadableStream<u8[]> | FormData | URLSearchParams,
  ) {
    this.#used = shared<__bodyUse>({ n: new Atomic(0) });
    if (body instanceof ReadableStream) {
      this.#body = [];
      this.#origin = body.__origin();
      const chunks = body.__values();
      this.#bytes.s.update((s) => {
        while (s.length > 0) s.pop();
        s.push(chunks);
      });
    } else {
      this.#body = __httpRequestBody(body, this.headers);
      this.#origin = { failed: [], ready: false };
    }
  }

  __bytes(this: Ref<this>): Ref<u8[]> {
    return this.#body;
  }

  __origin(): __streamOrigin {
    return this.#origin.clone();
  }

  // Whether the body is a stream nothing has read, which fetch sends chunked as it comes.
  __streaming(this: Ref<this>): boolean {
    return this.#bytes.s.update((s) => s.length > 0);
  }

  // A body given as a stream, read to its end into the bytes, as fetch sends it with a length.
  async __drain(this: Mut<this>) {
    const given = this.#bytes.s.update((s) => s.pop());
    if (given === null) {
      const kept = this.kept();
      if (kept !== null) this.#body = kept;
      return;
    }
    const bytes =
      (await __streamBytes(ReadableStream.from(__streamDyn(given)))) ?? [];
    this.keep(bytes);
    this.#body = bytes;
  }

  // The body as a stream of bytes, or null when there is none.
  get body(): ReadableStream<u8[]> | null {
    const given = this.#bytes.s.update((s) => s.pop());
    if (given !== null) {
      this.#bytes.taken.store(1);
      return ReadableStream.__of(
        __streamUsed(given, this.#used.clone()),
        this.#origin.clone(),
      );
    }
    if (this.#body.length === 0 && __streamBroken(this.#origin) === null)
      return null;
    return ReadableStream.__of(
      __streamUsed(__streamOnce(this.#body.clone()), this.#used.clone()),
      this.#origin.clone(),
    );
  }

  // Whether the body has been read, through text(), bytes(), json() and the like, or a chunk of
  // body; false when there is none.
  get bodyUsed(): boolean {
    return this.#used.n.load() === 1;
  }

  // The body as UTF-8 text, each malformed sequence as U+FFFD.
  async text(): Promise<string> {
    const bytes = await this.bytes();
    return new TextDecoder().decode(bytes);
  }

  // The body's bytes as they were sent; a streamed one's read to its end, once.
  async bytes(): Promise<u8[]> {
    const given = this.#bytes.s.update((s) => s.pop());
    if (given !== null) {
      this.#bytes.taken.store(1);
      this.#used.n.store(1);
      const bytes = await __streamWhole(
        ReadableStream.__of(__streamDyn(given), this.#origin.clone()),
      );
      this.keep(bytes);
      return bytes;
    }
    const kept = this.kept();
    if (kept !== null || this.#body.length > 0) this.#used.n.store(1);
    if (kept !== null) return kept;
    __bodyUnbroken(this.#origin);
    assert(
      this.#bytes.taken.load() === 0,
      "this Request's body was already read",
    );
    return this.#body.clone();
  }

  // The body as a Blob typed by its Content-Type header; a streamed one read to its end, once.
  async blob(): Promise<Blob> {
    const bytes = await this.bytes();
    return new Blob([bytes], { type: this.headers.get("content-type") ?? "" });
  }

  __setValidation(this: Mut<this>, limit: i64, hook: ValidationErrorHandler[]) {
    this.#validationLimit = limit;
    this.#validationHook = hook;
  }

  __validationLimit(this: Ref<this>): i64 {
    return this.#validationLimit;
  }

  __validationHandler(this: Ref<this>): ValidationErrorHandler | null {
    return this.#validationHook.length > 0
      ? this.#validationHook[0].clone()
      : null;
  }

  // The body read as raw JSON text without parsing, shared between Request.json and typed routes.
  async __rawJsonText(): Promise<string> throws JsonError {
    const given = this.#bytes.s.update((s) => s.pop());
    if (given !== null) {
      this.#bytes.taken.store(1);
      this.#used.n.store(1);
      const bytes = await __streamJson(
        ReadableStream.__of(__streamDyn(given), this.#origin.clone()),
      );
      const sent = new TextDecoder().decode(bytes);
      this.keep(bytes);
      return sent;
    }
    const broken = __streamBroken(this.#origin);
    if (broken !== null)
      throw new JsonError("the body's stream failed: " + broken);
    if (this.kept() === null && this.#bytes.taken.load() !== 0)
      throw new JsonError("this Request's body was already read");
    return await this.text();
  }

  // The body read as JSON into a T.
  async json<T>(): Promise<T> throws JsonError {
    const text = await this.__rawJsonText();
    return JSON.parse<T>(text);
  }

  // The query string read into a T: each field from the parameter of its name, a number or boolean
  // parsed from its text, an array from every value of a repeated key. A bad value, or a
  // parameter left out that its field needs, is a TypeError naming it.
  query<T>(): T throws TypeError {
    const fields = comptime __queryFields<T>();
    const json = __queryJson(this.url, fields);
    try {
      return JSON.parse<T>(json);
    } catch (e) {
      throw new TypeError("query parameters don't fit: " + e.message);
    }
  }

  // The body as form data: URL-encoded fields, or multipart/form-data fields and files.
  async formData(): Promise<FormData> throws TypeError {
    const type = this.headers.get("content-type") ?? "";
    const bytes = await this.__formBytes();
    return __formData(type, bytes);
  }

  // The body's raw bytes for form parsing, reading a stream once and surfacing stream errors as
  // TypeError.
  async __formBytes(): Promise<u8[]> throws TypeError {
    const given = this.#bytes.s.update((s) => s.pop());
    if (given !== null) {
      this.#bytes.taken.store(1);
      this.#used.n.store(1);
      const read = await __bodyRest(
        ReadableStream.__of(__streamDyn(given), this.#origin.clone()),
      );
      if (read.broken !== null)
        throw new TypeError("the body's stream failed: " + read.broken);
      this.keep(read.bytes);
      return read.bytes;
    }
    const broken = __streamBroken(this.#origin);
    if (broken !== null)
      throw new TypeError("the body's stream failed: " + broken);
    if (this.kept() === null && this.#bytes.taken.load() !== 0)
      throw new TypeError("this Request's body was already read");
    const bytes = await this.bytes();
    return bytes;
  }

  // The cookies of every Cookie header the request has.
  get cookies(): RequestCookies {
    let all: string[] = [];
    for (let i = 0; i < this.headers.names.length; i++) {
      if (this.headers.names[i] === "cookie")
        all.push(this.headers.__values[i]);
    }
    return new RequestCookies(all.join("; "));
  }

  // The path segment a Router's ':name' matched, the last when the name repeats, or "" when its
  // route has no such parameter.
  param(name: string): string {
    let found = "";
    for (let i: usize = 0; i + 1 < this.params.length; i += 2) {
      if (this.params[i] === name) found = this.params[i + 1];
    }
    return found;
  }

  // The user an auth middleware such as std:auth's bearerAuth put on the request, read as U, or
  // null when none did. Reading it as a type its JSON doesn't fit panics, since the program's
  // verifier and its handler disagree on the user's type.
  user<U>(): U | null {
    if (this.#user.length === 0) return null;
    try {
      return JSON.parse<U>(this.#user);
    } catch (e) {
      panic("req.user can't be read as the type asked for: " + e.message);
    }
  }

  // Puts a user on the request, as an auth middleware does once it has verified one.
  setUser<U>(this: Mut<this>, user: Ref<U>) {
    this.#user = JSON.stringify(user);
  }

  // The CSP nonce std:security's securityHeaders({ nonce: true }) put on the request, or null.
  __cspNonce(this: Ref<this>): string | null {
    return this.#cspNonce.length === 0 ? null : this.#cspNonce.clone();
  }

  // Stores the per-request CSP nonce for std:security's cspNonce(req).
  __setCspNonce(this: Mut<this>, nonce: string) {
    this.#cspNonce = nonce;
  }

  // Which of the offered media types the Accept header prefers, as given, each a full type such
  // as "application/json" or a short name such as "json" or "html"; null when it accepts none.
  accepts(offered: string[]): string | null {
    return __negotiate(this.headers.get("accept"), offered, false);
  }

  // Which of the offered language tags the Accept-Language header prefers, as given; null when it
  // accepts none.
  acceptsLanguages(offered: string[]): string | null {
    return __negotiate(this.headers.get("accept-language"), offered, true);
  }
}

// A request with what init sets in place of its own.
function __requestWith(input: Request, init?: RequestInit | Request): Request {
  let req = input;
  if (init instanceof Request) req.__take(init);
  else if (init !== null) {
    const m = init.method;
    if (m !== null) req.method = m.toUpperCase();
    const h = init.headers;
    if (h instanceof Headers) req.headers = h;
    else if (h !== null) req.headers = new Headers(h);
    const b = init.body;
    if (b !== null) req.__setBody(b);
    const s = init.signal;
    if (s !== null) req.signal = s;
    const r = init.redirect;
    if (r !== null) req.redirect = r;
  }
  return req;
}

// Content negotiation, as Express's req.accepts and req.acceptsLanguages through the negotiator
// package: each offer takes the q of the most specific range naming it, and the offer with the
// highest q wins, ties going to the more specific range, then the range listed first, then the
// offer given first. A q of 0 refuses. With no header every offer is acceptable, so the first wins.
function __negotiate(
  header: string | null,
  offered: Ref<string[]>,
  language: boolean,
): string | null {
  if (offered.length === 0) return null;
  if (header === null || header.trim().length === 0) return offered[0].clone();
  let ranges: string[] = [];
  let qs: f64[] = [];
  for (const part of header.split(",")) {
    const fields = part.split(";");
    const range = fields[0].trim().toLowerCase();
    if (range.length === 0) continue;
    let q: f64 = 1.0;
    for (let i: usize = 1; i < fields.length; i++) {
      const field = fields[i].trim().toLowerCase();
      if (field.startsWith("q=")) q = parseFloat(field.slice(2)) ?? 0.0;
    }
    ranges.push(range);
    qs.push(q);
  }
  let best: string | null = null;
  let topQ: f64 = 0.0;
  let topSpecific: i64 = -1;
  let topAt: usize = 0;
  for (const offer of offered) {
    const name = language ? offer.trim().toLowerCase() : __negotiateType(offer);
    if (name.length === 0) continue;
    let q: f64 = 0.0;
    let specific: i64 = -1;
    let at: usize = 0;
    for (let i: usize = 0; i < ranges.length; i++) {
      const s = language
        ? __negotiateLanguage(ranges[i], name)
        : __negotiateMedia(ranges[i], name);
      if (s > specific) {
        specific = s;
        q = qs[i];
        at = i;
      }
    }
    if (specific < 0 || q <= 0.0) continue;
    if (
      q > topQ ||
      (q === topQ &&
        (specific > topSpecific || (specific === topSpecific && at < topAt)))
    ) {
      best = offer.clone();
      topQ = q;
      topSpecific = specific;
      topAt = at;
    }
  }
  return best;
}

// An offer as a media type: one with a '/' as written, a short name such as "json" or "html" by
// its extension's type, or "" for a name with no known type.
function __negotiateType(offer: string): string {
  const name = offer.trim().toLowerCase();
  if (name.includes("/")) return name.split(";")[0].trim();
  const t = __staticType("x." + name).split(";")[0];
  return t === "application/octet-stream" ? "" : t;
}

// How specifically a media range names a type: 2 exactly, 1 as type/*, 0 as */*, -1 not at all.
function __negotiateMedia(range: string, type: string): i64 {
  if (range === type) return 2;
  if (range === "*/*" || range === "*") return 0;
  if (range.endsWith("/*") && type.startsWith(range.slice(0, -1))) return 1;
  return -1;
}

// How specifically a language range names a tag: 3 exactly, 2 when the tag is below the range
// (en for en-US), 1 when the range is below the tag (en-US for en), 0 as *, -1 not at all.
function __negotiateLanguage(range: string, tag: string): i64 {
  if (range === tag) return 3;
  if (range === "*") return 0;
  if (tag.startsWith(range + "-")) return 2;
  if (range.startsWith(tag + "-")) return 1;
  return -1;
}

type ResponseInit = {
  status?: i64;
  statusText?: string;
  headers?: HeadersInit;
};
// A response's trailers, at most one set, filled by whatever makes its body.
type __trailerBox = { fields: Lock<Headers[]> };

// Whether a Request's or Response's body was read, shared with the stream its body hands out.
type __bodyUse = { n: Atomic<i64> };

declare function fsh_rt_fd_open_static(
  root: Ptr<u8>,
  rel: Ptr<u8>,
  index: Ptr<u8>,
  out: MutPtr<i64>,
  times: MutPtr<f64>,
  usedIndex: MutPtr<i32>,
): i64;
declare function fsh_rt_fd_low(fd: i64): i64;
declare function fsh_rt_fd_append(
  fd: i64,
  position: i64,
  count: i64,
  to: MutPtr<u8[]>,
): void;
declare function fsh_rt_fd_call(which: i64, fd: i64, value: i64): i64;

// A regular file to be sent, as it was when opened. fd is closed when this is dropped, and is -1
// when the file isn't kept open or couldn't be opened, or -2 when no descriptor was left for it.
class __storedFile {
  root: string;
  rel: string;
  index: string;
  fd: i64;
  usedIndex: i32 = 0;
  // What the runtime's stat gives: the size at 0, and at 4 and 5 the device and inode.
  stat: i64[] = new Array(8).fill(0);
  times: f64[] = new Array(4).fill(0.0);

  constructor(root: string, rel: string, index: string) {
    this.root = root;
    this.rel = rel;
    this.index = index;
    this.fd = -1;
    this.fd = unsafe {
      fsh_rt_fd_open_static(
        cString(this.root),
        cString(this.rel),
        cString(this.index),
        mutPtrOf(this.stat[0]),
        mutPtrOf(this.times[0]),
        mutPtrOf(this.usedIndex),
      )
    };
  }

  close(this: Mut<this>): void {
    if (this.fd < 0) return;
    unsafe {
      fsh_rt_fd_call(3, this.fd, 0);
    }
    this.fd = -1;
  }

  [Symbol.dispose](this: Mut<this>): void {
    this.close();
  }
}

// A body read from its file as it is sent, a piece at a time, so a client that reads slowly holds a
// piece rather than the whole: length bytes from start of a file, which closes once the last copy of
// this is dropped.
type __storedBody = {
  file: shared<__storedFile>;
  start: i64;
  length: i64;
};

// The most of a stored body read at a time; a file no longer is read whole.
const __STORED_PIECE: i64 = 262144;

// A stored body's next piece past from, read on the blocking pool; empty when the file has ended
// before its length, as one truncated since it was opened has, can't be read, or isn't kept open and
// has changed. A file that can't be opened again for want of a descriptor is tried until wait
// milliseconds have passed, or for good when wait is 0.
async function __storedPiece(
  body: Ref<__storedBody>,
  from: i64,
  wait: i64,
): Promise<u8[]> {
  const left = body.length - from;
  const n = left < __STORED_PIECE ? left : __STORED_PIECE;
  const at = body.start + from;
  const since = nowMs();
  while (true) {
    const file = body.file.clone();
    const piece = await spawnBlocking(() => __storedTry(file, at, n));
    if (piece !== null) return piece;
    if (wait > 0 && nowMs() - since >= wait) return [];
    await sleep(20);
  }
}

// One try at a piece: null when the file isn't kept open and no descriptor is left to open it.
// Its times are compared too, since a new file can be given a deleted one's inode.
@blocking
function __storedTry(file: shared<__storedFile>, at: i64, n: i64): u8[] | null {
  if (file.fd >= 0) return __storedRead(file.fd, at, n);
  const root = file.root.clone();
  const rel = file.rel.clone();
  const index = file.index.clone();
  const again = new __storedFile(root, rel, index);
  if (again.fd === -2) return null;
  const same =
    again.fd >= 0 &&
    again.stat[0] === file.stat[0] &&
    again.stat[4] === file.stat[4] &&
    again.stat[5] === file.stat[5] &&
    again.times[0] === file.times[0];
  return same ? __storedRead(again.fd, at, n) : [];
}

// Up to n bytes of a file from a position, fewer when it ends or fails first.
@blocking
function __storedRead(fd: i64, position: i64, n: i64): u8[] {
  let bytes: u8[] = [];
  unsafe {
    fsh_rt_fd_append(fd, position, n, mutPtrOf(bytes));
  }
  return bytes;
}

// A stored body's pieces for whoever reads it as a stream. A generator can't throw into the
// stream it feeds, and ending would pass a cut-off file for a whole one, so that panics.
async function* __storedPieces(body: __storedBody): AsyncGenerator<u8[]> {
  let from: i64 = 0;
  while (from < body.length) {
    const piece = await __storedPiece(body, from, __STORED_WAIT);
    assert(piece.length > 0, __STORED_CUT);
    from += piece.length as i64;
    yield piece;
  }
}

// How long user code reading a stored body waits for a descriptor: writeTimeout's default.
const __STORED_WAIT: i64 = 30000;
const __STORED_CUT =
  "a file being sent ended before its length, or can't be read";

// A stored body whole, or null when its file ended first.
async function __storedBytes(body: __storedBody): Promise<u8[] | null> {
  let out: u8[] = [];
  out.reserve(body.length);
  while ((out.length as i64) < body.length) {
    const piece = await __storedPiece(body, out.length as i64, __STORED_WAIT);
    if (piece.length === 0) return null;
    Http1.append(out, piece);
  }
  return out;
}

// One server-sent event: its data, and the event type, ID and reconnection delay it may name.
type ServerSentEvent = {
  data: string;
  event?: string;
  id?: string;
  retry?: i64;
};

class Response {
  status: i64;
  statusText: string;
  headers: Headers;
  // The body's bytes, when it isn't streamed; read through body, text(), bytes() or json().
  #body: u8[];
  // A body read from an open file as it is sent, in place of #body.
  #stored: __storedBody | null = null;
  // A body given as a stream of bytes, in place of #body, at most one, taken out once read.
  // Its generator, not the stream, as Request holds one.
  #bytes: Lock<Dyn<AsyncGenerator<u8[]>>[]>;
  // What that stream comes from.
  #origin: __streamOrigin = { failed: [], ready: false };
  // A body sent in pieces as the generator produces them, in place of #body. Locked, in an
  // array of at most one, so whoever reads it can take it out through a shared borrow; private,
  // so a response prints as it would without one.
  #stream: Lock<Dyn<AsyncGenerator<string>>[]>;
  // 1 once text() has read a streamed body, which no copy can then have.
  #read: Atomic<i64> = new Atomic(0);
  // Set by __drop: serve closes the connection, or resets the HTTP/2 stream, without answering.
  #dropped: boolean = false;
  // What takes the connection over once a 101 is sent: a WebSocket route's session, at most one.
  #upgrade: Lock<__wsUpgrade[]>;
  // The URL fetch got it from, or "" for one the program built.
  url: string = "";
  // Whether fetch followed a redirect to get it.
  redirected: boolean = false;
  // The Fetch standard's type: "basic" from fetch, "error" from Response.error(), and "default" for
  // one the program built.
  type: "basic" | "cors" | "default" | "error" | "opaque" | "opaqueredirect" =
    "default";
  // 1 once the body is read; shared with the stream body hands out, which sets it on its first pull.
  #used: shared<__bodyUse> = shared<__bodyUse>({ n: new Atomic(0) });
  // The cookies it sets and deletes, each sent as a Set-Cookie header of its own.
  cookies: CookieMap = new CookieMap();
  // Trailers sent after the body over HTTP/2, which a streamed body may fill as it ends, as gRPC's
  // status is; HTTP/1.1 sends none.
  #trailers: shared<__trailerBox>;
  // Optional cap on buffered reads (bytes()/text()/json()) of a streamed response, 0 for unlimited.
  #maxBytes: i64 = 0;

  // A text or streamed body is typed 'text/plain;charset=UTF-8' unless the headers say
  // otherwise; bytes are given no type.
  constructor(
    body?:
      string | u8[] | Dyn<AsyncGenerator<string>> | ReadableStream<u8[]> | null,
    init?: ResponseInit,
  ) {
    let status: i64 = 200;
    let statusText = "";
    let headers = new Headers();
    if (init !== null) {
      const s = init.status;
      if (s !== null) status = s;
      const t = init.statusText;
      if (t !== null) statusText = t;
      const h = init.headers;
      if (h instanceof Headers) headers = h;
      else if (h !== null) headers = new Headers(h);
    }
    let bytes: u8[] = [];
    let stream: Dyn<AsyncGenerator<string>>[] = [];
    let streamed: Dyn<AsyncGenerator<u8[]>>[] = [];
    let origin: __streamOrigin = { failed: [], ready: false };
    if (typeof body === "string") {
      bytes = new TextEncoder().encode(body);
      if (!headers.has("content-type"))
        headers.set("content-type", "text/plain;charset=UTF-8");
    } else if (Array.isArray(body)) bytes = body;
    else if (body instanceof ReadableStream) {
      origin = body.__origin();
      streamed.push(body.__values());
    } else if (body !== null) {
      const failure = __streamCell();
      stream.push(__streamGuarded<string>(body, failure.clone()));
      origin.failed.push(failure);
      if (!headers.has("content-type"))
        headers.set("content-type", "text/plain;charset=UTF-8");
    }
    this.status = status;
    this.statusText = statusText;
    this.headers = headers;
    this.#body = bytes;
    this.#bytes = new Lock(streamed);
    this.#origin = origin;
    this.#stream = new Lock(stream);
    const upgrade: __wsUpgrade[] = [];
    this.#upgrade = new Lock(upgrade);
    const trailers: Headers[] = [];
    this.#trailers = shared<__trailerBox>({ fields: new Lock(trailers) });
  }

  __trailersFrom(this: Mut<this>, from: shared<__trailerBox>) {
    this.#trailers = from;
  }

  // The trailers, once the body has given them, or null.
  __trailers(): Headers | null {
    return this.#trailers.fields.update((f) =>
      f.length > 0 ? f[0].clone() : null,
    );
  }

  // A response whose body is the value as JSON, typed 'application/json' unless the headers
  // given say otherwise.
  static json<T>(data: Ref<T>, init?: ResponseInit): Response {
    let res = new Response(null, init);
    if (!res.headers.has("content-type"))
      res.headers.set("content-type", "application/json");
    res.#body = new TextEncoder().encode(JSON.stringify(data));
    return res;
  }

  // A response whose body is a page's markup, typed 'text/html; charset=utf-8' unless the headers
  // given say otherwise.
  static html(page: Ref<Html>, init?: ResponseInit): Response {
    let res = new Response(null, init);
    if (!res.headers.has("content-type"))
      res.headers.set("content-type", "text/html; charset=utf-8");
    res.#body = new TextEncoder().encode(page.toString());
    return res;
  }

  // A response streaming server-sent events as EventSource reads them, each string an event's
  // data, typed 'text/event-stream' and uncached unless the headers given say otherwise.
  static sse(
    events: AsyncGenerator<string | ServerSentEvent>,
    init?: ResponseInit,
  ): Response {
    let res = new Response(null, init);
    if (!res.headers.has("content-type"))
      res.headers.set("content-type", "text/event-stream");
    if (!res.headers.has("cache-control"))
      res.headers.set("cache-control", "no-cache");
    return new Response(__sseFrames(events), {
      status: res.status,
      statusText: res.statusText,
      headers: res.headers,
    });
  }

  // A redirect to url, as given, with no body. Fetch throws a RangeError for a status that isn't a
  // redirect; here it panics.
  static redirect(url: string, status?: i64): Response {
    const code = status ?? 302;
    assert(
      code === 301 ||
        code === 302 ||
        code === 303 ||
        code === 307 ||
        code === 308,
      "Response.redirect's status must be 301, 302, 303, 307 or 308",
    );
    let res = new Response(null, { status: code });
    res.headers.set("location", url);
    return res;
  }

  // A network error, as Fetch's: status 0 and no body. serve answers it with a 500.
  static error(): Response {
    let res = new Response(null, { status: 0 });
    res.type = "error";
    return res;
  }

  // A network error serve answers by dropping the connection, as std:faults injects; a host that
  // can't drop one answers it with a 500, as Response.error().
  static __drop(): Response {
    let res = new Response(null, { status: 0 });
    res.type = "error";
    res.#dropped = true;
    return res;
  }

  __dropped(): boolean {
    return this.#dropped;
  }

  get ok(): boolean {
    return this.status >= 200 && this.status < 300;
  }

  // A copy of the response and its body. A streamed body is teed, as Fetch does: this response
  // keeps one branch as a stream of bytes and the copy reads the other.
  clone(): Response {
    assert(
      this.#read.load() === 0,
      "this Response's streamed body was already read, so it can't be cloned; make each copy from the text it gave",
    );
    let copy = new Response(null, {
      status: this.status,
      statusText: this.statusText,
      headers: this.headers.clone(),
    });
    copy.#body = this.#body.clone();
    copy.#stored = this.#stored.clone();
    const source = this.__bodyTaken();
    if (source !== null) {
      // A stream made here has no reader yet, so tee doesn't throw.
      try {
        const [kept, given] = source.tee();
        const chunks = kept.__values();
        this.#bytes.update((s) => {
          s.push(chunks);
        });
        copy.__setBody(given);
      } catch (_e) {}
    }
    copy.url = this.url;
    copy.redirected = this.redirected;
    copy.type = this.type;
    copy.cookies = this.cookies.clone();
    return copy;
  }

  // The streamed body, taken out for whoever sends or reads it, or null when there is none.
  __stream(): Dyn<AsyncGenerator<string>> | null {
    return this.#stream.update((s) => s.pop());
  }

  // A streamed body, of bytes or text pieces, taken out as a stream of bytes, or null.
  __bodyTaken(): ReadableStream<u8[]> | null {
    const given = this.__byteStream();
    if (given !== null) return given;
    const pieces = this.__stream();
    if (pieces === null) return null;
    return ReadableStream.__of(__streamEncoded(pieces), this.#origin.clone());
  }

  // A body given as a stream of bytes, taken out for whoever sends or reads it, or null.
  __byteStream(): ReadableStream<u8[]> | null {
    const chunks = this.#bytes.update((s) => s.pop());
    if (chunks === null) return null;
    return ReadableStream.__of(__streamDyn(chunks), this.#origin.clone());
  }

  // The bytes of a body that isn't streamed.
  __bytes(this: Ref<this>): Ref<u8[]> {
    return this.#body;
  }

  // The bytes in a body that isn't a stream, wherever they are.
  __length(): i64 {
    const stored: Ref<__storedBody | null> = this.#stored;
    return stored !== null ? stored.length : (this.#body.length as i64);
  }

  // A body read from an open file as it is sent, or null.
  __stored(): __storedBody | null {
    return this.#stored.clone();
  }

  // Whether the bytes of a body given as a stream are at hand, so sending is all there is to wait for.
  __ready(): boolean {
    return this.#origin.ready;
  }

  // Whether a body given as a stream ended because its source failed.
  __broken(): boolean {
    return __streamBroken(this.#origin) !== null;
  }

  __setStored(this: Mut<this>, body: __storedBody) {
    this.#stored = body;
  }

  // Keeps the bytes from start until end of a body that isn't a stream.
  __slice(this: Mut<this>, start: i64, end: i64) {
    const stored = this.#stored.clone();
    if (stored === null) {
      this.__setBody(Http1.take(this.#body, start, end));
      return;
    }
    let kept = stored;
    kept.start += start;
    kept.length = end - start;
    this.#stored = kept;
  }

  // Whether the body isn't held whole: streamed, in text pieces or bytes, or stored.
  __streamed(): boolean {
    return (
      this.#stored !== null ||
      this.#stream.update((s) => s.length > 0) ||
      this.#bytes.update((s) => s.length > 0)
    );
  }

  // Adds a Server-Timing entry, name;desc="description";dur=ms, as the W3C spec writes one, for a
  // browser's developer tools. serve leaves the header off with its serverTiming option false, as
  // it is by default when NODE_ENV is production, so a handler can time freely.
  timing(this: Mut<this>, name: string, ms: f64, description?: string) {
    assert(
      /^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/.test(name),
      "a Server-Timing name is a token, which '" +
        name +
        "' isn't; use letters, digits and - _ . only",
    );
    let entry = name;
    if (description !== null)
      entry =
        entry +
        ';desc="' +
        description
          .replaceAll("\\", "\\\\")
          .replaceAll('"', '\\"')
          .replaceAll("\r", "")
          .replaceAll("\n", "") +
        '"';
    entry = entry + ";dur=" + String(ms);
    const had = this.headers.get("server-timing");
    this.headers.set(
      "server-timing",
      had === null ? entry : had + ", " + entry,
    );
  }

  __setMaxBytes(this: Mut<this>, limit: i64) {
    this.#maxBytes = limit;
  }

  // Replaces the body, as std:compress does with the body coded.
  __setBody(this: Mut<this>, body: u8[] | ReadableStream<u8[]>) {
    this.#used = shared<__bodyUse>({ n: new Atomic(0) });
    this.#stored = null;
    this.#stream.update((s) => {
      while (s.length > 0) s.pop();
    });
    this.#bytes.update((s) => {
      while (s.length > 0) s.pop();
    });
    if (body instanceof ReadableStream) {
      this.#body = [];
      this.#origin = body.__origin();
      const chunks = body.__values();
      this.#bytes.update((s) => {
        s.push(chunks);
      });
    } else {
      this.#body = body;
      this.#origin = { failed: [], ready: false };
    }
  }

  // The body as a stream of bytes, or null when there is none. A streamed body is handed over
  // once, as reading it consumes it; its bytes are read from the stream, not kept.
  get body(): ReadableStream<u8[]> | null {
    const chunks = this.#bytes.update((s) => s.pop());
    if (chunks !== null) {
      this.#read.store(1);
      return ReadableStream.__of(
        __streamUsed(chunks, this.#used.clone()),
        this.#origin.clone(),
      );
    }
    const pieces = this.__stream();
    if (pieces !== null) {
      this.#read.store(1);
      return ReadableStream.__of(
        __streamUsed(__streamEncoded(pieces), this.#used.clone()),
        this.#origin.clone(),
      );
    }
    const stored = this.#stored.clone();
    if (stored !== null && stored.length > 0)
      return ReadableStream.__made(
        __streamUsed(__storedPieces(stored), this.#used.clone()),
        { failed: [], ready: true },
      );
    if (this.__broken())
      return ReadableStream.__of(
        __streamUsed(__streamOnce([]), this.#used.clone()),
        this.#origin.clone(),
      );
    if (this.#body.length === 0) return null;
    return ReadableStream.__of(
      __streamUsed(__streamOnce(this.#body.clone()), this.#used.clone()),
      { failed: [], ready: true },
    );
  }

  // Whether the body has been read, through text(), bytes(), json() and the like, or a chunk of
  // body; false when there is none.
  get bodyUsed(): boolean {
    return this.#used.n.load() === 1;
  }

  // The session a WebSocket route's 101 hands the connection to, taken out, or null.
  __upgrade(): __wsUpgrade | null {
    return this.#upgrade.update((u) => u.pop());
  }

  __upgradeWith(this: Mut<this>, session: __wsUpgrade) {
    const one: __wsUpgrade[] = [session];
    this.#upgrade = new Lock(one);
  }

  // The body as UTF-8 text, each malformed sequence as U+FFFD. A streamed one is read to its
  // end, once: a second read fails.
  async text(): Promise<string> {
    const given = this.__byteStream();
    if (given !== null) {
      this.#read.store(1);
      this.#used.n.store(1);
      const bytes = await __streamWhole(given, this.#maxBytes);
      return new TextDecoder().decode(bytes);
    }
    const stream = this.__stream();
    if (stream === null) {
      const stored = this.#stored.clone();
      if (stored !== null) {
        this.#used.n.store(1);
        const bytes = await __storedBytes(stored);
        assert(bytes !== null, __STORED_CUT);
        return new TextDecoder().decode(bytes);
      }
      __bodyUnbroken(this.#origin);
      assert(this.#read.load() === 0, "this Response's body was already read");
      if (this.#body.length > 0) this.#used.n.store(1);
      return new TextDecoder().decode(this.#body);
    }
    this.#read.store(1);
    this.#used.n.store(1);
    let pieces = stream;
    let parts: string[] = [];
    for await (const piece of pieces) parts.push(piece);
    return parts.join("");
  }

  // The body's bytes as they were sent; a streamed one's as text() reads it.
  async bytes(): Promise<u8[]> {
    const given = this.__byteStream();
    if (given !== null) {
      this.#read.store(1);
      this.#used.n.store(1);
      return await __streamWhole(given, this.#maxBytes);
    }
    if (!this.#stream.update((s) => s.length > 0)) {
      const stored = this.#stored.clone();
      if (stored !== null) {
        this.#used.n.store(1);
        const bytes = await __storedBytes(stored);
        assert(bytes !== null, __STORED_CUT);
        return bytes;
      }
      __bodyUnbroken(this.#origin);
      assert(this.#read.load() === 0, "this Response's body was already read");
      if (this.#body.length > 0) this.#used.n.store(1);
      return this.#body.clone();
    }
    const text = await this.text();
    return new TextEncoder().encode(text);
  }

  // The body as a Blob typed by its Content-Type header; a streamed one read as bytes() reads it.
  async blob(): Promise<Blob> {
    const bytes = await this.bytes();
    return new Blob([bytes], { type: this.headers.get("content-type") ?? "" });
  }

  // The body read as JSON into a T, a streamed one read to its end first.
  async json<T>(): Promise<T> throws JsonError {
    const stored = this.#stored.clone();
    if (stored !== null) {
      this.#used.n.store(1);
      const bytes = await __storedBytes(stored);
      if (bytes === null) throw new JsonError(__STORED_CUT);
      return JSON.parse<T>(new TextDecoder().decode(bytes));
    }
    const given = this.__byteStream();
    if (given !== null) {
      this.#read.store(1);
      this.#used.n.store(1);
      const bytes = await __streamJson(given, this.#maxBytes);
      return JSON.parse<T>(new TextDecoder().decode(bytes));
    }
    const broken = __streamBroken(this.#origin);
    if (broken !== null)
      throw new JsonError("the body's stream failed: " + broken);
    if (this.#read.load() !== 0)
      throw new JsonError("this Response's body was already read");
    const text = await this.text();
    return JSON.parse<T>(text);
  }
}

// A byte stream's generator, as a generator a stream can be made from again.
async function* __streamDyn(
  chunks: Dyn<AsyncGenerator<u8[]>>,
): AsyncGenerator<u8[]> {
  let source = chunks;
  for await (const chunk of source) yield chunk;
}

// A stream's chunks joined into one array of bytes, ending where its source failed, which the
// caller looks at the origin for. When maxBytes > 0, stops once exceeded and returns null.
async function __streamBytes(
  stream: ReadableStream<u8[]>,
  maxBytes?: i64,
): Promise<u8[] | null> {
  const limit = maxBytes ?? 0;
  let out: u8[] = [];
  for await (const chunk of stream.__values()) {
    if (limit > 0 && ((out.length + chunk.length) as i64) > limit) return null;
    for (const b of chunk) out.push(b);
  }
  return out;
}

// What reading a body's stream to its end gave, and the error its source failed with, if it did.
type __bodyRead = { bytes: u8[]; broken: string | null };

async function __bodyRest(
  stream: ReadableStream<u8[]>,
  maxBytes?: i64,
): Promise<__bodyRead> {
  const limit = maxBytes ?? 0;
  const origin = stream.__origin();
  const bytes = await __streamBytes(stream, limit);
  if (bytes === null)
    return {
      bytes: [],
      broken: "the response's body is over " + String(limit) + " bytes",
    };
  return { bytes, broken: __streamBroken(origin) };
}

// A body's bytes for a reader that can't throw, as text() can't: a stream that failed panics
// rather than pass a part of itself off as the whole.
async function __streamWhole(
  stream: ReadableStream<u8[]>,
  maxBytes?: i64,
): Promise<u8[]> {
  const limit = maxBytes ?? 0;
  const origin = stream.__origin();
  const bytes = await __streamBytes(stream, limit);
  if (bytes === null)
    panic("the response's body is over " + String(limit) + " bytes");
  __bodyUnbroken(origin);
  return bytes;
}

// Panics where a body's stream failed, the one a request or response read before included: what is
// left of such a body isn't an empty one.
function __bodyUnbroken(origin: Ref<__streamOrigin>) {
  const broken = __streamBroken(origin);
  if (broken !== null)
    panic(
      "the body's stream failed: " +
        broken +
        "; catch it with 'body.getReader().read()', which throws it",
    );
}

// A body's bytes for json(), which can throw where its stream failed.
async function __streamJson(
  stream: ReadableStream<u8[]>,
  maxBytes?: i64,
): Promise<u8[]> throws JsonError {
  const read = await __bodyRest(stream, maxBytes);
  if (read.broken !== null)
    throw new JsonError("the body's stream failed: " + read.broken);
  return read.bytes;
}

// Text pieces as the UTF-8 bytes a body stream gives.
async function* __streamEncoded(
  pieces: Dyn<AsyncGenerator<string>>,
): AsyncGenerator<u8[]> {
  let source = pieces;
  for await (const piece of source) yield new TextEncoder().encode(piece);
}

// A body's chunks, marking it used as the first is asked for.
async function* __streamUsed(
  chunks: Dyn<AsyncGenerator<u8[]>>,
  used: shared<__bodyUse>,
): AsyncGenerator<u8[]> {
  used.n.store(1);
  let source = chunks;
  for await (const chunk of source) yield chunk;
}

async function* __streamOnce(bytes: u8[]): AsyncGenerator<u8[]> {
  yield bytes;
}

// Each event as the event-stream format writes it: a field per line, a data line per line of
// data, and a blank line to end it.
async function* __sseFrames(
  events: AsyncGenerator<string | ServerSentEvent>,
): AsyncGenerator<string> {
  let source = events;
  for await (const e of source) {
    let text = "";
    let data = "";
    if (typeof e === "string") data = e;
    else {
      // A line break would end the field and start another, so single-line fields lose theirs.
      const event = e.event;
      if (event !== null) text = text + "event: " + __sseLine(event) + "\n";
      const id = e.id;
      if (id !== null) text = text + "id: " + __sseLine(id) + "\n";
      const retry = e.retry;
      if (retry !== null) text = text + "retry: " + String(retry) + "\n";
      data = e.data;
    }
    // EventSource ends a line at CR LF, at a lone CR and at a lone LF.
    for (const line of data
      .replaceAll("\r\n", "\n")
      .replaceAll("\r", "\n")
      .split("\n"))
      text = text + "data: " + line + "\n";
    yield text + "\n";
  }
}

function __sseLine(value: string): string {
  return value.replaceAll("\r", "").replaceAll("\n", "");
}

type ServeInfo = { hostname: string; port: i64 };
// Body sizes are in bytes and timeouts in milliseconds; a timeout of 0 is none. maxHeaderSize
// caps a request's head, and its trailers, answering one past it with 431: an HTTP/1 one as sent,
// an HTTP/2 one as the names and values it decodes to and 32 bytes for each. writeTimeout is how
// long a client may take to read what one write sends, past which its connection closes, or to
// widen a shut HTTP/2 window, past which its stream is reset. A server stopping gives what it is
// sending 5 seconds where writeTimeout is 0. idleTimeout is the longest gap
// between requests, and between reads of one's body.
// unix is a socket path to serve on in place of a port, removed when serve stops. tls has the
// server speak HTTPS with a PEM certificate chain and its private key; listener serves on a TLS
// listener from tls.listen in place of all three, so a clone of it can reload the certificate
// while it serves. trace: false
// keeps the server's requests out of the program's traces, when tracing is on. restart: true has
// SIGUSR2 start the program again, handing it the listener: once it listens, this one stops
// accepting and drains, and if it fails to, this one keeps serving. trustProxy lists the
// proxies, by address or CIDR range, whose X-Forwarded-For sets req.remoteAddr. server names
// the server in a Server header on every response a handler makes that doesn't set its own.
// limits caps what one HTTP/1 request's handler and the tasks it spawns may allocate, spawn
// besides the handler and spend polling: going over aborts req.signal and answers 503, or 429
// for tasks, in place of the handler's response. maxConnections caps the connections served at
// once: one accepted past it is answered 503 with Retry-After and closed, so a server under load
// sheds new clients quickly rather than queueing them. listen serves on each address it lists in
// place of port and hostname, all with the one handler, options and tls, as one server: onListen
// runs once per address, and stopping stops them all. serverTiming: false leaves out the
// Server-Timing header res.timing adds, which tells clients how the server spends its time; it
// is on unless NODE_ENV is production, as Express treats that variable. error builds the
// response for a handler that panicked, given the panic, as Bun's does, in place of an empty 500;
// it runs as a task of its own, and if it panics too the client gets the empty 500. reusePort:
// true binds with SO_REUSEPORT, so several processes, or servers, can listen on one port and the
// system shares connections among them, as Bun's does; each binding the port must ask for it.
type AcmeChallengeType = "http-01" | "tls-alpn-01";

type AcmeAccountRecord = {
  accountUrl: string;
  privateKeyPem: string;
  directory: string;
};

type AcmeCertRecord = {
  certPem: string;
  keyPem: string;
  domains: string[];
  expiresAt: i64;
  issuedAt: i64;
};

interface AcmeStore {
  getAccount(key: string): Promise<AcmeAccountRecord | null | Error>;
  setAccount(key: string, account: AcmeAccountRecord): Promise<null | Error>;
  getCertificate(key: string): Promise<AcmeCertRecord | null | Error>;
  setCertificate(key: string, cert: AcmeCertRecord): Promise<null | Error>;
  cloneStore(): Dyn<AcmeStore>;
}

type AcmeStatus = {
  ok: boolean;
  domains: string[];
  expiresAt: i64;
  lastRenewedAt: i64;
  lastError: string | null;
  renewals: i64;
  failures: i64;
};

type AcmeOptions = {
  domains: string[];
  email?: string;
  directory?: string;
  termsOfServiceAgreed?: boolean;
  challenge?: AcmeChallengeType;
  storageDir?: string;
  store?: Dyn<AcmeStore>;
  ca?: string;
  insecure?: boolean;
  httpChallengePort?: i64;
  httpChallengeHost?: string;
  tlsAlpnChallengePort?: i64;
  tlsAlpnChallengeHost?: string;
  renewBeforeMs?: i64;
  checkIntervalMs?: i64;
  pollIntervalMs?: i64;
  maxPollAttempts?: i64;
  retryBaseMs?: i64;
  retryMaxMs?: i64;
  onStatus?: (status: AcmeStatus) => void;
};

type ServeOptions = {
  reusePort?: boolean;
  listen?: { hostname?: string; port?: i64 }[];
  port?: i64;
  hostname?: string;
  unix?: string;
  tls?: {
    cert?: string;
    key?: string;
    ca?: string | u8[];
    clientAuth?: TlsClientAuth;
    requestCert?: boolean;
    rejectUnauthorized?: boolean;
    acme?: AcmeOptions;
  };
  listener?: TlsListener;
  signal?: AbortSignal;
  onListen?: (info: ServeInfo) => void;
  maxBodySize?: i64;
  maxHeaderSize?: i64;
  headerTimeout?: i64;
  idleTimeout?: i64;
  writeTimeout?: i64;
  trace?: boolean;
  restart?: boolean;
  trustProxy?: string[];
  server?: string;
  limits?: {
    maxRequestBytes?: i64;
    maxRequestTasks?: i64;
    maxRequestCpuMs?: i64;
  };
  maxConnections?: i64;
  serverTiming?: boolean;
  error?: ServeErrorHandler;
};
type ServeHandler = (req: Request) => Promise<Response>;
type ServeErrorHandler = (e: TaskPanic) => Response;
// What serve's options settle for each connection, under a name no program can write.
// peer is the connection's peer address, set as each connection starts. A request budget's
// limits, and maxConnections, are 0 for none.
type __serveLimits = {
  maxBodySize: i64;
  maxHeaderSize: i64;
  headerTimeout: i64;
  idleTimeout: i64;
  writeTimeout: i64;
  secure: boolean;
  clientCert: ClientCertificate | null;
  trace: boolean;
  trustProxy: __ipRange[];
  peer: string;
  server: string;
  requestBytes: i64;
  requestTasks: i64;
  requestCpuMs: i64;
  maxConnections: i64;
  serverTiming: boolean;
  error: __serveError;
};
// serve's error option, none or one, shared since a closure can't be cloned inside a record.
type __serveError = shared<{ build: ServeErrorHandler[] }>;
// A router's internal names take forms no program can write, so a program's own never hides
// the HTTP library.
type __routerNext = (req: Request) => Promise<Response>;
type __routerMiddleware = (
  req: Request,
  next: __routerNext,
) => Promise<Response>;
// Each route's method, split path, handler, whether it takes every path below its own, the
// middleware of the routers mounted around it, outermost first, and the host pattern it answers
// for, "" for any, added together under one lock; and the router's path options.
// The routes' segments also form a tree, node 0 its root, that a request's path walks to the routes
// it can match: `edges` keys a node and a literal segment, or `\0:` for a :param, to the next node,
// `ends` lists the routes ending at each node, and `dynamic` the prefix and '*' routes it can't hold.
// `patterns` keys each ':name{pattern}' segment to its compiled regex.
type __routerRoutes = {
  methods: string[];
  paths: string[][];
  handlers: ServeHandler[];
  prefixes: boolean[];
  groups: __routerMiddleware[][];
  groupIds: i64[][];
  hosts: string[];
  strictSlash: boolean;
  caseSensitive: boolean;
  edges: Map<string, usize>;
  ends: usize[][];
  dynamic: usize[];
  patterns: Map<string, RegExp>;
};
// One field or element mistake found while reading a typed route's request body.
type ValidationIssue = {
  path: string;
  expected: string;
  message: string;
};

// RFC 9457 problem details answered for a typed route's 400 or 415 response.
type ProblemDetails = {
  type: string;
  title: string;
  status: i64;
  detail: string;
  errors?: ValidationIssue[];
  truncated?: boolean;
};

// Customizes the Response a Router answers for a typed route's 400 or 415 problem details.
type ValidationErrorHandler = (
  problem: ProblemDetails,
  req: Request,
) => Response;

// strictSlash: true has a path that misses a route only by a trailing slash redirected to the
// route's form, keeping the query, as gorilla/mux's StrictSlash does: 301 for GET and HEAD, 308 for
// other methods so the method and body are kept. caseSensitive: false matches a route's fixed
// segments in any case; :params keep the case they were sent in. maxValidationErrors caps how many
// request-body mistakes are collected at once (default 50).
type RouterOptions = {
  strictSlash?: boolean;
  caseSensitive?: boolean;
  maxValidationErrors?: i64;
};
// The OpenAPI security scheme a custom middleware enforces when passed to `router.use(mw, { security })`,
// or "none" when it enforces no authentication.
type UseSecurity =
  | "bearer"
  | "basic"
  | "session"
  | "none"
  | {
      type: "apiKey";
      in: "header" | "query" | "cookie";
      name: string;
      scheme?: string;
    }
  | {
      type: "http";
      scheme: "bearer" | "basic";
      name?: string;
    };
type UseOptions = { security?: UseSecurity };
// A router's routes as a list, without its index or options: what mounting copies.
type __routerList = {
  methods: string[];
  paths: string[][];
  handlers: ServeHandler[];
  prefixes: boolean[];
  groups: __routerMiddleware[][];
  groupIds: i64[][];
  hosts: string[];
  patterns: Map<string, RegExp>;
};
type __routerVersion = { name: string; routes: __routerList };
// A route of an API version whose response changed: the older version's prefix runs the newer
// handler, and convert makes its response the older one's.
type __routerConverted = {
  method: string;
  path: string;
  convert: (res: Response) => Promise<Response>;
};

function __routerCopy(t: Ref<__routerList>): __routerList {
  return {
    methods: t.methods.clone(),
    paths: t.paths.clone(),
    handlers: t.handlers.map((h) => h.clone()),
    prefixes: t.prefixes.clone(),
    groups: t.groups.map((g) => g.map((m) => m.clone())),
    groupIds: t.groupIds.clone(),
    hosts: t.hosts.clone(),
    patterns: t.patterns.clone(),
  };
}

// Whether a route's path segment is a ':name{pattern}'.
function __routerPatterned(seg: Ref<string>): boolean {
  return seg.startsWith(":") && seg.endsWith("}") && seg.includes("{");
}

// A ':name' or ':name{pattern}' segment's name.
function __routerParamName(seg: Ref<string>): string {
  const brace = seg.indexOf("{");
  return brace < 0 ? seg.slice(1) : seg.slice(1, brace);
}

// Each ':name{pattern}' segment of a split path keyed to its regex, given in the order the segments
// are written. The checker compiles them from a literal path; a path made while the program runs
// has none to give.
function __routerPatternsOf(
  split: Ref<string[]>,
  given: Ref<RegExp[]>,
): Map<string, RegExp> {
  let out = new Map<string, RegExp>();
  let next: usize = 0;
  for (const seg of split) {
    if (!__routerPatterned(seg)) continue;
    assert(
      next < given.length,
      "the pattern of '" +
        seg +
        "' is compiled while compiling, so a route with one takes its path as a string literal",
    );
    out.set(seg.clone(), given[next].clone());
    next++;
  }
  return out;
}
// A router's routes and middleware, shared so each middleware's next can hold them, and the
// handler notFound set, when one was. Each is behind a read-write lock, so requests look them up
// at once and only adding a route or middleware waits for them.
type __routerValidation = {
  limit: i64;
  handler: ValidationErrorHandler[];
};

type __routerTable = {
  routes: RwLock<__routerRoutes>;
  middleware: RwLock<__routerMiddleware[]>;
  notFound: RwLock<ServeHandler[]>;
  validation: RwLock<__routerValidation>;
};

// A value a route's handler gives or throws that makes its own response, as axum's trait does.
// A Response is given as it is, a thrown string as a 500's text, and any other error a handler
// throws as a 500 that says nothing of it.
interface IntoResponse {
  intoResponse(): Response;
}

// A value a route's handler takes as a parameter of its type, made from each request, as axum's
// extractors are. Its fromRequest may be async and may throw; what it throws is answered as what
// the handler throws is.
interface FromRequest {
  static fromRequest(req: Request): this;
}

// A running server, as serve gives it once it listens. Dropping it leaves the server running.
class HttpServer {
  port: i64;
  #stopper: AbortController;
  #ended: Channel<boolean>;
  #listeners: Lock<TlsListener[]>;
  #acme: __AcmeHandle | null;

  constructor(
    port: i64,
    stopper: AbortController,
    ended: Channel<boolean>,
    listeners?: TlsListener[],
    acme?: __AcmeHandle,
  ) {
    this.port = port;
    this.#stopper = stopper;
    this.#ended = ended;
    this.#listeners = new Lock<TlsListener[]>(listeners ?? []);
    this.#acme = acme ?? null;
  }

  // Returns the current ACME certificate status when serve() was started with tls.acme, or null.
  acmeStatus(): AcmeStatus | null {
    const h: Ref<__AcmeHandle | null> = this.#acme;
    if (h === null) return null;
    return __acmeHandleStatus(h);
  }

  // Stops the server as a shutdown signal would: nothing new is accepted, requests in flight are
  // answered and idle connections close. It returns at once; finished settles once that is done.
  stop(): void {
    this.#listeners.update((list) => {
      list.splice(0);
    });
    this.#stopper.abort();
  }

  // Reloads the TLS certificate, key, and/or client-verification CA bundle atomically on all
  // active listeners for subsequent handshakes without dropping existing connections.
  reloadTls(
    certOrOptions: string | TlsReloadOptions,
    key?: string,
    options?: TlsReloadOptions,
  ): void throws IoError {
    const active = this.#listeners.update((list): TlsListener[] => {
      let out: TlsListener[] = [];
      for (const l of list) out.push(l.clone());
      return out;
    });
    for (const l of active) {
      if (typeof certOrOptions === "string") {
        if (options !== null && options !== undefined) {
          l.reload(certOrOptions.clone(), (key ?? "").clone(), options.clone());
        } else {
          l.reload(certOrOptions.clone(), (key ?? "").clone());
        }
      } else {
        l.reload(certOrOptions.clone());
      }
    }
  }

  // Sends a message to every WebSocket connection subscribed to the room, giving how many it went
  // to.
  publish(room: string, data: string | u8[]): i64 {
    return __wsPublish(room, data, 0);
  }

  // Settles once the server has stopped and its last connection has ended; each read is a promise
  // of its own, so any number of tasks can await it.
  get finished(): Promise<void> {
    return __serveFinished(this.#ended.clone());
  }
}

// ended is closed, never sent on, so every clone's receive gives null once the server has ended.
async function __serveFinished(ended: Channel<boolean>): Promise<void> {
  await ended.receive();
}

// Serves HTTP/1.1 on hostname and port, or a socket path, each connection on a task of its own,
// and gives the running server once it listens.
async function serve(
  options: ServeOptions,
  handler: (req: Request) => Promise<Response>,
): Promise<HttpServer> throws IoError {
  if (__platformServes()) {
    // A platform's own server runs to its end here, so its handle is already finished.
    await __platformServe(options, handler);
    const over = new Channel<boolean>(1);
    over.close();
    return new HttpServer(options.port ?? 0, new AbortController(), over);
  }
  const given = options.signal !== null ? options.signal.clone() : null;
  const restarted = new AbortController();
  const stopper = new AbortController();
  const stop = AbortSignal.any([
    given ?? shutdownSignal(),
    restarted.signal,
    stopper.signal,
  ]);
  let hasTls = false;
  let cert = "";
  let key = "";
  let ca = "";
  let clientAuthMode = "0";
  let acmeHandle: __AcmeHandle | null = null;
  let opts = options;
  if (opts.tls !== null) {
    hasTls = true;
    const tls = opts.tls;
    opts.tls = null;
    ca = __tlsCaPem(tls.ca);
    clientAuthMode = __tlsClientAuthMode(
      tls.clientAuth,
      tls.requestCert,
      tls.rejectUnauthorized,
      ca,
    );
    const acmeOpts = tls.acme;
    if (acmeOpts !== null && acmeOpts !== undefined) {
      if (
        (tls.cert !== null && tls.cert !== undefined && tls.cert.length > 0) ||
        (tls.key !== null && tls.key !== undefined && tls.key.length > 0)
      ) {
        throw new IoError(
          "serve's tls.acme cannot be combined with static tls.cert or tls.key",
        );
      }
      const prepared = await __acmePrepare(acmeOpts, stop.clone());
      cert = __acmeCertPem(prepared);
      key = __acmeKeyPem(prepared);
      acmeHandle = prepared;
    } else {
      cert = tls.cert ?? "";
      key = tls.key ?? "";
      if (cert.length === 0 || key.length === 0) {
        throw new IoError(
          "serve's tls option requires both 'cert' and 'key', or 'acme'",
        );
      }
    }
  }
  return await __serveWithPrepared(
    opts,
    handler,
    restarted,
    stopper,
    stop,
    hasTls,
    cert,
    key,
    ca,
    clientAuthMode,
    acmeHandle,
  );
}

// Plain non-ACME server entrypoint used by ACME's own HTTP-01 challenge responder so
// serve -> __acmePrepare -> startHttpChallengeServer does not form an async recursion cycle.
async function __servePlain(
  options: ServeOptions,
  handler: (req: Request) => Promise<Response>,
): Promise<HttpServer> throws IoError {
  const given = options.signal !== null ? options.signal.clone() : null;
  const restarted = new AbortController();
  const stopper = new AbortController();
  const stop = AbortSignal.any([
    given ?? shutdownSignal(),
    restarted.signal,
    stopper.signal,
  ]);
  return await __serveWithPrepared(
    options,
    handler,
    restarted,
    stopper,
    stop,
    false,
    "",
    "",
    "",
    "0",
    null,
  );
}

async function __serveWithPrepared(
  options: ServeOptions,
  handler: (req: Request) => Promise<Response>,
  restarted: AbortController,
  stopper: AbortController,
  stop: AbortSignal,
  hasTls: boolean,
  cert: string,
  key: string,
  ca: string,
  clientAuthMode: string,
  acmeHandle: __AcmeHandle | null,
): Promise<HttpServer> throws IoError {
  const unix = options.unix;
  if (unix !== null && (options.port !== null || options.hostname !== null))
    throw new IoError(
      "serve takes either a 'unix' socket path or a 'port' and 'hostname', not both",
    );
  const ready = options.listener;
  if (
    ready !== null &&
    (unix !== null ||
      options.port !== null ||
      options.hostname !== null ||
      hasTls)
  )
    throw new IoError(
      "serve takes a 'listener' in place of 'port', 'hostname', 'unix' and 'tls', not beside them",
    );
  const addresses = options.listen;
  if (
    addresses !== null &&
    (unix !== null ||
      ready !== null ||
      options.port !== null ||
      options.hostname !== null)
  )
    throw new IoError(
      "serve takes 'listen' in place of 'port', 'hostname', 'unix' and 'listener', not beside them",
    );
  if (addresses !== null && addresses.length === 0)
    throw new IoError("serve's 'listen' lists no addresses; give at least one");
  const reusePort = options.reusePort === true;
  if (reusePort && (unix !== null || ready !== null))
    throw new IoError(
      "serve's reusePort shares a TCP port; it can't go beside 'unix' or 'listener'",
    );
  let hostname = "0.0.0.0";
  const h = options.hostname;
  if (h !== null) hostname = h;
  let port: i64 = 8000;
  const p = options.port;
  if (p !== null) port = p;
  let requestBytes: i64 = 0;
  let requestTasks: i64 = 0;
  let requestCpuMs: i64 = 0;
  const asked = options.limits;
  if (asked !== null) {
    requestBytes = Http1.limit(
      asked.maxRequestBytes,
      "maxRequestBytes",
      "bytes",
    );
    requestTasks = Http1.limit(
      asked.maxRequestTasks,
      "maxRequestTasks",
      "tasks",
    );
    requestCpuMs = Http1.limit(
      asked.maxRequestCpuMs,
      "maxRequestCpuMs",
      "milliseconds",
    );
  }
  const most = options.maxConnections;
  if (most !== null && most <= 0)
    throw new IoError(
      "serve's maxConnections is " +
        String(most) +
        ", but it must be positive; give it in connections",
    );
  const headMost = options.maxHeaderSize;
  if (headMost !== null && headMost <= 0)
    throw new IoError(
      "serve's maxHeaderSize is " +
        String(headMost) +
        ", but it must be positive; give it in bytes",
    );
  // A 128 MiB body limit, 16 KiB for a request's head as Node allows, a 10 second idle timeout, a
  // minute for a request's head, and 30 seconds for each write.
  const limits: __serveLimits = {
    maxBodySize: Http1.option(
      options.maxBodySize,
      134217728,
      "maxBodySize",
      "bytes",
    ),
    maxHeaderSize: headMost ?? 16384,
    headerTimeout: Http1.option(
      options.headerTimeout,
      60000,
      "headerTimeout",
      "milliseconds, or 0 for no timeout",
    ),
    idleTimeout: Http1.option(
      options.idleTimeout,
      10000,
      "idleTimeout",
      "milliseconds, or 0 for no timeout",
    ),
    writeTimeout: Http1.option(
      options.writeTimeout,
      30000,
      "writeTimeout",
      "milliseconds, or 0 for no timeout",
    ),
    secure: hasTls || ready !== null,
    clientCert: null,
    trace: options.trace !== false,
    trustProxy: __ipRanges(options.trustProxy),
    peer: "",
    server: options.server ?? "",
    requestBytes: requestBytes,
    requestTasks: requestTasks,
    requestCpuMs: requestCpuMs,
    maxConnections: most ?? 0,
    serverTiming: options.serverTiming ?? !__serveProduction(),
    error: __serveErrorOf(options.error),
  };
  if (Http1.hasBreak(limits.server))
    throw new IoError(
      "serve's server option holds a line break, which can't go in a header",
    );
  const restart = options.restart === true;
  if (restart && unix !== null)
    throw new IoError(
      "serve's restart option hands over a TCP listener; a unix socket can't be restarted yet",
    );
  if (restart && addresses !== null && addresses.length > 1)
    throw new IoError(
      "serve's restart option hands over one TCP listener; serving on several addresses can't be restarted yet",
    );
  // Each connection's handshake runs in its first read, in its own task and within the limits.
  let listeners: TlsListener[] = [];
  let names: string[] = [];
  let unixIno: i64[] | null = null;
  try {
    if (ready !== null) {
      listeners.push(ready);
      names.push(hostname);
    } else if (addresses !== null) {
      for (const a of addresses) {
        const name = a.hostname ?? "0.0.0.0";
        const targetPort = a.port ?? 8000;
        if (reusePort) __serveReusePort();
        let made: TcpListener;
        try {
          made = await TcpListener.bind(name, targetPort);
        } catch (e) {
          throw __listenBindError(name, targetPort, e);
        }
        listeners.push(
          __serveTls(
            made,
            cert.clone(),
            key.clone(),
            ca.clone(),
            clientAuthMode.clone(),
          ),
        );
        names.push(name);
      }
    } else {
      let made: TcpListener;
      if (unix !== null) {
        made = await TcpListener.unix(unix);
        let stat: i64[] = [0, 0];
        if (
          unsafe { fsh_rt_unix_inode(cString(unix), mutPtrOf(stat[0])) } !== 0
        )
          unixIno = stat;
      } else {
        if (reusePort) __serveReusePort();
        try {
          made = await TcpListener.bind(hostname, port);
        } catch (e) {
          throw __listenBindError(hostname, port, e);
        }
      }
      listeners.push(
        __serveTls(
          made,
          cert.clone(),
          key.clone(),
          ca.clone(),
          clientAuthMode.clone(),
        ),
      );
      names.push(hostname);
    }
  } catch (e) {
    if (acmeHandle !== null) __acmeStopHandle(acmeHandle);
    throw e;
  }
  let serverListeners: TlsListener[] = [];
  for (const l of listeners) serverListeners.push(l.clone());
  let renewalListeners: TlsListener[] = [];
  for (const l of listeners) renewalListeners.push(l.clone());
  let ports: i64[] = [];
  const listen = options.onListen;
  for (let i: usize = 0; i < listeners.length; i++) {
    ports.push(listeners[i].port);
    if (listen !== null)
      listen({
        hostname: unix !== null ? unix.clone() : names[i].clone(),
        port: ports[i],
      });
  }
  const bound = ports[0];
  unsafe {
    fsh_rt_restart_ready();
  }
  if (restart) spawn(__serveRestarts(bound, restarted, stop.clone()));
  let servedHandler: ServeHandler;
  if (acmeHandle !== null) {
    const chHandle = __acmeCloneHandle(acmeHandle);
    const innerHandler = handler;
    servedHandler = async (req: Request): Promise<Response> => {
      const chRes = __acmeChallengeResponse(chHandle, req);
      if (chRes !== null) return chRes;
      return await innerHandler(req);
    };
    await __acmeStartRenewal(
      __acmeCloneHandle(acmeHandle),
      renewalListeners,
      ca.clone(),
      clientAuthMode.clone(),
      stop.clone(),
    );
  } else {
    servedHandler = handler;
  }
  const boxed: ServeHandler = __proxyServed(servedHandler);
  if (limits.trace) spawn(__traceMetricsEvery(stop.clone()));
  const ended = new Channel<boolean>(1);
  const live = shared({ count: new Atomic(0) });
  const loops = shared({ open: new Atomic(listeners.length as i64) });
  // A unix socket is the only listener, so its loop alone removes the path.
  let socket = unix;
  let socketIno = unixIno;
  while (listeners.length > 0) {
    const listener = listeners.pop()!;
    const name = names.pop()!;
    const at = ports.pop()!;
    // A request with no Host header gets the server's address, an IPv6 one bracketed as in a URL,
    // or localhost, as curl sends over a socket.
    const host =
      socket !== null
        ? "localhost"
        : (name.includes(":") ? "[" + name + "]" : name) + ":" + String(at);
    spawn(
      __serveAccept(
        listener,
        boxed.clone(),
        host,
        stop.clone(),
        limits.clone(),
        socket,
        socketIno,
        ended.clone(),
        live.clone(),
        loops.clone(),
      ),
    );
    socket = null;
    socketIno = null;
  }
  if (acmeHandle !== null) {
    return new HttpServer(bound, stopper, ended, serverListeners, acmeHandle);
  }
  return new HttpServer(bound, stopper, ended, serverListeners);
}

declare function fsh_rt_tcp_reuse_port(): i32;

// Has the bind awaited next on this thread set SO_REUSEPORT; nothing may be awaited between.
function __serveReusePort(): void throws IoError {
  if (unsafe { fsh_rt_tcp_reuse_port() } === 0)
    throw new IoError(
      "serve's reusePort needs SO_REUSEPORT, which this system doesn't have",
    );
}

function __serveErrorOf(given: ServeErrorHandler | null): __serveError {
  let build: ServeErrorHandler[] = [];
  if (given !== null) build.push(given);
  return shared({ build: build });
}

// Whether NODE_ENV says the program runs in production.
function __serveProduction(): boolean {
  let env = "";
  unsafe {
    const p = fsh_rt_getenv(cString("NODE_ENV"));
    if (!p.isNull()) env = fromCString(p);
  }
  return env === "production";
}

// A dev build's tests for panics: a request whose handler panics under serve is written down as
// a test replaying it through the entry's exported app(), so the panic can be reproduced and,
// once fixed, kept from coming back.
declare function fsh_rt_panic_test_write(
  root: Ptr<u8>,
  name: Ptr<u8>,
  text: Ptr<u8>,
  length: i64,
): i64;

// What a request a panic test replays holds, kept before its handler's task takes it.
type __PanicRequest = {
  method: string;
  target: string;
  headers: string[][];
  body: u8[];
};

// The headers and query parameters std:cassette scrubs, whose values a panic test doesn't keep,
// and the headers it leaves out, which the test client's request sets or doesn't need.
const __PANIC_SCRUBBED_HEADERS = [
  "authorization",
  "cookie",
  "proxy-authorization",
  "set-cookie",
  "x-api-key",
  "x-auth-token",
];
const __PANIC_SCRUBBED_PARAMS = [
  "access_token",
  "api_key",
  "apikey",
  "client_secret",
  "password",
  "secret",
  "token",
];
const __PANIC_DROPPED_HEADERS = [
  "host",
  "content-length",
  "connection",
  "transfer-encoding",
  "keep-alive",
  "upgrade",
];

// Where a dev build writes its panic tests: the package root, then on a line of its own the entry
// file's path from it; empty in a release build or one whose entry exports no app, which writes
// none. Its text differs per program, so the build counts this function as the program's own.
function __panicTestsPlace(): string {
  return __panicTestsText();
}

// Codegen writes the place's text in place of this call.
function __panicTestsText(): string {
  return "";
}

// The request as a panic test would replay it, or null when the build writes no panic tests.
function __panicKeep(
  method: Ref<string>,
  target: Ref<string>,
  headers: Ref<Headers>,
  body: Ref<u8[]>,
): __PanicRequest | null {
  if (__panicTestsPlace() === "") return null;
  let kept: string[][] = [];
  for (let i: usize = 0; i < headers.names.length; i++) {
    const name = headers.names[i]!;
    if (__PANIC_DROPPED_HEADERS.includes(name)) continue;
    kept.push([
      name.clone(),
      __PANIC_SCRUBBED_HEADERS.includes(name)
        ? "[scrubbed]"
        : headers.__values[i]!.clone(),
    ]);
  }
  return {
    method: method.clone(),
    target: __panicScrubbedTarget(target),
    headers: kept,
    body: body.clone(),
  };
}

// The target with the values of the query parameters std:cassette scrubs made [scrubbed].
function __panicScrubbedTarget(target: Ref<string>): string {
  const q = target.indexOf("?");
  if (q < 0) return target.clone();
  let out = target.slice(0, q + 1);
  const pairs = target.slice(q + 1).split("&");
  for (let i: usize = 0; i < pairs.length; i++) {
    const pair = pairs[i]!;
    if (i > 0) out += "&";
    const eq = pair.indexOf("=");
    const name = eq < 0 ? pair.clone() : pair.slice(0, eq);
    out +=
      eq >= 0 && __PANIC_SCRUBBED_PARAMS.includes(name.toLowerCase())
        ? name + "=[scrubbed]"
        : pair.clone();
  }
  return out;
}

// The test's file name, <method>-<slug>-<hash>.fsh: the path made a slug, and FNV-1a over the
// method, target, body and panic, so one panic of one request is written once.
function __panicTestName(req: Ref<__PanicRequest>, panic: Ref<string>): string {
  const q = req.target.indexOf("?");
  const path = (
    q < 0 ? req.target.clone() : req.target.slice(0, q)
  ).toLowerCase();
  let slug = "";
  for (let i: usize = 0; i < path.length; i++) {
    const c = path.charCodeAt(i) as i64;
    const kept = (c >= 97 && c <= 122) || (c >= 48 && c <= 57);
    if (kept) slug += path.charAt(i as i64);
    else if (slug.length > 0 && !slug.endsWith("-")) slug += "-";
    if (slug.length >= 40) break;
  }
  while (slug.endsWith("-")) slug = slug.slice(0, -1);
  if (slug === "") slug = "root";
  let h: i64 = 2166136261;
  for (const part of [
    new TextEncoder().encode(req.method),
    new TextEncoder().encode(req.target),
    req.body.clone(),
    new TextEncoder().encode(panic),
  ]) {
    for (const b of part) h = ((h ^ (b as i64)) * 16777619) % 4294967296;
    h = ((h ^ 255) * 16777619) % 4294967296;
  }
  return (
    req.method.toLowerCase() +
    "-" +
    slug +
    "-" +
    __traceHex([h]).slice(8) +
    ".fsh"
  );
}

// The test's text: the request built as it came, scrubbed, sent through the entry's app() by the
// test client, expecting the panic.
function __panicTestText(
  req: Ref<__PanicRequest>,
  panic: Ref<string>,
  entry: Ref<string>,
): string {
  const q = req.target.indexOf("?");
  const path = q < 0 ? req.target.clone() : req.target.slice(0, q);
  let out =
    "// A request whose handler panicked under serve in a dev build, replayed through the app's\n";
  out +=
    "// router. It expects the panic until the handler is fixed; then assert the response instead.\n";
  out += 'import { testClient } from "std:testclient";\n';
  out += "import { app } from " + JSON.stringify("../../" + entry) + ";\n\n";
  out +=
    "test(" +
    JSON.stringify(req.method + " " + path + " panics") +
    ", async () => {\n";
  let init = "method: " + JSON.stringify(req.method);
  if (req.headers.length > 0) {
    out += "  let headers = new Headers();\n";
    for (const pair of req.headers)
      out +=
        "  headers.append(" +
        JSON.stringify(pair[0]!) +
        ", " +
        JSON.stringify(pair[1]!) +
        ");\n";
    init += ", headers";
  }
  if (req.body.length > 0 && req.method !== "GET" && req.method !== "HEAD") {
    const text = new TextDecoder().decode(req.body);
    init +=
      ", body: " +
      (text.includes("�")
        ? "u8.fromBase64(" + JSON.stringify(req.body.toBase64()) + ")"
        : JSON.stringify(text));
  }
  out +=
    "  const req = new Request(" +
    JSON.stringify("http://localhost" + req.target) +
    ", { " +
    init +
    " });\n";
  out += "  const client = testClient(app());\n";
  out += "  const panic = await client.panicOf(req);\n";
  out += "  const expected = " + JSON.stringify(panic) + ";\n";
  out +=
    '  assert(panic === expected, "expected the handler to panic with: " + expected + "\\nbut it " + (panic === "" ? "answered" : "panicked with: " + panic));\n';
  out += "});\n";
  return out;
}

// Writes the test for a request whose handler panicked, and says where; a file already there for
// the same panic is kept.
function __panicWrite(req: Ref<__PanicRequest>, panic: Ref<string>): void {
  const place = __panicTestsPlace();
  const line = place.indexOf("\n");
  if (line < 0) return;
  const root = place.slice(0, line);
  const name = __panicTestName(req, panic);
  const text = new TextEncoder().encode(
    __panicTestText(req, panic, place.slice(line + 1)),
  );
  const wrote = unsafe {
    fsh_rt_panic_test_write(
      cString(root),
      cString(name),
      ptrOf(text[0]),
      text.length as i64,
    )
  };
  if (wrote === 1)
    console.error(
      "serve: wrote tests/panics/" +
        name +
        " to replay the request whose handler panicked",
    );
  else if (wrote < 0)
    console.error(
      "serve: couldn't write tests/panics/" +
        name +
        " under " +
        root +
        " to replay the request whose handler panicked",
    );
}

// A listener serving TLS with serve's tls option's PEM certificate chain, key, and optional
// client-verification CA and mode, when cert isn't "", failing when they can't be used.
function __serveTls(
  made: TcpListener,
  cert: string,
  key: string,
  ca: string,
  mode: string,
): TlsListener throws IoError {
  let listener = made;
  if (cert.length > 0) {
    const packed = __tlsPackServerKey(key.clone(), mode.clone(), ca.clone());
    const why = listener.listenTls(cert.clone(), packed);
    if (why.length > 0)
      throw new IoError("serve can't use its tls option: " + why);
  }
  return __tlsListenerOf(listener, cert, key, ca, mode);
}

// A handler answering every request with a 308 to the same path and query over HTTPS on port, 443
// by default, for a server on port 80 beside the HTTPS one. A request with no usable Host gets a
// 400, since there is nowhere to send it.
function httpsRedirect(port?: i64): ServeHandler {
  const to = port ?? 443;
  return async (req: Request) => {
    const host = __routerHostOf(req);
    if (!/^[a-z0-9.:\[\]-]+$/.test(host))
      return new Response("Bad Request\n", { status: 400 });
    const at = req.url.indexOf("://");
    const rest = at < 0 ? req.url.clone() : req.url.slice(at + 3);
    const slash = rest.indexOf("/");
    const target = slash < 0 ? "/" : rest.slice(slash);
    let res = new Response(null, { status: 308 });
    res.headers.set(
      "location",
      "https://" + host + (to === 443 ? "" : ":" + String(to)) + target,
    );
    return res;
  };
}

// How many servers are draining: they have stopped accepting and wait for their last requests.
// std:health's /readyz fails while any is.
const __serveDraining = new Atomic(0);

// Uncounts a connection when its task ends. A panic in a streamed body comes in that task, whose
// watcher still holds the connection, so it is shut for the client to see the body cut short.
class __ServeCounted {
  live: shared<{ count: Atomic<i64> }>;
  conn: TcpStream;
  over: boolean = false;
  constructor(live: shared<{ count: Atomic<i64> }>, conn: TcpStream) {
    this.live = live;
    this.conn = conn;
  }
  [Symbol.dispose]() {
    if (!this.over) this.conn.shutdown("both");
    this.live.count.sub(1);
  }
}

// serve's accept loop, until its stop signal, then the drain: ended closes once the last
// connection has ended and the last requests' spans are sent.
// With several listeners, each has a loop of its own, and the last to stop drains for them all.
declare function fsh_rt_unix_inode(path: Ptr<u8>, out: MutPtr<i64>): i32;
declare function fsh_rt_unix_unlink_inode(
  path: Ptr<u8>,
  dev: i64,
  ino: i64,
): void;

async function __serveAccept(
  listener: TlsListener,
  boxed: ServeHandler,
  host: string,
  stop: AbortSignal,
  limits: __serveLimits,
  unix: string | null,
  unixIno: i64[] | null,
  ended: Channel<boolean>,
  live: shared<{ count: Atomic<i64> }>,
  loops: shared<{ open: Atomic<i64> }>,
): Promise<void> {
  {
    // The listener closes as this block ends, so no one new waits while connections drain, unless
    // the program holds a clone of the one it gave.
    const open = listener;
    while (true) {
      try {
        const conn = await open.accept(stop.clone());
        if (
          limits.maxConnections > 0 &&
          live.count.load() >= limits.maxConnections
        ) {
          spawn(Http1.shed(conn, limits.writeTimeout));
          continue;
        }
        live.count.add(1);
        spawn(
          Http1.tracked(
            conn,
            boxed.clone(),
            host,
            stop.clone(),
            live.clone(),
            limits.clone(),
          ),
        );
      } catch (e) {
        if (e instanceof AbortError) break;
        // Out of file descriptors, say: those in use free up as connections end.
        await sleep(50);
      }
    }
  }
  if (unix !== null && unixIno !== null) {
    unsafe {
      fsh_rt_unix_unlink_inode(cString(unix), unixIno[0], unixIno[1]);
    }
  }
  if (loops.open.sub(1) > 1) return;
  __serveDraining.add(1);
  // ponytail: polls until the last connection ends; a wait group would wake at once.
  while (live.count.load() > 0) await sleep(10);
  __serveDraining.sub(1);
  // The last requests' spans go out before finished settles, since the program may end right after.
  if (limits.trace && __traceOn()) await __traceSend();
  ended.close();
}

declare function fsh_rt_budget_new(
  maxBytes: i64,
  maxTasks: i64,
  maxCpuMs: i64,
): i64;
declare function fsh_rt_budget_enter(budget: i64): void;
declare function fsh_rt_budget_over(budget: i64): i64;
declare function fsh_rt_budget_release(budget: i64): void;
declare function fsh_rt_budget_answer(budget: i64): void;
declare function fsh_rt_budget_answered(budget: i64): i64;
declare function fsh_rt_budget_current(): i64;
declare function fsh_rt_budget_cost(budget: i64, out: MutPtr<i64>): void;

// What the request or measured task running now has spent so far: bytes allocated, allocations,
// tasks spawned besides its first, and CPU nanoseconds; empty outside one.
function __costNow(): i64[] {
  const budget = unsafe { fsh_rt_budget_current() };
  if (budget === 0) return [];
  let out: i64[] = [0, 0, 0, 0];
  unsafe {
    fsh_rt_budget_cost(budget, mutPtrOf(out[0]));
  }
  return out;
}
declare function fsh_rt_restart_ready(): void;
declare function fsh_rt_restart_spawn(port: i64): i64;
declare function fsh_rt_restart_wait(fd: i64, ms: i64): i64;
declare function fsh_rt_signal_listen(n: i64): i64;
declare function fsh_rt_signal_count(n: i64): i64;
declare function fsh_rt_signal_name(n: i64): Ptr<u8>;

// Each SIGUSR2 while the server runs starts the program again on its listener, and once the new
// process listens, stops this one's accepting through done.
// ponytail: looks for the signal every 100 ms; a wake from the signal's thread would be sooner.
async function __serveRestarts(
  port: i64,
  done: AbortController,
  stop: AbortSignal,
): Promise<void> {
  let usr2: i64 = 0;
  for (let n: i64 = 1; n < 65; n++)
    if (
      unsafe {
        !fsh_rt_signal_name(n).isNull() &&
          fromCString(fsh_rt_signal_name(n)) === "SIGUSR2"
      }
    )
      usr2 = n;
  let seen = unsafe { fsh_rt_signal_listen(usr2) };
  while (true) {
    try {
      await sleep(100, stop);
    } catch (e) {
      return;
    }
    const now = unsafe { fsh_rt_signal_count(usr2) };
    if (now <= seen) continue;
    seen = now;
    const ready = unsafe { fsh_rt_restart_spawn(port) };
    if (ready < 0) {
      console.error(
        "serve: the program couldn't be started again for a restart, so this one keeps serving",
      );
      continue;
    }
    const said = await spawnBlocking(
      () => unsafe { fsh_rt_restart_wait(ready, 60000) },
    );
    if (said === 1) {
      done.abort();
      return;
    }
    console.error(
      said === 0
        ? "serve: the new process ended before it listened, so this one keeps serving"
        : "serve: the new process didn't listen within a minute and was stopped, so this one keeps serving",
    );
  }
}

// An address range serve's trustProxy names: its eight 16-bit pieces and how many leading bits
// of them an address must share to be in it.
type __ipRange = { pieces: i64[]; bits: i64 };

// trustProxy's entries as ranges, each an address or a CIDR range; serve refuses any other text.
function __ipRanges(given: string[] | null): __ipRange[] throws IoError {
  let ranges: __ipRange[] = [];
  if (given === null) return ranges;
  for (const entry of given) {
    const slash = entry.indexOf("/");
    const text = slash < 0 ? entry : entry.slice(0, slash);
    const pieces = __ipPieces(text);
    const v4 = !text.includes(":");
    const most: i64 = v4 ? 32 : 128;
    let bits = most;
    if (slash >= 0) {
      const count = entry.slice(slash + 1);
      bits = count.length > 0 && count.length <= 3 ? Http1.digits(count) : -1;
    }
    if (pieces.length === 0 || bits < 0 || bits > most)
      throw new IoError(
        "serve's trustProxy has '" +
          entry +
          "', which isn't an IP address or a CIDR range like '10.0.0.0/8' or 'fd00::/8'",
      );
    ranges.push({ pieces: pieces, bits: v4 ? bits + 96 : bits });
  }
  return ranges;
}

// An IP address's eight 16-bit pieces, an IPv4 one as IPv4-mapped IPv6 so either form of it
// matches, or none when the text is neither.
function __ipPieces(text: string): i64[] {
  if (text.includes(":")) return __urlIpv6(__urlPoints(text));
  const none: i64[] = [];
  const parts = text.split(".");
  if (parts.length !== 4) return none;
  let address: i64 = 0;
  for (const part of parts) {
    // Only plain decimal, as Node's isIPv4 reads one: no octal or hexadecimal parts.
    if (
      part.length === 0 ||
      part.length > 3 ||
      (part.length > 1 && part.startsWith("0"))
    )
      return none;
    const n = Http1.digits(part);
    if (n < 0 || n > 255) return none;
    address = address * 256 + n;
  }
  return [0, 0, 0, 0, 0, 65535, address >> 16, address & 65535];
}

function __ipTrusted(text: string, ranges: Ref<__ipRange[]>): boolean {
  const address = __ipPieces(text);
  if (address.length === 0) return false;
  for (const range of ranges) {
    let fits = true;
    let left = range.bits;
    for (let i: usize = 0; i < 8 && left > 0; i++) {
      const shift = left >= 16 ? 0 : 16 - left;
      if (address[i] >> shift !== range.pieces[i] >> shift) fits = false;
      left -= 16;
    }
    if (fits) return true;
  }
  return false;
}

// The client's address, as Express's trust proxy finds it: from the peer back through each
// X-Forwarded-For hop, right to left, the first that isn't trusted, or the leftmost when all are.
// The header is read only when some proxy is trusted, since any client can send it.
function __clientAddr(
  peer: string,
  headers: Ref<Headers>,
  trusted: Ref<__ipRange[]>,
): string {
  if (trusted.length === 0) return peer;
  const forwarded = headers.get("x-forwarded-for");
  if (forwarded === null) return peer;
  const hops = forwarded.split(",");
  let address = peer;
  let at = hops.length;
  while (at > 0 && __ipTrusted(address, trusted)) {
    at--;
    address = hops[at].trim();
  }
  return address;
}

// What a request's head says: its request line and headers.
class HttpHead {
  method: string;
  target: string;
  version: string;
  headers: Headers;
  constructor(
    method: string,
    target: string,
    version: string,
    headers: Headers,
  ) {
    this.method = method;
    this.target = target;
    this.version = version;
    this.headers = headers;
  }
}

// One connection's requests, one after another while both sides keep it open. A request's head
// must arrive within headerTimeout of the connection opening or the last response, and with no
// byte of it yet the connection also closes after idleTimeout; a body must keep arriving, with
// no gap between reads longer than idleTimeout. A request that stalls once begun gets a 408.
async function serveConnection(
  conn: TcpStream,
  handler: ServeHandler,
  host: string,
  stop: AbortSignal,
  limits: __serveLimits,
): Promise<void> {
  let buffer: u8[] = [];
  try {
    // A client speaking HTTP/2, by prior knowledge or once ALPN chose it, opens with its preface.
    const opening = await Http1.readBy(
      conn,
      stop,
      Http1.sooner(
        Http1.after(limits.headerTimeout),
        Http1.after(limits.idleTimeout),
      ),
    );
    if (opening === null || opening.length === 0) return;
    if (limits.secure) {
      limits.clientCert = __tlsClientCert(conn);
    }
    buffer = opening;
    if (Http2.prefaceSoFar(buffer)) {
      await Http2.serve(conn, buffer, handler, host, stop, limits);
      return;
    }
    while (true) {
      buffer = Http1.skipBlank(buffer);
      const headBy = Http1.after(limits.headerTimeout);
      const idleBy = Http1.after(limits.idleTimeout);
      let end = Http1.headEnd(buffer, 0);
      while (end < 0) {
        if ((buffer.length as i64) > limits.maxHeaderSize) {
          await Http1.refuse(conn, 431, limits.writeTimeout);
          return;
        }
        const started = buffer.length > 0;
        const got = await Http1.readBy(
          conn,
          stop,
          started ? headBy : Http1.sooner(headBy, idleBy),
        );
        if (got === null) {
          if (started) await Http1.refuse(conn, 408, limits.writeTimeout);
          return;
        }
        if (got.length === 0) return;
        const from = (buffer.length as i64) - 3;
        Http1.append(buffer, got);
        buffer = Http1.skipBlank(buffer);
        end = Http1.headEnd(buffer, from < 0 ? 0 : from);
      }
      if (end > limits.maxHeaderSize) {
        await Http1.refuse(conn, 431, limits.writeTimeout);
        return;
      }
      const head = Http1.parseHead(
        new TextDecoder().decode(Http1.take(buffer, 0, end)),
      );
      if (head === null) {
        await Http1.refuse(conn, 400, limits.writeTimeout);
        return;
      }
      buffer = Http1.take(buffer, end + 4, buffer.length as i64);
      const coding = head.headers.get("transfer-encoding");
      const refusal = coding === null ? 0 : Http1.codingRefusal(coding, head);
      if (refusal > 0) {
        await Http1.refuse(conn, refusal, limits.writeTimeout);
        return;
      }
      const length = coding === null ? Http1.contentLength(head.headers) : 0;
      if (length < 0) {
        await Http1.refuse(conn, 400, limits.writeTimeout);
        return;
      }
      if (length > limits.maxBodySize) {
        await Http1.refuse(conn, 413, limits.writeTimeout);
        return;
      }
      // The Host header names the server and nothing else, and HTTP/1.1 requires one.
      let authority = host;
      const named = head.headers.get("host");
      if (named !== null) authority = named;
      if (
        (named === null && head.version === "HTTP/1.1") ||
        !Http1.isHost(authority)
      ) {
        await Http1.refuse(conn, 400, limits.writeTimeout);
        return;
      }
      const expect = head.headers.get("expect");
      if (
        (length > 0 || coding !== null) &&
        head.version === "HTTP/1.1" &&
        expect !== null &&
        expect.toLowerCase() === "100-continue"
      ) {
        await Http1.writeWithin(
          conn,
          new TextEncoder().encode("HTTP/1.1 100 Continue\r\n\r\n"),
          limits.writeTimeout,
        );
      }
      let body: u8[] = [];
      if (coding !== null) {
        const read = await Http1.unchunk(conn, buffer, body, stop, limits);
        if (read > 0) await Http1.refuse(conn, read, limits.writeTimeout);
        if (read !== 0) return;
      } else {
        while ((buffer.length as i64) < length) {
          const got = await Http1.readBy(
            conn,
            stop,
            Http1.after(limits.idleTimeout),
          );
          if (got === null) {
            await Http1.refuse(conn, 408, limits.writeTimeout);
            return;
          }
          if (got.length === 0) return;
          Http1.append(buffer, got);
        }
        // The buffer becomes the body, so a large one isn't copied; what came after it is kept.
        body = buffer;
        buffer = body.splice(length);
      }
      const keep = Http1.keepAlive(head);
      const method = head.method;
      const version = head.version;
      // RFC 9110 has Range read for a GET alone.
      const range = method === "GET" ? head.headers.get("range") : null;
      const ifRange = head.headers.get("if-range");
      // While the handler waits, a watcher aborts the request's signal if the client goes away, and
      // under serve's limits, so does the request's budget going over. Every request has a budget,
      // which counts what it costs for std:log and std:metrics; its limits are 0 for none.
      const client = new AbortController();
      const limited =
        limits.requestBytes > 0 ||
        limits.requestTasks > 0 ||
        limits.requestCpuMs > 0;
      const budget: i64 = unsafe {
        fsh_rt_budget_new(
          limits.requestBytes,
          limits.requestTasks,
          limits.requestCpuMs,
        )
      };
      const signal = limited
        ? AbortSignal.any([client.signal, __budgetSignal(budget)])
        : client.signal;
      let watching: __serveWatch | null = null;
      // The body is set after, not passed in init, which would copy it.
      // A dev build keeps the request to write a test replaying it should its handler panic.
      const replay = __panicKeep(method, head.target, head.headers, body);
      let req = new Request(
        (limits.secure ? "https://" : "http://") + authority + head.target,
        { method: method, headers: head.headers, signal: signal.clone() },
      );
      req.__setBody(body);
      req.remoteAddr = __clientAddr(
        limits.peer,
        req.headers,
        limits.trustProxy,
      );
      req.clientCertificate =
        limits.clientCert !== null ? limits.clientCert.clone() : null;
      // The request's span is current only while the handler's task is made, which so starts
      // under it: this task goes on to the connection's next request.
      let traced: __traceRecord[] = [];
      let outer: i64[] = [];
      if (limits.trace && __traceOn()) {
        outer = __traceWords();
        traced.push(__traceRequest(req));
      }
      // The handler runs as a task of its own, so a panic in it ends only that task: its client
      // gets serve's error response, or a bare 500, the connection closes, and the server goes on
      // serving.
      // The budget is entered only while the handler's task is made, which so holds it and hands
      // it to every task it spawns; the budget's own count is released once the handler answers.
      let errHeaders: Record<string, string> = {};
      if (__errorsWantsHeaders()) {
        for (const [k, v] of req.headers.entries()) {
          errHeaders[k] = v;
        }
      }
      const errScope = __errorsBeginRequest(
        req.method.clone(),
        req.url.clone(),
        req.remoteAddr.clone(),
        errHeaders,
      );
      let res: Response;
      try {
        unsafe {
          fsh_rt_budget_enter(budget);
        }
        const running = spawn(Http1.handle(handler.clone(), req));
        unsafe {
          fsh_rt_budget_enter(0);
        }
        __errorsDetachRequest(errScope);
        if (traced.length > 0) __traceEnter(outer);
        // A handler that answers without waiting has by the time this goes on, and needs no watcher.
        await yieldNow();
        const answered = unsafe { fsh_rt_budget_answered(budget) };
        if (answered === 0) watching = Http1.watched(conn, client);
        res = await running.join();
        __errorsEndRequest(errScope);
      } catch (e) {
        const spent = Http1.budgetSpent(budget);
        if (spent === 0)
          __errorsPanickedIn(
            errScope,
            e.message.clone(),
            method.clone(),
            head.target.split("?")[0],
          );
        else __errorsEndRequest(errScope);
        if (spent === 0 && replay !== null) __panicWrite(replay, e.message);
        let failed: Response;
        if (spent > 0) failed = Http1.overBudget(spent);
        else failed = await Http1.panicked(limits.error, e);
        __traceServed(traced, failed.status);
        await Http1.unwatched(watching);
        await Http1.send(
          conn,
          failed,
          method === "HEAD",
          true,
          version,
          limits.writeTimeout,
          stop,
        );
        await Http1.linger(conn, limits.writeTimeout);
        return;
      }
      const spent = Http1.budgetSpent(budget);
      if (res.__dropped() && spent === 0) {
        if (traced.length > 0) __traceServed(traced, 0);
        await Http1.unwatched(watching);
        return;
      }
      if (spent > 0) res = Http1.overBudget(spent);
      Http1.identify(res, limits.server, limits.serverTiming);
      Http1.ranged(res, range, ifRange);
      // The span ends here, before the response is written, so one place ends it however the
      // response goes out: its status is the handler's, or the 500 an unsendable one becomes.
      // ponytail: a streamed body's time isn't in the span, and an upgrade refused for its HTTP
      // version is recorded as the handler's 101; end the span where each response is written if
      // either matters.
      if (traced.length > 0)
        __traceServed(traced, Http1.sendable(res) ? res.status : 500);
      // A WebSocket route's 101 hands the connection to its session, which keeps it to the end.
      // Bytes the client sent past the request go to the session, though it shouldn't send any
      // before the 101.
      const upgrade = res.__upgrade();
      if (upgrade !== null && res.status === 101 && Http1.fieldsSendable(res)) {
        const early = await Http1.unwatched(watching);
        // RFC 6455 upgrades HTTP/1.1 and later only.
        if (version !== "HTTP/1.1") {
          await Http1.refuse(conn, 400, limits.writeTimeout);
          return;
        }
        Http1.append(buffer, early);
        const sent = await Http1.put(
          conn,
          Http1.headText(res, "connection: Upgrade\r\n", false, "HTTP/1.1"),
          stop,
          limits.writeTimeout,
        );
        if (sent) await upgrade(conn.clone(), buffer, stop.clone());
        return;
      }
      const said = res.headers.get("connection");
      const close =
        !keep ||
        stop.aborted ||
        spent > 0 ||
        (said !== null && Http1.hasToken(said, "close"));
      // A streamed body is taken out of the response; one that won't be sent is dropped unstarted.
      const byteStream = res.__byteStream();
      if (
        byteStream !== null &&
        Http1.sendable(res) &&
        res.status !== 204 &&
        res.status !== 304
      ) {
        let chunks = byteStream.__values();
        if (watching === null) watching = Http1.watched(conn, client);
        const open = await Http1.streamBytes(
          conn,
          res,
          chunks,
          method === "HEAD",
          close,
          version,
          signal,
          stop,
          limits.writeTimeout,
        );
        const early = await Http1.unwatched(watching);
        if (!open) {
          if (close || stop.aborted)
            await Http1.linger(conn, limits.writeTimeout);
          return;
        }
        Http1.append(buffer, early);
        continue;
      }
      const stream = res.__stream();
      if (
        stream !== null &&
        Http1.sendable(res) &&
        res.status !== 204 &&
        res.status !== 304
      ) {
        let pieces = stream;
        if (watching === null) watching = Http1.watched(conn, client);
        const open = await Http1.stream(
          conn,
          res,
          pieces,
          method === "HEAD",
          close,
          version,
          signal,
          stop,
          limits.writeTimeout,
        );
        // The watcher holds the connection too, so it is stopped however the stream ended.
        const early = await Http1.unwatched(watching);
        if (!open) {
          if (close || stop.aborted)
            await Http1.linger(conn, limits.writeTimeout);
          return;
        }
        Http1.append(buffer, early);
        continue;
      }
      const early = await Http1.unwatched(watching);
      Http1.append(buffer, early);
      const stored = res.__stored();
      if (
        stored !== null &&
        method !== "HEAD" &&
        Http1.sendable(res) &&
        res.status !== 204 &&
        res.status !== 304
      ) {
        await Http1.sendStored(
          conn,
          stored,
          Http1.responseText(res, false, close, version),
          stop,
          limits.writeTimeout,
        );
        if (close) {
          await Http1.linger(conn, limits.writeTimeout);
          return;
        }
        continue;
      }
      // A response that can't be sent as it stands, like a header value holding a line break,
      // goes out as a 500 instead.
      if (Http1.sendable(res))
        await Http1.send(
          conn,
          res,
          method === "HEAD",
          close,
          version,
          limits.writeTimeout,
          stop,
        );
      else
        await Http1.send(
          conn,
          new Response("Internal Server Error\n", { status: 500 }),
          false,
          close,
          version,
          limits.writeTimeout,
          stop,
        );
      if (close) {
        await Http1.linger(conn, limits.writeTimeout);
        return;
      }
    }
  } catch (e) {
    return;
  }
}

// Routes requests by method and path, as Hono and Express do: the first route matching both
// runs, ':name' segments match any one segment, a last '*' segment matches the rest, a path
// routed only for other methods gets a 405 with Allow, or a 204 for OPTIONS, and a request no
// route matches gets a 404 or what notFound's handler gives.
// ponytail: each request walks every route in order; a tree of segments would scale further.
// The :name segments of a route's path, each a string, as a handler at that path reads them
// through req.params.
type RouteParams<P> = { [K in __RouteParamNames<P>]: string };
type __RouteParamNames<S> = S extends `${infer A}/${infer B}`
  ? __RouteParamNames<A> | __RouteParamNames<B>
  : S extends `:${infer N}{${infer _Pattern}}`
    ? N
    : S extends `:${infer N}`
      ? N
      : never;

const __routerNextId = new Atomic(1);

class Router {
  private id: i64;
  private table: shared<__routerTable>;
  // The innermost next, which runs the routes. Holding a Dyn also keeps a Router from being
  // cloned, since clones would share one table.
  private inner: __routerNext;
  // The API versions added, oldest first, each with the routes its prefix serves, unmounted.
  private versions: __routerVersion[];

  constructor(options?: RouterOptions) {
    this.id = __routerNextId.add(1);
    // Named first: an empty array literal for a field of callables is typed 'never[]'.
    const handlers: ServeHandler[] = [];
    const groups: __routerMiddleware[][] = [];
    const groupIds: i64[][] = [];
    const strictSlash = options !== null && options.strictSlash === true;
    const caseSensitive = options === null || options.caseSensitive !== false;
    const ends: usize[][] = [[]];
    const dynamic: usize[] = [];
    const routes: __routerRoutes = {
      methods: [],
      paths: [],
      handlers: handlers,
      prefixes: [],
      groups: groups,
      groupIds: groupIds,
      hosts: [],
      strictSlash: strictSlash,
      caseSensitive: caseSensitive,
      edges: new Map<string, usize>(),
      ends,
      dynamic,
      patterns: new Map<string, RegExp>(),
    };
    const middleware: __routerMiddleware[] = [];
    const missing: ServeHandler[] = [];
    const maxValidationErrors =
      options !== null &&
      options.maxValidationErrors !== null &&
      options.maxValidationErrors! > 0
        ? options.maxValidationErrors!
        : 50;
    const validationHandlers: ValidationErrorHandler[] = [];
    const table = shared<__routerTable>({
      routes: new RwLock<__routerRoutes>(routes),
      middleware: new RwLock<__routerMiddleware[]>(middleware),
      notFound: new RwLock<ServeHandler[]>(missing),
      validation: new RwLock<__routerValidation>({
        limit: maxValidationErrors,
        handler: validationHandlers,
      }),
    });
    const held = table.clone();
    this.table = table;
    this.inner = Router.routing(held, 1);
    const versions: __routerVersion[] = [];
    this.versions = versions;
  }

  // Routes a request from the first route, with no middleware but the routes' own groups', as
  // its depth-th re-route.
  private static routing(
    table: shared<__routerTable>,
    depth: i64,
  ): __routerNext {
    return async (r: Request) => {
      const res = await Router.dispatch(table.clone(), r, 0, depth);
      return res;
    };
  }

  // Wraps every route and the 404, whenever it is added; the first added runs outermost.
  // `options.security` marks the OpenAPI security scheme a custom middleware enforces, or "none".
  use(this: Mut<this>, middleware: __routerMiddleware, _options?: UseOptions) {
    this.table.middleware.update((m) => {
      m.push(middleware);
    });
  }

  // The handler answering what no route takes, in place of the plain 404, as Hono's app.notFound.
  notFound(this: Mut<this>, handler: ServeHandler) {
    this.table.notFound.update((n) => {
      n.splice(0);
      n.push(handler);
    });
  }

  // The handler formatting a typed route's 400 or 415 problem details into a Response, in place
  // of the default application/problem+json answer.
  onValidationError(this: Mut<this>, handler: ValidationErrorHandler) {
    this.table.validation.update((v) => {
      v.handler.splice(0);
      v.handler.push(handler);
    });
  }

  // A ':name{pattern}' segment matches only a value the whole pattern matches, as Hono's do; the
  // checker writes `patterns`, compiled from the path, in the order they are written.
  get(
    this: Mut<this>,
    path: string,
    handler: ServeHandler,
    patterns?: RegExp[],
  ) {
    this.add("GET", path, handler, patterns);
  }
  post(
    this: Mut<this>,
    path: string,
    handler: ServeHandler,
    patterns?: RegExp[],
  ) {
    this.add("POST", path, handler, patterns);
  }
  put(
    this: Mut<this>,
    path: string,
    handler: ServeHandler,
    patterns?: RegExp[],
  ) {
    this.add("PUT", path, handler, patterns);
  }
  patch(
    this: Mut<this>,
    path: string,
    handler: ServeHandler,
    patterns?: RegExp[],
  ) {
    this.add("PATCH", path, handler, patterns);
  }
  delete(
    this: Mut<this>,
    path: string,
    handler: ServeHandler,
    patterns?: RegExp[],
  ) {
    this.add("DELETE", path, handler, patterns);
  }
  // A route for every method.
  all(
    this: Mut<this>,
    path: string,
    handler: ServeHandler,
    patterns?: RegExp[],
  ) {
    this.add("", path, handler, patterns);
  }

  // A route for a method, in any case, or a router mounted under a path prefix, as Hono's
  // app.route does: its routes join this one's in place, under the prefix, its middleware
  // running inside this one's for its routes alone.
  route(
    this: Mut<this>,
    method: string,
    path: string,
    handler: ServeHandler,
  ): void;
  route(this: Mut<this>, prefix: string, router: Router): void;
  route(
    this: Mut<this>,
    a: string,
    b: string | Router,
    ...handler: ServeHandler[]
  ): void {
    if (typeof b !== "string") {
      this.mount(a, b, "");
      return;
    }
    for (const h of handler) this.add(a, b, h.clone());
  }

  // Every route in the order it was added, a mounted router's at its path under the prefix. As
  // Hono's app.routes, a route for every method is "ALL"; a static route is a prefix.
  routes(): { method: string; path: string; prefix: boolean }[] {
    return this.table.routes.read((t) => {
      let out: { method: string; path: string; prefix: boolean }[] = [];
      for (let i = 0; i < t.paths.length; i++) {
        const path = t.paths[i].join("/");
        const method: string =
          t.methods[i] === "" ? "ALL" : t.methods[i].clone();
        out.push({
          method: method,
          path: path === "" ? "/" : path,
          prefix: t.prefixes[i],
        });
      }
      return out;
    });
  }

  // A path without a leading '/' gets one.
  private add(
    this: Mut<this>,
    method: string,
    path: string,
    handler: ServeHandler,
    patterns?: RegExp[],
  ) {
    const upper = method.toUpperCase();
    const split = (path.startsWith("/") ? path : "/" + path).split("/");
    const none: __routerMiddleware[] = [];
    const noIds: i64[] = [];
    let given: RegExp[] = [];
    if (patterns !== undefined) given = patterns!;
    const compiled = __routerPatternsOf(split, given);
    this.table.routes.update((t) => {
      for (const [seg, re] of compiled) t.patterns.set(seg.clone(), re.clone());
      t.methods.push(upper);
      t.paths.push(split);
      t.handlers.push(handler);
      t.prefixes.push(false);
      t.groups.push(none);
      t.groupIds.push(noIds);
      t.hosts.push("");
      Router.index(t);
    });
  }

  // A router answering only requests whose Host is the pattern's, as Express's vhost does: a '*'
  // label matches any one label, so "*.example.com" takes "api.example.com". Its routes join this
  // one's in place, before the routes added after it.
  host(this: Mut<this>, pattern: string, router: Router) {
    this.mount("/", router, pattern.toLowerCase());
  }

  // Adds each of a child's routes at its path below the prefix, the child's '/' being the prefix
  // itself, for the host pattern given, or else the child's own. A static route's handler sees the
  // path with the prefix taken off, as it would unmounted.
  private mount(this: Mut<this>, prefix: string, child: Router, host: string) {
    this.place(prefix, Router.unmounted(child), host);
  }

  // A copy of a router's routes, its middleware joined to each route's group, outermost first.
  private static unmounted(child: Ref<Router>): __routerList {
    const outer = child.table.middleware.read((all) =>
      all.map((m) => m.clone()),
    );
    let t = child.table.routes.read((t) => ({
      methods: t.methods.clone(),
      paths: t.paths.clone(),
      handlers: t.handlers.map((h) => h.clone()),
      prefixes: t.prefixes.clone(),
      groups: t.groups.map((g) => g.map((m) => m.clone())),
      groupIds: t.groupIds.clone(),
      hosts: t.hosts.clone(),
      patterns: t.patterns.clone(),
    }));
    for (let i = 0; i < t.groups.length; i++) {
      let group = outer.map((m) => m.clone());
      for (const m of t.groups[i]) group.push(m.clone());
      t.groups[i] = group;
      if (outer.length > 0) {
        let ids: i64[] = [child.id];
        for (const id of t.groupIds[i]) ids.push(id);
        t.groupIds[i] = ids;
      }
    }
    return t;
  }

  // Each of a router's routes added at its path below the prefix.
  private place(
    this: Mut<this>,
    prefix: string,
    t: __routerList,
    host: string,
  ) {
    const base = Router.prefixPath(prefix);
    const drop = base.length as i64;
    const patterns = t.patterns.clone();
    this.table.routes.update((mine) => {
      for (const [seg, re] of patterns)
        mine.patterns.set(seg.clone(), re.clone());
    });
    for (let i = 0; i < t.paths.length; i++) {
      const path = Router.below(base, t.paths[i]);
      let handler = t.handlers[i].clone();
      if (t.prefixes[i]) {
        const inner = handler;
        handler = async (r: Request) => {
          let moved = r;
          moved.path = "/" + moved.path.split("/").slice(drop).join("/");
          const res = await inner(moved);
          return res;
        };
      }
      const method = t.methods[i].clone();
      const prefixed = t.prefixes[i];
      const group = t.groups[i].map((m) => m.clone());
      const groupIds = t.groupIds[i].clone();
      const answers = host.length > 0 ? host.clone() : t.hosts[i].clone();
      this.table.routes.update((mine) => {
        mine.methods.push(method);
        mine.paths.push(path);
        mine.handlers.push(handler);
        mine.prefixes.push(prefixed);
        mine.groups.push(group);
        mine.groupIds.push(groupIds);
        mine.hosts.push(answers);
        Router.index(mine);
      });
    }
  }

  private static prefixPath(prefix: string): string[] {
    let base = (prefix.startsWith("/") ? prefix : "/" + prefix).split("/");
    if (base.length > 1 && base[base.length - 1] === "") base.pop();
    return base;
  }

  // A route's split path under a prefix's, its '/' being the prefix itself.
  private static below(base: Ref<string[]>, own: Ref<string[]>): string[] {
    return own.length === 2 && own[1] === "" && base.length > 1
      ? base.clone()
      : base.concat(own.slice(1));
  }

  // An API version, Stripe-style: the router's routes mounted under '/<name>', and after them the
  // routes of the version added before this one that this one doesn't redefine. Each converted
  // route, one both define whose response changed, is served under the older version's prefix by
  // this version's handler, its response converted down; the checker writes `converted` from the
  // converter functions passed here, and checks each version's responses against the last's.
  version(
    this: Mut<this>,
    name: string,
    router: Router,
    converted?: __routerConverted[],
  ) {
    let own = Router.unmounted(router);
    if (this.versions.length > 0) {
      const last = this.versions.length - 1;
      const older = Router.prefixPath(this.versions[last].name);
      if (converted !== undefined)
        for (const c of converted!) this.convertDown(older, own, c);
      const before = __routerCopy(this.versions[last].routes);
      for (let i = 0; i < before.paths.length; i++) {
        const key = before.methods[i] + " " + before.paths[i].join("/");
        let taken = false;
        for (let j = 0; j < own.paths.length; j++)
          if (own.methods[j] + " " + own.paths[j].join("/") === key)
            taken = true;
        if (taken) continue;
        own.methods.push(before.methods[i].clone());
        own.paths.push(before.paths[i].clone());
        own.handlers.push(before.handlers[i].clone());
        own.prefixes.push(before.prefixes[i]);
        own.groups.push(before.groups[i].map((m) => m.clone()));
        own.groupIds.push(before.groupIds[i].clone());
        own.hosts.push(before.hosts[i].clone());
      }
      for (const [seg, re] of before.patterns)
        own.patterns.set(seg.clone(), re.clone());
    }
    this.place(name, __routerCopy(own), "");
    this.versions.push({ name: name, routes: own });
  }

  // The older version's route for a converted method and path, made to run the newer handler and
  // convert what it answers.
  private convertDown(
    this: Mut<this>,
    older: Ref<string[]>,
    own: Ref<__routerList>,
    c: Ref<__routerConverted>,
  ) {
    const split = (c.path.startsWith("/") ? c.path : "/" + c.path).split("/");
    const key = split.join("/");
    for (let j = 0; j < own.paths.length; j++) {
      if (own.methods[j] !== c.method || own.paths[j].join("/") !== key)
        continue;
      const inner = own.handlers[j].clone();
      const convert = c.convert.clone();
      const handler: ServeHandler = async (r: Request) => {
        const res = await inner(r);
        const down = await convert(res);
        return down;
      };
      const group = own.groups[j].map((m) => m.clone());
      const groupIds = own.groupIds[j].clone();
      const at = Router.below(older, split).join("/");
      this.table.routes.update((mine) => {
        for (let k = 0; k < mine.paths.length; k++) {
          if (mine.methods[k] !== c.method || mine.paths[k].join("/") !== at)
            continue;
          mine.handlers[k] = handler.clone();
          mine.groups[k] = group.map((m) => m.clone());
          mine.groupIds[k] = groupIds.clone();
        }
      });
      return;
    }
  }

  // Serves the files under root at the paths below prefix, for GET and HEAD. A path that isn't
  // a readable regular file inside root, or traverses any symlink below root, is answered 404.
  // Serves at path the OpenAPI document of the program's routes, as fishc openapi writes it,
  // made while the program is compiled, so it describes the handlers this binary holds.
  openapi(this: Mut<this>, path: string) {
    this.add("GET", path, async (_req: Request) => __routerOpenapi());
  }

  // Serves at path an HTML page of the program's routes with their request and response types,
  // rendered from its OpenAPI document while the program is compiled: markup with no script.
  docs(this: Mut<this>, path: string) {
    this.add("GET", path, async (_req: Request) => __routerDocs());
  }

  static(
    this: Mut<this>,
    prefix: string,
    root: string,
    options?: StaticOptions,
  ) {
    const settings = __staticOptionsOf(options);
    let split = (prefix.startsWith("/") ? prefix : "/" + prefix).split("/");
    if (split.length > 1 && split[split.length - 1] === "") split.pop();
    const skip = split.length;
    const none: __routerMiddleware[] = [];
    const noIds: i64[] = [];
    const handler: ServeHandler = async (req: Request) => {
      const res = await __staticResponse(
        req,
        skip,
        root.clone(),
        settings.clone(),
      );
      return res;
    };
    this.table.routes.update((t) => {
      t.methods.push("GET");
      t.paths.push(split);
      t.handlers.push(handler);
      t.prefixes.push(true);
      t.groups.push(none);
      t.groupIds.push(noIds);
      t.hosts.push("");
      Router.index(t);
    });
  }

  // Router.static with `{ embed: true }`, which compiling lowers to this: the files read from the
  // directory while compiling, served from memory below prefix as Router.static serves a
  // directory's, each with the ETag of its contents.
  __staticEmbedded(
    this: Mut<this>,
    prefix: string,
    files: __staticFile[],
    options?: StaticOptions,
  ) {
    const settings = __staticOptionsOf(options);
    let split = (prefix.startsWith("/") ? prefix : "/" + prefix).split("/");
    if (split.length > 1 && split[split.length - 1] === "") split.pop();
    const skip = split.length;
    const none: __routerMiddleware[] = [];
    const noIds: i64[] = [];
    // Shared, so a clone of the route, for each version or mount, doesn't copy every file.
    const held = shared({ files: files });
    const handler: ServeHandler = async (req: Request) =>
      __staticEmbeddedResponse(req, skip, held.files, settings);
    this.table.routes.update((t) => {
      t.methods.push("GET");
      t.paths.push(split);
      t.handlers.push(handler);
      t.prefixes.push(true);
      t.groups.push(none);
      t.groupIds.push(noIds);
      t.hosts.push("");
      Router.index(t);
    });
  }

  // A WebSocket route at a path, for GET: a request asking to upgrade gets a 101, and the handler
  // then has the connection's messages and sends on it until it returns, which closes it with
  // 1000 unless it was closed already. The route runs inside middleware as any route does, so
  // middleware can refuse a request with an ordinary response before anything is upgraded.
  // A client offering subprotocols is answered with the first of them the route's protocols
  // option lists, which the handler reads as ws.protocol. The options may also come before the
  // handler, as `app.ws(path, { protocols }, handler)`.
  ws(
    this: Mut<this>,
    path: string,
    handler: (ws: ServerWebSocket, req: Request) => Promise<void>,
    options?: WebSocketOptions,
  ) {
    const protocols = __wsProtocolsOf(options);
    this.add(
      "GET",
      path,
      Router.upgrading(handler, __wsLimitsOf(options), protocols, ""),
    );
  }

  // A WebSocket route speaking a typed protocol: the client's messages are JSON of In and the
  // server's of Out, under the subprotocol `fish.v<version>`, so a client written for another
  // version is refused at the handshake with a 400 naming the one spoken here. `fishc client`
  // writes the TypeScript side from the same types.
  channel<In, Out>(
    this: Mut<this>,
    path: string,
    version: i64,
    handler: (socket: ChannelSocket<In, Out>, req: Request) => Promise<void>,
    options?: WebSocketOptions,
  ) {
    const typed: __wsHandler = async (ws: ServerWebSocket, req: Request) => {
      await handler(new ChannelSocket<In, Out>(ws), req);
    };
    const none: string[] = [];
    this.add(
      "GET",
      path,
      Router.upgrading(
        typed,
        __wsLimitsOf(options),
        none,
        "fish.v" + String(version),
      ),
    );
  }

  // The route answering a WebSocket upgrade, choosing among `protocols` the first a client offers,
  // or with `protocol` the subprotocol the client must offer when it isn't empty.
  private static upgrading(
    handler: __wsHandler,
    limits: __wsLimits,
    protocols: string[],
    protocol: string,
  ): ServeHandler {
    return async (req: Request) => {
      if (protocol !== "" && !__wsOffered(req, protocol))
        return new Response(
          "this channel speaks the WebSocket subprotocol '" +
            protocol +
            "', which the client didn't offer\n",
          { status: 400 },
        );
      let res = __wsHandshake(req, protocols);
      if (res.status !== 101) return res;
      if (protocol !== "")
        res.headers.set("sec-websocket-protocol", protocol.clone());
      const agreed = __wsAgree(req.headers.get("sec-websocket-extensions"));
      const deflate = agreed === null ? 0 : agreed.bits;
      if (agreed !== null)
        res.headers.set("sec-websocket-extensions", agreed.answer.clone());
      const run = handler.clone();
      const kept = limits.clone();
      const chosen: string = res.headers.get("sec-websocket-protocol") ?? "";
      const session: __wsUpgrade = async (
        conn: __wsLink,
        start: u8[],
        stop: AbortSignal,
      ) => {
        await __wsSession(
          conn,
          start,
          stop,
          kept.clone(),
          run.clone(),
          req.clone(),
          deflate,
          chosen.clone(),
        );
      };
      res.__upgradeWith(session);
      return res;
    };
  }

  // The response the middleware give around the routes. Each next is built from the one inside
  // it, innermost first, so no call of the chain awaits itself.
  async handle(req: Request): Promise<Response> {
    // The route is found and its :params decoded once, before any middleware runs, so one that
    // isn't percent-encoded UTF-8 is refused before middleware sees the request.
    const path = req.path.clone();
    const method = req.method.clone();
    const have = path.split("/");
    const host = __routerHostOf(req);
    const found = this.table.routes.read((t) =>
      Router.find(t, method, have, 0, host),
    );
    const missed = this.table.clone();
    let handler: ServeHandler = async (r: Request) => {
      const res = await Router.missed(missed.clone(), r);
      return res;
    };
    let params: string[] = [];
    let prefix = false;
    let after: usize = 0;
    let group: __routerMiddleware[] = [];
    let groupIds: i64[] = [];
    let route = "";
    if (found !== null) {
      const decoded = Router.decoded(found.params);
      if (decoded === null)
        return new Response("Bad Request\n", { status: 400 });
      params = decoded;
      handler = found.handler;
      prefix = found.prefix;
      after = found.next;
      group = found.group;
      groupIds = found.groupIds;
      route = found.route;
    }
    const table = this.table.clone();
    // A middleware that changed the path or method has its request routed again.
    const again = this.inner.clone();
    let next: __routerNext = async (r: Request) => {
      if (r.path !== path || r.method !== method) {
        const res = await again(r);
        return res;
      }
      if (route.length > 0) __errorsSetRoute(route.clone());
      if (!prefix) {
        const res = await Router.run(
          handler.clone(),
          group.map((m) => m.clone()),
          params.clone(),
          again.clone(),
          r,
        );
        return res;
      }
      // A static route's 404 is a miss, passed on to subsequent routes in the same mounted group
      // inside one middleware pass before falling through to routes outside that group.
      const step = await Router.runPrefix(
        table.clone(),
        handler.clone(),
        group.map((m) => m.clone()),
        groupIds.clone(),
        params.clone(),
        again.clone(),
        after,
        r.clone(),
      );
      if (!step.missed || step.res.status !== 404) return step.res;
      const rest = await Router.dispatch(table.clone(), r, step.next, 0);
      return rest;
    };
    let chain = this.table.middleware.read((all) => all.map((m) => m.clone()));
    while (chain.length > 0) {
      const m = chain.pop()!;
      const inner = next;
      next = async (r: Request) => {
        const res = await m(r, inner.clone());
        return res;
      };
    }
    const res = await next(req);
    return res;
  }

  // The response of the first route from index start that matches; a HEAD request may run a GET
  // route, and a static route's 404 is a miss, passed on to the routes after it.
  // Group middleware that keep rewriting each other's paths are stopped with a 500 after a few
  // re-routes, before the recursion overflows the stack and takes the server down.
  private static async dispatch(
    table: shared<__routerTable>,
    req: Request,
    start: usize,
    depth: i64,
  ): Promise<Response> {
    if (depth > 10)
      return new Response("Internal Server Error\n", { status: 500 });
    const have = req.path.split("/");
    const method = req.method.clone();
    const host = __routerHostOf(req);
    let from = start;
    while (true) {
      const at = from;
      const found = table.routes.read((t) =>
        Router.find(t, method, have, at, host),
      );
      if (found === null) {
        const res = await Router.missed(table.clone(), req);
        return res;
      }
      const params = Router.decoded(found.params);
      if (params === null)
        return new Response("Bad Request\n", { status: 400 });
      if (found.route.length > 0) __errorsSetRoute(found.route.clone());
      const validation = table.validation.read((v) => ({
        limit: v.limit,
        hook: v.handler.map((h) => h.clone()),
      }));
      let dispatched = req;
      dispatched.__setValidation(validation.limit, validation.hook);
      const again = Router.routing(table.clone(), depth + 1);
      if (!found.prefix) {
        const res = await Router.run(
          found.handler,
          found.group,
          params,
          again,
          dispatched,
        );
        return res;
      }
      const step = await Router.runPrefix(
        table.clone(),
        found.handler,
        found.group,
        found.groupIds,
        params,
        again,
        found.next,
        dispatched.clone(),
      );
      if (!step.missed || step.res.status !== 404) return step.res;
      req = dispatched;
      from = step.next;
    }
  }

  private static sameGroup(a: Ref<i64[]>, b: Ref<i64[]>): boolean {
    if (a.length !== b.length) return false;
    for (let i: usize = 0; i < a.length; i++) {
      if (a[i] !== b[i]) return false;
    }
    return true;
  }

  // Runs a static prefix route inside its mounted group's middleware once, falling through to any
  // subsequent matching routes in the same group without re-running that middleware. Returns the
  // response and, when the prefix chain missed out of the group, the next route index to try.
  private static async runPrefix(
    table: shared<__routerTable>,
    handler: ServeHandler,
    group: __routerMiddleware[],
    groupIds: i64[],
    params: string[],
    again: __routerNext,
    after: usize,
    req: Request,
  ): Promise<{ res: Response; missed: boolean; next: usize }> {
    const fall = shared({
      next: new Atomic(after as i64),
      missed: new Atomic(0),
    });
    const state = fall.clone();
    const routes = table.clone();
    const ids = groupIds.clone();
    const first = handler.clone();
    const chained: ServeHandler = async (r: Request) => {
      const res = await first(r.clone());
      if (res.status !== 404) return res;
      const have = r.path.split("/");
      const method = r.method.clone();
      const host = __routerHostOf(r);
      let from = after;
      while (true) {
        const at = from;
        const found = routes.routes.read((t) =>
          Router.find(t, method, have, at, host),
        );
        if (found === null || !Router.sameGroup(found.groupIds, ids)) {
          state.next.store(from as i64);
          state.missed.store(1);
          break;
        }
        const decoded = Router.decoded(found.params);
        if (decoded === null)
          return new Response("Bad Request\n", { status: 400 });
        let routed = r.clone();
        routed.params = decoded;
        const nextRes = await found.handler(routed);
        if (!found.prefix || nextRes.status !== 404) return nextRes;
        from = found.next;
      }
      return res;
    };
    const res = await Router.run(chained, group, params, again, req);
    return {
      res: res,
      missed: fall.missed.load() !== 0,
      next: fall.next.load() as usize,
    };
  }

  // The response of a route's handler inside the middleware of the routers mounted around it,
  // the first outermost. One of them that changes the path or method has the request routed again.
  private static async run(
    handler: ServeHandler,
    group: __routerMiddleware[],
    params: string[],
    again: __routerNext,
    req: Request,
  ): Promise<Response> {
    const path = req.path.clone();
    const method = req.method.clone();
    let next: __routerNext = async (r: Request) => {
      if (r.path !== path || r.method !== method) {
        const res = await again(r);
        return res;
      }
      let routed = r;
      routed.params = params.clone();
      const res = await handler(routed);
      return res;
    };
    let chain = group;
    while (chain.length > 0) {
      const m = chain.pop()!;
      const inner = next;
      next = async (r: Request) => {
        const res = await m(r, inner.clone());
        return res;
      };
    }
    const res = await next(req);
    return res;
  }

  // The answer for a request no route takes: under `fishc proxy`, the replaced service's; else with
  // strictSlash, a redirect to the path a route takes with or without a trailing slash; a 405
  // naming the methods its path is routed for, a 204 for OPTIONS there, else notFound's handler or
  // a 404.
  private static async missed(
    table: shared<__routerTable>,
    req: Request,
  ): Promise<Response> {
    if (__routerForwarding()) {
      const forwarded = await __routerForward(req);
      return forwarded;
    }
    const have = req.path.split("/");
    const host = __routerHostOf(req);
    const method = req.method.clone();
    const slashed = table.routes.read((t) =>
      Router.slashed(t, method, have, host),
    );
    if (slashed !== null) {
      const query = req.url.indexOf("?");
      let res = new Response(null, {
        status: method === "GET" || method === "HEAD" ? 301 : 308,
      });
      res.headers.set(
        "location",
        query < 0 ? slashed : slashed + req.url.slice(query),
      );
      return res;
    }
    let allowed = table.routes.read((t) => Router.allowed(t, have, host));
    if (allowed.length > 0) {
      allowed.push("OPTIONS");
      let res =
        req.method === "OPTIONS"
          ? new Response(null, { status: 204 })
          : new Response("Method Not Allowed\n", { status: 405 });
      res.headers.set("allow", allowed.join(", "));
      return res;
    }
    let own = table.notFound.read((n) => n.map((h) => h.clone()));
    if (own.length === 0) return new Response("Not Found\n", { status: 404 });
    const handler = own.pop()!;
    const res = await handler(req);
    return res;
  }

  // The methods of the routes taking a path, in the order they were added, HEAD after GET. A
  // static route's path is a prefix it may pass on, so it names none.
  private static allowed(
    t: Ref<__routerRoutes>,
    have: Ref<string[]>,
    host: string,
  ): string[] {
    let out: string[] = [];
    for (let i = 0; i < t.paths.length; i++) {
      if (
        t.prefixes[i] ||
        !__routerHostMatches(t.hosts[i], host) ||
        Router.matchIn(t, i, have, false) === null
      )
        continue;
      const m = t.methods[i].clone();
      if (!out.includes(m)) out.push(m.clone());
      if (m === "GET" && !out.includes("HEAD")) out.push("HEAD");
    }
    return out;
  }

  // With strictSlash, the path a request's misses a route by only a trailing slash, with the
  // slash added or taken off as the route has it, or null.
  private static slashed(
    t: Ref<__routerRoutes>,
    method: string,
    have: Ref<string[]>,
    host: string,
  ): string | null {
    if (!t.strictSlash || have.length < 2) return null;
    let other = have.clone();
    if (other[other.length - 1] === "") {
      if (other.length === 2) return null;
      other.pop();
    } else other.push("");
    if (Router.find(t, method, other, 0, host) === null) return null;
    const target = other.join("/");
    if (target.startsWith("//") || target.startsWith("/\\")) return null;
    return target;
  }

  // The first route from index start taking a method and path, its handler cloned, with the
  // :params it reads, whether it is a prefix route, and the index after it.
  private static find(
    t: Ref<__routerRoutes>,
    method: string,
    have: Ref<string[]>,
    start: usize,
    host: string,
  ): {
    handler: ServeHandler;
    params: string[];
    prefix: boolean;
    next: usize;
    group: __routerMiddleware[];
    groupIds: i64[];
    route: string;
  } | null {
    const head = method === "HEAD";
    for (const i of Router.candidates(t, have)) {
      if (i < start) continue;
      const want = t.methods[i];
      if (want !== "" && want !== method && !(head && want === "GET")) continue;
      if (!__routerHostMatches(t.hosts[i], host)) continue;
      const found = Router.matchIn(t, i, have, t.prefixes[i]);
      if (found !== null)
        return {
          handler: t.handlers[i].clone(),
          params: found,
          prefix: t.prefixes[i],
          next: i + 1,
          group: t.groups[i].map((m) => m.clone()),
          groupIds: t.groupIds[i].clone(),
          route: t.paths[i].join("/"),
        };
    }
    return null;
  }

  // Puts the route added last in the tree, or in the dynamic list when it is a prefix or ends in '*'.
  // Without caseSensitive, its fixed segments are keyed in lower case, as a path's are looked up.
  private static index(t: Mut<__routerRoutes>) {
    const i = t.paths.length - 1;
    const path = t.paths[i].clone();
    if (t.prefixes[i] || (path.length > 1 && path[path.length - 1] === "*")) {
      t.dynamic.push(i);
      return;
    }
    let node: usize = 0;
    for (const seg of path) {
      const key =
        String(node) +
        (seg.startsWith(":")
          ? "\0:"
          : "/" + (t.caseSensitive ? seg.clone() : seg.toLowerCase()));
      const next = t.edges.get(key);
      if (next !== undefined) node = next;
      else {
        const made = t.ends.length;
        t.ends.push([]);
        t.edges.set(key, made);
        node = made;
      }
    }
    t.ends[node].push(i);
  }

  // The routes a path can match, in the order they were added: those the tree reaches through its
  // segments, a :param taking any but an empty one, and every dynamic route.
  private static candidates(
    t: Ref<__routerRoutes>,
    have: Ref<string[]>,
  ): usize[] {
    let out = t.dynamic.clone();
    let nodes: usize[] = [0];
    for (const seg of have) {
      let next: usize[] = [];
      for (const n of nodes) {
        const literal = t.edges.get(
          String(n) + "/" + (t.caseSensitive ? seg.clone() : seg.toLowerCase()),
        );
        if (literal !== undefined) next.push(literal);
        const param =
          seg.length > 0 ? t.edges.get(String(n) + "\0:") : undefined;
        if (param !== undefined) next.push(param);
      }
      nodes = next;
      if (nodes.length === 0) break;
    }
    for (const n of nodes) for (const i of t.ends[n]) out.push(i);
    out.sort((a, b) => (a < b ? -1 : 1));
    return out;
  }

  // The router with state its handlers and middleware are given, as axum's with_state: each
  // request gets a clone, so the state is a handle such as a pool or a shared<T>.
  state<S>(this: Own<this>, state: S): StateRouter<S> {
    return new StateRouter<S>(this, __devKeep(state));
  }

  // The router as the handler serve takes; the handler owns it.
  handler(this: Own<this>): ServeHandler {
    const router = this;
    return async (req: Request) => {
      const res = await router.handle(req);
      return res;
    };
  }

  // The :params with their values percent-decoded, or null when one doesn't decode.
  static decoded(params: Ref<string[]>): string[] | null {
    let out: string[] = [];
    for (let i: usize = 0; i + 1 < params.length; i += 2) {
      const value = __urlDecodeStrict(params[i + 1]);
      if (value === null) return null;
      out.push(params[i]);
      out.push(value);
    }
    return out;
  }

  // The :params route i takes from a path, or null when they don't match or a ':name{pattern}'
  // segment's percent-decoded value doesn't match its whole pattern.
  private static matchIn(
    t: Ref<__routerRoutes>,
    i: usize,
    have: Ref<string[]>,
    prefix: boolean,
  ): string[] | null {
    const found = Router.match(t.paths[i], have, prefix, t.caseSensitive);
    if (found === null || t.patterns.size === 0) return found;
    const want: Ref<string[]> = t.paths[i];
    for (let k: usize = 0; k < want.length; k++) {
      const re = t.patterns.get(want[k]);
      if (re === undefined) continue;
      const value = __urlDecodeStrict(have[k]);
      if (value === null || !re.test(value)) return null;
    }
    return found;
  }

  // The :params a route's segments take from a path's, or null when they don't match. A prefix
  // route matches a path with more segments than its own, and a last '*' segment takes the rest
  // of the path, none included, as the param '*'. Fixed segments compare in any case unless
  // sensitive.
  static match(
    want: Ref<string[]>,
    have: Ref<string[]>,
    prefix: boolean,
    sensitive: boolean,
  ): string[] | null {
    const rest = want.length > 1 && want[want.length - 1] === "*";
    const fixed = rest ? want.length - 1 : want.length;
    if (prefix || rest ? have.length < fixed : want.length !== have.length)
      return null;
    let params: string[] = [];
    for (let i = 0; i < fixed; i++) {
      if (want[i].startsWith(":")) {
        if (have[i].length === 0) return null;
        params.push(__routerParamName(want[i]));
        params.push(have[i]);
      } else if (
        want[i] !== have[i] &&
        (sensitive || want[i].toLowerCase() !== have[i].toLowerCase())
      )
        return null;
    }
    if (rest) {
      params.push("*");
      params.push(have.slice(fixed as i64).join("/"));
    }
    return params;
  }
}

// The host a request was sent to, lowercased, without its port or a trailing dot: its Host header,
// or the authority of its URL for a request made in the program.
function __routerHostOf(req: Ref<Request>): string {
  let host = req.headers.get("host");
  if (host === null) {
    const at = req.url.indexOf("://");
    host =
      at < 0
        ? ""
        : req.url
            .slice(at + 3)
            .split("/")[0]
            .split("?")[0]
            .split("#")[0];
  }
  let name = host.trim().toLowerCase();
  if (name.startsWith("[")) {
    const close = name.indexOf("]");
    if (close > 0) name = name.slice(0, close + 1);
  } else {
    const colon = name.indexOf(":");
    if (colon >= 0) name = name.slice(0, colon);
  }
  if (name.endsWith(".")) name = name.slice(0, -1);
  return name;
}

// Whether a host is one a route's pattern answers for: any, for "", else label by label, a '*'
// label taking any one non-empty label.
function __routerHostMatches(pattern: string, host: string): boolean {
  if (pattern.length === 0 || pattern === host) return true;
  if (!pattern.includes("*")) return false;
  const want = pattern.split(".");
  const have = host.split(".");
  if (want.length !== have.length) return false;
  for (let i: usize = 0; i < want.length; i++) {
    if (want[i] === "*" ? have[i].length === 0 : want[i] !== have[i])
      return false;
  }
  return true;
}

// The state a StateRouter is given. Under fishc dev, codegen makes this the state the host kept from
// the first load of the handlers, so it outlives a reload; anywhere else it is the state given.
function __devKeep<S>(state: S): S {
  return state;
}

// A Router whose handlers take (req, state) and whose middleware take (req, state, next).
class StateRouter<S> {
  private router: Router;
  private held: S;

  constructor(router: Router, held: S) {
    this.router = router;
    this.held = held;
  }

  use(
    this: Mut<this>,
    middleware: (
      req: Request,
      state: S,
      next: __routerNext,
    ) => Promise<Response>,
    _options?: UseOptions,
  ) {
    const state = shared(this.held.clone());
    this.router.use(async (req: Request, next: __routerNext) => {
      const res = await middleware(
        req,
        state.update((s) => s.clone()),
        next,
      );
      return res;
    });
  }

  get(
    this: Mut<this>,
    path: string,
    handler: (req: Request, state: S) => Promise<Response>,
    patterns?: RegExp[],
  ) {
    this.router.get(path, this.bound(handler), patterns);
  }
  post(
    this: Mut<this>,
    path: string,
    handler: (req: Request, state: S) => Promise<Response>,
    patterns?: RegExp[],
  ) {
    this.router.post(path, this.bound(handler), patterns);
  }
  put(
    this: Mut<this>,
    path: string,
    handler: (req: Request, state: S) => Promise<Response>,
    patterns?: RegExp[],
  ) {
    this.router.put(path, this.bound(handler), patterns);
  }
  patch(
    this: Mut<this>,
    path: string,
    handler: (req: Request, state: S) => Promise<Response>,
    patterns?: RegExp[],
  ) {
    this.router.patch(path, this.bound(handler), patterns);
  }
  delete(
    this: Mut<this>,
    path: string,
    handler: (req: Request, state: S) => Promise<Response>,
    patterns?: RegExp[],
  ) {
    this.router.delete(path, this.bound(handler), patterns);
  }
  all(
    this: Mut<this>,
    path: string,
    handler: (req: Request, state: S) => Promise<Response>,
    patterns?: RegExp[],
  ) {
    this.router.all(path, this.bound(handler), patterns);
  }
  route(
    this: Mut<this>,
    method: string,
    path: string,
    handler: (req: Request, state: S) => Promise<Response>,
  ) {
    this.router.route(method, path, this.bound(handler));
  }

  notFound(
    this: Mut<this>,
    handler: (req: Request, state: S) => Promise<Response>,
  ) {
    this.router.notFound(this.bound(handler));
  }

  onValidationError(this: Mut<this>, handler: ValidationErrorHandler) {
    this.router.onValidationError(handler);
  }

  // A plain router's routes under a prefix, as Router.route mounts one.
  mount(this: Mut<this>, prefix: string, child: Router) {
    this.router.route(prefix, child);
  }

  static(
    this: Mut<this>,
    prefix: string,
    root: string,
    options?: StaticOptions,
  ) {
    this.router.static(prefix, root, options);
  }

  __staticEmbedded(
    this: Mut<this>,
    prefix: string,
    files: __staticFile[],
    options?: StaticOptions,
  ) {
    this.router.__staticEmbedded(prefix, files, options);
  }

  openapi(this: Mut<this>, path: string) {
    this.router.openapi(path);
  }

  docs(this: Mut<this>, path: string) {
    this.router.docs(path);
  }

  routes(): { method: string; path: string; prefix: boolean }[] {
    return this.router.routes();
  }

  async handle(req: Request): Promise<Response> {
    const res = await this.router.handle(req);
    return res;
  }

  // The routes already hold their own clones of the state, so the router alone answers; an async
  // closure can't hold the state, which may have a disposer.
  handler(this: Own<this>): ServeHandler {
    return this.router.handler();
  }

  // The state is held through a shared, since an async closure can't hold a value with a disposer,
  // such as a Database, itself; each request is given its own clone.
  private bound(
    this: Ref<this>,
    handler: (req: Request, state: S) => Promise<Response>,
  ): ServeHandler {
    const state = shared(this.held.clone());
    return async (req: Request) => {
      const res = await handler(
        req,
        state.update((s) => s.clone()),
      );
      return res;
    };
  }
}

declare function fsh_rt_json_collect_begin(limit: i64): void;
declare function fsh_rt_json_collect_clear(): void;
declare function fsh_rt_json_collect_count(): i64;
declare function fsh_rt_json_collect_truncated(): i32;
declare function fsh_rt_json_collect_path(i: i64): Ptr<u8>;
declare function fsh_rt_json_collect_expected(i: i64): Ptr<u8>;
declare function fsh_rt_json_collect_message(i: i64): Ptr<u8>;

// Carries drained validation issues out of __routerRead and __routerForm so thread-local C state
// never lives across an await or Promise rejection.
class __routerBodyError extends Error {
  issues: ValidationIssue[];
  truncated: boolean;
  constructor(message: string, issues: ValidationIssue[], truncated: boolean) {
    super(message);
    this.name = "JsonError";
    this.issues = issues;
    this.truncated = truncated;
  }
}

// Drains and clears thread-local collected JSON validation issues synchronously.
function __routerDrainIssues(): {
  issues: ValidationIssue[];
  truncated: boolean;
} {
  const count = unsafe { fsh_rt_json_collect_count() };
  const truncated = unsafe { fsh_rt_json_collect_truncated() } !== 0;
  let issues: ValidationIssue[] = [];
  for (let i: i64 = 0; i < count; i++) {
    const path = unsafe { fromCString(fsh_rt_json_collect_path(i)) };
    const expected = unsafe { fromCString(fsh_rt_json_collect_expected(i)) };
    const msg = unsafe { fromCString(fsh_rt_json_collect_message(i)) };
    issues.push({ path, expected, message: msg });
  }
  unsafe {
    fsh_rt_json_collect_clear();
  }
  return { issues, truncated };
}

// Formats a typed route's 400 or 415 problem details through the router's onValidationError hook
// when one is set, or as RFC 9457 application/problem+json.
function __routerProblemResponse(
  req: Ref<Request>,
  problem: ProblemDetails,
): Response {
  const hook = req.__validationHandler();
  if (hook !== null) return hook(problem, req.clone());
  let res = new Response(JSON.stringify(problem), {
    status: problem.status,
  });
  res.headers.set("content-type", "application/problem+json");
  return res;
}

// Reads a typed route's JSON body while collecting every missing and mistyped field up to the
// router's configured limit.
async function __routerRead<T>(
  req: Ref<Request>,
): Promise<T> throws __routerBodyError {
  let text = "";
  try {
    text = await req.__rawJsonText();
  } catch (e) {
    throw new __routerBodyError(e.message, [], false);
  }
  unsafe {
    fsh_rt_json_collect_begin(req.__validationLimit());
  }
  try {
    const value = JSON.parse<T>(text);
    unsafe {
      fsh_rt_json_collect_clear();
    }
    return value;
  } catch (e) {
    const drained = __routerDrainIssues();
    throw new __routerBodyError(e.message, drained.issues, drained.truncated);
  }
}

// What the checker writes around a route's handler that says its types: a 400 saying every
// mistake in why the body isn't the JSON or form its type reads, a 415 for a body of any other
// content type, a 204 for a handler giving nothing, what a handler gives as JSON or as its own
// response, and the response for what it throws, chosen by the error's type.
function __routerRefused(
  req: Ref<Request>,
  error: Ref<__routerBodyError>,
): Response {
  const issues = error.issues.clone();
  const truncated = error.truncated;
  let detail = error.message.clone();
  if (issues.length > 1)
    detail = String(issues.length) + " validation errors in request body";
  else if (issues.length === 1) detail = issues[0].message.clone();
  let problem: ProblemDetails = {
    type: "about:blank",
    title: "Bad Request",
    status: 400,
    detail,
  };
  if (issues.length > 0) problem.errors = issues;
  if (truncated) problem.truncated = true;
  return __routerProblemResponse(req, problem);
}

// How a typed route reads its body, by its Content-Type: 0 as JSON, when that is JSON or absent; 1
// as a form, when `forms` says the body's type is fields a form gives; 415 when it can't.
function __routerMedia(req: Ref<Request>, forms: boolean): i64 {
  const essence = (req.headers.get("content-type") ?? "")
    .split(";")[0]
    .trim()
    .toLowerCase();
  if (
    essence === "" ||
    essence === "application/json" ||
    essence.endsWith("+json")
  )
    return 0;
  if (
    forms &&
    (essence === "application/x-www-form-urlencoded" ||
      essence === "multipart/form-data")
  )
    return 1;
  return 415;
}

function __routerUnsupported(req: Ref<Request>, forms: boolean): Response {
  const type = req.headers.get("content-type") ?? "";
  const detail =
    "the body is read from " +
    (forms
      ? "application/json, application/x-www-form-urlencoded or multipart/form-data"
      : "application/json") +
    ", not '" +
    type +
    "'";
  const problem: ProblemDetails = {
    type: "about:blank",
    title: "Unsupported Media Type",
    status: 415,
    detail,
  };
  return __routerProblemResponse(req, problem);
}

// A form's fields read as a T, through the JSON they make. `shape` has a line per field of T: its
// kind (s a string, n a number, b a boolean, in upper case an array of them), then its key. A
// string is taken as given, a number or boolean parsed, an array takes every value its key has, and
// a field the form leaves out is left out. A file is left out too, as T has no field to hold one.
// When a URL-encoded form fails to parse as T and its raw text begins as a JSON object, as
// `curl -d '{...}'` labels it, say that the content type should be application/json.
async function __routerForm<T>(
  req: Ref<Request>,
  shape: string,
): Promise<T> throws __routerBodyError {
  const type = req.headers.get("content-type") ?? "";
  const essence = type.split(";")[0].trim().toLowerCase();
  const limit = req.__validationLimit();
  let form: FormData;
  let raw = "";
  try {
    const bytes = await req.__formBytes();
    if (essence === "application/x-www-form-urlencoded") {
      raw = new TextDecoder().decode(bytes);
      form = __urlFormData(raw);
    } else {
      form = __formData(type, bytes);
    }
  } catch (e) {
    throw new __routerBodyError(e.message, [], false);
  }
  let parts: string[] = [];
  let known = new Set<string>();
  let badFields = new Set<string>();
  let formIssues: ValidationIssue[] = [];
  for (const line of shape.split("\n")) {
    if (line.length === 0) continue;
    const kind = line.slice(0, 1);
    const name = line.slice(1);
    known.add(name);
    const one = kind.toLowerCase();
    let values: string[] = [];
    for (const v of form.getAll(name)) {
      if (typeof v === "string") {
        try {
          values.push(__routerFormValue(one, name, v));
        } catch (e) {
          badFields.add(name);
          formIssues.push({
            path: name.clone(),
            expected: one === "b" ? "boolean" : "number",
            message: e.message,
          });
        }
      }
    }
    if (kind !== one)
      parts.push(JSON.stringify(name) + ":[" + values.join(",") + "]");
    else if (values.length > 0)
      parts.push(JSON.stringify(name) + ":" + values[0]);
  }
  let seenExtra = new Set<string>();
  for (const [k, _v] of form.entries()) {
    if (!known.has(k) && !seenExtra.has(k)) {
      seenExtra.add(k);
      parts.push(JSON.stringify(k) + ":null");
    }
  }
  let failed: string | null = null;
  let jsonIssues: ValidationIssue[] = [];
  let truncated = false;
  unsafe {
    fsh_rt_json_collect_begin(limit);
  }
  try {
    const parsed = JSON.parse<T>("{" + parts.join(",") + "}");
    unsafe {
      fsh_rt_json_collect_clear();
    }
    if (formIssues.length === 0) return parsed;
    failed = formIssues[0].message.clone();
  } catch (e) {
    const drained = __routerDrainIssues();
    jsonIssues = drained.issues;
    truncated = drained.truncated;
    failed = e.message;
  }
  if (
    essence === "application/x-www-form-urlencoded" &&
    __routerStartsJsonObject(raw)
  )
    throw new __routerBodyError(
      "the body looks like JSON sent with Content-Type: application/x-www-form-urlencoded; send Content-Type: application/json instead",
      [],
      false,
    );
  let merged: ValidationIssue[] = [];
  if (formIssues.length > 0) {
    for (const issue of formIssues) {
      if ((merged.length as i64) >= limit) {
        truncated = true;
        break;
      }
      merged.push(issue.clone());
    }
    for (const issue of jsonIssues) {
      if (badFields.has(issue.path)) continue;
      if ((merged.length as i64) >= limit) {
        truncated = true;
        break;
      }
      merged.push(issue.clone());
    }
  } else {
    merged = jsonIssues;
  }
  throw new __routerBodyError(failed!, merged, truncated);
}

// Whether `text` begins as a JSON object (`{` followed, after optional JSON whitespace, by `"` or
// `}`).
function __routerStartsJsonObject(text: Ref<string>): boolean {
  let i: usize = 0;
  const n = text.length;
  while (i < n) {
    const c = text.charCodeAt(i);
    if (c === 32 || c === 9 || c === 10 || c === 13) i++;
    else break;
  }
  if (i >= n || text.charCodeAt(i) !== 123) return false;
  i++;
  while (i < n) {
    const c = text.charCodeAt(i);
    if (c === 32 || c === 9 || c === 10 || c === 13) i++;
    else break;
  }
  if (i >= n) return false;
  const next = text.charCodeAt(i);
  return next === 34 || next === 125;
}

// One form value as JSON, by its field's kind. A checkbox's "on" is true; a whole number keeps its
// digits, so an i64 past 2^53 isn't rounded through a double.
function __routerFormValue(
  kind: string,
  name: string,
  value: string,
): string throws JsonError {
  if (kind === "s") return JSON.stringify(value);
  const v = value.trim();
  if (kind === "b") {
    if (v === "true" || v === "on" || v === "1") return "true";
    if (v === "false" || v === "off" || v === "0") return "false";
    throw new JsonError(
      "field '" + name + "' isn't a boolean: " + JSON.stringify(value),
    );
  }
  const n = Number(v);
  if (v.length === 0 || n === null || !Number.isFinite(n))
    throw new JsonError(
      "field '" + name + "' isn't a number: " + JSON.stringify(value),
    );
  const digits = v.startsWith("-") ? v.slice(1) : v;
  let whole = digits.length > 0 && (digits === "0" || !digits.startsWith("0"));
  for (const c of digits) if (c < "0" || c > "9") whole = false;
  return whole ? v : `${n}`;
}

function __routerEmpty(): Response {
  return new Response(null, { status: 204 });
}

// The value is written here, not handed on to Response.json: a second generic function would
// write it as the type's layout, an empty optional field as null where the type leaves it out.
function __routerJson<T>(data: Ref<T>): Response {
  let res = new Response(JSON.stringify(data));
  res.headers.set("content-type", "application/json");
  return res;
}

function __routerInto(value: IntoResponse): Response {
  return value.intoResponse();
}

function __routerOpenapi(): Response {
  let res = new Response(__openapiDocument());
  res.headers.set("content-type", "application/json");
  return res;
}

// The program's OpenAPI document. Its text differs per program, so the build counts this function
// as the program's own, keeping std's part the same whatever the routes are.
function __openapiDocument(): string {
  return __openapiText();
}

// Codegen writes the document's text in place of this call.
function __openapiText(): string {
  return "{}";
}

function __routerDocs(): Response {
  let res = new Response(__docsPage());
  res.headers.set("content-type", "text/html; charset=utf-8");
  return res;
}

// The program's docs page, its own as the OpenAPI document is.
function __docsPage(): string {
  return __docsText();
}

// Codegen writes the page's markup in place of this call.
function __docsText(): string {
  return "";
}

function __routerGiven(res: Response): Response {
  return res;
}

function __routerText(message: string): Response {
  __errorsThrown(message.clone());
  return new Response(message, { status: 500 });
}

// The error is dropped unread: its message may say what a client shouldn't see, and its type isn't
// known here, so std:sentry's report says only that one was thrown.
function __routerFailed<E>(_error: E): Response {
  __errorsThrown("a route's handler threw an error it didn't catch");
  let res = new Response('{"error":"Internal Server Error"}', { status: 500 });
  res.headers.set("content-type", "application/json");
  return res;
}

// Converts a synchronous handler or middleware returning Response into an async one at the call
// site, so Router, StateRouter and serve keep one compiled signature.
function __routerSyncHandler(h: (req: Request) => Response): ServeHandler {
  return async (req: Request) => h(req);
}

function __routerSyncMiddleware(
  h: (req: Request, next: __routerNext) => Response,
): __routerMiddleware {
  return async (req: Request, next: __routerNext) => h(req, next);
}

function __routerSyncStateHandler<S>(
  h: (req: Request, state: S) => Response,
): (req: Request, state: S) => Promise<Response> {
  return async (req: Request, state: S) => h(req, state);
}

function __routerSyncStateMiddleware<S>(
  h: (req: Request, state: S, next: __routerNext) => Response,
): (req: Request, state: S, next: __routerNext) => Promise<Response> {
  return async (req: Request, state: S, next: __routerNext) =>
    h(req, state, next);
}

// What Router.static takes beside its prefix and root: the Cache-Control its files are served
// with, the file a directory gives in place of index.html, and the file below root a path no file
// answers gets instead of a 404, as a single-page app serves its index.html for every route.
type StaticOptions = {
  cacheControl?: string;
  index?: string;
  fallback?: string;
};
type __staticOptions = {
  cacheControl: string | null;
  index: string;
  fallback: string | null;
};

function __staticOptionsOf(options: StaticOptions | null): __staticOptions {
  let settings: __staticOptions = {
    cacheControl: null,
    index: "index.html",
    fallback: null,
  };
  if (options === null) return settings;
  settings.cacheControl = options.cacheControl;
  const index = options.index;
  if (index !== null) settings.index = index;
  settings.fallback = options.fallback;
  return settings;
}

// The response Router.static gives a request: the file below root its path names past the
// route's skip segments, a directory's index file, the fallback file, or a 404 for anything else.
// A 304 answers an If-None-Match naming the file's ETag or, with none, an If-Modified-Since no
// earlier than its modification, as RFC 9110 orders them.
async function __staticResponse(
  req: Request,
  skip: usize,
  root: string,
  options: __staticOptions,
): Promise<Response> {
  const parts = __staticParts(req.path, skip);
  const whole = req.method !== "HEAD";
  const asked = req.headers.get("if-none-match");
  const since = req.headers.get("if-modified-since");
  const sinceMs = asked === null && since !== null ? __staticDate(since) : null;
  let opened: __staticOpened | i64 = -1;
  if (parts !== null) {
    const rel = parts.join("/");
    const index = options.index.clone();
    const kept = root.clone();
    const ifNone = asked === null ? null : asked.clone();
    opened = await spawnBlocking(() =>
      __staticOpen(kept, rel, index, whole, ifNone, sinceMs),
    );
  }
  const fallback = options.fallback;
  const missing = typeof opened === "number" && opened === -1;
  if (missing && fallback !== null) {
    let named: string[] = [];
    let ok = true;
    for (const part of fallback.split("/")) {
      if (part === "") continue;
      if (part.startsWith(".")) {
        ok = false;
        break;
      }
      named.push(part);
    }
    if (ok) {
      const rel = named.join("/");
      const index = options.index.clone();
      const ifNone = asked === null ? null : asked.clone();
      opened = await spawnBlocking(() =>
        __staticOpen(root, rel, index, whole, ifNone, sinceMs),
      );
    }
  }
  // A let that was assigned isn't narrowed, so the type check is on a constant.
  const result = opened;
  if (typeof result === "number") {
    return result === -2 ? __staticBusy() : __staticMissing();
  }
  const { file, bytes, name, unchanged } = result;
  const length = file.stat[0];
  const changed = Math.floor(file.times[0]) as i64;
  const tag = __staticTag(length, changed);
  let headers = new Headers();
  headers.set("etag", tag);
  headers.set("last-modified", new Date(changed).toUTCString());
  const cache = options.cacheControl;
  if (cache !== null) headers.set("cache-control", cache);
  if (unchanged) return new Response(null, { status: 304, headers: headers });
  headers.set("content-type", __staticType(name));
  headers.set("accept-ranges", "bytes");
  if (bytes !== null) return new Response(bytes, { headers: headers });
  let res = new Response(null, { headers: headers });
  res.__setStored({
    file: file,
    start: 0,
    length: length,
  });
  return res;
}

function __staticTag(size: i64, mtime: i64): string {
  return 'W/"' + __staticHex(size) + "-" + __staticHex(mtime) + '"';
}

// A file opened for a response, its bytes when it is small and they are wanted, the name its
// Content-Type comes from, and whether a conditional request matched it for a 304.
type __staticOpened = {
  file: shared<__storedFile>;
  bytes: u8[] | null;
  name: string;
  unchanged: boolean;
};

// The regular file below root that rel (or its index) names, opened per segment without following
// symlinks, or __storedFile's -1 or -2 when it can't be opened. It is kept open only for a body to
// be sent, and only while the process has descriptors to spare; each piece opens it again otherwise.
@blocking
function __staticOpen(
  root: string,
  rel: string,
  index: string,
  whole: boolean,
  ifNoneMatch: string | null,
  ifModifiedSince: i64 | null,
): __staticOpened | i64 {
  let file = new __storedFile(root, rel, index);
  if (file.fd < 0) return file.fd;
  const size = file.stat[0];
  const mtime = Math.floor(file.times[0]) as i64;
  const name = file.usedIndex !== 0 ? file.index.clone() : file.rel.clone();
  const tag = __staticTag(size, mtime);
  const unchanged =
    (ifNoneMatch !== null && __staticMatches(ifNoneMatch, tag)) ||
    (ifNoneMatch === null &&
      ifModifiedSince !== null &&
      mtime - (((mtime % 1000) + 1000) % 1000) <= ifModifiedSince);
  let bytes: u8[] | null = null;
  const small = !unchanged && whole && size <= __STORED_PIECE;
  if (small) bytes = __storedRead(file.fd, 0, size);
  if (unchanged || small || !whole || unsafe { fsh_rt_fd_low(file.fd) } === 0)
    file.close();
  return { file: shared(file), bytes, name, unchanged };
}

// A file Router.static embeds: its path below the directory, its ETag, its contents, and its
// fingerprinted path below the directory (empty when fingerprinting is not enabled).
type __staticFile = { path: string; tag: string; bytes: u8[]; hashed: string };

// The response an embedded directory gives a request, found as __staticResponse finds a file on
// disk: the file its path names (either fingerprinted or plain), a directory's index file, the
// fallback, or a 404.
function __staticEmbeddedResponse(
  req: Ref<Request>,
  skip: usize,
  files: Ref<__staticFile[]>,
  options: Ref<__staticOptions>,
): Response {
  const parts = __staticParts(req.path, skip);
  let matched: { index: i64; fingerprinted: boolean } =
    parts === null
      ? { index: -1, fingerprinted: false }
      : __staticEmbeddedMatch(files, parts.join("/"), options.index);
  const fallback = options.fallback;
  if (matched.index < 0 && fallback !== null) {
    let named: string[] = [];
    for (const part of fallback.split("/")) {
      if (part !== "") named.push(part);
    }
    matched = __staticEmbeddedMatch(files, named.join("/"), options.index);
    matched.fingerprinted = false;
  }
  if (matched.index < 0) return __staticMissing();
  const file: Ref<__staticFile> = files[matched.index as usize];
  let headers = new Headers();
  headers.set("etag", file.tag);
  if (matched.fingerprinted) {
    headers.set("cache-control", "public, max-age=31536000, immutable");
  } else if (file.hashed !== "") {
    const cache = options.cacheControl;
    headers.set("cache-control", cache !== null ? cache : "no-cache");
  } else {
    const cache = options.cacheControl;
    if (cache !== null) headers.set("cache-control", cache);
  }
  const asked = req.headers.get("if-none-match");
  if (asked !== null && __staticMatches(asked, file.tag))
    return new Response(null, { status: 304, headers: headers });
  headers.set("content-type", __staticType(file.path));
  headers.set("accept-ranges", "bytes");
  return new Response(file.bytes.clone(), { headers: headers });
}

// Where among the files the path names one, either by its fingerprinted path, its plain path,
// or for a directory its index file; a path ending in '/' names only a directory. index is -1
// when there is none.
function __staticEmbeddedMatch(
  files: Ref<__staticFile[]>,
  path: string,
  index: string,
): { index: i64; fingerprinted: boolean } {
  if (path !== "" && !path.endsWith("/")) {
    for (let i: usize = 0; i < files.length; i++)
      if (files[i].hashed !== "" && files[i].hashed === path)
        return { index: i as i64, fingerprinted: true };
    for (let i: usize = 0; i < files.length; i++)
      if (files[i].path === path)
        return { index: i as i64, fingerprinted: false };
  }
  const dir = path === "" || path.endsWith("/") ? path : path + "/";
  const wanted = dir + index;
  for (let i: usize = 0; i < files.length; i++)
    if (files[i].path === wanted)
      return { index: i as i64, fingerprinted: false };
  return { index: -1, fingerprinted: false };
}

// The segments of a path past skip, each percent-decoded before it is checked, so an encoded
// slash, dot or NUL is refused like a plain one; null when one is refused.
function __staticParts(path: string, skip: usize): string[] | null {
  const segments = path.split("/");
  let parts: string[] = [];
  for (let i = skip; i < segments.length; i++) {
    const part = __urlDecodeStrict(segments[i]);
    if (part === null) return null;
    // A trailing slash is kept, so it names only a directory; an empty segment anywhere else is
    // refused.
    if (part === "" && i + 1 === segments.length) {
      parts.push(part);
      continue;
    }
    // A leading dot refuses '.', '..' and hidden files such as '.env'.
    if (
      part === "" ||
      part.startsWith(".") ||
      part.includes("/") ||
      part.includes("\\") ||
      part.includes("\0")
    )
      return null;
    parts.push(part);
  }
  return parts;
}

// The time an HTTP date names in milliseconds, or null for other text.
function __staticDate(text: string): i64 | null {
  const t = __dateHttp(text.trim());
  return t === undefined ? null : t;
}

// The answer when no descriptor is left to look for a file or open it: it may well be there.
function __staticBusy(): Response {
  let res = new Response("Service Unavailable\n", { status: 503 });
  res.headers.set("retry-after", "1");
  return res;
}

function __staticMissing(): Response {
  return new Response("Not Found\n", { status: 404 });
}

function __staticHex(n: i64): string {
  const digits = "0123456789abcdef";
  let out = "";
  let rest = n < 0 ? 0 : n;
  while (true) {
    out = digits[(rest % 16) as usize] + out;
    rest = rest / 16;
    if (rest === 0) return out;
  }
}

// Whether an If-None-Match header names the ETag, compared weakly as RFC 9110 says for GET.
function __staticMatches(asked: string, tag: string): boolean {
  const strong = tag.slice(2);
  for (const each of asked.split(",")) {
    const t = each.trim();
    if (t === "*" || t === tag || t === strong) return true;
  }
  return false;
}

// The Content-Type for a file's extension, text types in UTF-8.
function __staticType(path: string): string {
  const name = path.slice(path.lastIndexOf("/") + 1);
  const dot = name.lastIndexOf(".");
  const ext = dot <= 0 ? "" : name.slice(dot + 1).toLowerCase();
  const text = "; charset=utf-8";
  if (ext === "html" || ext === "htm") return "text/html" + text;
  if (ext === "css") return "text/css" + text;
  if (ext === "js" || ext === "mjs") return "text/javascript" + text;
  if (ext === "json" || ext === "map") return "application/json" + text;
  if (ext === "txt") return "text/plain" + text;
  if (ext === "md") return "text/markdown" + text;
  if (ext === "csv") return "text/csv" + text;
  if (ext === "xml") return "application/xml" + text;
  if (ext === "svg") return "image/svg+xml" + text;
  if (ext === "png") return "image/png";
  if (ext === "jpg" || ext === "jpeg") return "image/jpeg";
  if (ext === "gif") return "image/gif";
  if (ext === "webp") return "image/webp";
  if (ext === "avif") return "image/avif";
  if (ext === "ico") return "image/x-icon";
  if (ext === "woff") return "font/woff";
  if (ext === "woff2") return "font/woff2";
  if (ext === "ttf") return "font/ttf";
  if (ext === "otf") return "font/otf";
  if (ext === "pdf") return "application/pdf";
  if (ext === "wasm") return "application/wasm";
  if (ext === "zip") return "application/zip";
  if (ext === "mp4") return "video/mp4";
  if (ext === "webm") return "video/webm";
  if (ext === "mp3") return "audio/mpeg";
  if (ext === "wav") return "audio/wav";
  return "application/octet-stream";
}

// WebSockets over HTTP/1.1, as RFC 6455 has a server speak them: text and binary messages, each
// whole however the client fragmented it, pings answered with pongs, and the close handshake.
// permessage-deflate is agreed to when a client offers it, with neither side keeping its context
// between messages, so a connection holds no compressor while idle; a subprotocol is agreed to when
// the route lists it.

// A WebSocket route's limits. maxMessageSize is the most bytes one message may take, past which
// the connection is closed with 1009; maxBuffered the most bytes sends and pongs may queue for a client
// that reads slowly, past which it is closed with 1013; idleTimeout how long the client may send
// nothing before it is pinged, and as long again before it is dropped, in milliseconds, 0 for
// never. The defaults are 16 MiB, 16 MiB and two minutes. protocols are the subprotocols the route
// speaks, none by default.
type WebSocketOptions = {
  maxMessageSize?: i64;
  maxBuffered?: i64;
  idleTimeout?: i64;
  protocols?: string[];
};
type __wsLimits = { maxMessageSize: i64; maxBuffered: i64; idleTimeout: i64 };
type __wsWhy = { code: i64; reason: string; heard: boolean };
// One end of an in-memory bidirectional byte pipe for in-process WebSocket sessions.
class __WsPipe {
  rx: Channel<u8[]>;
  tx: Channel<u8[]>;
  closed: AbortController;
  peerClosed: AbortController;

  constructor(
    rx: Channel<u8[]>,
    tx: Channel<u8[]>,
    closed: AbortController,
    peerClosed: AbortController,
  ) {
    this.rx = rx;
    this.tx = tx;
    this.closed = closed;
    this.peerClosed = peerClosed;
  }
}
type __wsLink = TcpStream | __WsPipe;
type __wsUpgrade = (
  conn: __wsLink,
  start: u8[],
  stop: AbortSignal,
) => Promise<void>;
type __wsHandler = (ws: ServerWebSocket, req: Request) => Promise<void>;

// Creates a connected in-memory pipe pair for in-process WebSocket sessions.
function __wsPipePair(): { client: __WsPipe; server: __WsPipe } {
  const c2s = new Channel<u8[]>(64);
  const s2c = new Channel<u8[]>(64);
  const clientClosed = new AbortController();
  const serverClosed = new AbortController();
  return {
    client: new __WsPipe(
      s2c.clone(),
      c2s.clone(),
      clientClosed.clone(),
      serverClosed.clone(),
    ),
    server: new __WsPipe(c2s, s2c, serverClosed, clientClosed),
  };
}

async function __wsLinkWrite(
  link: Ref<__wsLink>,
  bytes: u8[],
  signal: AbortSignal,
): Promise<void> throws IoError | AbortError {
  if (link instanceof __WsPipe) {
    if (link.closed.signal.aborted)
      throw new IoError("the WebSocket pipe is closed");
    const either = AbortSignal.any([signal, link.closed.signal.clone()]);
    try {
      await link.tx.send(bytes, either);
    } catch (e) {
      if (link.closed.signal.aborted)
        throw new IoError("the WebSocket pipe is closed");
      throw e;
    }
    return;
  }
  await link.write(bytes, signal);
}

async function __wsLinkRead(
  link: Ref<__wsLink>,
  stop: Ref<AbortSignal>,
  deadline: i64,
): Promise<u8[] | null> throws IoError {
  if (link instanceof __WsPipe) {
    if (stop.aborted || link.closed.signal.aborted) return [];
    try {
      let signal = AbortSignal.any([stop.clone(), link.closed.signal.clone()]);
      if (deadline > 0) {
        const left = deadline - nowMs();
        if (left <= 0) return null;
        signal = AbortSignal.any([
          stop.clone(),
          link.closed.signal.clone(),
          AbortSignal.timeout(left),
        ]);
      }
      const got = await link.rx.receive(signal);
      if (got === null) return [];
      return got;
    } catch (_e) {
      if (stop.aborted || link.closed.signal.aborted) return [];
      return null;
    }
  }
  return await Http1.readBy(link, stop, deadline);
}

function __wsLinkShut(link: Ref<__wsLink>) {
  if (link instanceof __WsPipe) {
    link.closed.abort();
    link.tx.close();
    return;
  }
  link.shutdown("both");
}
// Frames waiting to be written, whether a close frame has been queued or the connection has
// broken, after which nothing more is sent, the bell a send aborts to wake the writer, and the
// code of a close the client sent, or 0.
type __wsOut = {
  bytes: u8[];
  closing: boolean;
  bell: AbortController;
  heard: i64;
};
// What every handle on one connection shares. The stream is held in an array of at most one, so
// the session can take it out as it ends, and no sender kept elsewhere holds the socket open.
// The writer and the reader end once ending aborts; returned aborts as the handler returns.
// id names the connection in the rooms it subscribes to. deflate is the window permessage-deflate
// compresses with, in bits, or 0 when it wasn't agreed.
type __wsState = {
  conn: Lock<__wsLink[]>;
  out: Lock<__wsOut>;
  writing: Semaphore;
  ending: AbortController;
  returned: AbortController;
  maxBuffered: i64;
  id: i64;
  deflate: i64;
  taken: Atomic<i64>;
};
// The permessage-deflate offer agreed to: the server's window in bits, and the header answering it.
type __wsAgreed = { bits: i64; answer: string };

// Rooms, as Bun's topics: each room's subscribers keyed by connection id in a Map, plus a
// reverse index by connection id so disconnect cleanup touches only the rooms that connection
// joined. Publish snapshots members under the lock, then frames/compresses once and enqueues
// outside the rooms lock.
type __wsRoomEntry = shared<{ members: Lock<Map<i64, WebSocketSender>> }>;
type __wsRoomTable = {
  rooms: Map<string, __wsRoomEntry>;
  byConn: Map<i64, Set<string>>;
};
const __wsRooms = lazy(
  () =>
    new Lock<__wsRoomTable>({
      rooms: new Map<string, __wsRoomEntry>(),
      byConn: new Map<i64, Set<string>>(),
    }),
);
const __wsIds = new Atomic(0);

// Sends a message to every connection subscribed to the room but the one with id skip, giving
// how many it went to.
function __wsPublish(room: string, data: string | u8[], skip: i64): i64 {
  const opcode = typeof data === "string" ? 1 : 2;
  const payload = __httpBody(data);
  const entry = __wsRooms.update((table): __wsRoomEntry | null => {
    const found = table.rooms.get(room);
    return found === null ? null : found.clone();
  });
  if (entry === null) return 0;
  const targets = entry.members.update((members): WebSocketSender[] => {
    let out: WebSocketSender[] = [];
    for (const m of members.values()) {
      if (m.__wsId() !== skip) out.push(m.clone());
    }
    return out;
  });
  if (targets.length === 0) return 0;
  let plain: u8[] | null = null;
  let packed = new Map<i64, u8[]>();
  for (const m of targets) {
    const bits = m.__wsDeflate();
    if (bits === 0) {
      if (plain === null) plain = __wsFrame(opcode, payload);
      __wsQueueFrame(m.__wsState(), opcode, plain);
    } else {
      let frame = packed.get(bits);
      if (frame === null) {
        const built = __wsPacked(opcode, payload, bits);
        packed.set(bits, built.clone());
        frame = built;
      }
      __wsQueueFrame(m.__wsState(), opcode, frame);
    }
  }
  return targets.length as i64;
}

// Drops a connection from one room, or from every room for null, and rooms left empty.
function __wsLeave(id: i64, room: string | null) {
  __wsRooms.update((table) => {
    if (room !== null) {
      const entry = table.rooms.get(room);
      if (entry !== null) {
        const empty = entry.members.update((members): boolean => {
          members.delete(id);
          return members.size === 0;
        });
        if (empty) table.rooms.delete(room);
      }
      let joined = table.byConn.get(id);
      if (joined !== null) {
        joined.delete(room);
        if (joined.size === 0) table.byConn.delete(id);
        else table.byConn.set(id, joined);
      }
      return;
    }
    const joined = table.byConn.get(id);
    if (joined === null) return;
    for (const name of joined) {
      const entry = table.rooms.get(name);
      if (entry !== null) {
        const empty = entry.members.update((members): boolean => {
          members.delete(id);
          return members.size === 0;
        });
        if (empty) table.rooms.delete(name);
      }
    }
    table.byConn.delete(id);
  });
}

function __wsProtocolsOf(options: Ref<WebSocketOptions | null>): string[] {
  if (options === null) return [];
  const listed = options.protocols.clone();
  if (listed === null) return [];
  return listed.clone();
}

// The first subprotocol a client offers that the route lists, or null for none; protocol names
// are case-sensitive tokens.
function __wsChosen(
  offered: string | null,
  protocols: Ref<string[]>,
): string | null {
  if (offered === null) return null;
  for (const part of offered.split(",")) {
    const name = part.trim();
    if (protocols.includes(name)) return name;
  }
  return null;
}

// The first permessage-deflate offer whose parameters RFC 7692 allows and zlib can honour, or null
// for none or when the program has no zlib linked. An offer naming a parameter twice, one it
// doesn't define, or a bad window is declined, as is a server window of 8 bits, which zlib's raw
// deflate can't make. The answer turns off context takeover both ways, which either side may ask
// of the other, so each message is compressed alone.
function __wsAgree(offered: string | null): __wsAgreed | null {
  if (offered === null || !__wsZlibOn()) return null;
  for (const offer of offered.split(",")) {
    const params = offer.split(";");
    if (params[0].trim().toLowerCase() !== "permessage-deflate") continue;
    let bits: i64 = 15;
    let named = false;
    let ok = true;
    let names: string[] = [];
    for (let i: usize = 1; i < params.length; i++) {
      const eq = params[i].indexOf("=");
      const name = (eq < 0 ? params[i].clone() : params[i].slice(0, eq))
        .trim()
        .toLowerCase();
      let value = eq < 0 ? "" : params[i].slice(eq + 1).trim();
      if (value.length >= 2 && value.startsWith('"') && value.endsWith('"'))
        value = value.slice(1, (value.length as i64) - 1);
      const window = __wsWindow(value);
      if (names.includes(name)) ok = false;
      names.push(name.clone());
      if (
        name === "server_no_context_takeover" ||
        name === "client_no_context_takeover"
      ) {
        if (eq >= 0) ok = false;
      } else if (name === "server_max_window_bits") {
        if (window < 9) ok = false;
        bits = window;
        named = true;
      } else if (name === "client_max_window_bits") {
        if (eq >= 0 && window < 8) ok = false;
      } else ok = false;
    }
    if (!ok) continue;
    const answer =
      "permessage-deflate; server_no_context_takeover; client_no_context_takeover";
    return {
      bits: bits,
      answer: named
        ? answer + "; server_max_window_bits=" + String(bits)
        : answer,
    };
  }
  return null;
}

// A window size parameter's bits, 8 to 15 written without a leading zero, or -1.
function __wsWindow(value: string): i64 {
  const at = ["8", "9", "10", "11", "12", "13", "14", "15"].indexOf(value);
  return at < 0 ? -1 : at + 8;
}

function __wsLimitsOf(options: WebSocketOptions | null): __wsLimits {
  let limits: __wsLimits = {
    maxMessageSize: 16777216,
    maxBuffered: 16777216,
    idleTimeout: 120000,
  };
  if (options === null) return limits;
  const size = options.maxMessageSize;
  if (size !== null) limits.maxMessageSize = size;
  const buffered = options.maxBuffered;
  if (buffered !== null) limits.maxBuffered = buffered;
  const idle = options.idleTimeout;
  if (idle !== null) limits.idleTimeout = idle;
  assert(
    limits.maxMessageSize >= 0 &&
      limits.maxBuffered >= 0 &&
      limits.idleTimeout >= 0,
    "a WebSocket route's maxMessageSize, maxBuffered and idleTimeout can't be negative",
  );
  // A frame's end, its length past a 14-byte head, then stays far from the i64 maximum.
  if (limits.maxMessageSize > 281474976710656)
    limits.maxMessageSize = 281474976710656;
  return limits;
}

// A connection a WebSocket route's handler has: the messages the client sends, read with
// 'for await (const m of ws)', each a string for a text message and bytes for a binary one, and
// sends and a close back. The loop ends once the connection closes, from either side.
class ServerWebSocket {
  #socket: WebSocketSender;
  #incoming: Channel<string | u8[]>;
  #protocol: string;

  constructor(
    socket: WebSocketSender,
    incoming: Channel<string | u8[]>,
    protocol: string,
  ) {
    this.#socket = socket;
    this.#incoming = incoming;
    this.#protocol = protocol;
  }

  // The subprotocol agreed at the handshake, or "" for none, as a browser's WebSocket gives it.
  get protocol(): string {
    return this.#protocol.clone();
  }

  // Queues a message, text for a string and binary for bytes; one sent after the connection
  // closed is dropped.
  send(data: string | u8[]) {
    this.#socket.send(data);
  }

  // Starts the close handshake with a code, 1000 or one of 3000 to 4999, and a reason of at most
  // 123 bytes. Messages that arrive before the client answers are still read.
  close(code?: i64, reason?: string) {
    this.#socket.close(code, reason);
  }

  // Waits until everything queued so far is written, so a handler sending a lot can keep pace
  // with a client that reads slowly.
  async flush(): Promise<void> {
    await this.#socket.flush();
  }

  // The bytes queued and not yet written, frame heads included, as Bun counts them: a handler
  // can hold off sending while a slow client lets this grow.
  get bufferedAmount(): i64 {
    return this.#socket.bufferedAmount;
  }

  // Whether nothing more will be sent: a close was queued, or the connection ended or broke.
  get closed(): boolean {
    return this.#socket.closed;
  }

  // Queues a ping carrying a string's UTF-8 or the bytes, at most 125 of them. The client's pong
  // is read like any frame, so it keeps an idle connection from timing out.
  ping(payload?: string | u8[]) {
    this.#socket.ping(payload);
  }

  // A handle other tasks can send on and close with, kept as long as they like; once the
  // connection closes, what they send is dropped.
  sender(): WebSocketSender {
    return this.#socket.clone();
  }

  // Joins a room, so what is published to it is sent here too, until unsubscribe or the
  // connection closes. Joining twice is joining once.
  subscribe(room: string) {
    this.#socket.subscribe(room);
  }

  unsubscribe(room: string) {
    this.#socket.unsubscribe(room);
  }

  isSubscribed(room: string): boolean {
    return this.#socket.isSubscribed(room);
  }

  // Sends a message to every other connection in the room, as Bun's ws.publish does, giving how
  // many it went to. This connection needn't be in the room.
  publish(room: string, data: string | u8[]): i64 {
    return __wsPublish(room, data, this.#socket.__wsId());
  }

  // What 'for await' over the socket reads: the messages, until the connection closes.
  __wsMessages(): Channel<string | u8[]> {
    return this.#incoming.clone();
  }
}

// Sends on a WebSocket from any task. A message sent after the connection closed is dropped.
// Whether a WebSocket upgrade offers `protocol` among its Sec-WebSocket-Protocol values.
function __wsOffered(req: Ref<Request>, protocol: string): boolean {
  const offered = req.headers.get("sec-websocket-protocol");
  if (offered === null) return false;
  for (const p of offered.split(",")) if (p.trim() === protocol) return true;
  return false;
}

// A Router channel's connection: the client's messages read as In, the server's written from Out,
// each one JSON text.
class ChannelSocket<In, Out> {
  #ws: ServerWebSocket;
  #incoming: Channel<string | u8[]>;

  constructor(ws: ServerWebSocket) {
    this.#incoming = ws.__wsMessages();
    this.#ws = ws;
  }

  // The client's next message, or null once the connection has closed; a message that isn't
  // JSON of In throws, and the handler decides whether to close.
  async receive(): Promise<In | null> throws JsonError {
    const m = await this.#incoming.receive();
    if (m === null) return null;
    const text = typeof m === "string" ? m : new TextDecoder().decode(m);
    return JSON.parse<In>(text);
  }

  send(message: Ref<Out>) {
    this.#ws.send(JSON.stringify(message));
  }

  close(code?: i64, reason?: string) {
    this.#ws.close(code, reason);
  }

  get closed(): boolean {
    return this.#ws.closed;
  }

  sender(): WebSocketSender {
    return this.#ws.sender();
  }
}

class WebSocketSender {
  #state: shared<__wsState>;

  constructor(state: shared<__wsState>) {
    this.#state = state;
  }

  send(data: string | u8[]) {
    const text = typeof data === "string";
    __wsQueue(this.#state.clone(), text ? 1 : 2, __httpBody(data));
  }

  close(code?: i64, reason?: string) {
    const c = code ?? 1000;
    const r = reason ?? "";
    assert(
      c === 1000 || (c >= 3000 && c <= 4999),
      "a WebSocket close code is 1000 or one of 3000 to 4999, not " + String(c),
    );
    assert(
      new TextEncoder().encode(r).length <= 123,
      "a WebSocket close reason takes at most 123 bytes of UTF-8",
    );
    __wsQueue(this.#state.clone(), 8, __wsClosing(c, r));
  }

  async flush(): Promise<void> {
    // A task of its own, so a handler that stops waiting doesn't leave the client part of a frame.
    await spawn(__wsFlush(this.#state.clone()));
  }

  get bufferedAmount(): i64 {
    return this.#state.out.update((o) => o.bytes.length as i64);
  }

  get closed(): boolean {
    return (
      this.#state.ending.signal.aborted ||
      this.#state.out.update((o) => o.closing)
    );
  }

  ping(payload?: string | u8[]) {
    let bytes: u8[] = [];
    if (payload !== null) bytes = __httpBody(payload);
    assert(bytes.length <= 125, "a WebSocket ping carries at most 125 bytes");
    __wsQueue(this.#state.clone(), 9, bytes);
  }

  subscribe(room: string) {
    if (this.closed) return;
    const id = this.#state.id;
    const me = this.clone();
    __wsRooms.update((table) => {
      let entry = table.rooms.get(room);
      if (entry === null) {
        entry = shared<{ members: Lock<Map<i64, WebSocketSender>> }>({
          members: new Lock<Map<i64, WebSocketSender>>(
            new Map<i64, WebSocketSender>(),
          ),
        });
        table.rooms.set(room.clone(), entry.clone());
      }
      const added = entry.members.update((members): boolean => {
        if (members.has(id)) return false;
        members.set(id, me.clone());
        return true;
      });
      if (!added) return;
      let joined = table.byConn.get(id) ?? new Set<string>();
      joined.add(room.clone());
      table.byConn.set(id, joined);
    });
  }

  unsubscribe(room: string) {
    __wsLeave(this.#state.id, room);
  }

  isSubscribed(room: string): boolean {
    const id = this.#state.id;
    const entry = __wsRooms.update((table): __wsRoomEntry | null => {
      const found = table.rooms.get(room);
      return found === null ? null : found.clone();
    });
    if (entry === null) return false;
    return entry.members.update((members): boolean => members.has(id));
  }

  publish(room: string, data: string | u8[]): i64 {
    return __wsPublish(room, data, this.#state.id);
  }

  __wsId(): i64 {
    return this.#state.id;
  }

  __wsDeflate(): i64 {
    return this.#state.deflate;
  }

  // A close the client or the server's own rules call for, with a code a program can't send.
  __wsEnd(code: i64, reason: string) {
    __wsQueue(this.#state.clone(), 8, __wsClosing(code, reason));
  }

  // The session's close as the handler returns: the client's own code when it closed first.
  __wsFinish(code: i64) {
    this.#state.returned.abort();
    const heard = this.#state.out.update((o) => o.heard);
    this.__wsEnd(heard !== 0 ? heard : code, "");
  }

  __wsHeard(code: i64) {
    this.#state.out.update((o) => {
      o.heard = code;
    });
  }

  __wsReturned(): AbortSignal {
    return this.#state.returned.signal;
  }

  __wsPong(payload: u8[]) {
    __wsQueue(this.#state.clone(), 10, payload);
  }

  __wsPing() {
    __wsQueue(this.#state.clone(), 9, []);
  }

  // Nothing more is sent, as when the client has gone.
  __wsStop() {
    this.#state.out.update((o) => {
      o.closing = true;
    });
  }

  __wsState(): shared<__wsState> {
    return this.#state.clone();
  }

  // Bytes the client has taken so far.
  __wsTaken(): i64 {
    return this.#state.taken.load();
  }

  // Closes the connection under a write its client isn't reading.
  __wsShut() {
    this.#state.conn.update((c) => {
      for (const conn of c) __wsLinkShut(conn);
    });
  }

  // Closes the server-to-client channel of an in-memory pipe once the session finishes.
  __wsClosePipe() {
    this.#state.conn.update((c) => {
      for (const conn of c) {
        if (conn instanceof __WsPipe) conn.tx.close();
      }
    });
  }

  // The stream given up, so senders kept after the connection ends don't hold it open.
  __wsRelease() {
    this.#state.conn.update((c) => {
      c.pop();
    });
  }
}

// The handshake's answer: a 101 accepting the key, a 405 to a HEAD request, which reaches GET
// routes, a 426 to a request that isn't an upgrade to WebSocket version 13, or a 400 for a key
// that isn't 16 bytes in base64.
function __wsHandshake(req: Ref<Request>, protocols: Ref<string[]>): Response {
  if (req.method !== "GET") {
    let allow = new Headers();
    allow.set("allow", "GET");
    return new Response("Method Not Allowed\n", {
      status: 405,
      headers: allow,
    });
  }
  const upgrade = req.headers.get("upgrade");
  const connection = req.headers.get("connection");
  let headers = new Headers();
  if (
    upgrade === null ||
    connection === null ||
    !Http1.hasToken(upgrade, "websocket") ||
    !Http1.hasToken(connection, "upgrade")
  ) {
    headers.set("upgrade", "websocket");
    return new Response("Upgrade Required\n", {
      status: 426,
      headers: headers,
    });
  }
  if (req.headers.get("sec-websocket-version") !== "13") {
    headers.set("sec-websocket-version", "13");
    return new Response("Upgrade Required\n", {
      status: 426,
      headers: headers,
    });
  }
  const key = req.headers.get("sec-websocket-key");
  if (key === null || !__wsKey(key))
    return new Response("Bad Request\n", { status: 400 });
  const accept = __wsAccept(key);
  if (accept === null)
    return new Response("Internal Server Error\n", { status: 500 });
  headers.set("upgrade", "websocket");
  headers.set("sec-websocket-accept", accept);
  const chosen = __wsChosen(
    req.headers.get("sec-websocket-protocol"),
    protocols,
  );
  if (chosen !== null) headers.set("sec-websocket-protocol", chosen);
  return new Response(null, { status: 101, headers: headers });
}

// Whether a Sec-WebSocket-Key is 16 bytes in base64: 22 characters of the alphabet and '=='.
function __wsKey(key: string): boolean {
  if (key.length !== 24 || !key.endsWith("==")) return false;
  for (let i = 0; i < 22; i++) {
    const c = key.charCodeAt(i) as i64;
    const ok =
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c === 43 ||
      c === 47;
    if (!ok) return false;
  }
  return true;
}

declare function fsh_rt_crypto_digest(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  rounds: i64,
  out: MutPtr<u8>,
): i64;

// Sec-WebSocket-Accept for a key: the SHA-1 of the key and the protocol's GUID, in base64, or
// null when OpenSSL, which hashes it, wasn't there to link.
function __wsAccept(key: string): string | null {
  const data = new TextEncoder().encode(
    key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11",
  );
  const none: u8[] = [0 as u8];
  let out: u8[] = new Array(32).fill(0 as u8);
  const ok = unsafe {
    fsh_rt_crypto_digest(
      4,
      ptrOf(none[0]),
      0,
      ptrOf(data[0]),
      data.length as i64,
      0,
      mutPtrOf(out[0]),
    )
  };
  if (ok !== 1) return null;
  return __arrayBase64Text(out.slice(0, 20), false, true);
}

// A frame from the server, which is never masked: final, with the opcode and payload.
function __wsFrame(opcode: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let out: u8[] = [];
  out.reserve(n + 10);
  out.push((128 | opcode) as u8);
  if (n < 126) out.push(n as u8);
  else if (n < 65536) {
    out.push(126 as u8);
    out.push((n >> 8) as u8);
    out.push((n & 255) as u8);
  } else {
    out.push(127 as u8);
    for (let shift = 56; shift >= 0; shift -= 8)
      out.push(((n >> shift) & 255) as u8);
  }
  for (const b of payload) out.push(b);
  return out;
}

// A data frame whose payload is deflated, with RSV1 set to say so, when that makes it smaller. A
// run ending in a final block takes one 0 byte after it, which RFC 7692 has stand for the empty
// stored block a sync flush ends with, less the 4 bytes every message drops.
function __wsPacked(opcode: i64, payload: Ref<u8[]>, bits: i64): u8[] {
  let run = __wsZlib(false, bits, payload, 9007199254740991);
  if (run.code !== 0 || run.bytes.length + 1 >= payload.length)
    return __wsFrame(opcode, payload);
  run.bytes.push(0 as u8);
  return __wsFrame(64 | opcode, run.bytes);
}

// A close frame's payload: the code in two bytes, then the reason.
function __wsClosing(code: i64, reason: string): u8[] {
  let out: u8[] = [(code >> 8) as u8, (code & 255) as u8];
  for (const b of new TextEncoder().encode(reason)) out.push(b);
  return out;
}

// Queues a pre-framed message and wakes the writer.
function __wsQueueFrame(
  state: shared<__wsState>,
  opcode: i64,
  frame: Ref<u8[]>,
) {
  const limit = state.maxBuffered;
  state.out.update((o) => {
    if (o.closing) return;
    if (opcode !== 8 && ((o.bytes.length + frame.length) as i64) > limit) {
      o.closing = true;
      for (const b of __wsFrame(8, __wsClosing(1013, "send buffer full")))
        o.bytes.push(b);
    } else {
      if (opcode === 8) o.closing = true;
      for (const b of frame) o.bytes.push(b);
    }
    o.bell.abort();
  });
}

// Queues a frame and wakes the writer. Nothing is queued once a close has been, and any other
// frame that would take the queue past its limit, pongs to a client that pings and never reads
// included, closes the connection with 1013 instead.
function __wsQueue(state: shared<__wsState>, opcode: i64, payload: u8[]) {
  const frame =
    (opcode === 1 || opcode === 2) && state.deflate !== 0
      ? __wsPacked(opcode, payload, state.deflate)
      : __wsFrame(opcode, payload);
  __wsQueueFrame(state, opcode, frame);
}

// Writes what sends queue, from when the connection opens until the session ends.
async function __wsWriter(state: shared<__wsState>): Promise<void> {
  const ending = state.ending.signal;
  while (!ending.aborted) {
    // The bell is replaced under the queue's lock, so a send can't ring the old one unheard.
    const bell = state.out.update((o): AbortSignal | null => {
      if (o.bytes.length > 0) return null;
      o.bell = new AbortController();
      return o.bell.signal;
    });
    if (bell !== null) {
      const either = AbortSignal.any([bell, ending.clone()]);
      await Http1.abortOf(either);
    } else await __wsFlush(state.clone());
  }
}

const __WS_PIECE: i64 = 16384;

// Writes what is queued, by the writer or a handler's flush, one at a time so frames never
// interleave. A write that fails or
// takes over 30 seconds ends the connection.
async function __wsFlush(state: shared<__wsState>): Promise<void> {
  const _turn = await state.writing.acquire();
  while (true) {
    const conn = state.conn.update((c) => (c.length > 0 ? c[0].clone() : null));
    if (conn === null) return;
    const bytes = state.out.update((o) => o.bytes.splice(0));
    if (bytes.length === 0) return;
    const by = AbortSignal.timeout(30000);
    try {
      // In pieces, so a stopping server can tell a client that reads slowly from one that doesn't.
      let from: i64 = 0;
      const n = bytes.length as i64;
      while (from < n) {
        const to = from + __WS_PIECE < n ? from + __WS_PIECE : n;
        await __wsLinkWrite(conn, Http1.take(bytes, from, to), by.clone());
        state.taken.add(to - from);
        from = to;
      }
    } catch (e) {
      state.out.update((o) => {
        o.closing = true;
        o.bytes = [];
      });
      state.ending.abort();
      return;
    }
  }
}

// Runs a WebSocket route's handler on an upgraded connection, while a reader takes the client's
// frames, and closes the connection once the handler returns: with 1000, 1011 when it panicked,
// or 1001 when the server stops and it hasn't returned a second later. The client's own close
// is waited for 5 seconds, then the connection ends.
async function __wsSession(
  conn: __wsLink,
  start: u8[],
  stop: AbortSignal,
  limits: __wsLimits,
  handler: __wsHandler,
  req: Request,
  deflate: i64,
  protocol: string,
): Promise<void> {
  const incoming = new Channel<string | u8[]>(16);
  const ending = new AbortController();
  const streams: __wsLink[] = [conn.clone()];
  const socket = new WebSocketSender(
    shared<__wsState>({
      conn: new Lock(streams),
      out: new Lock<__wsOut>({
        bytes: [],
        closing: false,
        bell: new AbortController(),
        heard: 0,
      }),
      writing: new Semaphore(1),
      ending: ending.clone(),
      returned: new AbortController(),
      maxBuffered: limits.maxBuffered,
      id: __wsIds.add(1) + 1,
      deflate: deflate,
      taken: new Atomic(0),
    }),
  );
  spawn(__wsWriter(socket.__wsState()));
  const reader = spawn(
    __wsRead(
      conn,
      start,
      socket.clone(),
      incoming.clone(),
      stop.clone(),
      ending.signal,
      limits,
    ),
  );
  const ws = new ServerWebSocket(socket.clone(), incoming, protocol);
  const code = await Promise.race([
    __wsRun(handler, ws, req),
    __wsGraced(stop),
  ]);
  socket.__wsFinish(code);
  const flushed = await Promise.race([
    __wsFlushed(socket),
    __wsStalled(socket, stop),
  ]);
  if (!flushed) socket.__wsShut();
  await Promise.race([__wsJoined(reader), Http1.late(5000)]);
  ending.abort();
  __wsLeave(socket.__wsId(), null);
  socket.__wsClosePipe();
  socket.__wsRelease();
}

// False, once the server is stopping and the client has taken nothing for a second, or hasn't taken
// all that is queued in the 30 a write may take.
async function __wsStalled(
  socket: Ref<WebSocketSender>,
  stop: Ref<AbortSignal>,
): Promise<boolean> {
  await Http1.abortOf(stop);
  let taken = socket.__wsTaken();
  for (let s = 0; s < 30; s++) {
    await sleep(1000);
    const now = socket.__wsTaken();
    if (now === taken) return false;
    taken = now;
  }
  return false;
}

async function __wsFlushed(socket: Ref<WebSocketSender>): Promise<boolean> {
  await socket.flush();
  return true;
}

// 1000 once the handler returns, or 1011 when it panicked: it runs as a task of its own, so a
// panic ends only it.
async function __wsRun(
  handler: __wsHandler,
  ws: ServerWebSocket,
  req: Request,
): Promise<i64> {
  try {
    await spawn(__wsCall(handler, ws, req)).join();
    return 1000;
  } catch (e) {
    return 1011;
  }
}

async function __wsCall(
  handler: __wsHandler,
  ws: ServerWebSocket,
  req: Request,
): Promise<void> {
  await handler(ws, req);
}

// 1001, a second after the server stops.
async function __wsGraced(stop: Ref<AbortSignal>): Promise<i64> {
  await Http1.graced(stop, 1000);
  return 1001;
}

async function __wsJoined(reader: JoinHandle<void>): Promise<boolean> {
  try {
    await reader.join();
  } catch (e) {}
  return true;
}

// Reads the client's frames until the connection closes: whole messages go to the handler, pings
// are answered, and a frame breaking the protocol closes the connection with the code RFC 6455
// gives for it. Ends with the messages closed, so the handler's loop ends too.
async function __wsRead(
  conn: __wsLink,
  start: u8[],
  socket: WebSocketSender,
  incoming: Channel<string | u8[]>,
  stop: AbortSignal,
  ending: AbortSignal,
  limits: __wsLimits,
): Promise<void> {
  const signal = AbortSignal.any([stop.clone(), ending]);
  let buffer = start;
  try {
    const why = await __wsFrames(
      conn,
      buffer,
      socket,
      incoming,
      signal,
      limits,
    );
    // A frame breaking the protocol is answered before the messages end: the handler returns
    // once they do, and the 1000 its return closes with would otherwise race the code it earned.
    if (why !== null && !why.heard) {
      socket.__wsEnd(why.code, why.reason);
      incoming.close();
      return;
    }
    // The client's code, or the end of sending when it went, is settled before the messages end:
    // the handler returns once they do, on another thread, and closes with the code it finds, a
    // 1000 that would otherwise reach a dropped client.
    if (why !== null) socket.__wsHeard(why.code);
    else if (stop.aborted) socket.__wsEnd(1001, "");
    else socket.__wsStop();
    incoming.close();
    if (why !== null) {
      // The client's close is answered once the handler returns, so its replies to what came
      // before go out first, or after a second when it doesn't.
      const either = AbortSignal.any([
        socket.__wsReturned(),
        AbortSignal.timeout(1000),
      ]);
      await Http1.abortOf(either);
      socket.__wsEnd(why.code, "");
    }
  } catch (e) {
    socket.__wsStop();
    incoming.close();
  }
}

// Maximum number of fragments permitted in a single WebSocket message.
const __WS_MAX_FRAGMENTS: i64 = 1024;

// The frames' loop: null once the client went, or the code and reason to close with, which the
// client gave when it was heard closing.
async function __wsFrames(
  conn: Ref<__wsLink>,
  buffer: Mut<u8[]>,
  socket: Ref<WebSocketSender>,
  incoming: Ref<Channel<string | u8[]>>,
  signal: Ref<AbortSignal>,
  limits: __wsLimits,
): Promise<__wsWhy | null> throws IoError | AbortError {
  let message: u8[] = [];
  // The opcode of the message whose frames are arriving, or 0 between messages, and whether its
  // first frame said it was deflated.
  let kind: i64 = 0;
  let fragments: i64 = 0;
  let packed = false;
  let at: i64 = 0;
  const deflate = socket.__wsDeflate() !== 0;
  while (true) {
    const started = await __wsFill(
      conn,
      buffer,
      at + 2,
      socket,
      signal,
      limits.idleTimeout,
    );
    if (!started) return null;
    const first = buffer[at as usize] as i64;
    const second = buffer[(at + 1) as usize] as i64;
    const fin = (first & 128) !== 0;
    const opcode = first & 15;
    // RSV1 marks a message's first frame as deflated, once permessage-deflate was agreed.
    const rsv1 = (first & 64) !== 0;
    if (
      (first & 48) !== 0 ||
      (rsv1 && (!deflate || opcode === 0 || opcode >= 8))
    )
      return { code: 1002, reason: "reserved bits are set", heard: false };
    if ((second & 128) === 0)
      return {
        code: 1002,
        reason: "a client's frames must be masked",
        heard: false,
      };
    if (opcode > 10 || (opcode > 2 && opcode < 8))
      return { code: 1002, reason: "unknown opcode", heard: false };
    let length = second & 127;
    let head: i64 = 2;
    if (length >= 126) {
      head = length === 126 ? 4 : 10;
      const sized = await __wsFill(
        conn,
        buffer,
        at + head,
        socket,
        signal,
        limits.idleTimeout,
      );
      if (!sized) return null;
      // The 8-byte form's top bit must be clear, so the length fits an i64.
      if (head === 10 && ((buffer[(at + 2) as usize] as i64) & 128) !== 0)
        return { code: 1009, reason: "message too big", heard: false };
      length = 0;
      for (let i = 2; i < head; i++)
        length = (length << 8) | (buffer[(at + i) as usize] as i64);
    }
    if (opcode >= 8 && (!fin || length > 125))
      return {
        code: 1002,
        reason: "control frames are whole and at most 125 bytes",
        heard: false,
      };
    // Compared without adding, since a client's length can be near the i64 maximum.
    if (opcode < 8 && length > limits.maxMessageSize - (message.length as i64))
      return { code: 1009, reason: "message too big", heard: false };
    const end = head + 4 + length;
    const whole = await __wsFill(
      conn,
      buffer,
      at + end,
      socket,
      signal,
      limits.idleTimeout,
    );
    if (!whole) return null;
    let payload: u8[] = [];
    payload.reserve(length);
    for (let i = 0; i < length; i++)
      payload.push(
        buffer[(at + head + 4 + i) as usize] ^
          buffer[(at + head + (i & 3)) as usize],
      );
    at += end;
    if (at === (buffer.length as i64)) {
      buffer.splice(0);
      at = 0;
    } else if (at >= 65536 && at * 2 >= (buffer.length as i64)) {
      const rest = buffer.slice(at);
      buffer.splice(0);
      for (const b of rest) buffer.push(b);
      at = 0;
    }
    if (opcode === 9) socket.__wsPong(payload);
    else if (opcode === 8) {
      if (length === 1)
        return {
          code: 1002,
          reason: "a close frame's code takes two bytes",
          heard: false,
        };
      if (length === 0) return { code: 1000, reason: "", heard: true };
      const code = ((payload[0] as i64) << 8) | (payload[1] as i64);
      const allowed =
        (code >= 1000 && code <= 1003) ||
        (code >= 1007 && code <= 1014) ||
        (code >= 3000 && code <= 4999);
      if (!allowed)
        return {
          code: 1002,
          reason: "a close code the protocol doesn't allow",
          heard: false,
        };
      if (!__wsUtf8(payload.slice(2)))
        return {
          code: 1007,
          reason: "a close reason must be UTF-8",
          heard: false,
        };
      return { code: code, reason: "", heard: true };
    } else if (opcode !== 10) {
      if (opcode === 0 && kind === 0)
        return {
          code: 1002,
          reason: "a continuation frame with no message to continue",
          heard: false,
        };
      if (opcode !== 0 && kind !== 0)
        return {
          code: 1002,
          reason: "a new message began before the last one ended",
          heard: false,
        };
      if (opcode !== 0) {
        kind = opcode;
        packed = rsv1;
        fragments = 1;
      } else {
        fragments += 1;
        if (fragments > __WS_MAX_FRAGMENTS)
          return {
            code: 1008,
            reason: "too many message fragments",
            heard: false,
          };
      }
      for (const b of payload) message.push(b);
      if (fin) {
        let done = message.splice(0);
        if (packed) {
          for (const b of [0, 0, 255, 255]) done.push(b as u8);
          const run = __wsZlib(true, 15, done, limits.maxMessageSize);
          if (run.code === 2)
            return { code: 1009, reason: "message too big", heard: false };
          if (run.code !== 0)
            return {
              code: 1007,
              reason: "a deflated message's data is corrupt",
              heard: false,
            };
          done = run.bytes;
        }
        const text = kind === 1;
        kind = 0;
        fragments = 0;
        if (text && !__wsUtf8(done))
          return {
            code: 1007,
            reason: "a text message must be UTF-8",
            heard: false,
          };
        if (text)
          await incoming.send(new TextDecoder().decode(done), signal.clone());
        else await incoming.send(done, signal.clone());
      }
    }
  }
}

// Whether the buffer holds need bytes, reading more until it does: false once the connection
// ends, or the client sent nothing for two idle timeouts, a ping going out after the first.
async function __wsFill(
  conn: Ref<__wsLink>,
  buffer: Mut<u8[]>,
  need: i64,
  socket: Ref<WebSocketSender>,
  signal: Ref<AbortSignal>,
  idle: i64,
): Promise<boolean> throws IoError {
  let pinged = false;
  while ((buffer.length as i64) < need) {
    const got = await __wsLinkRead(conn, signal, Http1.after(idle));
    if (got === null) {
      if (pinged) return false;
      socket.__wsPing();
      pinged = true;
      continue;
    }
    if (got.length === 0) return false;
    pinged = false;
    for (const b of got) buffer.push(b);
  }
  return true;
}

// Whether bytes are well-formed UTF-8: no overlong forms, surrogates, or code points past U+10FFFF.
function __wsUtf8(bytes: Ref<u8[]>): boolean {
  let i: usize = 0;
  while (i < bytes.length) {
    const c = bytes[i] as i64;
    if (c < 128) {
      i++;
      continue;
    }
    let more: usize = 0;
    let point: i64 = 0;
    let least: i64 = 0;
    if (c >= 194 && c <= 223) {
      more = 1;
      point = c & 31;
      least = 128;
    } else if (c >= 224 && c <= 239) {
      more = 2;
      point = c & 15;
      least = 2048;
    } else if (c >= 240 && c <= 244) {
      more = 3;
      point = c & 7;
      least = 65536;
    } else return false;
    if (i + more >= bytes.length) return false;
    for (let k: usize = 1; k <= more; k++) {
      const d = bytes[i + k] as i64;
      if ((d & 192) !== 128) return false;
      point = (point << 6) | (d & 63);
    }
    if (point < least || point > 1114111 || (point >= 55296 && point <= 57343))
      return false;
    i += more + 1;
  }
  return true;
}

// The wire format of HTTP/1.x.
declare function fsh_rt_bytes_append(
  to: MutPtr<u8[]>,
  from: Ptr<u8>,
  count: i64,
): void;

// A task reading from a client while its request is handled, and what stops it.
type __serveWatch = { done: AbortController; early: JoinHandle<u8[]> };

class Http1 {
  // A connection's requests, counted while it is open so the server can wait for it at shutdown.
  static async tracked(
    conn: TcpStream,
    handler: ServeHandler,
    host: string,
    stop: AbortSignal,
    live: shared<{ count: Atomic<i64> }>,
    limits: __serveLimits,
  ): Promise<void> {
    let mine = limits;
    try {
      mine.peer = conn.peerAddr().host;
    } catch (e) {}
    using counted = new __ServeCounted(live, conn.clone());
    await serveConnection(conn, handler, host, stop, mine);
    counted.over = true;
  }

  // A serve option's value, or its default when it isn't given; serve refuses a negative one.
  static option(
    given: i64 | null,
    fallback: i64,
    name: string,
    unit: string,
  ): i64 throws IoError {
    if (given === null) return fallback;
    if (given < 0)
      throw new IoError(
        "serve's " +
          name +
          " is " +
          String(given) +
          ", but it can't be negative; give it in " +
          unit,
      );
    return given;
  }

  // A request limit's value, 0 when it isn't given; serve refuses one that isn't positive.
  static limit(
    given: i64 | null,
    name: string,
    unit: string,
  ): i64 throws IoError {
    if (given === null) return 0;
    if (given <= 0)
      throw new IoError(
        "serve's limits." +
          name +
          " is " +
          String(given) +
          ", but it must be positive; give it in " +
          unit,
      );
    return given;
  }

  // Which of a request budget's limits went over, 0 none, 1 bytes, 2 tasks, 3 CPU, releasing the
  // count serve holds on it; a budget of 0 is none.
  static budgetSpent(budget: i64): i64 {
    if (budget === 0) return 0;
    const over = unsafe { fsh_rt_budget_over(budget) };
    unsafe {
      fsh_rt_budget_release(budget);
    }
    return over;
  }

  static budgetStatus(over: i64): i64 {
    return over === 2 ? 429 : 503;
  }

  // The response a request that went over its budget gets in place of its handler's.
  static overBudget(over: i64): Response {
    const name =
      over === 1
        ? "maxRequestBytes"
        : over === 2
          ? "maxRequestTasks"
          : "maxRequestCpuMs";
    return new Response("request budget exceeded: " + name + "\n", {
      status: Http1.budgetStatus(over),
    });
  }

  // The deadline ms from now, or 0, no deadline, for a timeout of 0.
  static after(ms: i64): i64 {
    return ms === 0 ? 0 : nowMs() + ms;
  }

  // The earlier of two deadlines, where 0 is none.
  static sooner(a: i64, b: i64): i64 {
    if (a === 0) return b;
    if (b === 0 || a < b) return a;
    return b;
  }

  // The response for a handler that panicked: what serve's error option builds from the panic,
  // or an empty 500 without one, when it panics too, or when what it builds can't be sent.
  // ponytail: a streamed body it builds goes out empty, since send writes bytes bodies alone;
  // stream it as a handler's response is if that matters.
  static async panicked(
    error: Ref<__serveError>,
    e: TaskPanic,
  ): Promise<Response> {
    if (error.build.length === 0) return new Response("", { status: 500 });
    try {
      const res = await spawn(
        Http1.buildError(error.build[0].clone(), e),
      ).join();
      if (Http1.sendable(res)) return res;
    } catch (e) {}
    return new Response("", { status: 500 });
  }

  static async buildError(
    error: ServeErrorHandler,
    e: TaskPanic,
  ): Promise<Response> {
    return error(e);
  }

  // The handler's task is the request's, so the request ID it sets here is what std:log's entries
  // carry in it and every task it spawns, across awaits; the response echoes it. std:metrics counts
  // the request here, whether HTTP/1 or HTTP/2 carried it, and std:log's FISH_LOG may log it.
  static async handle(handler: ServeHandler, req: Request): Promise<Response> {
    using _reqCtx = new __HttpRequestContext(req.signal.clone());
    const given = req.headers.get("x-request-id");
    const id =
      given !== null && __logUsable(given)
        ? given
        : __traceHex([__traceFresh()[0]]);
    const slot = __logBegin(id.clone());
    __errorsSetRequestId(id.clone());
    const method = req.method.clone();
    const path = req.path.clone();
    const diagFinish = __diagHttpFinishOn();
    const diagUrl = diagFinish ? req.url.clone() : "";
    const began = __metricsStart();
    const at = performance.now();
    __diagHttpServerStart(req.method, req.url, req.path);
    let res = await handler(req);
    unsafe {
      fsh_rt_budget_answer(fsh_rt_budget_current());
    }
    const cost = __costNow();
    __metricsServed(method.clone(), res.status, began, cost);
    if (diagFinish) __diagHttpServerFinish(method, diagUrl, path, res.status);
    __logServed(method, path, res.status, at, cost);
    __logEnd(slot);
    res.headers.set("x-request-id", id);
    return res;
  }

  // The client's next bytes, nothing once the stream ends or the server stops, or null once the
  // deadline passes. A deadline of 0 is none.
  static async readBy(
    conn: Ref<TcpStream>,
    stop: Ref<AbortSignal>,
    deadline: i64,
  ): Promise<u8[] | null> throws IoError {
    if (stop.aborted) return [];
    try {
      if (deadline === 0) return await conn.read(16384, stop.clone());
      const left = deadline - nowMs();
      if (left <= 0) return null;
      return await conn.read(
        16384,
        AbortSignal.any([stop.clone(), AbortSignal.timeout(left)]),
      );
    } catch (e) {
      if (e instanceof IoError) throw e;
      if (stop.aborted) return [];
      return null;
    }
  }

  static watched(
    conn: Ref<TcpStream>,
    client: Ref<AbortController>,
  ): __serveWatch {
    const done = new AbortController();
    const early = spawn(Http1.watch(conn.clone(), client.clone(), done.signal));
    return { done, early };
  }

  // Stops a watcher, giving what it read; none was started for a handler that never waited.
  static async unwatched(watching: __serveWatch | null): Promise<u8[]> {
    if (watching === null) return [];
    watching.done.abort();
    return await watching.early;
  }

  // Reads from the client while its request is handled and its response sent: the end of the
  // stream, or a broken connection, aborts the request's signal. Bytes that arrive are handed
  // back for the next request, and watching goes on past them, up to what one request may take.
  static async watch(
    conn: TcpStream,
    client: AbortController,
    done: AbortSignal,
  ): Promise<u8[]> {
    let early: u8[] = [];
    try {
      while ((early.length as i64) <= 16384 + 1048576) {
        const got = await conn.read(16384, done.clone());
        if (got.length === 0) {
          client.abort();
          return early;
        }
        for (const b of got) early.push(b);
      }
      // A client sending more than one request may take while waiting on this one can't be
      // served as it asks, so it is treated as gone, and watching stops.
      client.abort();
      return early;
    } catch (e) {
      if (e instanceof IoError) client.abort();
      return early;
    }
  }

  // Names the server in a response whose handler didn't, when serve's server option is set, and
  // drops its Server-Timing entries when serverTiming is off.
  static identify(res: Mut<Response>, server: string, timing: boolean) {
    if (server.length > 0 && !res.headers.has("server"))
      res.headers.set("server", server);
    if (!timing) res.headers.delete("server-timing");
  }

  // A GET's one bytes range of a whole 200 body, answered as RFC 9110 says: a 206 with those
  // bytes and Content-Range, or a 416 with the length when no byte is in range. Several ranges,
  // another unit or a malformed header get the whole body, since the RFC lets a server ignore
  // Range, as does an If-Range naming neither the response's strong ETag nor its Last-Modified.
  static ranged(
    res: Mut<Response>,
    range: string | null,
    ifRange: string | null,
  ) {
    if (range === null || res.status !== 200) return;
    if (res.__streamed() && res.__stored() === null) return;
    if (ifRange !== null) {
      const tag = res.headers.get("etag");
      const modified = res.headers.get("last-modified");
      const strong = tag !== null && !tag.startsWith("W/") && tag === ifRange;
      if (!strong && (modified === null || modified !== ifRange)) return;
    }
    const spec = range.trim();
    if (!spec.toLowerCase().startsWith("bytes=") || spec.includes(",")) return;
    const bounds = spec.slice(6);
    const dash = bounds.indexOf("-");
    if (dash < 0) return;
    const first = bounds.slice(0, dash).trim();
    const last = bounds.slice(dash + 1).trim();
    const length = res.__length();
    let start: i64 = 0;
    let end = length - 1;
    if (first.length === 0) {
      // A suffix: the last n bytes, or all of a shorter body.
      const n = Http1.digits(last);
      if (n < 0) return;
      start = n >= length ? 0 : length - n;
      if (n === 0) start = length;
    } else {
      start = Http1.digits(first);
      if (start < 0) return;
      if (last.length > 0) {
        const to = Http1.digits(last);
        if (to < start) return;
        if (to < end) end = to;
      }
    }
    res.statusText = "";
    if (start >= length) {
      res.status = 416;
      res.headers.set("content-range", "bytes */" + String(length));
      res.__setBody([]);
      return;
    }
    res.status = 206;
    res.headers.set(
      "content-range",
      "bytes " + String(start) + "-" + String(end) + "/" + String(length),
    );
    res.__slice(start, end + 1);
  }

  // Answers a connection past serve's maxConnections with a 503, once its request has arrived or a
  // second has passed: closing on a request not yet read would reset the connection, and the
  // client could lose the answer.
  static async shed(conn: TcpStream, wait: i64): Promise<void> {
    try {
      await conn.read(16384, AbortSignal.timeout(1000));
    } catch (e) {}
    try {
      let res = new Response("Service Unavailable\n", { status: 503 });
      res.headers.set("retry-after", "1");
      const never = new AbortController().signal;
      await Http1.send(conn, res, false, true, "HTTP/1.1", wait, never);
    } catch (e) {}
  }

  // Answers a request the server won't serve, and ends the connection.
  static async refuse(
    conn: Ref<TcpStream>,
    status: i64,
    wait: i64,
  ): Promise<void> throws IoError | AbortError {
    const res = new Response(Http1.reasonPhrase(status) + "\n", {
      status: status,
    });
    const never = new AbortController().signal;
    await Http1.send(conn, res, false, true, "HTTP/1.1", wait, never);
  }

  // Writes bytes, giving up once the client has taken wait milliseconds to read them; 0 waits on.
  // Uses the socket's write timeout directly instead of spawning a detached AbortSignal.timeout
  // timer on every chunk.
  static async writeWithin(
    conn: Ref<TcpStream>,
    bytes: u8[],
    wait: i64,
  ): Promise<void> throws IoError | AbortError {
    if (wait > 0) {
      conn.setWriteTimeout(wait);
      using _reset = new __WriteTimeoutReset(conn.clone());
      await conn.write(bytes);
    } else {
      await conn.write(bytes);
    }
  }

  // Lingering close for HTTP/1.1: shuts down the write half so the client receives FIN, then
  // drains unread pipelined bytes until the client closes or the deadline/byte cap passes, so
  // closing the descriptor does not trigger a TCP RST that discards the end of the response.
  static async linger(conn: Ref<TcpStream>, wait: i64): Promise<void> {
    conn.shutdown("write");
    const cap = Http1.stopWait(wait);
    const limit = cap < 2000 ? cap : 2000;
    const deadline = nowMs() + limit;
    let drained: i64 = 0;
    while (drained < 1048576) {
      const left = deadline - nowMs();
      if (left <= 0) return;
      try {
        const got = await conn.read(16384, AbortSignal.timeout(left));
        if (got.length === 0) return;
        drained += got.length as i64;
      } catch (_e) {
        return;
      }
    }
  }

  // writeWithin for a response's body, which gives up 5 seconds after the server stops when no wait
  // bounds it.
  static async writeStopping(
    conn: Ref<TcpStream>,
    bytes: u8[],
    wait: i64,
    stop: Ref<AbortSignal>,
  ): Promise<void> throws IoError | AbortError {
    if (wait > 0) {
      await Http1.writeWithin(conn, bytes, wait);
      return;
    }
    const sent = await Promise.race([
      Http1.written(conn, bytes),
      Http1.graced(stop, Http1.stopWait(wait)),
    ]);
    if (!sent) throw new IoError("the client stopped reading");
  }

  // Writes a response. A small body goes out in one write with its head, since each write
  // is a packet of its own; a large one is written as it is, not copied.
  static async send(
    conn: Ref<TcpStream>,
    res: Response,
    head: boolean,
    close: boolean,
    version: string,
    wait: i64,
    stop: Ref<AbortSignal>,
  ): Promise<void> throws IoError | AbortError {
    let out = new TextEncoder().encode(
      Http1.responseText(res, head, close, version),
    );
    const sends = !head && res.status !== 204 && res.status !== 304;
    const body = res.__bytes();
    if (!sends || body.length <= 16384) {
      if (sends) for (const b of body) out.push(b);
      await Http1.writeStopping(conn, out, wait, stop);
      return;
    }
    await Http1.writeStopping(conn, out, wait, stop);
    // ponytail: the body is private to the response now, so a large one is copied once to write
    // it; handing the bytes over would need the response by value here.
    await Http1.writeStopping(conn, body.clone(), wait, stop);
  }

  // Writes a response whose body is stored, its head going out with the first piece. A file that
  // ends before the length the head gave throws, which ends the connection, so the client sees the
  // body cut off. The client gets wait milliseconds for each piece, and once the server is
  // stopping, that long for all that is left.
  static async sendStored(
    conn: Ref<TcpStream>,
    body: Ref<__storedBody>,
    head: string,
    stop: Ref<AbortSignal>,
    wait: i64,
  ): Promise<void> throws IoError | AbortError {
    let out = new TextEncoder().encode(head);
    let from: i64 = 0;
    let end: i64 = 0;
    while (from < body.length) {
      const piece = await __storedPiece(body, from, wait);
      if (piece.length === 0)
        throw new IoError("a file being sent ended before its length");
      from += piece.length as i64;
      if (out.length > 0) Http1.append(out, piece);
      else out = piece;
      let most = wait;
      if (stop.aborted) {
        const now = Date.now();
        if (end === 0) end = now + Http1.stopWait(wait);
        most = end - now;
        if (most <= 0) throw new IoError("the server stopped");
      }
      await Http1.writeStopping(conn, out, most, stop);
      out = [];
    }
    if (out.length > 0) await Http1.writeStopping(conn, out, wait, stop);
  }

  // Where a request's head ends: the index of its blank line's CR LF CR LF, or -1. The search
  // starts at from, since what was searched before held no end.
  static headEnd(buffer: Ref<u8[]>, from: i64): i64 {
    for (let i = from as usize; i + 3 < buffer.length; i++) {
      if (
        buffer[i] === 13 &&
        buffer[i + 1] === 10 &&
        buffer[i + 2] === 13 &&
        buffer[i + 3] === 10
      )
        return i as i64;
    }
    return -1;
  }

  // Drops empty lines before a request, which a client may send after a body.
  static skipBlank(buffer: u8[]): u8[] {
    let at: i64 = 0;
    while (
      (buffer.length as i64) >= at + 2 &&
      buffer[at as usize] === 13 &&
      buffer[(at + 1) as usize] === 10
    )
      at += 2;
    if (at === 0) return buffer;
    return Http1.take(buffer, at, buffer.length as i64);
  }

  // more's bytes onto the end of buffer, copied at once rather than pushed one at a time.
  static append(buffer: Mut<u8[]>, more: Ref<u8[]>): void {
    if (more.length > 0)
      unsafe {
        fsh_rt_bytes_append(
          mutPtrOf(buffer),
          ptrOf(more[0]),
          more.length as i64,
        );
      }
  }

  // The bytes from start to end, as a new array, for heads and other small pieces; a body is
  // split off its buffer with splice instead of copied.
  static take(buffer: Ref<u8[]>, start: i64, end: i64): u8[] {
    let out: u8[] = [];
    const size = buffer.length as i64;
    const until = end < size ? end : size;
    if (start < until)
      unsafe {
        fsh_rt_bytes_append(
          mutPtrOf(out),
          ptrOf(buffer[start as usize]),
          until - start,
        );
      }
    return out;
  }

  // The request line and headers, or null when they aren't HTTP/1.x.
  static parseHead(text: string): HttpHead | null {
    const lines = text.split("\r\n");
    // A CR, LF or NUL left after splitting at CR LF is a line break some other server sees.
    if (Http1.hasBreak(lines[0])) return null;
    const parts = lines[0].split(" ");
    if (
      parts.length !== 3 ||
      !Http1.isToken(parts[0]) ||
      !parts[1].startsWith("/")
    )
      return null;
    const version = parts[2];
    if (version !== "HTTP/1.1" && version !== "HTTP/1.0") return null;
    const headers = Http1.parseFields(lines);
    if (headers === null) return null;
    return new HttpHead(parts[0], parts[1], version, headers);
  }

  // The header lines after a head's first, or null when one isn't a header.
  static parseFields(lines: Ref<string[]>): Headers | null {
    let headers = new Headers();
    for (let i = 1; i < lines.length; i++) {
      const line = lines[i];
      const colon = line.indexOf(":");
      if (colon <= 0 || Http1.hasBreak(line)) return null;
      const name = line.slice(0, colon);
      if (!Http1.isToken(name)) return null;
      headers.append(name, line.slice(colon + 1).trim());
    }
    return headers;
  }

  // A request's line, headers and body, as fetch sends it: the caller's headers in their order,
  // the framing, Host and Connection its own, keeping the connection alive when keep is set, and
  // chunked framing for a body sent as it streams.
  static requestBytes(
    req: Ref<Request>,
    authority: string,
    path: string,
    keep: boolean,
    chunked: boolean,
  ): u8[] throws IoError {
    if (!Http1.isToken(req.method))
      throw new IoError(
        "can't fetch '" +
          req.url +
          "': '" +
          req.method +
          "' isn't a method name",
      );
    let text =
      req.method + " " + path + " HTTP/1.1\r\nhost: " + authority + "\r\n";
    let bad = "";
    let connValue = keep ? "keep-alive" : "close";
    req.headers.forEach((value: string, name: string) => {
      if (!Http1.isToken(name) || Http1.hasBreak(value)) bad = name;
      else if (name === "connection") connValue = value;
      else if (
        name !== "host" &&
        name !== "content-length" &&
        name !== "transfer-encoding"
      )
        text = text + name + ": " + value + "\r\n";
    });
    if (bad.length > 0)
      throw new IoError(
        "can't fetch '" +
          req.url +
          "': header '" +
          bad +
          "' holds a line break or isn't a header name",
      );
    if (!req.headers.has("accept")) text = text + "accept: */*\r\n";
    if (!req.headers.has("user-agent")) text = text + "user-agent: fish\r\n";
    const size = req.__bytes().length as i64;
    if (chunked) text = text + "transfer-encoding: chunked\r\n";
    else if (
      size > 0 ||
      req.method === "POST" ||
      req.method === "PUT" ||
      req.method === "PATCH"
    )
      text = text + "content-length: " + String(size) + "\r\n";
    let out = new TextEncoder().encode(
      text + "connection: " + connValue + "\r\n\r\n",
    );
    for (const b of req.__bytes()) out.push(b);
    return out;
  }

  // The next bytes of a response, which must come before the connection ends.
  static async more(
    conn: Ref<TcpStream>,
    signal: Ref<AbortSignal>,
    before: string,
  ): Promise<u8[]> throws IoError | AbortError {
    const got = await conn.read(16384, signal.clone());
    if (got.length === 0)
      throw new IoError("the connection closed before " + before);
    return got;
  }

  // Reads the response status line and headers, skipping interim 1xx responses.
  static async receiveHead(
    conn: Ref<TcpStream>,
    signal: AbortSignal,
    start?: u8[],
  ): Promise<{
    status: i64;
    statusText: string;
    headers: Headers;
    rest: u8[];
    old: boolean;
  }> throws IoError | AbortError {
    let buffer = start ?? [];
    while (true) {
      let end = Http1.headEnd(buffer, 0);
      while (end < 0) {
        if ((buffer.length as i64) > 65536)
          throw new IoError(
            "the response's status line and headers are over 64 KiB",
          );
        const from = (buffer.length as i64) - 3;
        const got = await Http1.more(
          conn,
          signal,
          "the response's headers ended",
        );
        for (const b of got) buffer.push(b);
        end = Http1.headEnd(buffer, from < 0 ? 0 : from);
      }
      if (end > 65536)
        throw new IoError(
          "the response's status line and headers are over 64 KiB",
        );
      const lines = new TextDecoder()
        .decode(Http1.take(buffer, 0, end))
        .split("\r\n");
      buffer = Http1.take(buffer, end + 4, buffer.length as i64);
      const parts = lines[0].split(" ");
      const status = parts.length >= 2 ? Http1.digits(parts[1]) : -1;
      if (
        !lines[0].startsWith("HTTP/1.") ||
        status < 100 ||
        status > 999 ||
        parts[1].length !== 3 ||
        Http1.hasBreak(lines[0])
      ) {
        throw new IoError(
          "the response's status line '" + lines[0] + "' isn't HTTP/1.x",
        );
      }
      const headers = Http1.parseFields(lines);
      if (headers === null)
        throw new IoError("the response's headers are malformed");
      if (status < 200 && status !== 101) continue;
      return {
        status: status,
        statusText: lines[0].split(" ").slice(2).join(" "),
        headers: headers,
        rest: buffer,
        old: parts[0] === "HTTP/1.0",
      };
    }
  }

  // A response read whole from a connection that closes after it. Interim 1xx responses are
  // skipped; the body is framed by chunks, by Content-Length, or by the connection's end. start is
  // what was already read of it; old is whether the answer is HTTP/1.0. maxBytes bounds the body
  // when positive.
  static async receive(
    conn: TcpStream,
    head: boolean,
    signal: AbortSignal,
    start?: u8[],
    maxBytes?: i64,
  ): Promise<{ res: Response; old: boolean }> throws IoError | AbortError {
    const limit = maxBytes ?? 0;
    const h = await Http1.receiveHead(conn, signal.clone(), start);
    let buffer = h.rest;
    const headers = h.headers;
    const status = h.status;
    let body: u8[] = [];
    const coding = headers.get("transfer-encoding");
    if (head || status < 200 || status === 204 || status === 304) {
      body = [];
    } else if (coding !== null && Http1.hasToken(coding, "chunked")) {
      body = await Http1.chunked(conn, buffer, signal, limit);
    } else if (coding === null && headers.has("content-length")) {
      const length = Http1.contentLength(headers);
      if (length < 0)
        throw new IoError("the response's Content-Length isn't a number");
      if (limit > 0 && length > limit)
        throw new IoError(
          "the response's body is over " + String(limit) + " bytes",
        );
      while ((buffer.length as i64) < length) {
        const got = await Http1.more(conn, signal, "the response's body ended");
        for (const b of got) buffer.push(b);
      }
      body = buffer;
      body.splice(length);
    } else {
      body = buffer;
      if (limit > 0 && (body.length as i64) > limit)
        throw new IoError(
          "the response's body is over " + String(limit) + " bytes",
        );
      while (true) {
        const got = await conn.read(16384, signal.clone());
        if (got.length === 0) break;
        if (limit > 0 && ((body.length + got.length) as i64) > limit)
          throw new IoError(
            "the response's body is over " + String(limit) + " bytes",
          );
        for (const b of got) body.push(b);
      }
    }
    let res = new Response(body, {
      status: status,
      statusText: h.statusText,
      headers: headers,
    });
    return { res: res, old: h.old };
  }

  // A chunked body, decoded; trailers after the last chunk are read and dropped.
  static async chunked(
    conn: Ref<TcpStream>,
    start: u8[],
    signal: Ref<AbortSignal>,
    maxBytes?: i64,
  ): Promise<u8[]> throws IoError | AbortError {
    const limit = maxBytes ?? 0;
    let buffer = start;
    let body: u8[] = [];
    let at: i64 = 0;
    while (true) {
      // The scan goes on from where the last read ended, and a size line may take 1 KiB.
      let line = Http1.lineEnd(buffer, at);
      while (line < 0) {
        if ((buffer.length as i64) - at > 1024)
          throw new IoError("the response's chunk size line is over 1 KiB");
        const from = (buffer.length as i64) - 1;
        const got = await Http1.more(
          conn,
          signal,
          "the response's chunked body ended",
        );
        for (const b of got) buffer.push(b);
        line = Http1.lineEnd(buffer, from < at ? at : from);
      }
      if (line - at > 1024)
        throw new IoError("the response's chunk size line is over 1 KiB");
      let sizeText = new TextDecoder().decode(Http1.take(buffer, at, line));
      const ext = sizeText.indexOf(";");
      if (ext >= 0) sizeText = sizeText.slice(0, ext);
      const size = Http1.hex(sizeText.trim());
      if (size < 0)
        throw new IoError(
          "the response's chunk size '" +
            sizeText +
            "' isn't a hexadecimal number",
        );
      at = line + 2;
      if (size === 0) {
        await Http1.trailers(conn, buffer, at, signal);
        return body;
      }
      if (limit > 0 && (body.length as i64) + size > limit)
        throw new IoError(
          "the response's body is over " + String(limit) + " bytes",
        );
      while ((buffer.length as i64) < at + size + 2) {
        const got = await Http1.more(
          conn,
          signal,
          "the response's chunked body ended",
        );
        for (const b of got) buffer.push(b);
      }
      if (
        buffer[(at + size) as usize] !== 13 ||
        buffer[(at + size + 1) as usize] !== 10
      )
        throw new IoError(
          "the response's chunk of " +
            String(size) +
            " bytes isn't followed by CR LF",
        );
      for (let i = at as usize; i < ((at + size) as usize); i++)
        body.push(buffer[i]);
      at = at + size + 2;
    }
  }

  // Reads a chunked body's trailer lines and the blank line ending it, from at in buffer on, so a
  // connection kept alive starts its next response clean. A connection ending first, or over 64 KiB
  // of trailers, ends the body there: the fetch pool's probe drops such a connection.
  static async trailers(
    conn: Ref<TcpStream>,
    buffer: Mut<u8[]>,
    from: i64,
    signal: Ref<AbortSignal>,
  ): Promise<void> throws IoError | AbortError {
    let at = from;
    while (true) {
      let line = Http1.lineEnd(buffer, at);
      while (line < 0) {
        if ((buffer.length as i64) - from > 65536) return;
        const got = await conn.read(16384, signal.clone());
        if (got.length === 0) return;
        const searched = (buffer.length as i64) - 1;
        for (const b of got) buffer.push(b);
        line = Http1.lineEnd(buffer, searched < at ? at : searched);
      }
      if (line === at) return;
      at = line + 2;
    }
  }

  // The status a request's Transfer-Encoding is refused with, or 0 for chunked alone, which the
  // server decodes. As RFC 9112 asks, framing two headers could each claim, or an HTTP/1.0 one,
  // or one whose last coding isn't chunked, can't be read safely; a coding before chunked is one
  // the server doesn't implement.
  static codingRefusal(coding: string, head: Ref<HttpHead>): i64 {
    if (head.headers.has("content-length") || head.version === "HTTP/1.0")
      return 400;
    const codings = coding.split(",");
    if (codings[codings.length - 1].trim().toLowerCase() !== "chunked")
      return 400;
    return codings.length === 1 ? 0 : 501;
  }

  // A chunked request body decoded onto body: 0 once it and its trailers, which are dropped, are
  // read, leaving what follows in buffer; -1 when the connection ends or the server stops; or the
  // status to refuse it with. maxBodySize limits the decoded size, checked before a chunk is read.
  static async unchunk(
    conn: Ref<TcpStream>,
    buffer: Mut<u8[]>,
    body: Mut<u8[]>,
    stop: Ref<AbortSignal>,
    limits: Ref<__serveLimits>,
  ): Promise<i64> throws IoError {
    let at: i64 = 0;
    // How many bytes of trailers were read, or -1 before the last chunk.
    let trailers: i64 = -1;
    while (true) {
      // What was decoded is dropped, so a large body isn't held twice.
      if (at > 65536) {
        buffer.splice(0, at);
        at = 0;
      }
      // A size line may take 1 KiB, and the trailers maxHeaderSize in all.
      const most: i64 = trailers < 0 ? 1024 : limits.maxHeaderSize - trailers;
      let line = Http1.lineEnd(buffer, at);
      while (line < 0) {
        if ((buffer.length as i64) - at > most) return trailers < 0 ? 400 : 431;
        const from = (buffer.length as i64) - 1;
        const wanted = (buffer.length as i64) + 1;
        const got = await Http2.fill(
          conn,
          buffer,
          wanted,
          stop,
          Http1.after(limits.idleTimeout),
        );
        if (got !== 1) return got === 0 ? -1 : 408;
        line = Http1.lineEnd(buffer, from < at ? at : from);
      }
      if (line - at > most) return trailers < 0 ? 400 : 431;
      if (trailers >= 0) {
        const last = line === at;
        trailers += line + 2 - at;
        at = line + 2;
        if (last) {
          buffer.splice(0, at);
          return 0;
        }
        continue;
      }
      let sizeText = new TextDecoder().decode(Http1.take(buffer, at, line));
      if (Http1.hasBreak(sizeText)) return 400;
      const ext = sizeText.indexOf(";");
      if (ext >= 0) sizeText = sizeText.slice(0, ext);
      const size = Http1.hex(sizeText.trim());
      if (size < 0) return 400;
      at = line + 2;
      if (size === 0) {
        trailers = 0;
        continue;
      }
      if ((body.length as i64) + size > limits.maxBodySize) return 413;
      while ((buffer.length as i64) < at + size + 2) {
        const wanted = (buffer.length as i64) + 1;
        const got = await Http2.fill(
          conn,
          buffer,
          wanted,
          stop,
          Http1.after(limits.idleTimeout),
        );
        if (got !== 1) return got === 0 ? -1 : 408;
      }
      if (
        buffer[(at + size) as usize] !== 13 ||
        buffer[(at + size + 1) as usize] !== 10
      )
        return 400;
      unsafe {
        fsh_rt_bytes_append(mutPtrOf(body), ptrOf(buffer[at as usize]), size);
      }
      at = at + size + 2;
    }
  }

  // Where the line starting at from ends: the index of its CR LF, or -1.
  static lineEnd(buffer: Ref<u8[]>, from: i64): i64 {
    for (let i = from as usize; i + 1 < buffer.length; i++) {
      if (buffer[i] === 13 && buffer[i + 1] === 10) return i as i64;
    }
    return -1;
  }

  // A whole number written in hexadecimal digits, or -1.
  static hex(text: string): i64 {
    if (text.length === 0 || text.length > 15) return -1;
    let n: i64 = 0;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i) as i64;
      const d =
        c >= 48 && c <= 57
          ? c - 48
          : c >= 97 && c <= 102
            ? c - 87
            : c >= 65 && c <= 70
              ? c - 55
              : -1;
      if (d < 0) return -1;
      n = n * 16 + d;
    }
    return n;
  }

  // The body's length from Content-Length, 0 without one, or -1 when it isn't a number.
  static contentLength(headers: Ref<Headers>): i64 {
    const text = headers.get("content-length");
    if (text === null) return 0;
    return Http1.digits(text);
  }

  // A whole number written in decimal digits, or -1.
  static digits(text: string): i64 {
    if (text.length === 0 || text.length > 15) return -1;
    let n: i64 = 0;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i) as i64;
      if (c < 48 || c > 57) return -1;
      n = n * 10 + (c - 48);
    }
    return n;
  }

  // HTTP/1.1 keeps a connection open unless asked not to; HTTP/1.0 closes it unless asked to keep it.
  static keepAlive(head: Ref<HttpHead>): boolean {
    const asked = head.headers.get("connection");
    const said = asked === null ? "" : asked;
    if (head.version === "HTTP/1.0") return Http1.hasToken(said, "keep-alive");
    return !Http1.hasToken(said, "close");
  }

  // Whether a comma-separated header value lists a token, in any case.
  static hasToken(value: string, token: string): boolean {
    for (const part of value.split(",")) {
      if (part.trim().toLowerCase() === token) return true;
    }
    return false;
  }

  // Whether text is an HTTP token: one or more letters, digits or !#$%&'*+-.^_`|~.
  static isToken(text: string): boolean {
    if (text.length === 0) return false;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i) as i64;
      const alnum =
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
      const mark =
        c === 33 ||
        (c >= 35 && c <= 39) ||
        c === 42 ||
        c === 43 ||
        c === 45 ||
        c === 46 ||
        c === 94 ||
        c === 95 ||
        c === 96 ||
        c === 124 ||
        c === 126;
      if (!alnum && !mark) return false;
    }
    return true;
  }

  // Whether text holds a CR, LF or NUL.
  static hasBreak(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i) as i64;
      if (c === 13 || c === 10 || c === 0) return true;
    }
    return false;
  }

  // Whether a Host header names a host and port only: no path, query, fragment, user, space,
  // or list of hosts, and a host and port the URL parser takes, so the request's URL parses.
  static isHost(text: string): boolean {
    if (text.length === 0) return false;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i) as i64;
      if (
        c <= 32 ||
        c === 47 ||
        c === 63 ||
        c === 35 ||
        c === 64 ||
        c === 44 ||
        c === 92 ||
        c === 127
      )
        return false;
    }
    let url = __urlEmpty();
    return __urlHostPort(__urlPoints(text), url, true).length === 0;
  }

  // Whether a response can go out as it stands: a status the Fetch API allows, and a status
  // text and headers that can't break into lines of their own.
  static sendable(res: Ref<Response>): boolean {
    return (
      res.status >= 200 &&
      res.status <= 599 &&
      !res.__broken() &&
      Http1.fieldsSendable(res)
    );
  }

  // Whether a response's status text, headers and cookies can't break into lines of their own.
  static fieldsSendable(res: Ref<Response>): boolean {
    if (Http1.hasBreak(res.statusText)) return false;
    let fine = true;
    res.headers.forEach((value: string, name: string) => {
      if (!Http1.isToken(name) || Http1.hasBreak(value)) fine = false;
    });
    for (const line of res.cookies.toSetCookieHeaders())
      if (Http1.hasBreak(line)) fine = false;
    return fine;
  }

  // A response's status line and headers, as sent.
  // The server frames the body itself, so a handler's own framing headers are left out; 204
  // and 304 have no body at all.
  static responseText(
    res: Ref<Response>,
    head: boolean,
    close: boolean,
    version: string,
  ): string {
    const bodiless = res.status === 204 || res.status === 304;
    let framing = "";
    if (!bodiless)
      framing = "content-length: " + String(res.__length()) + "\r\n";
    return Http1.headText(res, framing, close, version);
  }

  // A response's status line and headers, framing its body as the framing header says.
  static headText(
    res: Ref<Response>,
    framing: string,
    close: boolean,
    version: string,
  ): string {
    let reason = res.statusText;
    if (reason.length === 0) reason = Http1.reasonPhrase(res.status);
    let text = "HTTP/1.1 " + String(res.status) + " " + reason + "\r\n";
    res.headers.forEach((value: string, name: string) => {
      if (
        name !== "content-length" &&
        name !== "transfer-encoding" &&
        name !== "connection" &&
        name !== "date"
      )
        text = text + name + ": " + value + "\r\n";
    });
    // Never folded into one line, since an Expires date holds a comma.
    for (const line of res.cookies.toSetCookieHeaders())
      text = text + "set-cookie: " + line + "\r\n";
    text = text + framing + "date: " + httpDate() + "\r\n";
    if (close) text = text + "connection: close\r\n";
    else if (version === "HTTP/1.0") text = text + "connection: keep-alive\r\n";
    return text + "\r\n";
  }

  // Sends a response with a streamed body: its head, then each piece as its generator makes it,
  // a chunk apiece to an HTTP/1.1 client and closed-delimited to a 1.0 one, which has no chunks.
  // The server stopping cuts the body at the generator's next await or yield, as the client's end
  // of the stream does, a half-closed client and one that has gone looking the same, and a write
  // that fails or times out. A body cut gets no last chunk, so it never passes for a whole one.
  // Whether the connection may serve another request.
  static async stream(
    conn: Ref<TcpStream>,
    res: Ref<Response>,
    pieces: Mut<Dyn<AsyncGenerator<string>>>,
    head: boolean,
    close: boolean,
    version: string,
    client: Ref<AbortSignal>,
    stop: Ref<AbortSignal>,
    wait: i64,
  ): Promise<boolean> {
    const chunked = version === "HTTP/1.1";
    const framing = chunked ? "transfer-encoding: chunked\r\n" : "";
    const started = await Http1.put(
      conn,
      Http1.headText(res, framing, close || !chunked, version),
      stop,
      wait,
    );
    if (!started) return false;
    if (head) return chunked && !close;
    while (true) {
      if (client.aborted || stop.aborted) return false;
      const piece = await Promise.race([
        Http1.next(pieces),
        Http1.abortOfText(client),
        Http1.abortOfText(stop),
      ]);
      if (piece === null) break;
      if (piece.length === 0) continue;
      const size = new TextEncoder().encode(piece).length as i64;
      const framed = chunked
        ? Http1.hexOf(size) + "\r\n" + piece + "\r\n"
        : piece;
      const sent = await Http1.put(conn, framed, stop, wait);
      if (!sent) return false;
    }
    if (!chunked) return false;
    const sent = await Http1.put(conn, "0\r\n\r\n", stop, wait);
    return sent && !close && !stop.aborted;
  }

  // stream's twin for a body given as a stream of bytes, its chunks framed as they come. One whose
  // bytes are at hand, as a file's are once compressed, goes on after the server stops for as long as
  // sendStored would.
  static async streamBytes(
    conn: Ref<TcpStream>,
    res: Ref<Response>,
    chunks: Mut<Dyn<AsyncGenerator<u8[]>>>,
    head: boolean,
    close: boolean,
    version: string,
    client: Ref<AbortSignal>,
    stop: Ref<AbortSignal>,
    wait: i64,
  ): Promise<boolean> {
    const chunked = version === "HTTP/1.1";
    const framing = chunked ? "transfer-encoding: chunked\r\n" : "";
    const started = await Http1.put(
      conn,
      Http1.headText(res, framing, close || !chunked, version),
      stop,
      wait,
    );
    if (!started) return false;
    if (head) return chunked && !close;
    const ready = res.__ready();
    let end: i64 = 0;
    // How long what is under way may go on once the server stops.
    let grace = ready ? Http1.stopWait(wait) : 1000;
    const over = new AbortController();
    while (true) {
      if (client.aborted || over.signal.aborted) return false;
      if (stop.aborted) {
        if (!ready) return false;
        const now = nowMs();
        if (end === 0) end = now + grace;
        grace = end - now;
        if (grace <= 0) return false;
      }
      const chunk = await Promise.race([
        Http1.nextBytes(chunks),
        Http1.abortOfBytes(client),
        Http1.gracedBytes(stop, ready ? grace : 0, over),
      ]);
      if (chunk === null) break;
      if (chunk.length === 0) continue;
      const out = chunked ? Http1.framed(chunk) : chunk;
      const sent = await Http1.putBytes(conn, out, stop, wait, grace);
      if (!sent) return false;
    }
    if (!chunked || res.__broken()) return false;
    const last = new TextEncoder().encode("0\r\n\r\n");
    const sent = await Http1.putBytes(conn, last, stop, wait, grace);
    return sent && !close && !stop.aborted;
  }

  // A chunk as HTTP/1.1 frames it. The chunk is taken, so it isn't held while its frame is written.
  static framed(chunk: u8[]): u8[] {
    let out: u8[] = [];
    // Room for the whole frame at once, as growing for its end would double it.
    out.reserve((chunk.length as i64) + 20);
    const size = Http1.hexOf(chunk.length as i64) + "\r\n";
    Http1.append(out, new TextEncoder().encode(size));
    Http1.append(out, chunk);
    out.push(13);
    out.push(10);
    return out;
  }

  // How long a stopping server goes on sending bytes it has at hand: writeTimeout, or 5 seconds
  // where there is none, so a client that doesn't read can't hold it.
  static stopWait(wait: i64): i64 {
    return wait > 0 ? wait : 5000;
  }

  // Aborts over, ms after the server stops.
  static async gracedBytes(
    stop: Ref<AbortSignal>,
    ms: i64,
    over: Ref<AbortController>,
  ): Promise<u8[] | null> {
    await Http1.graced(stop, ms);
    over.abort();
    return [];
  }

  // Whether text was written within wait milliseconds, or at all when wait is 0, and within a
  // second of the server stopping, or grace milliseconds.
  static async put(
    conn: Ref<TcpStream>,
    text: string,
    stop: Ref<AbortSignal>,
    wait: i64,
  ): Promise<boolean> {
    return await Http1.putBytes(
      conn,
      new TextEncoder().encode(text),
      stop,
      wait,
      1000,
    );
  }

  static async putBytes(
    conn: Ref<TcpStream>,
    bytes: u8[],
    stop: Ref<AbortSignal>,
    wait: i64,
    grace: i64,
  ): Promise<boolean> {
    if (wait === 0)
      return await Promise.race([
        Http1.written(conn, bytes),
        Http1.graced(stop, grace),
      ]);
    return await Promise.race([
      Http1.written(conn, bytes),
      Http1.late(wait),
      Http1.graced(stop, grace),
    ]);
  }

  static async written(conn: Ref<TcpStream>, bytes: u8[]): Promise<boolean> {
    try {
      await conn.write(bytes);
      return true;
    } catch (e) {
      return false;
    }
  }

  // False, ms after the server stops.
  static async graced(stop: Ref<AbortSignal>, ms: i64): Promise<boolean> {
    await Http1.abortOf(stop);
    await sleep(ms);
    return false;
  }

  // False, once ms have passed.
  static async late(ms: i64): Promise<boolean> {
    await sleep(ms);
    return false;
  }

  // A stream's next piece, or null once it ends.
  static async next(
    pieces: Mut<Dyn<AsyncGenerator<string>>>,
  ): Promise<string | null> {
    const r = await pieces.next();
    if (r.done === false) return r.value;
    return null;
  }

  static async nextBytes(
    chunks: Mut<Dyn<AsyncGenerator<u8[]>>>,
  ): Promise<u8[] | null> {
    const r = await chunks.next();
    if (r.done === false) return r.value;
    return null;
  }

  // No bytes, once the signal aborts: null would say the body had ended.
  static async abortOfBytes(signal: Ref<AbortSignal>): Promise<u8[] | null> {
    await Http1.abortOf(signal);
    return [];
  }

  static async abortOfText(signal: Ref<AbortSignal>): Promise<string | null> {
    await Http1.abortOf(signal);
    return "";
  }

  // Null once the signal aborts.
  static async abortOf(signal: Ref<AbortSignal>): Promise<string | null> {
    while (!signal.aborted) {
      try {
        await sleep(86400000, signal.clone());
      } catch (e) {}
    }
    return null;
  }

  // A count in hexadecimal digits, as a chunk's size is written.
  static hexOf(n: i64): string {
    const digits = "0123456789abcdef";
    let text = "";
    let left = n;
    while (true) {
      text = digits.charAt(left & 15) + text;
      left = left >> 4;
      if (left === 0) return text;
    }
  }

  static reasonPhrase(status: i64): string {
    return match (status) {
      case 101 => "Switching Protocols",
      case 200 => "OK",
      case 201 => "Created",
      case 202 => "Accepted",
      case 204 => "No Content",
      case 206 => "Partial Content",
      case 301 => "Moved Permanently",
      case 302 => "Found",
      case 304 => "Not Modified",
      case 307 => "Temporary Redirect",
      case 308 => "Permanent Redirect",
      case 400 => "Bad Request",
      case 401 => "Unauthorized",
      case 403 => "Forbidden",
      case 404 => "Not Found",
      case 405 => "Method Not Allowed",
      case 408 => "Request Timeout",
      case 409 => "Conflict",
      case 410 => "Gone",
      case 412 => "Precondition Failed",
      case 413 => "Content Too Large",
      case 415 => "Unsupported Media Type",
      case 416 => "Range Not Satisfiable",
      case 422 => "Unprocessable Content",
      case 426 => "Upgrade Required",
      case 429 => "Too Many Requests",
      case 431 => "Request Header Fields Too Large",
      case 500 => "Internal Server Error",
      case 501 => "Not Implemented",
      case 502 => "Bad Gateway",
      case 503 => "Service Unavailable",
      case 504 => "Gateway Timeout",
      case _ => "",
    };
  }
}

// Clears a socket's write timeout on scope exit, even on error or panic.
class __WriteTimeoutReset {
  private conn: TcpStream;
  constructor(conn: TcpStream) {
    this.conn = conn;
  }
  [Symbol.dispose](): void {
    try {
      this.conn.setWriteTimeout(0);
    } catch (_e) {}
  }
}

declare function fsh_rt_context_get(): i64;
declare function fsh_rt_context_enter(): i64;
declare function fsh_rt_context_leave(saved: i64): void;
declare function fsh_rt_context_parent(id: i64): i64;
declare function fsh_rt_context_live(id: i64): i32;

const __httpRequestSignals = lazy(
  () =>
    new Lock<{ stores: Map<i64, AbortSignal>; swept: i64 }>({
      stores: new Map<i64, AbortSignal>(),
      swept: 0,
    }),
);

// Binds the active HTTP handler's client AbortSignal to the current async context so outbound
// fetch calls started inside the handler abort automatically if the client disconnects.
class __HttpRequestContext {
  private saved: i64;
  private id: i64;
  constructor(signal: AbortSignal) {
    this.saved = unsafe { fsh_rt_context_get() };
    this.id = unsafe { fsh_rt_context_enter() };
    const id = this.id;
    __httpRequestSignals.update((s) => {
      s.stores.set(id, signal);
    });
  }
  [Symbol.dispose](): void {
    unsafe {
      fsh_rt_context_leave(this.saved);
    }
    const id = this.id;
    const live = unsafe { fsh_rt_context_live(id) } !== 0;
    __httpRequestSignals.update((s) => {
      if (!live) s.stores.delete(id);
      if ((s.stores.size as i64) <= s.swept * 2 + 8) return;
      let dead: i64[] = [];
      for (const k of s.stores.keys())
        if (unsafe { fsh_rt_context_live(k) } === 0) dead.push(k);
      for (const k of dead) s.stores.delete(k);
      s.swept = s.stores.size as i64;
    });
  }
}

function __httpRequestSignal(): AbortSignal | null {
  let id = unsafe { fsh_rt_context_get() };
  if (id === 0) return null;
  return __httpRequestSignals.update((s): AbortSignal | null => {
    while (id !== 0) {
      const found = s.stores.get(id);
      if (found !== null) return found.clone();
      id = unsafe { fsh_rt_context_parent(id) };
    }
    return null;
  });
}
