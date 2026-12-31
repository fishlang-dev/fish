// YAML 1.2 read into the JSON value it describes: block and flow mappings and sequences, plain,
// quoted and block scalars, comments, anchors, aliases, merge keys, standard core-schema tags,
// and multi-document streams. It imports nothing, as std:yaml's module source begins with this
// file, so a program reads YAML exactly as fishc does.

const MAX_ALIAS_NODES: usize = 10000;
const MAX_DEPTH: usize = 64;

export class YamlError extends Error {
  line: usize;

  constructor(message: string, line: usize) {
    super(`line ${line + 1}: ${message}`);
    this.name = "YamlError";
    this.line = line;
  }
}

class YamlState {
  anchors: Map<string, Json> = new Map();
  expanded: usize = 0;
  depth: usize = 0;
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

function isDocStart(line: string): boolean {
  return (
    line === "---" || line.startsWith("--- ") || line.startsWith("---\t")
  );
}

function isDocEnd(line: string): boolean {
  return (
    line === "..." || line.startsWith("... ") || line.startsWith("...\t")
  );
}

function isPropEnd(c: string): boolean {
  return (
    c === "" ||
    c === " " ||
    c === "\t" ||
    c === "\n" ||
    c === "\r" ||
    c === "," ||
    c === "[" ||
    c === "]" ||
    c === "{" ||
    c === "}"
  );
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
    first === "&" ||
    first === "*" ||
    first === "!" ||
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
  if (/^0x[0-9a-fA-F]+$/.test(text))
    return (parseInt(text.slice(2), 16) ?? 0) as f64;
  if (/^0o[0-7]+$/.test(text))
    return (parseInt(text.slice(2), 8) ?? 0) as f64;
  if (/^[-+]?([0-9]+|\.[0-9]+|[0-9]+\.[0-9]*)([eE][-+]?[0-9]+)?$/.test(text))
    return Number(text);
  return text;
}

function canonicalTag(tag: string): string {
  if (tag.startsWith("!<") && tag.endsWith(">"))
    return tag.slice(2, (tag.length as i64) - 1);
  return tag;
}

/** @throws {YamlError} */
function resolveTagged(
  text: string,
  quoted: boolean,
  tag: string,
  line: usize,
): Json {
  if (tag === "") return quoted ? text : resolved(text);
  if (tag === "!") return text;
  const c = canonicalTag(tag);
  if (c === "!!str" || c === "tag:yaml.org,2002:str") return text;
  if (c === "!!null" || c === "tag:yaml.org,2002:null") {
    if (
      text === "" ||
      text === "~" ||
      text === "null" ||
      text === "Null" ||
      text === "NULL"
    )
      return null;
    throw new YamlError(`'${text}' isn't a valid !!null`, line);
  }
  if (c === "!!bool" || c === "tag:yaml.org,2002:bool") {
    if (text === "true" || text === "True" || text === "TRUE") return true;
    if (text === "false" || text === "False" || text === "FALSE") return false;
    throw new YamlError(`'${text}' isn't a valid !!bool`, line);
  }
  if (c === "!!int" || c === "tag:yaml.org,2002:int") {
    if (/^[-+]?[0-9]+$/.test(text)) return Number(text);
    if (/^0x[0-9a-fA-F]+$/.test(text))
      return (parseInt(text.slice(2), 16) ?? 0) as f64;
    if (/^0o[0-7]+$/.test(text))
      return (parseInt(text.slice(2), 8) ?? 0) as f64;
    throw new YamlError(`'${text}' isn't a valid !!int`, line);
  }
  if (c === "!!float" || c === "tag:yaml.org,2002:float") {
    if (
      text === ".inf" ||
      text === "+.inf" ||
      text === ".Inf" ||
      text === "+.Inf" ||
      text === ".INF" ||
      text === "+.INF"
    )
      return 1.0 / 0.0;
    if (text === "-.inf" || text === "-.Inf" || text === "-.INF")
      return -1.0 / 0.0;
    if (text === ".nan" || text === ".NaN" || text === ".NAN")
      return 0.0 / 0.0;
    if (/^[-+]?([0-9]+|\.[0-9]+|[0-9]+\.[0-9]*)([eE][-+]?[0-9]+)?$/.test(text))
      return Number(text);
    throw new YamlError(`'${text}' isn't a valid !!float`, line);
  }
  if (c === "!!seq" || c === "tag:yaml.org,2002:seq")
    throw new YamlError("!!seq requires a sequence", line);
  if (c === "!!map" || c === "tag:yaml.org,2002:map")
    throw new YamlError("!!map requires a mapping", line);
  throw new YamlError(`tag '${tag}' isn't supported`, line);
}

/** @throws {YamlError} */
function applyCollectionTag(value: Json, tag: string, line: usize): Json {
  if (tag === "" || tag === "!") return value;
  const c = canonicalTag(tag);
  if (c === "!!seq" || c === "tag:yaml.org,2002:seq") {
    if (!Array.isArray(value))
      throw new YamlError("!!seq requires a sequence", line);
    return value;
  }
  if (c === "!!map" || c === "tag:yaml.org,2002:map") {
    if (!(value instanceof Map))
      throw new YamlError("!!map requires a mapping", line);
    return value;
  }
  if (
    c === "!!str" ||
    c === "tag:yaml.org,2002:str" ||
    c === "!!int" ||
    c === "tag:yaml.org,2002:int" ||
    c === "!!float" ||
    c === "tag:yaml.org,2002:float" ||
    c === "!!bool" ||
    c === "tag:yaml.org,2002:bool" ||
    c === "!!null" ||
    c === "tag:yaml.org,2002:null"
  )
    throw new YamlError(`'${tag}' requires a scalar`, line);
  throw new YamlError(`tag '${tag}' isn't supported`, line);
}

/** @throws {YamlError} */
function cloneWithLimit(
  v: Ref<Json>,
  state: Mut<YamlState>,
  line: usize,
  depth: usize,
): Json {
  if (depth > MAX_DEPTH)
    throw new YamlError(`nesting exceeded ${MAX_DEPTH} levels`, line);
  state.expanded++;
  if (state.expanded > MAX_ALIAS_NODES)
    throw new YamlError(
      `alias expansion exceeded the limit of ${MAX_ALIAS_NODES} nodes`,
      line,
    );
  if (Array.isArray(v)) {
    let out: Json[] = [];
    for (const item of v)
      out.push(cloneWithLimit(item, state, line, depth + 1));
    return out;
  }
  if (v instanceof Map) {
    let out = new Map<string, Json>();
    for (const [k, val] of v.entries())
      out.set(k, cloneWithLimit(val, state, line, depth + 1));
    return out;
  }
  return v.clone();
}

/** @throws {YamlError} */
function applyMerge(
  out: Mut<Map<string, Json>>,
  explicit: Ref<Set<string>>,
  v: Ref<Json>,
  line: usize,
): void {
  if (v instanceof Map) {
    for (const [k, val] of v.entries())
      if (!explicit.has(k) && !out.has(k)) out.set(k, val.clone());
    return;
  }
  if (Array.isArray(v)) {
    for (const item of v) {
      if (!(item instanceof Map))
        throw new YamlError(
          "merge key '<<' expects a mapping or sequence of mappings",
          line,
        );
      for (const [k, val] of item.entries())
        if (!explicit.has(k) && !out.has(k)) out.set(k, val.clone());
    }
    return;
  }
  throw new YamlError(
    "merge key '<<' expects a mapping or sequence of mappings",
    line,
  );
}

type Props = { anchor: string; tag: string; next: i64 };

/** @throws {YamlError} */
function readLineProps(text: string, line: usize): Props {
  let i: i64 = 0;
  let anchor = "";
  let tag = "";
  while (i < (text.length as i64)) {
    while (text.charAt(i) === " " || text.charAt(i) === "\t") i++;
    const c = text.charAt(i);
    if (c === "&" && anchor === "") {
      i++;
      const start = i;
      while (i < (text.length as i64) && !isPropEnd(text.charAt(i))) i++;
      if (i === start)
        throw new YamlError("expected an anchor name after '&'", line);
      anchor = text.slice(start, i);
    } else if (c === "!" && tag === "") {
      const start = i;
      if (text.charAt(i + 1) === "<") {
        i += 2;
        while (i < (text.length as i64) && text.charAt(i) !== ">") i++;
        if (i >= (text.length as i64))
          throw new YamlError("unclosed verbatim tag", line);
        i++;
      } else {
        i++;
        while (i < (text.length as i64) && !isPropEnd(text.charAt(i))) i++;
      }
      tag = text.slice(start, i);
    } else break;
  }
  return { anchor, tag, next: i };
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

  lineNow(this: Ref<this>): usize {
    let line = this.first;
    for (let i: i64 = 0; i < this.at && i < (this.src.length as i64); i++)
      if (this.src.charAt(i) === "\n") line++;
    return line;
  }

  error(this: Ref<this>, message: string): YamlError {
    return new YamlError(message, this.lineNow());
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

  readToken(this: Mut<this>): string {
    const start = this.at;
    while (this.at < (this.src.length as i64) && !isPropEnd(this.char()))
      this.at++;
    return this.src.slice(start, this.at);
  }

  /** @throws {YamlError} */
  readTag(this: Mut<this>): string {
    const start = this.at;
    if (this.src.charAt(this.at + 1) === "<") {
      this.at += 2;
      while (this.at < (this.src.length as i64) && this.char() !== ">")
        this.at++;
      if (this.at >= (this.src.length as i64))
        throw this.error("unclosed verbatim tag");
      this.at++;
      return this.src.slice(start, this.at);
    }
    this.at++;
    while (this.at < (this.src.length as i64) && !isPropEnd(this.char()))
      this.at++;
    return this.src.slice(start, this.at);
  }

  // The whole text as one value, nothing after it but space and comments.
  /** @throws {YamlError} */
  whole(this: Mut<this>, state: Mut<YamlState>): Json {
    this.space();
    const v = this.value(false, state);
    this.space();
    if (this.at < (this.src.length as i64))
      throw this.error(`expected the end of the value before '${this.char()}'`);
    return v;
  }

  /** @throws {YamlError} */
  value(this: Mut<this>, flow: boolean, state: Mut<YamlState>): Json {
    this.space();
    if (state.depth > MAX_DEPTH)
      throw this.error(`nesting exceeded ${MAX_DEPTH} levels`);
    const line = this.lineNow();
    let anchor = "";
    let tag = "";
    while (true) {
      this.space();
      const ch = this.char();
      if (ch === "&" && anchor === "") {
        this.at++;
        const name = this.readToken();
        if (name === "") throw this.error("expected an anchor name after '&'");
        anchor = name;
      } else if (ch === "!" && tag === "") {
        tag = this.readTag();
      } else break;
    }
    this.space();
    const c = this.char();
    if (c === "*") {
      if (anchor !== "" || tag !== "")
        throw this.error("an alias can't have an anchor or tag");
      this.at++;
      const name = this.readToken();
      if (name === "") throw this.error("expected an alias name after '*'");
      const found = state.anchors.get(name);
      if (found === undefined) throw this.error(`unknown alias '*${name}'`);
      const depth = state.depth;
      return cloneWithLimit(found, state, line, depth);
    }
    let val: Json;
    if (c === "[") {
      state.depth++;
      val = this.sequence(state);
      state.depth--;
      val = applyCollectionTag(val, tag, line);
    } else if (c === "{") {
      state.depth++;
      val = this.mapping(state);
      state.depth--;
      val = applyCollectionTag(val, tag, line);
    } else if (c === '"' || c === "'") {
      val = resolveTagged(this.quoted(), true, tag, line);
    } else {
      val = resolveTagged(this.plain(flow), false, tag, line);
    }
    if (anchor !== "") state.anchors.set(anchor, val.clone());
    return val;
  }

  /** @throws {YamlError} */
  sequence(this: Mut<this>, state: Mut<YamlState>): Json {
    this.at++;
    let out: Json[] = [];
    while (true) {
      this.space();
      if (this.char() === "]") break;
      out.push(this.value(true, state));
      this.space();
      if (this.char() === ",") this.at++;
      else if (this.char() !== "]")
        throw this.error("expected ',' or ']' in this sequence");
    }
    this.at++;
    return out;
  }

  /** @throws {YamlError} */
  mapping(this: Mut<this>, state: Mut<YamlState>): Json {
    this.at++;
    let out = new Map<string, Json>();
    let explicit = new Set<string>();
    while (true) {
      this.space();
      if (this.char() === "}") break;
      const keyLine = this.lineNow();
      const c = this.char();
      const isQuoted = c === '"' || c === "'";
      const name = isQuoted ? `${this.quoted()}` : this.plain(true);
      this.space();
      let v: Json = null;
      if (this.char() === ":") {
        this.at++;
        this.space();
        if (this.char() !== "," && this.char() !== "}")
          v = this.value(true, state);
      }
      if (!isQuoted && name === "<<") applyMerge(out, explicit, v, keyLine);
      else {
        explicit.add(name);
        out.set(name, v);
      }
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

  atDocBoundary(this: Ref<this>): boolean {
    if (this.at >= this.lines.length) return true;
    const line = this.lines[this.at]!;
    return isDocStart(line) || isDocEnd(line);
  }

  // The node whose lines are indented `min` or more, or null when the next line is indented less.
  /** @throws {YamlError} */
  node(this: Mut<this>, min: usize, state: Mut<YamlState>): Json {
    this.skip();
    if (this.atDocBoundary()) return null;
    if (state.depth > MAX_DEPTH)
      throw new YamlError(`nesting exceeded ${MAX_DEPTH} levels`, this.at);
    const line = this.lines[this.at]!;
    const col = indentOf(line);
    if (col < min) return null;
    const text = line.slice(col as i64);
    if (text.startsWith("\t"))
      throw new YamlError("YAML indents with spaces, not tabs", this.at);
    if (entryOf(text)) {
      state.depth++;
      const v = this.sequence(col, state);
      state.depth--;
      return v;
    }
    if (colonOf(text) >= 0) {
      state.depth++;
      const v = this.mapping(col, state);
      state.depth--;
      return v;
    }
    if (text.startsWith("&") || text.startsWith("!")) {
      const first = this.at;
      const props = readLineProps(text, first);
      const rem = text.slice(props.next).trim();
      if (rem === "" || rem.startsWith("#")) {
        if (state.depth >= MAX_DEPTH)
          throw new YamlError(`nesting exceeded ${MAX_DEPTH} levels`, first);
        this.at++;
        state.depth++;
        const v = this.node(col, state);
        state.depth--;
        const tagged =
          props.tag === ""
            ? v
            : v instanceof Map || Array.isArray(v)
              ? applyCollectionTag(v, props.tag, first)
              : resolveTagged(
                  v === null
                    ? ""
                    : typeof v === "string"
                      ? v
                      : typeof v === "boolean"
                        ? v
                          ? "true"
                          : "false"
                        : `${v}`,
                  false,
                  props.tag,
                  first,
                );
        if (props.anchor !== "") state.anchors.set(props.anchor, tagged.clone());
        return tagged;
      }
    }
    return this.after(text, col, false, state);
  }

  /** @throws {YamlError} */
  sequence(this: Mut<this>, col: usize, state: Mut<YamlState>): Json {
    let out: Json[] = [];
    while (true) {
      this.skip();
      if (this.atDocBoundary()) break;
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
        out.push(this.node(col + 1, state));
      } else out.push(this.after(rest, col, false, state));
    }
    return out;
  }

  /** @throws {YamlError} */
  mapping(this: Mut<this>, col: usize, state: Mut<YamlState>): Json {
    let out = new Map<string, Json>();
    let explicit = new Set<string>();
    while (true) {
      this.skip();
      if (this.atDocBoundary()) break;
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
      const keyLine = this.at;
      const written = text.slice(0, colon).trimEnd();
      const isQuoted = written.startsWith('"') || written.startsWith("'");
      let reader = new FlowReader(written, this.at);
      const name = isQuoted ? reader.quoted() : written;
      const val = this.after(text.slice(colon + 1), col, true, state);
      if (!isQuoted && name === "<<") applyMerge(out, explicit, val, keyLine);
      else {
        explicit.add(name);
        out.set(name, val);
      }
    }
    return out;
  }

  // The value written after a key's `:` or an entry's `-` on the line at `at`, its parent at `col`:
  // a block scalar, a node on the lines below, or a value on this line and those indented past
  // `col`. Under a key, a sequence may sit at the key's own indent.
  /** @throws {YamlError} */
  after(
    this: Mut<this>,
    rest: string,
    col: usize,
    keyed: boolean,
    state: Mut<YamlState>,
  ): Json {
    const first = this.at;
    const props = readLineProps(rest, first);
    const tail = rest.slice(props.next);
    const t = tail.trim();
    this.at++;
    if (t === "" || t.startsWith("#")) {
      this.skip();
      let val: Json = null;
      let hasChild = false;
      if (!this.atDocBoundary()) {
        const line = this.lines[this.at]!;
        const c = indentOf(line);
        if (c > col) {
          val = this.node(col + 1, state);
          hasChild = true;
        } else if (keyed && c === col && entryOf(line.slice(c as i64))) {
          state.depth++;
          val = this.sequence(col, state);
          state.depth--;
          hasChild = true;
        }
      }
      if (props.tag !== "") {
        if (!hasChild) val = resolveTagged("", false, props.tag, first);
        else if (val instanceof Map || Array.isArray(val))
          val = applyCollectionTag(val, props.tag, first);
        else
          val = resolveTagged(
            val === null
              ? ""
              : typeof val === "string"
                ? val
                : typeof val === "boolean"
                  ? val
                    ? "true"
                    : "false"
                  : `${val}`,
            false,
            props.tag,
            first,
          );
      }
      if (props.anchor !== "") state.anchors.set(props.anchor, val.clone());
      return val;
    }
    if (t.startsWith("|") || t.startsWith(">")) {
      const text = this.block(t, col, first);
      const val = resolveTagged(text, true, props.tag, first);
      if (props.anchor !== "") state.anchors.set(props.anchor, val.clone());
      return val;
    }
    let text = rest;
    // Continuation lines, and empty lines between them.
    let end = this.at;
    while (end < this.lines.length) {
      const line = this.lines[end]!;
      if (isDocStart(line) || isDocEnd(line)) break;
      if (line.trim() !== "" && indentOf(line) <= col) break;
      end++;
      if (line.trim() !== "") {
        while (this.at < end) {
          text += `\n${this.lines[this.at]!}`;
          this.at++;
        }
      }
    }
    return new FlowReader(text, first).whole(state);
  }

  // A `|` literal or `>` folded block scalar, its header `head`, its lines those indented past `col`.
  /** @throws {YamlError} */
  block(this: Mut<this>, head: string, col: usize, first: usize): string {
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
      if (isDocStart(line) || isDocEnd(line)) break;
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

  // Read one document starting at `this.at` (after any directives and optional `---`).
  /** @throws {YamlError} */
  document(this: Mut<this>, inline: string, inlineLine: usize): Json {
    let state = new YamlState();
    let value: Json;
    if (inline !== "") {
      const props = readLineProps(inline, inlineLine);
      const tail = inline.slice(props.next).trim();
      if (tail.startsWith("|") || tail.startsWith(">")) {
        const text = this.block(tail, 0, inlineLine);
        value = resolveTagged(text, true, props.tag, inlineLine);
        if (props.anchor !== "")
          state.anchors.set(props.anchor, value.clone());
      } else {
        value = new FlowReader(inline, inlineLine).whole(state);
      }
    } else {
      value = this.node(0, state);
    }
    this.skip();
    if (!this.atDocBoundary())
      throw new YamlError(
        "this line is indented less than the value it follows, or doesn't belong to it",
        this.at,
      );
    return value;
  }
}

// All YAML documents in the stream `text`, as JSON values.
/** @throws {YamlError} */
export function parseYamlAll(text: string): Json[] {
  let r = new YamlReader(text);
  let docs: Json[] = [];
  while (true) {
    r.skip();
    while (r.at < r.lines.length && isDocEnd(r.lines[r.at]!)) {
      r.at++;
      r.skip();
    }
    while (r.at < r.lines.length && r.lines[r.at]!.startsWith("%")) {
      r.at++;
      r.skip();
    }
    if (r.at >= r.lines.length) break;
    let inline = "";
    let inlineLine: usize = r.at;
    if (isDocStart(r.lines[r.at]!)) {
      const rest = r.lines[r.at]!.slice(3).trim();
      if (rest !== "" && !rest.startsWith("#")) inline = rest;
      r.at++;
    }
    docs.push(r.document(inline, inlineLine));
    r.skip();
    if (r.at < r.lines.length && isDocEnd(r.lines[r.at]!)) r.at++;
  }
  return docs;
}

// The JSON value the single YAML document `text` describes.
/** @throws {YamlError} */
export function parseYaml(text: string): Json {
  let r = new YamlReader(text);
  r.skip();
  while (r.at < r.lines.length && r.lines[r.at]!.startsWith("%")) {
    r.at++;
    r.skip();
  }
  let inline = "";
  let inlineLine: usize = r.at;
  if (r.at < r.lines.length && isDocStart(r.lines[r.at]!)) {
    const rest = r.lines[r.at]!.slice(3).trim();
    if (rest !== "" && !rest.startsWith("#")) inline = rest;
    r.at++;
  }
  const value = r.document(inline, inlineLine);
  r.skip();
  if (r.at < r.lines.length && isDocEnd(r.lines[r.at]!)) {
    r.at++;
    r.skip();
  }
  if (r.at < r.lines.length)
    throw new YamlError("only one document is read; this file holds more", r.at);
  return value;
}
