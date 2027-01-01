import { randomUUID, sha256 } from "crypto";
import { hostname } from "os";
import { readFileSync } from "std:fs";

declare function fsh_rt_crypto_sign(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_verify(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  sig: Ptr<u8>,
  sigLength: i64,
): i64;
declare function fsh_rt_crypto_missing(): Ptr<u8>;

// The account AUTH signs in as.
export type SmtpAuth = { user: string; pass: string };
// ca is PEM certificates trusted in place of the system's; servername the name the certificate
// must be for, when it isn't host.
export type SmtpTlsOptions = { ca?: string; servername?: string };

// RFC 6376 / RFC 8463 DKIM signing algorithms and canonicalization modes.
export type DkimAlgorithm = "rsa-sha256" | "ed25519-sha256";
export type DkimCanonicalization =
  "relaxed/relaxed" | "simple/simple" | "relaxed/simple" | "simple/relaxed";

// DKIM signing configuration for outgoing messages. Both Nodemailer's domainName/keySelector and
// the shorter domain/selector aliases are accepted.
export type DkimOptions = {
  domainName?: string;
  domain?: string;
  keySelector?: string;
  selector?: string;
  privateKey: string;
  algorithm?: DkimAlgorithm;
  headers?: string[];
  canonicalization?: DkimCanonicalization;
  timestamp?: i64;
};

// As Nodemailer's SMTP transport takes them. secure is TLS from the start, as port 465 speaks;
// otherwise a server offering STARTTLS is upgraded, unless ignoreTLS, and requireTLS fails on one
// that doesn't. port is 465 when secure and 587 otherwise; name is what EHLO gives, the host's name
// by default. pool reuses authenticated connections across sendMail calls up to maxConnections and
// maxMessages per connection; rateLimit caps messages per rateDelta milliseconds.
export type TransportOptions = {
  host?: string;
  port?: i64;
  secure?: boolean;
  requireTLS?: boolean;
  ignoreTLS?: boolean;
  auth?: SmtpAuth;
  tls?: SmtpTlsOptions;
  name?: string;
  dkim?: DkimOptions;
  pool?: boolean;
  maxConnections?: i64;
  maxMessages?: i64;
  rateDelta?: i64;
  rateLimit?: i64;
};

export type SmtpOptions = TransportOptions;

export type Envelope = { from: string; to: string[] };

// accepted and rejected are the envelope's recipients the server took and refused; response is its
// reply to the message's end.
export type SentMessageInfo = {
  messageId: string;
  envelope: Envelope;
  accepted: string[];
  rejected: string[];
  response: string;
};

// A refused send, with Nodemailer's codes: EAUTH, EENVELOPE, ETLS, EMESSAGE, EPROTOCOL or
// ECONNECTION. responseCode and response are the server's reply, and command the command it
// answered, when there was one.
export class SmtpError extends Error {
  code: string;
  responseCode: i64 = 0;
  response: string = "";
  command: string = "";

  constructor(code: string, message: string) {
    super(message);
    this.name = "SmtpError";
    this.code = code;
  }
}

type Reply = { code: i64; text: string };

// One connection, holding what it read past the last reply.
class Session {
  stream: TcpStream;
  buffer: u8[] = [];

  constructor(stream: TcpStream) {
    this.stream = stream;
  }

  async reply(
    this: Mut<this>,
  ): Promise<Reply> throws SmtpError | IoError | AbortError {
    let lines: string[] = [];
    while (true) {
      const end = lineEnd(this.buffer);
      if (end >= 0) {
        const line = new TextDecoder().decode(this.buffer.slice(0, end));
        this.buffer = this.buffer.splice(end + 2);
        lines.push(line);
        // A reply's last line has a space or nothing after its code; the others have a hyphen.
        if (line.length < 4 || line[3] !== "-") {
          const code = /^[0-9]{3}$/.test(line.slice(0, 3))
            ? (parseInt(line.slice(0, 3)) ?? 0)
            : 0;
          if (code === 0)
            throw new SmtpError(
              "EPROTOCOL",
              "the SMTP server sent a reply this client can't read: " + line,
            );
          return { code: code, text: lines.join("\n") };
        }
        continue;
      }
      const got = await this.stream.read(65536);
      if (got.length === 0)
        throw new SmtpError(
          "ECONNECTION",
          "the SMTP server closed the connection",
        );
      for (const b of got) this.buffer.push(b);
    }
  }

  // Sends a command and reads its reply, throwing unless its code is ok.
  async command(
    this: Mut<this>,
    line: string,
    ok: i64,
    code: string,
    shown: string,
  ): Promise<Reply> throws SmtpError | IoError | AbortError {
    await this.stream.write(new TextEncoder().encode(line + "\r\n"));
    const reply = await this.reply();
    if (reply.code !== ok) throw refused(code, shown, reply);
    return reply;
  }
}

function refused(code: string, command: string, reply: Ref<Reply>): SmtpError {
  let e = new SmtpError(
    code,
    "the SMTP server refused " + command + ": " + reply.text,
  );
  e.responseCode = reply.code;
  e.response = reply.text.clone();
  e.command = command.clone();
  return e;
}

// Where the buffer's first line ends, at its CR, or -1 when its CR LF hasn't come yet.
function lineEnd(b: Ref<u8[]>): i64 {
  for (let i: i64 = 0; i + 1 < (b.length as i64); i++)
    if (b[i as usize] === 13 && b[(i + 1) as usize] === 10) return i;
  return -1;
}

// The extensions an EHLO reply lists, each as its keyword in upper case then its parameters.
function extensions(reply: Ref<Reply>): string[] {
  let out: string[] = [];
  const lines = reply.text.split("\n");
  for (let i: usize = 1; i < lines.length; i++)
    out.push(lines[i].slice(4).toUpperCase());
  return out;
}

function offers(exts: Ref<string[]>, keyword: string): boolean {
  for (const e of exts)
    if (e === keyword || e.startsWith(keyword + " ")) return true;
  return false;
}

function authMechanisms(exts: Ref<string[]>): string[] {
  for (const e of exts)
    if (e.startsWith("AUTH ") || e.startsWith("AUTH="))
      return e.slice(5).split(" ");
  return [];
}

type DkimConfig = {
  domain: string;
  selector: string;
  privateKey: string;
  algorithm: DkimAlgorithm;
  headers: string[];
  hasCustomHeaders: boolean;
  canonicalization: DkimCanonicalization;
  hasTimestamp: boolean;
  timestamp: i64;
};

type HeaderField = {
  name: string;
  lowerName: string;
  raw: string;
};

type Config = {
  host: string;
  port: i64;
  secure: boolean;
  requireTLS: boolean;
  ignoreTLS: boolean;
  user: string;
  pass: string;
  authed: boolean;
  ca: string;
  servername: string;
  name: string;
  dkim: DkimConfig | null;
  pool: boolean;
  maxConnections: i64;
  maxMessages: i64;
  rateDelta: i64;
  rateLimit: i64;
};

type PooledConn = {
  stream: TcpStream;
  buffer: u8[];
  messagesSent: i64;
};

type PoolState = {
  idle: PooledConn[];
  inUse: i64;
  closed: boolean;
  sentAt: i64[];
};

const DEFAULT_DKIM_HEADERS: string[] = [
  "from",
  "to",
  "cc",
  "reply-to",
  "subject",
  "date",
  "message-id",
  "mime-version",
  "content-type",
  "content-transfer-encoding",
];

function smtpBytesOrOne(b: Ref<u8[]>): u8[] {
  return b.length === 0 ? [0 as u8] : b.clone();
}

function smtpCryptoMissing(): string {
  return unsafe { fromCString(fsh_rt_crypto_missing()) };
}

function isValidDkimLabel(s: string): boolean {
  if (
    s.length === 0 ||
    s.startsWith(".") ||
    s.endsWith(".") ||
    s.includes("..")
  )
    return false;
  for (const b of new TextEncoder().encode(s)) {
    const ok =
      (b >= 48 && b <= 57) ||
      (b >= 65 && b <= 90) ||
      (b >= 97 && b <= 122) ||
      b === 45 ||
      b === 46 ||
      b === 95;
    if (!ok) return false;
  }
  return true;
}

function isValidDkimHeaderName(s: string): boolean {
  if (s.length === 0) return false;
  for (const b of new TextEncoder().encode(s)) {
    if (b < 33 || b > 126 || b === 58 || b === 59) return false;
  }
  return true;
}

function validateDkimOptions(
  options: Ref<DkimOptions>,
): DkimConfig throws TypeError {
  const rawDomain =
    options.domainName !== undefined
      ? options.domainName
      : options.domain !== undefined
        ? options.domain
        : "";
  const domain = oneLine("dkim domain", rawDomain).trim();
  if (domain.length === 0)
    throw new TypeError("DKIM options need domainName or domain");
  if (!isValidDkimLabel(domain))
    throw new TypeError(
      "DKIM domain '" + domain + "' contains invalid label characters",
    );
  const rawSelector =
    options.keySelector !== undefined
      ? options.keySelector
      : options.selector !== undefined
        ? options.selector
        : "";
  const selector = oneLine("dkim selector", rawSelector).trim();
  if (selector.length === 0)
    throw new TypeError("DKIM options need keySelector or selector");
  if (!isValidDkimLabel(selector))
    throw new TypeError(
      "DKIM selector '" + selector + "' contains invalid label characters",
    );
  if (options.privateKey.trim().length === 0)
    throw new TypeError("DKIM options need a PEM privateKey");
  const algorithm: DkimAlgorithm = options.algorithm ?? "rsa-sha256";
  const canonicalization: DkimCanonicalization =
    options.canonicalization ?? "relaxed/relaxed";
  let headers: string[] = [];
  let hasCustomHeaders = false;
  if (options.headers !== undefined) {
    hasCustomHeaders = true;
    for (const h of options.headers) {
      const cleaned = oneLine("dkim header", h).trim().toLowerCase();
      if (!isValidDkimHeaderName(cleaned))
        throw new TypeError(
          "DKIM header name '" + h + "' contains invalid characters",
        );
      headers.push(cleaned);
    }
  }
  const hasTimestamp = options.timestamp !== undefined;
  const timestamp = options.timestamp ?? 0;
  if (hasTimestamp && timestamp < 0)
    throw new TypeError(
      "DKIM timestamp must be non-negative, not " + String(timestamp),
    );
  return {
    domain: domain,
    selector: selector,
    privateKey: options.privateKey.clone(),
    algorithm: algorithm,
    headers: headers,
    hasCustomHeaders: hasCustomHeaders,
    canonicalization: canonicalization,
    hasTimestamp: hasTimestamp,
    timestamp: timestamp,
  };
}

function splitRawMessage(raw: string): { headerBlock: string; body: string } {
  const normalized = crlf(raw);
  if (normalized.startsWith("\r\n")) {
    return { headerBlock: "", body: normalized.slice(2) };
  }
  const sep = normalized.indexOf("\r\n\r\n");
  if (sep >= 0) {
    return {
      headerBlock: normalized.slice(0, sep),
      body: normalized.slice(sep + 4),
    };
  }
  const headerBlock = normalized.endsWith("\r\n")
    ? normalized.slice(0, (normalized.length as i64) - 2)
    : normalized;
  return { headerBlock: headerBlock, body: "" };
}

function parseHeaders(headerBlock: string): HeaderField[] {
  if (headerBlock.length === 0) return [];
  const lines = headerBlock.split("\r\n");
  let fields: HeaderField[] = [];
  for (const line of lines) {
    if (
      fields.length > 0 &&
      line.length > 0 &&
      (line[0] === " " || line[0] === "\t")
    ) {
      const idx = fields.length - 1;
      fields[idx].raw = fields[idx].raw + "\r\n" + line;
    } else {
      const colon = line.indexOf(":");
      const name = colon >= 0 ? line.slice(0, colon) : line;
      fields.push({
        name: name,
        lowerName: name.trim().toLowerCase(),
        raw: line,
      });
    }
  }
  return fields;
}

// RFC 6376 section 3.4.2 relaxed header canonicalization.
function canonicalizeHeader(raw: string, mode: string): string {
  if (mode === "simple") return raw;
  const colon = raw.indexOf(":");
  if (colon < 0) return raw.trim().toLowerCase();
  const name = raw.slice(0, colon).trim().toLowerCase();
  const unfolded = raw.slice(colon + 1).replaceAll("\r\n", "");
  let out = "";
  let inWsp = false;
  for (const ch of unfolded) {
    if (ch === " " || ch === "\t") {
      if (out.length > 0) inWsp = true;
    } else {
      if (inWsp) {
        out += " ";
        inWsp = false;
      }
      out += ch;
    }
  }
  return name + ":" + out;
}

function relaxBodyLine(line: string): string {
  let out = "";
  let pendingSpace = false;
  for (const ch of line) {
    if (ch === " " || ch === "\t") {
      pendingSpace = true;
    } else {
      if (pendingSpace) {
        out += " ";
        pendingSpace = false;
      }
      out += ch;
    }
  }
  return out;
}

// RFC 6376 sections 3.4.3 (simple) and 3.4.4 (relaxed) body canonicalization.
function canonicalizeBody(body: string, mode: string): string {
  const normalized = crlf(body);
  let lines = normalized.split("\r\n");
  if (mode === "relaxed") {
    let relaxed: string[] = [];
    for (const line of lines) relaxed.push(relaxBodyLine(line));
    lines = relaxed;
  }
  while (lines.length > 0 && lines[lines.length - 1].length === 0) lines.pop();
  if (lines.length === 0) return mode === "simple" ? "\r\n" : "";
  return lines.join("\r\n") + "\r\n";
}

function splitCanonicalization(c: string): { header: string; body: string } {
  const slash = c.indexOf("/");
  if (slash < 0) return { header: c, body: "simple" };
  return { header: c.slice(0, slash), body: c.slice(slash + 1) };
}

function signDkimConfig(
  rawMessage: string,
  cfg: Ref<DkimConfig>,
): string throws TypeError {
  const normalized = crlf(rawMessage);
  const split = splitRawMessage(normalized);
  const fields = parseHeaders(split.headerBlock);
  const canon = splitCanonicalization(cfg.canonicalization);
  const canonBody = canonicalizeBody(split.body, canon.body);
  const bh = sha256(canonBody).toBase64();

  let requested: string[] = [];
  if (cfg.hasCustomHeaders) {
    for (const h of cfg.headers) requested.push(h.clone());
  } else {
    for (const h of DEFAULT_DKIM_HEADERS) requested.push(h);
  }

  let used: boolean[] = [];
  for (let i: usize = 0; i < fields.length; i++) used.push(false);

  let signedNames: string[] = [];
  let signedHeadersText = "";
  for (const target of requested) {
    let found: i64 = -1;
    for (let i: i64 = (fields.length as i64) - 1; i >= 0; i--) {
      if (!used[i as usize] && fields[i as usize].lowerName === target) {
        found = i;
        break;
      }
    }
    if (found >= 0) {
      used[found as usize] = true;
      signedNames.push(target.clone());
      signedHeadersText +=
        canonicalizeHeader(fields[found as usize].raw, canon.header) + "\r\n";
    } else if (cfg.hasCustomHeaders) {
      // Explicit oversigning: name appears in h=, nothing hashed for absent header.
      signedNames.push(target.clone());
    }
  }

  let headerValue =
    "v=1; a=" +
    cfg.algorithm +
    "; c=" +
    cfg.canonicalization +
    "; d=" +
    cfg.domain +
    "; s=" +
    cfg.selector +
    "; ";
  if (cfg.hasTimestamp) {
    headerValue += "t=" + String(cfg.timestamp) + "; ";
  }
  headerValue += "h=" + signedNames.join(":") + "; bh=" + bh + "; b=";

  const dkimHeaderWithoutB = "DKIM-Signature: " + headerValue;
  const signingInput =
    signedHeadersText + canonicalizeHeader(dkimHeaderWithoutB, canon.header);
  const enc = new TextEncoder();
  const keyBytes = enc.encode(cfg.privateKey);
  const inputBytes = enc.encode(signingInput);
  // RFC 8463 signs the 32-byte SHA-256 digest with PureEdDSA; RSA-SHA256 hashes inside EVP_DigestSign.
  const payload =
    cfg.algorithm === "ed25519-sha256" ? sha256(inputBytes) : inputBytes;
  const which: i64 = cfg.algorithm === "ed25519-sha256" ? 5 : 3;
  const k = smtpBytesOrOne(keyBytes);
  const p = smtpBytesOrOne(payload);
  let out: u8[] = new Array(1024).fill(0 as u8);
  const n = unsafe {
    fsh_rt_crypto_sign(
      which,
      ptrOf(k[0]),
      keyBytes.length as i64,
      ptrOf(p[0]),
      payload.length as i64,
      mutPtrOf(out[0]),
    )
  };
  if (n === -2)
    throw new TypeError("DKIM signing needs OpenSSL: " + smtpCryptoMissing());
  if (n < 0)
    throw new TypeError(
      "DKIM privateKey isn't a valid PEM private key for " + cfg.algorithm,
    );
  const sigB64 = out.slice(0, n).toBase64();
  return dkimHeaderWithoutB + sigB64 + "\r\n" + normalized;
}

// Signs an RFC 5322 message with RFC 6376 / RFC 8463 DKIM and prepends the DKIM-Signature header.
export function signDkim(
  rawMessage: string,
  options: DkimOptions,
): string throws TypeError {
  const cfg = validateDkimOptions(options);
  return signDkimConfig(rawMessage, cfg);
}

function stripDkimBTag(rawHeader: string): string {
  const colon = rawHeader.indexOf(":");
  if (colon < 0) return rawHeader;
  const prefix = rawHeader.slice(0, colon + 1);
  const body = rawHeader.slice(colon + 1);
  const n = body.length as i64;
  let i: i64 = 0;
  let atTagStart = true;
  while (i < n) {
    const ch = body.slice(i, i + 1);
    if (atTagStart) {
      if (ch === " " || ch === "\t" || ch === "\r" || ch === "\n") {
        i++;
        continue;
      }
      if (ch === "b") {
        let j = i + 1;
        while (
          j < n &&
          (body.slice(j, j + 1) === " " ||
            body.slice(j, j + 1) === "\t" ||
            body.slice(j, j + 1) === "\r" ||
            body.slice(j, j + 1) === "\n")
        )
          j++;
        if (j < n && body.slice(j, j + 1) === "=") {
          let end = j + 1;
          while (end < n && body.slice(end, end + 1) !== ";") end++;
          return prefix + body.slice(0, j + 1) + body.slice(end);
        }
      }
      atTagStart = false;
    }
    if (ch === ";") atTagStart = true;
    i++;
  }
  return rawHeader;
}

function stripAllWhitespace(s: string): string {
  let out = "";
  for (const ch of s) {
    if (ch !== " " && ch !== "\t" && ch !== "\r" && ch !== "\n") out += ch;
  }
  return out;
}

// Verifies the first DKIM-Signature header on an RFC 5322 message against a PEM public key.
export function verifyDkim(
  rawMessage: string,
  publicKey: string,
): boolean throws TypeError {
  if (publicKey.trim().length === 0)
    throw new TypeError("verifyDkim needs a PEM publicKey");
  const split = splitRawMessage(rawMessage);
  const fields = parseHeaders(split.headerBlock);
  let sigIdx: i64 = -1;
  for (let i: usize = 0; i < fields.length; i++) {
    if (fields[i].lowerName === "dkim-signature") {
      sigIdx = i as i64;
      break;
    }
  }
  if (sigIdx < 0) return false;
  const sigField = fields[sigIdx as usize].raw;
  const colon = sigField.indexOf(":");
  if (colon < 0) return false;
  const tagText = sigField.slice(colon + 1);

  let v = "";
  let a = "";
  let c = "simple/simple";
  let h = "";
  let bh = "";
  let b = "";
  let seenTags: string[] = [];
  for (const part of tagText.split(";")) {
    if (stripAllWhitespace(part).length === 0) continue;
    const eq = part.indexOf("=");
    if (eq < 0) return false;
    const k = stripAllWhitespace(part.slice(0, eq));
    if (k.length === 0 || seenTags.includes(k)) return false;
    seenTags.push(k.clone());
    const val = part.slice(eq + 1);
    if (k === "v") v = stripAllWhitespace(val);
    else if (k === "a") a = stripAllWhitespace(val);
    else if (k === "c") c = stripAllWhitespace(val);
    else if (k === "h") h = stripAllWhitespace(val);
    else if (k === "bh") bh = stripAllWhitespace(val);
    else if (k === "b") b = stripAllWhitespace(val);
  }
  if (v !== "1" || (a !== "rsa-sha256" && a !== "ed25519-sha256")) return false;
  if (bh.length === 0 || b.length === 0) return false;

  const canon = splitCanonicalization(c);
  if (
    (canon.header !== "simple" && canon.header !== "relaxed") ||
    (canon.body !== "simple" && canon.body !== "relaxed")
  )
    return false;
  const expectedBh = sha256(
    canonicalizeBody(split.body, canon.body),
  ).toBase64();
  if (expectedBh !== bh) return false;

  let used: boolean[] = [];
  for (let i: usize = 0; i < fields.length; i++) used.push(false);
  used[sigIdx as usize] = true;

  let signedHeadersText = "";
  if (h.length > 0) {
    for (const rawName of h.split(":")) {
      const target = rawName.trim().toLowerCase();
      if (target.length === 0) continue;
      for (let i: i64 = (fields.length as i64) - 1; i >= 0; i--) {
        if (!used[i as usize] && fields[i as usize].lowerName === target) {
          used[i as usize] = true;
          signedHeadersText +=
            canonicalizeHeader(fields[i as usize].raw, canon.header) + "\r\n";
          break;
        }
      }
    }
  }

  const strippedSig = stripDkimBTag(sigField);
  const signingInput =
    signedHeadersText + canonicalizeHeader(strippedSig, canon.header);
  const enc = new TextEncoder();
  const keyBytes = enc.encode(publicKey);
  const inputBytes = enc.encode(signingInput);
  const payload = a === "ed25519-sha256" ? sha256(inputBytes) : inputBytes;
  let sigBytes: u8[];
  try {
    sigBytes = u8.fromBase64(b);
  } catch (e) {
    return false;
  }
  const which: i64 = a === "ed25519-sha256" ? 5 : 3;
  const k = smtpBytesOrOne(keyBytes);
  const p = smtpBytesOrOne(payload);
  const s = smtpBytesOrOne(sigBytes);
  const ok = unsafe {
    fsh_rt_crypto_verify(
      which,
      ptrOf(k[0]),
      keyBytes.length as i64,
      ptrOf(p[0]),
      payload.length as i64,
      ptrOf(s[0]),
      sigBytes.length as i64,
    )
  };
  if (ok === -2)
    throw new TypeError(
      "DKIM verification needs OpenSSL: " + smtpCryptoMissing(),
    );
  return ok === 1;
}

async function openSession(
  c: Ref<Config>,
): Promise<Session> throws SmtpError | IoError | AbortError {
  const signal = new AbortController().signal;
  let s: Session;
  try {
    const stream = await TcpStream.connect(c.host, c.port);
    s = new Session(stream);
    if (c.secure)
      await __tlsClient(s.stream, c.servername, c.ca, signal.clone());
  } catch (e) {
    throw new SmtpError(
      "ECONNECTION",
      "can't connect to the SMTP server at " +
        c.host +
        ":" +
        String(c.port) +
        ": " +
        e.message,
    );
  }
  const greeting = await s.reply();
  if (greeting.code !== 220)
    throw refused("EPROTOCOL", "the connection", greeting);
  let exts = await hello(s, c.name);
  if (!c.secure && !c.ignoreTLS && offers(exts, "STARTTLS")) {
    await s.command("STARTTLS", 220, "ETLS", "STARTTLS");
    try {
      await __tlsClient(s.stream, c.servername, c.ca, signal.clone());
    } catch (e) {
      throw new SmtpError("ETLS", "STARTTLS's handshake failed: " + e.message);
    }
    s.buffer = [];
    exts = await hello(s, c.name);
  } else if (!c.secure && c.requireTLS) {
    throw new SmtpError(
      "ETLS",
      "the SMTP server doesn't offer STARTTLS, which requireTLS asks for",
    );
  }
  if (c.authed) await signIn(s, exts, c.user, c.pass);
  return s;
}

async function transmit(
  s: Mut<Session>,
  from: string,
  to: Ref<string[]>,
  body: string,
): Promise<{ accepted: string[]; rejected: string[]; response: string }> throws
  SmtpError | IoError | AbortError {
  await s.command("MAIL FROM:<" + from + ">", 250, "EENVELOPE", "MAIL FROM");
  let accepted: string[] = [];
  let rejected: string[] = [];
  let last: Reply = { code: 0, text: "" };
  for (const rcpt of to) {
    await s.stream.write(
      new TextEncoder().encode("RCPT TO:<" + rcpt + ">\r\n"),
    );
    const reply = await s.reply();
    if (reply.code === 250 || reply.code === 251) accepted.push(rcpt.clone());
    else {
      rejected.push(rcpt.clone());
      last = reply;
    }
  }
  if (accepted.length === 0)
    throw refused("EENVELOPE", "every recipient", last);
  await s.command("DATA", 354, "EMESSAGE", "DATA");
  await s.stream.write(new TextEncoder().encode(body));
  const done = await s.reply();
  if (done.code !== 250) throw refused("EMESSAGE", "the message", done);
  return { accepted: accepted, rejected: rejected, response: done.text };
}

// Sends mail through one SMTP server, as Nodemailer's createTransport gives. With pool enabled,
// open authenticated connections are reused across sendMail calls and retired on close() or
// after maxMessages sends.
export class SmtpTransport {
  private config: Config;
  private pool: Lock<PoolState>;

  constructor(config: Config) {
    this.config = config;
    const idle: PooledConn[] = [];
    const sentAt: i64[] = [];
    this.pool = new Lock<PoolState>({
      idle: idle,
      inUse: 0,
      closed: false,
      sentAt: sentAt,
    });
  }

  private async waitRateLimit(this: Ref<this>): Promise<void> throws SmtpError {
    const limit = this.config.rateLimit;
    if (limit <= 0) return;
    const delta = this.config.rateDelta;
    while (true) {
      const waitMs = this.pool.update((st): i64 => {
        if (st.closed) return -1;
        const now = Date.now();
        const cutoff = now - delta;
        let keep: i64[] = [];
        for (const ts of st.sentAt) {
          if (ts > cutoff) keep.push(ts);
        }
        st.sentAt = keep;
        if ((st.sentAt.length as i64) < limit) {
          st.sentAt.push(now);
          return 0;
        }
        const remaining = st.sentAt[0] + delta - now;
        return remaining > 0 ? remaining : 1;
      });
      if (waitMs < 0)
        throw new SmtpError("ECONNECTION", "the SMTP transport is closed");
      if (waitMs === 0) return;
      await sleep(waitMs);
    }
  }

  private async acquirePooled(
    this: Ref<this>,
    c: Ref<Config>,
  ): Promise<{ session: Session; messagesSent: i64 }> throws
    SmtpError | IoError | AbortError {
    while (true) {
      const taken = this.pool.update(
        (st): { kind: i64; conn: PooledConn | null } => {
          if (st.closed) return { kind: 0, conn: null };
          if (st.idle.length > 0) {
            const one = st.idle.pop();
            if (one !== undefined) {
              st.inUse += 1;
              return { kind: 1, conn: one };
            }
          }
          if (st.inUse < c.maxConnections) {
            st.inUse += 1;
            return { kind: 2, conn: null };
          }
          return { kind: 3, conn: null };
        },
      );
      if (taken.kind === 0)
        throw new SmtpError("ECONNECTION", "the SMTP transport is closed");
      if (taken.kind === 3) {
        await sleep(5);
        continue;
      }
      if (taken.kind === 1 && taken.conn !== null) {
        const conn = taken.conn;
        let s = new Session(conn.stream);
        s.buffer = conn.buffer;
        let alive = true;
        try {
          await s.command("RSET", 250, "EPROTOCOL", "RSET");
        } catch (e) {
          alive = false;
        }
        if (alive) return { session: s, messagesSent: conn.messagesSent };
      }
      try {
        const fresh = await openSession(c);
        return { session: fresh, messagesSent: 0 };
      } catch (e) {
        this.pool.update((st) => {
          st.inUse -= 1;
        });
        throw e;
      }
    }
  }

  async sendMail(
    this: Ref<this>,
    message: MailOptions,
  ): Promise<SentMessageInfo> throws
    SmtpError | TypeError | IoError | AbortError {
    const c = this.config.clone();
    const from = bare(oneLine("from", message.from));
    let to: string[] = [];
    for (const a of addresses("to", message.to.clone())) to.push(bare(a));
    for (const a of addresses("cc", message.cc.clone())) to.push(bare(a));
    for (const a of addresses("bcc", message.bcc.clone())) to.push(bare(a));
    if (to.length === 0)
      throw new SmtpError(
        "EENVELOPE",
        "an email needs a recipient in to, cc or bcc",
      );
    const at = from.lastIndexOf("@");
    const messageId = "<" + randomUUID() + "@" + from.slice(at + 1) + ">";
    let raw = compose(message, messageId);
    const dkim: Ref<DkimConfig | null> = c.dkim;
    if (dkim !== null) raw = signDkimConfig(raw, dkim);
    const body = stuffed(raw);

    await this.waitRateLimit();

    if (!c.pool) {
      let s = await openSession(c);
      const sent = await transmit(s, from.clone(), to, body);
      // The message is sent; a server that drops the connection before answering QUIT changes nothing.
      try {
        await s.command("QUIT", 221, "EPROTOCOL", "QUIT");
      } catch (e) {}
      return {
        messageId: messageId,
        envelope: { from: from, to: to },
        accepted: sent.accepted,
        rejected: sent.rejected,
        response: sent.response,
      };
    }

    const leased = await this.acquirePooled(c);
    let s = leased.session;
    let sent: { accepted: string[]; rejected: string[]; response: string };
    try {
      sent = await transmit(s, from.clone(), to, body);
    } catch (e) {
      this.pool.update((st) => {
        st.inUse -= 1;
      });
      throw e;
    }
    const nextCount = leased.messagesSent + 1;
    if (nextCount >= c.maxMessages) {
      this.pool.update((st) => {
        st.inUse -= 1;
      });
      try {
        await s.command("QUIT", 221, "EPROTOCOL", "QUIT");
      } catch (e) {}
    } else {
      const conn: PooledConn = {
        stream: s.stream,
        buffer: s.buffer,
        messagesSent: nextCount,
      };
      const returned = this.pool.update((st): PooledConn | null => {
        st.inUse -= 1;
        if (st.closed) return conn;
        st.idle.push(conn);
        return null;
      });
      if (returned !== null) {
        let closing = new Session(returned.stream);
        closing.buffer = returned.buffer;
        try {
          await closing.command("QUIT", 221, "EPROTOCOL", "QUIT");
        } catch (e) {}
      }
    }
    return {
      messageId: messageId,
      envelope: { from: from, to: to },
      accepted: sent.accepted,
      rejected: sent.rejected,
      response: sent.response,
    };
  }

  // Sends QUIT to every idle pooled connection and closes the transport.
  async close(this: Ref<this>): Promise<void> {
    let toClose = this.pool.update((st): PooledConn[] => {
      st.closed = true;
      return st.idle.splice(0);
    });
    while (toClose.length > 0) {
      const conn = toClose.pop();
      if (conn === undefined) break;
      let s = new Session(conn.stream);
      s.buffer = conn.buffer;
      try {
        await s.command("QUIT", 221, "EPROTOCOL", "QUIT");
      } catch (e) {}
    }
  }
}

// EHLO, or HELO from a server that refuses it, giving the extensions it offers.
async function hello(
  s: Mut<Session>,
  name: string,
): Promise<string[]> throws SmtpError | IoError | AbortError {
  await s.stream.write(new TextEncoder().encode("EHLO " + name + "\r\n"));
  const reply = await s.reply();
  if (reply.code === 250) return extensions(reply);
  await s.command("HELO " + name, 250, "EPROTOCOL", "HELO");
  return [];
}

// AUTH PLAIN, or AUTH LOGIN where the server offers only that.
async function signIn(
  s: Mut<Session>,
  exts: Ref<string[]>,
  user: string,
  pass: string,
): Promise<void> throws SmtpError | IoError | AbortError {
  const mechanisms = authMechanisms(exts);
  if (mechanisms.includes("PLAIN")) {
    await s.command(
      "AUTH PLAIN " + base64("\u0000" + user + "\u0000" + pass),
      235,
      "EAUTH",
      "AUTH PLAIN",
    );
    return;
  }
  if (mechanisms.includes("LOGIN")) {
    await s.command("AUTH LOGIN", 334, "EAUTH", "AUTH LOGIN");
    await s.command(base64(user), 334, "EAUTH", "AUTH LOGIN's user");
    await s.command(base64(pass), 235, "EAUTH", "AUTH LOGIN's password");
    return;
  }
  throw new SmtpError(
    "EAUTH",
    "the SMTP server offers no AUTH PLAIN or LOGIN to sign in with",
  );
}

// A transport for one SMTP server, as Nodemailer's createTransport.
export function createTransport(
  options: TransportOptions = {},
): SmtpTransport throws TypeError {
  const secure = options.secure ?? false;
  const host = oneLine("host", options.host ?? "localhost");
  const name = oneLine("name", options.name ?? hostname());
  const auth = options.auth;
  const tls = options.tls;
  const port = options.port ?? (secure ? 465 : 587);
  if (port < 1 || port > 65535)
    throw new TypeError("an SMTP port is 1 to 65535, not " + String(port));
  let user = "";
  let pass = "";
  if (auth !== undefined) {
    user = auth.user.clone();
    pass = auth.pass.clone();
  }
  let ca = "";
  let servername = host.clone();
  if (tls !== undefined) {
    ca = tls.ca ?? "";
    servername = tls.servername ?? host.clone();
  }
  const dkim =
    options.dkim !== undefined ? validateDkimOptions(options.dkim) : null;
  const pool = options.pool ?? false;
  const maxConnections = options.maxConnections ?? 5;
  if (maxConnections < 1)
    throw new TypeError(
      "SMTP maxConnections must be at least 1, not " + String(maxConnections),
    );
  const maxMessages = options.maxMessages ?? 100;
  if (maxMessages < 1)
    throw new TypeError(
      "SMTP maxMessages must be at least 1, not " + String(maxMessages),
    );
  const rateDelta = options.rateDelta ?? 1000;
  if (rateDelta < 1)
    throw new TypeError(
      "SMTP rateDelta must be at least 1 ms, not " + String(rateDelta),
    );
  const rateLimit = options.rateLimit ?? 0;
  if (options.rateLimit !== undefined && rateLimit < 1)
    throw new TypeError(
      "SMTP rateLimit must be at least 1, not " + String(rateLimit),
    );
  return new SmtpTransport({
    host: host,
    port: port,
    secure: secure,
    requireTLS: options.requireTLS ?? false,
    ignoreTLS: options.ignoreTLS ?? false,
    user: user,
    pass: pass,
    authed: auth !== undefined,
    ca: ca,
    servername: servername,
    name: name,
    dkim: dkim,
    pool: pool,
    maxConnections: maxConnections,
    maxMessages: maxMessages,
    rateDelta: rateDelta,
    rateLimit: rateLimit,
  });
}
