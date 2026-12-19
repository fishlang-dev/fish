// YAML read into the JSON value it describes, for the block and flow styles OpenAPI documents are
// written in: mappings, sequences, plain, quoted and block scalars, comments, and flow
// collections, scalars resolved by YAML 1.2's core schema.
// ponytail: anchors, aliases, tags and more than one document are refused by name; read them when a
// real document needs them.

export class YamlError extends Error {
  line: usize;

  constructor(message: string, line: usize) {
    super(`line ${line + 1}: ${message}`);
    this.name = "YamlError";
    this.line = line;
  }
}

function indentOf(line: string): usize {
  let n: usize = 0;
  while (line.charAt(n as i64) === " ") n++;
  return n;
}

// A line of nothing but space, or of a comment.
function blank(line: string): boolean {
  const t = line.trim();
  return t === "" || t.startsWith("#");
}

function spaceAt(text: string, i: i64): boolean {
  const c = text.charAt(i);
  return c === "" || c === " " || c === "\t" || c === "\n";
}

function entryOf(text: string): boolean {
  return text.startsWith("-") && spaceAt(text, 1);
}

// The index just past the quoted scalar starting at `start`, or -1 when it isn't closed.
function quotedEnd(text: string, start: i64): i64 {
  const q = text.charAt(start);
  let i = start + 1;
  while (i < (text.length as i64)) {
    const c = text.charAt(i);
    if (q === '"' && c === "\\") i += 2;
    else if (q === "'" && c === "'" && text.charAt(i + 1) === "'") i += 2;
    else if (c === q) return i + 1;
    else i++;
  }
  return -1;
}

// Where the `:` of a block mapping's `key: value` line is, or -1 when `text` isn't one.
function colonOf(text: string): i64 {
  const first = text.charAt(0);
  if (first === '"' || first === "'") {
    let i = quotedEnd(text, 0);
    if (i < 0) return -1;
    while (text.charAt(i) === " ") i++;
    return text.charAt(i) === ":" && spaceAt(text, i + 1) ? i : -1;
  }
  if (
    first === "[" ||
    first === "{" ||
    first === "#" ||
    first === "|" ||
    first === ">" ||
    entryOf(text)
  )
    return -1;
  for (let i: i64 = 0; i < (text.length as i64); i++) {
    const c = text.charAt(i);
    if (c === "#" && i > 0 && spaceAt(text, i - 1)) return -1;
    if (c === ":" && spaceAt(text, i + 1)) return i;
  }
  return -1;
}

// A plain scalar's value by YAML 1.2's core schema: null, a boolean, a number, else the text.
function resolved(text: string): Json {
  if (
    text === "" ||
    text === "~" ||
    text === "null" ||
    text === "Null" ||
    text === "NULL"
  )
    return null;
  if (text === "true" || text === "True" || text === "TRUE") return true;
  if (text === "false" || text === "False" || text === "FALSE") return false;
  if (/^[-+]?([0-9]+|\.[0-9]+|[0-9]+\.[0-9]*)([eE][-+]?[0-9]+)?$/.test(text))
    return Number(text);
  return text;
}

// Lines of a multi-line scalar folded as YAML folds them: a single break is a space, and each
// empty line between two is a line feed of its own.
function folded(lines: Ref<string[]>): string {
  let out = "";
  let breaks: usize = 0;
  let started = false;
  for (const raw of lines) {
    const line = raw.trim();
    if (line === "") {
      if (started) breaks++;
      continue;
    }
    if (started) out += breaks === 0 ? " " : "\n".repeat(breaks);
    out += line;
    breaks = 0;
    started = true;
  }
  return out;
}

// A scalar or flow collection written on one line or more: plain, quoted, `[...]` or `{...}`.
class FlowReader {
  src: string;
  at: i64 = 0;
  first: usize;

  constructor(src: string, first: usize) {
    this.src = src;
    this.first = first;
  }

  error(this: Ref<this>, message: string): YamlError {
    let line = this.first;
    for (let i: i64 = 0; i < this.at && i < (this.src.length as i64); i++)
      if (this.src.charAt(i) === "\n") line++;
    return new YamlError(message, line);
  }

  char(this: Ref<this>): string {
    return this.src.charAt(this.at);
  }

  // Past space, line breaks and comments.
  space(this: Mut<this>) {
    while (this.at < (this.src.length as i64)) {
      const c = this.char();
      if (c === " " || c === "\t" || c === "\n") this.at++;
      else if (c === "#" && (this.at === 0 || spaceAt(this.src, this.at - 1))) {
        while (this.at < (this.src.length as i64) && this.char() !== "\n")
          this.at++;
      } else return;
    }
  }

  // The whole text as one value, nothing after it but space and comments.
  /** @throws {YamlError} */
  whole(this: Mut<this>): Json {
    this.space();
    const v = this.value(false);
    this.space();
    if (this.at < (this.src.length as i64))
      throw this.error(`expected the end of the value before '${this.char()}'`);
    return v;
  }

  /** @throws {YamlError} */
  value(this: Mut<this>, flow: boolean): Json {
    this.space();
    const c = this.char();
    if (c === "[") return this.sequence();
    if (c === "{") return this.mapping();
    if (c === '"' || c === "'") return this.quoted();
    if (c === "&" || c === "*" || c === "!")
      throw this.error(
        "anchors, aliases and tags aren't read; write the value out in full",
      );
    return resolved(this.plain(flow));
  }

  /** @throws {YamlError} */
  sequence(this: Mut<this>): Json {
    this.at++;
    let out: Json[] = [];
    while (true) {
      this.space();
      if (this.char() === "]") break;
      out.push(this.value(true));
      this.space();
      if (this.char() === ",") this.at++;
      else if (this.char() !== "]")
        throw this.error("expected ',' or ']' in this sequence");
    }
    this.at++;
    return out;
  }

  /** @throws {YamlError} */
  mapping(this: Mut<this>): Json {
    this.at++;
    let out = new Map<string, Json>();
    while (true) {
      this.space();
      if (this.char() === "}") break;
      const c = this.char();
      const name =
        c === '"' || c === "'" ? `${this.quoted()}` : this.plain(true);
      this.space();
      let v: Json = null;
      if (this.char() === ":") {
        this.at++;
        this.space();
        if (this.char() !== "," && this.char() !== "}") v = this.value(true);
      }
      out.set(name, v);
      this.space();
      if (this.char() === ",") this.at++;
      else if (this.char() !== "}")
        throw this.error("expected ',' or '}' in this mapping");
    }
    this.at++;
    return out;
  }

  // A plain scalar's text, folded; in a flow collection it ends at `,`, `]`, `}` or a `: `.
  plain(this: Mut<this>, flow: boolean): string {
    const start = this.at;
    while (this.at < (this.src.length as i64)) {
      const c = this.char();
      if (c === "#" && spaceAt(this.src, this.at - 1)) break;
      if (flow && (c === "," || c === "]" || c === "}")) break;
      if (
        flow &&
        c === ":" &&
        (spaceAt(this.src, this.at + 1) ||
          ",]}".includes(this.src.charAt(this.at + 1)))
      )
        break;
      this.at++;
    }
    return folded(this.src.slice(start, this.at).split("\n"));
  }

  // A single- or double-quoted scalar, its escapes read and its line breaks folded.
  /** @throws {YamlError} */
  quoted(this: Mut<this>): string {
    const q = this.char();
    this.at++;
    let out = "";
    while (true) {
      if (this.at >= (this.src.length as i64))
        throw this.error("this quoted scalar isn't closed");
      const c = this.char();
      if (c === q) {
        if (q === "'" && this.src.charAt(this.at + 1) === "'") {
          out += "'";
          this.at += 2;
          continue;
        }
        this.at++;
        return out;
      }
      if (c === "\n") {
        out = out.trimEnd();
        let breaks: usize = 0;
        while (
          this.char() === "\n" ||
          this.char() === " " ||
          this.char() === "\t"
        ) {
          if (this.char() === "\n") breaks++;
          this.at++;
        }
        out += breaks === 1 ? " " : "\n".repeat(breaks - 1);
        continue;
      }
      if (q === '"' && c === "\\") {
        out += this.escape();
        continue;
      }
      out += c;
      this.at++;
    }
  }

  /** @throws {YamlError} */
  escape(this: Mut<this>): string {
    const e = this.src.charAt(this.at + 1);
    this.at += 2;
    if (e === "\n") {
      while (this.char() === " " || this.char() === "\t") this.at++;
      return "";
    }
    const simple = ESCAPES.get(e);
    if (simple !== undefined) return simple!;
    const digits = e === "x" ? 2 : e === "u" ? 4 : e === "U" ? 8 : 0;
    const hex = this.src.slice(this.at, this.at + digits);
    if (
      digits === 0 ||
      !/^[0-9A-Fa-f]+$/.test(hex) ||
      hex.length !== (digits as usize)
    )
      throw this.error(`'\\${e}' isn't an escape a double-quoted scalar has`);
    this.at += digits;
    const code = parseInt(hex, 16)!;
    if (code > 0x10ffff)
      throw this.error(`'\\${e}${hex}' is past the last Unicode code point`);
    return String.fromCodePoint(code as u32);
  }
}

const ESCAPES = new Map<string, string>([
  ["0", "\0"],
  ["a", "\x07"],
  ["b", "\b"],
  ["t", "\t"],
  ["\t", "\t"],
  ["n", "\n"],
  ["v", "\v"],
  ["f", "\f"],
  ["r", "\r"],
  ["e", "\x1b"],
  [" ", " "],
  ['"', '"'],
  ["/", "/"],
  ["\\", "\\"],
  ["N", "\u0085"],
  ["_", " "],
  ["L", " "],
  ["P", " "],
]);

// Block structure, a line at a time: a node's lines are those indented past its parent's.
class YamlReader {
  lines: string[];
  at: usize = 0;

  constructor(text: string) {
    this.lines = text.replaceAll("\r\n", "\n").split("\n");
  }

  skip(this: Mut<this>) {
    while (this.at < this.lines.length && blank(this.lines[this.at]!))
      this.at++;
  }

  // The node whose lines are indented `min` or more, or null when the next line is indented less.
  /** @throws {YamlError} */
  node(this: Mut<this>, min: usize): Json {
    this.skip();
    if (this.at >= this.lines.length) return null;
    const line = this.lines[this.at]!;
    const col = indentOf(line);
    if (col < min) return null;
    const text = line.slice(col as i64);
    if (text.startsWith("\t"))
      throw new YamlError("YAML indents with spaces, not tabs", this.at);
    if (entryOf(text)) return this.sequence(col);
    if (colonOf(text) >= 0) return this.mapping(col);
    return this.after(text, col, false);
  }

  /** @throws {YamlError} */
  sequence(this: Mut<this>, col: usize): Json {
    let out: Json[] = [];
    while (true) {
      this.skip();
      if (this.at >= this.lines.length) break;
      const line = this.lines[this.at]!;
      const c = indentOf(line);
      const text = line.slice(c as i64);
      if (text.startsWith("\t"))
        throw new YamlError("YAML indents with spaces, not tabs", this.at);
      if (c > col)
        throw new YamlError(
          "this line is indented past the sequence it's in",
          this.at,
        );
      if (c < col || !entryOf(text)) break;
      const rest = text.slice(1);
      const body = rest.trimStart();
      // A mapping or sequence starting on the entry's own line continues on the lines below it,
      // indented to where it starts.
      if (entryOf(body) || colonOf(body) >= 0) {
        this.lines[this.at] =
          `${" ".repeat(col + 1 + rest.length - body.length)}${body}`;
        out.push(this.node(col + 1));
      } else out.push(this.after(rest, col, false));
    }
    return out;
  }

  /** @throws {YamlError} */
  mapping(this: Mut<this>, col: usize): Json {
    let out = new Map<string, Json>();
    while (true) {
      this.skip();
      if (this.at >= this.lines.length) break;
      const line = this.lines[this.at]!;
      const c = indentOf(line);
      if (c < col) break;
      if (c > col)
        throw new YamlError(
          "this line is indented past the mapping it's in",
          this.at,
        );
      const text = line.slice(col as i64);
      if (text.startsWith("\t"))
        throw new YamlError("YAML indents with spaces, not tabs", this.at);
      const colon = colonOf(text);
      if (colon < 0) {
        if (entryOf(text))
          throw new YamlError(
            "a sequence entry can't stand among a mapping's keys; indent it under its key",
            this.at,
          );
        throw new YamlError("expected a 'key: value' line here", this.at);
      }
      const written = text.slice(0, colon).trimEnd();
      let reader = new FlowReader(written, this.at);
      const name =
        written.startsWith('"') || written.startsWith("'")
          ? reader.quoted()
          : written;
      if (name === "<<")
        throw new YamlError(
          "merge keys aren't read; write the mapping out in full",
          this.at,
        );
      out.set(name, this.after(text.slice(colon + 1), col, true));
    }
    return out;
  }

  // The value written after a key's `:` or an entry's `-` on the line at `at`, its parent at `col`:
  // a block scalar, a node on the lines below, or a value on this line and those indented past
  // `col`. Under a key, a sequence may sit at the key's own indent.
  /** @throws {YamlError} */
  after(this: Mut<this>, rest: string, col: usize, keyed: boolean): Json {
    const first = this.at;
    const t = rest.trim();
    this.at++;
    if (t === "" || t.startsWith("#")) {
      this.skip();
      if (this.at >= this.lines.length) return null;
      const line = this.lines[this.at]!;
      const c = indentOf(line);
      if (c > col) return this.node(col + 1);
      if (keyed && c === col && entryOf(line.slice(c as i64)))
        return this.sequence(col);
      return null;
    }
    if (t.startsWith("|") || t.startsWith(">"))
      return this.block(t, col, first);
    let text = rest;
    // Continuation lines, and empty lines between them.
    let end = this.at;
    while (end < this.lines.length) {
      const line = this.lines[end]!;
      if (line.trim() !== "" && indentOf(line) <= col) break;
      end++;
      if (line.trim() !== "") {
        while (this.at < end) {
          text += `\n${this.lines[this.at]!}`;
          this.at++;
        }
      }
    }
    return new FlowReader(text, first).whole();
  }

  // A `|` literal or `>` folded block scalar, its header `head`, its lines those indented past `col`.
  /** @throws {YamlError} */
  block(this: Mut<this>, head: string, col: usize, first: usize): Json {
    const m = /^([|>])([-+]?)([1-9]?)([-+]?)\s*(#.*)?$/.exec(head);
    if (m === null)
      throw new YamlError(`'${head}' isn't a block scalar's header`, first);
    const literal = m![1] === "|";
    const chomp = `${m![2]}${m![4]}`;
    const given = m![3];
    let indent: usize =
      given !== "" ? col + ((parseInt(given) ?? 1) as usize) : 0;
    let lines: string[] = [];
    while (this.at < this.lines.length) {
      const line = this.lines[this.at]!;
      if (line.trim() === "") {
        lines.push("");
        this.at++;
        continue;
      }
      const c = indentOf(line);
      if (indent === 0) indent = c;
      if (c < indent || c <= col) break;
      lines.push(line.slice(indent as i64));
      this.at++;
    }
    // Empty lines after the last are the chomping's to keep or drop, and the next node's to skip.
    let trailing: usize = 0;
    while (lines.length > 0 && lines[lines.length - 1]! === "") {
      lines.pop();
      trailing++;
    }
    let body = "";
    if (literal) body = lines.join("\n");
    else {
      for (let i: usize = 0; i < lines.length; i++) {
        const line = lines[i]!;
        if (i > 0) {
          const prev = lines[i - 1]!;
          if (line === "") body += "\n";
          else if (
            prev !== "" &&
            !line.startsWith(" ") &&
            !prev.startsWith(" ")
          )
            body += " ";
          else if (prev !== "" || line.startsWith(" ")) body += "\n";
        }
        body += line;
      }
    }
    if (chomp === "-" || lines.length === 0)
      return chomp === "+" ? "\n".repeat(trailing) : body;
    return chomp === "+" ? `${body}\n${"\n".repeat(trailing)}` : `${body}\n`;
  }
}

// The JSON value the YAML document `text` describes.
/** @throws {YamlError} */
export function parseYaml(text: string): Json {
  let r = new YamlReader(text);
  r.skip();
  while (r.at < r.lines.length && r.lines[r.at]!.startsWith("%")) {
    r.at++;
    r.skip();
  }
  if (
    r.at < r.lines.length &&
    (r.lines[r.at]! === "---" || r.lines[r.at]!.startsWith("--- "))
  ) {
    const rest = r.lines[r.at]!.slice(3).trim();
    if (rest !== "" && !rest.startsWith("#"))
      throw new YamlError(
        "write the document's value on the line after '---'",
        r.at,
      );
    r.at++;
  }
  // The document ends at `...` or at the `---` starting another.
  for (let i = r.at; i < r.lines.length; i++) {
    const line = r.lines[i]!;
    if (line === "---" || line.startsWith("--- "))
      throw new YamlError("only one document is read; this file holds more", i);
    if (line === "..." || line.startsWith("... ")) {
      r.lines = r.lines.slice(0, i as i64);
      break;
    }
  }
  const value = r.node(0);
  r.skip();
  if (r.at < r.lines.length)
    throw new YamlError(
      "this line is indented less than the value it follows, or doesn't belong to it",
      r.at,
    );
  return value;
}
