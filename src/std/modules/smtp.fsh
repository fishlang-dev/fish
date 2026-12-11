import { randomUUID } from "crypto";
import { hostname } from "os";

// The account AUTH signs in as.
export type SmtpAuth = { user: string; pass: string };
// ca is PEM certificates trusted in place of the system's; servername the name the certificate
// must be for, when it isn't host.
export type SmtpTlsOptions = { ca?: string; servername?: string };

// As Nodemailer's SMTP transport takes them. secure is TLS from the start, as port 465 speaks;
// otherwise a server offering STARTTLS is upgraded, unless ignoreTLS, and requireTLS fails on one
// that doesn't. port is 465 when secure and 587 otherwise; name is what EHLO gives, the host's name
// by default.
export type TransportOptions = {
  host?: string;
  port?: i64;
  secure?: boolean;
  requireTLS?: boolean;
  ignoreTLS?: boolean;
  auth?: SmtpAuth;
  tls?: SmtpTlsOptions;
  name?: string;
};

// Each address is as "a@example.com" or "Name <a@example.com>"; a list is an array or one string
// with the addresses separated by commas. bcc goes in the envelope and never in the headers.
export type MailOptions = {
  from: string;
  to?: string | string[];
  cc?: string | string[];
  bcc?: string | string[];
  replyTo?: string;
  subject?: string;
  text?: string;
  html?: string;
};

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

function base64(s: string): string {
  return new TextEncoder().encode(s).toBase64();
}

// A header or envelope value with a line break would let it write headers or commands of its own.
function oneLine(what: string, value: string): string throws TypeError {
  if (value.includes("\r") || value.includes("\n"))
    throw new TypeError("an email's " + what + " can't hold a line break");
  return value;
}

// The addresses in a list, split at commas outside quotes and angle brackets.
function addresses(
  what: string,
  value: string | string[] | undefined,
): string[] throws TypeError {
  if (value === undefined) return [];
  let out: string[] = [];
  const items: string[] = typeof value === "string" ? [value] : value;
  for (const item of items) {
    oneLine(what, item);
    let quoted = false;
    let angled = false;
    let start: i64 = 0;
    for (let i: i64 = 0; i <= (item.length as i64); i++) {
      const c = i < (item.length as i64) ? item[i as usize] : ",";
      if (c === '"') quoted = !quoted;
      else if (c === "<" && !quoted) angled = true;
      else if (c === ">" && !quoted) angled = false;
      else if (c === "," && !quoted && !angled) {
        const one = item.slice(start, i).trim();
        if (one.length > 0) out.push(one);
        start = i + 1;
      }
    }
  }
  return out;
}

// The bare address the envelope gives for one written as "Name <a@example.com>" or "a@example.com".
function bare(address: string): string throws TypeError {
  const open = address.lastIndexOf("<");
  const close = address.lastIndexOf(">");
  const inner =
    open >= 0 && close > open
      ? address.slice(open + 1, close).trim()
      : address.trim();
  if (
    !inner.includes("@") ||
    inner.includes(" ") ||
    inner.includes("<") ||
    inner.includes(">")
  )
    throw new TypeError(
      "'" +
        address +
        "' isn't an email address, as 'a@example.com' or 'Name <a@example.com>'",
    );
  return inner;
}

function ascii(s: string): boolean {
  for (const b of new TextEncoder().encode(s)) if (b >= 128) return false;
  return true;
}

// RFC 2047's encoded word, for header text that isn't ASCII.
function encodedWord(s: string): string {
  return ascii(s) ? s : "=?UTF-8?B?" + base64(s) + "?=";
}

// An address for a header, its display name encoded when it isn't ASCII.
function headerAddress(address: string): string throws TypeError {
  const inner = bare(address);
  const open = address.lastIndexOf("<");
  if (open < 0) return inner;
  let name = address.slice(0, open).trim();
  if (name.startsWith('"') && name.endsWith('"') && name.length >= 2)
    name = name.slice(1, (name.length as i64) - 1);
  if (name.length === 0) return "<" + inner + ">";
  if (!ascii(name)) return encodedWord(name) + " <" + inner + ">";
  return (
    '"' +
    name.replaceAll("\\", "\\\\").replaceAll('"', '\\"') +
    '" <' +
    inner +
    ">"
  );
}

// Text with every line ending as CR LF.
function crlf(s: string): string {
  return s
    .replaceAll("\r\n", "\n")
    .replaceAll("\r", "\n")
    .replaceAll("\n", "\r\n");
}

// A body part's headers and content: 7bit when it is ASCII in lines SMTP takes, base64 otherwise.
function part(type: string, body: string): string {
  const text = crlf(body);
  let short = true;
  for (const line of text.split("\r\n")) if (line.length > 998) short = false;
  if (ascii(text) && short)
    return (
      "Content-Type: " +
      type +
      "; charset=utf-8\r\nContent-Transfer-Encoding: 7bit\r\n\r\n" +
      text
    );
  const encoded = new TextEncoder().encode(body).toBase64();
  let lines: string[] = [];
  for (let i: i64 = 0; i < (encoded.length as i64); i += 76)
    lines.push(encoded.slice(i, i + 76));
  return (
    "Content-Type: " +
    type +
    "; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" +
    lines.join("\r\n")
  );
}

// The message as DATA sends it, before dot-stuffing.
function compose(
  m: Ref<MailOptions>,
  messageId: string,
): string throws TypeError {
  let head = "From: " + headerAddress(oneLine("from", m.from)) + "\r\n";
  const to = addresses("to", m.to.clone());
  if (to.length > 0)
    head += "To: " + to.map((a) => headerAddress(a)).join(", ") + "\r\n";
  const cc = addresses("cc", m.cc.clone());
  if (cc.length > 0)
    head += "Cc: " + cc.map((a) => headerAddress(a)).join(", ") + "\r\n";
  const replyTo = m.replyTo;
  if (replyTo !== undefined)
    head += "Reply-To: " + headerAddress(oneLine("replyTo", replyTo)) + "\r\n";
  const subject = m.subject;
  if (subject !== undefined)
    head += "Subject: " + encodedWord(oneLine("subject", subject)) + "\r\n";
  head +=
    "Message-ID: " +
    messageId +
    "\r\nDate: " +
    new Date().toUTCString() +
    "\r\nMIME-Version: 1.0\r\n";
  const text = m.text;
  const html = m.html;
  if (text !== undefined && html !== undefined) {
    const boundary = "--_fish_" + randomUUID();
    return (
      head +
      'Content-Type: multipart/alternative; boundary="' +
      boundary +
      '"\r\n\r\n--' +
      boundary +
      "\r\n" +
      part("text/plain", text) +
      "\r\n--" +
      boundary +
      "\r\n" +
      part("text/html", html) +
      "\r\n--" +
      boundary +
      "--\r\n"
    );
  }
  if (html !== undefined) return head + part("text/html", html) + "\r\n";
  return head + part("text/plain", text ?? "") + "\r\n";
}

// The message with each line starting with a dot given another, then the line DATA ends at.
function stuffed(message: string): string {
  let lines = message.split("\r\n");
  if (lines.length > 0 && lines[lines.length - 1] === "") lines.pop();
  let out = "";
  for (const line of lines)
    out += (line.startsWith(".") ? "." : "") + line + "\r\n";
  return out + ".\r\n";
}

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
};

// Sends mail through one SMTP server, as Nodemailer's createTransport gives: each sendMail opens a
// connection, signs in when auth is given, sends the message and quits.
// ponytail: a connection per message; a pool kept between sends would spare a handshake each.
export class SmtpTransport {
  private config: Config;

  constructor(config: Config) {
    this.config = config;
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
    const body = stuffed(compose(message, messageId));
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
        throw new SmtpError(
          "ETLS",
          "STARTTLS's handshake failed: " + e.message,
        );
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
    await s.command("MAIL FROM:<" + from + ">", 250, "EENVELOPE", "MAIL FROM");
    let accepted: string[] = [];
    let rejected: string[] = [];
    let last: Reply = { code: 0, text: "" };
    for (const rcpt of to) {
      await s.stream.write(
        new TextEncoder().encode("RCPT TO:<" + rcpt + ">\r\n"),
      );
      const reply = await s.reply();
      if (reply.code === 250 || reply.code === 251) accepted.push(rcpt);
      else {
        rejected.push(rcpt);
        last = reply;
      }
    }
    if (accepted.length === 0)
      throw refused("EENVELOPE", "every recipient", last);
    await s.command("DATA", 354, "EMESSAGE", "DATA");
    await s.stream.write(new TextEncoder().encode(body));
    const done = await s.reply();
    if (done.code !== 250) throw refused("EMESSAGE", "the message", done);
    // The message is sent; a server that drops the connection before answering QUIT changes nothing.
    try {
      await s.command("QUIT", 221, "EPROTOCOL", "QUIT");
    } catch (e) {}
    return {
      messageId: messageId,
      envelope: { from: from, to: to },
      accepted: accepted,
      rejected: rejected,
      response: done.text,
    };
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
  });
}
