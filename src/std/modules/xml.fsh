// XML 1.0, imported as std:xml: XmlParser reads text fed in any pieces into events, and XmlBuilder
// writes elements with their text and attribute values escaped. A document type declaration is
// refused unless the parser is given `allowDtd`, and even then nothing it declares is expanded, so
// no entity reaches outside the document or grows it.

export class XmlError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "XmlError";
  }
}

export type XmlAttribute = { name: string; value: string };

export type XmlEventKind =
  "open" | "close" | "text" | "cdata" | "comment" | "pi" | "doctype";

// One thing the parser read. `name` is an element's or a processing instruction's; `text` is the
// decoded text, a CDATA section's or comment's content, an instruction's data, or a doctype as
// written. A self-closing tag is an `open` with `selfClosing` followed by its `close`.
export class XmlEvent {
  kind: XmlEventKind;
  name: string;
  attributes: XmlAttribute[];
  text: string;
  selfClosing: boolean;

  constructor(
    kind: XmlEventKind,
    name: string,
    attributes: XmlAttribute[],
    text: string,
    selfClosing: boolean,
  ) {
    this.kind = kind;
    this.name = name;
    this.attributes = attributes;
    this.text = text;
    this.selfClosing = selfClosing;
  }

  // An attribute's value, or null when the element has none of that name.
  attribute(name: string): string | null {
    for (const a of this.attributes) if (a.name === name) return a.value;
    return null;
  }
}

export type XmlOptions = { allowDtd?: boolean };

// Events from text fed in any pieces. Text is held until the next `<` or the end, so a run of
// text is one event however it was fed. Whitespace outside the root element gives no event.
export class XmlParser {
  private buf: string = "";
  private line: i64 = 1;
  private col: i64 = 1;
  private consumed: boolean = false;
  private stack: string[] = [];
  private rootSeen: boolean = false;
  private rootDone: boolean = false;
  private doctypeSeen: boolean = false;
  private allowDtd: boolean;
  private events: XmlEvent[] = [];

  constructor(options: XmlOptions = {}) {
    this.allowDtd = options.allowDtd === true;
  }

  // The events `text` completes.
  feed(this: Mut<this>, text: string): XmlEvent[] throws XmlError {
    this.buf += text;
    this.drain(false);
    return this.taken();
  }

  // The rest of the events, once the document has ended; it must have had one root, now closed.
  end(this: Mut<this>): XmlEvent[] throws XmlError {
    this.drain(true);
    if (this.stack.length > 0)
      throw this.fail(
        `<${this.stack[this.stack.length - 1]!}> is never closed`,
      );
    if (!this.rootSeen) throw this.fail("the document has no root element");
    return this.taken();
  }

  private taken(this: Mut<this>): XmlEvent[] {
    const done = this.events.clone();
    this.events = [];
    return done;
  }

  private fail(message: string): XmlError {
    return new XmlError(`${this.line}:${this.col}: ${message}`);
  }

  private drain(this: Mut<this>, final: boolean): void throws XmlError {
    const b = this.buf;
    const n = b.length as i64;
    let pos: i64 = 0;
    if (!this.consumed && b.startsWith("﻿")) pos = 1;
    while (pos < n) {
      if (b.charAt(pos) !== "<") {
        const lt = b.indexOf("<", pos);
        if (lt < 0 && !final) break;
        const raw = b.slice(pos, lt < 0 ? n : lt);
        this.text(raw);
        this.advance(raw);
        pos = lt < 0 ? n : lt;
        continue;
      }
      const end = this.markupEnd(b, pos);
      if (end < 0) {
        if (final)
          throw this.fail(`${describe(b.slice(pos, pos + 9))} is never closed`);
        break;
      }
      const m = b.slice(pos, end);
      this.markup(m);
      this.advance(m);
      pos = end;
    }
    this.buf = b.slice(pos);
  }

  // Where the markup starting at `pos` ends, or -1 when the text so far doesn't reach its end.
  private markupEnd(b: string, pos: i64): i64 throws XmlError {
    const head = b.slice(pos, pos + 9);
    if (head.startsWith("<!--")) return after(b, "-->", pos + 4);
    if (head.startsWith("<![CDATA[")) return after(b, "]]>", pos + 9);
    if (head.startsWith("<?")) return after(b, "?>", pos + 2);
    if (head.startsWith("<!DOCTYPE")) {
      if (!this.allowDtd)
        throw this.fail(
          "document type declarations are refused; pass { allowDtd: true } to read past one",
        );
      return doctypeEnd(b, pos + 9);
    }
    if (head.startsWith("<!")) {
      if (
        head.length < 9 &&
        ("<!--".startsWith(head) ||
          "<![CDATA[".startsWith(head) ||
          "<!DOCTYPE".startsWith(head))
      )
        return -1;
      throw this.fail(
        `${JSON.stringify(head)} starts no markup XML allows here`,
      );
    }
    return tagEnd(b, pos + 1);
  }

  private advance(this: Mut<this>, s: string): void {
    this.consumed = true;
    const nl = s.lastIndexOf("\n");
    if (nl < 0) {
      this.col += s.length as i64;
      return;
    }
    this.line += (s.split("\n").length as i64) - 1;
    this.col = (s.length as i64) - nl;
  }

  private emit(
    this: Mut<this>,
    kind: XmlEventKind,
    name: string,
    attributes: XmlAttribute[],
    text: string,
    selfClosing: boolean,
  ): void {
    this.events.push(new XmlEvent(kind, name, attributes, text, selfClosing));
  }

  private text(this: Mut<this>, raw: string): void throws XmlError {
    if (this.stack.length === 0) {
      if (raw.trim() !== "")
        throw this.fail(
          `text ${JSON.stringify(raw.trim().slice(0, 20))} outside the root element`,
        );
      return;
    }
    if (raw.includes("]]>")) throw this.fail('"]]>" in text; write "]]&gt;"');
    this.emit("text", "", [], this.decode(lines(raw)), false);
  }

  private markup(this: Mut<this>, m: string): void throws XmlError {
    if (m.startsWith("<!--")) {
      const body = m.slice(4, -3);
      if (body.includes("--") || body.endsWith("-"))
        throw this.fail('a comment holds "--"');
      this.emit("comment", "", [], body, false);
    } else if (m.startsWith("<![CDATA[")) {
      if (this.stack.length === 0)
        throw this.fail("a CDATA section outside the root element");
      this.emit("cdata", "", [], lines(m.slice(9, -3)), false);
    } else if (m.startsWith("<?")) {
      this.instruction(m.slice(2, -2));
    } else if (m.startsWith("<!DOCTYPE")) {
      if (this.doctypeSeen || this.rootSeen)
        throw this.fail(
          "a document type declaration after the first element or another declaration",
        );
      this.doctypeSeen = true;
      this.emit("doctype", "", [], m, false);
    } else if (m.startsWith("</")) {
      this.closeTag(m.slice(2, -1).trimEnd());
    } else {
      this.openTag(m.slice(1, -1));
    }
  }

  private instruction(this: Mut<this>, body: string): void throws XmlError {
    const ws = firstSpace(body, 0);
    const target = body.slice(0, ws);
    if (!isName(target))
      throw this.fail(
        `${JSON.stringify(target)} is not a processing instruction's name`,
      );
    if (target.toLowerCase() === "xml") {
      if (this.consumed || target !== "xml")
        throw this.fail(
          "the XML declaration must come first, written <?xml ...?>",
        );
      return;
    }
    this.emit("pi", target, [], body.slice(ws).trimStart(), false);
  }

  private closeTag(this: Mut<this>, name: string): void throws XmlError {
    if (this.stack.length === 0)
      throw this.fail(`</${name}> closes no element`);
    const open = this.stack[this.stack.length - 1]!;
    if (open !== name) throw this.fail(`</${name}> closes <${open}>`);
    this.stack.pop();
    if (this.stack.length === 0) this.rootDone = true;
    this.emit("close", name, [], "", false);
  }

  private openTag(this: Mut<this>, inner: string): void throws XmlError {
    const selfClosing = inner.endsWith("/");
    const body = selfClosing ? inner.slice(0, -1) : inner;
    const n = body.length as i64;
    let i = nameEnd(body, 0);
    const name = body.slice(0, i);
    if (!isName(name))
      throw this.fail(`${JSON.stringify(name)} is not an element name`);
    let attributes: XmlAttribute[] = [];
    let seen = new Set<string>();
    while (true) {
      const j = skipSpace(body, i);
      if (j >= n) break;
      if (j === i)
        throw this.fail(`<${name}>: attributes are separated by whitespace`);
      i = nameEnd(body, j);
      const attr = body.slice(j, i);
      if (!isName(attr))
        throw this.fail(
          `<${name}>: ${JSON.stringify(attr)} is not an attribute name`,
        );
      i = skipSpace(body, i);
      if (body.charAt(i) !== "=")
        throw this.fail(`<${name}>: attribute '${attr}' has no value`);
      i = skipSpace(body, i + 1);
      const q = body.charAt(i);
      if (q !== '"' && q !== "'")
        throw this.fail(`<${name}>: attribute '${attr}''s value is not quoted`);
      const close = body.indexOf(q, i + 1);
      const raw = body.slice(i + 1, close);
      if (raw.includes("<"))
        throw this.fail(
          `<${name}>: attribute '${attr}''s value holds "<"; write "&lt;"`,
        );
      if (seen.has(attr))
        throw this.fail(`<${name}>: attribute '${attr}' is given twice`);
      seen.add(attr.clone());
      attributes.push({
        name: attr,
        value: this.decode(
          lines(raw).replaceAll("\n", " ").replaceAll("\t", " "),
        ),
      });
      i = close + 1;
    }
    if (this.rootDone)
      throw this.fail(
        `<${name}> after the root element; a document has one root`,
      );
    this.rootSeen = true;
    this.emit("open", name, attributes, "", selfClosing);
    if (selfClosing) {
      if (this.stack.length === 0) this.rootDone = true;
      this.emit("close", name, [], "", false);
    } else {
      this.stack.push(name);
    }
  }

  // Text with its entity and character references replaced. Only XML's five entities exist,
  // since no DTD's declarations are read.
  private decode(raw: string): string throws XmlError {
    if (!raw.includes("&")) return raw;
    let out = "";
    let i: i64 = 0;
    while (true) {
      const amp = raw.indexOf("&", i);
      if (amp < 0) break;
      out += raw.slice(i, amp);
      const semi = raw.indexOf(";", amp);
      if (semi < 0)
        throw this.fail('an "&" that starts no reference; write "&amp;"');
      out += this.reference(raw.slice(amp + 1, semi));
      i = semi + 1;
    }
    return out + raw.slice(i);
  }

  private reference(ref: string): string throws XmlError {
    if (ref === "lt") return "<";
    if (ref === "gt") return ">";
    if (ref === "amp") return "&";
    if (ref === "quot") return '"';
    if (ref === "apos") return "'";
    if (!ref.startsWith("#"))
      throw this.fail(
        `unknown entity &${ref}; only &lt; &gt; &amp; &quot; and &apos; are defined`,
      );
    const hex = ref.startsWith("#x");
    const digits = ref.slice(hex ? 2 : 1);
    const ok = hex
      ? /^[0-9a-fA-F]{1,6}$/.test(digits)
      : /^[0-9]{1,7}$/.test(digits);
    const c = ok ? (parseInt(digits, hex ? 16 : 10) ?? -1) : -1;
    if (!isChar(c)) throw this.fail(`&${ref}; is not a character XML allows`);
    return String.fromCodePoint(c as u32);
  }
}

// Every event of a whole document.
export function parseXml(
  text: string,
  options: XmlOptions = {},
): XmlEvent[] throws XmlError {
  let parser = new XmlParser(options);
  const out = parser.feed(text);
  return out.concat(parser.end());
}

// Text with XML's markup characters escaped, safe in element text and quoted attribute values.
export function escapeXml(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;")
    .replaceAll("\r", "&#13;");
}

// A document written element by element. Text and attribute values are escaped, names are
// checked, and build() refuses a document with an element still open.
export class XmlBuilder {
  private out: string = "";
  private stack: string[] = [];

  // The `<?xml version="1.0" encoding="UTF-8"?>` line; it must come first.
  declaration(this: Mut<this>): void throws XmlError {
    if (this.out !== "")
      throw new XmlError("the XML declaration must come first");
    this.out = '<?xml version="1.0" encoding="UTF-8"?>\n';
  }

  open(
    this: Mut<this>,
    name: string,
    attributes: Record<string, string> = {},
  ): void throws XmlError {
    this.out += startTag(name, attributes) + ">";
    this.stack.push(name);
  }

  close(this: Mut<this>): void throws XmlError {
    const name = this.stack.pop();
    if (name === undefined) throw new XmlError("close() with no element open");
    this.out += `</${name!}>`;
  }

  // An element holding only `text`.
  element(
    this: Mut<this>,
    name: string,
    attributes: Record<string, string>,
    text: string,
  ): void throws XmlError {
    this.out +=
      startTag(name, attributes) + ">" + escapeXml(text) + `</${name}>`;
  }

  // A self-closing element.
  empty(
    this: Mut<this>,
    name: string,
    attributes: Record<string, string> = {},
  ): void throws XmlError {
    this.out += startTag(name, attributes) + "/>";
  }

  text(this: Mut<this>, text: string): void {
    this.out += escapeXml(text);
  }

  // A CDATA section; a "]]>" in the text is split across two sections.
  cdata(this: Mut<this>, text: string): void {
    this.out += "<![CDATA[" + text.replaceAll("]]>", "]]]]><![CDATA[>") + "]]>";
  }

  comment(this: Mut<this>, text: string): void throws XmlError {
    if (text.includes("--") || text.endsWith("-"))
      throw new XmlError('a comment can\'t hold "--" or end in "-"');
    this.out += `<!--${text}-->`;
  }

  // The document; every element opened must have been closed.
  build(): string throws XmlError {
    if (this.stack.length > 0)
      throw new XmlError(
        `<${this.stack[this.stack.length - 1]!}> is never closed`,
      );
    return this.out;
  }
}

function startTag(
  name: string,
  attributes: Ref<Record<string, string>>,
): string throws XmlError {
  if (!isName(name))
    throw new XmlError(`${JSON.stringify(name)} is not an element name`);
  let out = "<" + name;
  for (const [k, v] of Object.entries(attributes)) {
    if (!isName(k))
      throw new XmlError(`${JSON.stringify(k)} is not an attribute name`);
    out += ` ${k}="${escapeXml(v).replaceAll("\n", "&#10;").replaceAll("\t", "&#9;")}"`;
  }
  return out;
}

// What a reader of markup that never ended was looking at, for its error.
function describe(head: string): string {
  if (head.startsWith("<!--")) return "a comment";
  if (head.startsWith("<![CDATA[")) return "a CDATA section";
  if (head.startsWith("<?")) return "a processing instruction";
  if (head.startsWith("<!")) return "a declaration";
  return "a tag";
}

// Line ends as XML reads them: CRLF and a lone CR become LF.
function lines(s: string): string {
  return s.includes("\r")
    ? s.replaceAll("\r\n", "\n").replaceAll("\r", "\n")
    : s;
}

function after(b: string, close: string, from: i64): i64 {
  const at = b.indexOf(close, from);
  return at < 0 ? -1 : at + (close.length as i64);
}

// The `>` ending a tag, skipping any inside quoted attribute values.
function tagEnd(b: string, from: i64): i64 {
  const n = b.length as i64;
  let i = from;
  while (i < n) {
    const c = b.charAt(i);
    if (c === ">") return i + 1;
    if (c === '"' || c === "'") {
      const close = b.indexOf(c, i + 1);
      if (close < 0) return -1;
      i = close;
    }
    i += 1;
  }
  return -1;
}

// The `>` ending a doctype: outside quotes and after its internal subset's `]`.
function doctypeEnd(b: string, from: i64): i64 {
  const n = b.length as i64;
  let i = from;
  let subset = false;
  while (i < n) {
    const c = b.charAt(i);
    if (c === '"' || c === "'") {
      const close = b.indexOf(c, i + 1);
      if (close < 0) return -1;
      i = close;
    } else if (c === "[") {
      subset = true;
    } else if (c === "]") {
      subset = false;
    } else if (c === ">" && !subset) {
      return i + 1;
    }
    i += 1;
  }
  return -1;
}

function isSpace(c: string): boolean {
  return c === " " || c === "\t" || c === "\n" || c === "\r";
}

function skipSpace(s: string, from: i64): i64 {
  const n = s.length as i64;
  let i = from;
  while (i < n && isSpace(s.charAt(i))) i += 1;
  return i;
}

function firstSpace(s: string, from: i64): i64 {
  const n = s.length as i64;
  let i = from;
  while (i < n && !isSpace(s.charAt(i))) i += 1;
  return i;
}

// Where a name starting at `from` ends: at whitespace, "=", "/" or the end.
function nameEnd(s: string, from: i64): i64 {
  const n = s.length as i64;
  let i = from;
  while (i < n) {
    const c = s.charAt(i);
    if (isSpace(c) || c === "=" || c === "/") break;
    i += 1;
  }
  return i;
}

// XML's Name, its ASCII part exact; any non-ASCII character is allowed, which never includes a
// character markup uses.
function isName(s: string): boolean {
  return /^[A-Za-z_:\u0080-￿][A-Za-z0-9_:.\-\u0080-￿]*$/.test(s);
}

// XML 1.0's Char production.
function isChar(c: i64): boolean {
  return (
    c === 0x9 ||
    c === 0xa ||
    c === 0xd ||
    (c >= 0x20 && c <= 0xd7ff) ||
    (c >= 0xe000 && c <= 0xfffd) ||
    (c >= 0x10000 && c <= 0x10ffff)
  );
}
