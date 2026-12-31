import { randomUUID } from "crypto";
import { readFileSync } from "std:fs";

// One file or byte payload attached to a message, or embedded inline by content id.
export type Attachment = {
  filename?: string;
  content?: u8[] | string;
  path?: string;
  contentType?: string;
  cid?: string;
  contentId?: string;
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
  attachments?: Attachment[];
};

export function base64(s: string): string {
  return new TextEncoder().encode(s).toBase64();
}

// A header or envelope value with a line break would let it write headers or commands of its own.
export function oneLine(what: string, value: string): string throws TypeError {
  if (value.includes("\r") || value.includes("\n"))
    throw new TypeError("an email's " + what + " can't hold a line break");
  if (value.includes("\u0000"))
    throw new TypeError("an email's " + what + " can't hold a null byte");
  return value;
}

const HEX = "0123456789ABCDEF";

function checkHeaderValue(what: string, value: string): void throws TypeError {
  for (const b of new TextEncoder().encode(value)) {
    if (b === 13 || b === 10)
      throw new TypeError("an email's " + what + " can't hold a line break");
    if (b === 0)
      throw new TypeError("an email's " + what + " can't hold a null byte");
    if (b < 32 || b === 127)
      throw new TypeError(
        "an email's " + what + " can't hold a control character",
      );
  }
}

function isMimeTokenChar(b: u8): boolean {
  if (b <= 32 || b >= 127) return false;
  return !(
    b === 40 ||
    b === 41 ||
    b === 60 ||
    b === 62 ||
    b === 64 ||
    b === 44 ||
    b === 59 ||
    b === 58 ||
    b === 92 ||
    b === 34 ||
    b === 47 ||
    b === 91 ||
    b === 93 ||
    b === 63 ||
    b === 61
  );
}

function isMimeToken(s: string): boolean {
  if (s.length === 0) return false;
  for (const b of new TextEncoder().encode(s))
    if (!isMimeTokenChar(b)) return false;
  return true;
}

function validateContentType(ct: string): string throws TypeError {
  checkHeaderValue("contentType", ct);
  const trimmed = ct.trim();
  const semi = trimmed.indexOf(";");
  const media = (semi >= 0 ? trimmed.slice(0, semi) : trimmed).trim();
  const slash = media.indexOf("/");
  if (slash <= 0 || media.indexOf("/", slash + 1) >= 0)
    throw new TypeError("'" + ct + "' isn't a valid MIME content type");
  const main = media.slice(0, slash);
  const sub = media.slice(slash + 1);
  if (!isMimeToken(main) || !isMimeToken(sub))
    throw new TypeError("'" + ct + "' isn't a valid MIME content type");
  return trimmed;
}

function validateCid(cid: string): string throws TypeError {
  checkHeaderValue("cid", cid);
  if (cid.length === 0) throw new TypeError("an email's cid can't be empty");
  for (const b of new TextEncoder().encode(cid)) {
    if (b >= 128 || b === 32 || b === 60 || b === 62)
      throw new TypeError(
        "an email's cid can't hold whitespace, angle brackets or non-ASCII characters",
      );
  }
  return cid;
}

function isAttrChar(b: u8): boolean {
  if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122))
    return true;
  return (
    b === 33 ||
    b === 35 ||
    b === 36 ||
    b === 38 ||
    b === 43 ||
    b === 45 ||
    b === 46 ||
    b === 94 ||
    b === 95 ||
    b === 96 ||
    b === 124 ||
    b === 126
  );
}

function rfc2231Encode(s: string): string {
  const bytes = new TextEncoder().encode(s);
  let out = "";
  for (const b of bytes) {
    if (isAttrChar(b)) out += String.fromCodePoint(b as u32);
    else {
      const hi = ((b >> 4) & 15) as i64;
      const lo = (b & 15) as i64;
      out += "%" + HEX.slice(hi, hi + 1) + HEX.slice(lo, lo + 1);
    }
  }
  return out;
}

function isSafeAsciiFilename(s: string): boolean {
  for (const b of new TextEncoder().encode(s)) {
    if (b < 32 || b > 126 || b === 34 || b === 92 || b === 59) return false;
  }
  return true;
}

function asciiFallback(s: string): string {
  let out = "";
  for (const ch of s) {
    const bytes = new TextEncoder().encode(ch);
    if (
      bytes.length === 1 &&
      bytes[0] >= 32 &&
      bytes[0] <= 126 &&
      ch !== '"' &&
      ch !== "\\" &&
      ch !== ";"
    )
      out += ch;
    else out += "_";
  }
  return out;
}

function filenameParams(filename: string): string throws TypeError {
  if (filename.length === 0) return "";
  checkHeaderValue("filename", filename);
  if (isSafeAsciiFilename(filename)) return '; filename="' + filename + '"';
  return (
    '; filename="' +
    asciiFallback(filename) +
    "\"; filename*=UTF-8''" +
    rfc2231Encode(filename)
  );
}

function fileBasename(path: string): string {
  const slash = path.lastIndexOf("/");
  const back = path.lastIndexOf("\\");
  const cut = slash > back ? slash : back;
  return cut >= 0 ? path.slice(cut + 1) : path;
}

function inferContentType(filename: string): string {
  const dot = filename.lastIndexOf(".");
  if (dot < 0) return "application/octet-stream";
  const ext = filename.slice(dot + 1).toLowerCase();
  if (ext === "png") return "image/png";
  if (ext === "jpg" || ext === "jpeg") return "image/jpeg";
  if (ext === "gif") return "image/gif";
  if (ext === "webp") return "image/webp";
  if (ext === "svg") return "image/svg+xml";
  if (ext === "pdf") return "application/pdf";
  if (ext === "txt") return "text/plain";
  if (ext === "html" || ext === "htm") return "text/html";
  if (ext === "csv") return "text/csv";
  if (ext === "json") return "application/json";
  if (ext === "xml") return "application/xml";
  if (ext === "zip") return "application/zip";
  if (ext === "gz") return "application/gzip";
  return "application/octet-stream";
}

function wrapBase64(bytes: Ref<u8[]>): string {
  const encoded = bytes.toBase64();
  if (encoded.length === 0) return "";
  let lines: string[] = [];
  for (let i: i64 = 0; i < (encoded.length as i64); i += 76)
    lines.push(encoded.slice(i, i + 76));
  return lines.join("\r\n");
}

function multipart(subtype: string, parts: Ref<string[]>): string {
  const boundary = "--_fish_" + randomUUID();
  let out =
    "Content-Type: multipart/" +
    subtype +
    '; boundary="' +
    boundary +
    '"\r\n\r\n';
  for (const p of parts) out += "--" + boundary + "\r\n" + p + "\r\n";
  return out + "--" + boundary + "--";
}

function attachmentPart(
  att: Ref<Attachment>,
): { inline: boolean; mime: string } throws TypeError | IoError {
  const rawName =
    att.filename !== undefined
      ? att.filename
      : att.path !== undefined
        ? fileBasename(att.path)
        : "";
  const dispParams = filenameParams(rawName);
  const ct =
    att.contentType !== undefined
      ? validateContentType(att.contentType)
      : inferContentType(rawName);
  const rawCid = att.cid !== undefined ? att.cid : att.contentId;
  const cid = rawCid !== undefined ? validateCid(rawCid) : undefined;
  let bytes: u8[];
  if (att.content !== undefined) {
    const content = att.content.clone();
    bytes =
      typeof content === "string"
        ? new TextEncoder().encode(content)
        : content;
  } else if (att.path !== undefined) {
    bytes = readFileSync(att.path);
  } else {
    throw new TypeError("an email attachment needs content or path");
  }
  const inline = cid !== undefined;
  let mime =
    "Content-Type: " +
    ct +
    "\r\nContent-Disposition: " +
    (inline ? "inline" : "attachment") +
    dispParams +
    "\r\n";
  if (cid !== undefined) mime += "Content-ID: <" + cid + ">\r\n";
  mime += "Content-Transfer-Encoding: base64\r\n\r\n" + wrapBase64(bytes);
  return { inline: inline, mime: mime };
}

// The addresses in a list, split at commas outside quotes and angle brackets.
export function addresses(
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
export function bare(address: string): string throws TypeError {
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
  const encoded = wrapBase64(new TextEncoder().encode(body));
  return (
    "Content-Type: " +
    type +
    "; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" +
    encoded
  );
}

// The message as DATA sends it, before dot-stuffing.
export function compose(
  m: Ref<MailOptions>,
  messageId: string,
): string throws TypeError | IoError {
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
  let entity: string;
  if (text !== undefined && html !== undefined) {
    const altParts: string[] = [
      part("text/plain", text),
      part("text/html", html),
    ];
    entity = multipart("alternative", altParts);
  } else if (html !== undefined) {
    entity = part("text/html", html);
  } else {
    entity = part("text/plain", text ?? "");
  }
  const atts = m.attachments.clone();
  if (atts !== undefined && atts.length > 0) {
    let inlineParts: string[] = [];
    let regularParts: string[] = [];
    for (const att of atts) {
      const built = attachmentPart(att);
      if (built.inline) inlineParts.push(built.mime);
      else regularParts.push(built.mime);
    }
    if (inlineParts.length > 0) {
      let relParts: string[] = [entity];
      for (const p of inlineParts) relParts.push(p);
      entity = multipart("related", relParts);
    }
    if (regularParts.length > 0) {
      let mixParts: string[] = [entity];
      for (const p of regularParts) mixParts.push(p);
      entity = multipart("mixed", mixParts);
    }
  }
  return head + entity + "\r\n";
}

// The message with each line starting with a dot given another, then the line DATA ends at.
export function stuffed(message: string): string {
  let lines = message.split("\r\n");
  if (lines.length > 0 && lines[lines.length - 1] === "") lines.pop();
  let out = "";
  for (const line of lines)
    out += (line.startsWith(".") ? "." : "") + line + "\r\n";
  return out + ".\r\n";
}
