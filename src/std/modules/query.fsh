import { hmac, timingSafeEqual } from "crypto";
import {
  execute as __dbExecute,
  query as __dbQuery,
  DatabaseError,
  RowError,
  type Database,
  type DbValue,
} from "std:db";

// A value a compiled query passes as a parameter, as std:postgres, std:sqlite and std:mysql bind them.
export type QueryValue = null | boolean | i64 | f64 | string | u8[];

// Whose SQL a query compiles to: `$1` parameters for Postgres, `?` for SQLite and MySQL.
export type Dialect = "postgres" | "sqlite" | "mysql";

// The result of executing an insert on a dialect without RETURNING (such as MySQL or SQLite).
export type InsertResult = {
  insertId: i64;
  affectedRows: i64;
};

export type ComparisonOperator =
  | "="
  | "<>"
  | "!="
  | "<"
  | "<="
  | ">"
  | ">="
  | "like"
  | "not like"
  | "is"
  | "is not";
export type AggregateFn = "count" | "sum" | "avg" | "min" | "max";
export type OrderDirection = "asc" | "desc";
export type NullsOrder = "first" | "last";
export type OrderOptions = {
  nulls?: NullsOrder;
  unique?: boolean;
};
export type KyselyOptions = {
  dialect: Dialect;
  cursorSecret?: string | u8[];
};
export type CursorOptions = {
  secret?: string | u8[];
};

// Why cursor pagination or cursor verification was refused, with a code to branch on:
// "query", "key", "malformed", "signature" or "order".
export class CursorError extends Error {
  code: string;
  constructor(code: string, message: string) {
    super(message);
    this.name = "CursorError";
    this.code = code;
  }
}

// One page of rows from a cursor-paginated query, with the signed cursor for the next page when
// more rows follow.
export type CursorPage<O> = {
  rows: O[];
  nextCursor: string | null;
  hasMore: boolean;
};

// A column of the tables a query reads, by name or as `table.column`.
export type ColumnRef<S> =
  | { [T in keyof S]: `${T}.${keyof S[T]}` }[keyof S]
  | { [T in keyof S]: keyof S[T] }[keyof S];
// The type of the column a reference names.
export type ColumnValue<S, R> = R extends `${infer T}.${infer C}`
  ? S[T][C]
  : { [T in keyof S]: R extends keyof S[T] ? S[T][R] : never }[keyof S];
type ColumnName<R> = R extends `${infer T}.${infer C}` ? C : R;
// The row selecting `C` gives: each column under its own name.
export type Selection<S, C> = { [P in C as ColumnName<P>]: ColumnValue<S, P> };
// The row returning `C` from a single table row `R` gives.
export type RowSelection<R, C extends keyof R> = { [P in C]: R[P] };
// A table a left join reads, each column null where no row matched.
export type Nullable<T> = { [P in keyof T]: T[P] | null };
// Compile-time check ensuring every selected non-aggregated column appears in groupBy
// whenever grouping or aggregates are present in a select query.
type GroupCol<G> = G extends string ? G : never;
type GroupingCheck<HasGroup, Sel, Grp> = HasGroup extends true
  ? Exclude<Sel, Grp> extends never
    ? never[]
    : [error: "selected non-aggregated columns must appear in groupBy"]
  : never[];

// A query's SQL and the values its placeholders stand for, giving rows of type O.
export class CompiledQuery<O> {
  sql: string;
  parameters: QueryValue[];
  constructor(sql: string, parameters: QueryValue[]) {
    this.sql = sql;
    this.parameters = parameters;
  }
}

// A query written as SQL, its text checked while compiling against the tables the CREATE TABLE
// statements in the file fish.toml's [sql] schema names, and its rows against O. Each value goes
// in as a parameter, numbered as both Postgres and SQLite read it, and never as text.
export function sql<O = {}>(
  comptime strings: TemplateStringsArray,
  ...values: QueryValue[]
): CompiledQuery<O> {
  return new CompiledQuery<O>(comptime numbered(strings), values);
}

// The template's texts with a numbered placeholder for each value between them.
function numbered(parts: string[]): string {
  let text = parts[0];
  for (let i = 1; i < parts.length; i++) text += "$" + i + parts[i];
  return text;
}

type SelectItem =
  | { kind: "column"; column: string }
  | {
      kind: "agg";
      fn: AggregateFn;
      column: string;
      distinct: boolean;
      alias: string;
    };

type CondEntry =
  | { kind: "cmp"; column: string; op: string; value: QueryValue }
  | {
      kind: "aggCmp";
      fn: AggregateFn;
      column: string;
      distinct: boolean;
      op: string;
      value: QueryValue;
    }
  | { kind: "and"; children: i64[] }
  | { kind: "or"; children: i64[] };

type CondTree = {
  nodes: CondEntry[];
  root: i64;
};

function emptyCondTree(): CondTree {
  return { nodes: [], root: -1 };
}

function leafCondTree(entry: CondEntry): CondTree {
  return { nodes: [entry], root: 0 };
}

type Join = { kind: string; table: string; left: string; right: string };
type Order = {
  column: string;
  direction: OrderDirection;
  nulls: NullsOrder | null;
  unique: boolean;
};

type OnConflictSpec = {
  target: string[];
  action: "nothing" | "update";
  setNames: string[];
  setValues: QueryValue[];
  excluded: string[];
};

// What a query has been given so far, rendered once it is compiled. An insert's column names and
// each row's values are `names` and `rows`; an update's are `names` and `assigned`.
type Parts = {
  dialect: Dialect;
  cursorSecret: u8[] | null;
  table: string;
  distinct: boolean;
  distinctOn: string[];
  selectItems: SelectItem[];
  joins: Join[];
  whereExpr: CondTree;
  groupBy: string[];
  havingExpr: CondTree;
  orders: Order[];
  limit: i64 | null;
  offset: i64 | null;
  names: string[];
  rows: QueryValue[][];
  assigned: QueryValue[];
  onConflict: OnConflictSpec | null;
  returning: string[];
};

function parts(
  dialect: Dialect,
  table: string,
  cursorSecret: u8[] | null = null,
): Parts {
  return {
    dialect: dialect,
    cursorSecret: cursorSecret,
    table: table,
    distinct: false,
    distinctOn: [],
    selectItems: [],
    joins: [],
    whereExpr: emptyCondTree(),
    groupBy: [],
    havingExpr: emptyCondTree(),
    orders: [],
    limit: null,
    offset: null,
    names: [],
    rows: [],
    assigned: [],
    onConflict: null,
    returning: [],
  };
}

// SQL text with its parameters, numbered as the dialect numbers them.
class Writer {
  dialect: Dialect;
  sql: string = "";
  parameters: QueryValue[] = [];
  constructor(dialect: Dialect) {
    this.dialect = dialect;
  }
  text(this: Mut<this>, s: string): void {
    this.sql += s;
  }
  value(this: Mut<this>, v: QueryValue): void {
    this.parameters.push(v);
    this.sql +=
      this.dialect === "postgres" ? "$" + String(this.parameters.length) : "?";
  }
}

// A single identifier quoted for the dialect without splitting on dots (for aliases).
function quoteIdent(dialect: Dialect, name: string): string {
  if (dialect === "mysql") return "`" + name.replaceAll("`", "``") + "`";
  return '"' + name.replaceAll('"', '""') + '"';
}

// An identifier quoted for the dialect, a `table.column` reference part by part.
function quoted(dialect: Dialect, name: string): string {
  if (dialect === "mysql") {
    return name
      .split(".")
      .map((p) => "`" + p.replaceAll("`", "``") + "`")
      .join(".");
  }
  return name
    .split(".")
    .map((p) => '"' + p.replaceAll('"', '""') + '"')
    .join(".");
}

function formatAggregate(
  dialect: Dialect,
  fn: AggregateFn,
  column: string,
  distinct: boolean,
): string {
  const col = column === "*" ? "*" : quoted(dialect, column);
  return fn + "(" + (distinct ? "distinct " : "") + col + ")";
}

function appendSubtree(nodes: Mut<CondEntry[]>, src: Ref<CondTree>): i64 {
  if (src.root < 0) return -1;
  const offset: i64 = nodes.length as i64;
  for (const entry of src.nodes) {
    if (entry.kind === "cmp") {
      nodes.push({
        kind: "cmp",
        column: entry.column,
        op: entry.op,
        value: entry.value.clone(),
      });
    } else if (entry.kind === "aggCmp") {
      nodes.push({
        kind: "aggCmp",
        fn: entry.fn,
        column: entry.column,
        distinct: entry.distinct,
        op: entry.op,
        value: entry.value.clone(),
      });
    } else if (entry.kind === "and") {
      let shifted: i64[] = [];
      for (const c of entry.children) shifted.push(c + offset);
      nodes.push({ kind: "and", children: shifted });
    } else {
      let shifted: i64[] = [];
      for (const c of entry.children) shifted.push(c + offset);
      nodes.push({ kind: "or", children: shifted });
    }
  }
  return src.root + offset;
}

function combineCondTrees(
  existing: CondTree,
  added: Ref<CondTree>,
  kind: "and" | "or",
): CondTree {
  if (added.root < 0) return existing;
  if (existing.root < 0) return added.clone();
  let nodes = existing.nodes;
  const existingRoot = existing.root;
  const addedRoot = appendSubtree(nodes, added);
  const rootNode = nodes[existingRoot as usize]!.clone();
  if (kind === "and" && rootNode.kind === "and") {
    let children = rootNode.children.clone();
    children.push(addedRoot);
    nodes[existingRoot as usize] = { kind: "and", children: children };
    return { nodes: nodes, root: existingRoot };
  }
  if (kind === "or" && rootNode.kind === "or") {
    let children = rootNode.children.clone();
    children.push(addedRoot);
    nodes[existingRoot as usize] = { kind: "or", children: children };
    return { nodes: nodes, root: existingRoot };
  }
  const newRoot: i64 = nodes.length as i64;
  if (kind === "and") {
    nodes.push({ kind: "and", children: [existingRoot, addedRoot] });
  } else {
    nodes.push({ kind: "or", children: [existingRoot, addedRoot] });
  }
  return { nodes: nodes, root: newRoot };
}

function appendAndCond(existing: CondTree, added: CondEntry): CondTree {
  return combineCondTrees(existing, leafCondTree(added), "and");
}

function appendOrCond(existing: CondTree, added: CondEntry): CondTree {
  return combineCondTrees(existing, leafCondTree(added), "or");
}

function writeCondTree(
  w: Mut<Writer>,
  tree: Ref<CondTree>,
  idx: i64,
  wrapCompound: boolean,
): void {
  const node = tree.nodes[idx as usize]!.clone();
  if (node.kind === "cmp") {
    w.text(quoted(w.dialect, node.column) + " " + node.op + " ");
    w.value(node.value.clone());
    return;
  }
  if (node.kind === "aggCmp") {
    w.text(
      formatAggregate(w.dialect, node.fn, node.column, node.distinct) +
        " " +
        node.op +
        " ",
    );
    w.value(node.value.clone());
    return;
  }
  if (node.kind === "and") {
    if (wrapCompound && node.children.length > 1) w.text("(");
    let first = true;
    for (const childIdx of node.children) {
      if (!first) w.text(" and ");
      first = false;
      const needsWrap = tree.nodes[childIdx as usize]!.kind === "or";
      writeCondTree(w, tree, childIdx, needsWrap);
    }
    if (wrapCompound && node.children.length > 1) w.text(")");
    return;
  }
  if (wrapCompound && node.children.length > 1) w.text("(");
  let first = true;
  for (const childIdx of node.children) {
    if (!first) w.text(" or ");
    first = false;
    const needsWrap = tree.nodes[childIdx as usize]!.kind === "and";
    writeCondTree(w, tree, childIdx, needsWrap);
  }
  if (wrapCompound && node.children.length > 1) w.text(")");
}

function conditions(w: Mut<Writer>, parts: Ref<Parts>): void {
  if (parts.whereExpr.root < 0) return;
  w.text(" where ");
  writeCondTree(w, parts.whereExpr, parts.whereExpr.root, false);
}

function writeReturning(
  w: Mut<Writer>,
  cols: Ref<string[]>,
): void throws TypeError {
  if (cols.length === 0) return;
  if (w.dialect === "mysql") {
    throw new TypeError(
      "MySQL does not support RETURNING; use executeInsertId(), executeInsert(), or std:mysql Pool.runQuery() for insertId and affectedRows",
    );
  }
  w.text(
    " returning " +
      cols.map((c) => (c === "*" ? "*" : quoted(w.dialect, c))).join(", "),
  );
}

function formatSelectItem(dialect: Dialect, item: Ref<SelectItem>): string {
  if (item.kind === "column") {
    const c = item.column;
    if (c === "*") return c;
    if (c.endsWith(".*"))
      return quoted(dialect, c.slice(0, (c.length as i64) - 2)) + ".*";
    return quoted(dialect, c);
  }
  return (
    formatAggregate(dialect, item.fn, item.column, item.distinct) +
    " as " +
    quoteIdent(dialect, item.alias)
  );
}

function selectSql(
  parts: Ref<Parts>,
  cursorValues: Ref<QueryValue[] | null>,
  explicitNulls: boolean = false,
  limitOverride: i64 | null = null,
): Writer {
  let w = new Writer(parts.dialect);
  if (parts.distinctOn.length > 0) {
    w.text(
      "select distinct on (" +
        parts.distinctOn.map((c) => quoted(parts.dialect, c)).join(", ") +
        ") ",
    );
  } else if (parts.distinct) {
    w.text("select distinct ");
  } else {
    w.text("select ");
  }
  w.text(
    parts.selectItems.length === 0
      ? "*"
      : parts.selectItems
          .map((item) => formatSelectItem(parts.dialect, item))
          .join(", "),
  );
  w.text(" from " + quoted(parts.dialect, parts.table));
  for (const j of parts.joins)
    w.text(
      " " +
        j.kind +
        " join " +
        quoted(parts.dialect, j.table) +
        " on " +
        quoted(parts.dialect, j.left) +
        " = " +
        quoted(parts.dialect, j.right),
    );
  if (cursorValues === null) {
    conditions(w, parts);
  } else if (parts.whereExpr.root < 0) {
    w.text(" where ");
    writeKeysetAfter(w, parts.orders, cursorValues);
  } else {
    w.text(" where (");
    writeCondTree(w, parts.whereExpr, parts.whereExpr.root, false);
    w.text(") and (");
    writeKeysetAfter(w, parts.orders, cursorValues);
    w.text(")");
  }
  if (parts.groupBy.length > 0) {
    w.text(
      " group by " +
        parts.groupBy.map((c) => quoted(parts.dialect, c)).join(", "),
    );
  }
  if (parts.havingExpr.root >= 0) {
    w.text(" having ");
    writeCondTree(w, parts.havingExpr, parts.havingExpr.root, false);
  }
  let firstOrder = true;
  for (const o of parts.orders) {
    const nulls = o.nulls ?? (explicitNulls ? "last" : null);
    const col = quoted(parts.dialect, o.column);
    if (parts.dialect === "mysql" && nulls !== null) {
      w.text(
        (firstOrder ? " order by " : ", ") +
          col +
          (nulls === "last" ? " is null asc, " : " is null desc, ") +
          col +
          " " +
          o.direction,
      );
    } else {
      w.text(
        (firstOrder ? " order by " : ", ") +
          col +
          " " +
          o.direction +
          (nulls !== null ? " nulls " + nulls : ""),
      );
    }
    firstOrder = false;
  }
  const lim = limitOverride !== null ? limitOverride : parts.limit;
  if (lim !== null) {
    w.text(" limit ");
    w.value(lim);
  }
  if (parts.offset !== null) {
    w.text(" offset ");
    w.value(parts.offset);
  }
  return w;
}

function __b64url(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}

function __secretBytes(
  secret: string | u8[] | null | undefined,
  fallback: Ref<u8[] | null>,
): u8[] throws CursorError {
  let key: u8[] = [];
  if (secret !== undefined && secret !== null) {
    key =
      typeof secret === "string"
        ? new TextEncoder().encode(secret)
        : secret.clone();
  } else if (fallback !== null) {
    key = fallback.clone();
  } else {
    throw new CursorError(
      "key",
      "cursor pagination requires a secret in after(cursor, { secret }) or Kysely({ cursorSecret })",
    );
  }
  if (key.length < 16)
    throw new CursorError(
      "key",
      "a cursor secret needs at least 16 bytes, this has " + String(key.length),
    );
  return key;
}

function __cursorMac(key: Ref<u8[]>, body: string): u8[] {
  const enc = new TextEncoder();
  return hmac("sha256", key.clone(), enc.encode("fish-cursor\u{0}" + body));
}

// Canonical ordering fingerprint bound into every cursor so a cursor made for one table or
// ordering is refused when replayed against another.
function __orderFingerprint(parts: Ref<Parts>): string {
  let items: string[] = [];
  for (const o of parts.orders) {
    const nulls: string = o.nulls ?? "last";
    items.push(
      JSON.stringify(o.column) +
        ":" +
        JSON.stringify(o.direction) +
        ":" +
        JSON.stringify(nulls),
    );
  }
  return JSON.stringify(parts.table) + "|[" + items.join(",") + "]";
}

function __bareColumnName(col: string): string {
  const dot = col.lastIndexOf(".");
  return dot < 0 ? col : col.slice(dot + 1);
}

type CursorKey =
  | { kind: "n" }
  | { kind: "b"; value: boolean }
  | { kind: "i"; value: i64 }
  | { kind: "f"; value: f64 }
  | { kind: "s"; value: string }
  | { kind: "u"; value: u8[] };

function __isFinite(n: f64): boolean {
  return n - n === 0.0;
}

// Encodes one CursorKey as a tagged JSON string so null, boolean, i64, f64, string and u8[]
// round-trip without losing type or 64-bit integer precision.
function __encodeCursorKey(k: Ref<CursorKey>): string throws CursorError {
  if (k.kind === "n") return '["n"]';
  if (k.kind === "b") return k.value ? '["b",true]' : '["b",false]';
  if (k.kind === "s") return '["s",' + JSON.stringify(k.value) + "]";
  if (k.kind === "u") return '["u",' + JSON.stringify(__b64url(k.value)) + "]";
  if (k.kind === "i") return '["i",' + JSON.stringify(String(k.value)) + "]";
  const n = k.value;
  if (!__isFinite(n))
    throw new CursorError("query", "a cursor key cannot be NaN or Infinity");
  return '["f",' + String(n) + "]";
}

function __decodeCursorValue(item: Ref<Json>): QueryValue throws CursorError {
  if (!Array.isArray(item) || item.length === 0)
    throw new CursorError("malformed", "the cursor's key value is malformed");
  const tag = item[0].clone();
  if (typeof tag !== "string")
    throw new CursorError("malformed", "the cursor's key tag is malformed");
  if (tag === "n") {
    if (item.length !== 1)
      throw new CursorError("malformed", "the cursor's null key is malformed");
    return null;
  }
  if (item.length !== 2)
    throw new CursorError("malformed", "the cursor's key value is malformed");
  const val = item[1].clone();
  if (tag === "b") {
    if (typeof val !== "boolean")
      throw new CursorError(
        "malformed",
        "the cursor's boolean key is malformed",
      );
    return val;
  }
  if (tag === "s") {
    if (typeof val !== "string")
      throw new CursorError(
        "malformed",
        "the cursor's string key is malformed",
      );
    return val;
  }
  if (tag === "i") {
    if (typeof val !== "string" || !/^-?[0-9]+$/.test(val))
      throw new CursorError(
        "malformed",
        "the cursor's integer key is malformed",
      );
    const parsed = parseInt(val);
    if (parsed === null)
      throw new CursorError(
        "malformed",
        "the cursor's integer key is out of range",
      );
    return parsed;
  }
  if (tag === "f") {
    if (typeof val !== "number")
      throw new CursorError("malformed", "the cursor's float key is malformed");
    if (!__isFinite(val))
      throw new CursorError(
        "malformed",
        "the cursor's float key must be finite",
      );
    return val;
  }
  if (tag === "u") {
    if (typeof val !== "string" || !/^[A-Za-z0-9_-]*$/.test(val))
      throw new CursorError("malformed", "the cursor's bytes key is malformed");
    try {
      return u8.fromBase64(val, { alphabet: "base64url" });
    } catch (e) {
      throw new CursorError(
        "malformed",
        "the cursor's bytes key isn't base64url",
      );
    }
  }
  throw new CursorError(
    "malformed",
    "the cursor has an unknown key tag '" + tag + "'",
  );
}

function __skipJsonWs(text: string, pos: i64): i64 {
  const len = text.length as i64;
  let i = pos;
  while (i < len) {
    const c = text[i as usize];
    if (c === " " || c === "\t" || c === "\r" || c === "\n") i += 1;
    else break;
  }
  return i;
}

function __scanJsonString(text: string, pos: i64): i64 throws CursorError {
  const len = text.length as i64;
  if (pos >= len || text[pos as usize] !== '"')
    throw new CursorError("query", "a cursor row must serialize as an object");
  let i = pos + 1;
  while (i < len) {
    const c = text[i as usize];
    if (c === "\\") {
      i += 2;
      continue;
    }
    if (c === '"') return i + 1;
    i += 1;
  }
  throw new CursorError("query", "the row's JSON string was unterminated");
}

function __scanJsonValue(text: string, pos: i64): i64 throws CursorError {
  const len = text.length as i64;
  if (pos >= len) throw new CursorError("query", "unexpected end of row JSON");
  const first = text[pos as usize];
  if (first === '"') return __scanJsonString(text, pos);
  if (first === "{" || first === "[") {
    let depth: i64 = 0;
    let i = pos;
    while (i < len) {
      const c = text[i as usize];
      if (c === '"') {
        i = __scanJsonString(text, i);
        continue;
      }
      if (c === "{" || c === "[") depth += 1;
      else if (c === "}" || c === "]") {
        depth -= 1;
        if (depth === 0) return i + 1;
      }
      i += 1;
    }
    throw new CursorError("query", "unterminated nested value in row JSON");
  }
  let i = pos;
  while (i < len) {
    const c = text[i as usize];
    if (
      c === "," ||
      c === "}" ||
      c === "]" ||
      c === " " ||
      c === "\t" ||
      c === "\r" ||
      c === "\n"
    )
      break;
    i += 1;
  }
  if (i === pos) throw new CursorError("query", "unexpected token in row JSON");
  return i;
}

// Scans top-level fields of a JSON object as raw JSON slices so integer tokens keep full 64-bit
// i64 precision instead of rounding through f64 in JSON.parse.
function __parseRowJsonFields(
  text: string,
): Map<string, string> throws CursorError {
  const len = text.length as i64;
  let i = __skipJsonWs(text, 0);
  if (i >= len || text[i as usize] !== "{")
    throw new CursorError("query", "a cursor row must serialize as an object");
  i = __skipJsonWs(text, i + 1);
  let fields: Map<string, string> = new Map();
  if (i < len && text[i as usize] === "}") return fields;
  while (true) {
    const keyEnd = __scanJsonString(text, i);
    let key = "";
    try {
      key = JSON.parse<string>(text.slice(i, keyEnd));
    } catch (e) {
      throw new CursorError(
        "query",
        "the row's JSON key couldn't be read: " + e.message,
      );
    }
    i = __skipJsonWs(text, keyEnd);
    if (i >= len || text[i as usize] !== ":")
      throw new CursorError("query", "malformed row JSON object");
    i = __skipJsonWs(text, i + 1);
    const valEnd = __scanJsonValue(text, i);
    fields.set(key, text.slice(i, valEnd));
    i = __skipJsonWs(text, valEnd);
    if (i >= len)
      throw new CursorError("query", "unterminated row JSON object");
    const sep = text[i as usize];
    if (sep === "}") return fields;
    if (sep !== ",")
      throw new CursorError("query", "malformed row JSON object");
    i = __skipJsonWs(text, i + 1);
  }
}

function __rawJsonToCursorKey(raw: string): CursorKey throws CursorError {
  if (raw === "null") return { kind: "n" };
  if (raw === "true") return { kind: "b", value: true };
  if (raw === "false") return { kind: "b", value: false };
  if (raw.startsWith('"')) {
    try {
      return { kind: "s", value: JSON.parse<string>(raw) };
    } catch (e) {
      throw new CursorError(
        "query",
        "the row's string column couldn't be read: " + e.message,
      );
    }
  }
  if (raw.startsWith("[")) {
    let parsed: Json = null;
    try {
      parsed = JSON.parse(raw);
    } catch (e) {
      throw new CursorError(
        "query",
        "the row's bytes column couldn't be read: " + e.message,
      );
    }
    if (!Array.isArray(parsed))
      throw new CursorError(
        "query",
        "an orderBy column value must be null, boolean, number, string, or u8[]",
      );
    let bytes: u8[] = [];
    for (const el of parsed) {
      if (typeof el !== "number" || el < 0 || el > 255 || Math.floor(el) !== el)
        throw new CursorError(
          "query",
          "an orderBy column value must be null, boolean, number, string, or u8[]",
        );
      bytes.push(el as i64 as u8);
    }
    return { kind: "u", value: bytes };
  }
  if (/^-?[0-9]+$/.test(raw)) {
    const intVal = parseInt(raw);
    if (intVal !== null) return { kind: "i", value: intVal };
  }
  if (/^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$/.test(raw)) {
    let parsed: Json = null;
    try {
      parsed = JSON.parse(raw);
    } catch (e) {
      throw new CursorError(
        "query",
        "the row's numeric column couldn't be read: " + e.message,
      );
    }
    if (typeof parsed === "number") {
      if (!__isFinite(parsed))
        throw new CursorError(
          "query",
          "a cursor key cannot be NaN or Infinity",
        );
      return { kind: "f", value: parsed };
    }
  }
  throw new CursorError(
    "query",
    "an orderBy column value must be null, boolean, number, string, or u8[]",
  );
}

function __signCursor(
  key: Ref<u8[]>,
  fingerprint: string,
  values: Ref<CursorKey[]>,
): string throws CursorError {
  let encoded: string[] = [];
  for (const v of values) encoded.push(__encodeCursorKey(v));
  const payload =
    '{"v":1,"o":' +
    JSON.stringify(fingerprint) +
    ',"k":[' +
    encoded.join(",") +
    "]}";
  const body = __b64url(new TextEncoder().encode(payload));
  return body + "." + __b64url(__cursorMac(key, body));
}

function __verifyCursor(
  cursor: string,
  key: Ref<u8[]>,
  expectedFingerprint: string,
  expectedCount: usize,
): QueryValue[] throws CursorError {
  const dot = cursor.indexOf(".");
  const body = dot < 0 ? cursor : cursor.slice(0, dot);
  const sig = dot < 0 ? "" : cursor.slice(dot + 1);
  if (
    dot < 0 ||
    !/^[A-Za-z0-9_-]+$/.test(body) ||
    !/^[A-Za-z0-9_-]{43}$/.test(sig)
  )
    throw new CursorError(
      "malformed",
      "a cursor is two base64url parts separated by '.'",
    );
  const want = __cursorMac(key, body);
  let given: u8[] = [];
  try {
    given = u8.fromBase64(sig, { alphabet: "base64url" });
  } catch (e) {
    throw new CursorError(
      "malformed",
      "the cursor's signature isn't base64url",
    );
  }
  if (!timingSafeEqual(given, want))
    throw new CursorError(
      "signature",
      "the cursor's signature doesn't match: it was altered or signed with another secret",
    );
  let text = "";
  try {
    text = new TextDecoder().decode(
      u8.fromBase64(body, { alphabet: "base64url" }),
    );
  } catch (e) {
    throw new CursorError("malformed", "the cursor's body isn't base64url");
  }
  let parsed: Json = null;
  try {
    parsed = JSON.parse(text);
  } catch (e) {
    throw new CursorError(
      "malformed",
      "the cursor's body isn't JSON: " + e.message,
    );
  }
  if (!(parsed instanceof Map))
    throw new CursorError(
      "malformed",
      "the cursor's body must be a JSON object",
    );
  const ver = parsed.get("v");
  if (typeof ver !== "number" || ver !== 1)
    throw new CursorError("malformed", "the cursor's version isn't supported");
  const order = parsed.get("o");
  if (typeof order !== "string")
    throw new CursorError("malformed", "the cursor is missing its ordering");
  if (order !== expectedFingerprint)
    throw new CursorError(
      "order",
      "the cursor was created for a different query ordering",
    );
  const keys = parsed.get("k");
  if (!Array.isArray(keys) || keys.length !== expectedCount)
    throw new CursorError(
      "malformed",
      "the cursor's key values don't match the query's orderBy columns",
    );
  let out: QueryValue[] = [];
  for (const item of keys) out.push(__decodeCursorValue(item));
  return out;
}

function hasStrictAfter(order: Ref<Order>, val: Ref<QueryValue>): boolean {
  const nulls = order.nulls ?? "last";
  return !(val === null && nulls === "last");
}

function canMatchAfter(
  orders: Ref<Order[]>,
  values: Ref<QueryValue[]>,
  idx: usize,
): boolean {
  for (let i = idx; i < orders.length; i++) {
    if (hasStrictAfter(orders[i]!, values[i])) return true;
  }
  return false;
}

function writeStrictAfter(
  w: Mut<Writer>,
  order: Ref<Order>,
  val: Ref<QueryValue>,
): void {
  const col = quoted(w.dialect, order.column);
  const nulls = order.nulls ?? "last";
  const op = order.direction === "asc" ? ">" : "<";
  if (val === null) {
    w.text(col + " is not null");
  } else if (nulls === "last") {
    w.text("(" + col + " " + op + " ");
    w.value(val.clone());
    w.text(" or " + col + " is null)");
  } else {
    w.text(col + " " + op + " ");
    w.value(val.clone());
  }
}

function writeEq(
  w: Mut<Writer>,
  order: Ref<Order>,
  val: Ref<QueryValue>,
): void {
  const col = quoted(w.dialect, order.column);
  if (val === null) {
    w.text(col + " is null");
  } else {
    w.text(col + " = ");
    w.value(val.clone());
  }
}

function writeAfterRecursive(
  w: Mut<Writer>,
  orders: Ref<Order[]>,
  values: Ref<QueryValue[]>,
  idx: usize,
): void {
  const strict = hasStrictAfter(orders[idx]!, values[idx]);
  const rest =
    idx + 1 < orders.length && canMatchAfter(orders, values, idx + 1);
  if (strict && rest) {
    w.text("(");
    writeStrictAfter(w, orders[idx]!, values[idx]);
    w.text(" or (");
    writeEq(w, orders[idx]!, values[idx]);
    w.text(" and ");
    writeAfterRecursive(w, orders, values, idx + 1);
    w.text("))");
  } else if (strict) {
    writeStrictAfter(w, orders[idx]!, values[idx]);
  } else {
    w.text("(");
    writeEq(w, orders[idx]!, values[idx]);
    w.text(" and ");
    writeAfterRecursive(w, orders, values, idx + 1);
    w.text(")");
  }
}

function writeKeysetAfter(
  w: Mut<Writer>,
  orders: Ref<Order[]>,
  values: Ref<QueryValue[]>,
): void {
  if (!canMatchAfter(orders, values, 0)) {
    w.text("1 = 0");
    return;
  }
  writeAfterRecursive(w, orders, values, 0);
}

// A cursor-paginated query ready to compile or execute, carrying its limit, ordering fingerprint,
// and signing key so it can turn the fetched rows (up to limit + 1) into a CursorPage.
export class CursorQuery<O> {
  sql: string;
  parameters: QueryValue[];
  private parts: Parts;
  private cursorValues: QueryValue[] | null;
  private pageSize: i64;
  private key: u8[];
  private fingerprint: string;

  constructor(
    sql: string,
    parameters: QueryValue[],
    parts: Parts,
    cursorValues: QueryValue[] | null,
    pageSize: i64,
    key: u8[],
    fingerprint: string,
  ) {
    this.sql = sql;
    this.parameters = parameters;
    this.parts = parts;
    this.cursorValues = cursorValues;
    this.pageSize = pageSize;
    this.key = key;
    this.fingerprint = fingerprint;
  }

  compile(this: Ref<this>): CompiledQuery<O> {
    return new CompiledQuery<O>(this.sql, this.parameters.clone());
  }

  // Signs a cursor positioned at `row` for this query's ordering.
  cursorFor(this: Ref<this>, row: Ref<O>): string throws CursorError {
    const fields = __parseRowJsonFields(JSON.stringify(row));
    let values: CursorKey[] = [];
    for (const o of this.parts.orders) {
      const name = __bareColumnName(o.column);
      if (!fields.has(name))
        throw new CursorError(
          "query",
          "the row is missing orderBy column '" +
            name +
            "'; select every orderBy column to build a cursor",
        );
      values.push(__rawJsonToCursorKey(fields.get(name)!));
    }
    return __signCursor(this.key, this.fingerprint, values);
  }

  // Slices the fetched rows (up to limit + 1) into a page and signs nextCursor when more follow.
  fromRows(this: Ref<this>, rows: O[]): CursorPage<O> throws CursorError {
    const hasMore = (rows.length as i64) > this.pageSize;
    let pageRows = hasMore ? rows.slice(0, this.pageSize) : rows;
    const nextCursor =
      hasMore && pageRows.length > 0
        ? this.cursorFor(pageRows[pageRows.length - 1]!)
        : null;
    return { rows: pageRows, nextCursor: nextCursor, hasMore: hasMore };
  }

  // Runs the cursor query on any std:db Database (std:sqlite Database, std:postgres Pool, etc.)
  // and returns the page with nextCursor and hasMore.
  async execute(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<CursorPage<O>> throws
    CursorError | DatabaseError | IoError | RowError {
    // std:db takes ? placeholders and numbers them for Postgres itself.
    let dbParts = this.parts.clone();
    if (dbParts.dialect === "postgres") dbParts.dialect = "sqlite";
    const w = selectSql(dbParts, this.cursorValues, true, this.pageSize + 1);
    let params: DbValue[] = [];
    for (const p of w.parameters) params.push(p.clone());
    const rows = await __dbQuery<O>(db, w.sql, params);
    return this.fromRows(rows);
  }
}

// An unaliased aggregate expression, usable in selectFn() (with .as()) or havingFn().
export class AggregateExpr<V = QueryValue> {
  fn: AggregateFn;
  column: string;
  isDistinct: boolean;
  constructor(fn: AggregateFn, column: string, isDistinct: boolean = false) {
    this.fn = fn;
    this.column = column;
    this.isDistinct = isDistinct;
  }

  distinct(this: Ref<this>): AggregateExpr<V> {
    return new AggregateExpr<V>(this.fn, this.column, true);
  }

  as<A extends string>(this: Ref<this>, alias: A): AliasedAggregateExpr<A, V> {
    return new AliasedAggregateExpr<A, V>(
      this.fn,
      this.column,
      this.isDistinct,
      alias,
    );
  }
}

// An aliased aggregate expression produced by AggregateExpr.as(), carrying its alias and value type.
export class AliasedAggregateExpr<A extends string, V> {
  fn: AggregateFn;
  column: string;
  isDistinct: boolean;
  alias: A;
  constructor(fn: AggregateFn, column: string, isDistinct: boolean, alias: A) {
    this.fn = fn;
    this.column = column;
    this.isDistinct = isDistinct;
    this.alias = alias;
  }
}

// Type-checked aggregate constructors scoped to the tables S a query reads.
export class AggregateBuilder<S> {
  count(this: Ref<this>, column: ColumnRef<S> | "*" = "*"): AggregateExpr<i64> {
    return new AggregateExpr<i64>("count", column, false);
  }

  countAll(this: Ref<this>): AggregateExpr<i64> {
    return new AggregateExpr<i64>("count", "*", false);
  }

  sum(this: Ref<this>, column: ColumnRef<S>): AggregateExpr<f64 | null> {
    return new AggregateExpr<f64 | null>("sum", column, false);
  }

  avg(this: Ref<this>, column: ColumnRef<S>): AggregateExpr<f64 | null> {
    return new AggregateExpr<f64 | null>("avg", column, false);
  }

  min<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
  ): AggregateExpr<ColumnValue<S, R> | null> {
    return new AggregateExpr<ColumnValue<S, R> | null>("min", column, false);
  }

  max<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
  ): AggregateExpr<ColumnValue<S, R> | null> {
    return new AggregateExpr<ColumnValue<S, R> | null>("max", column, false);
  }
}

// Passed to selectFn() and havingFn() callbacks to build type-checked aggregate expressions.
export class ExpressionBuilder<S> {
  fn: AggregateBuilder<S>;
  constructor() {
    this.fn = new AggregateBuilder<S>();
  }
}

// Builds a grouped OR (or nested AND/OR) condition expression for whereOr() and whereAnd().
export class ConditionBuilder<S> {
  mode: "and" | "or";
  tree: CondTree;
  constructor(mode: "and" | "or" = "or", tree: CondTree = emptyCondTree()) {
    this.mode = mode;
    this.tree = tree;
  }

  where<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): ConditionBuilder<S> {
    const v: QueryValue = value;
    const next = combineCondTrees(
      this.tree.clone(),
      leafCondTree({ kind: "cmp", column: column, op: op, value: v }),
      this.mode,
    );
    return new ConditionBuilder<S>(this.mode, next);
  }

  or<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): ConditionBuilder<S> {
    const v: QueryValue = value;
    const next = combineCondTrees(
      this.tree.clone(),
      leafCondTree({ kind: "cmp", column: column, op: op, value: v }),
      "or",
    );
    return new ConditionBuilder<S>(this.mode, next);
  }

  and(
    this: Ref<this>,
    build: (eb: ConditionBuilder<S>) => ConditionBuilder<S>,
  ): ConditionBuilder<S> {
    const built = build(new ConditionBuilder<S>("and"));
    if (built.tree.root < 0)
      return new ConditionBuilder<S>(this.mode, this.tree.clone());
    const next = combineCondTrees(this.tree.clone(), built.tree, this.mode);
    return new ConditionBuilder<S>(this.mode, next);
  }

  orGroup(
    this: Ref<this>,
    build: (eb: ConditionBuilder<S>) => ConditionBuilder<S>,
  ): ConditionBuilder<S> {
    const built = build(new ConditionBuilder<S>("or"));
    if (built.tree.root < 0)
      return new ConditionBuilder<S>(this.mode, this.tree.clone());
    const next = combineCondTrees(this.tree.clone(), built.tree, this.mode);
    return new ConditionBuilder<S>(this.mode, next);
  }
}

// The finished conflict resolution clause returned by an onConflict() callback.
export class OnConflictClause {
  spec: OnConflictSpec;
  constructor(spec: OnConflictSpec) {
    this.spec = spec;
  }
}

// Builds an ON CONFLICT clause for InsertQueryBuilder.onConflict().
export class OnConflictBuilder<DB, T extends keyof DB> {
  target: string[];
  constructor(target: string[] = []) {
    this.target = target;
  }

  column(this: Ref<this>, col: keyof DB[T]): OnConflictBuilder<DB, T> {
    let target = this.target.clone();
    target.push(col);
    return new OnConflictBuilder<DB, T>(target);
  }

  columns(this: Ref<this>, cols: (keyof DB[T])[]): OnConflictBuilder<DB, T> {
    let target = this.target.clone();
    for (const c of cols) target.push(c);
    return new OnConflictBuilder<DB, T>(target);
  }

  doNothing(this: Ref<this>): OnConflictClause {
    return new OnConflictClause({
      target: this.target.clone(),
      action: "nothing",
      setNames: [],
      setValues: [],
      excluded: [],
    });
  }

  doUpdateSet(this: Ref<this>, values: Partial<DB[T]>): OnConflictClause {
    let setNames: string[] = [];
    let setValues: QueryValue[] = [];
    for (const [k, v] of Object.entries(values)) {
      if (v === undefined) continue;
      const value: QueryValue = v;
      setNames.push(k);
      setValues.push(value);
    }
    return new OnConflictClause({
      target: this.target.clone(),
      action: "update",
      setNames: setNames,
      setValues: setValues,
      excluded: [],
    });
  }

  doUpdateSetExcluded(
    this: Ref<this>,
    cols: (keyof DB[T])[],
  ): OnConflictClause {
    let excluded: string[] = [];
    for (const c of cols) excluded.push(c);
    return new OnConflictClause({
      target: this.target.clone(),
      action: "update",
      setNames: [],
      setValues: [],
      excluded: excluded,
    });
  }
}

function insertSql(parts: Ref<Parts>): Writer throws TypeError {
  if (parts.rows.length === 0)
    throw new TypeError("an insert needs a row; add one with values()");
  let w = new Writer(parts.dialect);
  const isMysql = parts.dialect === "mysql";
  const mysqlIgnore =
    isMysql &&
    parts.onConflict !== null &&
    parts.onConflict!.action === "nothing";
  w.text(
    (mysqlIgnore ? "insert ignore into " : "insert into ") +
      quoted(parts.dialect, parts.table),
  );
  if (parts.names.length === 0) {
    w.text(isMysql ? " () values ()" : " default values");
  } else {
    w.text(
      " (" +
        parts.names.map((n) => quoted(parts.dialect, n)).join(", ") +
        ") values ",
    );
    let first = true;
    for (const row of parts.rows) {
      w.text(first ? "(" : ", (");
      first = false;
      let next = false;
      for (const v of row) {
        if (next) w.text(", ");
        next = true;
        w.value(v.clone());
      }
      w.text(")");
    }
  }
  if (parts.onConflict !== null) {
    const oc = parts.onConflict!.clone();
    if (isMysql) {
      if (oc.action === "update") {
        if (oc.setNames.length === 0 && oc.excluded.length === 0)
          throw new TypeError(
            "onConflict doUpdateSet requires at least one column to update",
          );
        w.text(" on duplicate key update ");
        let firstSet = true;
        let i: usize = 0;
        for (const v of oc.setValues) {
          if (!firstSet) w.text(", ");
          firstSet = false;
          w.text(quoted(parts.dialect, oc.setNames[i]!) + " = ");
          w.value(v.clone());
          i++;
        }
        for (const col of oc.excluded) {
          if (!firstSet) w.text(", ");
          firstSet = false;
          const q = quoted(parts.dialect, col);
          w.text(q + " = values(" + q + ")");
        }
      }
    } else {
      w.text(" on conflict");
      if (oc.target.length > 0) {
        w.text(
          " (" +
            oc.target.map((c) => quoted(parts.dialect, c)).join(", ") +
            ")",
        );
      }
      if (oc.action === "nothing") {
        w.text(" do nothing");
      } else {
        if (oc.target.length === 0)
          throw new TypeError(
            "onConflict doUpdateSet requires at least one conflict target column",
          );
        if (oc.setNames.length === 0 && oc.excluded.length === 0)
          throw new TypeError(
            "onConflict doUpdateSet requires at least one column to update",
          );
        w.text(" do update set ");
        let firstSet = true;
        let i: usize = 0;
        for (const v of oc.setValues) {
          if (!firstSet) w.text(", ");
          firstSet = false;
          w.text(quoted(parts.dialect, oc.setNames[i]!) + " = ");
          w.value(v.clone());
          i++;
        }
        for (const col of oc.excluded) {
          if (!firstSet) w.text(", ");
          firstSet = false;
          const q = quoted(parts.dialect, col);
          w.text(q + " = excluded." + q);
        }
      }
    }
  }
  writeReturning(w, parts.returning);
  return w;
}

function updateSql(parts: Ref<Parts>): Writer throws TypeError {
  if (parts.names.length === 0)
    throw new TypeError("an update needs a column to set; add one with set()");
  let w = new Writer(parts.dialect);
  w.text("update " + quoted(parts.dialect, parts.table) + " set ");
  // A null value is an element like any other, so the values are read by looping, not by index.
  let i: usize = 0;
  for (const v of parts.assigned) {
    if (i > 0) w.text(", ");
    w.text(quoted(parts.dialect, parts.names[i]!) + " = ");
    w.value(v.clone());
    i++;
  }
  conditions(w, parts);
  writeReturning(w, parts.returning);
  return w;
}

function deleteSql(parts: Ref<Parts>): Writer throws TypeError {
  let w = new Writer(parts.dialect);
  w.text("delete from " + quoted(parts.dialect, parts.table));
  conditions(w, parts);
  writeReturning(w, parts.returning);
  return w;
}

function selectSqlForDb(parts: Ref<Parts>): Writer {
  let dbParts = parts.clone();
  if (dbParts.dialect === "postgres") dbParts.dialect = "sqlite";
  const noCursor: QueryValue[] | null = null;
  return selectSql(dbParts, noCursor);
}

async function __executeWriter<O>(
  db: Ref<Database>,
  w: Ref<Writer>,
): Promise<O[]> throws DatabaseError | IoError | RowError {
  let params: DbValue[] = [];
  for (const p of w.parameters) params.push(p.clone());
  return await __dbQuery<O>(db, w.sql, params);
}

export class SelectQueryBuilder<
  DB,
  S,
  TB,
  O,
  Sel = never,
  Grp = never,
  HasGroup = false,
  Aliases = never,
> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  // Adds columns to the rows the query gives, each under its own name.
  select<C extends ColumnRef<S>>(
    this: Ref<this>,
    columns: C[],
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Selection<S, C>,
    Sel | C,
    Grp,
    HasGroup,
    Aliases
  > {
    let parts = this.parts.clone();
    for (const c of columns)
      parts.selectItems.push({ kind: "column", column: c });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Selection<S, C>,
      Sel | C,
      Grp,
      HasGroup,
      Aliases
    >(parts);
  }

  // Adds every column of the table the query selects from.
  selectAll(
    this: Ref<this>,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & S[TB],
    Sel | (keyof S[TB] & string),
    Grp,
    HasGroup,
    Aliases
  > {
    let parts = this.parts.clone();
    parts.selectItems.push({ kind: "column", column: parts.table + ".*" });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & S[TB],
      Sel | (keyof S[TB] & string),
      Grp,
      HasGroup,
      Aliases
    >(parts);
  }

  // Adds an aliased aggregate built via ExpressionBuilder (eb => eb.fn.count("id").as("n")).
  selectFn<A extends string, V>(
    this: Ref<this>,
    build: (eb: ExpressionBuilder<S>) => AliasedAggregateExpr<A, V>,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Record<A, V>,
    Sel,
    Grp,
    true,
    Aliases | A
  > {
    const agg = build(new ExpressionBuilder<S>());
    let parts = this.parts.clone();
    parts.selectItems.push({
      kind: "agg",
      fn: agg.fn,
      column: agg.column,
      distinct: agg.isDistinct,
      alias: agg.alias,
    });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Record<A, V>,
      Sel,
      Grp,
      true,
      Aliases | A
    >(parts);
  }

  selectCount<A extends string>(
    this: Ref<this>,
    column: ColumnRef<S> | "*",
    alias: A,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Record<A, i64>,
    Sel,
    Grp,
    true,
    Aliases | A
  > {
    let parts = this.parts.clone();
    parts.selectItems.push({
      kind: "agg",
      fn: "count",
      column: column,
      distinct: false,
      alias: alias,
    });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Record<A, i64>,
      Sel,
      Grp,
      true,
      Aliases | A
    >(parts);
  }

  selectCountDistinct<A extends string>(
    this: Ref<this>,
    column: ColumnRef<S>,
    alias: A,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Record<A, i64>,
    Sel,
    Grp,
    true,
    Aliases | A
  > {
    let parts = this.parts.clone();
    parts.selectItems.push({
      kind: "agg",
      fn: "count",
      column: column,
      distinct: true,
      alias: alias,
    });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Record<A, i64>,
      Sel,
      Grp,
      true,
      Aliases | A
    >(parts);
  }

  selectSum<A extends string>(
    this: Ref<this>,
    column: ColumnRef<S>,
    alias: A,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Record<A, f64 | null>,
    Sel,
    Grp,
    true,
    Aliases | A
  > {
    let parts = this.parts.clone();
    parts.selectItems.push({
      kind: "agg",
      fn: "sum",
      column: column,
      distinct: false,
      alias: alias,
    });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Record<A, f64 | null>,
      Sel,
      Grp,
      true,
      Aliases | A
    >(parts);
  }

  selectAvg<A extends string>(
    this: Ref<this>,
    column: ColumnRef<S>,
    alias: A,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Record<A, f64 | null>,
    Sel,
    Grp,
    true,
    Aliases | A
  > {
    let parts = this.parts.clone();
    parts.selectItems.push({
      kind: "agg",
      fn: "avg",
      column: column,
      distinct: false,
      alias: alias,
    });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Record<A, f64 | null>,
      Sel,
      Grp,
      true,
      Aliases | A
    >(parts);
  }

  selectMin<R extends ColumnRef<S>, A extends string>(
    this: Ref<this>,
    column: R,
    alias: A,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Record<A, ColumnValue<S, R> | null>,
    Sel,
    Grp,
    true,
    Aliases | A
  > {
    let parts = this.parts.clone();
    parts.selectItems.push({
      kind: "agg",
      fn: "min",
      column: column,
      distinct: false,
      alias: alias,
    });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Record<A, ColumnValue<S, R> | null>,
      Sel,
      Grp,
      true,
      Aliases | A
    >(parts);
  }

  selectMax<R extends ColumnRef<S>, A extends string>(
    this: Ref<this>,
    column: R,
    alias: A,
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O & Record<A, ColumnValue<S, R> | null>,
    Sel,
    Grp,
    true,
    Aliases | A
  > {
    let parts = this.parts.clone();
    parts.selectItems.push({
      kind: "agg",
      fn: "max",
      column: column,
      distinct: false,
      alias: alias,
    });
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O & Record<A, ColumnValue<S, R> | null>,
      Sel,
      Grp,
      true,
      Aliases | A
    >(parts);
  }

  distinct(
    this: Ref<this>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    let parts = this.parts.clone();
    parts.distinct = true;
    parts.distinctOn = [];
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  // Postgres DISTINCT ON (...); throws TypeError on SQLite and MySQL, which do not support it.
  distinctOn(
    this: Ref<this>,
    columns: ColumnRef<S>[],
  ): SelectQueryBuilder<
    DB,
    S,
    TB,
    O,
    Sel,
    Grp,
    HasGroup,
    Aliases
  > throws TypeError {
    if (this.parts.dialect !== "postgres")
      throw new TypeError(
        "distinctOn() is only supported for the postgres dialect",
      );
    if (columns.length === 0)
      throw new TypeError("distinctOn() requires at least one column");
    let parts = this.parts.clone();
    parts.distinct = false;
    parts.distinctOn = [];
    for (const c of columns) parts.distinctOn.push(c);
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  innerJoin<J extends keyof DB>(
    this: Ref<this>,
    table: J,
    left: ColumnRef<S & Record<J, DB[J]>>,
    right: ColumnRef<S & Record<J, DB[J]>>,
  ): SelectQueryBuilder<
    DB,
    S & Record<J, DB[J]>,
    TB,
    O,
    Sel,
    Grp,
    HasGroup,
    Aliases
  > {
    let parts = this.parts.clone();
    parts.joins.push({ kind: "inner", table: table, left: left, right: right });
    return new SelectQueryBuilder<
      DB,
      S & Record<J, DB[J]>,
      TB,
      O,
      Sel,
      Grp,
      HasGroup,
      Aliases
    >(parts);
  }

  // A left join's columns are null where no row of `table` matched.
  leftJoin<J extends keyof DB>(
    this: Ref<this>,
    table: J,
    left: ColumnRef<S & Record<J, DB[J]>>,
    right: ColumnRef<S & Record<J, DB[J]>>,
  ): SelectQueryBuilder<
    DB,
    S & Record<J, Nullable<DB[J]>>,
    TB,
    O,
    Sel,
    Grp,
    HasGroup,
    Aliases
  > {
    let parts = this.parts.clone();
    parts.joins.push({ kind: "left", table: table, left: left, right: right });
    return new SelectQueryBuilder<
      DB,
      S & Record<J, Nullable<DB[J]>>,
      TB,
      O,
      Sel,
      Grp,
      HasGroup,
      Aliases
    >(parts);
  }

  // Keeps the rows where the column compares so with the value; several are all required.
  where<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.whereExpr = appendAndCond(parts.whereExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  // Combines with previous conditions using OR.
  orWhere<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.whereExpr = appendOrCond(parts.whereExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  // Adds a parenthesized OR group (a = ? or b = ?), ANDed with any existing conditions.
  whereOr(
    this: Ref<this>,
    build: (eb: ConditionBuilder<S>) => ConditionBuilder<S>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    const built = build(new ConditionBuilder<S>("or"));
    if (built.tree.root < 0)
      return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
        this.parts.clone(),
      );
    let parts = this.parts.clone();
    parts.whereExpr = combineCondTrees(parts.whereExpr, built.tree, "and");
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  // Adds a grouped AND condition, ANDed with any existing conditions.
  whereAnd(
    this: Ref<this>,
    build: (eb: ConditionBuilder<S>) => ConditionBuilder<S>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    const built = build(new ConditionBuilder<S>("and"));
    if (built.tree.root < 0)
      return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
        this.parts.clone(),
      );
    let parts = this.parts.clone();
    parts.whereExpr = combineCondTrees(parts.whereExpr, built.tree, "and");
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  // Groups rows by the given columns.
  groupBy<G extends ColumnRef<S>>(
    this: Ref<this>,
    columns: G[],
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp | GroupCol<G>, true, Aliases> {
    let parts = this.parts.clone();
    for (const c of columns) parts.groupBy.push(c);
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O,
      Sel,
      Grp | GroupCol<G>,
      true,
      Aliases
    >(parts);
  }

  // Groups rows by a single column.
  groupByColumn<G extends ColumnRef<S>>(
    this: Ref<this>,
    column: G,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp | GroupCol<G>, true, Aliases> {
    let parts = this.parts.clone();
    parts.groupBy.push(column);
    return new SelectQueryBuilder<
      DB,
      S,
      TB,
      O,
      Sel,
      Grp | GroupCol<G>,
      true,
      Aliases
    >(parts);
  }

  // Filters grouped rows on a column value.
  having<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  orHaving<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.havingExpr = appendOrCond(parts.havingExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  // Filters grouped rows on an aggregate built via ExpressionBuilder (eb => eb.fn.count("id")).
  havingFn<V extends QueryValue>(
    this: Ref<this>,
    build: (eb: ExpressionBuilder<S>) => AggregateExpr<V>,
    op: ComparisonOperator,
    value: V,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    const agg = build(new ExpressionBuilder<S>());
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "aggCmp",
      fn: agg.fn,
      column: agg.column,
      distinct: agg.isDistinct,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  havingCount(
    this: Ref<this>,
    column: ColumnRef<S> | "*",
    op: ComparisonOperator,
    value: i64,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "aggCmp",
      fn: "count",
      column: column,
      distinct: false,
      op: op,
      value: value,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  havingCountDistinct(
    this: Ref<this>,
    column: ColumnRef<S>,
    op: ComparisonOperator,
    value: i64,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "aggCmp",
      fn: "count",
      column: column,
      distinct: true,
      op: op,
      value: value,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  havingSum(
    this: Ref<this>,
    column: ColumnRef<S>,
    op: ComparisonOperator,
    value: i64 | f64,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "aggCmp",
      fn: "sum",
      column: column,
      distinct: false,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  havingAvg(
    this: Ref<this>,
    column: ColumnRef<S>,
    op: ComparisonOperator,
    value: i64 | f64,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "aggCmp",
      fn: "avg",
      column: column,
      distinct: false,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  havingMin<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "aggCmp",
      fn: "min",
      column: column,
      distinct: false,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  havingMax<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.havingExpr = appendAndCond(parts.havingExpr, {
      kind: "aggCmp",
      fn: "max",
      column: column,
      distinct: false,
      op: op,
      value: v,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, true, Aliases>(parts);
  }

  orderBy(
    this: Ref<this>,
    column: ColumnRef<S> | Aliases,
    direction: OrderDirection = "asc",
    options?: OrderOptions,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    let parts = this.parts.clone();
    parts.orders.push({
      column: column,
      direction: direction,
      nulls: options?.nulls ?? null,
      unique: options?.unique ?? false,
    });
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  limit(
    this: Ref<this>,
    n: i64,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    let parts = this.parts.clone();
    parts.limit = n;
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  offset(
    this: Ref<this>,
    n: i64,
  ): SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases> {
    let parts = this.parts.clone();
    parts.offset = n;
    return new SelectQueryBuilder<DB, S, TB, O, Sel, Grp, HasGroup, Aliases>(
      parts,
    );
  }

  // Paginates an ordered and limited query past `cursor` (or from the start when null/undefined),
  // requiring a unique tie-breaker column in orderBy() and signing cursors with HMAC-SHA256.
  after(
    this: Ref<this>,
    cursor?: string | null,
    options?: CursorOptions,
  ): CursorQuery<O> throws CursorError {
    if (this.parts.orders.length === 0)
      throw new CursorError(
        "query",
        "cursor pagination requires orderBy() with a unique tie-breaker column",
      );
    let hasUnique = false;
    for (const o of this.parts.orders) if (o.unique) hasUnique = true;
    if (!hasUnique)
      throw new CursorError(
        "query",
        "cursor pagination requires a unique tie-breaker column in orderBy(..., { unique: true })",
      );
    if (this.parts.limit === null || this.parts.limit <= 0)
      throw new CursorError(
        "query",
        "cursor pagination requires a positive limit()",
      );
    if (this.parts.limit! >= 9223372036854775807)
      throw new CursorError(
        "query",
        "cursor pagination limit() must be less than 9223372036854775807",
      );
    if (this.parts.offset !== null)
      throw new CursorError(
        "query",
        "after() replaces offset(); remove offset() from the query",
      );
    const key = __secretBytes(options?.secret, this.parts.cursorSecret);
    const fingerprint = __orderFingerprint(this.parts);
    let cursorValues: QueryValue[] | null = null;
    if (cursor !== undefined && cursor !== null) {
      cursorValues = __verifyCursor(
        cursor,
        key,
        fingerprint,
        this.parts.orders.length,
      );
    }
    const pageSize = this.parts.limit!;
    const w = selectSql(this.parts, cursorValues, true, pageSize + 1);
    return new CursorQuery<O>(
      w.sql,
      w.parameters,
      this.parts.clone(),
      cursorValues,
      pageSize,
      key,
      fingerprint,
    );
  }

  compile(
    this: Ref<this>,
    ..._check: GroupingCheck<HasGroup, Sel, Grp>
  ): CompiledQuery<O> {
    const w = selectSql(this.parts, null);
    return new CompiledQuery<O>(w.sql, w.parameters);
  }

  async execute(
    this: Ref<this>,
    db: Ref<Database>,
    ..._check: GroupingCheck<HasGroup, Sel, Grp>
  ): Promise<O[]> throws DatabaseError | IoError | RowError {
    const w = selectSqlForDb(this.parts);
    return await __executeWriter<O>(db, w);
  }

  async executeTakeFirst(
    this: Ref<this>,
    db: Ref<Database>,
    ..._check: GroupingCheck<HasGroup, Sel, Grp>
  ): Promise<O | null> throws DatabaseError | IoError | RowError {
    const w = selectSqlForDb(this.parts);
    let rows = await __executeWriter<O>(db, w);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  async executeTakeFirstOrThrow(
    this: Ref<this>,
    db: Ref<Database>,
    ..._check: GroupingCheck<HasGroup, Sel, Grp>
  ): Promise<O> throws DatabaseError | IoError | RowError {
    const w = selectSqlForDb(this.parts);
    let rows = await __executeWriter<O>(db, w);
    let first = rows.splice(0, 1);
    const row = first.pop();
    if (row === null) throw new RowError("query returned no rows");
    return row;
  }
}

export class InsertQueryBuilder<DB, T extends keyof DB, O = {}> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  // Adds a row to insert; a field the row leaves out is the column's default. Every row names the
  // same columns as the first.
  values(
    this: Ref<this>,
    row: Partial<DB[T]>,
  ): InsertQueryBuilder<DB, T, O> throws TypeError {
    let parts = this.parts.clone();
    let names: string[] = [];
    let values: QueryValue[] = [];
    for (const [k, v] of Object.entries(row)) {
      if (v === undefined) continue;
      const value: QueryValue = v;
      names.push(k);
      values.push(value);
    }
    if (parts.rows.length === 0) parts.names = names;
    else if (names.join(",") !== parts.names.join(","))
      throw new TypeError(
        "each row inserted names the same columns as the first: " +
          parts.names.join(", "),
      );
    parts.rows.push(values);
    return new InsertQueryBuilder<DB, T, O>(parts);
  }

  // Adds an ON CONFLICT clause (doNothing, doUpdateSet, or doUpdateSetExcluded).
  onConflict(
    this: Ref<this>,
    build: (oc: OnConflictBuilder<DB, T>) => OnConflictClause,
  ): InsertQueryBuilder<DB, T, O> {
    const clause = build(new OnConflictBuilder<DB, T>());
    let parts = this.parts.clone();
    parts.onConflict = clause.spec.clone();
    return new InsertQueryBuilder<DB, T, O>(parts);
  }

  // Returns the named columns from each inserted row.
  returning<C extends keyof DB[T]>(
    this: Ref<this>,
    columns: C[],
  ): InsertQueryBuilder<DB, T, O & RowSelection<DB[T], C>> {
    let parts = this.parts.clone();
    for (const c of columns) parts.returning.push(c);
    return new InsertQueryBuilder<DB, T, O & RowSelection<DB[T], C>>(parts);
  }

  // Returns every column of each inserted row.
  returningAll(this: Ref<this>): InsertQueryBuilder<DB, T, O & DB[T]> {
    let parts = this.parts.clone();
    parts.returning.push("*");
    return new InsertQueryBuilder<DB, T, O & DB[T]>(parts);
  }

  compile(this: Ref<this>): CompiledQuery<O> throws TypeError {
    const w = insertSql(this.parts);
    return new CompiledQuery<O>(w.sql, w.parameters);
  }

  async execute(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O[]> throws TypeError | DatabaseError | IoError | RowError {
    let dbParts = this.parts.clone();
    if (dbParts.dialect === "postgres") dbParts.dialect = "sqlite";
    const w = insertSql(dbParts);
    return await __executeWriter<O>(db, w);
  }

  // Runs the insert on MySQL or SQLite and returns affectedRows and the generated insertId
  // in place of RETURNING. For concurrent MySQL pools, prefer Pool.runQuery(q.compile()).
  async executeInsert(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<InsertResult> throws
    TypeError | DatabaseError | IoError | RowError {
    if (this.parts.dialect === "postgres") {
      throw new TypeError(
        "executeInsert() is for mysql and sqlite; on postgres use returning([...])",
      );
    }
    const w = insertSql(this.parts);
    let params: DbValue[] = [];
    for (const p of w.parameters) params.push(p.clone());
    const affectedRows = await __dbExecute(db, w.sql, params);
    const idSql =
      this.parts.dialect === "mysql"
        ? "select last_insert_id() as id"
        : "select last_insert_rowid() as id";
    const rows = await __dbQuery<{ id: i64 }>(db, idSql, []);
    const insertId = rows.length > 0 ? rows[0]!.id : 0;
    return { insertId: insertId, affectedRows: affectedRows };
  }

  // Runs the insert on MySQL or SQLite and returns the generated insertId.
  async executeInsertId(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<i64> throws TypeError | DatabaseError | IoError | RowError {
    const res = await this.executeInsert(db);
    return res.insertId;
  }

  async executeTakeFirst(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O | null> throws TypeError | DatabaseError | IoError | RowError {
    let rows = await this.execute(db);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  async executeTakeFirstOrThrow(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O> throws TypeError | DatabaseError | IoError | RowError {
    const row = await this.executeTakeFirst(db);
    if (row === null) throw new RowError("query returned no rows");
    return row;
  }
}

export class UpdateQueryBuilder<DB, T extends keyof DB, O = {}> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  // The columns to change, from the fields `values` has.
  set(this: Ref<this>, values: Partial<DB[T]>): UpdateQueryBuilder<DB, T, O> {
    let parts = this.parts.clone();
    for (const [k, v] of Object.entries(values)) {
      if (v === undefined) continue;
      const value: QueryValue = v;
      parts.names.push(k);
      parts.assigned.push(value);
    }
    return new UpdateQueryBuilder<DB, T, O>(parts);
  }

  // One column to change, which may be set to null.
  setColumn<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    value: DB[T][C],
  ): UpdateQueryBuilder<DB, T, O> {
    let parts = this.parts.clone();
    parts.names.push(column);
    const v: QueryValue = value;
    parts.assigned.push(v);
    return new UpdateQueryBuilder<DB, T, O>(parts);
  }

  where<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    op: ComparisonOperator,
    value: DB[T][C],
  ): UpdateQueryBuilder<DB, T, O> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.whereExpr = appendAndCond(parts.whereExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new UpdateQueryBuilder<DB, T, O>(parts);
  }

  orWhere<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    op: ComparisonOperator,
    value: DB[T][C],
  ): UpdateQueryBuilder<DB, T, O> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.whereExpr = appendOrCond(parts.whereExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new UpdateQueryBuilder<DB, T, O>(parts);
  }

  whereOr(
    this: Ref<this>,
    build: (
      eb: ConditionBuilder<Record<T, DB[T]>>,
    ) => ConditionBuilder<Record<T, DB[T]>>,
  ): UpdateQueryBuilder<DB, T, O> {
    const built = build(new ConditionBuilder<Record<T, DB[T]>>("or"));
    if (built.tree.root < 0)
      return new UpdateQueryBuilder<DB, T, O>(this.parts.clone());
    let parts = this.parts.clone();
    parts.whereExpr = combineCondTrees(parts.whereExpr, built.tree, "and");
    return new UpdateQueryBuilder<DB, T, O>(parts);
  }

  // Returns the named columns from each updated row.
  returning<C extends keyof DB[T]>(
    this: Ref<this>,
    columns: C[],
  ): UpdateQueryBuilder<DB, T, O & RowSelection<DB[T], C>> {
    let parts = this.parts.clone();
    for (const c of columns) parts.returning.push(c);
    return new UpdateQueryBuilder<DB, T, O & RowSelection<DB[T], C>>(parts);
  }

  // Returns every column of each updated row.
  returningAll(this: Ref<this>): UpdateQueryBuilder<DB, T, O & DB[T]> {
    let parts = this.parts.clone();
    parts.returning.push("*");
    return new UpdateQueryBuilder<DB, T, O & DB[T]>(parts);
  }

  compile(this: Ref<this>): CompiledQuery<O> throws TypeError {
    const w = updateSql(this.parts);
    return new CompiledQuery<O>(w.sql, w.parameters);
  }

  async execute(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O[]> throws TypeError | DatabaseError | IoError | RowError {
    let dbParts = this.parts.clone();
    if (dbParts.dialect === "postgres") dbParts.dialect = "sqlite";
    const w = updateSql(dbParts);
    return await __executeWriter<O>(db, w);
  }

  async executeTakeFirst(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O | null> throws TypeError | DatabaseError | IoError | RowError {
    let rows = await this.execute(db);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  async executeTakeFirstOrThrow(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O> throws TypeError | DatabaseError | IoError | RowError {
    const row = await this.executeTakeFirst(db);
    if (row === null) throw new RowError("query returned no rows");
    return row;
  }
}

export class DeleteQueryBuilder<DB, T extends keyof DB, O = {}> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  where<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    op: ComparisonOperator,
    value: DB[T][C],
  ): DeleteQueryBuilder<DB, T, O> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.whereExpr = appendAndCond(parts.whereExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new DeleteQueryBuilder<DB, T, O>(parts);
  }

  orWhere<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    op: ComparisonOperator,
    value: DB[T][C],
  ): DeleteQueryBuilder<DB, T, O> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.whereExpr = appendOrCond(parts.whereExpr, {
      kind: "cmp",
      column: column,
      op: op,
      value: v,
    });
    return new DeleteQueryBuilder<DB, T, O>(parts);
  }

  whereOr(
    this: Ref<this>,
    build: (
      eb: ConditionBuilder<Record<T, DB[T]>>,
    ) => ConditionBuilder<Record<T, DB[T]>>,
  ): DeleteQueryBuilder<DB, T, O> {
    const built = build(new ConditionBuilder<Record<T, DB[T]>>("or"));
    if (built.tree.root < 0)
      return new DeleteQueryBuilder<DB, T, O>(this.parts.clone());
    let parts = this.parts.clone();
    parts.whereExpr = combineCondTrees(parts.whereExpr, built.tree, "and");
    return new DeleteQueryBuilder<DB, T, O>(parts);
  }

  // Returns the named columns from each deleted row.
  returning<C extends keyof DB[T]>(
    this: Ref<this>,
    columns: C[],
  ): DeleteQueryBuilder<DB, T, O & RowSelection<DB[T], C>> {
    let parts = this.parts.clone();
    for (const c of columns) parts.returning.push(c);
    return new DeleteQueryBuilder<DB, T, O & RowSelection<DB[T], C>>(parts);
  }

  // Returns every column of each deleted row.
  returningAll(this: Ref<this>): DeleteQueryBuilder<DB, T, O & DB[T]> {
    let parts = this.parts.clone();
    parts.returning.push("*");
    return new DeleteQueryBuilder<DB, T, O & DB[T]>(parts);
  }

  compile(this: Ref<this>): CompiledQuery<O> throws TypeError {
    const w = deleteSql(this.parts);
    return new CompiledQuery<O>(w.sql, w.parameters);
  }

  async execute(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O[]> throws TypeError | DatabaseError | IoError | RowError {
    let dbParts = this.parts.clone();
    if (dbParts.dialect === "postgres") dbParts.dialect = "sqlite";
    const w = deleteSql(dbParts);
    return await __executeWriter<O>(db, w);
  }

  async executeTakeFirst(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O | null> throws TypeError | DatabaseError | IoError | RowError {
    let rows = await this.execute(db);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  async executeTakeFirstOrThrow(
    this: Ref<this>,
    db: Ref<Database>,
  ): Promise<O> throws TypeError | DatabaseError | IoError | RowError {
    const row = await this.executeTakeFirst(db);
    if (row === null) throw new RowError("query returned no rows");
    return row;
  }
}

// Queries over the tables `DB` maps names to row types, checked against them while compiling.
export class Kysely<DB> {
  dialect: Dialect;
  cursorSecret: u8[] | null;
  constructor(options: KyselyOptions) {
    this.dialect = options.dialect;
    const s = options.cursorSecret;
    this.cursorSecret =
      s === undefined
        ? null
        : typeof s === "string"
          ? new TextEncoder().encode(s)
          : s.clone();
  }

  selectFrom<T extends keyof DB>(
    this: Ref<this>,
    table: T,
  ): SelectQueryBuilder<DB, Record<T, DB[T]>, T, {}> {
    return new SelectQueryBuilder<DB, Record<T, DB[T]>, T, {}>(
      parts(this.dialect, table, this.cursorSecret.clone()),
    );
  }

  insertInto<T extends keyof DB>(
    this: Ref<this>,
    table: T,
  ): InsertQueryBuilder<DB, T> {
    return new InsertQueryBuilder<DB, T>(parts(this.dialect, table));
  }

  updateTable<T extends keyof DB>(
    this: Ref<this>,
    table: T,
  ): UpdateQueryBuilder<DB, T> {
    return new UpdateQueryBuilder<DB, T>(parts(this.dialect, table));
  }

  deleteFrom<T extends keyof DB>(
    this: Ref<this>,
    table: T,
  ): DeleteQueryBuilder<DB, T> {
    return new DeleteQueryBuilder<DB, T>(parts(this.dialect, table));
  }
}
