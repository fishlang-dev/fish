import { catalogued, CompileError } from "./diag.fsh";

export type Token = {
  // An `int` is an integer in any base; a `float` has a fraction or exponent; a `bigint` ends in `n`.
  // A template with substitutions arrives in pieces: a head ending in `${`, middles between
  // `}` and `${`, and a tail from `}` to the closing backtick.
  // A `private` token is a class's private name, `#` included, as in `#count`.
  kind:
    | "ident"
    | "private"
    | "int"
    | "float"
    | "bigint"
    | "string"
    | "regex"
    | "template"
    | "templateHead"
    | "templateMiddle"
    | "templateTail"
    | "punct"
    | "eof";
  // Source text; for strings and templates, the decoded value. Keywords are idents, since most TS keywords are contextual.
  text: string;
  start: usize;
  end: usize;
  // Drives automatic semicolon insertion.
  newlineBefore: boolean;
  // On `/` and `/=`, and on any punctuator inside a template's substitution: the substitutions
  // open there, for rescanning from it as a regex or as a JSX element's text.
  substitutions?: usize[];
  // On a template piece: its text as written, escapes undecoded, and its first invalid escape.
  raw?: string;
  invalid?: CompileError;
};

// Matches punctuation and keywords, never a literal with the same text.
export function isToken(t: Ref<Token>, text: string): boolean {
  return (t.kind === "punct" || t.kind === "ident") && t.text === text;
}

// Longest first, so `===` wins over `==` over `=`. `>>`, `>=` and `<<` are left to the
// parser to compose from single `<` and `>` tokens, since `A<B<C>>` closes two generics and
// `F<<T>() => T>` opens two, as TS does.
const PUNCT = [
  "**=",
  "&&=",
  "||=",
  "??=",
  "...",
  "===",
  "!==",
  "**",
  "=>",
  "|>",
  "==",
  "!=",
  "<=",
  "&&",
  "||",
  "??",
  "?.",
  "++",
  "--",
  "+=",
  "-=",
  "*=",
  "/=",
  "%=",
  "&=",
  "|=",
  "^=",
  "{",
  "}",
  "(",
  ")",
  "[",
  "]",
  ";",
  ",",
  ".",
  ":",
  "?",
  "=",
  "<",
  ">",
  "+",
  "-",
  "*",
  "/",
  "%",
  "!",
  "|",
  "&",
  "^",
  "~",
  "@",
];

// Whether `c` ends a line, as ECMAScript counts line terminators. A `\r` is left to the `\n` after it.
function endsLine(c: string): boolean {
  return c === "\n" || c === "\u2028" || c === "\u2029";
}

function isDigit(c: string): boolean {
  return c >= "0" && c <= "9" && c.length === 1;
}

// The value of hex digit `c`, or -1.
function hexValue(c: string): i64 {
  if (isDigit(c)) return (c.charCodeAt(0) as i64) - 48;
  if (c.length === 1 && c >= "a" && c <= "f")
    return (c.charCodeAt(0) as i64) - 87;
  if (c.length === 1 && c >= "A" && c <= "F")
    return (c.charCodeAt(0) as i64) - 55;
  return -1;
}

// How many hex digits run from `at`, counting no more than `most`.
function hexRun(src: string, at: usize, most: usize): usize {
  let n: usize = 0;
  while (n < most && hexValue(src.charAt((at + n) as i64)) >= 0) n++;
  return n;
}

// Whether the UTF-16 unit `c` can start an identifier; the regexes are only needed past ASCII.
function identStart(c: string): boolean {
  if (c.length === 0) return false;
  if (c.charCodeAt(0) < 128)
    return (
      (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c === "_" || c === "$"
    );
  return /[\p{ID_Start}_$]/u.test(c);
}

function identPart(c: string): boolean {
  if (c.length === 0) return false;
  if (c.charCodeAt(0) < 128) return identStart(c) || isDigit(c);
  return /[\p{ID_Continue}$‌‍]/u.test(c);
}

// What `\c` stands for when `c` is one of the single-letter escapes.
function simpleEscape(c: string): string | undefined {
  switch (c) {
    case "n":
      return "\n";
    case "t":
      return "\t";
    case "r":
      return "\r";
    case "b":
      return "\b";
    case "f":
      return "\f";
    case "v":
      return "\v";
  }
  return undefined;
}

// Decodes the escape whose backslash is at `i`, returning its value and where it ends.
// Any other character escapes to itself, as in JavaScript; octal escapes are errors in
// strict mode, which every module is.
/** @throws {CompileError} */
function escape(src: string, i: usize): [string, usize] {
  const c = src.charAt((i + 1) as i64);
  const simple = simpleEscape(c);
  if (simple !== undefined) return [simple, i + 2];
  if (c === "\r" && src.charAt((i + 2) as i64) === "\n") return ["", i + 3];
  if (c === "\n" || c === "\r" || c === " " || c === " ") return ["", i + 2];
  if (c === "0" && !isDigit(src.charAt((i + 2) as i64))) return ["\0", i + 2];
  if (isDigit(c)) throw catalogued("E0002", "lexer.octalEscape", [], i, i + 2);
  if (c !== "x" && c !== "u") return [c, i + 2];
  // The digits run from `from` to `to`; a `\u{...}` escape ends past its `}`.
  const braced =
    c === "u" &&
    hexRun(src, i + 2, 4) < 4 &&
    src.charAt((i + 2) as i64) === "{";
  const from = braced ? i + 3 : i + 2;
  const n = hexRun(src, from, braced ? src.length : c === "x" ? 2 : 4);
  const valid = braced
    ? n > 0 && src.charAt((from + n) as i64) === "}"
    : n === (c === "x" ? 2 : 4);
  if (!valid) throw catalogued("E0002", "lexer.invalidEscape", [c], i, i + 2);
  const end = braced ? from + n + 1 : from + n;
  // Past 0x10ffff the exact value doesn't matter, so it stops growing there.
  let code: i64 = 0;
  for (let k = from; k < from + n; k++)
    if (code <= 0x10ffff) code = code * 16 + hexValue(src.charAt(k as i64));
  if (code > 0x10ffff)
    throw catalogued("E0002", "lexer.unicodeEscapeRange", [], i, end);
  return [String.fromCodePoint(code as u32), end];
}

// The decoded text of a template piece starting at `from`, where it ends, whether a
// substitution follows, and the first invalid escape in it, which only `String.raw` allows, since
// it reads the text as written.
/** @throws {CompileError} */
function template(
  src: string,
  from: usize,
): [string, usize, boolean, CompileError | undefined] {
  let parts: string[] | undefined = undefined;
  let i = from;
  let invalid: CompileError | undefined = undefined;
  // Where the text not yet added to `parts` starts, so plain runs are added in one piece.
  let run = i;
  for (;;) {
    if (i >= src.length)
      throw invalid ?? catalogued("E0002", "lexer.unterminatedTemplate", [], i);
    const c = src.charAt(i as i64);
    if (c === "`") {
      const tail = src.slice(run as i64, i as i64);
      if (parts === undefined) return [tail, i + 1, false, invalid];
      if (tail.length > 0) parts.push(tail);
      return [parts.join(""), i + 1, false, invalid];
    }
    if (c === "$" && src.charAt((i + 1) as i64) === "{") {
      const tail = src.slice(run as i64, i as i64);
      if (parts === undefined) return [tail, i + 2, true, invalid];
      if (tail.length > 0) parts.push(tail);
      return [parts.join(""), i + 2, true, invalid];
    }
    if (c === "\\") {
      if (parts === undefined) parts = [];
      if (i > run) parts.push(src.slice(run as i64, i as i64));
      try {
        const [escaped, end] = escape(src, i);
        if (escaped.length > 0) parts.push(escaped);
        i = end;
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        if (invalid === undefined) invalid = e;
        i += 2;
      }
      run = i;
    } else if (c === "\r") {
      // JavaScript reads a template's CR and CRLF as LF.
      if (parts === undefined) parts = [];
      if (i > run) parts.push(src.slice(run as i64, i as i64));
      parts.push("\n");
      i += src.charAt((i + 1) as i64) === "\n" ? 2 : 1;
      run = i;
    } else {
      i++;
    }
  }
}

// The end of the digits running from `from` in the given base, with a `_` allowed only between two.
/** @throws {CompileError} */
function digits(src: string, from: usize, base: i64): usize {
  let end = from;
  for (; end < src.length; end++) {
    const c = src.charAt(end as i64);
    if (c === "_") {
      if (end > from && src.charAt((end - 1) as i64) === "_")
        throw catalogued(
          "E0002",
          "lexer.consecutiveSeparators",
          [],
          end,
          end + 1,
        );
      if (end === from)
        throw catalogued("E0002", "lexer.separatorHere", [], end, end + 1);
      continue;
    }
    const v = hexValue(c);
    if (v < 0 || v >= base) break;
  }
  if (end > from && src.charAt((end - 1) as i64) === "_")
    throw catalogued("E0002", "lexer.separatorHere", [], end - 1, end);
  return end;
}

// Whether `src` opens with the TS-compat edition directive (first line, or second after a shebang).
function isTsCompatSource(src: string): boolean {
  const shebang = src.startsWith("#!");
  const start: usize = shebang ? ((src.indexOf("\n") + 1) as usize) : 0;
  if (shebang && start === 0) return false;
  const newline = src.indexOf("\n", start as i64);
  const line = src
    .slice(start as i64, newline < 0 ? (src.length as i64) : newline)
    .replace(/\r$/, "");
  return line === "// @fish-edition ts-compat";
}

// The end of the number starting at `i`, and which kind of number it is.
/** @throws {CompileError} */
function number(
  src: string,
  i: usize,
  tsCompat: boolean,
): [usize, "int" | "float" | "bigint"] {
  const prefix =
    src.charAt(i as i64) === "0"
      ? src.charAt((i + 1) as i64).toLowerCase()
      : "";
  const base: i64 =
    prefix === "x" ? 16 : prefix === "o" ? 8 : prefix === "b" ? 2 : 10;
  const from = base === 10 ? i : i + 2;
  if (base === 10 && (prefix === "_" || isDigit(prefix)))
    throw catalogued("E0002", "lexer.leadingZero", [], i, digits(src, i, 10));
  let end = digits(src, from, base);
  let kind: "int" | "float" | "bigint" = "int";
  // The dots of a match range, as in '0..=9', aren't part of its first number.
  const range = src.startsWith("..=", end as i64);
  if (base === 16) {
    let hasDot = false;
    if (src.charAt(end as i64) === "." && !range) {
      const afterDot = src.charAt((end + 1) as i64);
      if (
        end === from ||
        hexValue(afterDot) >= 0 ||
        afterDot === "_" ||
        afterDot === "p" ||
        afterDot === "P"
      ) {
        hasDot = true;
        const fracStart = end + 1;
        const fracEnd = digits(src, fracStart, 16);
        if (end === from && fracEnd === fracStart)
          throw catalogued("E0002", "lexer.hexDigit", [], i, fracEnd);
        end = fracEnd;
      }
    }
    if (!hasDot && end === from)
      throw catalogued("E0002", "lexer.hexDigit", [], i, end);
    const p = src.charAt(end as i64);
    if (hasDot || p === "p" || p === "P") {
      if (p !== "p" && p !== "P")
        throw catalogued("E0002", "lexer.hexFloatExponent", [], i, end);
      kind = "float";
      const sign = src.charAt((end + 1) as i64);
      const at = end + (sign === "+" || sign === "-" ? 2 : 1);
      if (!isDigit(src.charAt(at as i64)))
        throw catalogued("E0002", "lexer.digit", [], i, at);
      end = digits(src, at, 10);
      if (tsCompat)
        throw catalogued("E0004", "lexer.hexFloatCompat", [], i, end);
    }
  } else {
    if (end === from && base !== 10)
      throw catalogued(
        "E0002",
        base === 8 ? "lexer.octalDigit" : "lexer.binaryDigit",
        [],
        i,
        end,
      );
    if (base === 10 && src.charAt(end as i64) === "." && !range) {
      kind = "float";
      end = digits(src, end + 1, 10);
    }
    const e = src.charAt(end as i64);
    if (base === 10 && (e === "e" || e === "E")) {
      kind = "float";
      const sign = src.charAt((end + 1) as i64);
      const at = end + (sign === "+" || sign === "-" ? 2 : 1);
      if (!isDigit(src.charAt(at as i64)))
        throw catalogued("E0002", "lexer.digit", [], i, at);
      end = digits(src, at, 10);
    }
  }
  if (kind === "int" && src.charAt(end as i64) === "n")
    return [end + 1, "bigint"];
  return [end, kind];
}

// A comment as written, markers included, kept for the formatter and doc comments.
export type Comment = {
  kind: "line" | "block" | "shebang";
  text: string;
  start: usize;
  end: usize;
};

// Tokens are produced on demand, because only the parser knows whether a `/` divides or
// starts a regular expression, and lexing past an unrecognised regex could fail.
export class Lexer {
  src: string;
  i: usize;
  newlineBefore: boolean;
  // For each template substitution we are inside, how many `{` it has open, so the `}` that
  // closes the substitution can be told from one that closes a block or an object.
  substitutions: usize[];
  // Every comment scanned so far, in source order.
  comments: Comment[];
  // Whether TS-compat edition restrictions apply (refusing Fish-only literal syntax).
  tsCompat: boolean;

  constructor(src: string, from: usize, tsCompat: boolean = false) {
    this.src = src;
    this.i = from;
    this.newlineBefore = false;
    this.substitutions = [];
    this.comments = [];
    this.tsCompat = tsCompat || isTsCompatSource(src);
  }

  /** @throws {CompileError} */
  next(this: Mut<this>): Token {
    for (;;) {
      const t = this.scan();
      if (t !== undefined) return t;
    }
  }

  // Scans again from `slash`, a `/` or `/=` token, reading a regular expression instead.
  /** @throws {CompileError} */
  regex(this: Mut<this>, slash: Ref<Token>): Token {
    // What was scanned past the slash is read again, and a `//` there may be part of the regex.
    while (
      this.comments.length > 0 &&
      this.comments[this.comments.length - 1]!.start > slash.start
    )
      this.comments.pop();
    const src = this.src;
    this.newlineBefore = slash.newlineBefore;
    this.substitutions = [];
    if (slash.substitutions !== undefined)
      this.substitutions = [...slash.substitutions!];
    let i = slash.start + 1;
    let inClass = false;
    for (; src.charAt(i as i64) !== "/" || inClass; i++) {
      const c = src.charAt(i as i64);
      if (c === "" || c === "\r" || endsLine(c)) {
        this.i = i;
        throw catalogued(
          "E0002",
          "lexer.unterminatedRegex",
          [],
          slash.start,
          i,
        );
      }
      // A backslash before a line break or the end of the file escapes nothing, so the regex is unterminated.
      const escaped = src.charAt((i + 1) as i64);
      if (
        c === "\\" &&
        escaped !== "" &&
        escaped !== "\r" &&
        !endsLine(escaped)
      )
        i++;
      else if (c === "[") inClass = true;
      else if (c === "]") inClass = false;
    }
    i++;
    for (let c = src.charAt(i as i64); identPart(c); c = src.charAt(i as i64))
      i++;
    this.i = i;
    return this.token(
      "regex",
      src.slice(slash.start as i64, i as i64),
      slash.start,
    );
  }

  // Scans on from the end of a punctuator already given, as if nothing past it had been scanned.
  resume(this: Mut<this>, after: Ref<Token>): void {
    while (
      this.comments.length > 0 &&
      this.comments[this.comments.length - 1]!.start >= after.end
    )
      this.comments.pop();
    this.i = after.end;
    this.newlineBefore = false;
    this.substitutions = [];
    if (after.substitutions !== undefined)
      this.substitutions = [...after.substitutions!];
  }

  // A JSX element's text: everything from the end of `after`, the `>` or `}` before it, up to the
  // `<` or `{` that ends it, given as a string token holding the text as written.
  /** @throws {CompileError} */
  jsxText(this: Mut<this>, after: Ref<Token>): Token {
    this.resume(after);
    const src = this.src;
    const start = this.i;
    let i = start;
    for (
      let c = src.charAt(i as i64);
      c !== "<" && c !== "{";
      c = src.charAt(i as i64)
    ) {
      if (c === "")
        throw catalogued(
          "E0002",
          "lexer.unclosedElement",
          [],
          after.start,
          after.end,
        );
      i++;
    }
    this.i = i;
    return this.token("string", src.slice(start as i64, i as i64), start);
  }

  // A JSX attribute's string after `after`, its `=`, as JSX reads one: up to the next same quote,
  // with no escapes and across lines, given as a string token holding the text between the quotes.
  // Undefined when the value isn't a string, with only whitespace and comments past `after` scanned.
  /** @throws {CompileError} */
  jsxAttribute(this: Mut<this>, after: Ref<Token>): Token | undefined {
    this.resume(after);
    const src = this.src;
    for (;;) {
      const c = src.charAt(this.i as i64);
      const next = src.charAt((this.i + 1) as i64);
      if (
        c !== " " &&
        c !== "\t" &&
        c !== "\r" &&
        !endsLine(c) &&
        !(c === "/" && (next === "/" || next === "*"))
      )
        break;
      this.scan();
    }
    const start = this.i;
    const quote = src.charAt(start as i64);
    if (quote !== '"' && quote !== "'") return undefined;
    const close = src.indexOf(quote, (start + 1) as i64);
    if (close < 0)
      throw catalogued(
        "E0002",
        "lexer.unterminatedString",
        [],
        start,
        src.length,
      );
    this.i = (close as usize) + 1;
    return this.token("string", src.slice((start + 1) as i64, close), start);
  }

  token(
    this: Mut<this>,
    kind: Token["kind"],
    text: string,
    start: usize,
  ): Token {
    const t: Token = {
      kind,
      text,
      start,
      end: this.i,
      newlineBefore: this.newlineBefore,
    };
    this.newlineBefore = false;
    return t;
  }

  comment(this: Mut<this>, kind: Comment["kind"], start: usize): void {
    this.comments.push({
      kind,
      text: this.src.slice(start as i64, this.i as i64),
      start,
      end: this.i,
    });
  }

  // Where the line `i` is on ends, before its newline.
  lineEnd(): usize {
    const newline = this.src.indexOf("\n", this.i as i64);
    const end = newline < 0 ? this.src.length : (newline as usize);
    const separator = this.src
      .slice(this.i as i64, end as i64)
      .search(/[\u2028\u2029]/);
    return separator < 0 ? end : this.i + (separator as usize);
  }

  identEnd(from: usize): usize {
    let i = from;
    while (identPart(this.src.charAt(i as i64))) i++;
    return i;
  }

  // The next token, or undefined after skipping whitespace or a comment.
  /** @throws {CompileError} */
  scan(this: Mut<this>): Token | undefined {
    const src = this.src;
    const start = this.i;
    if (start >= src.length) return this.token("eof", "", start);
    const c = src.charAt(start as i64);
    const after = src.charAt((start + 1) as i64);
    if (endsLine(c)) {
      this.newlineBefore = true;
      this.i++;
    } else if (c === " " || c === "\t" || c === "\r") {
      this.i++;
    } else if (c === "/" && after === "/") {
      this.i = this.lineEnd();
      this.comment("line", start);
    } else if (c === "/" && after === "*") {
      const close = src.indexOf("*/", (start + 2) as i64);
      if (close < 0)
        throw catalogued(
          "E0002",
          "lexer.unterminatedComment",
          [],
          start,
          start + 2,
        );
      if (/[\n\u2028\u2029]/.test(src.slice(start as i64, close)))
        this.newlineBefore = true;
      this.i = (close as usize) + 2;
      this.comment("block", start);
    } else if (start === 0 && c === "#" && after === "!") {
      // A shebang line, allowed only at the very start of a file.
      this.i = this.lineEnd();
      this.comment("shebang", start);
    } else if (c === "#" && identStart(after)) {
      this.i = this.identEnd(start + 1);
      return this.token(
        "private",
        src.slice(start as i64, this.i as i64),
        start,
      );
    } else if (identStart(c)) {
      this.i = this.identEnd(start);
      return this.token("ident", src.slice(start as i64, this.i as i64), start);
    } else if (isDigit(c) || (c === "." && isDigit(after))) {
      const [end, kind] = number(src, start, this.tsCompat);
      this.i = end;
      return this.token(kind, src.slice(start as i64, end as i64), start);
    } else if (
      c === "`" ||
      (c === "}" &&
        this.substitutions.length > 0 &&
        this.substitutions[this.substitutions.length - 1]! === 0)
    ) {
      return this.templatePiece(c === "`");
    } else if (c === '"' || c === "'") {
      return this.string(c);
    } else {
      return this.punct();
    }
    return undefined;
  }

  // A template, or its piece after a substitution's closing `}`.
  /** @throws {CompileError} */
  templatePiece(this: Mut<this>, opens: boolean): Token {
    const start = this.i;
    const [value, end, more, invalid] = template(this.src, start + 1);
    this.i = end;
    // The raw text, too, has its line endings read as LF, as JavaScript reads them.
    const raw = this.src
      .slice((start + 1) as i64, (end - (more ? 2 : 1)) as i64)
      .replaceAll("\r\n", "\n")
      .replaceAll("\r", "\n");
    let kind: Token["kind"] = "templateTail";
    if (opens && more) kind = "templateHead";
    else if (opens) kind = "template";
    else if (more) kind = "templateMiddle";
    if (opens && more) this.substitutions.push(0);
    if (!opens && !more) this.substitutions.pop();
    return { ...this.token(kind, value, start), raw, invalid };
  }

  /** @throws {CompileError} */
  string(this: Mut<this>, quote: string): Token {
    const src = this.src;
    const start = this.i;
    let parts: string[] | undefined = undefined;
    // Where the text not yet added to `parts` starts, so plain runs are added in one piece.
    let run = start + 1;
    // `this.i` keeps up with the scan, so an error leaves it where the scan stopped.
    for (this.i = run; src.charAt(this.i as i64) !== quote;) {
      const c = src.charAt(this.i as i64);
      if (c === "" || c === "\n")
        throw catalogued(
          "E0002",
          "lexer.unterminatedString",
          [],
          start,
          this.i,
        );
      if (c === "\\") {
        const [escaped, end] = escape(src, this.i);
        if (parts === undefined) parts = [];
        if (this.i > run) parts.push(src.slice(run as i64, this.i as i64));
        if (escaped.length > 0) parts.push(escaped);
        this.i = end;
        run = end;
      } else {
        this.i++;
      }
    }
    const tail = src.slice(run as i64, this.i as i64);
    let value = tail;
    if (parts !== undefined) {
      if (tail.length > 0) parts.push(tail);
      value = parts.join("");
    }
    this.i++;
    return this.token("string", value, start);
  }

  /** @throws {CompileError} */
  punct(this: Mut<this>): Token {
    const src = this.src;
    const start = this.i;
    let p = "";
    for (const q of PUNCT) {
      // `a?.5:1` is a conditional, so `?.` before a digit is `?` then a number.
      if (
        src.startsWith(q, start as i64) &&
        !(q === "?." && isDigit(src.charAt((start + 2) as i64)))
      ) {
        p = q;
        break;
      }
    }
    if (p === "")
      throw catalogued(
        "E0002",
        "lexer.unexpectedCharacter",
        [src.charAt(start as i64)],
        start,
      );
    this.i += p.length;
    const open = this.substitutions.length;
    if (open > 0 && p === "{")
      this.substitutions[open - 1] = this.substitutions[open - 1]! + 1;
    if (open > 0 && p === "}")
      this.substitutions[open - 1] = this.substitutions[open - 1]! - 1;
    let t = this.token("punct", p, start);
    // Inside a template's substitution every punctuator keeps them, so a JSX element there can be
    // scanned again from its `<`, `>` or `}`.
    if (p === "/" || p === "/=" || open > 0)
      t.substitutions = [...this.substitutions];
    return t;
  }
}

// Scanning starts at `from`, so tokens read from inside a comment keep their offsets in the file.
export function lexer(
  src: string,
  from: usize = 0,
  tsCompat: boolean = false,
): Lexer {
  return new Lexer(src, from, tsCompat);
}

// A doc comment's lines between its markers, each without its leading `*`.
export function docText(comment: string): string {
  const inner = comment.slice(3, (comment.length - 2) as i64);
  return inner
    .split("\n")
    .map((l) => l.replace(/^\s*\* ?/, ""))
    .join("\n")
    .trim();
}
