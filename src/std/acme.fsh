// Automatic HTTPS certificates over RFC 8555 (ACME v2) and RFC 8737 (TLS-ALPN-01).
// Supports directory discovery, Replay-Nonce management with badNonce retry, ES256 JWS signing
// over P-256 account keys, HTTP-01 and TLS-ALPN-01 challenges, PKCS#10 CSR generation, pluggable
// account/certificate storage, background renewal via TlsListener.reload, and health reporting.

declare function fsh_rt_sha(
  which: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): void;
declare function fsh_rt_crypto_key(
  op: i64,
  kind: i64,
  isPrivate: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
  cap: i64,
): i64;
declare function fsh_rt_crypto_key_sign(
  pem: Ptr<u8>,
  pemLength: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_sign(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_missing(): Ptr<u8>;
declare function fsh_rt_tls_x509_parse(
  data: Ptr<u8>,
  len: i64,
  outLen: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_tls_buf_take(handle: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_fd_flags(flags: Ptr<u8>): i64;
declare function fsh_rt_fd_open(path: Ptr<u8>, flags: i64, mode: i64): i64;
declare function fsh_rt_fd_read(
  fd: i64,
  at: MutPtr<u8>,
  length: i64,
  position: i64,
): i64;
declare function fsh_rt_fd_write(
  fd: i64,
  at: Ptr<u8>,
  length: i64,
  position: i64,
): i64;
declare function fsh_rt_path_stat(
  path: Ptr<u8>,
  follow: i64,
  out: MutPtr<i64>,
  times: MutPtr<f64>,
): i64;
declare function rename(from: Ptr<u8>, to: Ptr<u8>): i32;
declare function unlink(path: Ptr<u8>): i32;
declare function mkdir(path: Ptr<u8>, mode: i32): i32;

const __ACME_LETS_ENCRYPT_DIRECTORY =
  "https://acme-v02.api.letsencrypt.org/directory";
const __ACME_LETS_ENCRYPT_STAGING_DIRECTORY =
  "https://acme-staging-v02.api.letsencrypt.org/directory";
const __ACME_TLS_ALPN_PROTOCOL = "acme-tls/1";
const __ACME_IDENTIFIER_OID = "1.3.6.1.5.5.7.1.31";
const __ACME_DEFAULT_RENEW_BEFORE_MS: i64 = 30 * 24 * 60 * 60 * 1000;
const __ACME_DEFAULT_CHECK_INTERVAL_MS: i64 = 12 * 60 * 60 * 1000;
const __ACME_DEFAULT_POLL_INTERVAL_MS: i64 = 1000;
const __ACME_DEFAULT_MAX_POLL_ATTEMPTS: i64 = 30;
const __ACME_DEFAULT_RETRY_BASE_MS: i64 = 5000;
const __ACME_DEFAULT_RETRY_MAX_MS: i64 = 3600000;
const __ACME_MAX_RESPONSE_BYTES: i64 = 1048576;

class AcmeError extends Error {
  problemType: string;
  status: i64;

  constructor(message: string, problemType?: string, status?: i64) {
    super(message);
    this.name = "AcmeError";
    this.problemType = problemType ?? "";
    this.status = status ?? 0;
  }
}

type __AcmeDirectory = {
  newNonce: string;
  newAccount: string;
  newOrder: string;
  revokeCert?: string;
  keyChange?: string;
};

type __AcmeProblem = {
  type?: string;
  detail?: string;
  status?: i64;
};

type __AcmeChallengeObj = {
  type: string;
  url: string;
  token: string;
  status?: string;
  error?: __AcmeProblem;
};

type __AcmeIdentifier = {
  type: string;
  value: string;
};

type __AcmeAuthzObj = {
  status: string;
  identifier: __AcmeIdentifier;
  challenges: __AcmeChallengeObj[];
};

type __AcmeOrderObj = {
  status: string;
  authorizations: string[];
  finalize: string;
  certificate?: string;
  error?: __AcmeProblem;
};

type __AcmeJwk = {
  crv: string;
  kty: string;
  x: string;
  y: string;
};

// Marker helper referenced by std:acme so stdFor loads this section.
function __acmeUsed(): boolean {
  return true;
}

function __acmeSha256(data: Ref<u8[]>): u8[] {
  let out: u8[] = new Array(32).fill(0 as u8);
  if (data.length > 0) {
    unsafe {
      fsh_rt_sha(256, ptrOf(data[0]), data.length as i64, mutPtrOf(out[0]));
    }
  } else {
    const empty: u8[] = [0 as u8];
    unsafe {
      fsh_rt_sha(256, ptrOf(empty[0]), 0, mutPtrOf(out[0]));
    }
  }
  return out;
}

function __acmeB64Url(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}

function __acmeB64UrlText(text: string): string {
  return __acmeB64Url(new TextEncoder().encode(text));
}

function __acmeRandomBytes(n: i64): u8[] {
  let out: u8[] = new Array(n).fill(0 as u8);
  if (n > 0) {
    unsafe {
      fsh_rt_random_fill(mutPtrOf(out[0]), n as usize);
    }
  }
  return out;
}

function __acmeKeyOp(
  op: i64,
  kind: i64,
  isPrivate: boolean,
  input: Ref<u8[]>,
): u8[] throws AcmeError {
  const src: u8[] = input.length > 0 ? input.clone() : [0 as u8];
  let out: u8[] = new Array(1024).fill(0 as u8);
  const n = unsafe {
    fsh_rt_crypto_key(
      op,
      kind,
      isPrivate ? 1 : 0,
      ptrOf(src[0]),
      input.length as i64,
      mutPtrOf(out[0]),
      1024,
    )
  };
  if (n === -2) {
    const why = unsafe { fromCString(fsh_rt_crypto_missing()) };
    throw new AcmeError("ACME requires OpenSSL: " + why);
  }
  if (n < 0) throw new AcmeError("failed to process P-256 key");
  return out.slice(0, n);
}

function __acmeGenerateP256KeyPem(): string throws AcmeError {
  const empty: u8[] = [];
  const pem = __acmeKeyOp(0, 1, true, empty);
  return new TextDecoder().decode(pem);
}

function __acmePublicKeyPemFromPrivate(
  privatePem: string,
): string throws AcmeError {
  const pub = __acmeKeyOp(2, 1, true, new TextEncoder().encode(privatePem));
  return new TextDecoder().decode(pub);
}

function __acmeJwkFromPrivatePem(
  privatePem: string,
): __AcmeJwk throws AcmeError {
  const pubPem = __acmePublicKeyPemFromPrivate(privatePem);
  const raw = __acmeKeyOp(3, 1, false, new TextEncoder().encode(pubPem));
  if (raw.length < 64) throw new AcmeError("invalid P-256 public key material");
  return {
    crv: "P-256",
    kty: "EC",
    x: __acmeB64Url(raw.slice(0, 32)),
    y: __acmeB64Url(raw.slice(32, 64)),
  };
}

// RFC 7638 JWK thumbprint for a P-256 EC key (canonical lexicographical member order).
function __acmeJwkThumbprint(privatePem: string): string throws AcmeError {
  const jwk = __acmeJwkFromPrivatePem(privatePem);
  const canonical =
    '{"crv":' +
    JSON.stringify(jwk.crv) +
    ',"kty":' +
    JSON.stringify(jwk.kty) +
    ',"x":' +
    JSON.stringify(jwk.x) +
    ',"y":' +
    JSON.stringify(jwk.y) +
    "}";
  return __acmeB64Url(__acmeSha256(new TextEncoder().encode(canonical)));
}

// RFC 8737 TLS-ALPN-01 acmeIdentifier SHA-256 digest of "<token>.<thumbprint>".
function __acmeTlsAlpn01Digest(
  token: string,
  thumbprint: string,
): u8[] throws AcmeError {
  if (!__acmeValidToken(token))
    throw new AcmeError("invalid ACME challenge token");
  const keyAuth = token + "." + thumbprint;
  return __acmeSha256(new TextEncoder().encode(keyAuth));
}

// Signs data with P-256 ES256 and returns the 64-byte raw (r || s) JWS signature.
function __acmeSignEs256Jws(
  privatePem: string,
  data: string,
): u8[] throws AcmeError {
  const keyBytes = new TextEncoder().encode(privatePem);
  const dataBytes = new TextEncoder().encode(data);
  const src: u8[] = dataBytes.length > 0 ? dataBytes.clone() : [0 as u8];
  let out: u8[] = new Array(1024).fill(0 as u8);
  const n = unsafe {
    fsh_rt_crypto_sign(
      4,
      ptrOf(keyBytes[0]),
      keyBytes.length as i64,
      ptrOf(src[0]),
      dataBytes.length as i64,
      mutPtrOf(out[0]),
    )
  };
  if (n === -2) {
    const why = unsafe { fromCString(fsh_rt_crypto_missing()) };
    throw new AcmeError("ACME signing requires OpenSSL: " + why);
  }
  if (n !== 64)
    throw new AcmeError("failed to sign ACME JWS request with ES256");
  return out.slice(0, 64);
}

// Signs DER-encoded TBS bytes with P-256 ECDSA-with-SHA256 and returns DER signature bytes.
function __acmeSignDerEcdsa(
  privatePem: string,
  tbs: Ref<u8[]>,
): u8[] throws AcmeError {
  const keyBytes = new TextEncoder().encode(privatePem);
  const src: u8[] = tbs.length > 0 ? tbs.clone() : [0 as u8];
  let out: u8[] = new Array(80).fill(0 as u8);
  const n = unsafe {
    fsh_rt_crypto_key_sign(
      ptrOf(keyBytes[0]),
      keyBytes.length as i64,
      ptrOf(src[0]),
      tbs.length as i64,
      mutPtrOf(out[0]),
    )
  };
  if (n === -2) {
    const why = unsafe { fromCString(fsh_rt_crypto_missing()) };
    throw new AcmeError("ACME certificate signing requires OpenSSL: " + why);
  }
  if (n <= 0) throw new AcmeError("failed to sign DER payload with P-256");
  return out.slice(0, n);
}

// ASN.1 DER encoding helpers for PKCS#10 CSRs and X.509 v3 certificates.
function __acmeDerConcat(parts: Ref<u8[][]>): u8[] {
  let total: i64 = 0;
  for (const p of parts) total += p.length as i64;
  let out: u8[] = [];
  out.reserve(total);
  for (const p of parts) for (const b of p) out.push(b);
  return out;
}

function __acmeDerLen(len: i64): u8[] {
  if (len < 128) return [len as u8];
  if (len < 256) return [0x81 as u8, len as u8];
  if (len < 65536)
    return [0x82 as u8, ((len >> 8) & 0xff) as u8, (len & 0xff) as u8];
  return [
    0x83 as u8,
    ((len >> 16) & 0xff) as u8,
    ((len >> 8) & 0xff) as u8,
    (len & 0xff) as u8,
  ];
}

function __acmeDerTag(tag: u8, content: Ref<u8[]>): u8[] {
  const lenBytes = __acmeDerLen(content.length as i64);
  let out: u8[] = [tag];
  out.reserve(1 + (lenBytes.length as i64) + (content.length as i64));
  for (const b of lenBytes) out.push(b);
  for (const b of content) out.push(b);
  return out;
}

function __acmeDerSeq(parts: Ref<u8[][]>): u8[] {
  return __acmeDerTag(0x30 as u8, __acmeDerConcat(parts));
}

function __acmeDerSet(parts: Ref<u8[][]>): u8[] {
  return __acmeDerTag(0x31 as u8, __acmeDerConcat(parts));
}

function __acmeDerInt(raw: Ref<u8[]>): u8[] {
  let start: usize = 0;
  while (start + 1 < raw.length && raw[start] === (0 as u8)) start++;
  let bytes: u8[] = [];
  if (raw.length === 0) {
    bytes.push(0 as u8);
  } else {
    if ((raw[start] & (0x80 as u8)) !== (0 as u8)) bytes.push(0 as u8);
    for (let i: usize = start; i < raw.length; i++) bytes.push(raw[i]);
  }
  return __acmeDerTag(0x02 as u8, bytes);
}

function __acmeDerBitString(bytes: Ref<u8[]>): u8[] {
  let out: u8[] = [0 as u8];
  out.reserve(1 + (bytes.length as i64));
  for (const b of bytes) out.push(b);
  return __acmeDerTag(0x03 as u8, out);
}

function __acmeDerOctetString(bytes: Ref<u8[]>): u8[] {
  return __acmeDerTag(0x04 as u8, bytes);
}

function __acmeDerBool(v: boolean): u8[] {
  return __acmeDerTag(0x01 as u8, [v ? (0xff as u8) : (0x00 as u8)]);
}

function __acmeDerUtf8(s: string): u8[] {
  return __acmeDerTag(0x0c as u8, new TextEncoder().encode(s));
}

function __acmeDerOid(arcs: Ref<i64[]>): u8[] {
  let body: u8[] = [(arcs[0] * 40 + arcs[1]) as u8];
  for (let i: usize = 2; i < arcs.length; i++) {
    let v = arcs[i];
    if (v === 0) {
      body.push(0 as u8);
      continue;
    }
    let tmp: u8[] = [];
    while (v > 0) {
      tmp.push((v & 0x7f) as u8);
      v = v >> 7;
    }
    for (let j: i64 = (tmp.length as i64) - 1; j >= 0; j--) {
      const b = tmp[j as usize];
      body.push(j > 0 ? b | (0x80 as u8) : b);
    }
  }
  return __acmeDerTag(0x06 as u8, body);
}

function __acmePad2(n: i64): string {
  return n < 10 ? "0" + String(n) : String(n);
}

function __acmeDerTime(ms: i64): u8[] {
  const d = new Date(ms);
  const year = d.getUTCFullYear();
  const mon = __acmePad2(d.getUTCMonth() + 1);
  const day = __acmePad2(d.getUTCDate());
  const hr = __acmePad2(d.getUTCHours());
  const min = __acmePad2(d.getUTCMinutes());
  const sec = __acmePad2(d.getUTCSeconds());
  if (year >= 1950 && year <= 2049) {
    const yy = __acmePad2(year % 100);
    return __acmeDerTag(
      0x17 as u8,
      new TextEncoder().encode(yy + mon + day + hr + min + sec + "Z"),
    );
  }
  return __acmeDerTag(
    0x18 as u8,
    new TextEncoder().encode(String(year) + mon + day + hr + min + sec + "Z"),
  );
}

function __acmePemToDer(pem: string): u8[] throws AcmeError {
  let b64 = "";
  for (const rawLine of pem.split("\n")) {
    const line = rawLine.trim();
    if (line.length === 0 || line.startsWith("-----")) continue;
    b64 = b64 + line;
  }
  if (b64.length === 0) throw new AcmeError("empty PEM block");
  try {
    return u8.fromBase64(b64);
  } catch (_e) {
    throw new AcmeError("malformed base64 in PEM block");
  }
}

function __acmeDerToPem(label: string, der: Ref<u8[]>): string {
  const b64 = der.toBase64();
  let lines: string[] = ["-----BEGIN " + label + "-----"];
  let at: i64 = 0;
  const total = b64.length as i64;
  while (at < total) {
    const end = at + 64 < total ? at + 64 : total;
    lines.push(b64.slice(at, end));
    at = end;
  }
  lines.push("-----END " + label + "-----");
  return lines.join("\n") + "\n";
}

function __acmeNameCn(cn: string): u8[] {
  const cnOid = __acmeDerOid([2, 5, 4, 3]);
  const atv = __acmeDerSeq([cnOid, __acmeDerUtf8(cn)]);
  const rdn = __acmeDerSet([atv]);
  return __acmeDerSeq([rdn]);
}

function __acmeSanExtension(domains: Ref<string[]>): u8[] {
  let names: u8[][] = [];
  for (const d of domains) {
    names.push(__acmeDerTag(0x82 as u8, new TextEncoder().encode(d)));
  }
  const generalNames = __acmeDerSeq(names);
  const sanOid = __acmeDerOid([2, 5, 29, 17]);
  return __acmeDerSeq([sanOid, __acmeDerOctetString(generalNames)]);
}

function __acmeEcdsaSha256AlgId(): u8[] {
  return __acmeDerSeq([__acmeDerOid([1, 2, 840, 10045, 4, 3, 2])]);
}

// Builds a PKCS#10 DER Certificate Signing Request for `domains` signed by `privateKeyPem`.
function __acmeBuildCsrDer(
  domains: Ref<string[]>,
  privateKeyPem: string,
): u8[] throws AcmeError {
  if (domains.length === 0)
    throw new AcmeError("CSR requires at least one domain");
  const spkiPem = __acmePublicKeyPemFromPrivate(privateKeyPem);
  const spkiDer = __acmePemToDer(spkiPem);
  const version = __acmeDerInt([0 as u8]);
  const subject = __acmeNameCn(domains[0]);
  const sanExt = __acmeSanExtension(domains);
  const extSeq = __acmeDerSeq([sanExt]);
  const extReqOid = __acmeDerOid([1, 2, 840, 113549, 1, 9, 14]);
  const attr = __acmeDerSeq([extReqOid, __acmeDerSet([extSeq])]);
  const attrs = __acmeDerTag(0xa0 as u8, attr);
  const cri = __acmeDerSeq([version, subject, spkiDer, attrs]);
  const sig = __acmeSignDerEcdsa(privateKeyPem, cri);
  return __acmeDerSeq([cri, __acmeEcdsaSha256AlgId(), __acmeDerBitString(sig)]);
}

// Builds a self-signed X.509 v3 PEM certificate for `domains`, optionally carrying the
// RFC 8737 critical id-pe-acmeIdentifier extension (1.3.6.1.5.5.7.1.31).
function __acmeBuildSelfSignedCertPem(
  domains: Ref<string[]>,
  privateKeyPem: string,
  validSeconds?: i64,
  acmeIdentifierDigest?: u8[] | null,
): string throws AcmeError {
  const validSecs: i64 = validSeconds ?? 86400;
  if (domains.length === 0)
    throw new AcmeError("certificate requires at least one domain");
  const spkiPem = __acmePublicKeyPemFromPrivate(privateKeyPem);
  const spkiDer = __acmePemToDer(spkiPem);
  const version = __acmeDerTag(0xa0 as u8, __acmeDerInt([2 as u8]));
  let serialBytes = __acmeRandomBytes(16);
  serialBytes[0] = (serialBytes[0] & (0x7f as u8)) | (0x01 as u8);
  const serial = __acmeDerInt(serialBytes);
  const algId = __acmeEcdsaSha256AlgId();
  const name = __acmeNameCn(domains[0]);
  const now = Date.now();
  const validity = __acmeDerSeq([
    __acmeDerTime(now - 60000),
    __acmeDerTime(now + validSecs * 1000),
  ]);
  let exts: u8[][] = [__acmeSanExtension(domains)];
  if (acmeIdentifierDigest !== null && acmeIdentifierDigest !== undefined) {
    if (acmeIdentifierDigest.length !== 32)
      throw new AcmeError("TLS-ALPN-01 acmeIdentifier digest must be 32 bytes");
    const acmeOid = __acmeDerOid([1, 3, 6, 1, 5, 5, 7, 1, 31]);
    const innerOctet = __acmeDerOctetString(acmeIdentifierDigest);
    const acmeExt = __acmeDerSeq([
      acmeOid,
      __acmeDerBool(true),
      __acmeDerOctetString(innerOctet),
    ]);
    exts.push(acmeExt);
  }
  const extensions = __acmeDerTag(0xa3 as u8, __acmeDerSeq(exts));
  const tbs = __acmeDerSeq([
    version,
    serial,
    algId.clone(),
    name.clone(),
    validity,
    name,
    spkiDer,
    extensions,
  ]);
  const sig = __acmeSignDerEcdsa(privateKeyPem, tbs);
  const certDer = __acmeDerSeq([tbs, algId, __acmeDerBitString(sig)]);
  return __acmeDerToPem("CERTIFICATE", certDer);
}

// Builds a short-lived RFC 8737 TLS-ALPN-01 validation certificate and fresh P-256 key.
function __acmeBuildTlsAlpn01CertPem(
  domain: string,
  token: string,
  thumbprint: string,
): { certPem: string; keyPem: string; digest: u8[] } throws AcmeError {
  const digest = __acmeTlsAlpn01Digest(token, thumbprint);
  const keyPem = __acmeGenerateP256KeyPem();
  const certPem = __acmeBuildSelfSignedCertPem(
    [domain],
    keyPem,
    3600,
    digest.clone(),
  );
  return { certPem: certPem, keyPem: keyPem, digest: digest };
}

function __acmeParseAsn1Time(text: string): i64 {
  const months = [
    "Jan",
    "Feb",
    "Mar",
    "Apr",
    "May",
    "Jun",
    "Jul",
    "Aug",
    "Sep",
    "Oct",
    "Nov",
    "Dec",
  ];
  let parts: string[] = [];
  for (const p of text.trim().split(" ")) {
    if (p.length > 0) parts.push(p);
  }
  if (parts.length < 4) return 0;
  const mon = months.indexOf(parts[0]) as i64;
  if (mon < 0) return 0;
  const day = Http1.digits(parts[1]);
  const hms = parts[2].split(":");
  if (hms.length !== 3) return 0;
  const hr = Http1.digits(hms[0]);
  const min = Http1.digits(hms[1]);
  const sec = Http1.digits(hms[2]);
  const year = Http1.digits(parts[3]);
  if (day < 1 || hr < 0 || min < 0 || sec < 0 || year < 1970) return 0;
  return Date.UTC(year, mon, day, hr, min, sec);
}

// Parses a PEM X.509 certificate chain's leaf notAfter timestamp as milliseconds since epoch.
function __acmeParseCertExpiryMs(certPem: string): i64 throws AcmeError {
  const bytes = new TextEncoder().encode(certPem);
  if (bytes.length === 0) throw new AcmeError("empty certificate PEM");
  let outLen: i64[] = [0];
  const handle = unsafe {
    fsh_rt_tls_x509_parse(
      ptrOf(bytes[0]),
      bytes.length as i64,
      mutPtrOf(outLen[0]),
    )
  };
  const len = outLen[0];
  if (len <= 0) {
    let dummy: u8[] = [0 as u8];
    unsafe {
      fsh_rt_tls_buf_take(handle, mutPtrOf(dummy[0]));
    }
    throw new AcmeError("unable to parse X.509 certificate expiry");
  }
  let buf: u8[] = new Array(len).fill(0 as u8);
  unsafe {
    fsh_rt_tls_buf_take(handle, mutPtrOf(buf[0]));
  }
  const fields = new TextDecoder().decode(buf).split("\x01");
  if (fields.length < 5)
    throw new AcmeError("malformed X.509 certificate metadata");
  const ms = __acmeParseAsn1Time(fields[4]);
  if (ms <= 0)
    throw new AcmeError("unrecognized X.509 notAfter date: " + fields[4]);
  return ms;
}

// Validates RFC 8555 challenge token characters strictly: [A-Za-z0-9_-]+.
function __acmeValidToken(token: Ref<string>): boolean {
  if (token.length === 0 || token.length > 256) return false;
  for (let i: usize = 0; i < token.length; i++) {
    const c = token.charCodeAt(i) as i64;
    const ok =
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c === 45 ||
      c === 95;
    if (!ok) return false;
  }
  return true;
}

function __acmeValidDomain(domain: Ref<string>): boolean {
  if (domain.length === 0 || domain.length > 253) return false;
  if (domain.startsWith(".") || domain.endsWith(".")) return false;
  const labels = domain.split(".");
  for (const label of labels) {
    if (label.length === 0 || label.length > 63) return false;
    if (label.startsWith("-") || label.endsWith("-")) return false;
    for (let i: usize = 0; i < label.length; i++) {
      const c = label.charCodeAt(i) as i64;
      const ok =
        (c >= 65 && c <= 90) ||
        (c >= 97 && c <= 122) ||
        (c >= 48 && c <= 57) ||
        c === 45;
      if (!ok) return false;
    }
  }
  return true;
}

function __acmeResolveDirectory(directory: string | null | undefined): string {
  if (
    directory === null ||
    directory === undefined ||
    directory.length === 0 ||
    directory === "letsencrypt"
  ) {
    return __ACME_LETS_ENCRYPT_DIRECTORY;
  }
  if (directory === "letsencrypt-staging") {
    return __ACME_LETS_ENCRYPT_STAGING_DIRECTORY;
  }
  return directory;
}

function __acmeIsLetsEncrypt(directory: Ref<string>): boolean {
  return (
    directory === __ACME_LETS_ENCRYPT_DIRECTORY ||
    directory === __ACME_LETS_ENCRYPT_STAGING_DIRECTORY ||
    directory.includes("letsencrypt.org")
  );
}

// Validates ACME options. Refuses with TypeError when Let's Encrypt is selected without
// termsOfServiceAgreed: true, when termsOfServiceAgreed is explicitly false, or when domains
// are missing or invalid.
function __acmeValidateOptions(
  options: Ref<AcmeOptions>,
): void throws TypeError {
  if (options.domains.length === 0) {
    throw new TypeError("ACME requires at least one domain in 'domains'");
  }
  for (const d of options.domains) {
    if (!__acmeValidDomain(d)) {
      throw new TypeError("invalid ACME domain name: '" + d + "'");
    }
  }
  const dir = __acmeResolveDirectory(options.directory);
  if (options.termsOfServiceAgreed === false) {
    throw new TypeError(
      "ACME requires termsOfServiceAgreed: true to agree to the CA Terms of Service",
    );
  }
  if (__acmeIsLetsEncrypt(dir) && options.termsOfServiceAgreed !== true) {
    throw new TypeError(
      "Let's Encrypt requires termsOfServiceAgreed: true in ACME options",
    );
  }
  const ch = options.challenge;
  if (
    ch !== null &&
    ch !== undefined &&
    ch !== "http-01" &&
    ch !== "tls-alpn-01"
  ) {
    throw new TypeError(
      "unsupported ACME challenge type '" +
        ch +
        "'; expected 'http-01' or 'tls-alpn-01'",
    );
  }
}

// In-memory ACME store safe for concurrent tasks and shareable across copies via clone().
class __MemoryAcmeStore implements AcmeStore {
  #state: shared<{
    accounts: Lock<Map<string, AcmeAccountRecord>>;
    certs: Lock<Map<string, AcmeCertRecord>>;
  }>;

  constructor() {
    this.#state = shared({
      accounts: new Lock<Map<string, AcmeAccountRecord>>(new Map()),
      certs: new Lock<Map<string, AcmeCertRecord>>(new Map()),
    });
  }

  clone(): __MemoryAcmeStore {
    let copy = new __MemoryAcmeStore();
    copy.#state = this.#state.clone();
    return copy;
  }

  cloneStore(): Dyn<AcmeStore> {
    return this.clone();
  }

  async getAccount(key: string): Promise<AcmeAccountRecord | null | Error> {
    return this.#state.accounts.update((m): AcmeAccountRecord | null => {
      const found = m.get(key);
      if (found === undefined) return null;
      return {
        accountUrl: found.accountUrl.clone(),
        privateKeyPem: found.privateKeyPem.clone(),
        directory: found.directory.clone(),
      };
    });
  }

  async setAccount(
    key: string,
    account: AcmeAccountRecord,
  ): Promise<null | Error> {
    this.#state.accounts.update((m) => {
      m.set(key, {
        accountUrl: account.accountUrl.clone(),
        privateKeyPem: account.privateKeyPem.clone(),
        directory: account.directory.clone(),
      });
    });
    return null;
  }

  async getCertificate(key: string): Promise<AcmeCertRecord | null | Error> {
    return this.#state.certs.update((m): AcmeCertRecord | null => {
      const found = m.get(key);
      if (found === undefined) return null;
      return {
        certPem: found.certPem.clone(),
        keyPem: found.keyPem.clone(),
        domains: found.domains.clone(),
        expiresAt: found.expiresAt,
        issuedAt: found.issuedAt,
      };
    });
  }

  async setCertificate(
    key: string,
    cert: AcmeCertRecord,
  ): Promise<null | Error> {
    this.#state.certs.update((m) => {
      m.set(key, {
        certPem: cert.certPem.clone(),
        keyPem: cert.keyPem.clone(),
        domains: cert.domains.clone(),
        expiresAt: cert.expiresAt,
        issuedAt: cert.issuedAt,
      });
    });
    return null;
  }
}

function __acmeSafeFileKey(key: Ref<string>): string {
  return __acmeSha256(new TextEncoder().encode(key)).toHex().slice(0, 32);
}

function __acmePathExists(path: string): boolean {
  let nums: i64[] = new Array(8).fill(0);
  let times: f64[] = new Array(4).fill(0.0);
  const r = unsafe {
    fsh_rt_path_stat(cString(path), 1, mutPtrOf(nums[0]), mutPtrOf(times[0]))
  };
  return r === 0;
}

function __acmeMkdirP(dir: string): void throws IoError {
  if (dir.length === 0 || __acmePathExists(dir.clone())) return;
  const parts = dir.split("/");
  let cur = dir.startsWith("/") ? "" : ".";
  for (const part of parts) {
    if (part.length === 0) continue;
    cur = cur === "." ? part : cur + "/" + part;
    if (!__acmePathExists(cur.clone())) {
      unsafe {
        mkdir(cString(cur), 0o700 as i32);
      }
    }
  }
  if (!__acmePathExists(dir.clone())) {
    throw new IoError("cannot create ACME storage directory: " + dir);
  }
}

function __acmeWriteAtomicFile(
  path: string,
  text: string,
  mode: i64,
): void throws IoError {
  const bytes = new TextEncoder().encode(text);
  const randHex = __acmeRandomBytes(8).toHex();
  const tmpPath = path + "." + randHex + ".tmp";
  const flags = unsafe { fsh_rt_fd_flags(cString("wx")) };
  const fd = unsafe { fsh_rt_fd_open(cString(tmpPath), flags, mode) };
  if (fd < 0)
    throw new IoError("cannot open temporary ACME store file: " + tmpPath);
  let open = true;
  try {
    const total = bytes.length as i64;
    let written: i64 = 0;
    while (written < total) {
      const n = unsafe {
        fsh_rt_fd_write(fd, ptrOf(bytes[written as usize]), total - written, -1)
      };
      if (n <= 0) throw new IoError("failed writing temporary ACME store file");
      written += n;
    }
    const cm = unsafe { fsh_rt_fd_call(1, fd, mode) };
    if (cm < 0)
      throw new IoError("failed setting permissions on ACME store file");
    const sy = unsafe { fsh_rt_fd_call(2, fd, 0) };
    if (sy < 0) throw new IoError("failed syncing ACME store file");
    open = false;
    unsafe {
      fsh_rt_fd_call(3, fd, 0);
    }
    const ren = unsafe { rename(cString(tmpPath), cString(path)) };
    if (ren !== 0)
      throw new IoError("failed renaming temporary ACME store file to " + path);
  } catch (e) {
    if (open) {
      unsafe {
        fsh_rt_fd_call(3, fd, 0);
      }
    }
    unsafe {
      unlink(cString(tmpPath));
    }
    throw e;
  }
}

function __acmeReadTextOrNull(path: string): string | null throws IoError {
  if (!__acmePathExists(path.clone())) return null;
  const flags = unsafe { fsh_rt_fd_flags(cString("r")) };
  const fd = unsafe { fsh_rt_fd_open(cString(path), flags, 0) };
  if (fd < 0) return null;
  let all: u8[] = [];
  let buf: u8[] = new Array(8192).fill(0 as u8);
  try {
    while (true) {
      const n = unsafe { fsh_rt_fd_read(fd, mutPtrOf(buf[0]), 8192, -1) };
      if (n < 0) throw new IoError("failed reading ACME store file: " + path);
      if (n === 0) break;
      for (let i: i64 = 0; i < n; i++) all.push(buf[i as usize]);
    }
  } finally {
    unsafe {
      fsh_rt_fd_call(3, fd, 0);
    }
  }
  return new TextDecoder().decode(all);
}

type __AcmeStoredAccountMeta = {
  accountUrl: string;
  directory: string;
};

type __AcmeStoredCertMeta = {
  domains: string[];
  expiresAt: i64;
  issuedAt: i64;
};

// Directory-backed ACME store persisting account private keys (0600) and certificates atomically.
class __FileAcmeStore implements AcmeStore {
  #dir: string;

  constructor(dir: string) {
    this.#dir = dir;
  }

  get dir(): string {
    return this.#dir.clone();
  }

  clone(): __FileAcmeStore {
    return new __FileAcmeStore(this.#dir.clone());
  }

  cloneStore(): Dyn<AcmeStore> {
    return this.clone();
  }

  #ensureDir(): void throws IoError {
    __acmeMkdirP(this.#dir.clone());
  }

  async getAccount(key: string): Promise<AcmeAccountRecord | null | Error> {
    const id = __acmeSafeFileKey(key);
    const metaPath = this.#dir + "/account-" + id + ".json";
    const keyPath = this.#dir + "/account-" + id + ".key.pem";
    try {
      const metaText = __acmeReadTextOrNull(metaPath);
      const keyPem = __acmeReadTextOrNull(keyPath);
      if (metaText === null || keyPem === null) return null;
      const meta = JSON.parse<__AcmeStoredAccountMeta>(metaText);
      return {
        accountUrl: meta.accountUrl,
        privateKeyPem: keyPem,
        directory: meta.directory,
      };
    } catch (e) {
      return new Error("failed to read ACME account from store: " + e.message);
    }
  }

  async setAccount(
    key: string,
    account: AcmeAccountRecord,
  ): Promise<null | Error> {
    const id = __acmeSafeFileKey(key);
    const metaPath = this.#dir + "/account-" + id + ".json";
    const keyPath = this.#dir + "/account-" + id + ".key.pem";
    try {
      this.#ensureDir();
      __acmeWriteAtomicFile(keyPath, account.privateKeyPem, 0o600);
      const metaJson = JSON.stringify({
        accountUrl: account.accountUrl,
        directory: account.directory,
      });
      __acmeWriteAtomicFile(metaPath, metaJson, 0o600);
      return null;
    } catch (e) {
      return new Error("failed to write ACME account to store: " + e.message);
    }
  }

  async getCertificate(key: string): Promise<AcmeCertRecord | null | Error> {
    const id = __acmeSafeFileKey(key);
    const metaPath = this.#dir + "/cert-" + id + ".json";
    const certPath = this.#dir + "/cert-" + id + ".crt.pem";
    const keyPath = this.#dir + "/cert-" + id + ".key.pem";
    try {
      const metaText = __acmeReadTextOrNull(metaPath);
      const certPem = __acmeReadTextOrNull(certPath);
      const keyPem = __acmeReadTextOrNull(keyPath);
      if (metaText === null || certPem === null || keyPem === null) return null;
      const meta = JSON.parse<__AcmeStoredCertMeta>(metaText);
      return {
        certPem: certPem,
        keyPem: keyPem,
        domains: meta.domains,
        expiresAt: meta.expiresAt,
        issuedAt: meta.issuedAt,
      };
    } catch (e) {
      return new Error(
        "failed to read ACME certificate from store: " + e.message,
      );
    }
  }

  async setCertificate(
    key: string,
    cert: AcmeCertRecord,
  ): Promise<null | Error> {
    const id = __acmeSafeFileKey(key);
    const metaPath = this.#dir + "/cert-" + id + ".json";
    const certPath = this.#dir + "/cert-" + id + ".crt.pem";
    const keyPath = this.#dir + "/cert-" + id + ".key.pem";
    try {
      this.#ensureDir();
      __acmeWriteAtomicFile(keyPath, cert.keyPem, 0o600);
      __acmeWriteAtomicFile(certPath, cert.certPem, 0o644);
      const metaJson = JSON.stringify({
        domains: cert.domains,
        expiresAt: cert.expiresAt,
        issuedAt: cert.issuedAt,
      });
      __acmeWriteAtomicFile(metaPath, metaJson, 0o644);
      return null;
    } catch (e) {
      return new Error(
        "failed to write ACME certificate to store: " + e.message,
      );
    }
  }
}

type __AcmeSignedResponse = {
  status: i64;
  body: string;
  location: string;
  replayNonce: string;
};

// RFC 8555 ACME v2 client with directory discovery, Replay-Nonce pooling, single badNonce retry,
// ES256 JWS signing, HTTP-01 and TLS-ALPN-01 challenge activation, order finalization, and cert
// chain retrieval.
function __acmeCloneSig(
  signal: Ref<AbortSignal | null>,
): AbortSignal | undefined {
  return signal !== null ? signal.clone() : undefined;
}

class __AcmeClient {
  #directoryUrl: string;
  #email: string;
  #termsOfServiceAgreed: boolean;
  #ca: string | null;
  #insecure: boolean;
  #pollIntervalMs: i64;
  #maxPollAttempts: i64;
  #store: Dyn<AcmeStore>;
  #directory: Lock<{ value: __AcmeDirectory | null }>;
  #nonces: Lock<string[]>;
  #account: Lock<{ value: AcmeAccountRecord | null }>;
  #badNonceRetries: Atomic<i64>;

  constructor(options: AcmeOptions, store?: Dyn<AcmeStore>) throws TypeError {
    __acmeValidateOptions(options);
    let chosenStore: Dyn<AcmeStore>;
    if (store !== null && store !== undefined) {
      chosenStore = store;
    } else if (options.store !== null && options.store !== undefined) {
      chosenStore = options.store.cloneStore();
    } else if (
      options.storageDir !== null &&
      options.storageDir !== undefined &&
      options.storageDir.length > 0
    ) {
      chosenStore = new __FileAcmeStore(options.storageDir);
    } else {
      chosenStore = new __MemoryAcmeStore();
    }
    this.#directoryUrl = __acmeResolveDirectory(options.directory);
    this.#email = options.email ?? "";
    this.#termsOfServiceAgreed = options.termsOfServiceAgreed === true;
    this.#ca = options.ca ?? null;
    this.#insecure = options.insecure === true;
    this.#pollIntervalMs =
      options.pollIntervalMs ?? __ACME_DEFAULT_POLL_INTERVAL_MS;
    this.#maxPollAttempts =
      options.maxPollAttempts ?? __ACME_DEFAULT_MAX_POLL_ATTEMPTS;
    this.#store = chosenStore;
    this.#directory = new Lock<{ value: __AcmeDirectory | null }>({
      value: null,
    });
    let initialNonces: string[] = [];
    this.#nonces = new Lock<string[]>(initialNonces);
    this.#account = new Lock<{ value: AcmeAccountRecord | null }>({
      value: null,
    });
    this.#badNonceRetries = new Atomic<i64>(0);
  }

  get directoryUrl(): string {
    return this.#directoryUrl.clone();
  }

  get badNonceRetries(): i64 {
    return this.#badNonceRetries.load();
  }

  #tlsInit(): { ca?: string; insecure?: boolean } | undefined {
    if (this.#ca !== null && this.#ca.length > 0) {
      return { ca: this.#ca.clone() };
    }
    if (this.#insecure) return { insecure: true };
    return undefined;
  }

  #validateEndpointUrl(url: Ref<string>, label: string): void throws AcmeError {
    if (url.length === 0) {
      throw new AcmeError("ACME " + label + " URL is empty");
    }
    for (let i: usize = 0; i < url.length; i++) {
      const c = url.charCodeAt(i) as i64;
      if (c <= 0x20 || c >= 0x7f) {
        throw new AcmeError(
          "ACME " + label + " URL contains invalid characters",
        );
      }
    }
    if (this.#directoryUrl.startsWith("https://")) {
      if (!url.startsWith("https://")) {
        throw new AcmeError("ACME " + label + " URL must use https://: " + url);
      }
    } else if (!url.startsWith("https://") && !url.startsWith("http://")) {
      throw new AcmeError(
        "ACME " + label + " URL must use http:// or https://: " + url,
      );
    }
  }

  async discover(
    signal?: AbortSignal,
  ): Promise<__AcmeDirectory> throws AcmeError {
    const cached = this.#directory.update((slot): __AcmeDirectory | null => {
      if (slot.value === null) return null;
      return {
        newNonce: slot.value.newNonce.clone(),
        newAccount: slot.value.newAccount.clone(),
        newOrder: slot.value.newOrder.clone(),
        revokeCert: slot.value.revokeCert,
        keyChange: slot.value.keyChange,
      };
    });
    if (cached !== null) return cached;
    this.#validateEndpointUrl(this.#directoryUrl, "directory");
    let res: Response;
    const reqInit: RequestInit = {
      method: "GET",
      headers: [["accept", "application/json"]],
      tls: this.#tlsInit(),
      redirect: "error",
      maxResponseBytes: __ACME_MAX_RESPONSE_BYTES,
      signal:
        signal !== null && signal !== undefined ? signal.clone() : undefined,
    };
    try {
      res = await fetch(this.#directoryUrl.clone(), reqInit);
    } catch (e) {
      throw new AcmeError("ACME directory request failed: " + e.message);
    }
    const nonce = res.headers.get("replay-nonce");
    if (nonce !== null && nonce.length > 0) this.#pushNonce(nonce);
    const body = await res.text();
    if ((body.length as i64) > __ACME_MAX_RESPONSE_BYTES) {
      throw new AcmeError("ACME directory response exceeds 1 MiB limit");
    }
    if (res.status < 200 || res.status >= 300) {
      throw new AcmeError(
        "ACME directory returned HTTP " + String(res.status) + ": " + body,
        "",
        res.status,
      );
    }
    let dir: __AcmeDirectory;
    try {
      dir = JSON.parse<__AcmeDirectory>(body);
    } catch (e) {
      throw new AcmeError("invalid ACME directory JSON: " + e.message);
    }
    if (
      dir.newNonce.length === 0 ||
      dir.newAccount.length === 0 ||
      dir.newOrder.length === 0
    ) {
      throw new AcmeError(
        "ACME directory is missing required endpoints (newNonce, newAccount, newOrder)",
      );
    }
    this.#validateEndpointUrl(dir.newNonce, "newNonce");
    this.#validateEndpointUrl(dir.newAccount, "newAccount");
    this.#validateEndpointUrl(dir.newOrder, "newOrder");
    if (
      dir.revokeCert !== null &&
      dir.revokeCert !== undefined &&
      dir.revokeCert.length > 0
    ) {
      this.#validateEndpointUrl(dir.revokeCert, "revokeCert");
    }
    if (
      dir.keyChange !== null &&
      dir.keyChange !== undefined &&
      dir.keyChange.length > 0
    ) {
      this.#validateEndpointUrl(dir.keyChange, "keyChange");
    }
    this.#directory.update((slot) => {
      slot.value = {
        newNonce: dir.newNonce.clone(),
        newAccount: dir.newAccount.clone(),
        newOrder: dir.newOrder.clone(),
        revokeCert: dir.revokeCert,
        keyChange: dir.keyChange,
      };
    });
    return dir;
  }

  #pushNonce(nonce: string): void {
    this.#nonces.update((pool) => {
      if (pool.length < 16) pool.push(nonce);
    });
  }

  #popNonce(): string | null {
    return this.#nonces.update((pool): string | null => {
      if (pool.length === 0) return null;
      return pool.pop()!;
    });
  }

  async fetchNonce(signal?: AbortSignal): Promise<string> throws AcmeError {
    const dir = await this.discover(
      signal !== null && signal !== undefined ? signal.clone() : undefined,
    );
    this.#validateEndpointUrl(dir.newNonce, "newNonce");
    let res: Response;
    const nonceInit: RequestInit = {
      method: "HEAD",
      tls: this.#tlsInit(),
      redirect: "error",
      maxResponseBytes: __ACME_MAX_RESPONSE_BYTES,
      signal:
        signal !== null && signal !== undefined ? signal.clone() : undefined,
    };
    try {
      res = await fetch(dir.newNonce.clone(), nonceInit);
    } catch (e) {
      throw new AcmeError("ACME newNonce request failed: " + e.message);
    }
    const nonce = res.headers.get("replay-nonce");
    if (nonce === null || nonce.length === 0) {
      throw new AcmeError(
        "ACME newNonce response did not include a Replay-Nonce header",
        "",
        res.status,
      );
    }
    return nonce;
  }

  async #nextNonce(signal?: AbortSignal): Promise<string> throws AcmeError {
    const pooled = this.#popNonce();
    if (pooled !== null) return pooled;
    return await this.fetchNonce(signal);
  }

  #accountStoreKey(): string {
    return this.#directoryUrl + "|" + this.#email;
  }

  async ensureAccount(
    signal?: AbortSignal,
  ): Promise<AcmeAccountRecord> throws AcmeError {
    const cached = this.#account.update((slot): AcmeAccountRecord | null => {
      if (slot.value === null) return null;
      return {
        accountUrl: slot.value.accountUrl.clone(),
        privateKeyPem: slot.value.privateKeyPem.clone(),
        directory: slot.value.directory.clone(),
      };
    });
    if (cached !== null) return cached;

    const storeKey = this.#accountStoreKey();
    const stored = await this.#store.getAccount(storeKey.clone());
    if (stored instanceof Error) {
      throw new AcmeError(
        "ACME store error reading account: " + stored.message,
      );
    }
    if (
      stored !== null &&
      stored.directory === this.#directoryUrl &&
      stored.accountUrl.length > 0 &&
      stored.privateKeyPem.length > 0
    ) {
      this.#account.update((slot) => {
        slot.value = {
          accountUrl: stored.accountUrl.clone(),
          privateKeyPem: stored.privateKeyPem.clone(),
          directory: stored.directory.clone(),
        };
      });
      return stored;
    }

    const dir = await this.discover(
      signal !== null && signal !== undefined ? signal.clone() : undefined,
    );
    const privateKeyPem = __acmeGenerateP256KeyPem();
    let contacts: string[] = [];
    if (this.#email.length > 0) contacts.push("mailto:" + this.#email);
    const payload = JSON.stringify({
      termsOfServiceAgreed:
        this.#termsOfServiceAgreed || !__acmeIsLetsEncrypt(this.#directoryUrl),
      contact: contacts,
    });
    const res = await this.#signedPost(
      dir.newAccount.clone(),
      payload,
      privateKeyPem.clone(),
      null,
      "application/json",
      signal,
    );
    if (res.status < 200 || res.status >= 300) {
      throw this.#problemError("ACME newAccount failed", res);
    }
    if (res.location.length === 0) {
      throw new AcmeError(
        "ACME newAccount response missing Location header",
        "",
        res.status,
      );
    }
    this.#validateEndpointUrl(res.location, "account Location");
    const record: AcmeAccountRecord = {
      accountUrl: res.location,
      privateKeyPem: privateKeyPem,
      directory: this.#directoryUrl.clone(),
    };
    const saved = await this.#store.setAccount(storeKey, {
      accountUrl: record.accountUrl.clone(),
      privateKeyPem: record.privateKeyPem.clone(),
      directory: record.directory.clone(),
    });
    if (saved instanceof Error) {
      throw new AcmeError("ACME store error saving account: " + saved.message);
    }
    this.#account.update((slot) => {
      slot.value = {
        accountUrl: record.accountUrl.clone(),
        privateKeyPem: record.privateKeyPem.clone(),
        directory: record.directory.clone(),
      };
    });
    return record;
  }

  async #signedPost(
    url: string,
    payloadJson: string | null,
    privateKeyPem: string,
    kid: string | null,
    accept: string,
    signal?: AbortSignal,
  ): Promise<__AcmeSignedResponse> throws AcmeError {
    this.#validateEndpointUrl(url, "request");
    for (let attempt: i64 = 0; attempt < 2; attempt++) {
      const nonce = await this.#nextNonce(
        signal !== null && signal !== undefined ? signal.clone() : undefined,
      );
      let protectedJson: string;
      if (kid === null) {
        const jwk = __acmeJwkFromPrivatePem(privateKeyPem);
        protectedJson =
          '{"alg":"ES256","jwk":{"crv":' +
          JSON.stringify(jwk.crv) +
          ',"kty":' +
          JSON.stringify(jwk.kty) +
          ',"x":' +
          JSON.stringify(jwk.x) +
          ',"y":' +
          JSON.stringify(jwk.y) +
          '},"nonce":' +
          JSON.stringify(nonce) +
          ',"url":' +
          JSON.stringify(url) +
          "}";
      } else {
        protectedJson =
          '{"alg":"ES256","kid":' +
          JSON.stringify(kid) +
          ',"nonce":' +
          JSON.stringify(nonce) +
          ',"url":' +
          JSON.stringify(url) +
          "}";
      }
      const protectedB64 = __acmeB64UrlText(protectedJson);
      const payloadB64 =
        payloadJson === null ? "" : __acmeB64UrlText(payloadJson);
      const sigBytes = __acmeSignEs256Jws(
        privateKeyPem,
        protectedB64 + "." + payloadB64,
      );
      const sigB64 = __acmeB64Url(sigBytes);
      const jwsBody =
        '{"protected":' +
        JSON.stringify(protectedB64) +
        ',"payload":' +
        JSON.stringify(payloadB64) +
        ',"signature":' +
        JSON.stringify(sigB64) +
        "}";

      let res: Response;
      const postInit: RequestInit = {
        method: "POST",
        headers: [
          ["content-type", "application/jose+json"],
          ["accept", accept.clone()],
        ],
        body: jwsBody,
        tls: this.#tlsInit(),
        redirect: "error",
        maxResponseBytes: __ACME_MAX_RESPONSE_BYTES,
        signal:
          signal !== null && signal !== undefined ? signal.clone() : undefined,
      };
      try {
        res = await fetch(url.clone(), postInit);
      } catch (e) {
        throw new AcmeError("ACME POST " + url + " failed: " + e.message);
      }

      const nextNonce = res.headers.get("replay-nonce") ?? "";
      if (nextNonce.length > 0) this.#pushNonce(nextNonce.clone());
      const location = res.headers.get("location") ?? "";
      const body = await res.text();
      if ((body.length as i64) > __ACME_MAX_RESPONSE_BYTES) {
        throw new AcmeError("ACME response exceeds 1 MiB limit");
      }

      if (res.status === 400 && attempt === 0) {
        let isBadNonce = false;
        try {
          const prob = JSON.parse<__AcmeProblem>(body);
          if (prob.type === "urn:ietf:params:acme:error:badNonce") {
            isBadNonce = true;
          }
        } catch (_e) {}
        if (isBadNonce) {
          this.#badNonceRetries.add(1);
          continue;
        }
      }
      return {
        status: res.status,
        body: body,
        location: location,
        replayNonce: nextNonce,
      };
    }
    throw new AcmeError("ACME request failed after badNonce retry");
  }

  #problemError(context: string, res: Ref<__AcmeSignedResponse>): AcmeError {
    let pType = "";
    let detail = res.body.clone();
    try {
      const prob = JSON.parse<__AcmeProblem>(res.body);
      pType = prob.type ?? "";
      if (prob.detail !== null && prob.detail !== undefined)
        detail = prob.detail;
    } catch (_e) {}
    return new AcmeError(
      context + " (HTTP " + String(res.status) + "): " + detail,
      pType,
      res.status,
    );
  }

  async #sleepAbortable(
    ms: i64,
    signal?: AbortSignal,
  ): Promise<void> throws AcmeError {
    if (ms <= 0) return;
    if (signal !== null && signal !== undefined) {
      try {
        await sleep(ms, signal.clone());
      } catch (_e) {
        throw new AcmeError("ACME operation aborted");
      }
    } else {
      await sleep(ms);
    }
  }

  async obtainCertificate(
    domains: Ref<string[]>,
    challengeType: AcmeChallengeType,
    onHttp01: (token: string, keyAuth: string) => void,
    clearHttp01: (token: string) => void,
    onTlsAlpn01: (
      domain: string,
      certPem: string,
      keyPem: string,
    ) => Promise<string | null>,
    clearTlsAlpn01: () => void,
    signal?: AbortSignal,
  ): Promise<AcmeCertRecord> throws AcmeError {
    const dir = await this.discover(
      signal !== null && signal !== undefined ? signal.clone() : undefined,
    );
    const account = await this.ensureAccount(
      signal !== null && signal !== undefined ? signal.clone() : undefined,
    );
    const thumbprint = __acmeJwkThumbprint(account.privateKeyPem);

    let identifiers: __AcmeIdentifier[] = [];
    for (const d of domains)
      identifiers.push({ type: "dns", value: d.clone() });
    const orderRes = await this.#signedPost(
      dir.newOrder.clone(),
      JSON.stringify({ identifiers: identifiers }),
      account.privateKeyPem.clone(),
      account.accountUrl.clone(),
      "application/json",
      __acmeCloneSig(signal),
    );
    if (orderRes.status < 200 || orderRes.status >= 300) {
      throw this.#problemError("ACME newOrder failed", orderRes);
    }
    let order: __AcmeOrderObj;
    try {
      order = JSON.parse<__AcmeOrderObj>(orderRes.body);
    } catch (e) {
      throw new AcmeError("invalid ACME order JSON: " + e.message);
    }
    const orderUrl =
      orderRes.location.length > 0 ? orderRes.location : dir.newOrder.clone();
    this.#validateEndpointUrl(orderUrl, "order Location");
    this.#validateEndpointUrl(order.finalize, "order finalize");
    for (const aUrl of order.authorizations) {
      this.#validateEndpointUrl(aUrl, "authorization");
    }

    for (const authzUrl of order.authorizations) {
      const authzRes = await this.#signedPost(
        authzUrl.clone(),
        null,
        account.privateKeyPem.clone(),
        account.accountUrl.clone(),
        "application/json",
        __acmeCloneSig(signal),
      );
      if (authzRes.status < 200 || authzRes.status >= 300) {
        throw this.#problemError("ACME authorization fetch failed", authzRes);
      }
      let authz: __AcmeAuthzObj;
      try {
        authz = JSON.parse<__AcmeAuthzObj>(authzRes.body);
      } catch (e) {
        throw new AcmeError("invalid ACME authorization JSON: " + e.message);
      }
      if (authz.status === "valid") continue;

      let chosen: __AcmeChallengeObj | null = null;
      for (const ch of authz.challenges) {
        if (ch.type === challengeType) {
          chosen = {
            type: ch.type.clone(),
            url: ch.url.clone(),
            token: ch.token.clone(),
          };
          break;
        }
      }
      if (chosen === null) {
        throw new AcmeError(
          "ACME server did not offer " +
            challengeType +
            " challenge for " +
            authz.identifier.value,
        );
      }
      const token = chosen.token.clone();
      if (!__acmeValidToken(token)) {
        throw new AcmeError("ACME server returned invalid challenge token");
      }
      const keyAuth = token + "." + thumbprint;
      const domainName = authz.identifier.value.clone();

      if (challengeType === "http-01") {
        onHttp01(token.clone(), keyAuth);
      } else {
        const alpnCert = __acmeBuildTlsAlpn01CertPem(
          domainName.clone(),
          token.clone(),
          thumbprint.clone(),
        );
        const alpnErr = await onTlsAlpn01(
          domainName.clone(),
          alpnCert.certPem,
          alpnCert.keyPem,
        );
        if (alpnErr !== null) {
          throw new AcmeError(alpnErr);
        }
      }

      try {
        const trigRes = await this.#signedPost(
          chosen.url.clone(),
          "{}",
          account.privateKeyPem.clone(),
          account.accountUrl.clone(),
          "application/json",
          __acmeCloneSig(signal),
        );
        if (trigRes.status < 200 || trigRes.status >= 300) {
          throw this.#problemError("ACME challenge trigger failed", trigRes);
        }

        let validated = false;
        for (let poll: i64 = 0; poll < this.#maxPollAttempts; poll++) {
          const checkRes = await this.#signedPost(
            authzUrl.clone(),
            null,
            account.privateKeyPem.clone(),
            account.accountUrl.clone(),
            "application/json",
            __acmeCloneSig(signal),
          );
          if (checkRes.status < 200 || checkRes.status >= 300) {
            throw this.#problemError(
              "ACME authorization poll failed",
              checkRes,
            );
          }
          let polled: __AcmeAuthzObj;
          try {
            polled = JSON.parse<__AcmeAuthzObj>(checkRes.body);
          } catch (e) {
            throw new AcmeError(
              "invalid ACME authorization poll JSON: " + e.message,
            );
          }
          if (polled.status === "valid") {
            validated = true;
            break;
          }
          if (polled.status === "invalid" || polled.status === "revoked") {
            let reason = polled.status;
            for (const c of polled.challenges) {
              if (
                c.type === challengeType &&
                c.error !== null &&
                c.error !== undefined
              ) {
                reason = c.error.detail ?? c.error.type ?? reason;
              }
            }
            throw new AcmeError(
              "ACME authorization failed for " + domainName + ": " + reason,
            );
          }
          await this.#sleepAbortable(
            this.#pollIntervalMs,
            __acmeCloneSig(signal),
          );
        }
        if (!validated) {
          throw new AcmeError("ACME authorization timed out for " + domainName);
        }
      } finally {
        if (challengeType === "http-01") {
          clearHttp01(token.clone());
        } else {
          clearTlsAlpn01();
        }
      }
    }

    const domainKeyPem = __acmeGenerateP256KeyPem();
    const csrDer = __acmeBuildCsrDer(domains, domainKeyPem);
    const finRes = await this.#signedPost(
      order.finalize.clone(),
      JSON.stringify({ csr: __acmeB64Url(csrDer) }),
      account.privateKeyPem.clone(),
      account.accountUrl.clone(),
      "application/json",
      __acmeCloneSig(signal),
    );
    if (finRes.status < 200 || finRes.status >= 300) {
      throw this.#problemError("ACME order finalization failed", finRes);
    }

    let certUrl = "";
    try {
      const finOrder = JSON.parse<__AcmeOrderObj>(finRes.body);
      if (
        finOrder.status === "valid" &&
        finOrder.certificate !== null &&
        finOrder.certificate !== undefined
      ) {
        certUrl = finOrder.certificate;
      }
    } catch (_e) {}

    if (certUrl.length === 0) {
      for (let poll: i64 = 0; poll < this.#maxPollAttempts; poll++) {
        const pollRes = await this.#signedPost(
          orderUrl.clone(),
          null,
          account.privateKeyPem.clone(),
          account.accountUrl.clone(),
          "application/json",
          __acmeCloneSig(signal),
        );
        if (pollRes.status < 200 || pollRes.status >= 300) {
          throw this.#problemError("ACME order poll failed", pollRes);
        }
        let polledOrder: __AcmeOrderObj;
        try {
          polledOrder = JSON.parse<__AcmeOrderObj>(pollRes.body);
        } catch (e) {
          throw new AcmeError("invalid ACME order poll JSON: " + e.message);
        }
        if (
          polledOrder.status === "valid" &&
          polledOrder.certificate !== null &&
          polledOrder.certificate !== undefined &&
          polledOrder.certificate.length > 0
        ) {
          certUrl = polledOrder.certificate;
          break;
        }
        if (polledOrder.status === "invalid") {
          const detail =
            polledOrder.error !== null && polledOrder.error !== undefined
              ? (polledOrder.error.detail ??
                polledOrder.error.type ??
                "invalid")
              : "invalid";
          throw new AcmeError("ACME order became invalid: " + detail);
        }
        await this.#sleepAbortable(
          this.#pollIntervalMs,
          __acmeCloneSig(signal),
        );
      }
    }

    if (certUrl.length === 0) {
      throw new AcmeError("ACME order timed out waiting for certificate URL");
    }

    const certRes = await this.#signedPost(
      certUrl,
      null,
      account.privateKeyPem.clone(),
      account.accountUrl.clone(),
      "application/pem-certificate-chain",
      __acmeCloneSig(signal),
    );
    if (certRes.status < 200 || certRes.status >= 300) {
      throw this.#problemError("ACME certificate download failed", certRes);
    }
    const certPem = certRes.body;
    const expiresAt = __acmeParseCertExpiryMs(certPem);
    const certKey = __acmeCertStoreKey(this.#directoryUrl, domains);
    const record: AcmeCertRecord = {
      certPem: certPem,
      keyPem: domainKeyPem,
      domains: domains.clone(),
      expiresAt: expiresAt,
      issuedAt: Date.now(),
    };
    const saveErr = await this.#store.setCertificate(certKey, {
      certPem: record.certPem.clone(),
      keyPem: record.keyPem.clone(),
      domains: record.domains.clone(),
      expiresAt: record.expiresAt,
      issuedAt: record.issuedAt,
    });
    if (saveErr instanceof Error) {
      throw new AcmeError(
        "ACME store error saving certificate: " + saveErr.message,
      );
    }
    return record;
  }
}

function __acmeCertStoreKey(
  directoryUrl: Ref<string>,
  domains: Ref<string[]>,
): string {
  let sorted = domains.clone();
  sorted.sort();
  return directoryUrl + "|" + sorted.join(",");
}

// Process-wide registry of active ACME manager statuses for acmeHealthCheck() / acmeStatus().
type __AcmeRegistryEntry = {
  id: i64;
  status: AcmeStatus;
};

const __acmeRegistry = new Lock<{
  nextId: i64;
  entries: __AcmeRegistryEntry[];
}>({ nextId: 1, entries: [] });

function __acmeRegisterStatus(initial: AcmeStatus): i64 {
  return __acmeRegistry.update((reg): i64 => {
    const id = reg.nextId;
    reg.nextId = id + 1;
    reg.entries.push({ id: id, status: initial });
    return id;
  });
}

function __acmeUpdateRegistryStatus(id: i64, status: AcmeStatus): void {
  if (id <= 0) return;
  __acmeRegistry.update((reg) => {
    for (let i: usize = 0; i < reg.entries.length; i++) {
      if (reg.entries[i].id === id) {
        reg.entries[i] = { id: id, status: status };
        return;
      }
    }
  });
}

function __acmeUnregisterStatus(id: i64): void {
  __acmeRegistry.update((reg) => {
    for (let i: i64 = (reg.entries.length as i64) - 1; i >= 0; i--) {
      if (reg.entries[i as usize].id === id) reg.entries.splice(i, 1);
    }
  });
}

function __acmeCloneStatus(s: Ref<AcmeStatus>): AcmeStatus {
  return {
    ok: s.ok,
    domains: s.domains.clone(),
    expiresAt: s.expiresAt,
    lastRenewedAt: s.lastRenewedAt,
    lastError: s.lastError !== null ? s.lastError.clone() : null,
    renewals: s.renewals,
    failures: s.failures,
  };
}

function __acmeGlobalStatus(): AcmeStatus | null {
  return __acmeRegistry.update((reg): AcmeStatus | null => {
    if (reg.entries.length === 0) return null;
    const idx = reg.entries.length - 1;
    return __acmeCloneStatus(reg.entries[idx].status);
  });
}

function __acmeAllHealthy(): boolean {
  return __acmeRegistry.update((reg): boolean => {
    if (reg.entries.length === 0) return true;
    for (const entry of reg.entries) {
      if (!entry.status.ok) return false;
    }
    return true;
  });
}

type __AcmeSharedStatus = shared<{
  lock: Lock<AcmeStatus>;
  registryId: Atomic<i64>;
}>;

function __acmeHealthCheckFor(
  name?: string,
  manager?: __AcmeManager,
): {
  name: string;
  run: () => Promise<boolean>;
  timeout?: i64;
  live?: boolean;
} {
  const checkName = name ?? "acme";
  if (manager !== null && manager !== undefined) {
    const st = manager.__sharedStatus();
    return {
      name: checkName,
      run: async (): Promise<boolean> => st.lock.update((s) => s.ok),
      timeout: 1000,
      live: false,
    };
  }
  return {
    name: checkName,
    run: async (): Promise<boolean> => __acmeAllHealthy(),
    timeout: 1000,
    live: false,
  };
}

type __AcmeManagerInner = {
  options: AcmeOptions;
  store: Dyn<AcmeStore>;
  tokens: Lock<Map<string, string>>;
  status: __AcmeSharedStatus;
  challengeServer: Lock<{ value: HttpServer | null }>;
  alpnStopper: Lock<{ value: AbortController | null }>;
};

// Manages HTTP-01 and TLS-ALPN-01 challenge responders, certificate storage, renewal loop with
// exponential backoff, live TLS reload, and health status reporting.
class __AcmeManager {
  #inner: shared<__AcmeManagerInner>;

  constructor(
    options: AcmeOptions,
    inner?: shared<__AcmeManagerInner>,
  ) throws TypeError {
    let resolvedInner: shared<__AcmeManagerInner>;
    if (inner !== null && inner !== undefined) {
      resolvedInner = inner;
    } else {
      __acmeValidateOptions(options);
      let store: Dyn<AcmeStore>;
      if (options.store !== null && options.store !== undefined) {
        store = options.store.cloneStore();
      } else if (
        options.storageDir !== null &&
        options.storageDir !== undefined &&
        options.storageDir.length > 0
      ) {
        store = new __FileAcmeStore(options.storageDir);
      } else {
        store = new __MemoryAcmeStore();
      }
      const initialStatus: AcmeStatus = {
        ok: false,
        domains: options.domains.clone(),
        expiresAt: 0,
        lastRenewedAt: 0,
        lastError: null,
        renewals: 0,
        failures: 0,
      };
      const regId = __acmeRegisterStatus(__acmeCloneStatus(initialStatus));
      const sharedStatus: __AcmeSharedStatus = shared({
        lock: new Lock<AcmeStatus>(initialStatus),
        registryId: new Atomic<i64>(regId),
      });
      resolvedInner = shared({
        options: options,
        store: store,
        tokens: new Lock<Map<string, string>>(new Map()),
        status: sharedStatus,
        challengeServer: new Lock<{ value: HttpServer | null }>({
          value: null,
        }),
        alpnStopper: new Lock<{ value: AbortController | null }>({
          value: null,
        }),
      });
    }
    this.#inner = resolvedInner;
  }

  clone(): __AcmeManager {
    try {
      return new __AcmeManager(
        { domains: ["localhost"], directory: "http://127.0.0.1" },
        this.#inner.clone(),
      );
    } catch (_e) {
      unreachable();
    }
  }

  __sharedStatus(): __AcmeSharedStatus {
    return this.#inner.status.clone();
  }

  status(): AcmeStatus {
    return this.#inner.status.lock.update((s) => __acmeCloneStatus(s));
  }

  healthCheck(name?: string): {
    name: string;
    run: () => Promise<boolean>;
    timeout?: i64;
    live?: boolean;
  } {
    const checkName = name ?? "acme";
    const st = this.#inner.status.clone();
    return {
      name: checkName,
      run: async (): Promise<boolean> => st.lock.update((s) => s.ok),
      timeout: 1000,
      live: false,
    };
  }

  handleHttpChallenge(req: Ref<Request>): Response | null {
    if (req.method !== "GET") return null;
    const prefix = "/.well-known/acme-challenge/";
    const target = req.url;
    let path = target;
    const schemeIdx = target.indexOf("://");
    if (schemeIdx >= 0) {
      const slash = target.indexOf("/", schemeIdx + 3);
      path = slash >= 0 ? target.slice(slash) : "/";
    }
    const q = path.indexOf("?");
    if (q >= 0) path = path.slice(0, q);
    if (!path.startsWith(prefix)) return null;
    const token = path.slice(prefix.length as i64);
    if (!__acmeValidToken(token)) {
      return new Response("invalid token", { status: 400 });
    }
    const keyAuth = this.#inner.tokens.update((m): string | null => {
      const found = m.get(token);
      return found !== undefined ? found.clone() : null;
    });
    if (keyAuth === null) return new Response("not found", { status: 404 });
    let res = new Response(keyAuth, { status: 200 });
    res.headers.set("content-type", "text/plain");
    res.headers.set("cache-control", "no-store");
    return res;
  }

  async startHttpChallengeServer(
    host: string,
    port: i64,
    stop: AbortSignal,
  ): Promise<i64> throws IoError {
    const inner = this.#inner.clone();
    const srv = await __servePlain(
      {
        hostname: host,
        port: port,
        signal: stop,
      },
      async (req: Request): Promise<Response> => {
        if (req.method !== "GET") {
          return new Response("method not allowed", { status: 405 });
        }
        const prefix = "/.well-known/acme-challenge/";
        let path = req.url;
        const schemeIdx = path.indexOf("://");
        if (schemeIdx >= 0) {
          const slash = path.indexOf("/", schemeIdx + 3);
          path = slash >= 0 ? path.slice(slash) : "/";
        }
        const q = path.indexOf("?");
        if (q >= 0) path = path.slice(0, q);
        if (!path.startsWith(prefix)) {
          return new Response("not found", { status: 404 });
        }
        const token = path.slice(prefix.length as i64);
        if (!__acmeValidToken(token)) {
          return new Response("invalid token", { status: 400 });
        }
        const keyAuth = inner.tokens.update((m): string | null => {
          const found = m.get(token);
          return found !== undefined ? found.clone() : null;
        });
        if (keyAuth === null) return new Response("not found", { status: 404 });
        let res = new Response(keyAuth, { status: 200 });
        res.headers.set("content-type", "text/plain");
        res.headers.set("cache-control", "no-store");
        return res;
      },
    );
    const boundPort = srv.port;
    this.#inner.challengeServer.update((slot) => {
      slot.value = srv;
    });
    return boundPort;
  }

  stop(): void {
    const regId = this.#inner.status.registryId.exchange(0);
    if (regId > 0) __acmeUnregisterStatus(regId);
    this.#inner.challengeServer.update((slot) => {
      if (slot.value !== null) {
        slot.value.stop();
        slot.value = null;
      }
    });
    this.#inner.alpnStopper.update((slot) => {
      if (slot.value !== null) {
        slot.value.abort();
        slot.value = null;
      }
    });
  }

  async ensureCertificate(
    signal?: AbortSignal,
    listeners?: TlsListener[],
  ): Promise<AcmeCertRecord> throws AcmeError {
    const dirUrl = __acmeResolveDirectory(this.#inner.options.directory);
    const certKey = __acmeCertStoreKey(dirUrl, this.#inner.options.domains);
    const renewBeforeMs =
      this.#inner.options.renewBeforeMs ?? __ACME_DEFAULT_RENEW_BEFORE_MS;
    const cached = await this.#inner.store.getCertificate(certKey);
    if (cached instanceof Error) {
      throw new AcmeError(
        "ACME store error reading certificate: " + cached.message,
      );
    }
    if (
      cached !== null &&
      cached.certPem.length > 0 &&
      cached.keyPem.length > 0 &&
      cached.expiresAt - Date.now() > renewBeforeMs
    ) {
      this.#recordSuccess(cached.expiresAt, false);
      return cached;
    }
    return await this.renewNow(signal, listeners);
  }

  async renewNow(
    signal?: AbortSignal,
    listeners?: TlsListener[],
  ): Promise<AcmeCertRecord> throws AcmeError {
    let client: __AcmeClient;
    try {
      client = new __AcmeClient(
        {
          domains: this.#inner.options.domains.clone(),
          email: this.#inner.options.email,
          directory: this.#inner.options.directory,
          termsOfServiceAgreed: this.#inner.options.termsOfServiceAgreed,
          challenge: this.#inner.options.challenge,
          storageDir: this.#inner.options.storageDir,
          ca: this.#inner.options.ca,
          insecure: this.#inner.options.insecure,
          pollIntervalMs: this.#inner.options.pollIntervalMs,
          maxPollAttempts: this.#inner.options.maxPollAttempts,
        },
        this.#inner.store.cloneStore(),
      );
    } catch (e) {
      this.#recordFailure(e.message);
      throw new AcmeError(e.message);
    }
    const challengeType: AcmeChallengeType =
      this.#inner.options.challenge ?? "http-01";
    const inner = this.#inner.clone();
    const alpnPort = this.#inner.options.tlsAlpnChallengePort;
    const alpnHost = this.#inner.options.tlsAlpnChallengeHost ?? "0.0.0.0";
    const alpnInner = this.#inner.clone();
    const clearInner = this.#inner.clone();
    let alpnListeners: TlsListener[] = [];
    let clearListeners: TlsListener[] = [];
    if (listeners !== null && listeners !== undefined) {
      for (const l of listeners) {
        alpnListeners.push(l.clone());
        clearListeners.push(l.clone());
      }
    }
    let prevCertPem = "";
    let prevKeyPem = "";
    if (
      challengeType === "tls-alpn-01" &&
      (alpnPort === null || alpnPort === undefined) &&
      alpnListeners.length > 0
    ) {
      const dirUrl = __acmeResolveDirectory(this.#inner.options.directory);
      const certKey = __acmeCertStoreKey(dirUrl, this.#inner.options.domains);
      const existing = await this.#inner.store.getCertificate(certKey);
      if (existing !== null && !(existing instanceof Error)) {
        prevCertPem = existing.certPem;
        prevKeyPem = existing.keyPem;
      }
    }
    const alpnSwapped = shared({ flag: new Atomic<i64>(0) });
    const alpnSwappedClear = alpnSwapped.clone();
    const innerClear = inner.clone();

    try {
      const record = await client.obtainCertificate(
        this.#inner.options.domains,
        challengeType,
        (token: string, keyAuth: string) => {
          inner.tokens.update((m) => {
            m.set(token, keyAuth);
          });
        },
        (token: string) => {
          innerClear.tokens.update((m) => {
            m.delete(token);
          });
        },
        async (
          _domain: string,
          certPem: string,
          keyPem: string,
        ): Promise<string | null> => {
          if (alpnPort !== null && alpnPort !== undefined) {
            const stopper = new AbortController();
            const sig = stopper.signal.clone();
            alpnInner.alpnStopper.update((slot) => {
              if (slot.value !== null) slot.value.abort();
              slot.value = stopper;
            });
            try {
              const tl = await __tlsListen(
                alpnHost.clone(),
                alpnPort,
                certPem,
                keyPem,
              );
              spawn(__acmeRunAlpnAccept(tl, sig));
            } catch (e) {
              alpnInner.alpnStopper.update((slot) => {
                if (slot.value !== null) {
                  slot.value.abort();
                  slot.value = null;
                }
              });
              return (
                "failed to bind TLS-ALPN-01 challenge listener on " +
                alpnHost +
                ":" +
                String(alpnPort) +
                ": " +
                e.message
              );
            }
          } else if (alpnListeners.length > 0) {
            for (const l of alpnListeners) {
              try {
                l.reload(certPem.clone(), keyPem.clone());
              } catch (e) {
                return (
                  "failed to load TLS-ALPN-01 validation certificate: " +
                  e.message
                );
              }
            }
            alpnSwapped.flag.store(1);
          }
          return null;
        },
        () => {
          clearInner.alpnStopper.update((slot) => {
            if (slot.value !== null) {
              slot.value.abort();
              slot.value = null;
            }
          });
          if (
            alpnSwappedClear.flag.exchange(0) === 1 &&
            prevCertPem.length > 0 &&
            prevKeyPem.length > 0
          ) {
            for (const l of clearListeners) {
              try {
                l.reload(prevCertPem.clone(), prevKeyPem.clone());
              } catch (_e) {}
            }
          }
        },
        signal,
      );
      if (listeners !== null && listeners !== undefined) {
        for (const l of listeners) {
          try {
            l.reload(record.certPem.clone(), record.keyPem.clone());
          } catch (e) {
            throw new AcmeError(
              "failed to reload TLS listener with renewed certificate: " +
                e.message,
            );
          }
        }
      }
      this.#recordSuccess(record.expiresAt, true);
      return record;
    } catch (e) {
      this.#recordFailure(e.message);
      throw new AcmeError(e.message);
    }
  }

  #recordSuccess(expiresAt: i64, incremented: boolean): void {
    const now = Date.now();
    const updated = this.#inner.status.lock.update((s): AcmeStatus => {
      s.ok = true;
      s.expiresAt = expiresAt;
      if (incremented) {
        s.lastRenewedAt = now;
        s.renewals = s.renewals + 1;
      } else if (s.lastRenewedAt === 0) {
        s.lastRenewedAt = now;
      }
      s.lastError = null;
      return __acmeCloneStatus(s);
    });
    __acmeUpdateRegistryStatus(
      this.#inner.status.registryId.load(),
      __acmeCloneStatus(updated),
    );
    this.#inner.options.onStatus?.(updated);
  }

  #recordFailure(message: string): void {
    const updated = this.#inner.status.lock.update((s): AcmeStatus => {
      s.ok = false;
      s.lastError = message.clone();
      s.failures = s.failures + 1;
      return __acmeCloneStatus(s);
    });
    __acmeUpdateRegistryStatus(
      this.#inner.status.registryId.load(),
      __acmeCloneStatus(updated),
    );
    this.#inner.options.onStatus?.(updated);
  }

  async startRenewalLoop(
    listeners: TlsListener[],
    stop: AbortSignal,
  ): Promise<void> {
    const renewBeforeMs =
      this.#inner.options.renewBeforeMs ?? __ACME_DEFAULT_RENEW_BEFORE_MS;
    const checkIntervalMs =
      this.#inner.options.checkIntervalMs ?? __ACME_DEFAULT_CHECK_INTERVAL_MS;
    const retryBaseMs =
      this.#inner.options.retryBaseMs ?? __ACME_DEFAULT_RETRY_BASE_MS;
    const retryMaxMs =
      this.#inner.options.retryMaxMs ?? __ACME_DEFAULT_RETRY_MAX_MS;
    spawn(
      __acmeRenewalTask(
        this.clone(),
        listeners,
        renewBeforeMs,
        checkIntervalMs,
        retryBaseMs,
        retryMaxMs,
        stop,
      ),
    );
  }
}

async function __acmeRunAlpnAccept(
  listener: TlsListener,
  stop: AbortSignal,
): Promise<void> {
  while (!stop.aborted) {
    let conn: TcpStream;
    try {
      conn = await listener.accept(stop.clone());
    } catch (_e) {
      break;
    }
    spawn(__acmeFinishAlpnHandshake(conn, stop.clone()));
  }
}

async function __acmeFinishAlpnHandshake(
  conn: TcpStream,
  stop: AbortSignal,
): Promise<void> {
  try {
    await conn.read(16, stop);
  } catch (_e) {}
}

async function __acmeRenewalTask(
  manager: __AcmeManager,
  listeners: TlsListener[],
  renewBeforeMs: i64,
  checkIntervalMs: i64,
  retryBaseMs: i64,
  retryMaxMs: i64,
  stop: AbortSignal,
): Promise<void> {
  let consecutiveFailures: i64 = 0;
  while (!stop.aborted) {
    let waitMs = checkIntervalMs;
    if (consecutiveFailures > 0) {
      let backoff = retryBaseMs;
      let shift: i64 = 1;
      while (shift < consecutiveFailures && backoff < retryMaxMs) {
        backoff = backoff * 2;
        shift++;
      }
      if (backoff > retryMaxMs) backoff = retryMaxMs;
      waitMs = backoff;
    }
    if (waitMs < 1) waitMs = 1;
    try {
      await sleep(waitMs, stop.clone());
    } catch (_e) {
      break;
    }
    if (stop.aborted) break;
    const st = manager.status();
    const needsRenew =
      consecutiveFailures > 0 ||
      !st.ok ||
      st.expiresAt === 0 ||
      st.expiresAt - Date.now() <= renewBeforeMs;
    if (!needsRenew) continue;
    try {
      let copy: TlsListener[] = [];
      for (const l of listeners) copy.push(l.clone());
      await manager.renewNow(stop.clone(), copy);
      consecutiveFailures = 0;
    } catch (_e) {
      consecutiveFailures++;
    }
  }
  manager.stop();
}

// Handle passed between serve() and the ACME subsystem.
type __AcmeHandle = {
  manager: __AcmeManager;
  certPem: string;
  keyPem: string;
};

async function __acmePrepare(
  options: AcmeOptions,
  stop: AbortSignal,
): Promise<__AcmeHandle> throws IoError {
  const challengePort = options.httpChallengePort;
  const challengeHost = options.httpChallengeHost ?? "0.0.0.0";
  let manager: __AcmeManager;
  try {
    manager = new __AcmeManager(options);
  } catch (e) {
    throw new IoError("TypeError: " + e.message);
  }
  if (challengePort !== null && challengePort !== undefined) {
    await manager.startHttpChallengeServer(
      challengeHost,
      challengePort,
      stop.clone(),
    );
  }
  try {
    const cert = await manager.ensureCertificate(stop.clone());
    return {
      manager: manager,
      certPem: cert.certPem,
      keyPem: cert.keyPem,
    };
  } catch (e) {
    manager.stop();
    throw new IoError("ACME certificate acquisition failed: " + e.message);
  }
}

function __acmeCertPem(handle: Ref<__AcmeHandle>): string {
  return handle.certPem.clone();
}

function __acmeKeyPem(handle: Ref<__AcmeHandle>): string {
  return handle.keyPem.clone();
}

function __acmeChallengeResponse(
  handle: Ref<__AcmeHandle>,
  req: Ref<Request>,
): Response | null {
  return handle.manager.handleHttpChallenge(req);
}

async function __acmeStartRenewal(
  handle: __AcmeHandle,
  listeners: TlsListener[],
  _ca: string,
  _clientAuthMode: string,
  stop: AbortSignal,
): Promise<void> {
  await handle.manager.startRenewalLoop(listeners, stop);
}

function __acmeCloneHandle(handle: Ref<__AcmeHandle>): __AcmeHandle {
  return {
    manager: handle.manager.clone(),
    certPem: handle.certPem.clone(),
    keyPem: handle.keyPem.clone(),
  };
}

function __acmeHandleStatus(handle: Ref<__AcmeHandle>): AcmeStatus {
  return handle.manager.status();
}

function __acmeStopHandle(handle: Ref<__AcmeHandle>): void {
  handle.manager.stop();
}
