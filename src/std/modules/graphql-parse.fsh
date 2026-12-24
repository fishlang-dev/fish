// GraphQL executable documents, as the October 2021 spec's grammar writes them. Selection sets
// are held in one list of the document's, named by index, so execution and validation can refer
// to one without copying it.

// A request the server refuses before running it, or a field that failed: its message and the
// source offset it is reported at, -1 for none.
export class GqlError extends Error {
  start: i64;
  constructor(message: string, start: i64) {
    super(message);
    this.name = "GqlError";
    this.start = start;
  }
}

// A value written in a document: a $variable, a literal, or a list or object of values. text is
// a variable's or enum's name, a number's digits, a string's decoded value, or "true"/"false";
// an object's field names are keys, its values items.
export class GqlValue {
  kind: string = "null";
  text: string = "";
  items: GqlValue[] = [];
  keys: string[] = [];
  start: i64 = 0;
}

export class GqlArg {
  name: string = "";
  value: GqlValue = new GqlValue();
  start: i64 = 0;
}

export class GqlDirective {
  name: string = "";
  args: GqlArg[] = [];
  start: i64 = 0;
}

// A field, a ...Fragment spread or an inline fragment. A field's key is its alias, else its name;
// set names its selection set in the document's sets, -1 for none; on is an inline fragment's
// type condition, "" for none.
export class GqlSelection {
  kind: string = "field";
  name: string = "";
  key: string = "";
  args: GqlArg[] = [];
  directives: GqlDirective[] = [];
  set: i64 = -1;
  on: string = "";
  start: i64 = 0;
}

// A variable's definition: its type written as GraphQL writes it, as "[Int!]!", and its default.
export class GqlVariable {
  name: string = "";
  type: string = "";
  hasDefault: boolean = false;
  value: GqlValue = new GqlValue();
  start: i64 = 0;
}

export class GqlOperation {
  kind: string = "query";
  name: string = "";
  variables: GqlVariable[] = [];
  directives: GqlDirective[] = [];
  set: i64 = 0;
  start: i64 = 0;
}

export class GqlFragment {
  name: string = "";
  on: string = "";
  directives: GqlDirective[] = [];
  set: i64 = 0;
  start: i64 = 0;
}

export class GqlDocument {
  // Where each line of the source starts.
  lines: i64[] = [];
  operations: GqlOperation[] = [];
  fragments: GqlFragment[] = [];
  // The places in fragments of the ones with each name.
  named: Map<string, i64[]> = new Map<string, i64[]>();
  sets: GqlSelection[][] = [];
  // How many values the source writes, those inside lists and input objects too, and what their
  // texts add.
  values: i64 = 0;
}

class GqlToken {
  kind: string = "eof";
  text: string = "";
  start: i64 = 0;
}

function gqlNameStart(c: string): boolean {
  return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c === "_";
}

function gqlNameChar(c: string): boolean {
  return gqlNameStart(c) || (c >= "0" && c <= "9");
}

function gqlDigit(c: string): boolean {
  return c >= "0" && c <= "9";
}

// How deep a document, and the objects of a response, may nest: as deep as JSON is read.
export const GQL_MAX_DEPTH: i64 = 512;

class GqlParser {
  src: string;
  at: i64 = 0;
  tok: GqlToken = new GqlToken();
  doc: GqlDocument = new GqlDocument();
  depth: i64 = 0;

  constructor(src: string) {
    this.src = src;
  }

  ch(this: Ref<this>, i: i64): string {
    return i < (this.src.length as i64) ? this.src.charAt(i) : "";
  }

  // Moves to the next token, past whitespace, commas, comments and a byte order mark.
  next(this: Mut<this>): void throws GqlError {
    const n = this.src.length as i64;
    while (this.at < n) {
      const c = this.src.charAt(this.at);
      if (
        c === " " ||
        c === "\t" ||
        c === "\n" ||
        c === "\r" ||
        c === "," ||
        c === "﻿"
      ) {
        this.at += 1;
      } else if (c === "#") {
        while (
          this.at < n &&
          this.src.charAt(this.at) !== "\n" &&
          this.src.charAt(this.at) !== "\r"
        )
          this.at += 1;
      } else {
        break;
      }
    }
    let t = new GqlToken();
    t.start = this.at;
    if (this.at >= n) {
      this.tok = t;
      return;
    }
    const c = this.src.charAt(this.at);
    if (c === ".") {
      if (this.ch(this.at + 1) !== "." || this.ch(this.at + 2) !== ".")
        throw new GqlError(
          'Syntax Error: Unexpected "."; did you mean the spread "..."?',
          this.at,
        );
      t.kind = "punct";
      t.text = "...";
      this.at += 3;
    } else if ("!$&()=:@[]{}|".includes(c)) {
      t.kind = "punct";
      t.text = c;
      this.at += 1;
    } else if (gqlNameStart(c)) {
      const from = this.at;
      while (this.at < n && gqlNameChar(this.src.charAt(this.at))) this.at += 1;
      t.kind = "name";
      t.text = this.src.slice(from, this.at);
    } else if (c === "-" || gqlDigit(c)) {
      this.number(t);
    } else if (c === '"') {
      t.kind = "string";
      if (this.ch(this.at + 1) === '"' && this.ch(this.at + 2) === '"')
        t.text = this.blockString();
      else t.text = this.string();
    } else {
      throw new GqlError(
        "Syntax Error: Unexpected character " + JSON.stringify(c) + ".",
        this.at,
      );
    }
    this.tok = t;
  }

  number(this: Mut<this>, t: Mut<GqlToken>): void throws GqlError {
    const from = this.at;
    if (this.ch(this.at) === "-") this.at += 1;
    if (this.ch(this.at) === "0") {
      this.at += 1;
      if (gqlDigit(this.ch(this.at)))
        throw new GqlError(
          "Syntax Error: Invalid number, unexpected digit after 0.",
          this.at,
        );
    } else {
      if (!gqlDigit(this.ch(this.at)))
        throw new GqlError(
          "Syntax Error: Invalid number, expected digit.",
          this.at,
        );
      while (gqlDigit(this.ch(this.at))) this.at += 1;
    }
    let float = false;
    if (this.ch(this.at) === ".") {
      float = true;
      this.at += 1;
      if (!gqlDigit(this.ch(this.at)))
        throw new GqlError(
          "Syntax Error: Invalid number, expected digit.",
          this.at,
        );
      while (gqlDigit(this.ch(this.at))) this.at += 1;
    }
    if (this.ch(this.at) === "e" || this.ch(this.at) === "E") {
      float = true;
      this.at += 1;
      if (this.ch(this.at) === "+" || this.ch(this.at) === "-") this.at += 1;
      if (!gqlDigit(this.ch(this.at)))
        throw new GqlError(
          "Syntax Error: Invalid number, expected digit.",
          this.at,
        );
      while (gqlDigit(this.ch(this.at))) this.at += 1;
    }
    const after = this.ch(this.at);
    if (after === "." || gqlNameStart(after))
      throw new GqlError(
        "Syntax Error: Invalid number, unexpected " +
          JSON.stringify(after) +
          ".",
        this.at,
      );
    t.kind = float ? "float" : "int";
    t.text = this.src.slice(from, this.at);
  }

  string(this: Mut<this>): string throws GqlError {
    const start = this.at;
    this.at += 1;
    let out = "";
    while (true) {
      const c = this.ch(this.at);
      if (c === "" || c === "\n" || c === "\r")
        throw new GqlError("Syntax Error: Unterminated string.", start);
      this.at += 1;
      if (c === '"') return out;
      if (c !== "\\") {
        out += c;
        continue;
      }
      const e = this.ch(this.at);
      this.at += 1;
      if (e === '"' || e === "\\" || e === "/") out += e;
      else if (e === "b") out += "\b";
      else if (e === "f") out += "\f";
      else if (e === "n") out += "\n";
      else if (e === "r") out += "\r";
      else if (e === "t") out += "\t";
      else if (e === "u") out += this.unicode();
      else
        throw new GqlError(
          "Syntax Error: Invalid character escape sequence: \\" + e + ".",
          this.at - 2,
        );
    }
    return out;
  }

  // \uXXXX, a surrogate pair of them, or \u{...}.
  unicode(this: Mut<this>): string throws GqlError {
    const at = this.at - 2;
    let code: i64 = 0;
    if (this.ch(this.at) === "{") {
      const close = this.src.indexOf("}", this.at);
      if (close < 0)
        throw new GqlError(
          "Syntax Error: Invalid Unicode escape sequence.",
          at,
        );
      code = gqlHex(this.src.slice(this.at + 1, close));
      this.at = close + 1;
    } else {
      code = gqlHex(this.src.slice(this.at, this.at + 4));
      this.at += 4;
      if (
        code >= 0xd800 &&
        code <= 0xdbff &&
        this.ch(this.at) === "\\" &&
        this.ch(this.at + 1) === "u"
      ) {
        const low = gqlHex(this.src.slice(this.at + 2, this.at + 6));
        if (low >= 0xdc00 && low <= 0xdfff) {
          this.at += 6;
          code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
        }
      }
    }
    if (code < 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff))
      throw new GqlError("Syntax Error: Invalid Unicode escape sequence.", at);
    return String.fromCodePoint(code as u32);
  }

  // A """block string""", its common indentation and blank first and last lines removed.
  blockString(this: Mut<this>): string throws GqlError {
    const start = this.at;
    this.at += 3;
    let raw = "";
    while (true) {
      if (this.at >= (this.src.length as i64))
        throw new GqlError("Syntax Error: Unterminated string.", start);
      if (this.src.startsWith('"""', this.at)) {
        this.at += 3;
        break;
      }
      if (this.src.startsWith('\\"""', this.at)) {
        raw += '"""';
        this.at += 4;
        continue;
      }
      raw += this.src.charAt(this.at);
      this.at += 1;
    }
    return gqlBlockValue(raw);
  }

  expect(this: Mut<this>, p: string): i64 throws GqlError {
    if (this.tok.kind !== "punct" || this.tok.text !== p)
      throw this.unexpected("Expected " + JSON.stringify(p));
    const at = this.tok.start;
    this.next();
    return at;
  }

  // Takes punctuation p if it is next.
  skip(this: Mut<this>, p: string): boolean throws GqlError {
    if (this.tok.kind === "punct" && this.tok.text === p) {
      this.next();
      return true;
    }
    return false;
  }

  // Goes one selection set, list or input object deeper, as far as the stack is sure to hold.
  nest(this: Mut<this>): void throws GqlError {
    this.depth += 1;
    if (this.depth > GQL_MAX_DEPTH)
      throw new GqlError(
        "Syntax Error: The document nests over " +
          String(GQL_MAX_DEPTH) +
          " levels deep.",
        this.tok.start,
      );
  }

  atEnd(this: Ref<this>): boolean {
    return this.tok.kind === "eof";
  }

  is(this: Ref<this>, p: string): boolean {
    return this.tok.kind === "punct" && this.tok.text === p;
  }

  unexpected(this: Ref<this>, wanted: string): GqlError {
    const found =
      this.tok.kind === "eof"
        ? "<EOF>"
        : this.tok.kind === "string"
          ? "string"
          : JSON.stringify(this.tok.text);
    return new GqlError(
      "Syntax Error: " + wanted + ", found " + found + ".",
      this.tok.start,
    );
  }

  name(this: Mut<this>): string throws GqlError {
    if (this.tok.kind !== "name") throw this.unexpected("Expected Name");
    const n = this.tok.text;
    this.next();
    return n;
  }

  document(this: Mut<this>): void throws GqlError {
    this.next();
    if (this.atEnd())
      throw this.unexpected("Unexpected <EOF>; a document needs an operation");
    while (!this.atEnd()) this.definition();
  }

  definition(this: Mut<this>): void throws GqlError {
    if (this.is("{")) {
      let op = new GqlOperation();
      op.start = this.tok.start;
      op.set = this.selectionSet();
      this.doc.operations.push(op);
      return;
    }
    if (this.tok.kind !== "name") throw this.unexpected("Unexpected");
    const word = this.tok.text;
    if (word === "fragment") {
      let f = new GqlFragment();
      f.start = this.tok.start;
      this.next();
      if (this.tok.kind === "name" && this.tok.text === "on")
        throw this.unexpected('Unexpected Name "on"; a fragment needs a name');
      f.name = this.name();
      if (this.tok.kind !== "name" || this.tok.text !== "on")
        throw this.unexpected('Expected "on"');
      this.next();
      f.on = this.name();
      f.directives = this.directives();
      f.set = this.selectionSet();
      const place = this.doc.fragments.length as i64;
      this.doc.named.getOrInsert(f.name.clone(), []).push(place);
      this.doc.fragments.push(f);
      return;
    }
    if (word !== "query" && word !== "mutation" && word !== "subscription") {
      if (
        word === "schema" ||
        word === "scalar" ||
        word === "type" ||
        word === "interface" ||
        word === "union" ||
        word === "enum" ||
        word === "input" ||
        word === "directive" ||
        word === "extend"
      )
        throw new GqlError(
          'Syntax Error: a request holds operations and fragments, not the type system definition "' +
            word +
            '".',
          this.tok.start,
        );
      throw this.unexpected("Unexpected");
    }
    let op = new GqlOperation();
    op.kind = word;
    op.start = this.tok.start;
    this.next();
    if (this.tok.kind === "name") op.name = this.name();
    if (this.skip("(")) {
      while (!this.skip(")")) op.variables.push(this.variable());
    }
    op.directives = this.directives();
    op.set = this.selectionSet();
    this.doc.operations.push(op);
  }

  variable(this: Mut<this>): GqlVariable throws GqlError {
    let v = new GqlVariable();
    v.start = this.expect("$");
    v.name = this.name();
    this.expect(":");
    v.type = this.typeRef();
    if (this.skip("=")) {
      v.hasDefault = true;
      v.value = this.value(true);
    }
    if (this.is("@")) this.directives();
    return v;
  }

  typeRef(this: Mut<this>): string throws GqlError {
    let t = "";
    if (this.is("[")) {
      this.nest();
      this.next();
      t = "[" + this.typeRef() + "]";
      this.depth -= 1;
      this.expect("]");
    } else {
      t = this.name();
    }
    if (this.skip("!")) t += "!";
    return t;
  }

  selectionSet(this: Mut<this>): i64 throws GqlError {
    if (this.is("{")) this.nest();
    this.expect("{");
    let list: GqlSelection[] = [];
    while (!this.skip("}")) list.push(this.selection());
    if (list.length === 0) throw this.unexpected("Expected Name");
    this.depth -= 1;
    this.doc.sets.push(list);
    return (this.doc.sets.length as i64) - 1;
  }

  selection(this: Mut<this>): GqlSelection throws GqlError {
    let s = new GqlSelection();
    s.start = this.tok.start;
    if (this.skip("...")) {
      if (this.tok.kind === "name" && this.tok.text !== "on") {
        s.kind = "spread";
        s.name = this.name();
        s.directives = this.directives();
        return s;
      }
      s.kind = "inline";
      if (this.tok.kind === "name") {
        this.next();
        s.on = this.name();
      }
      s.directives = this.directives();
      s.set = this.selectionSet();
      return s;
    }
    s.name = this.name();
    s.key = s.name;
    if (this.skip(":")) {
      s.name = this.name();
    }
    s.args = this.args(false);
    s.directives = this.directives();
    if (this.is("{")) s.set = this.selectionSet();
    return s;
  }

  args(this: Mut<this>, constant: boolean): GqlArg[] throws GqlError {
    let out: GqlArg[] = [];
    if (!this.skip("(")) return out;
    while (!this.skip(")")) {
      let a = new GqlArg();
      a.start = this.tok.start;
      a.name = this.name();
      this.expect(":");
      a.value = this.value(constant);
      out.push(a);
    }
    if (out.length === 0) throw this.unexpected("Expected Name");
    return out;
  }

  directives(this: Mut<this>): GqlDirective[] throws GqlError {
    let out: GqlDirective[] = [];
    while (this.is("@")) {
      let d = new GqlDirective();
      d.start = this.tok.start;
      this.next();
      d.name = this.name();
      d.args = this.args(false);
      out.push(d);
    }
    return out;
  }

  // A value; a constant one, as a variable's default is, can't name a variable.
  value(this: Mut<this>, constant: boolean): GqlValue throws GqlError {
    this.doc.values++;
    let v = new GqlValue();
    v.start = this.tok.start;
    const t = this.tok.kind;
    if (this.is("$")) {
      if (constant)
        throw this.unexpected("Unexpected variable in a constant value");
      this.next();
      v.kind = "variable";
      v.text = this.name();
    } else if (this.is("[")) {
      this.nest();
      this.next();
      v.kind = "list";
      while (!this.skip("]")) v.items.push(this.value(constant));
      this.depth -= 1;
    } else if (this.is("{")) {
      this.nest();
      this.next();
      v.kind = "object";
      while (!this.skip("}")) {
        v.keys.push(this.name());
        this.expect(":");
        v.items.push(this.value(constant));
      }
      this.depth -= 1;
    } else if (t === "int" || t === "float" || t === "string") {
      v.kind = t;
      v.text = this.tok.text;
      this.doc.values += gqlTextCount(v.text);
      this.next();
    } else if (t === "name") {
      const n = this.tok.text;
      v.kind =
        n === "true" || n === "false"
          ? "boolean"
          : n === "null"
            ? "null"
            : "enum";
      v.text = n;
      this.next();
    } else {
      throw this.unexpected("Unexpected");
    }
    return v;
  }
}

// How much a text adds to what a response takes: one for each 64 characters.
export function gqlTextCount(text: Ref<string>): i64 {
  return (text.length as i64) / 64;
}

function gqlHex(s: string): i64 {
  if (s.length === 0) return -1;
  let n: i64 = 0;
  for (const c of s) {
    const d = "0123456789abcdef".indexOf(c.toLowerCase());
    if (d < 0 || n > 0x10ffff) return -1;
    n = n * 16 + (d as i64);
  }
  return n;
}

// The spec's BlockStringValue: lines split on any line break, the common indentation of all but
// the first removed, and leading and trailing blank lines dropped.
function gqlBlockValue(raw: string): string {
  const lines = raw.replaceAll("\r\n", "\n").replaceAll("\r", "\n").split("\n");
  let common: i64 = -1;
  let first = true;
  for (const line of lines) {
    if (first) {
      first = false;
      continue;
    }
    let indent: i64 = 0;
    while (
      indent < (line.length as i64) &&
      (line.charAt(indent) === " " || line.charAt(indent) === "\t")
    )
      indent += 1;
    if (indent < (line.length as i64) && (common < 0 || indent < common))
      common = indent;
  }
  let kept: string[] = [];
  first = true;
  for (const line of lines) {
    kept.push(!first && common > 0 ? line.slice(common) : line.clone());
    first = false;
  }
  while (kept.length > 0 && kept[kept.length - 1].trim().length === 0)
    kept.pop();
  let blank: usize = 0;
  while (blank < kept.length && kept[blank].trim().length === 0) blank++;
  return kept.slice(blank as i64).join("\n");
}

// Parses a request's document.
export function parseGraphql(source: string): GqlDocument throws GqlError {
  let p = new GqlParser(source);
  p.document();
  p.doc.lines = gqlLines(source);
  return p.doc;
}

// Where each line of source starts.
export function gqlLines(source: string): i64[] {
  let lines: i64[] = [0];
  for (let i: i64 = 0; i < (source.length as i64); i++) {
    const c = source.charAt(i);
    if (c === "\n" || (c === "\r" && source.charAt(i + 1) !== "\n"))
      lines.push(i + 1);
  }
  return lines;
}

// 1-based line and column of a source offset, as an error's locations give them.
export function gqlLocation(lines: Ref<i64[]>, at: i64): Json {
  let low: usize = 0;
  let high = lines.length;
  while (low + 1 < high) {
    const middle = (low + high) / 2;
    if (lines[middle] <= at) low = middle;
    else high = middle;
  }
  let m = new Map<string, Json>();
  m.set("line", (low + 1) as number);
  m.set("column", (at - lines[low] + 1) as number);
  return m;
}
