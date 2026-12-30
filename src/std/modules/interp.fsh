// std:interp: embeddable sandboxed Fish script interpreter. Runs user scripts inside a compiled
// binary with strict step, memory and call-depth limits, and zero host I/O unless explicitly
// exposed through host globals or functions.

export type InterpErrorCode =
  | "STEP_LIMIT"
  | "MEMORY_LIMIT"
  | "DEPTH_LIMIT"
  | "PARSE_ERROR"
  | "RUNTIME_ERROR";

export class InterpError extends Error {
  readonly code: InterpErrorCode;
  readonly offset: i64;

  constructor(code: InterpErrorCode, message: string, offset: i64 = -1) {
    super(message);
    this.name = "InterpError";
    this.code = code;
    this.offset = offset;
  }
}

export type InterpOptions = {
  maxSteps?: i64;
  maxMemoryBytes?: i64;
  maxDepth?: i64;
};

export type InterpValueKind =
  | "undefined"
  | "null"
  | "boolean"
  | "number"
  | "string"
  | "array"
  | "object"
  | "function";

export class InterpValue {
  readonly kind: InterpValueKind;
  readonly boolVal: boolean;
  readonly numVal: f64;
  readonly strVal: string;
  readonly items: InterpValue[];
  readonly entries: Map<string, InterpValue>;

  constructor(
    kind: InterpValueKind,
    boolVal: boolean = false,
    numVal: f64 = 0,
    strVal: string = "",
    items: InterpValue[] = [],
    entries: Map<string, InterpValue> = new Map<string, InterpValue>(),
  ) {
    this.kind = kind;
    this.boolVal = boolVal;
    this.numVal = numVal;
    this.strVal = strVal;
    this.items = items;
    this.entries = entries;
  }

  static undefined(): InterpValue {
    return new InterpValue("undefined");
  }

  static null(): InterpValue {
    return new InterpValue("null");
  }

  static bool(v: boolean): InterpValue {
    return new InterpValue("boolean", v);
  }

  static number(v: f64): InterpValue {
    return new InterpValue("number", false, v);
  }

  static int(v: i64): InterpValue {
    return new InterpValue("number", false, v as f64);
  }

  static string(v: string): InterpValue {
    return new InterpValue("string", false, 0, v);
  }

  static array(items: InterpValue[]): InterpValue {
    return new InterpValue("array", false, 0, "", items);
  }

  static object(entries: Map<string, InterpValue>): InterpValue {
    return new InterpValue("object", false, 0, "", [], entries);
  }

  isUndefined(this: Ref<this>): boolean {
    return this.kind === "undefined";
  }

  isNull(this: Ref<this>): boolean {
    return this.kind === "null";
  }

  isBool(this: Ref<this>): boolean {
    return this.kind === "boolean";
  }

  isNumber(this: Ref<this>): boolean {
    return this.kind === "number";
  }

  isString(this: Ref<this>): boolean {
    return this.kind === "string";
  }

  isArray(this: Ref<this>): boolean {
    return this.kind === "array";
  }

  isObject(this: Ref<this>): boolean {
    return this.kind === "object";
  }

  asBool(this: Ref<this>): boolean {
    assert(this.kind === "boolean", `expected boolean, got ${this.kind}`);
    return this.boolVal;
  }

  asNumber(this: Ref<this>): f64 {
    assert(this.kind === "number", `expected number, got ${this.kind}`);
    return this.numVal;
  }

  asInt(this: Ref<this>): i64 {
    assert(this.kind === "number", `expected number, got ${this.kind}`);
    return this.numVal as i64;
  }

  asString(this: Ref<this>): string {
    assert(this.kind === "string", `expected string, got ${this.kind}`);
    return this.strVal;
  }

  length(this: Ref<this>): i64 {
    if (this.kind === "array") return this.items.length as i64;
    if (this.kind === "string") return this.strVal.length as i64;
    return 0;
  }

  at(this: Ref<this>, index: i64): InterpValue | null {
    if (this.kind !== "array") return null;
    if (index < 0 || index >= (this.items.length as i64)) return null;
    return this.items[index as usize]!.clone();
  }

  get(this: Ref<this>, key: string): InterpValue | null {
    if (this.kind !== "object") return null;
    const found = this.entries.get(key);
    if (found === undefined) return null;
    return found!.clone();
  }

  clone(this: Ref<this>): InterpValue {
    if (this.kind === "array") {
      let out: InterpValue[] = [];
      for (const item of this.items) out.push(item.clone());
      return InterpValue.array(out);
    }
    if (this.kind === "object") {
      let out = new Map<string, InterpValue>();
      for (const [k, v] of this.entries) out.set(k, v.clone());
      return InterpValue.object(out);
    }
    return new InterpValue(
      this.kind,
      this.boolVal,
      this.numVal,
      this.strVal,
    );
  }

  toString(this: Ref<this>): string {
    if (this.kind === "undefined") return "undefined";
    if (this.kind === "null") return "null";
    if (this.kind === "boolean") return this.boolVal ? "true" : "false";
    if (this.kind === "number") return interpFormatNum(this.numVal);
    if (this.kind === "string") return this.strVal;
    if (this.kind === "function") return "[Function]";
    if (this.kind === "array") {
      let parts: string[] = [];
      for (const item of this.items) parts.push(item.toString());
      return parts.join(",");
    }
    return "[object Object]";
  }

  toJson(this: Ref<this>): string {
    if (this.kind === "undefined" || this.kind === "null") return "null";
    if (this.kind === "boolean") return this.boolVal ? "true" : "false";
    if (this.kind === "number") {
      if (this.numVal - this.numVal !== 0) return "null";
      return interpFormatNum(this.numVal);
    }
    if (this.kind === "string") return JSON.stringify(this.strVal);
    if (this.kind === "array") {
      let parts: string[] = [];
      for (const item of this.items) parts.push(item.toJson());
      return "[" + parts.join(",") + "]";
    }
    if (this.kind === "object") {
      let parts: string[] = [];
      for (const [k, v] of this.entries) {
        if (v.kind === "undefined" || v.kind === "function") continue;
        parts.push(JSON.stringify(k) + ":" + v.toJson());
      }
      return "{" + parts.join(",") + "}";
    }
    return "null";
  }
}

export type InterpHostFn = (
  args: Ref<InterpValue[]>,
) => InterpValue throws InterpError;

const INTERP_DEFAULT_STEPS: i64 = 100_000;
const INTERP_DEFAULT_MEMORY: i64 = 4 * 1024 * 1024;
const INTERP_DEFAULT_DEPTH: i64 = 128;

function interpFormatNum(n: f64): string {
  if (n !== n) return "NaN";
  if (n === 1.0 / 0.0) return "Infinity";
  if (n === -1.0 / 0.0) return "-Infinity";
  if (n === 0.0) return "0";
  if (n >= -9007199254740991.0 && n <= 9007199254740991.0) {
    const i = n as i64;
    if ((i as f64) === n) return String(i);
  }
  return String(n);
}

// Safely converts an f64 to i64 without float-to-int UB on NaN/Infinity/out-of-range values.
function interpSafeInt(n: f64, fallback: i64): i64 {
  if (n !== n) return fallback;
  if (n >= 9007199254740991.0) return 9007199254740991;
  if (n <= -9007199254740991.0) return -9007199254740991;
  return Math.trunc(n) as i64;
}

function interpToInt32(n: f64): i32 {
  if (n !== n || n - n !== 0.0 || n === 0.0) return 0;
  const m = Math.trunc(n) % 4294967296.0;
  return (m as i64) as i32;
}

function interpToUint32(n: f64): u32 {
  if (n !== n || n - n !== 0.0 || n === 0.0) return 0;
  let m = Math.trunc(n) % 4294967296.0;
  if (m < 0.0) m += 4294967296.0;
  return (m as i64) as u32;
}

// --- Lexer ---

class InterpToken {
  kind: string = "eof";
  text: string = "";
  numVal: f64 = 0;
  start: i64 = 0;
}

function interpIsIdentStart(c: string): boolean {
  return (
    (c >= "a" && c <= "z") ||
    (c >= "A" && c <= "Z") ||
    c === "_" ||
    c === "$"
  );
}

function interpIsIdentPart(c: string): boolean {
  return interpIsIdentStart(c) || (c >= "0" && c <= "9");
}

function interpIsDigit(c: string): boolean {
  return c >= "0" && c <= "9";
}

function interpIsHex(c: string): boolean {
  return (
    (c >= "0" && c <= "9") ||
    (c >= "a" && c <= "f") ||
    (c >= "A" && c <= "F")
  );
}

function interpHexVal(c: string): i64 {
  if (c >= "0" && c <= "9") return (c.charCodeAt(0) as i64) - 48;
  if (c >= "a" && c <= "f") return (c.charCodeAt(0) as i64) - 87;
  if (c >= "A" && c <= "F") return (c.charCodeAt(0) as i64) - 55;
  return -1;
}

const INTERP_KEYWORDS = new Set<string>([
  "let",
  "const",
  "var",
  "function",
  "return",
  "if",
  "else",
  "while",
  "for",
  "of",
  "in",
  "break",
  "continue",
  "try",
  "catch",
  "finally",
  "throw",
  "true",
  "false",
  "null",
  "undefined",
  "typeof",
  "void",
  "new",
  "type",
  "interface",
  "as",
]);

class InterpLexer {
  src: string;
  at: i64 = 0;
  len: i64 = 0;

  constructor(src: string) {
    this.src = src;
    this.len = src.length as i64;
  }

  ch(this: Ref<this>, i: i64): string {
    return i >= 0 && i < this.len ? this.src.charAt(i) : "";
  }

  skipSpace(this: Mut<this>): void throws InterpError {
    while (this.at < this.len) {
      const c = this.ch(this.at);
      if (c === " " || c === "\t" || c === "\n" || c === "\r") {
        this.at += 1;
      } else if (c === "/" && this.ch(this.at + 1) === "/") {
        this.at += 2;
        while (this.at < this.len && this.ch(this.at) !== "\n") this.at += 1;
      } else if (c === "/" && this.ch(this.at + 1) === "*") {
        const start = this.at;
        this.at += 2;
        let closed = false;
        while (this.at + 1 < this.len) {
          if (this.ch(this.at) === "*" && this.ch(this.at + 1) === "/") {
            this.at += 2;
            closed = true;
            break;
          }
          this.at += 1;
        }
        if (!closed)
          throw new InterpError(
            "PARSE_ERROR",
            "unterminated block comment",
            start,
          );
      } else {
        break;
      }
    }
  }

  readEscape(this: Mut<this>): string throws InterpError {
    if (this.at >= this.len)
      throw new InterpError("PARSE_ERROR", "unterminated escape", this.at);
    const e = this.ch(this.at);
    this.at += 1;
    if (e === "n") return "\n";
    if (e === "r") return "\r";
    if (e === "t") return "\t";
    if (e === "\\") return "\\";
    if (e === '"') return '"';
    if (e === "'") return "'";
    if (e === "`") return "`";
    if (e === "$") return "$";
    if (e === "0") return "\0";
    if (e === "x") {
      const h1 = interpHexVal(this.ch(this.at));
      const h2 = interpHexVal(this.ch(this.at + 1));
      if (h1 < 0 || h2 < 0)
        throw new InterpError("PARSE_ERROR", "invalid hex escape", this.at);
      this.at += 2;
      return String.fromCharCode((h1 * 16 + h2) as u16);
    }
    if (e === "u") {
      if (this.ch(this.at) === "{") {
        this.at += 1;
        let code: i64 = 0;
        let digits: i64 = 0;
        while (this.at < this.len && this.ch(this.at) !== "}") {
          const h = interpHexVal(this.ch(this.at));
          if (h < 0)
            throw new InterpError(
              "PARSE_ERROR",
              "invalid unicode escape",
              this.at,
            );
          code = code * 16 + h;
          digits += 1;
          this.at += 1;
          if (code > 0x10ffff)
            throw new InterpError(
              "PARSE_ERROR",
              "unicode escape out of range",
              this.at,
            );
        }
        if (digits === 0 || this.ch(this.at) !== "}")
          throw new InterpError(
            "PARSE_ERROR",
            "invalid unicode escape",
            this.at,
          );
        this.at += 1;
        return String.fromCodePoint(code as u32);
      }
      let code: i64 = 0;
      for (let i: i64 = 0; i < 4; i++) {
        const h = interpHexVal(this.ch(this.at + i));
        if (h < 0)
          throw new InterpError(
            "PARSE_ERROR",
            "invalid unicode escape",
            this.at,
          );
        code = code * 16 + h;
      }
      this.at += 4;
      return String.fromCharCode(code as u16);
    }
    return e;
  }

  readString(this: Mut<this>, quote: string): string throws InterpError {
    const start = this.at;
    this.at += 1;
    let out = "";
    while (this.at < this.len) {
      const c = this.ch(this.at);
      if (c === quote) {
        this.at += 1;
        return out;
      }
      if (c === "\n" || c === "\r")
        throw new InterpError(
          "PARSE_ERROR",
          "unterminated string literal",
          start,
        );
      if (c === "\\") {
        this.at += 1;
        out += this.readEscape();
      } else {
        out += c;
        this.at += 1;
      }
    }
    throw new InterpError("PARSE_ERROR", "unterminated string literal", start);
  }

  readNumber(this: Mut<this>): InterpToken throws InterpError {
    let tok = new InterpToken();
    tok.kind = "number";
    tok.start = this.at;
    if (this.ch(this.at) === "0") {
      const n = this.ch(this.at + 1);
      if (n === "x" || n === "X") {
        this.at += 2;
        let val: f64 = 0;
        let digits: i64 = 0;
        while (this.at < this.len) {
          const c = this.ch(this.at);
          if (c === "_") {
            this.at += 1;
            continue;
          }
          const h = interpHexVal(c);
          if (h < 0) break;
          val = val * 16.0 + (h as f64);
          digits += 1;
          this.at += 1;
        }
        if (digits === 0)
          throw new InterpError("PARSE_ERROR", "invalid hex literal", tok.start);
        tok.numVal = val;
        return tok;
      }
      if (n === "b" || n === "B") {
        this.at += 2;
        let val: f64 = 0;
        let digits: i64 = 0;
        while (this.at < this.len) {
          const c = this.ch(this.at);
          if (c === "_") {
            this.at += 1;
            continue;
          }
          if (c !== "0" && c !== "1") break;
          val = val * 2.0 + (c === "1" ? 1.0 : 0.0);
          digits += 1;
          this.at += 1;
        }
        if (digits === 0)
          throw new InterpError(
            "PARSE_ERROR",
            "invalid binary literal",
            tok.start,
          );
        tok.numVal = val;
        return tok;
      }
      if (n === "o" || n === "O") {
        this.at += 2;
        let val: f64 = 0;
        let digits: i64 = 0;
        while (this.at < this.len) {
          const c = this.ch(this.at);
          if (c === "_") {
            this.at += 1;
            continue;
          }
          if (c < "0" || c > "7") break;
          val = val * 8.0 + (((c.charCodeAt(0) as i64) - 48) as f64);
          digits += 1;
          this.at += 1;
        }
        if (digits === 0)
          throw new InterpError(
            "PARSE_ERROR",
            "invalid octal literal",
            tok.start,
          );
        tok.numVal = val;
        return tok;
      }
    }
    let text = "";
    while (this.at < this.len) {
      const c = this.ch(this.at);
      if (c === "_") {
        this.at += 1;
        continue;
      }
      if (!interpIsDigit(c)) break;
      text += c;
      this.at += 1;
    }
    if (this.ch(this.at) === "." && interpIsDigit(this.ch(this.at + 1))) {
      text += ".";
      this.at += 1;
      while (this.at < this.len) {
        const c = this.ch(this.at);
        if (c === "_") {
          this.at += 1;
          continue;
        }
        if (!interpIsDigit(c)) break;
        text += c;
        this.at += 1;
      }
    }
    if (this.ch(this.at) === "e" || this.ch(this.at) === "E") {
      text += "e";
      this.at += 1;
      if (this.ch(this.at) === "+" || this.ch(this.at) === "-") {
        text += this.ch(this.at);
        this.at += 1;
      }
      let expDigits: i64 = 0;
      while (this.at < this.len) {
        const c = this.ch(this.at);
        if (c === "_") {
          this.at += 1;
          continue;
        }
        if (!interpIsDigit(c)) break;
        text += c;
        expDigits += 1;
        this.at += 1;
      }
      if (expDigits === 0)
        throw new InterpError("PARSE_ERROR", "invalid exponent", tok.start);
    }
    tok.text = text;
    tok.numVal = parseFloat(text) ?? (0.0 / 0.0);
    return tok;
  }

  next(this: Mut<this>): InterpToken throws InterpError {
    this.skipSpace();
    let tok = new InterpToken();
    tok.start = this.at;
    if (this.at >= this.len) return tok;
    const c = this.ch(this.at);
    if (c === '"' || c === "'") {
      tok.kind = "string";
      tok.text = this.readString(c);
      return tok;
    }
    if (c === "`") {
      tok.kind = "template_start";
      tok.text = "`";
      this.at += 1;
      return tok;
    }
    if (interpIsDigit(c)) return this.readNumber();
    if (interpIsIdentStart(c)) {
      const from = this.at;
      while (this.at < this.len && interpIsIdentPart(this.ch(this.at)))
        this.at += 1;
      const word = this.src.slice(from, this.at);
      tok.kind = INTERP_KEYWORDS.has(word) ? word : "ident";
      tok.text = word;
      return tok;
    }
    const c2 = this.ch(this.at + 1);
    const c3 = this.ch(this.at + 2);
    const three = c + c2 + c3;
    if (
      three === "===" ||
      three === "!==" ||
      three === ">>>" ||
      three === "..." ||
      three === "??=" ||
      three === "||=" ||
      three === "&&="
    ) {
      tok.kind = three;
      tok.text = three;
      this.at += 3;
      return tok;
    }
    const two = c + c2;
    if (
      two === "==" ||
      two === "!=" ||
      two === "<=" ||
      two === ">=" ||
      two === "&&" ||
      two === "||" ||
      two === "??" ||
      two === "=>" ||
      two === "++" ||
      two === "--" ||
      two === "**" ||
      two === "<<" ||
      two === ">>" ||
      two === "+=" ||
      two === "-=" ||
      two === "*=" ||
      two === "/=" ||
      two === "%=" ||
      two === "?."
    ) {
      tok.kind = two;
      tok.text = two;
      this.at += 2;
      return tok;
    }
    if ("(){}[],.;:+-*/%&|^~!<>?=".includes(c)) {
      tok.kind = c;
      tok.text = c;
      this.at += 1;
      return tok;
    }
    throw new InterpError(
      "PARSE_ERROR",
      `unexpected character ${JSON.stringify(c)}`,
      this.at,
    );
  }
}

// --- AST ---

class InterpExpr {
  kind: string = "undef";
  op: string = "";
  boolVal: boolean = false;
  numVal: f64 = 0;
  a: i64 = -1;
  b: i64 = -1;
  c: i64 = -1;
  list: i64[] = [];
  keys: string[] = [];
  flag: boolean = false;
  flags: boolean[] = [];
  start: i64 = 0;
}

class InterpStmt {
  kind: string = "empty";
  name: string = "";
  flag: boolean = false;
  a: i64 = -1;
  b: i64 = -1;
  c: i64 = -1;
  d: i64 = -1;
  stmts: i64[] = [];
  params: string[] = [];
  defaults: i64[] = [];
  start: i64 = 0;
}

class InterpAst {
  exprs: InterpExpr[] = [];
  stmts: InterpStmt[] = [];
  topStmts: i64[] = [];
}

// --- Parser ---

class InterpParser {
  lex: InterpLexer;
  tok: InterpToken = new InterpToken();
  ast: InterpAst = new InterpAst();
  depth: i64 = 0;
  maxDepth: i64;
  maxMemoryBytes: i64;
  memBytes: i64 = 0;

  constructor(src: string, maxDepth: i64, maxMemoryBytes: i64) {
    this.lex = new InterpLexer(src);
    this.maxDepth = maxDepth;
    this.maxMemoryBytes = maxMemoryBytes;
    this.memBytes = (src.length as i64) * 2;
  }

  charge(this: Mut<this>, bytes: i64): void throws InterpError {
    this.memBytes += bytes;
    if (this.memBytes > this.maxMemoryBytes)
      throw new InterpError(
        "MEMORY_LIMIT",
        `memory limit exceeded while parsing (${this.maxMemoryBytes} bytes)`,
        this.tok.start,
      );
  }

  enter(this: Mut<this>): void throws InterpError {
    this.depth += 1;
    if (this.depth > this.maxDepth)
      throw new InterpError(
        "DEPTH_LIMIT",
        `parse nesting depth limit exceeded (${this.maxDepth})`,
        this.tok.start,
      );
  }

  leave(this: Mut<this>): void {
    this.depth -= 1;
  }

  advance(this: Mut<this>): void throws InterpError {
    this.tok = this.lex.next();
  }

  expect(this: Mut<this>, kind: string): InterpToken throws InterpError {
    if (this.tok.kind !== kind)
      throw new InterpError(
        "PARSE_ERROR",
        `expected '${kind}', got '${this.tok.kind}'`,
        this.tok.start,
      );
    const prev = this.tok.clone();
    this.advance();
    return prev;
  }

  match(this: Mut<this>, kind: string): boolean throws InterpError {
    if (this.tok.kind === kind) {
      this.advance();
      return true;
    }
    return false;
  }

  addExpr(this: Mut<this>, e: InterpExpr): i64 throws InterpError {
    this.charge(64);
    const id = this.ast.exprs.length as i64;
    this.ast.exprs.push(e);
    return id;
  }

  addStmt(this: Mut<this>, s: InterpStmt): i64 throws InterpError {
    this.charge(64);
    const id = this.ast.stmts.length as i64;
    this.ast.stmts.push(s);
    return id;
  }

  // Skips an optional Fish/TS type annotation after ':' or 'as'.
  skipType(this: Mut<this>): void throws InterpError {
    this.enter();
    let angle: i64 = 0;
    let paren: i64 = 0;
    let bracket: i64 = 0;
    let brace: i64 = 0;
    while (this.tok.kind !== "eof") {
      const k = this.tok.kind;
      if (angle === 0 && paren === 0 && bracket === 0 && brace === 0) {
        if (
          k === "=" ||
          k === "," ||
          k === ";" ||
          k === ")" ||
          k === "]" ||
          k === "}" ||
          k === "{" ||
          k === "=>"
        )
          break;
      }
      if (k === "<") angle += 1;
      else if (k === ">") {
        if (angle > 0) angle -= 1;
        else break;
      } else if (k === ">>") {
        if (angle >= 2) angle -= 2;
        else break;
      } else if (k === "(") paren += 1;
      else if (k === ")") {
        if (paren > 0) paren -= 1;
        else break;
      } else if (k === "[") bracket += 1;
      else if (k === "]") {
        if (bracket > 0) bracket -= 1;
        else break;
      } else if (k === "{") brace += 1;
      else if (k === "}") {
        if (brace > 0) brace -= 1;
        else break;
      }
      this.advance();
    }
    this.leave();
  }

  parseProgram(this: Mut<this>): void throws InterpError {
    this.charge(0);
    this.advance();
    while (this.tok.kind !== "eof") {
      const id = this.parseStmt();
      this.ast.topStmts.push(id);
    }
  }

  parseStmt(this: Mut<this>): i64 throws InterpError {
    this.enter();
    const k = this.tok.kind;
    let id: i64 = -1;
    if (k === ";") {
      const start = this.tok.start;
      this.advance();
      let s = new InterpStmt();
      s.kind = "empty";
      s.start = start;
      id = this.addStmt(s);
    } else if (k === "{") {
      id = this.parseBlock();
    } else if (k === "let" || k === "const" || k === "var") {
      id = this.parseVarDecl(true);
    } else if (k === "function") {
      id = this.parseFnDecl();
    } else if (k === "if") {
      id = this.parseIf();
    } else if (k === "while") {
      id = this.parseWhile();
    } else if (k === "for") {
      id = this.parseFor();
    } else if (k === "return") {
      const start = this.tok.start;
      this.advance();
      let s = new InterpStmt();
      s.kind = "return";
      s.start = start;
      if (this.tok.kind !== ";" && this.tok.kind !== "}" && this.tok.kind !== "eof")
        s.a = this.parseExpr();
      this.match(";");
      id = this.addStmt(s);
    } else if (k === "break") {
      const start = this.tok.start;
      this.advance();
      this.match(";");
      let s = new InterpStmt();
      s.kind = "break";
      s.start = start;
      id = this.addStmt(s);
    } else if (k === "continue") {
      const start = this.tok.start;
      this.advance();
      this.match(";");
      let s = new InterpStmt();
      s.kind = "continue";
      s.start = start;
      id = this.addStmt(s);
    } else if (k === "try") {
      id = this.parseTry();
    } else if (k === "throw") {
      const start = this.tok.start;
      this.advance();
      let s = new InterpStmt();
      s.kind = "throw";
      s.start = start;
      s.a = this.parseExpr();
      this.match(";");
      id = this.addStmt(s);
    } else if (k === "type") {
      const start = this.tok.start;
      this.advance();
      let depth: i64 = 0;
      while (this.tok.kind !== "eof") {
        if (this.tok.kind === "{") depth += 1;
        else if (this.tok.kind === "}") {
          if (depth > 0) depth -= 1;
        } else if (this.tok.kind === ";" && depth === 0) {
          this.advance();
          break;
        }
        this.advance();
      }
      let s = new InterpStmt();
      s.kind = "empty";
      s.start = start;
      id = this.addStmt(s);
    } else if (k === "interface") {
      const start = this.tok.start;
      this.advance();
      while (this.tok.kind !== "{" && this.tok.kind !== "eof") this.advance();
      if (this.tok.kind === "{") {
        let depth: i64 = 1;
        this.advance();
        while (depth > 0 && this.tok.kind !== "eof") {
          if (this.tok.kind === "{") depth += 1;
          else if (this.tok.kind === "}") depth -= 1;
          this.advance();
        }
      }
      let s = new InterpStmt();
      s.kind = "empty";
      s.start = start;
      id = this.addStmt(s);
    } else {
      const start = this.tok.start;
      const e = this.parseExpr();
      this.match(";");
      let s = new InterpStmt();
      s.kind = "expr";
      s.a = e;
      s.start = start;
      id = this.addStmt(s);
    }
    this.leave();
    return id;
  }

  parseBlock(this: Mut<this>): i64 throws InterpError {
    this.enter();
    const start = this.tok.start;
    this.expect("{");
    let stmts: i64[] = [];
    while (this.tok.kind !== "}" && this.tok.kind !== "eof")
      stmts.push(this.parseStmt());
    this.expect("}");
    let s = new InterpStmt();
    s.kind = "block";
    s.stmts = stmts;
    s.start = start;
    const id = this.addStmt(s);
    this.leave();
    return id;
  }

  parseVarDecl(this: Mut<this>, consumeSemi: boolean): i64 throws InterpError {
    const start = this.tok.start;
    const isConst = this.tok.kind === "const";
    this.advance();
    let decls: i64[] = [];
    while (true) {
      const nameTok = this.expect("ident");
      if (this.match(":")) this.skipType();
      let init: i64 = -1;
      if (this.match("=")) init = this.parseExpr();
      else if (isConst)
        throw new InterpError(
          "PARSE_ERROR",
          `const '${nameTok.text}' must be initialized`,
          nameTok.start,
        );
      let s = new InterpStmt();
      s.kind = "let";
      s.name = nameTok.text;
      s.flag = isConst;
      s.a = init;
      s.start = nameTok.start;
      decls.push(this.addStmt(s));
      if (!this.match(",")) break;
    }
    if (consumeSemi) this.match(";");
    if (decls.length === 1) return decls[0]!;
    let blk = new InterpStmt();
    blk.kind = "decl_list";
    blk.stmts = decls;
    blk.start = start;
    return this.addStmt(blk);
  }

  parseParams(this: Mut<this>): { params: string[]; defaults: i64[] } throws InterpError {
    this.expect("(");
    let params: string[] = [];
    let defaults: i64[] = [];
    while (this.tok.kind !== ")") {
      if (this.tok.kind === "...") {
        this.advance();
        const restName = this.expect("ident").text;
        if (this.match(":")) this.skipType();
        params.push("..." + restName);
        defaults.push(-1);
        this.match(",");
        break;
      }
      const pName = this.expect("ident").text;
      this.match("?");
      if (this.match(":")) this.skipType();
      let def: i64 = -1;
      if (this.match("=")) def = this.parseExpr();
      params.push(pName);
      defaults.push(def);
      if (!this.match(",")) break;
    }
    this.expect(")");
    if (this.match(":")) this.skipType();
    return { params, defaults };
  }

  parseFnDecl(this: Mut<this>): i64 throws InterpError {
    const start = this.tok.start;
    this.expect("function");
    const name = this.expect("ident").text;
    // Skip optional generic params <T, U>
    if (this.tok.kind === "<") {
      let depth: i64 = 1;
      this.advance();
      while (depth > 0 && this.tok.kind !== "eof") {
        if (this.tok.kind === "<") depth += 1;
        else if (this.tok.kind === ">") depth -= 1;
        this.advance();
      }
    }
    const sig = this.parseParams();
    const body = this.parseBlock();
    let s = new InterpStmt();
    s.kind = "fn";
    s.name = name;
    s.params = sig.params;
    s.defaults = sig.defaults;
    s.a = body;
    s.start = start;
    return this.addStmt(s);
  }

  parseIf(this: Mut<this>): i64 throws InterpError {
    const start = this.tok.start;
    this.expect("if");
    this.expect("(");
    const cond = this.parseExpr();
    this.expect(")");
    const thenStmt = this.parseStmt();
    let elseStmt: i64 = -1;
    if (this.match("else")) elseStmt = this.parseStmt();
    let s = new InterpStmt();
    s.kind = "if";
    s.a = cond;
    s.b = thenStmt;
    s.c = elseStmt;
    s.start = start;
    return this.addStmt(s);
  }

  parseWhile(this: Mut<this>): i64 throws InterpError {
    const start = this.tok.start;
    this.expect("while");
    this.expect("(");
    const cond = this.parseExpr();
    this.expect(")");
    const body = this.parseStmt();
    let s = new InterpStmt();
    s.kind = "while";
    s.a = cond;
    s.b = body;
    s.start = start;
    return this.addStmt(s);
  }

  parseFor(this: Mut<this>): i64 throws InterpError {
    const start = this.tok.start;
    this.expect("for");
    this.expect("(");
    if (
      this.tok.kind === "let" ||
      this.tok.kind === "const" ||
      this.tok.kind === "var"
    ) {
      const isConst = this.tok.kind === "const";
      const savedAt = this.lex.at;
      const savedTok = this.tok.clone();
      this.advance();
      if (this.tok.kind === "ident") {
        const varName = this.tok.text;
        this.advance();
        if (this.tok.kind === "of" || this.tok.kind === "in") {
          const isOf = this.tok.kind === "of";
          this.advance();
          const iter = this.parseExpr();
          this.expect(")");
          const body = this.parseStmt();
          let s = new InterpStmt();
          s.kind = isOf ? "forOf" : "forIn";
          s.name = varName;
          s.flag = isConst;
          s.a = iter;
          s.b = body;
          s.start = start;
          return this.addStmt(s);
        }
      }
      // Restore to parse standard C-style for loop with var decl
      this.lex.at = savedAt;
      this.tok = savedTok;
    }
    let init: i64 = -1;
    if (this.tok.kind !== ";") {
      if (
        this.tok.kind === "let" ||
        this.tok.kind === "const" ||
        this.tok.kind === "var"
      )
        init = this.parseVarDecl(false);
      else {
        const e = this.parseExpr();
        let es = new InterpStmt();
        es.kind = "expr";
        es.a = e;
        es.start = start;
        init = this.addStmt(es);
      }
    }
    this.expect(";");
    let cond: i64 = -1;
    if (this.tok.kind !== ";") cond = this.parseExpr();
    this.expect(";");
    let update: i64 = -1;
    if (this.tok.kind !== ")") update = this.parseExpr();
    this.expect(")");
    const body = this.parseStmt();
    let s = new InterpStmt();
    s.kind = "for";
    s.a = init;
    s.b = cond;
    s.c = update;
    s.d = body;
    s.start = start;
    return this.addStmt(s);
  }

  parseTry(this: Mut<this>): i64 throws InterpError {
    const start = this.tok.start;
    this.expect("try");
    const tryBlock = this.parseBlock();
    let catchName = "";
    let catchBlock: i64 = -1;
    let finallyBlock: i64 = -1;
    if (this.match("catch")) {
      if (this.match("(")) {
        catchName = this.expect("ident").text;
        if (this.match(":")) this.skipType();
        this.expect(")");
      }
      catchBlock = this.parseBlock();
    }
    if (this.match("finally")) finallyBlock = this.parseBlock();
    if (catchBlock < 0 && finallyBlock < 0)
      throw new InterpError(
        "PARSE_ERROR",
        "try requires catch or finally",
        start,
      );
    let s = new InterpStmt();
    s.kind = "try";
    s.name = catchName;
    s.a = tryBlock;
    s.b = catchBlock;
    s.c = finallyBlock;
    s.start = start;
    return this.addStmt(s);
  }

  // --- Expressions ---

  parseExpr(this: Mut<this>): i64 throws InterpError {
    return this.parseAssign();
  }

  parseAssign(this: Mut<this>): i64 throws InterpError {
    this.enter();
    // Check for single-ident arrow function: x => ...
    if (this.tok.kind === "ident") {
      const savedAt = this.lex.at;
      const savedTok = this.tok.clone();
      const name = this.tok.text;
      const start = this.tok.start;
      this.advance();
      if (this.tok.kind === "=>") {
        this.advance();
        const res = this.finishArrow([name], [-1], start);
        this.leave();
        return res;
      }
      this.lex.at = savedAt;
      this.tok = savedTok;
    }
    const left = this.parseTernary();
    const k = this.tok.kind;
    if (
      k === "=" ||
      k === "+=" ||
      k === "-=" ||
      k === "*=" ||
      k === "/=" ||
      k === "%=" ||
      k === "??=" ||
      k === "||=" ||
      k === "&&="
    ) {
      const start = this.tok.start;
      this.advance();
      const right = this.parseAssign();
      let e = new InterpExpr();
      e.kind = "assign";
      e.op = k;
      e.a = left;
      e.b = right;
      e.start = start;
      const res = this.addExpr(e);
      this.leave();
      return res;
    }
    this.leave();
    return left;
  }

  finishArrow(
    this: Mut<this>,
    params: string[],
    defaults: i64[],
    start: i64,
  ): i64 throws InterpError {
    let e = new InterpExpr();
    e.kind = "fn";
    e.keys = params;
    e.list = defaults;
    e.start = start;
    if (this.tok.kind === "{") {
      e.flag = false;
      e.a = this.parseBlock();
    } else {
      e.flag = true;
      e.a = this.parseAssign();
    }
    return this.addExpr(e);
  }

  parseTernary(this: Mut<this>): i64 throws InterpError {
    const cond = this.parseNullish();
    if (this.match("?")) {
      const thenE = this.parseAssign();
      this.expect(":");
      const elseE = this.parseAssign();
      let e = new InterpExpr();
      e.kind = "ternary";
      e.a = cond;
      e.b = thenE;
      e.c = elseE;
      return this.addExpr(e);
    }
    return cond;
  }

  parseNullish(this: Mut<this>): i64 throws InterpError {
    let left = this.parseOr();
    while (this.tok.kind === "??") {
      const start = this.tok.start;
      this.advance();
      const right = this.parseOr();
      let e = new InterpExpr();
      e.kind = "logical";
      e.op = "??";
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseOr(this: Mut<this>): i64 throws InterpError {
    let left = this.parseAnd();
    while (this.tok.kind === "||") {
      const start = this.tok.start;
      this.advance();
      const right = this.parseAnd();
      let e = new InterpExpr();
      e.kind = "logical";
      e.op = "||";
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseAnd(this: Mut<this>): i64 throws InterpError {
    let left = this.parseBitOr();
    while (this.tok.kind === "&&") {
      const start = this.tok.start;
      this.advance();
      const right = this.parseBitOr();
      let e = new InterpExpr();
      e.kind = "logical";
      e.op = "&&";
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseBitOr(this: Mut<this>): i64 throws InterpError {
    let left = this.parseBitXor();
    while (this.tok.kind === "|") {
      const start = this.tok.start;
      this.advance();
      const right = this.parseBitXor();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = "|";
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseBitXor(this: Mut<this>): i64 throws InterpError {
    let left = this.parseBitAnd();
    while (this.tok.kind === "^") {
      const start = this.tok.start;
      this.advance();
      const right = this.parseBitAnd();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = "^";
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseBitAnd(this: Mut<this>): i64 throws InterpError {
    let left = this.parseEq();
    while (this.tok.kind === "&") {
      const start = this.tok.start;
      this.advance();
      const right = this.parseEq();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = "&";
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseEq(this: Mut<this>): i64 throws InterpError {
    let left = this.parseRel();
    while (
      this.tok.kind === "===" ||
      this.tok.kind === "!==" ||
      this.tok.kind === "==" ||
      this.tok.kind === "!="
    ) {
      const op = this.tok.kind;
      const start = this.tok.start;
      this.advance();
      const right = this.parseRel();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = op;
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseRel(this: Mut<this>): i64 throws InterpError {
    let left = this.parseShift();
    while (
      this.tok.kind === "<" ||
      this.tok.kind === "<=" ||
      this.tok.kind === ">" ||
      this.tok.kind === ">=" ||
      this.tok.kind === "in"
    ) {
      const op = this.tok.kind;
      const start = this.tok.start;
      this.advance();
      const right = this.parseShift();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = op;
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseShift(this: Mut<this>): i64 throws InterpError {
    let left = this.parseAdd();
    while (
      this.tok.kind === "<<" ||
      this.tok.kind === ">>" ||
      this.tok.kind === ">>>"
    ) {
      const op = this.tok.kind;
      const start = this.tok.start;
      this.advance();
      const right = this.parseAdd();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = op;
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseAdd(this: Mut<this>): i64 throws InterpError {
    let left = this.parseMul();
    while (this.tok.kind === "+" || this.tok.kind === "-") {
      const op = this.tok.kind;
      const start = this.tok.start;
      this.advance();
      const right = this.parseMul();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = op;
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parseMul(this: Mut<this>): i64 throws InterpError {
    let left = this.parsePow();
    while (
      this.tok.kind === "*" ||
      this.tok.kind === "/" ||
      this.tok.kind === "%"
    ) {
      const op = this.tok.kind;
      const start = this.tok.start;
      this.advance();
      const right = this.parsePow();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = op;
      e.a = left;
      e.b = right;
      e.start = start;
      left = this.addExpr(e);
    }
    return left;
  }

  parsePow(this: Mut<this>): i64 throws InterpError {
    this.enter();
    const left = this.parseUnary();
    if (this.tok.kind === "**") {
      const start = this.tok.start;
      this.advance();
      const right = this.parsePow();
      let e = new InterpExpr();
      e.kind = "binary";
      e.op = "**";
      e.a = left;
      e.b = right;
      e.start = start;
      const res = this.addExpr(e);
      this.leave();
      return res;
    }
    this.leave();
    return left;
  }

  parseUnary(this: Mut<this>): i64 throws InterpError {
    this.enter();
    const k = this.tok.kind;
    if (
      k === "!" ||
      k === "-" ||
      k === "+" ||
      k === "~" ||
      k === "typeof" ||
      k === "void"
    ) {
      const start = this.tok.start;
      this.advance();
      const arg = this.parseUnary();
      let e = new InterpExpr();
      e.kind = "unary";
      e.op = k;
      e.a = arg;
      e.start = start;
      const res = this.addExpr(e);
      this.leave();
      return res;
    }
    if (k === "++" || k === "--") {
      const start = this.tok.start;
      this.advance();
      const arg = this.parseUnary();
      let e = new InterpExpr();
      e.kind = "update";
      e.op = k;
      e.a = arg;
      e.flag = true;
      e.start = start;
      const res = this.addExpr(e);
      this.leave();
      return res;
    }
    const res = this.parsePostfix();
    this.leave();
    return res;
  }

  parsePostfix(this: Mut<this>): i64 throws InterpError {
    let expr = this.parsePrimary();
    while (true) {
      if (this.tok.kind === "." || this.tok.kind === "?.") {
        const optional = this.tok.kind === "?.";
        const start = this.tok.start;
        this.advance();
        if (optional && this.tok.kind === "[") {
          this.advance();
          const idx = this.parseExpr();
          this.expect("]");
          let e = new InterpExpr();
          e.kind = "index";
          e.a = expr;
          e.b = idx;
          e.flag = true;
          e.start = start;
          expr = this.addExpr(e);
          continue;
        }
        if (this.tok.kind === "eof")
          throw new InterpError(
            "PARSE_ERROR",
            "expected property name",
            this.tok.start,
          );
        const prop = this.tok.text;
        this.advance();
        let e = new InterpExpr();
        e.kind = "member";
        e.a = expr;
        e.op = prop;
        e.flag = optional;
        e.start = start;
        expr = this.addExpr(e);
      } else if (this.tok.kind === "[") {
        const start = this.tok.start;
        this.advance();
        const idx = this.parseExpr();
        this.expect("]");
        let e = new InterpExpr();
        e.kind = "index";
        e.a = expr;
        e.b = idx;
        e.flag = false;
        e.start = start;
        expr = this.addExpr(e);
      } else if (this.tok.kind === "(") {
        const start = this.tok.start;
        this.advance();
        let args: i64[] = [];
        let spreads: boolean[] = [];
        if (this.tok.kind !== ")") {
          while (true) {
            const isSpread = this.match("...");
            args.push(this.parseAssign());
            spreads.push(isSpread);
            if (!this.match(",")) break;
            if (this.tok.kind === ")") break;
          }
        }
        this.expect(")");
        let e = new InterpExpr();
        e.kind = "call";
        e.a = expr;
        e.list = args;
        e.flags = spreads;
        e.start = start;
        expr = this.addExpr(e);
      } else if (this.tok.kind === "++" || this.tok.kind === "--") {
        const op = this.tok.kind;
        const start = this.tok.start;
        this.advance();
        let e = new InterpExpr();
        e.kind = "update";
        e.op = op;
        e.a = expr;
        e.flag = false;
        e.start = start;
        expr = this.addExpr(e);
      } else if (this.tok.kind === "as") {
        this.advance();
        this.skipType();
      } else if (this.tok.kind === "!") {
        // Non-null assertion x!
        this.advance();
      } else {
        break;
      }
    }
    return expr;
  }

  // Scans ahead in O(N) tokens without recursive AST construction to test whether '(' begins an
  // arrow parameter list followed by '=>' (with an optional ': ReturnType' annotation).
  looksLikeArrowFromParen(this: Ref<this>): boolean throws InterpError {
    let scan = new InterpLexer(this.lex.src);
    scan.at = this.lex.at;
    let depth: i64 = 1;
    while (depth > 0) {
      const t = scan.next();
      if (t.kind === "eof") return false;
      if (t.kind === "(" || t.kind === "[" || t.kind === "{") depth += 1;
      else if (t.kind === ")" || t.kind === "]" || t.kind === "}") depth -= 1;
    }
    let next = scan.next();
    if (next.kind === "=>") return true;
    if (next.kind === ":") {
      let angle: i64 = 0;
      let paren: i64 = 0;
      let bracket: i64 = 0;
      let brace: i64 = 0;
      while (true) {
        next = scan.next();
        const k = next.kind;
        if (k === "eof") return false;
        if (angle === 0 && paren === 0 && bracket === 0 && brace === 0) {
          if (k === "=>") return true;
          if (k === ";" || k === "," || k === ")" || k === "]" || k === "}")
            return false;
        }
        if (k === "<") angle += 1;
        else if (k === ">") {
          if (angle > 0) angle -= 1;
        } else if (k === ">>") {
          if (angle >= 2) angle -= 2;
        } else if (k === "(") paren += 1;
        else if (k === ")") {
          if (paren > 0) paren -= 1;
        } else if (k === "[") bracket += 1;
        else if (k === "]") {
          if (bracket > 0) bracket -= 1;
        } else if (k === "{") brace += 1;
        else if (k === "}") {
          if (brace > 0) brace -= 1;
        }
      }
    }
    return false;
  }

  tryParseArrowFromParen(this: Mut<this>): i64 throws InterpError {
    const start = this.tok.start;
    if (!this.looksLikeArrowFromParen()) {
      this.advance(); // consume '('
      const inner = this.parseExpr();
      this.expect(")");
      return inner;
    }
    const savedAt = this.lex.at;
    const savedTok = this.tok.clone();
    this.advance(); // consume '('
    let params: string[] = [];
    let defaults: i64[] = [];
    let ok = true;
    while (this.tok.kind !== ")") {
      if (this.tok.kind === "...") {
        this.advance();
        if (this.tok.kind !== "ident") {
          ok = false;
          break;
        }
        params.push("..." + this.tok.text);
        defaults.push(-1);
        this.advance();
        if (this.match(":")) this.skipType();
        this.match(",");
        break;
      }
      if (this.tok.kind !== "ident") {
        ok = false;
        break;
      }
      const pName = this.tok.text;
      this.advance();
      this.match("?");
      if (this.match(":")) this.skipType();
      let def: i64 = -1;
      if (this.match("=")) def = this.parseAssign();
      params.push(pName);
      defaults.push(def);
      if (!this.match(",")) break;
    }
    if (ok && this.tok.kind === ")") {
      this.advance();
      if (this.match(":")) this.skipType();
      if (this.tok.kind === "=>") {
        this.advance();
        return this.finishArrow(params, defaults, start);
      }
    }
    // Restore and parse grouped expression
    this.lex.at = savedAt;
    this.tok = savedTok;
    this.advance(); // consume '('
    const inner = this.parseExpr();
    this.expect(")");
    return inner;
  }

  parseTemplate(this: Mut<this>): i64 throws InterpError {
    const start = this.tok.start;
    // Current token is template_start, lexer is right after opening '`'
    let parts: string[] = [];
    let exprs: i64[] = [];
    let cur = "";
    while (this.lex.at < this.lex.len) {
      const c = this.lex.ch(this.lex.at);
      if (c === "`") {
        this.lex.at += 1;
        parts.push(cur);
        this.advance();
        let e = new InterpExpr();
        e.kind = "template";
        e.keys = parts;
        e.list = exprs;
        e.start = start;
        return this.addExpr(e);
      }
      if (c === "\\" ) {
        this.lex.at += 1;
        cur += this.lex.readEscape();
      } else if (c === "$" && this.lex.ch(this.lex.at + 1) === "{") {
        parts.push(cur);
        cur = "";
        this.lex.at += 2;
        this.advance();
        const sub = this.parseExpr();
        if (this.tok.kind !== "}")
          throw new InterpError(
            "PARSE_ERROR",
            "expected '}' in template literal",
            this.tok.start,
          );
        exprs.push(sub);
      } else {
        cur += c;
        this.lex.at += 1;
      }
    }
    throw new InterpError("PARSE_ERROR", "unterminated template literal", start);
  }

  parsePrimary(this: Mut<this>): i64 throws InterpError {
    this.enter();
    const res = this.parsePrimaryInner();
    this.leave();
    return res;
  }

  parsePrimaryInner(this: Mut<this>): i64 throws InterpError {
    const k = this.tok.kind;
    const start = this.tok.start;
    if (k === "undefined") {
      this.advance();
      let e = new InterpExpr();
      e.kind = "undef";
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "null") {
      this.advance();
      let e = new InterpExpr();
      e.kind = "null";
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "true" || k === "false") {
      this.advance();
      let e = new InterpExpr();
      e.kind = "bool";
      e.boolVal = k === "true";
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "number") {
      const v = this.tok.numVal;
      this.advance();
      let e = new InterpExpr();
      e.kind = "num";
      e.numVal = v;
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "string") {
      const s = this.tok.text;
      this.advance();
      let e = new InterpExpr();
      e.kind = "str";
      e.op = s;
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "template_start") {
      return this.parseTemplate();
    }
    if (k === "ident") {
      const name = this.tok.text;
      this.advance();
      let e = new InterpExpr();
      e.kind = "ident";
      e.op = name;
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "(") {
      return this.tryParseArrowFromParen();
    }
    if (k === "[") {
      this.advance();
      let items: i64[] = [];
      let spreads: boolean[] = [];
      if (this.tok.kind !== "]") {
        while (true) {
          const isSpread = this.match("...");
          items.push(this.parseAssign());
          spreads.push(isSpread);
          if (!this.match(",")) break;
          if (this.tok.kind === "]") break;
        }
      }
      this.expect("]");
      let e = new InterpExpr();
      e.kind = "array";
      e.list = items;
      e.flags = spreads;
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "{") {
      this.advance();
      let keys: string[] = [];
      let vals: i64[] = [];
      let spreads: boolean[] = [];
      if (this.tok.kind !== "}") {
        while (true) {
          if (this.match("...")) {
            keys.push("");
            vals.push(this.parseAssign());
            spreads.push(true);
          } else {
            let key = "";
            let isIdentKey = false;
            if (this.tok.kind === "string" || this.tok.kind === "number") {
              key =
                this.tok.kind === "string"
                  ? this.tok.text
                  : interpFormatNum(this.tok.numVal);
              this.advance();
            } else if (this.tok.kind !== "eof" && this.tok.kind !== "}") {
              key = this.tok.text;
              isIdentKey = this.tok.kind === "ident";
              this.advance();
            } else {
              throw new InterpError(
                "PARSE_ERROR",
                "expected property key",
                this.tok.start,
              );
            }
            if (this.match(":")) {
              keys.push(key);
              vals.push(this.parseAssign());
              spreads.push(false);
            } else if (isIdentKey) {
              // Shorthand property { x }
              let idE = new InterpExpr();
              idE.kind = "ident";
              idE.op = key;
              idE.start = start;
              keys.push(key);
              vals.push(this.addExpr(idE));
              spreads.push(false);
            } else {
              throw new InterpError(
                "PARSE_ERROR",
                "expected ':' after property key",
                this.tok.start,
              );
            }
          }
          if (!this.match(",")) break;
          if (this.tok.kind === "}") break;
        }
      }
      this.expect("}");
      let e = new InterpExpr();
      e.kind = "object";
      e.keys = keys;
      e.list = vals;
      e.flags = spreads;
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "function") {
      this.advance();
      let name = "";
      if (this.tok.kind === "ident") {
        name = this.tok.text;
        this.advance();
      }
      const sig = this.parseParams();
      const body = this.parseBlock();
      let e = new InterpExpr();
      e.kind = "fn";
      e.op = name;
      e.keys = sig.params;
      e.list = sig.defaults;
      e.a = body;
      e.flag = false;
      e.start = start;
      return this.addExpr(e);
    }
    if (k === "new") {
      this.advance();
      // Support `new Error(msg)` as calling the Error constructor
      return this.parsePostfix();
    }
    throw new InterpError(
      "PARSE_ERROR",
      `unexpected token '${k}'`,
      start,
    );
  }
}

// --- VM Values & Heap ---

const VM_UNDEF: i64 = 0;
const VM_NULL: i64 = 1;
const VM_BOOL: i64 = 2;
const VM_NUM: i64 = 3;
const VM_STR: i64 = 4;
const VM_ARR: i64 = 5;
const VM_OBJ: i64 = 6;
const VM_CLOSURE: i64 = 7;
const VM_HOST_FN: i64 = 8;
const VM_BUILTIN: i64 = 9;

const SIG_NONE: i64 = 0;
const SIG_RETURN: i64 = 1;
const SIG_BREAK: i64 = 2;
const SIG_CONTINUE: i64 = 3;
const SIG_THROW: i64 = 4;

class VmVal {
  kind: i64 = VM_UNDEF;
  boolVal: boolean = false;
  numVal: f64 = 0;
  strVal: string = "";
  refId: i64 = -1;
  builtin: string = "";
  recvId: i64 = -1;
  recvKind: i64 = VM_UNDEF;
  recvStr: string = "";
}

function vmUndef(): VmVal {
  return new VmVal();
}

function vmNull(): VmVal {
  let v = new VmVal();
  v.kind = VM_NULL;
  return v;
}

function vmBool(b: boolean): VmVal {
  let v = new VmVal();
  v.kind = VM_BOOL;
  v.boolVal = b;
  return v;
}

function vmNum(n: f64): VmVal {
  let v = new VmVal();
  v.kind = VM_NUM;
  v.numVal = n;
  return v;
}

function vmStr(s: string): VmVal {
  let v = new VmVal();
  v.kind = VM_STR;
  v.strVal = s;
  return v;
}

function vmArr(id: i64): VmVal {
  let v = new VmVal();
  v.kind = VM_ARR;
  v.refId = id;
  return v;
}

function vmObj(id: i64): VmVal {
  let v = new VmVal();
  v.kind = VM_OBJ;
  v.refId = id;
  return v;
}

function vmClosure(id: i64): VmVal {
  let v = new VmVal();
  v.kind = VM_CLOSURE;
  v.refId = id;
  return v;
}

function vmHostFn(id: i64): VmVal {
  let v = new VmVal();
  v.kind = VM_HOST_FN;
  v.refId = id;
  return v;
}

function vmBuiltin(name: string): VmVal {
  let v = new VmVal();
  v.kind = VM_BUILTIN;
  v.builtin = name;
  return v;
}

function vmClone(v: Ref<VmVal>): VmVal {
  let out = new VmVal();
  out.kind = v.kind;
  out.boolVal = v.boolVal;
  out.numVal = v.numVal;
  out.strVal = v.strVal;
  out.refId = v.refId;
  out.builtin = v.builtin;
  out.recvId = v.recvId;
  out.recvKind = v.recvKind;
  out.recvStr = v.recvStr;
  return out;
}

class VmArray {
  items: VmVal[] = [];
}

class VmObject {
  keys: string[] = [];
  vals: VmVal[] = [];
  index: Map<string, usize> = new Map<string, usize>();
}

class VmClosure {
  name: string = "";
  params: string[] = [];
  defaults: i64[] = [];
  body: i64 = -1;
  isExpr: boolean = false;
  envId: i64 = 0;
}

class VmEnv {
  parent: i64 = -1;
  names: string[] = [];
  vals: VmVal[] = [];
  consts: boolean[] = [];
  index: Map<string, usize> = new Map<string, usize>();
}

// --- Virtual Machine ---

class InterpVm {
  ast: InterpAst;
  maxSteps: i64;
  maxMemoryBytes: i64;
  maxDepth: i64;
  steps: i64 = 0;
  memBytes: i64 = 0;
  depth: i64 = 0;

  arrays: VmArray[] = [];
  objects: VmObject[] = [];
  closures: VmClosure[] = [];
  envs: VmEnv[] = [];

  hostFnNames: string[] = [];
  hostFns: InterpHostFn[] = [];

  sigKind: i64 = SIG_NONE;
  sigVal: VmVal = new VmVal();

  constructor(
    ast: InterpAst,
    maxSteps: i64,
    maxMemoryBytes: i64,
    maxDepth: i64,
    initialMem: i64,
  ) {
    this.ast = ast;
    this.maxSteps = maxSteps;
    this.maxMemoryBytes = maxMemoryBytes;
    this.maxDepth = maxDepth;
    this.memBytes = initialMem;
  }

  step(this: Mut<this>, offset: i64 = -1): void throws InterpError {
    this.steps += 1;
    if (this.steps > this.maxSteps)
      throw new InterpError(
        "STEP_LIMIT",
        `step limit exceeded (${this.maxSteps})`,
        offset,
      );
  }

  chargeMem(this: Mut<this>, bytes: i64, offset: i64 = -1): void throws InterpError {
    if (bytes <= 0) return;
    if (this.memBytes + bytes > this.maxMemoryBytes)
      throw new InterpError(
        "MEMORY_LIMIT",
        `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
        offset,
      );
    this.memBytes += bytes;
  }

  allocStr(this: Mut<this>, s: string, offset: i64 = -1): VmVal throws InterpError {
    this.chargeMem(32 + (s.length as i64), offset);
    return vmStr(s);
  }

  allocArray(this: Mut<this>, items: VmVal[], offset: i64 = -1): i64 throws InterpError {
    this.chargeMem(64 + (items.length as i64) * 24, offset);
    const id = this.arrays.length as i64;
    let a = new VmArray();
    a.items = items;
    this.arrays.push(a);
    return id;
  }

  allocObject(this: Mut<this>, offset: i64 = -1): i64 throws InterpError {
    this.chargeMem(64, offset);
    const id = this.objects.length as i64;
    this.objects.push(new VmObject());
    return id;
  }

  objSet(
    this: Mut<this>,
    objId: i64,
    key: string,
    val: VmVal,
    offset: i64 = -1,
  ): void throws InterpError {
    const existing = this.objects[objId as usize]!.index.get(key);
    if (existing !== undefined) {
      this.objects[objId as usize]!.vals[existing!] = val;
      return;
    }
    this.chargeMem(48 + (key.length as i64), offset);
    const idx = this.objects[objId as usize]!.keys.length;
    this.objects[objId as usize]!.keys.push(key);
    this.objects[objId as usize]!.vals.push(val);
    this.objects[objId as usize]!.index.set(key, idx);
  }

  objGet(this: Ref<this>, objId: i64, key: string): VmVal {
    const idx = this.objects[objId as usize]!.index.get(key);
    if (idx === undefined) return vmUndef();
    return vmClone(this.objects[objId as usize]!.vals[idx!]!);
  }

  objHas(this: Ref<this>, objId: i64, key: string): boolean {
    return this.objects[objId as usize]!.index.has(key);
  }

  allocEnv(this: Mut<this>, parent: i64, offset: i64 = -1): i64 throws InterpError {
    this.chargeMem(64, offset);
    const id = this.envs.length as i64;
    let e = new VmEnv();
    e.parent = parent;
    this.envs.push(e);
    return id;
  }

  envDefine(
    this: Mut<this>,
    envId: i64,
    name: string,
    val: VmVal,
    isConst: boolean,
    offset: i64 = -1,
  ): void throws InterpError {
    const existing = this.envs[envId as usize]!.index.get(name);
    if (existing !== undefined) {
      this.envs[envId as usize]!.vals[existing!] = val;
      this.envs[envId as usize]!.consts[existing!] = isConst;
      return;
    }
    this.chargeMem(48 + (name.length as i64), offset);
    const idx = this.envs[envId as usize]!.names.length;
    this.envs[envId as usize]!.names.push(name);
    this.envs[envId as usize]!.vals.push(val);
    this.envs[envId as usize]!.consts.push(isConst);
    this.envs[envId as usize]!.index.set(name, idx);
  }

  envGet(this: Mut<this>, envId: i64, name: string, offset: i64): VmVal throws InterpError {
    let cur = envId;
    while (cur >= 0) {
      const idx = this.envs[cur as usize]!.index.get(name);
      if (idx !== undefined) return vmClone(this.envs[cur as usize]!.vals[idx!]!);
      cur = this.envs[cur as usize]!.parent;
    }
    this.raiseRuntime(`ReferenceError: ${name} is not defined`, offset);
    return vmUndef();
  }

  envHas(this: Ref<this>, envId: i64, name: string): boolean {
    let cur = envId;
    while (cur >= 0) {
      if (this.envs[cur as usize]!.index.has(name)) return true;
      cur = this.envs[cur as usize]!.parent;
    }
    return false;
  }

  envSet(
    this: Mut<this>,
    envId: i64,
    name: string,
    val: VmVal,
    offset: i64,
  ): void throws InterpError {
    let cur = envId;
    while (cur >= 0) {
      const idx = this.envs[cur as usize]!.index.get(name);
      if (idx !== undefined) {
        if (this.envs[cur as usize]!.consts[idx!]!) {
          this.raiseRuntime(
            `TypeError: assignment to constant variable '${name}'`,
            offset,
          );
          return;
        }
        this.envs[cur as usize]!.vals[idx!] = val;
        return;
      }
      cur = this.envs[cur as usize]!.parent;
    }
    this.raiseRuntime(`ReferenceError: ${name} is not defined`, offset);
  }

  raiseRuntime(this: Mut<this>, msg: string, offset: i64 = -1): void throws InterpError {
    const objId = this.allocObject(offset);
    const errName = this.allocStr("Error", offset);
    const errMsg = this.allocStr(msg, offset);
    this.objSet(objId, "name", errName, offset);
    this.objSet(objId, "message", errMsg, offset);
    this.sigKind = SIG_THROW;
    this.sigVal = vmObj(objId);
  }

  truthy(this: Ref<this>, v: Ref<VmVal>): boolean {
    if (v.kind === VM_UNDEF || v.kind === VM_NULL) return false;
    if (v.kind === VM_BOOL) return v.boolVal;
    if (v.kind === VM_NUM) return v.numVal !== 0.0 && v.numVal === v.numVal;
    if (v.kind === VM_STR) return v.strVal.length > 0;
    return true;
  }

  toNumber(this: Ref<this>, v: Ref<VmVal>): f64 {
    if (v.kind === VM_NUM) return v.numVal;
    if (v.kind === VM_BOOL) return v.boolVal ? 1.0 : 0.0;
    if (v.kind === VM_NULL) return 0.0;
    if (v.kind === VM_STR) {
      const trimmed = v.strVal.trim();
      if (trimmed === "") return 0.0;
      return parseFloat(trimmed) ?? (0.0 / 0.0);
    }
    return 0.0 / 0.0;
  }

  valToString(this: Mut<this>, v: Ref<VmVal>, depth: i64 = 0): string throws InterpError {
    if (depth > 32) return "...";
    if (v.kind === VM_UNDEF) return "undefined";
    if (v.kind === VM_NULL) return "null";
    if (v.kind === VM_BOOL) return v.boolVal ? "true" : "false";
    if (v.kind === VM_NUM) return interpFormatNum(v.numVal);
    if (v.kind === VM_STR) return v.strVal;
    if (v.kind === VM_CLOSURE || v.kind === VM_HOST_FN || v.kind === VM_BUILTIN)
      return "[Function]";
    if (v.kind === VM_ARR) {
      const n = this.arrays[v.refId as usize]!.items.length;
      let parts: string[] = [];
      let totalLen: i64 = 0;
      for (let i: usize = 0; i < n; i++) {
        this.step();
        const item = vmClone(this.arrays[v.refId as usize]!.items[i]!);
        const s = this.valToString(item, depth + 1);
        totalLen += (s.length as i64) + 1;
        if (this.memBytes + totalLen > this.maxMemoryBytes)
          throw new InterpError(
            "MEMORY_LIMIT",
            `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          );
        parts.push(s);
      }
      return parts.join(",");
    }
    return "[object Object]";
  }

  strictEq(this: Ref<this>, a: Ref<VmVal>, b: Ref<VmVal>): boolean {
    if (a.kind !== b.kind) return false;
    if (a.kind === VM_UNDEF || a.kind === VM_NULL) return true;
    if (a.kind === VM_BOOL) return a.boolVal === b.boolVal;
    if (a.kind === VM_NUM) return a.numVal === b.numVal;
    if (a.kind === VM_STR) return a.strVal === b.strVal;
    if (a.kind === VM_BUILTIN) return a.builtin === b.builtin;
    return a.refId === b.refId;
  }

  looseEq(this: Ref<this>, a: Ref<VmVal>, b: Ref<VmVal>): boolean {
    if (a.kind === b.kind) return this.strictEq(a, b);
    if (
      (a.kind === VM_NULL && b.kind === VM_UNDEF) ||
      (a.kind === VM_UNDEF && b.kind === VM_NULL)
    )
      return true;
    if (a.kind === VM_NUM && b.kind === VM_STR)
      return a.numVal === this.toNumber(b);
    if (a.kind === VM_STR && b.kind === VM_NUM)
      return this.toNumber(a) === b.numVal;
    if (a.kind === VM_BOOL) return this.toNumber(a) === this.toNumber(b);
    if (b.kind === VM_BOOL) return this.toNumber(a) === this.toNumber(b);
    return false;
  }

  fromPublic(this: Mut<this>, v: Ref<InterpValue>): VmVal throws InterpError {
    if (v.kind === "undefined") return vmUndef();
    if (v.kind === "null") return vmNull();
    if (v.kind === "boolean") return vmBool(v.boolVal);
    if (v.kind === "number") return vmNum(v.numVal);
    if (v.kind === "string") return this.allocStr(v.strVal);
    if (v.kind === "array") {
      let items: VmVal[] = [];
      for (const item of v.items) items.push(this.fromPublic(item));
      return vmArr(this.allocArray(items));
    }
    if (v.kind === "object") {
      const objId = this.allocObject();
      for (const [k, val] of v.entries) {
        const converted = this.fromPublic(val);
        this.objSet(objId, k, converted);
      }
      return vmObj(objId);
    }
    return vmUndef();
  }

  toPublic(this: Mut<this>, v: Ref<VmVal>): InterpValue throws InterpError {
    let seenArr = new Set<i64>();
    let seenObj = new Set<i64>();
    return this.toPublicInner(v, 0, seenArr, seenObj);
  }

  toPublicInner(
    this: Mut<this>,
    v: Ref<VmVal>,
    depth: i64,
    seenArr: Mut<Set<i64>>,
    seenObj: Mut<Set<i64>>,
  ): InterpValue throws InterpError {
    this.step();
    if (depth > this.maxDepth)
      throw new InterpError(
        "DEPTH_LIMIT",
        `value conversion depth limit exceeded (${this.maxDepth})`,
      );
    if (v.kind === VM_UNDEF) return InterpValue.undefined();
    if (v.kind === VM_NULL) return InterpValue.null();
    if (v.kind === VM_BOOL) return InterpValue.bool(v.boolVal);
    if (v.kind === VM_NUM) return InterpValue.number(v.numVal);
    if (v.kind === VM_STR) {
      this.chargeMem(32 + (v.strVal.length as i64));
      return InterpValue.string(v.strVal);
    }
    if (v.kind === VM_ARR) {
      if (seenArr.has(v.refId))
        throw new InterpError("RUNTIME_ERROR", "circular reference in result");
      seenArr.add(v.refId);
      const n = this.arrays[v.refId as usize]!.items.length;
      this.chargeMem(64);
      let items: InterpValue[] = [];
      for (let i: usize = 0; i < n; i++) {
        this.chargeMem(24);
        const item = vmClone(this.arrays[v.refId as usize]!.items[i]!);
        items.push(this.toPublicInner(item, depth + 1, seenArr, seenObj));
      }
      seenArr.delete(v.refId);
      return InterpValue.array(items);
    }
    if (v.kind === VM_OBJ) {
      if (seenObj.has(v.refId))
        throw new InterpError("RUNTIME_ERROR", "circular reference in result");
      seenObj.add(v.refId);
      this.chargeMem(64);
      let entries = new Map<string, InterpValue>();
      const n = this.objects[v.refId as usize]!.keys.length;
      for (let i: usize = 0; i < n; i++) {
        const k = this.objects[v.refId as usize]!.keys[i]!;
        this.chargeMem(48 + (k.length as i64));
        const val = vmClone(this.objects[v.refId as usize]!.vals[i]!);
        entries.set(k, this.toPublicInner(val, depth + 1, seenArr, seenObj));
      }
      seenObj.delete(v.refId);
      return InterpValue.object(entries);
    }
    return new InterpValue("function");
  }

  // Serializes a VM value directly to JSON with cycle detection, step limits, and pre-allocation
  // memory accounting so cyclic objects and exponential DAGs cannot hang or OOM the host.
  stringifyJson(
    this: Mut<this>,
    v: Ref<VmVal>,
    depth: i64,
    seenArr: Mut<Set<i64>>,
    seenObj: Mut<Set<i64>>,
    start: i64,
  ): string throws InterpError {
    this.step(start);
    if (depth > this.maxDepth)
      throw new InterpError(
        "DEPTH_LIMIT",
        `JSON.stringify nesting depth limit exceeded (${this.maxDepth})`,
        start,
      );
    if (v.kind === VM_NULL || v.kind === VM_UNDEF) return "null";
    if (v.kind === VM_BOOL) return v.boolVal ? "true" : "false";
    if (v.kind === VM_NUM) {
      if (v.numVal - v.numVal !== 0.0) return "null";
      return interpFormatNum(v.numVal);
    }
    if (v.kind === VM_STR) {
      this.chargeMem(32 + (v.strVal.length as i64) * 2, start);
      return JSON.stringify(v.strVal);
    }
    if (v.kind === VM_ARR) {
      if (seenArr.has(v.refId)) {
        this.raiseRuntime("TypeError: Converting circular structure to JSON", start);
        return "";
      }
      seenArr.add(v.refId);
      const n = this.arrays[v.refId as usize]!.items.length;
      let out = "[";
      this.chargeMem(2, start);
      for (let i: usize = 0; i < n; i++) {
        const item = vmClone(this.arrays[v.refId as usize]!.items[i]!);
        const piece =
          item.kind === VM_UNDEF ||
          item.kind === VM_CLOSURE ||
          item.kind === VM_HOST_FN ||
          item.kind === VM_BUILTIN
            ? "null"
            : this.stringifyJson(item, depth + 1, seenArr, seenObj, start);
        if (this.sigKind !== SIG_NONE) {
          seenArr.delete(v.refId);
          return "";
        }
        const addLen = (piece.length as i64) + (i > 0 ? 1 : 0);
        this.chargeMem(addLen, start);
        if (i > 0) out += ",";
        out += piece;
      }
      seenArr.delete(v.refId);
      out += "]";
      return out;
    }
    if (v.kind === VM_OBJ) {
      if (seenObj.has(v.refId)) {
        this.raiseRuntime("TypeError: Converting circular structure to JSON", start);
        return "";
      }
      seenObj.add(v.refId);
      const n = this.objects[v.refId as usize]!.keys.length;
      let out = "{";
      this.chargeMem(2, start);
      let wrote: i64 = 0;
      for (let i: usize = 0; i < n; i++) {
        const val = vmClone(this.objects[v.refId as usize]!.vals[i]!);
        if (
          val.kind === VM_UNDEF ||
          val.kind === VM_CLOSURE ||
          val.kind === VM_HOST_FN ||
          val.kind === VM_BUILTIN
        )
          continue;
        const k = this.objects[v.refId as usize]!.keys[i]!;
        this.chargeMem(4 + (k.length as i64) * 2, start);
        const keyJson = JSON.stringify(k);
        const valJson = this.stringifyJson(val, depth + 1, seenArr, seenObj, start);
        if (this.sigKind !== SIG_NONE) {
          seenObj.delete(v.refId);
          return "";
        }
        const addLen = (keyJson.length as i64) + (valJson.length as i64) + 2;
        this.chargeMem(addLen, start);
        if (wrote > 0) out += ",";
        out += keyJson + ":" + valJson;
        wrote += 1;
      }
      seenObj.delete(v.refId);
      out += "}";
      return out;
    }
    return "null";
  }

  seedBuiltins(this: Mut<this>, envId: i64): void throws InterpError {
    // Pure Math object
    const mathId = this.allocObject();
    this.objSet(mathId, "PI", vmNum(3.141592653589793));
    this.objSet(mathId, "E", vmNum(2.718281828459045));
    const mathFns = [
      "abs",
      "floor",
      "ceil",
      "round",
      "trunc",
      "min",
      "max",
      "pow",
      "sqrt",
      "sign",
      "log",
      "exp",
      "sin",
      "cos",
      "tan",
    ];
    for (const f of mathFns)
      this.objSet(mathId, f, vmBuiltin("Math." + f));
    this.envDefine(envId, "Math", vmObj(mathId), true);

    // Pure Object namespace
    const objNs = this.allocObject();
    this.objSet(objNs, "keys", vmBuiltin("Object.keys"));
    this.objSet(objNs, "values", vmBuiltin("Object.values"));
    this.objSet(objNs, "entries", vmBuiltin("Object.entries"));
    this.objSet(objNs, "assign", vmBuiltin("Object.assign"));
    this.envDefine(envId, "Object", vmObj(objNs), true);

    // Pure Array namespace
    const arrNs = this.allocObject();
    this.objSet(arrNs, "isArray", vmBuiltin("Array.isArray"));
    this.envDefine(envId, "Array", vmObj(arrNs), true);

    // Pure JSON namespace
    const jsonNs = this.allocObject();
    this.objSet(jsonNs, "stringify", vmBuiltin("JSON.stringify"));
    this.objSet(jsonNs, "parse", vmBuiltin("JSON.parse"));
    this.envDefine(envId, "JSON", vmObj(jsonNs), true);

    // Pure global functions & constants
    this.envDefine(envId, "Number", vmBuiltin("Number"), true);
    this.envDefine(envId, "String", vmBuiltin("String"), true);
    this.envDefine(envId, "Boolean", vmBuiltin("Boolean"), true);
    this.envDefine(envId, "parseInt", vmBuiltin("parseInt"), true);
    this.envDefine(envId, "parseFloat", vmBuiltin("parseFloat"), true);
    this.envDefine(envId, "isNaN", vmBuiltin("isNaN"), true);
    this.envDefine(envId, "isFinite", vmBuiltin("isFinite"), true);
    this.envDefine(envId, "Error", vmBuiltin("Error"), true);
    this.envDefine(envId, "NaN", vmNum(0.0 / 0.0), true);
    this.envDefine(envId, "Infinity", vmNum(1.0 / 0.0), true);
  }

  hoistFunctions(
    this: Mut<this>,
    stmts: Ref<i64[]>,
    envId: i64,
  ): void throws InterpError {
    for (const sid of stmts) {
      if (this.ast.stmts[sid as usize]!.kind === "fn") {
        const name = this.ast.stmts[sid as usize]!.name;
        const params = this.ast.stmts[sid as usize]!.params.clone();
        const defaults = this.ast.stmts[sid as usize]!.defaults.clone();
        const body = this.ast.stmts[sid as usize]!.a;
        const start = this.ast.stmts[sid as usize]!.start;
        this.chargeMem(64, start);
        const cid = this.closures.length as i64;
        let cl = new VmClosure();
        cl.name = name;
        cl.params = params;
        cl.defaults = defaults;
        cl.body = body;
        cl.isExpr = false;
        cl.envId = envId;
        this.closures.push(cl);
        this.envDefine(envId, name, vmClosure(cid), false, start);
      }
    }
  }

  execProgram(this: Mut<this>, envId: i64): VmVal throws InterpError {
    const top = this.ast.topStmts.clone();
    this.hoistFunctions(top, envId);
    let last = vmUndef();
    for (const sid of top) {
      last = this.execStmt(sid, envId);
      if (this.sigKind === SIG_RETURN) {
        const ret = vmClone(this.sigVal);
        this.sigKind = SIG_NONE;
        this.sigVal = vmUndef();
        return ret;
      }
      if (this.sigKind === SIG_THROW) {
        const thrown = vmClone(this.sigVal);
        const msg = this.errorMessage(thrown);
        this.sigKind = SIG_NONE;
        this.sigVal = vmUndef();
        throw new InterpError("RUNTIME_ERROR", msg);
      }
      if (this.sigKind === SIG_BREAK || this.sigKind === SIG_CONTINUE) {
        this.sigKind = SIG_NONE;
        throw new InterpError(
          "RUNTIME_ERROR",
          "illegal break or continue outside loop",
        );
      }
    }
    return last;
  }

  errorMessage(this: Mut<this>, v: Ref<VmVal>): string throws InterpError {
    if (v.kind === VM_OBJ && this.objHas(v.refId, "message")) {
      const m = this.objGet(v.refId, "message");
      return this.valToString(m);
    }
    return this.valToString(v);
  }

  execStmt(this: Mut<this>, sid: i64, envId: i64): VmVal throws InterpError {
    const kind = this.ast.stmts[sid as usize]!.kind;
    const start = this.ast.stmts[sid as usize]!.start;
    this.step(start);

    if (kind === "empty" || kind === "fn") return vmUndef();

    if (kind === "expr") {
      const eid = this.ast.stmts[sid as usize]!.a;
      return this.evalExpr(eid, envId);
    }

    if (kind === "let") {
      const name = this.ast.stmts[sid as usize]!.name;
      const isConst = this.ast.stmts[sid as usize]!.flag;
      const initId = this.ast.stmts[sid as usize]!.a;
      let val = vmUndef();
      if (initId >= 0) {
        val = this.evalExpr(initId, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      this.envDefine(envId, name, val, isConst, start);
      return vmUndef();
    }

    if (kind === "decl_list") {
      const subs = this.ast.stmts[sid as usize]!.stmts.clone();
      for (const sub of subs) {
        this.execStmt(sub, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      return vmUndef();
    }

    if (kind === "block") {
      const childEnv = this.allocEnv(envId, start);
      const stmts = this.ast.stmts[sid as usize]!.stmts.clone();
      this.hoistFunctions(stmts, childEnv);
      let last = vmUndef();
      for (const sub of stmts) {
        last = this.execStmt(sub, childEnv);
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      return last;
    }

    if (kind === "if") {
      const condId = this.ast.stmts[sid as usize]!.a;
      const thenId = this.ast.stmts[sid as usize]!.b;
      const elseId = this.ast.stmts[sid as usize]!.c;
      const cond = this.evalExpr(condId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (this.truthy(cond)) return this.execStmt(thenId, envId);
      if (elseId >= 0) return this.execStmt(elseId, envId);
      return vmUndef();
    }

    if (kind === "while") {
      const condId = this.ast.stmts[sid as usize]!.a;
      const bodyId = this.ast.stmts[sid as usize]!.b;
      while (true) {
        this.step(start);
        const cond = this.evalExpr(condId, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (!this.truthy(cond)) break;
        this.execStmt(bodyId, envId);
        if (this.sigKind === SIG_BREAK) {
          this.sigKind = SIG_NONE;
          break;
        }
        if (this.sigKind === SIG_CONTINUE) {
          this.sigKind = SIG_NONE;
          continue;
        }
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      return vmUndef();
    }

    if (kind === "for") {
      const initId = this.ast.stmts[sid as usize]!.a;
      const condId = this.ast.stmts[sid as usize]!.b;
      const updateId = this.ast.stmts[sid as usize]!.c;
      const bodyId = this.ast.stmts[sid as usize]!.d;
      const loopEnv = this.allocEnv(envId, start);
      if (initId >= 0) {
        this.execStmt(initId, loopEnv);
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      while (true) {
        this.step(start);
        if (condId >= 0) {
          const cond = this.evalExpr(condId, loopEnv);
          if (this.sigKind !== SIG_NONE) return vmUndef();
          if (!this.truthy(cond)) break;
        }
        this.execStmt(bodyId, loopEnv);
        if (this.sigKind === SIG_BREAK) {
          this.sigKind = SIG_NONE;
          break;
        }
        if (this.sigKind === SIG_CONTINUE) {
          this.sigKind = SIG_NONE;
        } else if (this.sigKind !== SIG_NONE) {
          return vmUndef();
        }
        if (updateId >= 0) {
          this.evalExpr(updateId, loopEnv);
          if (this.sigKind !== SIG_NONE) return vmUndef();
        }
      }
      return vmUndef();
    }

    if (kind === "forOf") {
      const varName = this.ast.stmts[sid as usize]!.name;
      const isConst = this.ast.stmts[sid as usize]!.flag;
      const iterId = this.ast.stmts[sid as usize]!.a;
      const bodyId = this.ast.stmts[sid as usize]!.b;
      const iter = this.evalExpr(iterId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (iter.kind === VM_ARR) {
        let i: usize = 0;
        while (i < this.arrays[iter.refId as usize]!.items.length) {
          this.step(start);
          const item = vmClone(this.arrays[iter.refId as usize]!.items[i]!);
          const iterEnv = this.allocEnv(envId, start);
          this.envDefine(iterEnv, varName, item, isConst, start);
          this.execStmt(bodyId, iterEnv);
          if (this.sigKind === SIG_BREAK) {
            this.sigKind = SIG_NONE;
            break;
          }
          if (this.sigKind === SIG_CONTINUE) {
            this.sigKind = SIG_NONE;
          } else if (this.sigKind !== SIG_NONE) {
            return vmUndef();
          }
          i += 1;
        }
      } else if (iter.kind === VM_STR) {
        const len = iter.strVal.length as i64;
        for (let i: i64 = 0; i < len; i++) {
          this.step(start);
          const ch = this.allocStr(iter.strVal.charAt(i), start);
          const iterEnv = this.allocEnv(envId, start);
          this.envDefine(iterEnv, varName, ch, isConst, start);
          this.execStmt(bodyId, iterEnv);
          if (this.sigKind === SIG_BREAK) {
            this.sigKind = SIG_NONE;
            break;
          }
          if (this.sigKind === SIG_CONTINUE) {
            this.sigKind = SIG_NONE;
          } else if (this.sigKind !== SIG_NONE) {
            return vmUndef();
          }
        }
      } else {
        this.raiseRuntime("TypeError: value is not iterable", start);
      }
      return vmUndef();
    }

    if (kind === "forIn") {
      const varName = this.ast.stmts[sid as usize]!.name;
      const isConst = this.ast.stmts[sid as usize]!.flag;
      const iterId = this.ast.stmts[sid as usize]!.a;
      const bodyId = this.ast.stmts[sid as usize]!.b;
      const iter = this.evalExpr(iterId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (iter.kind === VM_OBJ) {
        const keys = this.objects[iter.refId as usize]!.keys.clone();
        for (const k of keys) {
          this.step(start);
          const kv = this.allocStr(k, start);
          const iterEnv = this.allocEnv(envId, start);
          this.envDefine(iterEnv, varName, kv, isConst, start);
          this.execStmt(bodyId, iterEnv);
          if (this.sigKind === SIG_BREAK) {
            this.sigKind = SIG_NONE;
            break;
          }
          if (this.sigKind === SIG_CONTINUE) {
            this.sigKind = SIG_NONE;
          } else if (this.sigKind !== SIG_NONE) {
            return vmUndef();
          }
        }
      } else if (iter.kind === VM_ARR) {
        const n = this.arrays[iter.refId as usize]!.items.length as i64;
        for (let i: i64 = 0; i < n; i++) {
          this.step(start);
          const kv = this.allocStr(String(i), start);
          const iterEnv = this.allocEnv(envId, start);
          this.envDefine(iterEnv, varName, kv, isConst, start);
          this.execStmt(bodyId, iterEnv);
          if (this.sigKind === SIG_BREAK) {
            this.sigKind = SIG_NONE;
            break;
          }
          if (this.sigKind === SIG_CONTINUE) {
            this.sigKind = SIG_NONE;
          } else if (this.sigKind !== SIG_NONE) {
            return vmUndef();
          }
        }
      }
      return vmUndef();
    }

    if (kind === "return") {
      const exprId = this.ast.stmts[sid as usize]!.a;
      let val = vmUndef();
      if (exprId >= 0) {
        val = this.evalExpr(exprId, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      this.sigKind = SIG_RETURN;
      this.sigVal = val;
      return vmUndef();
    }

    if (kind === "break") {
      this.sigKind = SIG_BREAK;
      return vmUndef();
    }

    if (kind === "continue") {
      this.sigKind = SIG_CONTINUE;
      return vmUndef();
    }

    if (kind === "throw") {
      const exprId = this.ast.stmts[sid as usize]!.a;
      const val = this.evalExpr(exprId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      this.sigKind = SIG_THROW;
      this.sigVal = val;
      return vmUndef();
    }

    if (kind === "try") {
      const tryId = this.ast.stmts[sid as usize]!.a;
      const catchId = this.ast.stmts[sid as usize]!.b;
      const finallyId = this.ast.stmts[sid as usize]!.c;
      const catchName = this.ast.stmts[sid as usize]!.name;

      // Limit errors (STEP_LIMIT, MEMORY_LIMIT, DEPTH_LIMIT) are host InterpErrors and bypass
      // script try/catch/finally completely.
      this.execStmt(tryId, envId);
      if (this.sigKind === SIG_THROW && catchId >= 0) {
        const thrown = vmClone(this.sigVal);
        this.sigKind = SIG_NONE;
        this.sigVal = vmUndef();
        const catchEnv = this.allocEnv(envId, start);
        if (catchName !== "")
          this.envDefine(catchEnv, catchName, thrown, false, start);
        this.execStmt(catchId, catchEnv);
      }
      if (finallyId >= 0) {
        const savedKind = this.sigKind;
        const savedVal = vmClone(this.sigVal);
        this.sigKind = SIG_NONE;
        this.sigVal = vmUndef();
        this.execStmt(finallyId, envId);
        if (this.sigKind === SIG_NONE) {
          this.sigKind = savedKind;
          this.sigVal = savedVal;
        }
      }
      return vmUndef();
    }

    return vmUndef();
  }

  // --- Expression Evaluation ---

  evalExpr(this: Mut<this>, eid: i64, envId: i64): VmVal throws InterpError {
    const kind = this.ast.exprs[eid as usize]!.kind;
    const start = this.ast.exprs[eid as usize]!.start;
    this.step(start);

    if (kind === "undef") return vmUndef();
    if (kind === "null") return vmNull();
    if (kind === "bool") return vmBool(this.ast.exprs[eid as usize]!.boolVal);
    if (kind === "num") return vmNum(this.ast.exprs[eid as usize]!.numVal);
    if (kind === "str")
      return this.allocStr(this.ast.exprs[eid as usize]!.op, start);

    if (kind === "ident") {
      const name = this.ast.exprs[eid as usize]!.op;
      return this.envGet(envId, name, start);
    }

    if (kind === "template") {
      const parts = this.ast.exprs[eid as usize]!.keys.clone();
      const exprs = this.ast.exprs[eid as usize]!.list.clone();
      let out = parts[0]!;
      this.chargeMem(32 + (out.length as i64), start);
      for (let i: usize = 0; i < exprs.length; i++) {
        const v = this.evalExpr(exprs[i]!, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        const s = this.valToString(v);
        const tail = parts[i + 1]!;
        this.chargeMem((s.length as i64) + (tail.length as i64), start);
        out = out + s + tail;
      }
      return vmStr(out);
    }

    if (kind === "array") {
      const elemIds = this.ast.exprs[eid as usize]!.list.clone();
      const spreads = this.ast.exprs[eid as usize]!.flags.clone();
      let items: VmVal[] = [];
      for (let i: usize = 0; i < elemIds.length; i++) {
        const v = this.evalExpr(elemIds[i]!, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (spreads[i]!) {
          if (v.kind === VM_ARR) {
            const srcLen = this.arrays[v.refId as usize]!.items.length;
            const remMem = this.maxMemoryBytes - this.memBytes;
            if ((srcLen as i64) > remMem / 24)
              throw new InterpError(
                "MEMORY_LIMIT",
                `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
                start,
              );
            this.chargeMem((srcLen as i64) * 24, start);
            for (let j: usize = 0; j < srcLen; j++) {
              this.step(start);
              items.push(vmClone(this.arrays[v.refId as usize]!.items[j]!));
            }
          } else {
            this.raiseRuntime("TypeError: spread target is not an array", start);
            return vmUndef();
          }
        } else {
          items.push(v);
        }
      }
      return vmArr(this.allocArray(items, start));
    }

    if (kind === "object") {
      const keys = this.ast.exprs[eid as usize]!.keys.clone();
      const valIds = this.ast.exprs[eid as usize]!.list.clone();
      const spreads = this.ast.exprs[eid as usize]!.flags.clone();
      const objId = this.allocObject(start);
      for (let i: usize = 0; i < valIds.length; i++) {
        const v = this.evalExpr(valIds[i]!, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (spreads[i]!) {
          if (v.kind === VM_OBJ) {
            const n = this.objects[v.refId as usize]!.keys.length;
            for (let j: usize = 0; j < n; j++) {
              this.step(start);
              const sk = this.objects[v.refId as usize]!.keys[j]!;
              const sv = vmClone(this.objects[v.refId as usize]!.vals[j]!);
              this.objSet(objId, sk, sv, start);
            }
          }
        } else {
          this.objSet(objId, keys[i]!, v, start);
        }
      }
      return vmObj(objId);
    }

    if (kind === "fn") {
      this.chargeMem(64, start);
      const cid = this.closures.length as i64;
      let cl = new VmClosure();
      cl.name = this.ast.exprs[eid as usize]!.op;
      cl.params = this.ast.exprs[eid as usize]!.keys.clone();
      cl.defaults = this.ast.exprs[eid as usize]!.list.clone();
      cl.body = this.ast.exprs[eid as usize]!.a;
      cl.isExpr = this.ast.exprs[eid as usize]!.flag;
      cl.envId = envId;
      this.closures.push(cl);
      return vmClosure(cid);
    }

    if (kind === "unary") {
      const op = this.ast.exprs[eid as usize]!.op;
      const argId = this.ast.exprs[eid as usize]!.a;
      if (op === "typeof" && this.ast.exprs[argId as usize]!.kind === "ident") {
        const name = this.ast.exprs[argId as usize]!.op;
        if (!this.envHas(envId, name)) return this.allocStr("undefined", start);
      }
      const v = this.evalExpr(argId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (op === "!") return vmBool(!this.truthy(v));
      if (op === "-") return vmNum(-this.toNumber(v));
      if (op === "+") return vmNum(this.toNumber(v));
      if (op === "~") return vmNum(~interpToInt32(this.toNumber(v)) as f64);
      if (op === "void") return vmUndef();
      if (op === "typeof") {
        if (v.kind === VM_UNDEF) return this.allocStr("undefined", start);
        if (v.kind === VM_NULL) return this.allocStr("object", start);
        if (v.kind === VM_BOOL) return this.allocStr("boolean", start);
        if (v.kind === VM_NUM) return this.allocStr("number", start);
        if (v.kind === VM_STR) return this.allocStr("string", start);
        if (
          v.kind === VM_CLOSURE ||
          v.kind === VM_HOST_FN ||
          v.kind === VM_BUILTIN
        )
          return this.allocStr("function", start);
        return this.allocStr("object", start);
      }
      return vmUndef();
    }

    if (kind === "logical") {
      const op = this.ast.exprs[eid as usize]!.op;
      const aId = this.ast.exprs[eid as usize]!.a;
      const bId = this.ast.exprs[eid as usize]!.b;
      const left = this.evalExpr(aId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (op === "&&") {
        if (!this.truthy(left)) return left;
        return this.evalExpr(bId, envId);
      }
      if (op === "||") {
        if (this.truthy(left)) return left;
        return this.evalExpr(bId, envId);
      }
      if (op === "??") {
        if (left.kind !== VM_NULL && left.kind !== VM_UNDEF) return left;
        return this.evalExpr(bId, envId);
      }
      return vmUndef();
    }

    if (kind === "ternary") {
      const condId = this.ast.exprs[eid as usize]!.a;
      const thenId = this.ast.exprs[eid as usize]!.b;
      const elseId = this.ast.exprs[eid as usize]!.c;
      const cond = this.evalExpr(condId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      return this.truthy(cond)
        ? this.evalExpr(thenId, envId)
        : this.evalExpr(elseId, envId);
    }

    if (kind === "binary") {
      const op = this.ast.exprs[eid as usize]!.op;
      const aId = this.ast.exprs[eid as usize]!.a;
      const bId = this.ast.exprs[eid as usize]!.b;
      const left = this.evalExpr(aId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      const right = this.evalExpr(bId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      return this.evalBinary(op, left, right, start);
    }

    if (kind === "member") {
      const targetId = this.ast.exprs[eid as usize]!.a;
      const prop = this.ast.exprs[eid as usize]!.op;
      const optional = this.ast.exprs[eid as usize]!.flag;
      const target = this.evalExpr(targetId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (target.kind === VM_NULL || target.kind === VM_UNDEF) {
        if (optional) return vmUndef();
        this.raiseRuntime(
          `TypeError: cannot read property '${prop}' of ${target.kind === VM_NULL ? "null" : "undefined"}`,
          start,
        );
        return vmUndef();
      }
      return this.getMember(target, prop, start);
    }

    if (kind === "index") {
      const targetId = this.ast.exprs[eid as usize]!.a;
      const idxId = this.ast.exprs[eid as usize]!.b;
      const optional = this.ast.exprs[eid as usize]!.flag;
      const target = this.evalExpr(targetId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (target.kind === VM_NULL || target.kind === VM_UNDEF) {
        if (optional) return vmUndef();
        this.raiseRuntime(
          `TypeError: cannot read index of ${target.kind === VM_NULL ? "null" : "undefined"}`,
          start,
        );
        return vmUndef();
      }
      const idx = this.evalExpr(idxId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      return this.getIndex(target, idx, start);
    }

    if (kind === "assign") {
      const op = this.ast.exprs[eid as usize]!.op;
      const targetId = this.ast.exprs[eid as usize]!.a;
      const valId = this.ast.exprs[eid as usize]!.b;
      return this.evalAssign(op, targetId, valId, envId, start);
    }

    if (kind === "update") {
      const op = this.ast.exprs[eid as usize]!.op;
      const targetId = this.ast.exprs[eid as usize]!.a;
      const prefix = this.ast.exprs[eid as usize]!.flag;
      const delta: f64 = op === "++" ? 1.0 : -1.0;
      const tKind = this.ast.exprs[targetId as usize]!.kind;
      if (tKind === "ident") {
        const name = this.ast.exprs[targetId as usize]!.op;
        const cur = this.envGet(envId, name, start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        const oldNum = this.toNumber(cur);
        const newNum = oldNum + delta;
        this.envSet(envId, name, vmNum(newNum), start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        return vmNum(prefix ? newNum : oldNum);
      }
      if (tKind === "member") {
        const objE = this.ast.exprs[targetId as usize]!.a;
        const prop = this.ast.exprs[targetId as usize]!.op;
        const obj = this.evalExpr(objE, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (obj.kind !== VM_OBJ) {
          this.raiseRuntime("TypeError: invalid update target", start);
          return vmUndef();
        }
        const cur = this.objGet(obj.refId, prop);
        const oldNum = this.toNumber(cur);
        const newNum = oldNum + delta;
        this.objSet(obj.refId, prop, vmNum(newNum), start);
        return vmNum(prefix ? newNum : oldNum);
      }
      if (tKind === "index") {
        const objE = this.ast.exprs[targetId as usize]!.a;
        const idxE = this.ast.exprs[targetId as usize]!.b;
        const obj = this.evalExpr(objE, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        const idx = this.evalExpr(idxE, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        const cur = this.getIndex(obj, idx, start);
        const oldNum = this.toNumber(cur);
        const newNum = oldNum + delta;
        this.setIndex(obj, idx, vmNum(newNum), start);
        return vmNum(prefix ? newNum : oldNum);
      }
      this.raiseRuntime("TypeError: invalid update target", start);
      return vmUndef();
    }

    if (kind === "call") {
      const calleeId = this.ast.exprs[eid as usize]!.a;
      const argIds = this.ast.exprs[eid as usize]!.list.clone();
      const spreads = this.ast.exprs[eid as usize]!.flags.clone();
      const callee = this.evalExpr(calleeId, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      let args: VmVal[] = [];
      for (let i: usize = 0; i < argIds.length; i++) {
        const a = this.evalExpr(argIds[i]!, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (spreads[i]!) {
          if (a.kind === VM_ARR) {
            const n = this.arrays[a.refId as usize]!.items.length;
            const remMem = this.maxMemoryBytes - this.memBytes;
            if ((n as i64) > remMem / 24)
              throw new InterpError(
                "MEMORY_LIMIT",
                `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
                start,
              );
            this.chargeMem((n as i64) * 24, start);
            for (let j: usize = 0; j < n; j++) {
              this.step(start);
              args.push(vmClone(this.arrays[a.refId as usize]!.items[j]!));
            }
          } else {
            this.raiseRuntime("TypeError: spread argument is not an array", start);
            return vmUndef();
          }
        } else {
          args.push(a);
        }
      }
      return this.callValue(callee, args, start);
    }

    return vmUndef();
  }

  evalBinary(
    this: Mut<this>,
    op: string,
    left: Ref<VmVal>,
    right: Ref<VmVal>,
    start: i64,
  ): VmVal throws InterpError {
    if (op === "+") {
      if (left.kind === VM_STR || right.kind === VM_STR) {
        const ls = this.valToString(left);
        const rs = this.valToString(right);
        // Check memory BEFORE concatenating to prevent host OOM on string doubling bombs.
        this.chargeMem(32 + (ls.length as i64) + (rs.length as i64), start);
        return vmStr(ls + rs);
      }
      return vmNum(this.toNumber(left) + this.toNumber(right));
    }
    if (op === "-") return vmNum(this.toNumber(left) - this.toNumber(right));
    if (op === "*") return vmNum(this.toNumber(left) * this.toNumber(right));
    if (op === "/") return vmNum(this.toNumber(left) / this.toNumber(right));
    if (op === "%") return vmNum(this.toNumber(left) % this.toNumber(right));
    if (op === "**")
      return vmNum(Math.pow(this.toNumber(left), this.toNumber(right)));
    if (op === "===") return vmBool(this.strictEq(left, right));
    if (op === "!==") return vmBool(!this.strictEq(left, right));
    if (op === "==") return vmBool(this.looseEq(left, right));
    if (op === "!=") return vmBool(!this.looseEq(left, right));
    if (op === "<") {
      if (left.kind === VM_STR && right.kind === VM_STR)
        return vmBool(left.strVal < right.strVal);
      return vmBool(this.toNumber(left) < this.toNumber(right));
    }
    if (op === "<=") {
      if (left.kind === VM_STR && right.kind === VM_STR)
        return vmBool(left.strVal <= right.strVal);
      return vmBool(this.toNumber(left) <= this.toNumber(right));
    }
    if (op === ">") {
      if (left.kind === VM_STR && right.kind === VM_STR)
        return vmBool(left.strVal > right.strVal);
      return vmBool(this.toNumber(left) > this.toNumber(right));
    }
    if (op === ">=") {
      if (left.kind === VM_STR && right.kind === VM_STR)
        return vmBool(left.strVal >= right.strVal);
      return vmBool(this.toNumber(left) >= this.toNumber(right));
    }
    if (op === "&")
      return vmNum(
        (interpToInt32(this.toNumber(left)) &
          interpToInt32(this.toNumber(right))) as f64,
      );
    if (op === "|")
      return vmNum(
        (interpToInt32(this.toNumber(left)) |
          interpToInt32(this.toNumber(right))) as f64,
      );
    if (op === "^")
      return vmNum(
        (interpToInt32(this.toNumber(left)) ^
          interpToInt32(this.toNumber(right))) as f64,
      );
    if (op === "<<")
      return vmNum(
        (interpToInt32(this.toNumber(left)) <<
          ((interpToUint32(this.toNumber(right)) & 31) as i32)) as f64,
      );
    if (op === ">>")
      return vmNum(
        (interpToInt32(this.toNumber(left)) >>
          ((interpToUint32(this.toNumber(right)) & 31) as i32)) as f64,
      );
    if (op === ">>>")
      return vmNum(
        ((interpToUint32(this.toNumber(left)) >>
          (interpToUint32(this.toNumber(right)) & 31)) as i64) as f64,
      );
    if (op === "in") {
      const key = this.valToString(left);
      if (right.kind === VM_OBJ) return vmBool(this.objHas(right.refId, key));
      if (right.kind === VM_ARR) {
        const idx = parseInt(key, 10);
        return vmBool(
          idx !== null &&
            idx! >= 0 &&
            idx! < (this.arrays[right.refId as usize]!.items.length as i64),
        );
      }
      this.raiseRuntime("TypeError: right-hand side of 'in' must be an object", start);
      return vmUndef();
    }
    return vmUndef();
  }

  evalAssign(
    this: Mut<this>,
    op: string,
    targetId: i64,
    valId: i64,
    envId: i64,
    start: i64,
  ): VmVal throws InterpError {
    const tKind = this.ast.exprs[targetId as usize]!.kind;

    if (tKind === "ident") {
      const name = this.ast.exprs[targetId as usize]!.op;
      if (op === "=") {
        const rhs = this.evalExpr(valId, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        this.envSet(envId, name, vmClone(rhs), start);
        return rhs;
      }
      const cur = this.envGet(envId, name, start);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      const nextVal = this.evalCompound(op, cur, valId, envId, start);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      this.envSet(envId, name, vmClone(nextVal), start);
      return nextVal;
    }

    if (tKind === "member") {
      const objE = this.ast.exprs[targetId as usize]!.a;
      const prop = this.ast.exprs[targetId as usize]!.op;
      const obj = this.evalExpr(objE, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (obj.kind !== VM_OBJ) {
        this.raiseRuntime(`TypeError: cannot set property '${prop}'`, start);
        return vmUndef();
      }
      if (op === "=") {
        const rhs = this.evalExpr(valId, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        this.objSet(obj.refId, prop, vmClone(rhs), start);
        return rhs;
      }
      const cur = this.objGet(obj.refId, prop);
      const nextVal = this.evalCompound(op, cur, valId, envId, start);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      this.objSet(obj.refId, prop, vmClone(nextVal), start);
      return nextVal;
    }

    if (tKind === "index") {
      const objE = this.ast.exprs[targetId as usize]!.a;
      const idxE = this.ast.exprs[targetId as usize]!.b;
      const obj = this.evalExpr(objE, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      const idx = this.evalExpr(idxE, envId);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      if (op === "=") {
        const rhs = this.evalExpr(valId, envId);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        this.setIndex(obj, idx, vmClone(rhs), start);
        return rhs;
      }
      const cur = this.getIndex(obj, idx, start);
      const nextVal = this.evalCompound(op, cur, valId, envId, start);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      this.setIndex(obj, idx, vmClone(nextVal), start);
      return nextVal;
    }

    this.raiseRuntime("TypeError: invalid assignment target", start);
    return vmUndef();
  }

  evalCompound(
    this: Mut<this>,
    op: string,
    cur: Ref<VmVal>,
    valId: i64,
    envId: i64,
    start: i64,
  ): VmVal throws InterpError {
    if (op === "??=") {
      if (cur.kind !== VM_NULL && cur.kind !== VM_UNDEF) return vmClone(cur);
      return this.evalExpr(valId, envId);
    }
    if (op === "||=") {
      if (this.truthy(cur)) return vmClone(cur);
      return this.evalExpr(valId, envId);
    }
    if (op === "&&=") {
      if (!this.truthy(cur)) return vmClone(cur);
      return this.evalExpr(valId, envId);
    }
    const rhs = this.evalExpr(valId, envId);
    if (this.sigKind !== SIG_NONE) return vmUndef();
    const binOp = op.slice(0, (op.length as i64) - 1);
    return this.evalBinary(binOp, cur, rhs, start);
  }

  getMember(this: Mut<this>, target: Ref<VmVal>, prop: string, start: i64): VmVal throws InterpError {
    if (target.kind === VM_OBJ) return this.objGet(target.refId, prop);
    if (target.kind === VM_ARR) {
      if (prop === "length")
        return vmNum(this.arrays[target.refId as usize]!.items.length as f64);
      let m = vmBuiltin("Array." + prop);
      m.recvKind = VM_ARR;
      m.recvId = target.refId;
      return m;
    }
    if (target.kind === VM_STR) {
      if (prop === "length") return vmNum(target.strVal.length as f64);
      let m = vmBuiltin("String." + prop);
      m.recvKind = VM_STR;
      m.recvStr = target.strVal;
      return m;
    }
    return vmUndef();
  }

  getIndex(
    this: Mut<this>,
    target: Ref<VmVal>,
    idx: Ref<VmVal>,
    start: i64,
  ): VmVal throws InterpError {
    if (target.kind === VM_ARR) {
      const n = this.toNumber(idx);
      if (n !== n || n - n !== 0.0 || n < 0.0 || n > 9007199254740991.0)
        return vmUndef();
      const i = Math.trunc(n) as i64;
      const len = this.arrays[target.refId as usize]!.items.length as i64;
      if (i < 0 || i >= len) return vmUndef();
      return vmClone(this.arrays[target.refId as usize]!.items[i as usize]!);
    }
    if (target.kind === VM_STR) {
      const n = this.toNumber(idx);
      if (n !== n || n - n !== 0.0 || n < 0.0 || n > 9007199254740991.0)
        return vmUndef();
      const i = Math.trunc(n) as i64;
      const len = target.strVal.length as i64;
      if (i < 0 || i >= len) return vmUndef();
      return this.allocStr(target.strVal.charAt(i), start);
    }
    if (target.kind === VM_OBJ) {
      const key = this.valToString(idx);
      return this.objGet(target.refId, key);
    }
    return vmUndef();
  }

  setIndex(
    this: Mut<this>,
    target: Ref<VmVal>,
    idx: Ref<VmVal>,
    val: VmVal,
    start: i64,
  ): void throws InterpError {
    if (target.kind === VM_ARR) {
      const n = this.toNumber(idx);
      if (n !== n || n - n !== 0.0 || n < 0.0) {
        this.raiseRuntime("RangeError: invalid array index", start);
        return;
      }
      if (n > 9007199254740991.0)
        throw new InterpError(
          "MEMORY_LIMIT",
          `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          start,
        );
      const i = Math.trunc(n) as i64;
      const len = this.arrays[target.refId as usize]!.items.length as i64;
      if (i >= len) {
        const grow = i - len + 1;
        const remMem = this.maxMemoryBytes - this.memBytes;
        if (grow > remMem / 24)
          throw new InterpError(
            "MEMORY_LIMIT",
            `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
            start,
          );
        if (grow > this.maxSteps - this.steps)
          throw new InterpError(
            "STEP_LIMIT",
            `step limit exceeded (${this.maxSteps})`,
            start,
          );
        this.chargeMem(grow * 24, start);
        for (let k: i64 = 0; k < grow - 1; k++) {
          this.step(start);
          this.arrays[target.refId as usize]!.items.push(vmUndef());
        }
        this.arrays[target.refId as usize]!.items.push(val);
      } else {
        this.arrays[target.refId as usize]!.items[i as usize] = val;
      }
      return;
    }
    if (target.kind === VM_OBJ) {
      const key = this.valToString(idx);
      this.objSet(target.refId, key, val, start);
      return;
    }
    this.raiseRuntime("TypeError: cannot set index on non-indexable value", start);
  }

  callValue(
    this: Mut<this>,
    callee: Ref<VmVal>,
    args: Ref<VmVal[]>,
    start: i64,
  ): VmVal throws InterpError {
    this.step(start);
    if (callee.kind === VM_CLOSURE) {
      this.depth += 1;
      if (this.depth > this.maxDepth) {
        this.depth -= 1;
        throw new InterpError(
          "DEPTH_LIMIT",
          `call stack depth limit exceeded (${this.maxDepth})`,
          start,
        );
      }
      const cid = callee.refId;
      const params = this.closures[cid as usize]!.params.clone();
      const defaults = this.closures[cid as usize]!.defaults.clone();
      const body = this.closures[cid as usize]!.body;
      const isExpr = this.closures[cid as usize]!.isExpr;
      const parentEnv = this.closures[cid as usize]!.envId;
      const fnName = this.closures[cid as usize]!.name;

      let res = vmUndef();
      try {
        const callEnv = this.allocEnv(parentEnv, start);
        if (fnName !== "")
          this.envDefine(callEnv, fnName, vmClosure(cid), true, start);
        for (let i: usize = 0; i < params.length; i++) {
          const p = params[i]!;
          if (p.startsWith("...")) {
            let restItems: VmVal[] = [];
            for (let j: usize = i; j < args.length; j++)
              restItems.push(vmClone(args[j]!));
            const restArr = vmArr(this.allocArray(restItems, start));
            this.envDefine(callEnv, p.slice(3), restArr, false, start);
            break;
          }
          let argVal =
            i < args.length ? vmClone(args[i]!) : vmUndef();
          if (argVal.kind === VM_UNDEF && defaults[i]! >= 0) {
            argVal = this.evalExpr(defaults[i]!, callEnv);
            if (this.sigKind !== SIG_NONE) {
              this.depth -= 1;
              return vmUndef();
            }
          }
          this.envDefine(callEnv, p, argVal, false, start);
        }
        if (isExpr) {
          res = this.evalExpr(body, callEnv);
        } else {
          this.execStmt(body, callEnv);
          if (this.sigKind === SIG_RETURN) {
            res = vmClone(this.sigVal);
            this.sigKind = SIG_NONE;
            this.sigVal = vmUndef();
          }
        }
      } catch (e) {
        this.depth -= 1;
        throw e;
      }
      this.depth -= 1;
      return res;
    }

    if (callee.kind === VM_HOST_FN) {
      let pubArgs: InterpValue[] = [];
      for (const a of args) pubArgs.push(this.toPublic(a));
      const ret = (this.hostFns[callee.refId as usize]!)(pubArgs);
      return this.fromPublic(ret);
    }

    if (callee.kind === VM_BUILTIN) {
      return this.callBuiltin(callee, args, start);
    }

    this.raiseRuntime("TypeError: value is not a function", start);
    return vmUndef();
  }

  // --- Built-in Methods & Pure Functions ---

  callBuiltin(
    this: Mut<this>,
    callee: Ref<VmVal>,
    args: Ref<VmVal[]>,
    start: i64,
  ): VmVal throws InterpError {
    const name = callee.builtin;

    if (name.startsWith("String.")) {
      return this.callStringMethod(name.slice(7), callee.recvStr, args, start);
    }
    if (name.startsWith("Array.") && callee.recvKind === VM_ARR) {
      return this.callArrayMethod(name.slice(6), callee.recvId, args, start);
    }
    if (name.startsWith("Math.")) {
      return this.callMath(name.slice(5), args);
    }
    if (name === "Array.isArray") {
      return vmBool(args.length > 0 && args[0]!.kind === VM_ARR);
    }
    if (name === "Object.keys") {
      if (args.length === 0 || args[0]!.kind !== VM_OBJ)
        return vmArr(this.allocArray([], start));
      const keys = this.objects[args[0]!.refId as usize]!.keys.clone();
      let items: VmVal[] = [];
      for (const k of keys) {
        this.step(start);
        items.push(this.allocStr(k, start));
      }
      return vmArr(this.allocArray(items, start));
    }
    if (name === "Object.values") {
      if (args.length === 0 || args[0]!.kind !== VM_OBJ)
        return vmArr(this.allocArray([], start));
      const n = this.objects[args[0]!.refId as usize]!.vals.length;
      const remMem = this.maxMemoryBytes - this.memBytes;
      if ((n as i64) > remMem / 24)
        throw new InterpError(
          "MEMORY_LIMIT",
          `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          start,
        );
      let items: VmVal[] = [];
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        items.push(vmClone(this.objects[args[0]!.refId as usize]!.vals[i]!));
      }
      return vmArr(this.allocArray(items, start));
    }
    if (name === "Object.entries") {
      if (args.length === 0 || args[0]!.kind !== VM_OBJ)
        return vmArr(this.allocArray([], start));
      const objId = args[0]!.refId;
      const n = this.objects[objId as usize]!.keys.length;
      let items: VmVal[] = [];
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const k = this.allocStr(this.objects[objId as usize]!.keys[i]!, start);
        const v = vmClone(this.objects[objId as usize]!.vals[i]!);
        items.push(vmArr(this.allocArray([k, v], start)));
      }
      return vmArr(this.allocArray(items, start));
    }
    if (name === "Object.assign") {
      if (args.length === 0 || args[0]!.kind !== VM_OBJ) {
        this.raiseRuntime("TypeError: Object.assign target must be an object", start);
        return vmUndef();
      }
      const targetId = args[0]!.refId;
      for (let s: usize = 1; s < args.length; s++) {
        if (args[s]!.kind !== VM_OBJ) continue;
        const srcId = args[s]!.refId;
        const n = this.objects[srcId as usize]!.keys.length;
        for (let i: usize = 0; i < n; i++) {
          this.step(start);
          const k = this.objects[srcId as usize]!.keys[i]!;
          const v = vmClone(this.objects[srcId as usize]!.vals[i]!);
          this.objSet(targetId, k, v, start);
        }
      }
      return vmObj(targetId);
    }
    if (name === "JSON.stringify") {
      if (args.length === 0) return vmUndef();
      const first = vmClone(args[0]!);
      if (
        first.kind === VM_UNDEF ||
        first.kind === VM_CLOSURE ||
        first.kind === VM_HOST_FN ||
        first.kind === VM_BUILTIN
      )
        return vmUndef();
      let seenArr = new Set<i64>();
      let seenObj = new Set<i64>();
      const s = this.stringifyJson(first, 0, seenArr, seenObj, start);
      if (this.sigKind !== SIG_NONE) return vmUndef();
      return vmStr(s);
    }
    if (name === "JSON.parse") {
      if (args.length === 0) {
        this.raiseRuntime("SyntaxError: unexpected end of JSON input", start);
        return vmUndef();
      }
      const text = this.valToString(args[0]!);
      return this.parseJsonVal(text, start);
    }
    if (name === "Number") {
      return vmNum(args.length > 0 ? this.toNumber(args[0]!) : 0.0);
    }
    if (name === "String") {
      const s = args.length > 0 ? this.valToString(args[0]!) : "";
      return this.allocStr(s, start);
    }
    if (name === "Boolean") {
      return vmBool(args.length > 0 ? this.truthy(args[0]!) : false);
    }
    if (name === "parseInt") {
      if (args.length === 0) return vmNum(0.0 / 0.0);
      const s = this.valToString(args[0]!).trim();
      const radix: i64 =
        args.length > 1 ? interpSafeInt(this.toNumber(args[1]!), 10) : 10;
      if (radix < 2 || radix > 36) return vmNum(0.0 / 0.0);
      const parsed = parseInt(s, radix);
      return vmNum(parsed === null ? 0.0 / 0.0 : (parsed! as f64));
    }
    if (name === "parseFloat") {
      if (args.length === 0) return vmNum(0.0 / 0.0);
      return vmNum(parseFloat(this.valToString(args[0]!)) ?? (0.0 / 0.0));
    }
    if (name === "isNaN") {
      if (args.length === 0) return vmBool(true);
      const n = this.toNumber(args[0]!);
      return vmBool(n !== n);
    }
    if (name === "isFinite") {
      if (args.length === 0) return vmBool(false);
      const n = this.toNumber(args[0]!);
      return vmBool(n - n === 0.0);
    }
    if (name === "Error") {
      const msg = args.length > 0 ? this.valToString(args[0]!) : "";
      const objId = this.allocObject(start);
      const errName = this.allocStr("Error", start);
      const errMsg = this.allocStr(msg, start);
      this.objSet(objId, "name", errName, start);
      this.objSet(objId, "message", errMsg, start);
      return vmObj(objId);
    }

    this.raiseRuntime(`TypeError: unknown function '${name}'`, start);
    return vmUndef();
  }

  callMath(this: Ref<this>, fn: string, args: Ref<VmVal[]>): VmVal {
    const a = args.length > 0 ? this.toNumber(args[0]!) : 0.0 / 0.0;
    const b = args.length > 1 ? this.toNumber(args[1]!) : 0.0 / 0.0;
    if (fn === "abs") return vmNum(Math.abs(a));
    if (fn === "floor") return vmNum(Math.floor(a));
    if (fn === "ceil") return vmNum(Math.ceil(a));
    if (fn === "round") return vmNum(Math.round(a));
    if (fn === "trunc") return vmNum(Math.trunc(a));
    if (fn === "sqrt") return vmNum(Math.sqrt(a));
    if (fn === "pow") return vmNum(Math.pow(a, b));
    if (fn === "sign") return vmNum(a > 0 ? 1.0 : a < 0 ? -1.0 : a);
    if (fn === "log") return vmNum(Math.log(a));
    if (fn === "exp") return vmNum(Math.exp(a));
    if (fn === "sin") return vmNum(Math.sin(a));
    if (fn === "cos") return vmNum(Math.cos(a));
    if (fn === "tan") return vmNum(Math.tan(a));
    if (fn === "min") {
      if (args.length === 0) return vmNum(1.0 / 0.0);
      let m = this.toNumber(args[0]!);
      for (let i: usize = 1; i < args.length; i++) {
        const x = this.toNumber(args[i]!);
        if (x < m || x !== x) m = x;
      }
      return vmNum(m);
    }
    if (fn === "max") {
      if (args.length === 0) return vmNum(-1.0 / 0.0);
      let m = this.toNumber(args[0]!);
      for (let i: usize = 1; i < args.length; i++) {
        const x = this.toNumber(args[i]!);
        if (x > m || x !== x) m = x;
      }
      return vmNum(m);
    }
    return vmNum(0.0 / 0.0);
  }

  callStringMethod(
    this: Mut<this>,
    m: string,
    s: string,
    args: Ref<VmVal[]>,
    start: i64,
  ): VmVal throws InterpError {
    if (m === "slice") {
      const len = s.length as i64;
      let a = args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      let b =
        args.length > 1 ? interpSafeInt(this.toNumber(args[1]!), len) : len;
      if (a < 0) a = len + a;
      if (b < 0) b = len + b;
      if (a < 0) a = 0;
      if (b < 0) b = 0;
      if (a > len) a = len;
      if (b > len) b = len;
      const outLen = b > a ? b - a : 0;
      this.chargeMem(32 + outLen, start);
      return vmStr(b > a ? s.slice(a, b) : "");
    }
    if (m === "substring") {
      const len = s.length as i64;
      let a = args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      let b =
        args.length > 1 ? interpSafeInt(this.toNumber(args[1]!), len) : len;
      if (a < 0) a = 0;
      if (b < 0) b = 0;
      if (a > len) a = len;
      if (b > len) b = len;
      if (a > b) {
        const tmp = a;
        a = b;
        b = tmp;
      }
      this.chargeMem(32 + (b - a), start);
      return vmStr(s.slice(a, b));
    }
    if (m === "indexOf") {
      const sub = args.length > 0 ? this.valToString(args[0]!) : "undefined";
      const from =
        args.length > 1 ? interpSafeInt(this.toNumber(args[1]!), 0) : 0;
      return vmNum(s.indexOf(sub, from < 0 ? 0 : from) as f64);
    }
    if (m === "lastIndexOf") {
      const sub = args.length > 0 ? this.valToString(args[0]!) : "undefined";
      return vmNum(s.lastIndexOf(sub) as f64);
    }
    if (m === "includes") {
      const sub = args.length > 0 ? this.valToString(args[0]!) : "undefined";
      return vmBool(s.includes(sub));
    }
    if (m === "startsWith") {
      const sub = args.length > 0 ? this.valToString(args[0]!) : "undefined";
      return vmBool(s.startsWith(sub));
    }
    if (m === "endsWith") {
      const sub = args.length > 0 ? this.valToString(args[0]!) : "undefined";
      return vmBool(s.endsWith(sub));
    }
    if (m === "toUpperCase") {
      this.chargeMem(32 + (s.length as i64), start);
      return vmStr(s.toUpperCase());
    }
    if (m === "toLowerCase") {
      this.chargeMem(32 + (s.length as i64), start);
      return vmStr(s.toLowerCase());
    }
    if (m === "trim") {
      this.chargeMem(32 + (s.length as i64), start);
      return vmStr(s.trim());
    }
    if (m === "trimStart") {
      this.chargeMem(32 + (s.length as i64), start);
      return vmStr(s.trimStart());
    }
    if (m === "trimEnd") {
      this.chargeMem(32 + (s.length as i64), start);
      return vmStr(s.trimEnd());
    }
    if (m === "split") {
      if (args.length === 0) {
        const whole = this.allocStr(s, start);
        return vmArr(this.allocArray([whole], start));
      }
      const sep = this.valToString(args[0]!);
      let items: VmVal[] = [];
      this.chargeMem(64, start);
      const len = s.length as i64;
      if (sep === "") {
        for (let i: i64 = 0; i < len; i++) {
          this.step(start);
          this.chargeMem(56 + 1, start);
          items.push(vmStr(s.charAt(i)));
        }
      } else {
        let pos: i64 = 0;
        const sepLen = sep.length as i64;
        while (true) {
          this.step(start);
          const idx = s.indexOf(sep, pos);
          if (idx < 0) {
            const tailLen = len - pos;
            this.chargeMem(56 + tailLen, start);
            items.push(vmStr(s.slice(pos)));
            break;
          }
          const partLen = idx - pos;
          this.chargeMem(56 + partLen, start);
          items.push(vmStr(s.slice(pos, idx)));
          pos = idx + sepLen;
        }
      }
      const id = this.arrays.length as i64;
      let a = new VmArray();
      a.items = items;
      this.arrays.push(a);
      return vmArr(id);
    }
    if (m === "replace") {
      const from = args.length > 0 ? this.valToString(args[0]!) : "undefined";
      const to = args.length > 1 ? this.valToString(args[1]!) : "undefined";
      this.chargeMem(32 + (s.length as i64) + (to.length as i64), start);
      return vmStr(s.replace(from, to));
    }
    if (m === "replaceAll") {
      const from = args.length > 0 ? this.valToString(args[0]!) : "undefined";
      const to = args.length > 1 ? this.valToString(args[1]!) : "undefined";
      const len = s.length as i64;
      const toLen = to.length as i64;
      this.chargeMem(32, start);
      let out = "";
      if (from === "") {
        for (let i: i64 = 0; i < len; i++) {
          this.step(start);
          this.chargeMem(toLen + 1, start);
          out += to + s.charAt(i);
        }
        this.step(start);
        this.chargeMem(toLen, start);
        out += to;
        return vmStr(out);
      }
      let pos: i64 = 0;
      const fromLen = from.length as i64;
      while (true) {
        this.step(start);
        const idx = s.indexOf(from, pos);
        if (idx < 0) {
          this.chargeMem(len - pos, start);
          out += s.slice(pos);
          break;
        }
        this.chargeMem((idx - pos) + toLen, start);
        out += s.slice(pos, idx) + to;
        pos = idx + fromLen;
      }
      return vmStr(out);
    }
    if (m === "repeat") {
      const raw = args.length > 0 ? this.toNumber(args[0]!) : 0.0;
      if (raw < 0.0 || raw === 1.0 / 0.0) {
        this.raiseRuntime("RangeError: invalid repeat count", start);
        return vmUndef();
      }
      const count = interpSafeInt(raw, 0);
      if (count === 0 || s.length === 0) return this.allocStr("", start);
      const unitLen = s.length as i64;
      const remMem = this.maxMemoryBytes - this.memBytes;
      // Guard overflow and check remaining budget BEFORE allocating repeated string.
      if (remMem < 32 || count > (remMem - 32) / unitLen)
        throw new InterpError(
          "MEMORY_LIMIT",
          `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          start,
        );
      this.chargeMem(32 + unitLen * count, start);
      return vmStr(s.repeat(count as usize));
    }
    if (m === "charAt") {
      const i = args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      if (i < 0 || i >= (s.length as i64)) return this.allocStr("", start);
      return this.allocStr(s.charAt(i), start);
    }
    if (m === "charCodeAt") {
      const i = args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      if (i < 0 || i >= (s.length as i64)) return vmNum(0.0 / 0.0);
      return vmNum(s.charCodeAt(i as usize) as f64);
    }
    if (m === "padStart") {
      const target =
        args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      const pad = args.length > 1 ? this.valToString(args[1]!) : " ";
      const remMem = this.maxMemoryBytes - this.memBytes;
      if (target > remMem - 32)
        throw new InterpError(
          "MEMORY_LIMIT",
          `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          start,
        );
      const len: usize = target > 0 ? (target as usize) : 0;
      const out = s.padStart(len, pad);
      return this.allocStr(out, start);
    }
    if (m === "padEnd") {
      const target =
        args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      const pad = args.length > 1 ? this.valToString(args[1]!) : " ";
      const remMem = this.maxMemoryBytes - this.memBytes;
      if (target > remMem - 32)
        throw new InterpError(
          "MEMORY_LIMIT",
          `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          start,
        );
      const len: usize = target > 0 ? (target as usize) : 0;
      const out = s.padEnd(len, pad);
      return this.allocStr(out, start);
    }
    this.raiseRuntime(`TypeError: string has no method '${m}'`, start);
    return vmUndef();
  }

  callArrayMethod(
    this: Mut<this>,
    m: string,
    arrId: i64,
    args: Ref<VmVal[]>,
    start: i64,
  ): VmVal throws InterpError {
    if (m === "push") {
      this.chargeMem((args.length as i64) * 24, start);
      for (const a of args)
        this.arrays[arrId as usize]!.items.push(vmClone(a));
      return vmNum(this.arrays[arrId as usize]!.items.length as f64);
    }
    if (m === "pop") {
      if (this.arrays[arrId as usize]!.items.length === 0) return vmUndef();
      return this.arrays[arrId as usize]!.items.pop()!;
    }
    if (m === "shift") {
      const len = this.arrays[arrId as usize]!.items.length as i64;
      if (len === 0) return vmUndef();
      if (len > this.maxSteps - this.steps)
        throw new InterpError(
          "STEP_LIMIT",
          `step limit exceeded (${this.maxSteps})`,
          start,
        );
      this.steps += len;
      return this.arrays[arrId as usize]!.items.shift()!;
    }
    if (m === "unshift") {
      this.chargeMem((args.length as i64) * 24, start);
      let next: VmVal[] = [];
      for (const a of args) {
        this.step(start);
        next.push(vmClone(a));
      }
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        next.push(vmClone(this.arrays[arrId as usize]!.items[i]!));
      }
      this.arrays[arrId as usize]!.items = next;
      return vmNum(this.arrays[arrId as usize]!.items.length as f64);
    }
    if (m === "at") {
      const len = this.arrays[arrId as usize]!.items.length as i64;
      let i = args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      if (i < 0) i = len + i;
      if (i < 0 || i >= len) return vmUndef();
      return vmClone(this.arrays[arrId as usize]!.items[i as usize]!);
    }
    if (m === "slice") {
      const len = this.arrays[arrId as usize]!.items.length as i64;
      let from =
        args.length > 0 ? interpSafeInt(this.toNumber(args[0]!), 0) : 0;
      let to =
        args.length > 1 ? interpSafeInt(this.toNumber(args[1]!), len) : len;
      if (from < 0) from = len + from;
      if (to < 0) to = len + to;
      if (from < 0) from = 0;
      if (to > len) to = len;
      const count = to > from ? to - from : 0;
      const remMem = this.maxMemoryBytes - this.memBytes;
      if (remMem < 64 || count > (remMem - 64) / 24)
        throw new InterpError(
          "MEMORY_LIMIT",
          `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          start,
        );
      this.chargeMem(64 + count * 24, start);
      let out: VmVal[] = [];
      for (let i = from; i < to; i++) {
        this.step(start);
        out.push(vmClone(this.arrays[arrId as usize]!.items[i as usize]!));
      }
      const id = this.arrays.length as i64;
      let a = new VmArray();
      a.items = out;
      this.arrays.push(a);
      return vmArr(id);
    }
    if (m === "concat") {
      const n = this.arrays[arrId as usize]!.items.length as i64;
      let total: i64 = n;
      const remMem = this.maxMemoryBytes - this.memBytes;
      const maxItems = remMem >= 64 ? (remMem - 64) / 24 : -1;
      if (total > maxItems)
        throw new InterpError(
          "MEMORY_LIMIT",
          `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
          start,
        );
      for (const a of args) {
        this.step(start);
        const add: i64 =
          a.kind === VM_ARR
            ? (this.arrays[a.refId as usize]!.items.length as i64)
            : 1;
        if (add > maxItems - total)
          throw new InterpError(
            "MEMORY_LIMIT",
            `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
            start,
          );
        total += add;
      }
      this.chargeMem(64 + total * 24, start);
      let out: VmVal[] = [];
      for (let i: usize = 0; i < (n as usize); i++) {
        this.step(start);
        out.push(vmClone(this.arrays[arrId as usize]!.items[i]!));
      }
      for (const a of args) {
        if (a.kind === VM_ARR) {
          const sn = this.arrays[a.refId as usize]!.items.length;
          for (let j: usize = 0; j < sn; j++) {
            this.step(start);
            out.push(vmClone(this.arrays[a.refId as usize]!.items[j]!));
          }
        } else {
          this.step(start);
          out.push(vmClone(a));
        }
      }
      const id = this.arrays.length as i64;
      let arr = new VmArray();
      arr.items = out;
      this.arrays.push(arr);
      return vmArr(id);
    }
    if (m === "join") {
      const sep = args.length > 0 ? this.valToString(args[0]!) : ",";
      const n = this.arrays[arrId as usize]!.items.length;
      let parts: string[] = [];
      let totalLen: i64 = 0;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        const s =
          item.kind === VM_NULL || item.kind === VM_UNDEF
            ? ""
            : this.valToString(item);
        totalLen += (s.length as i64) + (i > 0 ? (sep.length as i64) : 0);
        if (this.memBytes + totalLen > this.maxMemoryBytes)
          throw new InterpError(
            "MEMORY_LIMIT",
            `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
            start,
          );
        parts.push(s);
      }
      this.chargeMem(32 + totalLen, start);
      return vmStr(parts.join(sep));
    }
    if (m === "indexOf") {
      const needle = args.length > 0 ? vmClone(args[0]!) : vmUndef();
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        if (this.strictEq(this.arrays[arrId as usize]!.items[i]!, needle))
          return vmNum(i as f64);
      }
      return vmNum(-1.0);
    }
    if (m === "includes") {
      const needle = args.length > 0 ? vmClone(args[0]!) : vmUndef();
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        if (this.strictEq(this.arrays[arrId as usize]!.items[i]!, needle))
          return vmBool(true);
      }
      return vmBool(false);
    }
    if (m === "reverse") {
      let left: usize = 0;
      const n = this.arrays[arrId as usize]!.items.length;
      if (n > 1) {
        let right: usize = n - 1;
        while (left < right) {
          this.step(start);
          const tmp = vmClone(this.arrays[arrId as usize]!.items[left]!);
          this.arrays[arrId as usize]!.items[left] = vmClone(
            this.arrays[arrId as usize]!.items[right]!,
          );
          this.arrays[arrId as usize]!.items[right] = tmp;
          left += 1;
          right -= 1;
        }
      }
      return vmArr(arrId);
    }
    if (m === "map") {
      if (args.length === 0) {
        this.raiseRuntime("TypeError: map requires a callback", start);
        return vmUndef();
      }
      const cb = vmClone(args[0]!);
      const n = this.arrays[arrId as usize]!.items.length;
      let out: VmVal[] = [];
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        const mapped = this.callValue(cb, [item, vmNum(i as f64)], start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        out.push(mapped);
      }
      return vmArr(this.allocArray(out, start));
    }
    if (m === "filter") {
      if (args.length === 0) {
        this.raiseRuntime("TypeError: filter requires a callback", start);
        return vmUndef();
      }
      const cb = vmClone(args[0]!);
      const n = this.arrays[arrId as usize]!.items.length;
      let out: VmVal[] = [];
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        const keep = this.callValue(cb, [vmClone(item), vmNum(i as f64)], start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (this.truthy(keep)) out.push(item);
      }
      return vmArr(this.allocArray(out, start));
    }
    if (m === "reduce") {
      if (args.length === 0) {
        this.raiseRuntime("TypeError: reduce requires a callback", start);
        return vmUndef();
      }
      const cb = vmClone(args[0]!);
      const n = this.arrays[arrId as usize]!.items.length;
      let acc = vmUndef();
      let idx: usize = 0;
      if (args.length > 1) {
        acc = vmClone(args[1]!);
      } else {
        if (n === 0) {
          this.raiseRuntime("TypeError: reduce of empty array with no initial value", start);
          return vmUndef();
        }
        acc = vmClone(this.arrays[arrId as usize]!.items[0]!);
        idx = 1;
      }
      for (let i: usize = idx; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        acc = this.callValue(cb, [acc, item, vmNum(i as f64)], start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      return acc;
    }
    if (m === "forEach") {
      if (args.length === 0) {
        this.raiseRuntime("TypeError: forEach requires a callback", start);
        return vmUndef();
      }
      const cb = vmClone(args[0]!);
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        this.callValue(cb, [item, vmNum(i as f64)], start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      return vmUndef();
    }
    if (m === "find") {
      if (args.length === 0) {
        this.raiseRuntime("TypeError: find requires a callback", start);
        return vmUndef();
      }
      const cb = vmClone(args[0]!);
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        const ok = this.callValue(cb, [vmClone(item), vmNum(i as f64)], start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (this.truthy(ok)) return item;
      }
      return vmUndef();
    }
    if (m === "some") {
      if (args.length === 0) {
        this.raiseRuntime("TypeError: some requires a callback", start);
        return vmUndef();
      }
      const cb = vmClone(args[0]!);
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        const ok = this.callValue(cb, [item, vmNum(i as f64)], start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (this.truthy(ok)) return vmBool(true);
      }
      return vmBool(false);
    }
    if (m === "every") {
      if (args.length === 0) {
        this.raiseRuntime("TypeError: every requires a callback", start);
        return vmUndef();
      }
      const cb = vmClone(args[0]!);
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 0; i < n; i++) {
        this.step(start);
        const item = vmClone(this.arrays[arrId as usize]!.items[i]!);
        const ok = this.callValue(cb, [item, vmNum(i as f64)], start);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        if (!this.truthy(ok)) return vmBool(false);
      }
      return vmBool(true);
    }
    if (m === "sort") {
      // Insertion sort so custom comparators respect step limits cleanly.
      const hasCmp = args.length > 0 && args[0]!.kind !== VM_UNDEF;
      const cmp = hasCmp ? vmClone(args[0]!) : vmUndef();
      const n = this.arrays[arrId as usize]!.items.length;
      for (let i: usize = 1; i < n; i++) {
        const key = vmClone(this.arrays[arrId as usize]!.items[i]!);
        let j: i64 = (i as i64) - 1;
        while (j >= 0) {
          this.step(start);
          const cur = vmClone(this.arrays[arrId as usize]!.items[j as usize]!);
          let greater = false;
          if (hasCmp) {
            const c = this.callValue(cmp, [cur, vmClone(key)], start);
            if (this.sigKind !== SIG_NONE) return vmUndef();
            greater = this.toNumber(c) > 0.0;
          } else {
            greater = this.valToString(cur) > this.valToString(key);
          }
          if (!greater) break;
          this.arrays[arrId as usize]!.items[(j + 1) as usize] = vmClone(
            this.arrays[arrId as usize]!.items[j as usize]!,
          );
          j -= 1;
        }
        this.arrays[arrId as usize]!.items[(j + 1) as usize] = key;
      }
      return vmArr(arrId);
    }

    this.raiseRuntime(`TypeError: array has no method '${m}'`, start);
    return vmUndef();
  }

  // Parses JSON text into VM values while sharing the VM's remaining memory and depth limits.
  parseJsonVal(this: Mut<this>, text: string, start: i64): VmVal throws InterpError {
    const remainingMem = this.maxMemoryBytes - this.memBytes;
    if (remainingMem <= 0)
      throw new InterpError(
        "MEMORY_LIMIT",
        `memory limit exceeded (${this.maxMemoryBytes} bytes)`,
        start,
      );
    let p = new InterpParser(text, this.maxDepth, remainingMem);
    try {
      p.charge(0);
      p.advance();
      const expr = p.parseExpr();
      if (p.tok.kind !== "eof") {
        this.raiseRuntime("SyntaxError: unexpected token in JSON", start);
        return vmUndef();
      }
      this.chargeMem(p.memBytes, start);
      return this.evalJsonExpr(p.ast, expr, start, 0);
    } catch (e) {
      if (e instanceof InterpError && e.code === "PARSE_ERROR") {
        this.raiseRuntime("SyntaxError: " + e.message, start);
        return vmUndef();
      }
      throw e;
    }
  }

  evalJsonExpr(
    this: Mut<this>,
    ast: Ref<InterpAst>,
    eid: i64,
    start: i64,
    depth: i64,
  ): VmVal throws InterpError {
    if (depth > this.maxDepth)
      throw new InterpError(
        "DEPTH_LIMIT",
        `JSON nesting depth limit exceeded (${this.maxDepth})`,
        start,
      );
    this.step(start);
    const kind = ast.exprs[eid as usize]!.kind;
    if (kind === "null") return vmNull();
    if (kind === "bool") return vmBool(ast.exprs[eid as usize]!.boolVal);
    if (kind === "num") return vmNum(ast.exprs[eid as usize]!.numVal);
    if (kind === "str") return this.allocStr(ast.exprs[eid as usize]!.op, start);
    if (kind === "unary" && ast.exprs[eid as usize]!.op === "-") {
      const inner = this.evalJsonExpr(ast, ast.exprs[eid as usize]!.a, start, depth + 1);
      if (inner.kind === VM_NUM) return vmNum(-inner.numVal);
    }
    if (kind === "array") {
      let items: VmVal[] = [];
      for (const sub of ast.exprs[eid as usize]!.list) {
        items.push(this.evalJsonExpr(ast, sub, start, depth + 1));
        if (this.sigKind !== SIG_NONE) return vmUndef();
      }
      return vmArr(this.allocArray(items, start));
    }
    if (kind === "object") {
      const objId = this.allocObject(start);
      const n = ast.exprs[eid as usize]!.keys.length;
      for (let i: usize = 0; i < n; i++) {
        const k = ast.exprs[eid as usize]!.keys[i]!;
        const v = this.evalJsonExpr(ast, ast.exprs[eid as usize]!.list[i]!, start, depth + 1);
        if (this.sigKind !== SIG_NONE) return vmUndef();
        this.objSet(objId, k, v, start);
      }
      return vmObj(objId);
    }
    this.raiseRuntime("SyntaxError: invalid JSON value", start);
    return vmUndef();
  }
}

// --- Public Interpreter ---

export class Interpreter {
  #maxSteps: i64;
  #maxMemoryBytes: i64;
  #maxDepth: i64;
  #globals: Map<string, InterpValue> = new Map<string, InterpValue>();
  #hostFnNames: string[] = [];
  #hostFns: InterpHostFn[] = [];
  #stepsUsed: i64 = 0;
  #memoryUsed: i64 = 0;

  constructor(options: InterpOptions = {}) {
    this.#maxSteps = options.maxSteps ?? INTERP_DEFAULT_STEPS;
    this.#maxMemoryBytes = options.maxMemoryBytes ?? INTERP_DEFAULT_MEMORY;
    this.#maxDepth = options.maxDepth ?? INTERP_DEFAULT_DEPTH;
  }

  setGlobal(this: Mut<this>, name: string, value: InterpValue): void {
    this.#globals.set(name, value);
  }

  registerFunction(this: Mut<this>, name: string, fn: InterpHostFn): void {
    for (let i: usize = 0; i < this.#hostFnNames.length; i++) {
      if (this.#hostFnNames[i]! === name) {
        this.#hostFns[i] = fn;
        return;
      }
    }
    this.#hostFnNames.push(name);
    this.#hostFns.push(fn);
  }

  stepsUsed(this: Ref<this>): i64 {
    return this.#stepsUsed;
  }

  memoryUsed(this: Ref<this>): i64 {
    return this.#memoryUsed;
  }

  eval(this: Mut<this>, source: string): InterpValue throws InterpError {
    this.#stepsUsed = 0;
    this.#memoryUsed = 0;

    let parser = new InterpParser(
      source,
      this.#maxDepth,
      this.#maxMemoryBytes,
    );
    parser.parseProgram();

    let vm = new InterpVm(
      parser.ast,
      this.#maxSteps,
      this.#maxMemoryBytes,
      this.#maxDepth,
      parser.memBytes,
    );
    vm.hostFnNames = this.#hostFnNames.clone();
    let movedFns: InterpHostFn[] = [];
    while (this.#hostFns.length > 0) movedFns.push(this.#hostFns.pop()!);
    movedFns.reverse();
    vm.hostFns = movedFns;

    try {
      const rootEnv = vm.allocEnv(-1);
      vm.seedBuiltins(rootEnv);

      for (const [name, val] of this.#globals) {
        const converted = vm.fromPublic(val);
        vm.envDefine(rootEnv, name, converted, false);
      }

      for (let i: usize = 0; i < this.#hostFnNames.length; i++)
        vm.envDefine(rootEnv, this.#hostFnNames[i]!, vmHostFn(i as i64), true);

      const result = vm.execProgram(rootEnv);
      const out = vm.toPublic(result);
      this.#stepsUsed = vm.steps;
      this.#memoryUsed = vm.memBytes;
      let back: InterpHostFn[] = [];
      while (vm.hostFns.length > 0) back.push(vm.hostFns.pop()!);
      back.reverse();
      this.#hostFns = back;
      return out;
    } catch (e) {
      this.#stepsUsed = vm.steps;
      this.#memoryUsed = vm.memBytes;
      let back: InterpHostFn[] = [];
      while (vm.hostFns.length > 0) back.push(vm.hostFns.pop()!);
      back.reverse();
      this.#hostFns = back;
      throw e;
    }
  }
}

export function evalScript(
  source: string,
  options: InterpOptions = {},
): InterpValue throws InterpError {
  let interp = new Interpreter(options);
  return interp.eval(source);
}
