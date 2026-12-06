// SQL checked while compiling: the tables a schema file's CREATE TABLE statements declare, and the
// queries std:query's `sql` templates write over them, in the part of SQL that std's Postgres and
// SQLite clients both read, and give back, the same way.
import { CompileError } from "./diag.fsh";
import type { Span } from "./parser.fsh";

// A column's type, as both clients give it back: an integer as an i64, a real as an f64, text as a
// string and a blob as bytes.
export type SqlType = "integer" | "real" | "text" | "blob";
// `defaulted`: an insert may leave the column out, as it has a default or numbers itself.
export type SqlColumn = { name: string; type: SqlType; nullable: boolean; defaulted: boolean };
export type SqlTable = { name: string; columns: SqlColumn[] };
// What a value has to be, and what in the query decided it, as in "compared with users.id".
export type SqlParam = { type: SqlType; nullable: boolean; why: string };
// What a query gives, a column per field of its rows and none when it gives no rows, and what each
// of its values has to be, in order.
export type QueryShape = { columns: SqlColumn[]; params: SqlParam[] };

// Words that end an expression or name a clause, so none is read as a table's or column's alias.
const KEYWORDS = ["select", "from", "where", "group", "by", "having", "order", "limit", "offset", "join", "left", "right", "full", "inner", "outer", "cross", "on", "as", "union", "intersect", "except", "returning", "set", "values", "and", "or", "not", "is", "null", "like", "in", "between", "asc", "desc", "nulls", "distinct", "insert", "update", "delete", "into", "default", "case", "when", "then", "else", "end", "true", "false", "with", "using"];

const INTEGER_TYPES = ["integer", "int", "bigint", "smallint", "tinyint", "mediumint", "int2", "int4", "int8", "serial", "bigserial", "smallserial", "serial2", "serial4", "serial8"];
const REAL_TYPES = ["real", "float", "float4", "float8", "double", "double precision"];
const TEXT_TYPES = ["text", "varchar", "char", "character", "character varying", "nvarchar", "nchar"];
const BLOB_TYPES = ["blob", "bytea"];
const FUNCTIONS = "count, min, max, lower, upper, length, abs and coalesce";

// A query's or a schema's tokens, side by side: each one's kind, its text (a word lowercased), the
// value it stands for when it is a parameter, and where it starts in its part's text.
// Kinds: "word", "name" (a quoted identifier), "number", "real", "string", "punct", "param", "end".
type Lexed = { kinds: string[]; texts: string[]; params: i64[]; offsets: i64[] };

function push(out: Mut<Lexed>, kind: string, text: string, param: i64, offset: i64): void {
  out.kinds.push(kind);
  out.texts.push(text);
  out.params.push(param);
  out.offsets.push(offset);
}

// The 1-based line `offset` is on in `text`.
function lineOf(text: string, offset: i64): i64 {
  let line: i64 = 1;
  for (let i: i64 = 0; i < offset && i < (text.length as i64); i++) if (text.charAt(i) === "\n") line++;
  return line;
}

function isDigit(c: string): boolean {
  return c >= "0" && c <= "9";
}

function isWordStart(c: string): boolean {
  return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c === "_";
}

// The tokens of `parts`, the texts around a template's values, with a parameter between each two.
// `file` names a schema being read, whose errors say the line; a query's errors point at `at`.
/** @throws {CompileError} */
function lex(parts: Ref<string[]>, at: Ref<Span>, file: string): Lexed {
  let out: Lexed = { kinds: [], texts: [], params: [], offsets: [] };
  for (let p: usize = 0; p < parts.length; p++) {
    if (p > 0) push(out, "param", "", (p - 1) as i64, 0);
    lexPart(parts[p]!, out, at, file);
  }
  push(out, "end", "", -1, 0);
  return out;
}

/** @throws {CompileError} */
function lexPart(text: string, out: Mut<Lexed>, at: Ref<Span>, file: string): void {
  const n = text.length as i64;
  let i: i64 = 0;
  while (i < n) {
    const c = text.charAt(i);
    if (c === " " || c === "\n" || c === "\t" || c === "\r") {
      i++;
    } else if (c === "-" && text.charAt(i + 1) === "-") {
      const nl = text.indexOf("\n", i);
      i = nl < 0 ? n : nl;
    } else if (c === "/" && text.charAt(i + 1) === "*") {
      const close = text.indexOf("*/", i + 2);
      if (close < 0) throw lexError("this comment isn't closed", text, i, at, file);
      i = close + 2;
    } else if (isWordStart(c)) {
      let j = i + 1;
      while (j < n && (isWordStart(text.charAt(j)) || isDigit(text.charAt(j)))) j++;
      push(out, "word", text.slice(i, j).toLowerCase(), -1, i);
      i = j;
    } else if (isDigit(c)) {
      let j = i;
      while (j < n && isDigit(text.charAt(j))) j++;
      let kind = "number";
      if (text.charAt(j) === "." && isDigit(text.charAt(j + 1))) {
        kind = "real";
        j++;
        while (j < n && isDigit(text.charAt(j))) j++;
      }
      push(out, kind, text.slice(i, j), -1, i);
      i = j;
    } else if (c === "'" || c === '"') {
      let j = i + 1;
      let value = "";
      for (;;) {
        if (j >= n) throw lexError(c === "'" ? "this string isn't closed before the template's next value; a value goes in as ${...}, not inside quotes" : "this quoted name isn't closed", text, i, at, file);
        if (text.charAt(j) === c && text.charAt(j + 1) === c) {
          value += c;
          j += 2;
        } else if (text.charAt(j) === c) {
          break;
        } else {
          value += text.charAt(j);
          j++;
        }
      }
      push(out, c === "'" ? "string" : "name", value, -1, i);
      i = j + 1;
    } else if (c === "$" || c === "?" || c === ":" || c === "@") {
      throw lexError(`'${c}' marks a parameter, and a sql template's values are its parameters: write the value as \${...}`, text, i, at, file);
    } else {
      const two = text.slice(i, i + 2);
      if (two === "<>" || two === "!=" || two === "<=" || two === ">=" || two === "||") {
        push(out, "punct", two, -1, i);
        i += 2;
      } else if ("(),.*=<>+-/%;".includes(c)) {
        push(out, "punct", c, -1, i);
        i++;
      } else throw lexError(`'${c}' isn't SQL a sql template checks`, text, i, at, file);
    }
  }
}

function lexError(why: string, text: string, offset: i64, at: Ref<Span>, file: string): CompileError {
  return new CompileError("E1109", file === "" ? why : `${file}:${lineOf(text, offset)}: ${why}`, at.start, at.end);
}

// An expression's type as the checker meets it: a column type, or "boolean" for a condition,
// "null" for NULL and "param" for a value whose type the expression around it decides. `name` is a
// bare column's name, which a select list gives the column; `what` names it in messages.
type Typed = { type: string; nullable: boolean; param: i64; name: string; what: string };

// A table a query reads, under the name the query calls it; `nullable` when a left join reads it.
type Source = { alias: string; table: string; nullable: boolean };

function typed(type: string, nullable: boolean): Typed {
  return { type, nullable, param: -1, name: "", what: "" };
}

function article(type: string): string {
  if (type === "integer") return "an integer";
  if (type === "real") return "a real";
  if (type === "text") return "text";
  if (type === "blob") return "a blob";
  if (type === "boolean") return "a condition";
  return "NULL";
}

function describe(t: Ref<Typed>): string {
  return t.what === "" ? article(t.type) : `${t.what}, ${article(t.type)}`;
}

// A type the checker has settled is a column's, as its SqlType.
function sqlType(type: string): SqlType {
  if (type === "real") return "real";
  if (type === "text") return "text";
  if (type === "blob") return "blob";
  return "integer";
}

function numeric(type: string): boolean {
  return type === "integer" || type === "real";
}

// Whether values of the two types compare, numbers with numbers and otherwise like with like.
function comparable(a: string, b: string): boolean {
  return a === b || (numeric(a) && numeric(b));
}

class Reader {
  lexed: Lexed;
  pos: usize = 0;
  at: Span;
  // A schema's file and text, whose errors say the line; empty for a query.
  file: string;
  schemaText: string;
  tables: SqlTable[];
  sources: Source[] = [];
  // What each value has to be, once the query says ("" until it does); and where each value is
  // written.
  found: string[] = [];
  nullables: boolean[] = [];
  whys: string[] = [];
  spans: Span[];
  // The names the select list gives its columns, which ORDER BY may name.
  outputs: string[] = [];

  constructor(lexed: Lexed, at: Span, file: string, text: string, tables: SqlTable[], spans: Span[]) {
    this.lexed = lexed;
    this.at = at;
    this.file = file;
    this.schemaText = text;
    this.tables = tables;
    this.spans = spans;
    for (let i: usize = 0; i < this.spans.length; i++) {
      this.found.push("");
      this.nullables.push(false);
      this.whys.push("");
    }
  }

  kind(this: Ref<this>): string {
    return this.lexed.kinds[this.pos]!;
  }

  word(this: Ref<this>, w: string): boolean {
    return this.lexed.kinds[this.pos]! === "word" && this.lexed.texts[this.pos]! === w;
  }

  wordAt(this: Ref<this>, offset: usize, w: string): boolean {
    const i = this.pos + offset;
    return i < this.lexed.kinds.length && this.lexed.kinds[i]! === "word" && this.lexed.texts[i]! === w;
  }

  punct(this: Ref<this>, p: string): boolean {
    return this.lexed.kinds[this.pos]! === "punct" && this.lexed.texts[this.pos]! === p;
  }

  eat(this: Mut<this>, w: string): boolean {
    if (!this.word(w)) return false;
    this.pos++;
    return true;
  }

  eatPunct(this: Mut<this>, p: string): boolean {
    if (!this.punct(p)) return false;
    this.pos++;
    return true;
  }

  /** @throws {CompileError} */
  expect(this: Mut<this>, w: string): void {
    if (!this.eat(w)) throw this.fail(`expected ${w.toUpperCase()}${this.near()}`);
  }

  /** @throws {CompileError} */
  expectPunct(this: Mut<this>, p: string): void {
    if (!this.eatPunct(p)) throw this.fail(`expected '${p}'${this.near()}`);
  }

  // What the reader is at, for a message.
  near(this: Ref<this>): string {
    const k = this.kind();
    if (k === "end") return " at the end";
    if (k === "param") return " before a value";
    if (k === "string") return ` before '${this.lexed.texts[this.pos]!}'`;
    return ` before '${this.lexed.texts[this.pos]!}'`;
  }

  fail(this: Ref<this>, why: string): CompileError {
    if (this.file === "") return new CompileError("E1109", why, this.at.start, this.at.end);
    return new CompileError("E1109", `${this.file}:${lineOf(this.schemaText, this.lexed.offsets[this.pos]!)}: ${why}`, this.at.start, this.at.end);
  }

  // An error about the value at `param`, where it is written.
  failAt(this: Ref<this>, param: i64, why: string): CompileError {
    const span: Ref<Span> = this.spans[param as usize]!;
    return new CompileError("E1109", why, span.start, span.end);
  }

  // A table's or column's name, or an alias.
  /** @throws {CompileError} */
  ident(this: Mut<this>, what: string): string {
    const k = this.kind();
    if (k === "name" || (k === "word" && !KEYWORDS.includes(this.lexed.texts[this.pos]!))) {
      const text = this.lexed.texts[this.pos]!;
      this.pos++;
      return text;
    }
    throw this.fail(`expected ${what}${this.near()}`);
  }

  // An alias written without AS: a name that isn't a keyword.
  /** @throws {CompileError} */
  alias(this: Mut<this>): string {
    if (this.eat("as")) return this.ident("a name after AS");
    const k = this.kind();
    if (k === "name" || (k === "word" && !KEYWORDS.includes(this.lexed.texts[this.pos]!))) return this.ident("a name");
    return "";
  }

  // Past the parentheses that start here, and what is in them.
  skipParens(this: Mut<this>): void {
    let depth: i64 = 0;
    for (;;) {
      if (this.kind() === "end") return;
      if (this.punct("(")) depth++;
      if (this.punct(")")) depth--;
      this.pos++;
      if (depth === 0) return;
    }
  }

  // The schema: each CREATE TABLE, anything else skipped to its end.
  /** @throws {CompileError} */
  schema(this: Mut<this>): void {
    while (this.kind() !== "end") {
      if (this.eatPunct(";")) continue;
      if (this.word("create") && this.wordAt(1, "table")) {
        this.pos += 2;
        this.createTable();
      } else {
        while (this.kind() !== "end" && !this.punct(";")) {
          if (this.punct("(")) this.skipParens();
          else this.pos++;
        }
      }
    }
  }

  /** @throws {CompileError} */
  createTable(this: Mut<this>): void {
    if (this.eat("if")) {
      this.expect("not");
      this.expect("exists");
    }
    let name = this.ident("a table's name");
    if (this.eatPunct(".")) name = this.ident("a table's name");
    for (const t of this.tables) if (t.name === name) throw this.fail(`the table '${name}' is created twice`);
    this.expectPunct("(");
    let columns: SqlColumn[] = [];
    let keys: string[] = [];
    for (;;) {
      if (this.word("primary") || this.word("unique") || this.word("foreign") || this.word("check") || this.word("constraint")) {
        for (const k of this.tableConstraint()) keys.push(k);
      } else {
        const c = this.column();
        for (const other of columns) if (other.name === c.name) throw this.fail(`the column '${c.name}' is in '${name}' twice`);
        columns.push(c);
      }
      if (this.eatPunct(")")) break;
      this.expectPunct(",");
    }
    for (let i: usize = 0; i < columns.length; i++) {
      if (keys.includes(columns[i]!.name)) columns[i]!.nullable = false;
    }
    if (columns.length === 0) throw this.fail(`the table '${name}' has no columns`);
    this.tables.push({ name, columns });
    while (this.kind() !== "end" && !this.punct(";")) this.pos++;
  }

  // A table's constraint, and the columns a PRIMARY KEY in it names, which can't be null.
  /** @throws {CompileError} */
  tableConstraint(this: Mut<this>): string[] {
    let keys: string[] = [];
    if (this.eat("constraint")) this.ident("the constraint's name");
    if (this.eat("primary")) {
      this.expect("key");
      this.expectPunct("(");
      for (;;) {
        keys.push(this.ident("a column's name"));
        if (!this.eat("asc")) this.eat("desc");
        if (this.eatPunct(")")) break;
        this.expectPunct(",");
      }
    }
    while (this.kind() !== "end" && !this.punct(",") && !this.punct(")")) {
      if (this.punct("(")) this.skipParens();
      else this.pos++;
    }
    return keys;
  }

  // A column: its name, its type's words and size, then its constraints up to the next ',' or the
  // table's ')'.
  /** @throws {CompileError} */
  column(this: Mut<this>): SqlColumn {
    const name = this.ident("a column's name");
    let words: string[] = [];
    while (this.kind() === "word" && !["not", "null", "primary", "unique", "default", "references", "check", "constraint", "collate", "generated"].includes(this.lexed.texts[this.pos]!)) {
      words.push(this.lexed.texts[this.pos]!);
      this.pos++;
    }
    if (this.punct("(")) this.skipParens();
    const written = words.join(" ");
    if (written === "") throw this.fail(`the column '${name}' has no type; give it INTEGER, REAL, TEXT or BLOB`);
    let type: SqlType = "integer";
    if (INTEGER_TYPES.includes(written)) type = "integer";
    else if (REAL_TYPES.includes(written)) type = "real";
    else if (TEXT_TYPES.includes(written)) type = "text";
    else if (BLOB_TYPES.includes(written)) type = "blob";
    else throw this.fail(`the column '${name}' is ${written.toUpperCase()}, which Postgres and SQLite don't give back the same way; a sql template checks INTEGER, REAL, TEXT and BLOB columns and their other names`);
    let notNull = false;
    let key = false;
    let defaulted = written.includes("serial");
    while (this.kind() !== "end" && !this.punct(",") && !this.punct(")")) {
      if (this.word("not") && this.wordAt(1, "null")) notNull = true;
      if (this.word("primary") && this.wordAt(1, "key")) key = true;
      if (this.word("default") || this.word("generated") || this.word("autoincrement")) defaulted = true;
      if (this.punct("(")) this.skipParens();
      else this.pos++;
    }
    // SQLite numbers an INTEGER PRIMARY KEY itself, as its rowid.
    if (key && type === "integer") defaulted = true;
    return { name, type, nullable: !notNull && !key, defaulted };
  }

  // The table `name` names, by its place in the schema.
  /** @throws {CompileError} */
  table(this: Ref<this>, name: string): usize {
    for (let i: usize = 0; i < this.tables.length; i++) if (this.tables[i]!.name === name) return i;
    let names: string[] = [];
    for (const t of this.tables) names.push(t.name);
    throw this.fail(`there's no table '${name}' in the schema; it has ${names.length === 0 ? "none" : names.join(", ")}`);
  }

  // The column `name` of the table at `table`, by its place in it.
  /** @throws {CompileError} */
  columnIn(this: Ref<this>, table: usize, name: string): usize {
    const t: Ref<SqlTable> = this.tables[table]!;
    for (let i: usize = 0; i < t.columns.length; i++) if (t.columns[i]!.name === name) return i;
    let names: string[] = [];
    for (const c of t.columns) names.push(c.name);
    throw this.fail(`the table '${t.name}' has no column '${name}'; it has ${names.join(", ")}`);
  }

  // A column of the table at `table`, read through a source that may make it nullable.
  columnTyped(this: Ref<this>, table: usize, column: usize, nullable: boolean, alias: string): Typed {
    const c: Ref<SqlColumn> = this.tables[table]!.columns[column]!;
    return { type: c.type, nullable: c.nullable || nullable, param: -1, name: c.name, what: `${alias}.${c.name}` };
  }

  // One SELECT, INSERT, UPDATE or DELETE, and what it gives.
  /** @throws {CompileError} */
  statement(this: Mut<this>): SqlColumn[] {
    let columns: SqlColumn[] = [];
    if (this.eat("select")) columns = this.select();
    else if (this.eat("insert")) columns = this.insert();
    else if (this.eat("update")) columns = this.update();
    else if (this.eat("delete")) columns = this.remove();
    else if (this.word("with")) throw this.fail("WITH isn't checked in a sql template yet");
    else throw this.fail(`a sql template is one SELECT, INSERT, UPDATE or DELETE statement${this.near()}`);
    if (this.word("union") || this.word("intersect") || this.word("except")) throw this.fail(`${this.lexed.texts[this.pos]!.toUpperCase()} isn't checked in a sql template yet`);
    this.eatPunct(";");
    if (this.kind() !== "end") throw this.fail(`unexpected ${this.near().slice(8)}; a sql template is one statement`);
    for (let i: usize = 0; i < this.found.length; i++) {
      if (this.found[i]! === "") throw this.failAt(i as i64, "the query doesn't say what this value's type is; compare it with a column, or insert or set it into one");
    }
    return columns;
  }

  /** @throws {CompileError} */
  select(this: Mut<this>): SqlColumn[] {
    if (!this.eat("distinct")) this.eat("all");
    const items = this.pos;
    // The select list names the tables FROM reads, so FROM is read first.
    let depth: i64 = 0;
    while (this.kind() !== "end" && !(depth === 0 && (this.word("from") || this.punct(";")))) {
      if (this.punct("(")) depth++;
      if (this.punct(")")) depth--;
      this.pos++;
    }
    const from = this.eat("from");
    if (from) this.from();
    const after = this.pos;
    this.pos = items;
    const columns = this.items();
    if (from && !this.word("from")) throw this.fail(`expected FROM${this.near()}`);
    this.pos = after;
    if (this.eat("where")) this.condition("WHERE");
    if (this.eat("group")) {
      this.expect("by");
      do {
        this.expr();
      } while (this.eatPunct(","));
    }
    if (this.eat("having")) this.condition("HAVING");
    if (this.eat("order")) {
      this.expect("by");
      do {
        const k = this.kind();
        if ((k === "word" || k === "name") && this.outputs.includes(this.lexed.texts[this.pos]!) && !this.isSourceColumn(this.lexed.texts[this.pos]!)) this.pos++;
        else this.expr();
        if (!this.eat("asc")) this.eat("desc");
        if (this.eat("nulls") && !this.eat("first")) this.expect("last");
      } while (this.eatPunct(","));
    }
    if (this.eat("limit")) this.count("LIMIT");
    if (this.eat("offset")) this.count("OFFSET");
    return columns;
  }

  isSourceColumn(this: Ref<this>, name: string): boolean {
    for (const s of this.sources) {
      for (const t of this.tables) {
        if (t.name !== s.table) continue;
        for (const c of t.columns) if (c.name === name) return true;
      }
    }
    return false;
  }

  // The tables FROM reads, joined.
  /** @throws {CompileError} */
  from(this: Mut<this>): void {
    this.source(false);
    for (;;) {
      if (this.eatPunct(",")) {
        this.source(false);
        continue;
      }
      if (this.word("right") || this.word("full")) throw this.fail(`${this.lexed.texts[this.pos]!.toUpperCase()} JOIN isn't checked in a sql template yet; write it as a LEFT JOIN`);
      if (this.eat("cross")) {
        this.expect("join");
        this.source(false);
        continue;
      }
      let left = false;
      if (this.eat("left")) {
        left = true;
        this.eat("outer");
        this.expect("join");
      } else if (this.eat("inner")) this.expect("join");
      else if (!this.eat("join")) return;
      this.source(left);
      if (this.word("using")) throw this.fail("JOIN ... USING isn't checked in a sql template yet; write ON");
      this.expect("on");
      this.condition("ON");
    }
  }

  /** @throws {CompileError} */
  source(this: Mut<this>, nullable: boolean): void {
    if (this.punct("(")) throw this.fail("a subquery in FROM isn't checked in a sql template yet");
    const name = this.ident("a table's name");
    const table = this.tables[this.table(name)]!.name;
    let alias = this.alias();
    if (alias === "") alias = name;
    for (const s of this.sources) if (s.alias === alias) throw this.fail(`the query names '${alias}' twice; give one an alias`);
    this.sources.push({ alias, table, nullable });
  }

  // A select list, or RETURNING's: each column's name and type.
  /** @throws {CompileError} */
  items(this: Mut<this>): SqlColumn[] {
    let out: SqlColumn[] = [];
    do {
      if (this.eatPunct("*")) {
        if (this.sources.length === 0) throw this.fail("'*' selects the columns of the tables FROM reads, and this query reads none");
        const count = this.sources.length;
        for (let s: usize = 0; s < count; s++) this.allOf(s, out);
      } else if ((this.kind() === "word" || this.kind() === "name") && this.lexed.kinds[this.pos + 1]! === "punct" && this.lexed.texts[this.pos + 1]! === "." && this.lexed.kinds[this.pos + 2]! === "punct" && this.lexed.texts[this.pos + 2]! === "*") {
        const alias = this.lexed.texts[this.pos]!;
        this.pos += 3;
        let matched: usize[] = [];
        for (let s: usize = 0; s < this.sources.length; s++) if (this.sources[s]!.alias === alias) matched.push(s);
        for (const s of matched) this.allOf(s, out);
        if (matched.length === 0) throw this.fail(`the query reads no table called '${alias}'`);
      } else {
        const t = this.expr();
        let name = this.alias();
        if (name === "") name = t.name;
        if (name === "") throw this.fail("name this column with AS, as in 'count(*) AS total': Postgres and SQLite name it differently");
        if (t.type === "param") throw this.failAt(t.param, `a value selected back has no column type; select a column or give the value to one`);
        if (t.type === "null") throw this.fail(`the column '${name}' is always NULL, so it has no type`);
        if (t.type === "boolean") throw this.fail(`the column '${name}' is a condition, which Postgres gives back as true or false and SQLite as 1 or 0`);
        out.push({ name, type: sqlType(t.type), nullable: t.nullable, defaulted: false });
        this.outputs.push(name);
      }
    } while (this.eatPunct(","));
    return out;
  }

  allOf(this: Mut<this>, source: usize, out: Mut<SqlColumn[]>): void {
    const s: Ref<Source> = this.sources[source]!;
    for (const t of this.tables) {
      if (t.name !== s.table) continue;
      for (const c of t.columns) {
        out.push({ name: c.name, type: c.type, nullable: c.nullable || s.nullable, defaulted: false });
        this.outputs.push(c.name);
      }
    }
  }

  // INSERT INTO t (columns) VALUES (...), ...: each value given to its column.
  /** @throws {CompileError} */
  insert(this: Mut<this>): SqlColumn[] {
    this.expect("into");
    const table = this.target();
    let names: string[] = [];
    if (this.eatPunct("(")) {
      for (;;) {
        const name = this.ident("a column's name");
        this.columnIn(table, name);
        if (names.includes(name)) throw this.fail(`the insert names the column '${name}' twice`);
        names.push(name);
        if (this.eatPunct(")")) break;
        this.expectPunct(",");
      }
    } else for (const c of this.tables[table]!.columns) names.push(c.name);
    for (const c of this.tables[table]!.columns) {
      if (!names.includes(c.name) && !c.nullable && !c.defaulted) throw this.fail(`the insert leaves out ${this.tables[table]!.name}.${c.name}, which is NOT NULL with no default`);
    }
    if (this.word("select")) throw this.fail("INSERT ... SELECT isn't checked in a sql template yet");
    this.expect("values");
    do {
      this.expectPunct("(");
      for (let i: usize = 0; i < names.length; i++) {
        if (i > 0 && !this.eatPunct(",")) throw this.fail(`the insert names ${names.length} columns and gives ${i} values`);
        this.assign(table, names[i]!);
      }
      if (this.punct(",")) throw this.fail(`the insert names ${names.length} columns and gives more values`);
      this.expectPunct(")");
    } while (this.eatPunct(","));
    if (this.word("on")) throw this.fail("ON CONFLICT isn't checked in a sql template yet");
    return this.returning();
  }

  // UPDATE t SET column = value, ... [WHERE ...].
  /** @throws {CompileError} */
  update(this: Mut<this>): SqlColumn[] {
    const table = this.target();
    this.expect("set");
    do {
      const name = this.ident("a column's name");
      this.columnIn(table, name);
      this.expectPunct("=");
      this.assign(table, name);
    } while (this.eatPunct(","));
    if (this.word("from")) throw this.fail("UPDATE ... FROM isn't checked in a sql template yet");
    if (this.eat("where")) this.condition("WHERE");
    return this.returning();
  }

  // DELETE FROM t [WHERE ...].
  /** @throws {CompileError} */
  remove(this: Mut<this>): SqlColumn[] {
    this.expect("from");
    this.target();
    if (this.eat("where")) this.condition("WHERE");
    return this.returning();
  }

  // The one table an insert, update or delete writes, which its expressions read.
  /** @throws {CompileError} */
  target(this: Mut<this>): usize {
    const name = this.ident("a table's name");
    const table = this.table(name);
    let alias = this.alias();
    if (alias === "") alias = name;
    this.sources.push({ alias, table: name, nullable: false });
    return table;
  }

  /** @throws {CompileError} */
  returning(this: Mut<this>): SqlColumn[] {
    if (!this.eat("returning")) return [];
    return this.items();
  }

  // A value written into a column, by an insert or SET.
  /** @throws {CompileError} */
  assign(this: Mut<this>, table: usize, name: string): void {
    if (this.eat("default")) return;
    const c = this.columnTyped(table, this.columnIn(table, name), false, this.tables[table]!.name);
    const nullable = this.tables[table]!.columns[this.columnIn(table, name)]!.nullable;
    const v = this.expr();
    if (v.type === "param") {
      this.give(v.param, c.type, nullable, `for ${c.what}`);
      return;
    }
    if (v.type === "null") {
      if (!nullable) throw this.fail(`${c.what} is NOT NULL, so it can't be given NULL`);
      return;
    }
    if (!comparable(v.type, c.type) || v.type === "boolean") throw this.fail(`${describe(c)} column, can't be given ${describe(v)}`);
  }

  // The type a value takes, from what the query does with it.
  /** @throws {CompileError} */
  give(this: Mut<this>, param: i64, type: string, nullable: boolean, why: string): void {
    if (type === "boolean") throw this.failAt(param, "this value would be true or false, which Postgres and SQLite store differently; compare it with a column instead");
    if (type === "null" || type === "param") throw this.failAt(param, "the query doesn't say what this value's type is; compare it with a column, or insert or set it into one");
    this.found[param as usize] = type;
    this.nullables[param as usize] = nullable;
    this.whys[param as usize] = why;
  }

  /** @throws {CompileError} */
  condition(this: Mut<this>, clause: string): void {
    const t = this.expr();
    this.boolean(t, clause);
  }

  /** @throws {CompileError} */
  boolean(this: Mut<this>, t: Ref<Typed>, what: string): void {
    if (t.type === "param") this.give(t.param, "boolean", false, what);
    if (t.type !== "boolean") throw this.fail(`${what} takes a condition, not ${describe(t)}`);
  }

  // LIMIT's or OFFSET's count.
  /** @throws {CompileError} */
  count(this: Mut<this>, clause: string): void {
    const t = this.additive();
    if (t.type === "param") this.give(t.param, "integer", false, `the ${clause} count`);
    else if (t.type !== "integer") throw this.fail(`${clause} takes an integer, not ${describe(t)}`);
  }

  /** @throws {CompileError} */
  expr(this: Mut<this>): Typed {
    let t = this.conjunction();
    while (this.eat("or")) {
      const r = this.conjunction();
      this.boolean(t, "OR");
      this.boolean(r, "OR");
      t = typed("boolean", t.nullable || r.nullable);
    }
    return t;
  }

  /** @throws {CompileError} */
  conjunction(this: Mut<this>): Typed {
    let t = this.negation();
    while (this.eat("and")) {
      const r = this.negation();
      this.boolean(t, "AND");
      this.boolean(r, "AND");
      t = typed("boolean", t.nullable || r.nullable);
    }
    return t;
  }

  /** @throws {CompileError} */
  negation(this: Mut<this>): Typed {
    if (this.eat("not")) {
      const t = this.negation();
      this.boolean(t, "NOT");
      return typed("boolean", t.nullable);
    }
    return this.comparison();
  }

  /** @throws {CompileError} */
  comparison(this: Mut<this>): Typed {
    const a = this.additive();
    for (const op of ["=", "<>", "!=", "<", "<=", ">", ">="]) {
      if (this.eatPunct(op)) {
        const b = this.additive();
        this.compare(a, b, `'${op}'`);
        return typed("boolean", a.nullable || b.nullable);
      }
    }
    if (this.eat("is")) {
      this.eat("not");
      this.expect("null");
      if (a.type === "param") throw this.failAt(a.param, "IS NULL on a value is known before the query runs; test the value in Fish");
      return typed("boolean", false);
    }
    const negated = this.word("not") && (this.wordAt(1, "like") || this.wordAt(1, "in") || this.wordAt(1, "between"));
    if (negated) this.pos++;
    if (this.eat("like")) {
      const b = this.additive();
      this.text(a, "LIKE");
      this.text(b, "LIKE");
      return typed("boolean", a.nullable || b.nullable);
    }
    if (this.eat("in")) {
      this.expectPunct("(");
      if (this.word("select")) throw this.fail("a subquery in IN isn't checked in a sql template yet");
      for (;;) {
        const b = this.additive();
        this.compare(a, b, "IN");
        if (this.eatPunct(")")) break;
        this.expectPunct(",");
      }
      return typed("boolean", a.nullable);
    }
    if (this.eat("between")) {
      const low = this.additive();
      this.expect("and");
      const high = this.additive();
      this.compare(a, low, "BETWEEN");
      this.compare(a, high, "BETWEEN");
      return typed("boolean", a.nullable);
    }
    if (negated) throw this.fail(`expected LIKE, IN or BETWEEN after NOT${this.near()}`);
    return a;
  }

  /** @throws {CompileError} */
  compare(this: Mut<this>, a: Ref<Typed>, b: Ref<Typed>, op: string): void {
    if (a.type === "param" && b.type === "param") throw this.failAt(a.param, `this value is compared with another value with ${op}, so neither says its type; compare one with a column`);
    if (a.type === "null" || b.type === "null") throw this.fail(`${op} with NULL is never true; write IS NULL or IS NOT NULL`);
    if (a.type === "param") this.give(a.param, b.type, false, `compared with ${b.what === "" ? article(b.type) : b.what}`);
    else if (b.type === "param") this.give(b.param, a.type, false, `compared with ${a.what === "" ? article(a.type) : a.what}`);
    else if (!comparable(a.type, b.type)) throw this.fail(`${describe(a)}, can't be compared with ${describe(b)}`);
  }

  /** @throws {CompileError} */
  text(this: Mut<this>, t: Ref<Typed>, op: string): void {
    if (t.type === "param") this.give(t.param, "text", false, op);
    else if (t.type !== "text") throw this.fail(`${op} takes text, not ${describe(t)}`);
  }

  /** @throws {CompileError} */
  additive(this: Mut<this>): Typed {
    let t = this.multiplicative();
    for (;;) {
      if (this.eatPunct("||")) {
        const r = this.multiplicative();
        this.text(t, "'||'");
        this.text(r, "'||'");
        t = typed("text", t.nullable || r.nullable);
      } else if (this.punct("+") || this.punct("-")) {
        const op = this.lexed.texts[this.pos]!;
        this.pos++;
        const r = this.multiplicative();
        t = this.arithmetic(t, r, op);
      } else return t;
    }
  }

  /** @throws {CompileError} */
  multiplicative(this: Mut<this>): Typed {
    let t = this.unary();
    while (this.punct("*") || this.punct("/") || this.punct("%")) {
      const op = this.lexed.texts[this.pos]!;
      this.pos++;
      const r = this.unary();
      t = this.arithmetic(t, r, op);
    }
    return t;
  }

  /** @throws {CompileError} */
  arithmetic(this: Mut<this>, a: Ref<Typed>, b: Ref<Typed>, op: string): Typed {
    if (a.type === "param" && b.type === "param") throw this.failAt(a.param, `both sides of '${op}' are values, so neither says its type`);
    if (a.type === "param") this.give(a.param, b.type, false, `with '${op}'`);
    if (b.type === "param") this.give(b.param, a.type, false, `with '${op}'`);
    const left = a.type === "param" ? b.type : a.type;
    const right = b.type === "param" ? a.type : b.type;
    if (!numeric(left)) throw this.fail(`'${op}' takes numbers, not ${a.type === "param" ? describe(b) : describe(a)}`);
    if (!numeric(right)) throw this.fail(`'${op}' takes numbers, not ${b.type === "param" ? describe(a) : describe(b)}`);
    return typed(left === "integer" && right === "integer" ? "integer" : "real", a.nullable || b.nullable);
  }

  /** @throws {CompileError} */
  unary(this: Mut<this>): Typed {
    if (this.eatPunct("-")) {
      const t = this.unary();
      if (t.type === "param") throw this.failAt(t.param, "negate the value in Fish; '-' on a value doesn't say its type");
      if (!numeric(t.type)) throw this.fail(`'-' takes a number, not ${describe(t)}`);
      return typed(t.type, t.nullable);
    }
    return this.primary();
  }

  /** @throws {CompileError} */
  primary(this: Mut<this>): Typed {
    const k = this.kind();
    if (k === "param") {
      const param = this.lexed.params[this.pos]!;
      this.pos++;
      return { type: "param", nullable: false, param, name: "", what: "" };
    }
    if (k === "number" || k === "real" || k === "string") {
      this.pos++;
      return typed(k === "number" ? "integer" : k === "real" ? "real" : "text", false);
    }
    if (this.eat("null")) return typed("null", true);
    if (this.eat("true") || this.eat("false")) return typed("boolean", false);
    if (this.eatPunct("(")) {
      if (this.word("select")) throw this.fail("a subquery isn't checked in a sql template yet");
      const t = this.expr();
      this.expectPunct(")");
      return { type: t.type, nullable: t.nullable, param: t.param, name: "", what: t.what };
    }
    if (this.word("case")) throw this.fail("CASE isn't checked in a sql template yet");
    if (this.word("exists")) throw this.fail("EXISTS isn't checked in a sql template yet");
    if (this.word("cast")) throw this.fail("CAST isn't checked in a sql template yet");
    if (k === "word" && this.lexed.kinds[this.pos + 1]! === "punct" && this.lexed.texts[this.pos + 1]! === "(") {
      const name = this.lexed.texts[this.pos]!;
      this.pos += 2;
      return this.call(name);
    }
    if (k === "word" || k === "name") {
      const first = this.ident("a column");
      return this.reference(first);
    }
    throw this.fail(`expected a value${this.near()}`);
  }

  // A column, as `name` or `table.name`.
  /** @throws {CompileError} */
  reference(this: Mut<this>, first: string): Typed {
    if (this.eatPunct(".")) {
      const name = this.ident("a column's name");
      for (const s of this.sources) {
        if (s.alias !== first) continue;
        const table = this.table(s.table);
        return this.columnTyped(table, this.columnIn(table, name), s.nullable, s.alias);
      }
      throw this.fail(`the query reads no table called '${first}'`);
    }
    let found: Typed[] = [];
    let readers: string[] = [];
    for (const s of this.sources) {
      const table = this.table(s.table);
      const t: Ref<SqlTable> = this.tables[table]!;
      for (let c: usize = 0; c < t.columns.length; c++) {
        if (t.columns[c]!.name !== first) continue;
        found.push(this.columnTyped(table, c, s.nullable, s.alias));
        readers.push(s.alias);
      }
    }
    if (found.length === 1) return found.pop()!;
    if (found.length > 1) throw this.fail(`'${first}' is a column of ${readers.join(" and ")}; write which, as in ${readers[0]!}.${first}`);
    let tables: string[] = [];
    for (const s of this.sources) tables.push(s.table);
    throw this.fail(tables.length === 0 ? `there's no column '${first}': the query reads no table` : `there's no column '${first}' in ${tables.join(" or ")}`);
  }

  // A function the two databases share, after its '('.
  /** @throws {CompileError} */
  call(this: Mut<this>, name: string): Typed {
    if (name === "count") {
      if (!this.eatPunct("*")) {
        this.eat("distinct");
        const t = this.expr();
        if (t.type === "param") throw this.failAt(t.param, "count() of a value doesn't say its type; count a column");
      }
      this.expectPunct(")");
      return typed("integer", false);
    }
    let args: Typed[] = [];
    if (!this.eatPunct(")")) {
      for (;;) {
        args.push(this.expr());
        if (this.eatPunct(")")) break;
        this.expectPunct(",");
      }
    }
    if (name === "coalesce") return this.coalesce(args);
    if (!["min", "max", "lower", "upper", "length", "abs"].includes(name)) throw this.fail(`${name}() isn't a function a sql template checks; it knows ${FUNCTIONS}`);
    if (args.length !== 1) throw this.fail(`${name}() takes one value`);
    const a = args.pop()!;
    if (name === "lower" || name === "upper" || name === "length") {
      this.text(a, `${name}()`);
      return typed(name === "length" ? "integer" : "text", a.nullable);
    }
    if (a.type === "param") throw this.failAt(a.param, `${name}() of a value doesn't say its type; give it a column`);
    if (name === "abs") {
      if (!numeric(a.type)) throw this.fail(`abs() takes a number, not ${describe(a)}`);
      return typed(a.type, a.nullable);
    }
    if (a.type === "boolean" || a.type === "null") throw this.fail(`${name}() takes a column's value, not ${describe(a)}`);
    return typed(a.type, true);
  }

  // coalesce(a, b, ...): the first value that isn't NULL, null only when every one may be.
  /** @throws {CompileError} */
  coalesce(this: Mut<this>, args: Ref<Typed[]>): Typed {
    if (args.length < 2) throw this.fail("coalesce() takes two values or more");
    let type = "";
    let what = "";
    for (const a of args) {
      if (type === "" && a.type !== "param" && a.type !== "null") {
        type = a.type;
        what = a.what;
      }
    }
    if (type === "" || type === "boolean") throw this.fail("coalesce() needs a column among its values, to say their type");
    let nullable = true;
    for (const a of args) {
      if (a.type === "param") this.give(a.param, type, false, `in coalesce() with ${what === "" ? article(type) : what}`);
      else if (a.type !== "null" && !comparable(a.type, type)) throw this.fail(`coalesce() takes values of one type, not ${article(type)} and ${describe(a)}`);
      if (a.type === "param" || !a.nullable) nullable = false;
    }
    return typed(type, nullable);
  }
}

// The tables a schema's CREATE TABLE statements declare. `file` names it in errors, which point at
// `at`, the query that needed it.
/** @throws {CompileError} */
export function parseSchema(text: string, file: string, at: Ref<Span>): SqlTable[] {
  const parts = [text];
  const lexed = lex(parts, at, file);
  let r = new Reader(lexed, { start: at.start, end: at.end }, file, text, [], []);
  r.schema();
  return r.tables;
}

// What the query `parts` write, the texts around its values, gives and takes over `tables`. Errors
// point at `at`, the template, or at a value's span in `spans`, one per value.
/** @throws {CompileError} */
export function checkQuery(tables: SqlTable[], parts: Ref<string[]>, at: Ref<Span>, spans: Span[]): QueryShape {
  const lexed = lex(parts, at, "");
  let r = new Reader(lexed, { start: at.start, end: at.end }, "", "", tables, spans);
  const columns = r.statement();
  let params: SqlParam[] = [];
  for (let i: usize = 0; i < r.found.length; i++) params.push({ type: sqlType(r.found[i]!), nullable: r.nullables[i]!, why: r.whys[i]! });
  return { columns, params };
}
