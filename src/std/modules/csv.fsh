// CSV as RFC 4180 writes it, imported as std:csv: records of fields split by commas, a field in
// double quotes holding commas, line breaks and "" for a quote. parseCsv<Row>(text) reads typed
// rows by the header's column names, toCsv(rows) writes them, and CsvReader reads line by line.

export class CsvError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "CsvError";
  }
}

// Options shared by std:csv's readers and writers. `separator` defaults to "," and must be a
// single character other than '"', CR, or LF. On readers, `bom` defaults to true so a leading
// UTF-8 byte order mark (\uFEFF) is skipped; on writers, `bom` defaults to false and prepends
// \uFEFF when true.
export type CsvOptions = {
  separator?: string;
  bom?: boolean;
};

function separatorProblem(sep: string): string | null {
  if (sep.length !== 1 || sep === '"' || sep === "\r" || sep === "\n") {
    return `CSV separator must be a single character other than '"', CR, or LF, got ${JSON.stringify(sep)}`;
  }
  return null;
}

function checkedSeparator(sep: string): string {
  const problem = separatorProblem(sep);
  assert(problem === null, problem ?? "");
  return sep;
}

// Records from text fed in any pieces: whole text, chunks, or lines. CR, LF and CRLF all end a
// record outside quotes; inside them a line break is kept as written, or as "\n" between lines
// fed to `line`.
export class CsvReader {
  private sep: string;
  private badSep: string | null;
  private stripBom: boolean;
  private record: string[] = [];
  private field: string = "";
  // Whether the field began with a quote, and whether that quote is still open.
  private quoted: boolean = false;
  private open: boolean = false;
  // A CR just ended a record, so an LF straight after it ends nothing more.
  private afterCr: boolean = false;
  // A quote ended the last piece fed while a quoted field was open.
  private pendingQuote: boolean = false;
  // Whether anything of the current record has been read, so a blank end adds no record.
  private started: boolean = false;
  private lineNo: i64 = 1;
  // The line the open quoted field began on.
  private quoteLine: i64 = 1;

  constructor(options: CsvOptions = {}) {
    const sep = options.separator ?? ",";
    const bad = separatorProblem(sep);
    this.badSep = bad;
    this.sep = bad === null ? sep : ",";
    this.stripBom = options.bom !== false;
  }

  // The records `text` completes.
  feed(this: Mut<this>, text: string): string[][] throws CsvError {
    if (this.badSep !== null) throw new CsvError(this.badSep!);
    let out: string[][] = [];
    const n = text.length as i64;
    let i: i64 = 0;
    if (this.stripBom && n > 0) {
      this.stripBom = false;
      if (text.charAt(0) === "\uFEFF") i = 1;
    }
    while (i < n) {
      const c = text.charAt(i);
      if (this.afterCr) {
        this.afterCr = false;
        if (c === "\n") {
          i += 1;
          continue;
        }
      }
      if (this.pendingQuote) {
        // A quote ended the last piece: this one says whether it closed the field or was doubled.
        this.pendingQuote = false;
        if (c === '"') {
          this.field += '"';
          this.open = true;
          i += 1;
          continue;
        }
      }
      if (this.open) {
        const q = text.indexOf('"', i);
        const run = text.slice(i, q < 0 ? n : q);
        this.take(run);
        this.lineNo += (run.split("\n").length as i64) - 1;
        if (q < 0) break;
        this.open = false;
        if (q + 1 >= n) this.pendingQuote = true;
        else if (text.charAt(q + 1) === '"') {
          this.field += '"';
          this.open = true;
          i = q + 2;
          continue;
        }
        i = q + 1;
        continue;
      }
      if (c === this.sep) {
        this.endField();
      } else if (c === "\r" || c === "\n") {
        out.push(this.endRecord());
        this.lineNo += 1;
        this.afterCr = c === "\r";
      } else if (this.quoted) {
        const expected =
          this.sep === "," ? "a comma" : JSON.stringify(this.sep);
        throw new CsvError(
          `line ${this.lineNo}: a quoted field is followed by ${JSON.stringify(c)} rather than ${expected} or a line break`,
        );
      } else if (c === '"') {
        if (this.field !== "")
          throw new CsvError(
            `line ${this.lineNo}: a quote inside an unquoted field; quote the whole field and double the quote`,
          );
        this.quoted = true;
        this.open = true;
        this.quoteLine = this.lineNo;
        this.started = true;
      } else {
        const end = runEnd(text, i, this.sep);
        this.take(text.slice(i, end));
        i = end;
        continue;
      }
      i += 1;
    }
    return out;
  }

  // The record one line completes, or null while a quoted field runs on to the next line.
  line(this: Mut<this>, text: string): string[] | null throws CsvError {
    let done = this.feed(text);
    if (this.open) {
      this.take("\n");
      this.lineNo += 1;
      return null;
    }
    for (const r of this.feed("\n")) done.push(r.clone());
    return done.length > 0 ? done[0]!.clone() : null;
  }

  // The last record, when the text ended without a line break; an open quote is an error.
  end(this: Mut<this>): string[] | null throws CsvError {
    if (this.badSep !== null) throw new CsvError(this.badSep!);
    if (this.open)
      throw new CsvError(
        `line ${this.quoteLine}: a quoted field is never closed`,
      );
    this.afterCr = false;
    this.pendingQuote = false;
    return this.started ? this.endRecord() : null;
  }

  private take(this: Mut<this>, s: string): void {
    this.field += s;
    this.started = true;
  }

  private endField(this: Mut<this>): void {
    this.record.push(this.field);
    this.field = "";
    this.quoted = false;
    this.started = true;
  }

  private endRecord(this: Mut<this>): string[] {
    this.record.push(this.field);
    this.field = "";
    this.quoted = false;
    this.started = false;
    const done = this.record.clone();
    this.record = [];
    return done;
  }
}

// Where a run of plain characters starting at i ends.
function runEnd(text: string, i: i64, sep: string): i64 {
  const n = text.length as i64;
  let j = i;
  while (j < n) {
    const c = text.charAt(j);
    if (c === sep || c === "\r" || c === "\n" || c === '"') break;
    j += 1;
  }
  return j;
}

// Every record of `text`. A line break at the very end adds no record.
export function parseRecords(
  text: string,
  options: CsvOptions = {},
): string[][] throws CsvError {
  let reader = new CsvReader(options);
  let out = reader.feed(text);
  const last = reader.end();
  if (last !== null) out.push(last!.clone());
  return out;
}

function formatFieldWith(field: string, sep: string): string {
  if (
    !field.includes(sep) &&
    !field.includes('"') &&
    !field.includes("\r") &&
    !field.includes("\n")
  )
    return field;
  return '"' + field.replaceAll('"', '""') + '"';
}

function formatRecordWith(fields: Ref<string[]>, sep: string): string {
  return fields.map((f) => formatFieldWith(f, sep)).join(sep);
}

// A field as RFC 4180 writes it: quoted, quotes doubled, when it holds the separator, a quote or a
// line break.
export function formatField(field: string, options: CsvOptions = {}): string {
  return formatFieldWith(field, checkedSeparator(options.separator ?? ","));
}

// One record as a line, without its line break.
export function formatRecord(
  fields: Ref<string[]>,
  options: CsvOptions = {},
): string {
  return formatRecordWith(fields, checkedSeparator(options.separator ?? ","));
}

// Records as CSV text, each ending in CRLF as RFC 4180 has it.
export function formatRecords(
  records: Ref<string[][]>,
  options: CsvOptions = {},
): string {
  const sep = checkedSeparator(options.separator ?? ",");
  let out = options.bom === true ? "\uFEFF" : "";
  for (const r of records) out += formatRecordWith(r, sep) + "\r\n";
  return out;
}

// A field of parseCsv<Row>()'s type as the checker gives it: its column, what it reads as
// ("string", "boolean", "integer" or "float"), whether it may be empty, and an integer's range.
type CsvSpec = {
  name: string;
  kind: string;
  optional: boolean;
  min: i64;
  max: i64;
};

// One row's cells, read by the index of the spec naming their column.
export class CsvCells {
  cells: string[];
  columns: i64[];

  constructor(cells: string[], columns: i64[]) {
    this.cells = cells;
    this.columns = columns;
  }

  // A column missing from the header reads as an empty cell.
  cell(i: usize): string {
    const c = this.columns[i]!;
    return c < 0 ? "" : this.cells[c as usize]!;
  }

  // A missing column is null; an empty cell is the empty string.
  text(i: usize): string | null {
    return this.columns[i]! < 0 ? null : this.cell(i);
  }

  integer(i: usize): i64 | null {
    const t = this.cell(i).trim();
    return /^[+-]?[0-9]+$/.test(t) ? parseInt(t) : null;
  }

  float(i: usize): f64 | null {
    const t = this.cell(i).trim();
    if (t === "") return null;
    const n = Number(t);
    return n === null || Number.isNaN(n!) ? null : n;
  }

  flag(i: usize): boolean | null {
    const lower = this.cell(i).trim().toLowerCase();
    if (lower === "true" || lower === "1" || lower === "yes" || lower === "on")
      return true;
    if (lower === "false" || lower === "0" || lower === "no" || lower === "off")
      return false;
    return null;
  }
}

// What's wrong with one row's cells, the first problem found, or null.
function cellProblem(specs: Ref<CsvSpec[]>, v: Ref<CsvCells>): string | null {
  let next: usize = 0;
  for (const s of specs) {
    const i = next++;
    const given = v.cell(i);
    if (given.trim() === "") {
      if (s.optional || s.kind === "string") continue;
      return `column '${s.name}' is empty`;
    }
    const shown = JSON.stringify(given);
    if (s.kind === "boolean" && v.flag(i) === null)
      return `column '${s.name}': expected true or false, got ${shown}`;
    if (s.kind === "float" && v.float(i) === null)
      return `column '${s.name}': expected a number, got ${shown}`;
    if (s.kind === "integer") {
      const n = v.integer(i);
      if (n === null || n! < s.min || n! > s.max)
        return `column '${s.name}': expected an integer from ${s.min} to ${s.max}, got ${shown}`;
    }
  }
  return null;
}

// What parseCsv<Row>(text, options?) is rewritten to: the header's columns matched to the specs by
// name, then each row checked and built. Blank lines are skipped.
function __parseCsv<R>(
  text: string,
  specs: CsvSpec[],
  build: (v: Ref<CsvCells>) => R,
  options: CsvOptions = {},
): R[] throws CsvError {
  const records = parseRecords(text, options);
  if (records.length === 0)
    throw new CsvError("the text has no header line naming its columns");
  const header = records[0]!.clone();
  let columns: i64[] = [];
  for (const s of specs) {
    const c = header.indexOf(s.name);
    if (c < 0 && !s.optional)
      throw new CsvError(`the header has no column '${s.name}'`);
    columns.push(c);
  }
  let out: R[] = [];
  let r = 0;
  for (const cells of records) {
    const row = r++;
    if (row === 0) continue;
    if (cells.length === 1 && cells[0]! === "") continue;
    if (cells.length !== header.length)
      throw new CsvError(
        `row ${row}: ${cells.length} fields, where the header has ${header.length}`,
      );
    const v = new CsvCells(cells.clone(), columns.clone());
    const problem = cellProblem(specs, v);
    if (problem !== null) throw new CsvError(`row ${row}: ${problem}`);
    out.push(build(v));
  }
  return out;
}

// Typed rows from CSV text whose first line names the columns. Each field of Row reads the column
// of its name: strings, booleans, numbers, and their Options, a missing column or an empty number
// being null and an empty string cell "". The checker rewrites each call, so this body never runs.
export function parseCsv<Row>(
  text: string,
  options?: CsvOptions,
): Row[] throws CsvError {
  assert(false, "parseCsv<Row>(text) is rewritten while compiling");
  while (true) {}
}

// What toCsv(rows, options?) is rewritten to for objects: the header, then each row's cells.
function __toCsv<R>(
  header: string[],
  rows: Ref<R[]>,
  cells: (r: Ref<R>) => string[],
  options: CsvOptions = {},
): string {
  const sep = checkedSeparator(options.separator ?? ",");
  let out =
    (options.bom === true ? "\uFEFF" : "") +
    formatRecordWith(header, sep) +
    "\r\n";
  for (const r of rows) out += formatRecordWith(cells(r), sep) + "\r\n";
  return out;
}

// CSV text of rows: objects or class instances, a header of their field names first, or records
// as string arrays, written as they are. The checker rewrites each call, so this body never runs.
export function toCsv<R>(rows: Ref<R[]>, options?: CsvOptions): string {
  assert(false, "toCsv(rows) is rewritten while compiling");
  while (true) {}
}
