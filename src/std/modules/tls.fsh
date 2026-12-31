declare function fsh_rt_tls_buf_take(handle: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_tls_x509_parse(
  data: Ptr<u8>,
  len: i64,
  outLen: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_tls_x509_check(
  op: i64,
  der: Ptr<u8>,
  derLen: i64,
  arg: Ptr<u8>,
  argLen: i64,
): i64;
declare function fsh_rt_tls_ciphers(outLen: MutPtr<i64>): Ptr<u8>;
declare function fsh_rt_tls_root_certs(outLen: MutPtr<i64>): Ptr<u8>;
declare function fsh_rt_tls_validate_context(
  cert: Ptr<u8>,
  certLen: i64,
  key: Ptr<u8>,
  keyLen: i64,
  ca: Ptr<u8>,
  caLen: i64,
  passphrase: Ptr<u8>,
  passLen: i64,
  ciphers: Ptr<u8>,
  ciphersLen: i64,
  minVer: i64,
  maxVer: i64,
  outLen: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_crypto_missing(): Ptr<u8>;

// serverName is the name the certificate must be for, when it isn't host; ca is PEM certificates
// trusted in place of the system's; cert and key are the client's PEM certificate chain and
// private key for mutual TLS.
export type ConnectOptions = {
  serverName?: string;
  ca?: string;
  cert?: string;
  key?: string;
  signal?: AbortSignal;
};

export async function connect(
  host: string,
  port: i64,
  options: ConnectOptions = {},
): Promise<TcpStream> throws IoError | AbortError {
  const given = options.signal;
  const signal = given ?? new AbortController().signal;
  const conn = await TcpStream.connect(host, port, signal.clone());
  let packed = options.ca ?? "";
  if (options.cert !== undefined && options.cert.length > 0) {
    packed = packed + "\x01" + options.cert + "\x01" + (options.key ?? "");
  }
  await __tlsClient(conn, options.serverName ?? host, packed, signal);
  return conn;
}

// The peer's certificate: its subject and issuer as Node's X509Certificate gives them, an
// attribute a line, as "CN=localhost"; its validity as OpenSSL prints times, as
// "Nov  1 22:21:09 2026 GMT"; and the SHA-256 of its DER as colon-separated uppercase hex.
export type PeerCertificate = {
  subject: string;
  issuer: string;
  validFrom: string;
  validTo: string;
  fingerprint256: string;
  subjectAltName?: string;
  subjectAltNames?: string[];
  serialNumber?: string;
  notBefore?: string;
  notAfter?: string;
  valid?: boolean;
};

// version is as "TLSv1.3" and cipher OpenSSL's name for the suite. alpnProtocol is null when ALPN
// chose none, and peerCertificate when the peer sent none, as a client a server doesn't ask
// for one doesn't.
export type SessionInfo = {
  version: string;
  cipher: string;
  alpnProtocol: string | null;
  peerCertificate: PeerCertificate | null;
};

// What a TLS stream's session agreed, once its handshake has run: tls.connect's has, and an
// accepted connection's runs in its first read or write.
export function sessionInfo(conn: Ref<TcpStream>): SessionInfo throws IoError {
  const fields = __tlsSession(conn);
  const alpn = fields[2].clone();
  let peer: PeerCertificate | null = null;
  if (fields.length >= 8) {
    const validFrom = fields[5].clone();
    const validTo = fields[6].clone();
    const sanStr = fields.length >= 9 ? fields[8].clone() : "";
    const serial = fields.length >= 10 ? fields[9].clone() : "";
    const valid = fields.length >= 11 ? fields[10] === "1" : true;
    let names: string[] = [];
    if (fields.length >= 12 && fields[11].length > 0) {
      for (const entry of fields[11].split("\x02")) {
        if (entry.length > 0) names.push(entry);
      }
    }
    peer = {
      subject: fields[3].clone(),
      issuer: fields[4].clone(),
      validFrom: validFrom.clone(),
      validTo: validTo.clone(),
      fingerprint256: fields[7].clone(),
      subjectAltName: sanStr.length > 0 ? sanStr : undefined,
      subjectAltNames: names,
      serialNumber: serial,
      notBefore: validFrom,
      notAfter: validTo,
      valid: valid,
    };
  }
  return {
    version: fields[0].clone(),
    cipher: fields[1].clone(),
    alpnProtocol: alpn.length > 0 ? alpn : null,
    peerCertificate: peer,
  };
}

// The verified peer certificate on a TLS stream after handshake, or null when none was presented.
export function peerCertificate(
  conn: Ref<TcpStream>,
): ClientCertificate | null {
  return __tlsClientCert(conn);
}

// Alias for peerCertificate on a server-side TLS connection.
export function clientCertificate(
  conn: Ref<TcpStream>,
): ClientCertificate | null {
  return __tlsClientCert(conn);
}

// cert is a PEM certificate chain and key its private key; ca is a PEM CA bundle for verifying
// client certificates when clientAuth is "optional" or "require" (or requestCert is true).
export type ListenOptions = {
  cert: string;
  key: string;
  ca?: string | u8[];
  clientAuth?: TlsClientAuth;
  requestCert?: boolean;
  rejectUnauthorized?: boolean;
};

// A TLS server's listener on host and port; port 0 takes any free port.
export async function listen(
  host: string,
  port: i64,
  options: ListenOptions,
): Promise<TlsListener> throws IoError {
  const caPem = __tlsCaPem(options.ca);
  const mode = __tlsClientAuthMode(
    options.clientAuth,
    options.requestCert,
    options.rejectUnauthorized,
    caPem,
  );
  return await __tlsListen(host, port, options.cert, options.key, caPem, mode);
}

function __tlsBytesOf(input: Ref<string | u8[]>): u8[] {
  if (typeof input === "string") return new TextEncoder().encode(input);
  let copy: u8[] = [];
  for (const b of input) copy.push(b);
  return copy;
}

function __tlsOneOrMore(b: Ref<u8[]>): u8[] {
  if (b.length === 0) return [0 as u8];
  let out: u8[] = [];
  for (const x of b) out.push(x);
  return out;
}

function __tlsTakeString(handle: Ptr<u8>, length: i64): string {
  if (length <= 0) {
    let dummy: u8[] = [0 as u8];
    unsafe {
      fsh_rt_tls_buf_take(handle, mutPtrOf(dummy[0]));
    }
    return "";
  }
  let buf: u8[] = new Array(length).fill(0 as u8);
  unsafe {
    fsh_rt_tls_buf_take(handle, mutPtrOf(buf[0]));
  }
  return new TextDecoder().decode(buf);
}

function __tlsDecodeHex(hex: string): u8[] {
  const n: usize = hex.length / 2;
  let out: u8[] = [];
  out.reserve(n as i64);
  for (let i: usize = 0; i < n; i++) {
    const hi = __tlsHexNibble(hex.charCodeAt(i * 2) as i64);
    const lo = __tlsHexNibble(hex.charCodeAt(i * 2 + 1) as i64);
    out.push(((hi << 4) | lo) as u8);
  }
  return out;
}

function __tlsHexNibble(code: i64): i64 {
  if (code >= 48 && code <= 57) return code - 48;
  if (code >= 97 && code <= 102) return code - 87;
  if (code >= 65 && code <= 70) return code - 55;
  return 0;
}

function __tlsOpenSslMissing(): string {
  return unsafe { fromCString(fsh_rt_crypto_missing()) };
}

// An X.509 certificate parsed from PEM or DER through OpenSSL.
export class X509Certificate {
  subject: string;
  issuer: string;
  subjectAltName: string | undefined;
  validFrom: string;
  validTo: string;
  serialNumber: string;
  fingerprint: string;
  fingerprint256: string;
  fingerprint512: string;
  ca: boolean;
  raw: u8[];
  publicKey: string;
  #pem: string;

  constructor(buffer: string | u8[]) throws Error {
    const bytes = __tlsBytesOf(buffer);
    if (bytes.length === 0)
      throw new Error("ERR_CRYPTO_INVALID_X509: empty X.509 certificate");
    let outLen: i64[] = [0];
    const handle = unsafe {
      fsh_rt_tls_x509_parse(
        ptrOf(bytes[0]),
        bytes.length as i64,
        mutPtrOf(outLen[0]),
      )
    };
    const len = outLen[0];
    if (len < 0) {
      const why =
        len === -1 ? __tlsOpenSslMissing() : __tlsTakeString(handle, -len);
      throw new Error(
        "ERR_CRYPTO_INVALID_X509: " +
          (why.length > 0 ? why : "invalid X.509 certificate"),
      );
    }
    const payload = __tlsTakeString(handle, len);
    const fields = payload.split("\x01");
    if (fields.length < 13)
      throw new Error("ERR_CRYPTO_INVALID_X509: malformed X.509 certificate");
    this.subject = fields[0].clone();
    this.issuer = fields[1].clone();
    const san = fields[2].clone();
    this.subjectAltName = san.length > 0 ? san : undefined;
    this.validFrom = fields[3].clone();
    this.validTo = fields[4].clone();
    this.serialNumber = fields[5].clone();
    this.fingerprint = fields[6].clone();
    this.fingerprint256 = fields[7].clone();
    this.fingerprint512 = fields[8].clone();
    this.ca = fields[9] === "1";
    this.#pem = fields[10].clone();
    this.publicKey = fields[11].clone();
    this.raw = __tlsDecodeHex(fields[12]);
  }

  toString(): string {
    return this.#pem.clone();
  }

  checkHost(name: string): string | undefined {
    if (name.length === 0 || this.raw.length === 0) return undefined;
    const arg = new TextEncoder().encode(name);
    const ok = unsafe {
      fsh_rt_tls_x509_check(
        0,
        ptrOf(this.raw[0]),
        this.raw.length as i64,
        ptrOf(arg[0]),
        arg.length as i64,
      )
    };
    if (ok !== 1) return undefined;
    const san = this.subjectAltName;
    if (san !== undefined) {
      const parsed = __parseSans(san);
      const hostLower = __stripTrailingDot(name).toLowerCase();
      for (const dns of parsed.dns) {
        if (__matchDnsPattern(hostLower, dns.toLowerCase())) return dns;
      }
    }
    return name;
  }

  checkIP(ip: string): string | undefined {
    if (ip.length === 0 || this.raw.length === 0) return undefined;
    const arg = new TextEncoder().encode(ip);
    const ok = unsafe {
      fsh_rt_tls_x509_check(
        1,
        ptrOf(this.raw[0]),
        this.raw.length as i64,
        ptrOf(arg[0]),
        arg.length as i64,
      )
    };
    return ok === 1 ? ip : undefined;
  }

  checkEmail(email: string): string | undefined {
    if (email.length === 0 || this.raw.length === 0) return undefined;
    const arg = new TextEncoder().encode(email);
    const ok = unsafe {
      fsh_rt_tls_x509_check(
        2,
        ptrOf(this.raw[0]),
        this.raw.length as i64,
        ptrOf(arg[0]),
        arg.length as i64,
      )
    };
    return ok === 1 ? email : undefined;
  }

  checkIssued(otherCert: Ref<X509Certificate>): boolean {
    if (this.raw.length === 0 || otherCert.raw.length === 0) return false;
    const ok = unsafe {
      fsh_rt_tls_x509_check(
        3,
        ptrOf(this.raw[0]),
        this.raw.length as i64,
        ptrOf(otherCert.raw[0]),
        otherCert.raw.length as i64,
      )
    };
    return ok === 1;
  }

  verify(publicKey: string | u8[]): boolean {
    const keyBytes = __tlsBytesOf(publicKey);
    if (this.raw.length === 0 || keyBytes.length === 0) return false;
    const ok = unsafe {
      fsh_rt_tls_x509_check(
        4,
        ptrOf(this.raw[0]),
        this.raw.length as i64,
        ptrOf(keyBytes[0]),
        keyBytes.length as i64,
      )
    };
    return ok === 1;
  }
}

function __stripTrailingDot(name: string): string {
  if (name.length > 1 && name.endsWith("."))
    return name.slice(0, (name.length as i64) - 1);
  return name;
}

function __isIpv4(host: string): boolean {
  const parts = host.split(".");
  if (parts.length !== 4) return false;
  for (const part of parts) {
    if (part.length === 0 || part.length > 3) return false;
    let val: i64 = 0;
    for (let i: usize = 0; i < part.length; i++) {
      const c = part.charCodeAt(i) as i64;
      if (c < 48 || c > 57) return false;
      val = val * 10 + (c - 48);
    }
    if (val > 255) return false;
    if (part.length > 1 && part.startsWith("0")) return false;
  }
  return true;
}

function __parseIpv6(raw: string): i64[] | undefined {
  let s = raw;
  if (s.startsWith("[") && s.endsWith("]"))
    s = s.slice(1, (s.length as i64) - 1);
  if (!s.includes(":")) return undefined;
  const halves = s.split("::");
  if (halves.length > 2) return undefined;
  let left: i64[] = [];
  let right: i64[] = [];
  if (halves[0].length > 0) {
    const parsed = __parseIpv6Groups(halves[0]);
    if (parsed === undefined) return undefined;
    left = parsed;
  }
  if (halves.length === 2 && halves[1].length > 0) {
    const parsed = __parseIpv6Groups(halves[1]);
    if (parsed === undefined) return undefined;
    right = parsed;
  }
  if (halves.length === 1) {
    if (left.length !== 8) return undefined;
    return left;
  }
  const missing = 8 - (left.length as i64) - (right.length as i64);
  if (missing < 1) return undefined;
  let out: i64[] = [];
  for (const g of left) out.push(g);
  for (let i: i64 = 0; i < missing; i++) out.push(0);
  for (const g of right) out.push(g);
  return out;
}

function __parseIpv6Groups(part: string): i64[] | undefined {
  const items = part.split(":");
  let out: i64[] = [];
  for (let idx: usize = 0; idx < items.length; idx++) {
    const item = items[idx];
    if (item.includes(".")) {
      if (idx + 1 !== items.length || !__isIpv4(item)) return undefined;
      const octets = item.split(".");
      const a = __parseDec(octets[0]);
      const b = __parseDec(octets[1]);
      const c = __parseDec(octets[2]);
      const d = __parseDec(octets[3]);
      out.push((a << 8) | b);
      out.push((c << 8) | d);
    } else {
      if (item.length === 0 || item.length > 4) return undefined;
      let val: i64 = 0;
      for (let i: usize = 0; i < item.length; i++) {
        const ch = item.charCodeAt(i) as i64;
        if (!(
          (ch >= 48 && ch <= 57) ||
          (ch >= 65 && ch <= 70) ||
          (ch >= 97 && ch <= 102)
        ))
          return undefined;
        val = (val << 4) | __tlsHexNibble(ch);
      }
      out.push(val);
    }
  }
  return out;
}

function __parseDec(s: string): i64 {
  let val: i64 = 0;
  for (let i: usize = 0; i < s.length; i++) {
    val = val * 10 + ((s.charCodeAt(i) as i64) - 48);
  }
  return val;
}

function __ipsEqual(a: string, b: string): boolean {
  if (__isIpv4(a) && __isIpv4(b)) return a === b;
  const va = __parseIpv6(a);
  const vb = __parseIpv6(b);
  if (va === undefined || vb === undefined) return false;
  if (va.length !== vb.length) return false;
  for (let i: usize = 0; i < va.length; i++) {
    if (va[i] !== vb[i]) return false;
  }
  return true;
}

function __isIpLiteral(host: string): boolean {
  if (__isIpv4(host)) return true;
  return __parseIpv6(host) !== undefined;
}

type ParsedSans = { dns: string[]; ips: string[]; any: boolean };

function __unescapeSanValue(raw: string): string {
  if (raw.length < 2 || !raw.startsWith('"') || !raw.endsWith('"')) return raw;
  const inner = raw.slice(1, (raw.length as i64) - 1);
  let out = "";
  let i: usize = 0;
  while (i < inner.length) {
    const ch = inner.charCodeAt(i) as i64;
    if (ch === 92 && i + 1 < inner.length) {
      const next = inner.charCodeAt(i + 1) as i64;
      if (next === 34) {
        out += '"';
        i += 2;
      } else if (next === 92) {
        out += "\\";
        i += 2;
      } else if (next === 110) {
        out += "\n";
        i += 2;
      } else if (next === 114) {
        out += "\r";
        i += 2;
      } else if (next === 116) {
        out += "\t";
        i += 2;
      } else {
        out += inner.slice((i + 1) as i64, (i + 2) as i64);
        i += 2;
      }
    } else {
      out += inner.slice(i as i64, (i + 1) as i64);
      i += 1;
    }
  }
  return out;
}

function __parseSans(san: string): ParsedSans {
  let dns: string[] = [];
  let ips: string[] = [];
  let any = false;
  let entries: string[] = [];
  let start: i64 = 0;
  let inQuotes = false;
  let escaped = false;
  for (let i: usize = 0; i < san.length; i++) {
    const ch = san.charCodeAt(i) as i64;
    if (inQuotes) {
      if (escaped) {
        escaped = false;
      } else if (ch === 92) {
        escaped = true;
      } else if (ch === 34) {
        inQuotes = false;
      }
    } else if (ch === 34) {
      inQuotes = true;
    } else if (ch === 44) {
      entries.push(san.slice(start, i as i64));
      start = (i as i64) + 1;
    }
  }
  entries.push(san.slice(start));

  for (const rawEntry of entries) {
    const entry = rawEntry.trim();
    if (entry.length === 0) continue;
    any = true;
    const colon = entry.indexOf(":");
    if (colon <= 0) continue;
    const prefix = entry.slice(0, colon);
    const val = __unescapeSanValue(entry.slice(colon + 1));
    if (prefix === "DNS") {
      dns.push(val);
    } else if (prefix === "IP Address" || prefix === "IP") {
      ips.push(val);
    }
  }
  return { dns, ips, any };
}

// RFC 6125 / Node.js DNS matching: wildcard is permitted only as the entire leftmost label
// (e.g. "*.example.com") with at least two dots, and matches exactly one non-empty label.
function __matchDnsPattern(hostLower: string, patternLower: string): boolean {
  const pat = __stripTrailingDot(patternLower);
  if (
    pat.length === 0 ||
    hostLower.length === 0 ||
    pat.startsWith(".") ||
    pat.includes("..") ||
    hostLower.startsWith(".") ||
    hostLower.includes("..")
  )
    return false;
  if (!pat.includes("*")) return hostLower === pat;
  if (!pat.startsWith("*.")) return false;
  const rest = pat.slice(2);
  if (
    rest.includes("*") ||
    !rest.includes(".") ||
    rest.startsWith(".") ||
    rest.includes("..")
  )
    return false;
  const dot = hostLower.indexOf(".");
  if (dot <= 0) return false;
  return hostLower.slice(dot + 1) === rest;
}

function __splitEscaped(s: string, delim: i64): string[] {
  let parts: string[] = [];
  let start: i64 = 0;
  let escaped = false;
  for (let i: usize = 0; i < s.length; i++) {
    const ch = s.charCodeAt(i) as i64;
    if (escaped) {
      escaped = false;
    } else if (ch === 92) {
      escaped = true;
    } else if (ch === delim) {
      parts.push(s.slice(start, i as i64));
      start = (i as i64) + 1;
    }
  }
  parts.push(s.slice(start));
  return parts;
}

function __extractCommonNames(subject: string): string[] {
  let out: string[] = [];
  const parts = subject.includes("\n")
    ? subject.split("\n")
    : subject.startsWith("/")
      ? __splitEscaped(subject.slice(1), 47)
      : __splitEscaped(subject, 44);
  for (const rawPart of parts) {
    const part = rawPart.trim();
    if (part.startsWith("CN=")) out.push(part.slice(3));
  }
  return out;
}

// RFC 6125 / Node.js hostname and IP verification against an X509Certificate or PeerCertificate.
// Returns undefined on match, or an Error describing the mismatch.
export function checkServerIdentity<
  T extends { subject: string; subjectAltName?: string },
>(hostname: string, cert: Ref<T>): Error | undefined {
  const subject = cert.subject;
  const san = cert.subjectAltName;
  let emptyDns: string[] = [];
  let emptyIps: string[] = [];
  const parsed: ParsedSans =
    san !== undefined && san.length > 0
      ? __parseSans(san)
      : { dns: emptyDns, ips: emptyIps, any: false };

  if (__isIpLiteral(hostname)) {
    for (const ip of parsed.ips) {
      if (__ipsEqual(hostname, ip)) return undefined;
    }
    return new Error(
      "Hostname/IP does not match certificate's altnames: IP: " +
        hostname +
        " is not in the cert's list: " +
        (san ?? ""),
    );
  }

  const hostLower = __stripTrailingDot(hostname).toLowerCase();
  if (parsed.any) {
    for (const dns of parsed.dns) {
      if (__matchDnsPattern(hostLower, dns.toLowerCase())) return undefined;
    }
    return new Error(
      "Hostname/IP does not match certificate's altnames: Host: " +
        hostname +
        ". is not in the cert's altnames: " +
        (san ?? ""),
    );
  }

  const cns = __extractCommonNames(subject);
  for (const cn of cns) {
    if (__matchDnsPattern(hostLower, cn.toLowerCase())) return undefined;
  }
  return new Error(
    "Hostname/IP does not match certificate's altnames: Host: " +
      hostname +
      ". is not cert's CN: " +
      (cns.length > 0 ? cns[0] : ""),
  );
}

// Lowercase OpenSSL TLS cipher suite names supported by the linked OpenSSL library.
export function getCiphers(): string[] {
  let outLen: i64[] = [0];
  const handle = unsafe { fsh_rt_tls_ciphers(mutPtrOf(outLen[0])) };
  const text = __tlsTakeString(handle, outLen[0]);
  let seen = new Set<string>();
  let out: string[] = [];
  for (const line of text.split("\n")) {
    if (line.length > 0 && !seen.has(line)) {
      seen.add(line);
      out.push(line);
    }
  }
  return out;
}

function __loadRootCertificates(): string[] {
  let outLen: i64[] = [0];
  const handle = unsafe { fsh_rt_tls_root_certs(mutPtrOf(outLen[0])) };
  const text = __tlsTakeString(handle, outLen[0]);
  let out: string[] = [];
  for (const pem of text.split("\x01")) {
    if (pem.length > 0) out.push(pem);
  }
  return out;
}

// Trusted system root CA PEM certificates loaded from OpenSSL's default verify store.
export const rootCertificates: string[] = __loadRootCertificates();

export type SecureContextOptions = {
  key?: string | u8[];
  cert?: string | u8[];
  ca?: string | u8[];
  minVersion?: string;
  maxVersion?: string;
  ciphers?: string;
  alpnProtocols?: string[];
  passphrase?: string;
};

export class SecureContext {
  key: string | u8[] | undefined;
  cert: string | u8[] | undefined;
  ca: string | u8[] | undefined;
  minVersion: string | undefined;
  maxVersion: string | undefined;
  ciphers: string | undefined;
  alpnProtocols: string[] | undefined;
  passphrase: string | undefined;

  constructor(options: SecureContextOptions) {
    this.key = options.key;
    this.cert = options.cert;
    this.ca = options.ca;
    this.minVersion = options.minVersion;
    this.maxVersion = options.maxVersion;
    this.ciphers = options.ciphers;
    this.alpnProtocols = options.alpnProtocols;
    this.passphrase = options.passphrase;
  }
}

function __parseTlsVersion(
  version: string | undefined,
  label: string,
): i64 throws Error {
  if (version === undefined) return 0;
  if (version === "TLSv1") return 1;
  if (version === "TLSv1.1") return 2;
  if (version === "TLSv1.2") return 3;
  if (version === "TLSv1.3") return 4;
  throw new Error(
    "ERR_TLS_INVALID_PROTOCOL_VERSION: invalid " + label + ": " + version,
  );
}

// Validates and creates a TLS SecureContext holding certificate, key, CA, protocol version,
// cipher list, and ALPN configuration.
export function createSecureContext(
  options: SecureContextOptions = {},
): SecureContext throws Error {
  const minVer = __parseTlsVersion(options.minVersion, "minVersion");
  const maxVer = __parseTlsVersion(options.maxVersion, "maxVersion");
  if (minVer > 0 && maxVer > 0 && minVer > maxVer) {
    throw new Error(
      "ERR_TLS_INVALID_PROTOCOL_VERSION: minVersion cannot be greater than maxVersion",
    );
  }
  let certRaw: u8[] = [];
  if (options.cert !== undefined) certRaw = __tlsBytesOf(options.cert);
  let keyRaw: u8[] = [];
  if (options.key !== undefined) keyRaw = __tlsBytesOf(options.key);
  let caRaw: u8[] = [];
  if (options.ca !== undefined) caRaw = __tlsBytesOf(options.ca);
  let passRaw: u8[] = [];
  if (options.passphrase !== undefined)
    passRaw = new TextEncoder().encode(options.passphrase);
  let ciphersRaw: u8[] = [];
  if (options.ciphers !== undefined)
    ciphersRaw = new TextEncoder().encode(options.ciphers);

  const certBuf = __tlsOneOrMore(certRaw);
  const keyBuf = __tlsOneOrMore(keyRaw);
  const caBuf = __tlsOneOrMore(caRaw);
  const passBuf = __tlsOneOrMore(passRaw);
  const ciphersBuf = __tlsOneOrMore(ciphersRaw);

  let outLen: i64[] = [0];
  const handle = unsafe {
    fsh_rt_tls_validate_context(
      ptrOf(certBuf[0]),
      certRaw.length as i64,
      ptrOf(keyBuf[0]),
      keyRaw.length as i64,
      ptrOf(caBuf[0]),
      caRaw.length as i64,
      ptrOf(passBuf[0]),
      passRaw.length as i64,
      ptrOf(ciphersBuf[0]),
      ciphersRaw.length as i64,
      minVer,
      maxVer,
      mutPtrOf(outLen[0]),
    )
  };
  const len = outLen[0];
  if (len < 0) {
    const why =
      len === -1 ? __tlsOpenSslMissing() : __tlsTakeString(handle, -len);
    throw new Error(
      "ERR_TLS_INVALID_CONTEXT: " +
        (why.length > 0 ? why : "invalid TLS context"),
    );
  }
  __tlsTakeString(handle, len);
  return new SecureContext(options);
}
