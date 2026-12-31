// TOML 1.0, read into tables of values that keep the source range each was written over. fish.toml
// and the lockfile are read with it, and std:toml's module source begins with this file, so a
// program reads TOML exactly as fishc does. It imports nothing, as std's modules can't import the
// compiler's files.

export type Spanned<T> = { value: T; start: usize; end: usize };
export type Entries = Map<
  string,
  { key: Spanned<string>; value: SpannedValue }
>;

// A float, a class of its own so it stays apart from an integer in TomlValue.
export class TomlFloat {
  value: f64;

  constructor(value: f64) {
    this.value = value;
  }
}

// A date-time as written: `kind` is "offset date-time", "local date-time", "local date" or
// "local time".
export class TomlDatetime {
  text: string;
  kind: string;

  constructor(text: string, kind: string) {
    this.text = text;
    this.kind = kind;
  }
}

export type TomlValue =
  string | i64 | boolean | TomlFloat | TomlDatetime | Entries | SpannedValue[];
// Named, so the type in TomlValue's arrays and the one written elsewhere are the same to Fish.
export type SpannedValue = { value: TomlValue; start: usize; end: usize };
export type Table = { start: usize; end: usize; keys: Entries };
// A step from a table to a key, or from an array to an element.
export type TomlStep = string | i64;

export class TomlError extends Error {
  start: usize;
  end: usize;

  constructor(message: string, start: usize, end: usize = start + 1) {
    super(message);
    this.name = "TomlError";
    this.start = start;
    this.end = end;
  }
}

// Where a value is, as a message names it: `server.port`, `servers[1].host`.
export function shownPath(at: Ref<TomlStep[]>): string {
  let out = "";
  for (const step of at) {
    if (typeof step !== "string") out += `[${step}]`;
    else {
      const k = /^[A-Za-z0-9_-]+$/.test(step) ? step : JSON.stringify(step);
      out += out === "" ? k : `.${k}`;
    }
  }
  return out === "" ? "the document" : out;
}

// A value as a message shows what was found in place of what a type wanted.
function shownValue(v: Ref<TomlValue>): string {
  if (typeof v === "string") return JSON.stringify(v);
  if (typeof v === "boolean") return v ? "true" : "false";
  if (v instanceof TomlFloat) return String(v.value);
  if (v instanceof TomlDatetime) return v.text;
  if (v instanceof Map) return "a table";
  if (Array.isArray(v)) return "an array";
  return String(v);
}

// The value at `at` isn't what its type reads.
export function mismatch(
  at: Ref<TomlStep[]>,
  wanted: string,
  got: Ref<TomlValue>,
): TomlError {
  return new TomlError(
    `${shownPath(at)}: expected ${wanted}, got ${shownValue(got)}`,
    0,
  );
}

// A syntax error's message with the line and column it is at in `text`.
export function located(text: string, e: Ref<TomlError>): string {
  const before = text.slice(0, e.start as i64);
  const line = before.split("\n").length;
  const column = (before.length as i64) - before.lastIndexOf("\n");
  return `line ${line}, column ${column}: ${e.message}`;
}

// TOML's one-character escapes in a basic string.
const SIMPLE_ESCAPES = new Map<string, string>([
  ['"', '"'],
  ["\\", "\\"],
  ["n", "\n"],
  ["t", "\t"],
  ["r", "\r"],
  ["b", "\b"],
  ["f", "\f"],
]);

// One `[table]` or `[[table]]` header and the keys under it, as written, or a table dotted keys
// such as `a.b = 1` made, `dotted`. `name` is its keys joined by '.'; `steps` is where it is, an
// element of an array of tables named by its index, and `id` is `steps` as one string.
type Section = {
  name: string;
  steps: TomlStep[];
  id: string;
  array: boolean;
  dotted: boolean;
  table: Table;
};

function stepId(id: string, step: Ref<TomlStep>): string {
  const own = typeof step === "string" ? JSON.stringify(step) : `[${step}]`;
  return id === "" ? own : `${id}.${own}`;
}

// How deep a value's arrays and inline tables may nest, and how many parts a dotted key may have,
// as JSON is read: a document from outside can't run the reader out of stack.
const MAX_DEPTH: usize = 512;

// A position in TOML source and the reading done from it. Every read is through `char`, which gives
// "" past the end.
class TomlReader {
  src: string;
  at: usize;
  // How many arrays and inline tables are open here, a dotted key's each one more.
  depth: usize = 0;

  constructor(src: string) {
    this.src = src;
    this.at = 0;
  }

  char(k: usize): string {
    return this.src.charAt(k as i64);
  }

  ahead(text: string): boolean {
    return this.src.startsWith(text, this.at as i64);
  }

  space(this: Mut<this>) {
    while (this.char(this.at) === " " || this.char(this.at) === "\t") this.at++;
  }

  comment(this: Mut<this>) {
    if (this.char(this.at) === "#")
      while (
        this.at < this.src.length &&
        this.char(this.at) !== "\n" &&
        !this.ahead("\r\n")
      )
        this.at++;
  }

  /** @throws {TomlError} */
  endOfLine(this: Mut<this>) {
    this.space();
    this.comment();
    if (this.ahead("\r\n")) this.at++;
    if (this.at < this.src.length && this.char(this.at) !== "\n")
      throw new TomlError("expected the end of the line here", this.at);
    this.at++;
  }

  // Goes `n` levels deeper, as far as the stack is sure to hold.
  /** @throws {TomlError} */
  nest(this: Mut<this>, n: usize) {
    this.depth += n;
    if (this.depth > MAX_DEPTH)
      throw new TomlError(
        `this value nests over ${MAX_DEPTH} levels deep`,
        this.at,
      );
  }

  // `a.b.c`, with space allowed around each '.', as a table's name or a key's path.
  /** @throws {TomlError} */
  path(this: Mut<this>): Spanned<string>[] {
    let parts = [this.key()];
    for (this.space(); this.char(this.at) === "."; this.space()) {
      this.at++;
      this.space();
      parts.push(this.key());
      if (parts.length > MAX_DEPTH)
        throw new TomlError(
          `this key has over ${MAX_DEPTH} parts`,
          parts[0]!.start,
          this.at,
        );
    }
    return parts;
  }

  /** @throws {TomlError} */
  key(this: Mut<this>): Spanned<string> {
    const start = this.at;
    if (this.char(this.at) === '"' || this.char(this.at) === "'") {
      if (this.ahead(this.char(this.at).repeat(3)))
        throw new TomlError(
          "a key is a bare word or a string on one line",
          start,
          start + 3,
        );
      return this.string();
    }
    while (/^[A-Za-z0-9_-]$/.test(this.char(this.at))) this.at++;
    if (this.at === start) throw new TomlError("expected a key here", start);
    return {
      value: this.src.slice(start as i64, this.at as i64),
      start,
      end: this.at,
    };
  }

  // A character no string may hold as written: a control character other than a tab.
  /** @throws {TomlError} */
  plain(this: Mut<this>) {
    const c = this.src.charCodeAt(this.at);
    if ((c < 0x20 && c !== 0x09) || c === 0x7f)
      throw new TomlError(
        "a string holds this control character as an escape, such as \\u0000",
        this.at,
      );
  }

  // The escape at `at`, a backslash, decoded.
  /** @throws {TomlError} */
  escape(this: Mut<this>): string {
    const simple = SIMPLE_ESCAPES.get(this.char(this.at + 1));
    if (simple !== undefined) {
      this.at += 2;
      return simple;
    }
    const kind = this.char(this.at + 1);
    const hex: usize = kind === "u" ? 4 : kind === "U" ? 8 : 0;
    const digits = this.src.slice(
      (this.at + 2) as i64,
      (this.at + 2 + hex) as i64,
    );
    const code =
      hex === 0 || !/^[0-9A-Fa-f]+$/.test(digits) || digits.length !== hex
        ? -1
        : parseInt(digits, 16)!;
    if (code < 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff))
      throw new TomlError(
        "this escape isn't one TOML has",
        this.at,
        this.at + 2,
      );
    this.at += 2 + hex;
    return String.fromCodePoint(code as u32);
  }

  // A basic or literal string, on one line or, between three quotes, over several.
  /** @throws {TomlError} */
  string(this: Mut<this>): Spanned<string> {
    const start = this.at;
    const quote = this.char(this.at);
    if (this.ahead(quote.repeat(3))) return this.lines(quote);
    this.at++;
    let value = "";
    while (this.char(this.at) !== quote) {
      if (
        this.at >= this.src.length ||
        this.char(this.at) === "\n" ||
        this.ahead("\r\n")
      )
        throw new TomlError(
          "this string isn't closed on its line",
          start,
          this.at,
        );
      if (quote === '"' && this.char(this.at) === "\\") {
        value += this.escape();
        continue;
      }
      this.plain();
      value += this.char(this.at);
      this.at++;
    }
    this.at++;
    return { value, start, end: this.at };
  }

  // A multi-line string: a line break straight after the opening quotes is dropped, a basic one's
  // backslash at the end of a line drops the break and the blank space after it, and up to two
  // quotes before the closing three are the string's.
  /** @throws {TomlError} */
  lines(this: Mut<this>, quote: string): Spanned<string> {
    const start = this.at;
    this.at += 3;
    if (this.ahead("\r\n")) this.at += 2;
    else if (this.char(this.at) === "\n") this.at++;
    let value = "";
    for (;;) {
      if (this.at >= this.src.length)
        throw new TomlError("this string isn't closed", start, start + 3);
      if (this.ahead(quote.repeat(3))) {
        let n: usize = 3;
        while (this.char(this.at + n) === quote) n++;
        if (n > 5)
          throw new TomlError(
            "three quotes in a row end a multi-line string; escape one of them",
            this.at,
            this.at + n,
          );
        value += quote.repeat(n - 3);
        this.at += n;
        return { value, start, end: this.at };
      }
      const c = this.char(this.at);
      if (quote === '"' && c === "\\") {
        let k = this.at + 1;
        while (this.char(k) === " " || this.char(k) === "\t") k++;
        if (
          this.char(k) === "\n" ||
          (this.char(k) === "\r" && this.char(k + 1) === "\n")
        ) {
          this.at = k;
          while (
            this.char(this.at) === " " ||
            this.char(this.at) === "\t" ||
            this.char(this.at) === "\n" ||
            this.ahead("\r\n")
          )
            this.at++;
          continue;
        }
        value += this.escape();
        continue;
      }
      if (c === "\n" || this.ahead("\r\n")) {
        const width: usize = c === "\n" ? 1 : 2;
        value += this.src.slice(this.at as i64, (this.at + width) as i64);
        this.at += width;
        continue;
      }
      this.plain();
      value += c;
      this.at++;
    }
  }

  // A key's `= value` into `keys`, the key read already.
  /** @throws {TomlError} */
  assign(this: Mut<this>, keys: Mut<Entries>, k: Spanned<string>) {
    this.space();
    if (this.char(this.at) !== "=")
      throw new TomlError("expected '=' after the key", this.at);
    this.at++;
    this.space();
    const v = this.value();
    if (keys.has(k.value))
      throw new TomlError(`'${k.value}' is given twice`, k.start, k.end);
    keys.set(k.value, { key: k, value: v });
  }

  // `{ a = 1, b.c = "x" }`, on one line, as TOML has it.
  /** @throws {TomlError} */
  inline(this: Mut<this>): SpannedValue {
    const start = this.at;
    let keys: Entries = new Map();
    // The tables dotted keys made in it, which later dotted keys may add to.
    let made = new Set<string>();
    this.at++;
    this.space();
    if (this.char(this.at) === "}") {
      this.at++;
      return { value: keys, start, end: this.at };
    }
    for (;;) {
      const path = this.path();
      this.space();
      if (this.char(this.at) !== "=")
        throw new TomlError("expected '=' after the key", this.at);
      this.at++;
      this.space();
      this.nest(path.length);
      const v = this.value();
      this.depth -= path.length;
      put(keys, path, 0, v, made, "");
      this.space();
      if (this.char(this.at) === "}") break;
      if (this.char(this.at) !== ",")
        throw new TomlError(
          "expected ',' or '}' in this inline table",
          this.at,
        );
      this.at++;
      this.space();
    }
    this.at++;
    return { value: keys, start, end: this.at };
  }

  /** @throws {TomlError} */
  value(this: Mut<this>): SpannedValue {
    const start = this.at;
    const first = this.char(this.at);
    if (first === '"' || first === "'") {
      const s = this.string();
      return { value: s.value, start: s.start, end: s.end };
    }
    if (first === "{") return this.inline();
    if (first === "[") return this.array();
    this.word();
    // A date and a time may be split by a space rather than a 'T'.
    if (
      /^\d{4}-\d{2}-\d{2}$/.test(
        this.src.slice(start as i64, this.at as i64),
      ) &&
      this.char(this.at) === " " &&
      /^\d{2}:/.test(this.src.slice((this.at + 1) as i64, (this.at + 4) as i64))
    ) {
      this.at++;
      this.word();
    }
    const word = this.src.slice(start as i64, this.at as i64);
    if (word === "") throw new TomlError("expected a value after '='", start);
    return { value: scalar(word, start, this.at), start, end: this.at };
  }

  word(this: Mut<this>) {
    while (this.at < this.src.length && !/^[\s#,}\]]$/.test(this.char(this.at)))
      this.at++;
  }

  // Blank space, line ends and comments, which an array may hold between its values.
  gap(this: Mut<this>) {
    for (;;) {
      this.space();
      this.comment();
      if (this.char(this.at) === "\n") this.at += 1;
      else if (this.ahead("\r\n")) this.at += 2;
      else return;
    }
  }

  // `["a", "b"]`, over several lines if need be, with a trailing comma allowed.
  /** @throws {TomlError} */
  array(this: Mut<this>): SpannedValue {
    const start = this.at;
    let values: SpannedValue[] = [];
    this.nest(1);
    this.at++;
    for (this.gap(); this.char(this.at) !== "]"; this.gap()) {
      if (this.at >= this.src.length)
        throw new TomlError("this array isn't closed", start);
      values.push(this.value());
      this.gap();
      if (this.char(this.at) === "]") break;
      if (this.char(this.at) !== ",")
        throw new TomlError("expected ',' or ']' in this array", this.at);
      this.at++;
    }
    this.at++;
    this.depth -= 1;
    const all: TomlValue = values;
    return { value: all, start, end: this.at };
  }
}

// A dotted key's value into an inline table's `keys`, the tables on its way made as needed. A table
// written as a value can't take more keys, as TOML has it; one dotted keys made can.
/** @throws {TomlError} */
function put(
  keys: Mut<Entries>,
  path: Ref<Spanned<string>[]>,
  i: usize,
  v: SpannedValue,
  made: Mut<Set<string>>,
  id: string,
): void {
  const k: Ref<Spanned<string>> = path[i]!;
  if (i + 1 === path.length) {
    if (keys.has(k.value))
      throw new TomlError(`'${k.value}' is given twice`, k.start, k.end);
    keys.set(k.value, {
      key: { value: k.value, start: k.start, end: k.end },
      value: v,
    });
    return;
  }
  const here = stepId(id, k.value);
  let inner: Entries = new Map();
  const had = keys.get(k.value);
  if (had !== undefined) {
    const held: Ref<TomlValue> = had.value.value;
    if (!(held instanceof Map) || !made.has(here))
      throw new TomlError(
        `'${k.value}' has a value already, so it can't hold keys`,
        k.start,
        k.end,
      );
    inner = held.clone();
  }
  made.add(here);
  put(inner, path, i + 1, v, made, here);
  keys.set(k.value, {
    key: { value: k.value, start: k.start, end: k.end },
    value: { value: inner, start: k.start, end: k.end },
  });
}

// A bare value: a boolean, an integer, a float or a date-time.
/** @throws {TomlError} */
function scalar(word: string, start: usize, end: usize): TomlValue {
  if (word === "true" || word === "false") return word === "true";
  const digits = word.replaceAll("_", "");
  if (/^[+-]?(0|[1-9](_?\d)*)$/.test(word))
    return integer(parseInt(digits), start, end);
  if (/^0x[0-9A-Fa-f](_?[0-9A-Fa-f])*$/.test(word))
    return integer(parseInt(digits.slice(2), 16), start, end);
  if (/^0o[0-7](_?[0-7])*$/.test(word))
    return integer(parseInt(digits.slice(2), 8), start, end);
  if (/^0b[01](_?[01])*$/.test(word))
    return integer(parseInt(digits.slice(2), 2), start, end);
  if (/^[+-]?(0|[1-9](_?\d)*)(\.\d(_?\d)*)?([eE][+-]?\d(_?\d)*)?$/.test(word))
    return new TomlFloat(Number(digits)!);
  if (/^[+-]?inf$/.test(word))
    return new TomlFloat(word.startsWith("-") ? -1.0 / 0.0 : 1.0 / 0.0);
  if (/^[+-]?nan$/.test(word)) return new TomlFloat(0.0 / 0.0);
  let date = "";
  let time = "";
  let offset = "";
  if (/^\d{4}-\d{2}-\d{2}$/.test(word)) date = word;
  else if (/^\d{2}:\d{2}:\d{2}(\.\d+)?$/.test(word)) time = word;
  else {
    const m =
      /^(\d{4}-\d{2}-\d{2})[Tt ](\d{2}:\d{2}:\d{2}(?:\.\d+)?)([Zz]|[+-]\d{2}:\d{2})?$/.exec(
        word,
      );
    if (m === null)
      throw new TomlError(
        `'${word}' isn't a TOML value; a string goes in quotes`,
        start,
        end,
      );
    date = m[1]!;
    time = m[2]!;
    offset = m[3] ?? "";
  }
  if (
    (date !== "" && !validDate(date)) ||
    (time !== "" && !validTime(time)) ||
    (offset.length > 1 && !validOffset(offset))
  )
    throw new TomlError(
      `'${word}' isn't a date or time that exists`,
      start,
      end,
    );
  const kind =
    date === ""
      ? "local time"
      : time === ""
        ? "local date"
        : offset === ""
          ? "local date-time"
          : "offset date-time";
  return new TomlDatetime(word, kind);
}

/** @throws {TomlError} */
function integer(n: i64 | undefined, start: usize, end: usize): TomlValue {
  if (n === undefined)
    throw new TomlError(
      "this integer doesn't fit in 64 bits, as TOML requires",
      start,
      end,
    );
  return n!;
}

function validDate(date: string): boolean {
  if (date === "") return true;
  const year = parseInt(date.slice(0, 4))!;
  const month = parseInt(date.slice(5, 7))!;
  const day = parseInt(date.slice(8, 10))!;
  const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
  const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return (
    month >= 1 && month <= 12 && day >= 1 && day <= days[(month - 1) as usize]!
  );
}

function validTime(time: string): boolean {
  return (
    parseInt(time.slice(0, 2))! < 24 &&
    parseInt(time.slice(3, 5))! < 60 &&
    parseInt(time.slice(6, 8))! <= 60
  );
}

function validOffset(offset: string): boolean {
  return (
    parseInt(offset.slice(1, 3))! < 24 && parseInt(offset.slice(4, 6))! < 60
  );
}

// The sections of a TOML document in the order they are written, the top-level table first, each
// table defined in one place as TOML requires.
/** @throws {TomlError} */
function sectionsOf(src: string): Section[] {
  let r = new TomlReader(src);
  let sections: Section[] = [
    {
      name: "",
      steps: [],
      id: "",
      array: false,
      dotted: false,
      table: { start: 0, end: 0, keys: new Map() },
    },
  ];
  // Where each table defined so far is in `sections`, by its id.
  let at = new Map<string, usize>([["", 0]]);
  // How many elements each array of tables has, by its id.
  let arrays = new Map<string, i64>();
  // The section keys go into: the last header's.
  let current: usize = 0;
  while (r.at < src.length) {
    r.space();
    if (
      r.char(r.at) === "\n" ||
      r.char(r.at) === "#" ||
      r.ahead("\r\n") ||
      r.at >= src.length
    ) {
      r.endOfLine();
      continue;
    }
    if (r.char(r.at) === "[") {
      const start = r.at;
      const array = r.char(r.at + 1) === "[";
      r.at += array ? 2 : 1;
      r.space();
      const parts = r.path();
      const name = parts.map((p) => p.value).join(".");
      if (!r.ahead(array ? "]]" : "]"))
        throw new TomlError(
          `expected '${array ? "]]" : "]"}' to close the table's name`,
          r.at,
        );
      r.at += array ? 2 : 1;
      // The way to the table: through the last element of each array of tables it passes.
      let steps: TomlStep[] = [];
      let id = "";
      for (let i: usize = 0; i < parts.length; i++) {
        const k = parts[i]!.value;
        const holder = at.get(id);
        if (holder !== undefined && sections[holder]!.table.keys.has(k)) {
          const parent = parts
            .slice(0, i as i64)
            .map((p) => p.value)
            .join(".");
          throw new TomlError(
            `'${k}' is given ${parent === "" ? "at the top" : `under [${parent}]`} already; give it in one place`,
            start,
            r.at,
          );
        }
        steps.push(k);
        id = stepId(id, k);
        const n = arrays.get(id);
        if (n !== undefined && i + 1 < parts.length) {
          steps.push(n! - 1);
          id = stepId(id, n! - 1);
        }
      }
      const had = at.get(id);
      if (had !== undefined && sections[had]!.dotted)
        throw new TomlError(
          `the table [${name}] is given by dotted keys already; give its keys in one place`,
          start,
          r.at,
        );
      const count = arrays.get(id);
      if (array) {
        if (
          had !== undefined ||
          (count === undefined &&
            [...at.keys()].some((n) => n.startsWith(`${id}.`)))
        )
          throw new TomlError(
            `the table [${name}] is given twice`,
            start,
            r.at,
          );
        const n = count ?? 0;
        arrays.set(id, n + 1);
        steps.push(n);
        id = stepId(id, n);
      } else if (had !== undefined || count !== undefined)
        throw new TomlError(`the table [${name}] is given twice`, start, r.at);
      current = sections.length;
      at.set(id, current);
      sections.push({
        name,
        steps,
        id,
        array,
        dotted: false,
        table: { start, end: r.at, keys: new Map() },
      });
      r.endOfLine();
      continue;
    }
    let parts = r.path();
    const k = parts.pop()!;
    const into =
      parts.length === 0
        ? current
        : dottedTable(sections, at, arrays, current, parts);
    const full = stepId(sections[into]!.id, k.value);
    if (
      arrays.has(full) ||
      [...at.keys()].some((n) => n === full || n.startsWith(`${full}.`))
    ) {
      throw new TomlError(
        `'${k.value}' is a table already, [${sections[into]!.name === "" ? k.value : `${sections[into]!.name}.${k.value}`}]; give it in one place`,
        k.start,
        k.end,
      );
    }
    r.assign(sections[into]!.table.keys, k);
    r.endOfLine();
  }
  return sections;
}

// The table a dotted key's `path` names under the section `from`, made when it isn't yet. A table
// a header made, or a key with a value, can't take keys this way, as TOML has it.
/** @throws {TomlError} */
function dottedTable(
  sections: Mut<Section[]>,
  at: Mut<Map<string, usize>>,
  arrays: Ref<Map<string, i64>>,
  from: usize,
  path: Ref<Spanned<string>[]>,
): usize {
  let parent = from;
  for (const part of path) {
    const name =
      sections[parent]!.name === ""
        ? part.value
        : `${sections[parent]!.name}.${part.value}`;
    if (sections[parent]!.table.keys.has(part.value))
      throw new TomlError(
        `'${part.value}' has a value already, so it can't hold keys`,
        part.start,
        part.end,
      );
    const id = stepId(sections[parent]!.id, part.value);
    const found = at.get(id);
    if (found !== undefined && sections[found]!.dotted) {
      parent = found;
      continue;
    }
    if (
      found !== undefined ||
      arrays.has(id) ||
      [...at.keys()].some((n) => n.startsWith(`${id}.`))
    )
      throw new TomlError(
        `[${name}] is a table of its own; give its keys under it`,
        part.start,
        part.end,
      );
    let steps = sections[parent]!.steps.clone();
    steps.push(part.value);
    parent = sections.length;
    at.set(id, parent);
    sections.push({
      name,
      steps,
      id,
      array: false,
      dotted: true,
      table: { start: part.start, end: part.end, keys: new Map() },
    });
  }
  return parent;
}

// A TOML document's tables by name, the top-level one as "", an array of tables' elements in order.
// A dotted key `a.b = 1` under [t] is `b` in the table [t.a], so a reader finds it as it would under
// a header. A table below an element of an array of tables is named as though the array were one.
/** @throws {TomlError} */
export function tomlTables(src: string): Map<string, Table | Table[]> {
  let sections = sectionsOf(src);
  let tables = new Map<string, Table | Table[]>();
  while (sections.length > 0) {
    const s = sections.shift()!;
    const had = tables.get(s.name);
    if (!s.array) tables.set(s.name, s.table);
    else if (had === undefined) tables.set(s.name, [s.table]);
    else if (Array.isArray(had)) tables.set(s.name, [...had, s.table]);
  }
  return tables;
}

// A TOML document as one table, each table nested in the one holding it and each array of tables an
// array of them.
/** @throws {TomlError} */
export function tomlDocument(src: string): Entries {
  const sections = sectionsOf(src);
  return tableAt(sections, []);
}

function startsWithSteps(
  all: Ref<TomlStep[]>,
  steps: Ref<TomlStep[]>,
): boolean {
  if (all.length <= steps.length) return false;
  for (let i: usize = 0; i < steps.length; i++)
    if (all[i]! !== steps[i]!) return false;
  return true;
}

function sameSteps(a: Ref<TomlStep[]>, b: Ref<TomlStep[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) if (a[i]! !== b[i]!) return false;
  return true;
}

// The table at `steps`: its own keys, then the tables below it in the order they were first named.
// ponytail: scans every section for each table, quadratic in the number of tables; a tree built
// while parsing would make it linear if a document ever has thousands.
function tableAt(sections: Ref<Section[]>, steps: Ref<TomlStep[]>): Entries {
  const own = sections.find((s) => sameSteps(s.steps, steps));
  let keys: Entries = own === undefined ? new Map() : own!.table.keys.clone();
  for (const s of sections) {
    if (!startsWithSteps(s.steps, steps)) continue;
    const k = s.steps[steps.length]!;
    if (typeof k !== "string" || keys.has(k)) continue;
    let below = steps.clone();
    below.push(k);
    const start = s.table.start;
    const end = s.table.end;
    if (
      s.steps.length > below.length &&
      typeof s.steps[below.length]! !== "string"
    ) {
      let elements: SpannedValue[] = [];
      for (const e of sections) {
        if (
          !e.array ||
          e.steps.length !== below.length + 1 ||
          !startsWithSteps(e.steps, below)
        )
          continue;
        elements.push({
          value: tableAt(sections, e.steps),
          start: e.table.start,
          end: e.table.end,
        });
      }
      const all: TomlValue = elements;
      keys.set(k, {
        key: { value: k, start, end },
        value: { value: all, start, end },
      });
    } else
      keys.set(k, {
        key: { value: k, start, end },
        value: { value: tableAt(sections, below), start, end },
      });
  }
  return keys;
}

// A value to write as TOML 1.0. Tables keep their keys in insertion order.
export type TomlOutEntry = { key: string; value: TomlOut };
export type TomlOut =
  | { kind: "null" }
  | { kind: "bool"; value: boolean }
  | { kind: "number"; text: string; float: boolean }
  | { kind: "string"; value: string }
  | { kind: "datetime"; text: string }
  | { kind: "list"; items: TomlOut[] }
  | { kind: "table"; entries: TomlOutEntry[] };

// A float formatted as TOML 1.0 expects: inf, -inf, nan, or a decimal with a point or exponent.
export function tomlFloatText(n: f64): string {
  if (Number.isNaN(n)) return "nan";
  if (n === 1.0 / 0.0) return "inf";
  if (n === -1.0 / 0.0) return "-inf";
  const text = String(n);
  return /^-?\d+$/.test(text) ? `${text}.0` : text;
}

// A string escaped as a TOML 1.0 basic string, escaping quotes, backslashes, and all control
// characters including DEL (0x7f).
export function tomlString(s: string): string {
  let out = '"';
  const n = s.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const ch = s.charAt(i);
    if (ch === '"') out += '\\"';
    else if (ch === "\\") out += "\\\\";
    else if (ch === "\b") out += "\\b";
    else if (ch === "\t") out += "\\t";
    else if (ch === "\n") out += "\\n";
    else if (ch === "\f") out += "\\f";
    else if (ch === "\r") out += "\\r";
    else {
      const code = s.charCodeAt(i as usize);
      if (code < 0x20 || code === 0x7f)
        out += "\\u" + code.toString(16).padStart(4, "0");
      else out += ch;
    }
  }
  return out + '"';
}

// A TOML key: bare when it holds only ASCII letters, digits, underscores and dashes, quoted
// otherwise.
export function tomlKey(k: string): string {
  return /^[A-Za-z0-9_-]+$/.test(k) ? k : tomlString(k);
}

function tomlTableList(d: Ref<TomlOut>): boolean {
  return (
    d.kind === "list" &&
    d.items.length > 0 &&
    d.items.every((x) => x.kind === "table")
  );
}

function tomlInline(d: Ref<TomlOut>): string throws TomlError {
  if (d.kind === "null") throw new TomlError("TOML has no null value", 0);
  if (d.kind === "bool") return d.value ? "true" : "false";
  if (d.kind === "number")
    return d.float && /^-?\d+$/.test(d.text) ? `${d.text}.0` : d.text;
  if (d.kind === "string") return tomlString(d.value);
  if (d.kind === "datetime") return d.text;
  if (d.kind === "list") {
    let parts: string[] = [];
    for (const x of d.items) parts.push(tomlInline(x));
    return `[${parts.join(", ")}]`;
  }
  if (d.kind === "table") {
    let parts: string[] = [];
    for (const e of d.entries)
      if (e.value.kind !== "null")
        parts.push(`${tomlKey(e.key)} = ${tomlInline(e.value)}`);
    return parts.length === 0 ? "{}" : `{ ${parts.join(", ")} }`;
  }
  return "";
}

// A table under `path`: its plain keys first, as TOML requires, then its tables and arrays of
// tables under headers. A null leaves its key out, since TOML has no null.
function writeTomlTable(
  d: Ref<TomlOut>,
  path: Ref<string[]>,
  out: Mut<string[]>,
): void throws TomlError {
  if (d.kind !== "table") return;
  for (const e of d.entries)
    if (
      e.value.kind !== "null" &&
      e.value.kind !== "table" &&
      !tomlTableList(e.value)
    )
      out.push(`${tomlKey(e.key)} = ${tomlInline(e.value)}`);
  for (const e of d.entries) {
    const k = e.key;
    const x: Ref<TomlOut> = e.value;
    const under = [...path, tomlKey(k)];
    if (x.kind === "table") {
      if (out.length > 0) out.push("");
      out.push(`[${under.join(".")}]`);
      writeTomlTable(x, under, out);
    } else if (tomlTableList(x) && x.kind === "list") {
      for (const item of x.items) {
        if (out.length > 0) out.push("");
        out.push(`[[${under.join(".")}]]`);
        writeTomlTable(item, under, out);
      }
    }
  }
}

// Write a TOML 1.0 document. The root must be a table.
export function writeToml(d: Ref<TomlOut>): string throws TomlError {
  if (d.kind !== "table") throw new TomlError("a TOML document is a table", 0);
  let out: string[] = [];
  writeTomlTable(d, [], out);
  return out.length === 0 ? "" : `${out.join("\n")}\n`;
}
