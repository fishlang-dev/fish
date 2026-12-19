// SQL checked while compiling: the tables a schema file's CREATE TABLE statements declare, and the
// queries std:query's `sql` templates write over them, in the part of SQL that std's Postgres and
// SQLite clients both read, and give back, the same way.
import { catalogued, CompileError } from "./diag.fsh";
import { message } from "./messages.fsh";
import type { Span } from "./parser.fsh";

// A column's type, as both clients give it back: an integer as an i64, a real as an f64, text as a
// string and a blob as bytes.
export type SqlType = "integer" | "real" | "text" | "blob";
// `defaulted`: an insert may leave the column out, as it has a default or numbers itself.
export type SqlColumn = {
  name: string;
  type: SqlType;
  nullable: boolean;
  defaulted: boolean;
};
export type SqlTable = { name: string; columns: SqlColumn[] };
// What a value has to be, and what in the query decided it, as in "compared with users.id".
export type SqlParam = { type: SqlType; nullable: boolean; why: string };
// What a query gives, a column per field of its rows and none when it gives no rows, and what each
// of its values has to be, in order.
export type QueryShape = { columns: SqlColumn[]; params: SqlParam[] };

// Words that end an expression or name a clause, so none is read as a table's or column's alias.
const KEYWORDS = [
  "select",
  "from",
  "where",
  "group",
  "by",
  "having",
  "order",
  "limit",
  "offset",
  "join",
  "left",
  "right",
  "full",
  "inner",
  "outer",
  "cross",
  "on",
  "as",
  "union",
  "intersect",
  "except",
  "returning",
  "set",
  "values",
  "and",
  "or",
  "not",
  "is",
  "null",
  "like",
  "in",
  "between",
  "asc",
  "desc",
  "nulls",
  "distinct",
  "insert",
  "update",
  "delete",
  "into",
  "default",
  "case",
  "when",
  "then",
  "else",
  "end",
  "true",
  "false",
  "with",
  "using",
];

const INTEGER_TYPES = [
  "integer",
  "int",
  "bigint",
  "smallint",
  "tinyint",
  "mediumint",
  "int2",
  "int4",
  "int8",
  "serial",
  "bigserial",
  "smallserial",
  "serial2",
  "serial4",
  "serial8",
];
const REAL_TYPES = [
  "real",
  "float",
  "float4",
  "float8",
  "double",
  "double precision",
];
const TEXT_TYPES = [
  "text",
  "varchar",
  "char",
  "character",
  "character varying",
  "nvarchar",
  "nchar",
];
const BLOB_TYPES = ["blob", "bytea"];

// A query's or a schema's tokens, side by side: each one's kind, its text (a word lowercased), the
// value it stands for when it is a parameter, and where it starts in its part's text.
// Kinds: "word", "name" (a quoted identifier), "number", "real", "string", "punct", "param", "end".
type Lexed = {
  kinds: string[];
  texts: string[];
  params: i64[];
  offsets: i64[];
};

function push(
  out: Mut<Lexed>,
  kind: string,
  text: string,
  param: i64,
  offset: i64,
): void {
  out.kinds.push(kind);
  out.texts.push(text);
  out.params.push(param);
  out.offsets.push(offset);
}

// The 1-based line `offset` is on in `text`.
function lineOf(text: string, offset: i64): i64 {
  let line: i64 = 1;
  for (let i: i64 = 0; i < offset && i < (text.length as i64); i++)
    if (text.charAt(i) === "\n") line++;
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
function lexPart(
  text: string,
  out: Mut<Lexed>,
  at: Ref<Span>,
  file: string,
): void {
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
      if (close < 0)
        throw lexError("sql.unclosedComment", [], text, i, at, file);
      i = close + 2;
    } else if (isWordStart(c)) {
      let j = i + 1;
      while (j < n && (isWordStart(text.charAt(j)) || isDigit(text.charAt(j))))
        j++;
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
        if (j >= n)
          throw lexError(
            c === "'" ? "sql.unclosedString" : "sql.unclosedName",
            [],
            text,
            i,
            at,
            file,
          );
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
      throw lexError("sql.paramMarker", [c], text, i, at, file);
    } else {
      const two = text.slice(i, i + 2);
      if (
        two === "<>" ||
        two === "!=" ||
        two === "<=" ||
        two === ">=" ||
        two === "||"
      ) {
        push(out, "punct", two, -1, i);
        i += 2;
      } else if ("(),.*=<>+-/%;".includes(c)) {
        push(out, "punct", c, -1, i);
        i++;
      } else throw lexError("sql.notSql", [c], text, i, at, file);
    }
  }
}

// The message `key` with `args`; in a schema, its `Schema` form, saying the file and line first.
function lexError(
  key: string,
  args: string[],
  text: string,
  offset: i64,
  at: Ref<Span>,
  file: string,
): CompileError {
  if (file === "") return catalogued("E1109", key, args, at.start, at.end);
  return catalogued(
    "E1109",
    `${key}Schema`,
    [file, `${lineOf(text, offset)}`, ...args],
    at.start,
    at.end,
  );
}

// An expression's type as the checker meets it: a column type, or "boolean" for a condition,
// "null" for NULL and "param" for a value whose type the expression around it decides. `name` is a
// bare column's name, which a select list gives the column; `what` names it in messages.
type Typed = {
  type: string;
  nullable: boolean;
  param: i64;
  name: string;
  what: string;
};

// A table a query reads, under the name the query calls it; `nullable` when a left join reads it.
type Source = { alias: string; table: string; nullable: boolean };

function typed(type: string, nullable: boolean): Typed {
  return { type, nullable, param: -1, name: "", what: "" };
}

// The catalog's name for a type, as `Integer` in `sql.typeInteger` and `sql.columnInteger`.
function typeKey(type: string): string {
  if (type === "integer") return "Integer";
  if (type === "real") return "Real";
  if (type === "text") return "Text";
  if (type === "blob") return "Blob";
  if (type === "boolean") return "Condition";
  return "Null";
}

function article(type: string): string {
  return message(`sql.type${typeKey(type)}`, []);
}

// A value as a message names it: its type, after the column it is when it is one.
function describe(t: Ref<Typed>): string {
  return t.what === ""
    ? article(t.type)
    : message(`sql.column${typeKey(t.type)}`, [t.what]);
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

  constructor(
    lexed: Lexed,
    at: Span,
    file: string,
    text: string,
    tables: SqlTable[],
    spans: Span[],
  ) {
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
    return (
      this.lexed.kinds[this.pos]! === "word" &&
      this.lexed.texts[this.pos]! === w
    );
  }

  wordAt(this: Ref<this>, offset: usize, w: string): boolean {
    const i = this.pos + offset;
    return (
      i < this.lexed.kinds.length &&
      this.lexed.kinds[i]! === "word" &&
      this.lexed.texts[i]! === w
    );
  }

  punct(this: Ref<this>, p: string): boolean {
    return (
      this.lexed.kinds[this.pos]! === "punct" &&
      this.lexed.texts[this.pos]! === p
    );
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
    if (!this.eat(w)) throw this.near("sql.expectedWord", [w.toUpperCase()]);
  }

  /** @throws {CompileError} */
  expectPunct(this: Mut<this>, p: string): void {
    if (!this.eatPunct(p)) throw this.near("sql.expectedPunct", [p]);
  }

  // The message `stem` says where the reader is: its `End` form at the end, its `Value` form
  // before a value, or its `Token` form before a token, given the token's text last.
  near(this: Ref<this>, stem: string, args: string[]): CompileError {
    const k = this.kind();
    if (k === "end") return this.fail(`${stem}End`, args);
    if (k === "param") return this.fail(`${stem}Value`, args);
    return this.fail(`${stem}Token`, [...args, this.lexed.texts[this.pos]!]);
  }

  // The message `key` with `args`; in a schema, its `Schema` form, saying the file and line first.
  fail(this: Ref<this>, key: string, args: string[]): CompileError {
    if (this.file === "")
      return catalogued("E1109", key, args, this.at.start, this.at.end);
    return catalogued(
      "E1109",
      `${key}Schema`,
      [
        this.file,
        `${lineOf(this.schemaText, this.lexed.offsets[this.pos]!)}`,
        ...args,
      ],
      this.at.start,
      this.at.end,
    );
  }

  // An error about the value at `param`, where it is written.
  failAt(
    this: Ref<this>,
    param: i64,
    key: string,
    args: string[],
  ): CompileError {
    const span: Ref<Span> = this.spans[param as usize]!;
    return catalogued("E1109", key, args, span.start, span.end);
  }

  // A table's or column's name, or an alias; `what` names it in `sql.expected<what>`'s messages.
  /** @throws {CompileError} */
  ident(this: Mut<this>, what: string): string {
    const k = this.kind();
    if (
      k === "name" ||
      (k === "word" && !KEYWORDS.includes(this.lexed.texts[this.pos]!))
    ) {
      const text = this.lexed.texts[this.pos]!;
      this.pos++;
      return text;
    }
    throw this.near(`sql.expected${what}`, []);
  }

  // An alias written without AS: a name that isn't a keyword.
  /** @throws {CompileError} */
  alias(this: Mut<this>): string {
    if (this.eat("as")) return this.ident("NameAfterAs");
    const k = this.kind();
    if (
      k === "name" ||
      (k === "word" && !KEYWORDS.includes(this.lexed.texts[this.pos]!))
    )
      return this.ident("Name");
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
    let name = this.ident("TableName");
    if (this.eatPunct(".")) name = this.ident("TableName");
    for (const t of this.tables)
      if (t.name === name) throw this.fail("sql.tableTwice", [name]);
    this.expectPunct("(");
    let columns: SqlColumn[] = [];
    let keys: string[] = [];
    for (;;) {
      if (
        this.word("primary") ||
        this.word("unique") ||
        this.word("foreign") ||
        this.word("check") ||
        this.word("constraint")
      ) {
        for (const k of this.tableConstraint()) keys.push(k);
      } else {
        const c = this.column();
        for (const other of columns)
          if (other.name === c.name)
            throw this.fail("sql.columnTwice", [c.name, name]);
        columns.push(c);
      }
      if (this.eatPunct(")")) break;
      this.expectPunct(",");
    }
    for (let i: usize = 0; i < columns.length; i++) {
      if (keys.includes(columns[i]!.name)) columns[i]!.nullable = false;
    }
    if (columns.length === 0) throw this.fail("sql.noColumns", [name]);
    this.tables.push({ name, columns });
    while (this.kind() !== "end" && !this.punct(";")) this.pos++;
  }

  // A table's constraint, and the columns a PRIMARY KEY in it names, which can't be null.
  /** @throws {CompileError} */
  tableConstraint(this: Mut<this>): string[] {
    let keys: string[] = [];
    if (this.eat("constraint")) this.ident("ConstraintName");
    if (this.eat("primary")) {
      this.expect("key");
      this.expectPunct("(");
      for (;;) {
        keys.push(this.ident("ColumnName"));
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
    const name = this.ident("ColumnName");
    let words: string[] = [];
    while (
      this.kind() === "word" &&
      ![
        "not",
        "null",
        "primary",
        "unique",
        "default",
        "references",
        "check",
        "constraint",
        "collate",
        "generated",
      ].includes(this.lexed.texts[this.pos]!)
    ) {
      words.push(this.lexed.texts[this.pos]!);
      this.pos++;
    }
    if (this.punct("(")) this.skipParens();
    const written = words.join(" ");
    if (written === "") throw this.fail("sql.untypedColumn", [name]);
    let type: SqlType = "integer";
    if (INTEGER_TYPES.includes(written)) type = "integer";
    else if (REAL_TYPES.includes(written)) type = "real";
    else if (TEXT_TYPES.includes(written)) type = "text";
    else if (BLOB_TYPES.includes(written)) type = "blob";
    else throw this.fail("sql.columnType", [name, written.toUpperCase()]);
    let notNull = false;
    let key = false;
    let defaulted = written.includes("serial");
    while (this.kind() !== "end" && !this.punct(",") && !this.punct(")")) {
      if (this.word("not") && this.wordAt(1, "null")) notNull = true;
      if (this.word("primary") && this.wordAt(1, "key")) key = true;
      if (
        this.word("default") ||
        this.word("generated") ||
        this.word("autoincrement")
      )
        defaulted = true;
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
    for (let i: usize = 0; i < this.tables.length; i++)
      if (this.tables[i]!.name === name) return i;
    let names: string[] = [];
    for (const t of this.tables) names.push(t.name);
    throw names.length === 0
      ? this.fail("sql.noTableNone", [name])
      : this.fail("sql.noTable", [name, names.join(", ")]);
  }

  // The column `name` of the table at `table`, by its place in it.
  /** @throws {CompileError} */
  columnIn(this: Ref<this>, table: usize, name: string): usize {
    const t: Ref<SqlTable> = this.tables[table]!;
    for (let i: usize = 0; i < t.columns.length; i++)
      if (t.columns[i]!.name === name) return i;
    let names: string[] = [];
    for (const c of t.columns) names.push(c.name);
    throw this.fail("sql.noColumnIn", [t.name, name, names.join(", ")]);
  }

  // A column of the table at `table`, read through a source that may make it nullable.
  columnTyped(
    this: Ref<this>,
    table: usize,
    column: usize,
    nullable: boolean,
    alias: string,
  ): Typed {
    const c: Ref<SqlColumn> = this.tables[table]!.columns[column]!;
    return {
      type: c.type,
      nullable: c.nullable || nullable,
      param: -1,
      name: c.name,
      what: `${alias}.${c.name}`,
    };
  }

  // One SELECT, INSERT, UPDATE or DELETE, and what it gives.
  /** @throws {CompileError} */
  statement(this: Mut<this>): SqlColumn[] {
    let columns: SqlColumn[] = [];
    if (this.eat("select")) columns = this.select();
    else if (this.eat("insert")) columns = this.insert();
    else if (this.eat("update")) columns = this.update();
    else if (this.eat("delete")) columns = this.remove();
    else if (this.word("with")) throw this.fail("sql.unchecked", ["WITH"]);
    else throw this.near("sql.oneStatement", []);
    if (this.word("union") || this.word("intersect") || this.word("except"))
      throw this.fail("sql.unchecked", [
        this.lexed.texts[this.pos]!.toUpperCase(),
      ]);
    this.eatPunct(";");
    if (this.kind() !== "end") throw this.near("sql.unexpected", []);
    for (let i: usize = 0; i < this.found.length; i++) {
      if (this.found[i]! === "")
        throw this.failAt(i as i64, "sql.untypedValue", []);
    }
    return columns;
  }

  /** @throws {CompileError} */
  select(this: Mut<this>): SqlColumn[] {
    if (!this.eat("distinct")) this.eat("all");
    const items = this.pos;
    // The select list names the tables FROM reads, so FROM is read first.
    let depth: i64 = 0;
    while (
      this.kind() !== "end" &&
      !(depth === 0 && (this.word("from") || this.punct(";")))
    ) {
      if (this.punct("(")) depth++;
      if (this.punct(")")) depth--;
      this.pos++;
    }
    const from = this.eat("from");
    if (from) this.from();
    const after = this.pos;
    this.pos = items;
    const columns = this.items();
    if (from && !this.word("from"))
      throw this.near("sql.expectedWord", ["FROM"]);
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
        if (
          (k === "word" || k === "name") &&
          this.outputs.includes(this.lexed.texts[this.pos]!) &&
          !this.isSourceColumn(this.lexed.texts[this.pos]!)
        )
          this.pos++;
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
      if (this.word("right") || this.word("full"))
        throw this.fail("sql.rightJoin", [
          this.lexed.texts[this.pos]!.toUpperCase(),
        ]);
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
      if (this.word("using")) throw this.fail("sql.joinUsing", []);
      this.expect("on");
      this.condition("ON");
    }
  }

  /** @throws {CompileError} */
  source(this: Mut<this>, nullable: boolean): void {
    if (this.punct("(")) throw this.fail("sql.fromSubquery", []);
    const name = this.ident("TableName");
    const table = this.tables[this.table(name)]!.name;
    let alias = this.alias();
    if (alias === "") alias = name;
    for (const s of this.sources)
      if (s.alias === alias) throw this.fail("sql.aliasTwice", [alias]);
    this.sources.push({ alias, table, nullable });
  }

  // A select list, or RETURNING's: each column's name and type.
  /** @throws {CompileError} */
  items(this: Mut<this>): SqlColumn[] {
    let out: SqlColumn[] = [];
    do {
      if (this.eatPunct("*")) {
        if (this.sources.length === 0) throw this.fail("sql.starNoTables", []);
        const count = this.sources.length;
        for (let s: usize = 0; s < count; s++) this.allOf(s, out);
      } else if (
        (this.kind() === "word" || this.kind() === "name") &&
        this.lexed.kinds[this.pos + 1]! === "punct" &&
        this.lexed.texts[this.pos + 1]! === "." &&
        this.lexed.kinds[this.pos + 2]! === "punct" &&
        this.lexed.texts[this.pos + 2]! === "*"
      ) {
        const alias = this.lexed.texts[this.pos]!;
        this.pos += 3;
        let matched: usize[] = [];
        for (let s: usize = 0; s < this.sources.length; s++)
          if (this.sources[s]!.alias === alias) matched.push(s);
        for (const s of matched) this.allOf(s, out);
        if (matched.length === 0) throw this.fail("sql.noTableCalled", [alias]);
      } else {
        const t = this.expr();
        let name = this.alias();
        if (name === "") name = t.name;
        if (name === "") throw this.fail("sql.nameColumn", []);
        if (t.type === "param")
          throw this.failAt(t.param, "sql.selectedValue", []);
        if (t.type === "null") throw this.fail("sql.alwaysNull", [name]);
        if (t.type === "boolean")
          throw this.fail("sql.conditionColumn", [name]);
        out.push({
          name,
          type: sqlType(t.type),
          nullable: t.nullable,
          defaulted: false,
        });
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
        out.push({
          name: c.name,
          type: c.type,
          nullable: c.nullable || s.nullable,
          defaulted: false,
        });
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
        const name = this.ident("ColumnName");
        this.columnIn(table, name);
        if (names.includes(name)) throw this.fail("sql.insertTwice", [name]);
        names.push(name);
        if (this.eatPunct(")")) break;
        this.expectPunct(",");
      }
    } else for (const c of this.tables[table]!.columns) names.push(c.name);
    for (const c of this.tables[table]!.columns) {
      if (!names.includes(c.name) && !c.nullable && !c.defaulted)
        throw this.fail("sql.insertLeavesOut", [
          this.tables[table]!.name,
          c.name,
        ]);
    }
    if (this.word("select"))
      throw this.fail("sql.unchecked", ["INSERT ... SELECT"]);
    this.expect("values");
    do {
      this.expectPunct("(");
      for (let i: usize = 0; i < names.length; i++) {
        if (i > 0 && !this.eatPunct(","))
          throw this.fail("sql.insertFewer", [`${names.length}`, `${i}`]);
        this.assign(table, names[i]!);
      }
      if (this.punct(","))
        throw this.fail("sql.insertMore", [`${names.length}`]);
      this.expectPunct(")");
    } while (this.eatPunct(","));
    if (this.word("on")) throw this.fail("sql.unchecked", ["ON CONFLICT"]);
    return this.returning();
  }

  // UPDATE t SET column = value, ... [WHERE ...].
  /** @throws {CompileError} */
  update(this: Mut<this>): SqlColumn[] {
    const table = this.target();
    this.expect("set");
    do {
      const name = this.ident("ColumnName");
      this.columnIn(table, name);
      this.expectPunct("=");
      this.assign(table, name);
    } while (this.eatPunct(","));
    if (this.word("from"))
      throw this.fail("sql.unchecked", ["UPDATE ... FROM"]);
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
    const name = this.ident("TableName");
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
    const c = this.columnTyped(
      table,
      this.columnIn(table, name),
      false,
      this.tables[table]!.name,
    );
    const nullable =
      this.tables[table]!.columns[this.columnIn(table, name)]!.nullable;
    const v = this.expr();
    if (v.type === "param") {
      this.give(v.param, c.type, nullable, message("sql.whyFor", [c.what]));
      return;
    }
    if (v.type === "null") {
      if (!nullable) throw this.fail("sql.notNullGivenNull", [c.what]);
      return;
    }
    if (!comparable(v.type, c.type) || v.type === "boolean")
      throw this.fail("sql.cantBeGiven", [describe(c), describe(v)]);
  }

  // The type a value takes, from what the query does with it.
  /** @throws {CompileError} */
  give(
    this: Mut<this>,
    param: i64,
    type: string,
    nullable: boolean,
    why: string,
  ): void {
    if (type === "boolean") throw this.failAt(param, "sql.booleanValue", []);
    if (type === "null" || type === "param")
      throw this.failAt(param, "sql.untypedValue", []);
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
    if (t.type !== "boolean")
      throw this.fail("sql.takesCondition", [what, describe(t)]);
  }

  // LIMIT's or OFFSET's count.
  /** @throws {CompileError} */
  count(this: Mut<this>, clause: string): void {
    const t = this.additive();
    if (t.type === "param")
      this.give(t.param, "integer", false, message("sql.whyCount", [clause]));
    else if (t.type !== "integer")
      throw this.fail("sql.takesInteger", [clause, describe(t)]);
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
      if (a.type === "param") throw this.failAt(a.param, "sql.isNullValue", []);
      return typed("boolean", false);
    }
    const negated =
      this.word("not") &&
      (this.wordAt(1, "like") ||
        this.wordAt(1, "in") ||
        this.wordAt(1, "between"));
    if (negated) this.pos++;
    if (this.eat("like")) {
      const b = this.additive();
      this.text(a, "LIKE");
      this.text(b, "LIKE");
      return typed("boolean", a.nullable || b.nullable);
    }
    if (this.eat("in")) {
      this.expectPunct("(");
      if (this.word("select")) throw this.fail("sql.inSubquery", []);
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
    if (negated) throw this.near("sql.afterNot", []);
    return a;
  }

  /** @throws {CompileError} */
  compare(this: Mut<this>, a: Ref<Typed>, b: Ref<Typed>, op: string): void {
    if (a.type === "param" && b.type === "param")
      throw this.failAt(a.param, "sql.twoValues", [op]);
    if (a.type === "null" || b.type === "null")
      throw this.fail("sql.nullCompare", [op]);
    if (a.type === "param")
      this.give(
        a.param,
        b.type,
        false,
        message("sql.whyComparedWith", [
          b.what === "" ? article(b.type) : b.what,
        ]),
      );
    else if (b.type === "param")
      this.give(
        b.param,
        a.type,
        false,
        message("sql.whyComparedWith", [
          a.what === "" ? article(a.type) : a.what,
        ]),
      );
    else if (!comparable(a.type, b.type))
      throw this.fail("sql.cantCompare", [describe(a), describe(b)]);
  }

  /** @throws {CompileError} */
  text(this: Mut<this>, t: Ref<Typed>, op: string): void {
    if (t.type === "param") this.give(t.param, "text", false, op);
    else if (t.type !== "text")
      throw this.fail("sql.takesText", [op, describe(t)]);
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
    if (a.type === "param" && b.type === "param")
      throw this.failAt(a.param, "sql.bothValues", [op]);
    if (a.type === "param")
      this.give(a.param, b.type, false, message("sql.whyWith", [op]));
    if (b.type === "param")
      this.give(b.param, a.type, false, message("sql.whyWith", [op]));
    const left = a.type === "param" ? b.type : a.type;
    const right = b.type === "param" ? a.type : b.type;
    if (!numeric(left))
      throw this.fail("sql.takesNumbers", [
        op,
        a.type === "param" ? describe(b) : describe(a),
      ]);
    if (!numeric(right))
      throw this.fail("sql.takesNumbers", [
        op,
        b.type === "param" ? describe(a) : describe(b),
      ]);
    return typed(
      left === "integer" && right === "integer" ? "integer" : "real",
      a.nullable || b.nullable,
    );
  }

  /** @throws {CompileError} */
  unary(this: Mut<this>): Typed {
    if (this.eatPunct("-")) {
      const t = this.unary();
      if (t.type === "param") throw this.failAt(t.param, "sql.negateValue", []);
      if (!numeric(t.type)) throw this.fail("sql.negateNumber", [describe(t)]);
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
      return typed(
        k === "number" ? "integer" : k === "real" ? "real" : "text",
        false,
      );
    }
    if (this.eat("null")) return typed("null", true);
    if (this.eat("true") || this.eat("false")) return typed("boolean", false);
    if (this.eatPunct("(")) {
      if (this.word("select")) throw this.fail("sql.subquery", []);
      const t = this.expr();
      this.expectPunct(")");
      return {
        type: t.type,
        nullable: t.nullable,
        param: t.param,
        name: "",
        what: t.what,
      };
    }
    if (this.word("case")) throw this.fail("sql.unchecked", ["CASE"]);
    if (this.word("exists")) throw this.fail("sql.unchecked", ["EXISTS"]);
    if (this.word("cast")) throw this.fail("sql.unchecked", ["CAST"]);
    if (
      k === "word" &&
      this.lexed.kinds[this.pos + 1]! === "punct" &&
      this.lexed.texts[this.pos + 1]! === "("
    ) {
      const name = this.lexed.texts[this.pos]!;
      this.pos += 2;
      return this.call(name);
    }
    if (k === "word" || k === "name") {
      const first = this.ident("Column");
      return this.reference(first);
    }
    throw this.near("sql.expectedValue", []);
  }

  // A column, as `name` or `table.name`.
  /** @throws {CompileError} */
  reference(this: Mut<this>, first: string): Typed {
    if (this.eatPunct(".")) {
      const name = this.ident("ColumnName");
      for (const s of this.sources) {
        if (s.alias !== first) continue;
        const table = this.table(s.table);
        return this.columnTyped(
          table,
          this.columnIn(table, name),
          s.nullable,
          s.alias,
        );
      }
      throw this.fail("sql.noTableCalled", [first]);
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
    if (found.length > 1)
      throw this.fail("sql.ambiguousColumn", [
        first,
        readers.join(" and "),
        readers[0]!,
      ]);
    let tables: string[] = [];
    for (const s of this.sources) tables.push(s.table);
    throw tables.length === 0
      ? this.fail("sql.noColumnNoTable", [first])
      : this.fail("sql.noColumnInTables", [first, tables.join(" or ")]);
  }

  // A function the two databases share, after its '('.
  /** @throws {CompileError} */
  call(this: Mut<this>, name: string): Typed {
    if (name === "count") {
      if (!this.eatPunct("*")) {
        this.eat("distinct");
        const t = this.expr();
        if (t.type === "param")
          throw this.failAt(t.param, "sql.countValue", []);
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
    if (!["min", "max", "lower", "upper", "length", "abs"].includes(name))
      throw this.fail("sql.unknownFunction", [name]);
    if (args.length !== 1) throw this.fail("sql.oneValue", [name]);
    const a = args.pop()!;
    if (name === "lower" || name === "upper" || name === "length") {
      this.text(a, `${name}()`);
      return typed(name === "length" ? "integer" : "text", a.nullable);
    }
    if (a.type === "param")
      throw this.failAt(a.param, "sql.functionValue", [name]);
    if (name === "abs") {
      if (!numeric(a.type)) throw this.fail("sql.absNumber", [describe(a)]);
      return typed(a.type, a.nullable);
    }
    if (a.type === "boolean" || a.type === "null")
      throw this.fail("sql.takesColumnValue", [name, describe(a)]);
    return typed(a.type, true);
  }

  // coalesce(a, b, ...): the first value that isn't NULL, null only when every one may be.
  /** @throws {CompileError} */
  coalesce(this: Mut<this>, args: Ref<Typed[]>): Typed {
    if (args.length < 2) throw this.fail("sql.coalesceTwo", []);
    let type = "";
    let what = "";
    for (const a of args) {
      if (type === "" && a.type !== "param" && a.type !== "null") {
        type = a.type;
        what = a.what;
      }
    }
    if (type === "" || type === "boolean")
      throw this.fail("sql.coalesceColumn", []);
    let nullable = true;
    for (const a of args) {
      if (a.type === "param")
        this.give(
          a.param,
          type,
          false,
          message("sql.whyCoalesce", [what === "" ? article(type) : what]),
        );
      else if (a.type !== "null" && !comparable(a.type, type))
        throw this.fail("sql.coalesceOneType", [article(type), describe(a)]);
      if (a.type === "param" || !a.nullable) nullable = false;
    }
    return typed(type, nullable);
  }
}

// The tables a schema's CREATE TABLE statements declare. `file` names it in errors, which point at
// `at`, the query that needed it.
/** @throws {CompileError} */
export function parseSchema(
  text: string,
  file: string,
  at: Ref<Span>,
): SqlTable[] {
  const parts = [text];
  const lexed = lex(parts, at, file);
  let r = new Reader(
    lexed,
    { start: at.start, end: at.end },
    file,
    text,
    [],
    [],
  );
  r.schema();
  return r.tables;
}

// What the query `parts` write, the texts around its values, gives and takes over `tables`. Errors
// point at `at`, the template, or at a value's span in `spans`, one per value.
/** @throws {CompileError} */
export function checkQuery(
  tables: SqlTable[],
  parts: Ref<string[]>,
  at: Ref<Span>,
  spans: Span[],
): QueryShape {
  const lexed = lex(parts, at, "");
  let r = new Reader(
    lexed,
    { start: at.start, end: at.end },
    "",
    "",
    tables,
    spans,
  );
  const columns = r.statement();
  let params: SqlParam[] = [];
  for (let i: usize = 0; i < r.found.length; i++)
    params.push({
      type: sqlType(r.found[i]!),
      nullable: r.nullables[i]!,
      why: r.whys[i]!,
    });
  return { columns, params };
}
