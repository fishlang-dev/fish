import { hmac, timingSafeEqual } from "crypto";
import {
  query as __dbQuery,
  DatabaseError,
  RowError,
  type Database,
  type DbValue,
} from "std:db";

// A value a compiled query passes as a parameter, as std:postgres and std:sqlite bind them.
export type QueryValue = null | boolean | i64 | f64 | string | u8[];

// Whose SQL a query compiles to: `$1` parameters for Postgres, `?` for SQLite.
export type Dialect = "postgres" | "sqlite";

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
// A table a left join reads, each column null where no row matched.
export type Nullable<T> = { [P in keyof T]: T[P] | null };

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

type Condition = { column: string; op: string; value: QueryValue };
type Join = { kind: string; table: string; left: string; right: string };
type Order = {
  column: string;
  direction: OrderDirection;
  nulls: NullsOrder | null;
  unique: boolean;
};

// What a query has been given so far, rendered once it is compiled. An insert's column names and
// each row's values are `names` and `rows`; an update's are `names` and `assigned`.
type Parts = {
  dialect: Dialect;
  cursorSecret: u8[] | null;
  table: string;
  columns: string[];
  joins: Join[];
  conditions: Condition[];
  orders: Order[];
  limit: i64 | null;
  offset: i64 | null;
  names: string[];
  rows: QueryValue[][];
  assigned: QueryValue[];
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
    columns: [],
    joins: [],
    conditions: [],
    orders: [],
    limit: null,
    offset: null,
    names: [],
    rows: [],
    assigned: [],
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

// An identifier double-quoted, a `table.column` reference part by part.
function quoted(name: string): string {
  return name
    .split(".")
    .map((p) => '"' + p.replaceAll('"', '""') + '"')
    .join(".");
}

function conditionsBody(w: Mut<Writer>, parts: Ref<Parts>): void {
  let first = true;
  for (const c of parts.conditions) {
    if (!first) w.text(" and ");
    first = false;
    w.text(quoted(c.column) + " " + c.op + " ");
    w.value(c.value.clone());
  }
}

function conditions(w: Mut<Writer>, parts: Ref<Parts>): void {
  if (parts.conditions.length === 0) return;
  w.text(" where ");
  conditionsBody(w, parts);
}

function selectSql(
  parts: Ref<Parts>,
  cursorValues: Ref<QueryValue[] | null>,
  explicitNulls: boolean = false,
  limitOverride: i64 | null = null,
): Writer {
  let w = new Writer(parts.dialect);
  w.text(
    "select " +
      (parts.columns.length === 0
        ? "*"
        : parts.columns
            .map((c) =>
              c === "*"
                ? c
                : c.endsWith(".*")
                  ? quoted(c.slice(0, (c.length as i64) - 2)) + ".*"
                  : quoted(c),
            )
            .join(", ")),
  );
  w.text(" from " + quoted(parts.table));
  for (const j of parts.joins)
    w.text(
      " " +
        j.kind +
        " join " +
        quoted(j.table) +
        " on " +
        quoted(j.left) +
        " = " +
        quoted(j.right),
    );
  if (cursorValues === null) {
    conditions(w, parts);
  } else if (parts.conditions.length === 0) {
    w.text(" where ");
    writeKeysetAfter(w, parts.orders, cursorValues);
  } else {
    w.text(" where (");
    conditionsBody(w, parts);
    w.text(") and (");
    writeKeysetAfter(w, parts.orders, cursorValues);
    w.text(")");
  }
  let firstOrder = true;
  for (const o of parts.orders) {
    const nulls = o.nulls ?? (explicitNulls ? "last" : null);
    w.text(
      (firstOrder ? " order by " : ", ") +
        quoted(o.column) +
        " " +
        o.direction +
        (nulls !== null ? " nulls " + nulls : ""),
    );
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
      "a cursor secret needs at least 16 bytes, this has " +
        String(key.length),
    );
  return key;
}

function __cursorMac(key: Ref<u8[]>, body: string): u8[] {
  const enc = new TextEncoder();
  return hmac(
    "sha256",
    key.clone(),
    enc.encode("fish-cursor\u{0}" + body),
  );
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
      throw new CursorError("malformed", "the cursor's boolean key is malformed");
    return val;
  }
  if (tag === "s") {
    if (typeof val !== "string")
      throw new CursorError("malformed", "the cursor's string key is malformed");
    return val;
  }
  if (tag === "i") {
    if (typeof val !== "string" || !/^-?[0-9]+$/.test(val))
      throw new CursorError("malformed", "the cursor's integer key is malformed");
    const parsed = parseInt(val);
    if (parsed === null)
      throw new CursorError("malformed", "the cursor's integer key is out of range");
    return parsed;
  }
  if (tag === "f") {
    if (typeof val !== "number")
      throw new CursorError("malformed", "the cursor's float key is malformed");
    if (!__isFinite(val))
      throw new CursorError("malformed", "the cursor's float key must be finite");
    return val;
  }
  if (tag === "u") {
    if (typeof val !== "string" || !/^[A-Za-z0-9_-]*$/.test(val))
      throw new CursorError("malformed", "the cursor's bytes key is malformed");
    try {
      return u8.fromBase64(val, { alphabet: "base64url" });
    } catch (e) {
      throw new CursorError("malformed", "the cursor's bytes key isn't base64url");
    }
  }
  throw new CursorError("malformed", "the cursor has an unknown key tag '" + tag + "'");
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
  if (pos >= len)
    throw new CursorError("query", "unexpected end of row JSON");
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
  if (i === pos)
    throw new CursorError("query", "unexpected token in row JSON");
  return i;
}

// Scans top-level fields of a JSON object as raw JSON slices so integer tokens keep full 64-bit
// i64 precision instead of rounding through f64 in JSON.parse.
function __parseRowJsonFields(text: string): Map<string, string> throws CursorError {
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
      bytes.push((el as i64) as u8);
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
    throw new CursorError("malformed", "the cursor's signature isn't base64url");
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
    throw new CursorError("malformed", "the cursor's body must be a JSON object");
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
  const col = quoted(order.column);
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
  const col = quoted(order.column);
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
  const rest = idx + 1 < orders.length && canMatchAfter(orders, values, idx + 1);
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
  ): Promise<CursorPage<O>> throws CursorError | DatabaseError | IoError | RowError {
    // std:db takes ? placeholders and numbers them for Postgres itself.
    let dbParts = this.parts.clone();
    dbParts.dialect = "sqlite";
    const w = selectSql(
      dbParts,
      this.cursorValues,
      true,
      this.pageSize + 1,
    );
    let params: DbValue[] = [];
    for (const p of w.parameters) params.push(p.clone());
    const rows = await __dbQuery<O>(db, w.sql, params);
    return this.fromRows(rows);
  }
}

export class SelectQueryBuilder<DB, S, TB, O> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  // Adds columns to the rows the query gives, each under its own name.
  select<C extends ColumnRef<S>>(
    this: Ref<this>,
    columns: C[],
  ): SelectQueryBuilder<DB, S, TB, O & Selection<S, C>> {
    let parts = this.parts.clone();
    for (const c of columns) parts.columns.push(c);
    return new SelectQueryBuilder<DB, S, TB, O & Selection<S, C>>(parts);
  }

  // Adds every column of the table the query selects from.
  selectAll(this: Ref<this>): SelectQueryBuilder<DB, S, TB, O & S[TB]> {
    let parts = this.parts.clone();
    parts.columns.push(parts.table + ".*");
    return new SelectQueryBuilder<DB, S, TB, O & S[TB]>(parts);
  }

  innerJoin<J extends keyof DB>(
    this: Ref<this>,
    table: J,
    left: ColumnRef<S & Record<J, DB[J]>>,
    right: ColumnRef<S & Record<J, DB[J]>>,
  ): SelectQueryBuilder<DB, S & Record<J, DB[J]>, TB, O> {
    let parts = this.parts.clone();
    parts.joins.push({ kind: "inner", table: table, left: left, right: right });
    return new SelectQueryBuilder<DB, S & Record<J, DB[J]>, TB, O>(parts);
  }

  // A left join's columns are null where no row of `table` matched.
  leftJoin<J extends keyof DB>(
    this: Ref<this>,
    table: J,
    left: ColumnRef<S & Record<J, DB[J]>>,
    right: ColumnRef<S & Record<J, DB[J]>>,
  ): SelectQueryBuilder<DB, S & Record<J, Nullable<DB[J]>>, TB, O> {
    let parts = this.parts.clone();
    parts.joins.push({ kind: "left", table: table, left: left, right: right });
    return new SelectQueryBuilder<DB, S & Record<J, Nullable<DB[J]>>, TB, O>(
      parts,
    );
  }

  // Keeps the rows where the column compares so with the value; several are all required.
  where<R extends ColumnRef<S>>(
    this: Ref<this>,
    column: R,
    op: ComparisonOperator,
    value: ColumnValue<S, R>,
  ): SelectQueryBuilder<DB, S, TB, O> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.conditions.push({ column: column, op: op, value: v });
    return new SelectQueryBuilder<DB, S, TB, O>(parts);
  }

  orderBy(
    this: Ref<this>,
    column: ColumnRef<S>,
    direction: OrderDirection = "asc",
    options?: OrderOptions,
  ): SelectQueryBuilder<DB, S, TB, O> {
    let parts = this.parts.clone();
    parts.orders.push({
      column: column,
      direction: direction,
      nulls: options?.nulls ?? null,
      unique: options?.unique ?? false,
    });
    return new SelectQueryBuilder<DB, S, TB, O>(parts);
  }

  limit(this: Ref<this>, n: i64): SelectQueryBuilder<DB, S, TB, O> {
    let parts = this.parts.clone();
    parts.limit = n;
    return new SelectQueryBuilder<DB, S, TB, O>(parts);
  }

  offset(this: Ref<this>, n: i64): SelectQueryBuilder<DB, S, TB, O> {
    let parts = this.parts.clone();
    parts.offset = n;
    return new SelectQueryBuilder<DB, S, TB, O>(parts);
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

  compile(this: Ref<this>): CompiledQuery<O> {
    const w = selectSql(this.parts, null);
    return new CompiledQuery<O>(w.sql, w.parameters);
  }
}

export class InsertQueryBuilder<DB, T extends keyof DB> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  // Adds a row to insert; a field the row leaves out is the column's default. Every row names the
  // same columns as the first.
  values(
    this: Ref<this>,
    row: Partial<DB[T]>,
  ): InsertQueryBuilder<DB, T> throws TypeError {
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
    return new InsertQueryBuilder<DB, T>(parts);
  }

  compile(this: Ref<this>): CompiledQuery<{}> throws TypeError {
    if (this.parts.rows.length === 0)
      throw new TypeError("an insert needs a row; add one with values()");
    let w = new Writer(this.parts.dialect);
    w.text("insert into " + quoted(this.parts.table));
    if (this.parts.names.length === 0) w.text(" default values");
    else {
      w.text(
        " (" + this.parts.names.map((n) => quoted(n)).join(", ") + ") values ",
      );
      let first = true;
      for (const row of this.parts.rows) {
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
    return new CompiledQuery<{}>(w.sql, w.parameters);
  }
}

export class UpdateQueryBuilder<DB, T extends keyof DB> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  // The columns to change, from the fields `values` has.
  set(this: Ref<this>, values: Partial<DB[T]>): UpdateQueryBuilder<DB, T> {
    let parts = this.parts.clone();
    for (const [k, v] of Object.entries(values)) {
      if (v === undefined) continue;
      const value: QueryValue = v;
      parts.names.push(k);
      parts.assigned.push(value);
    }
    return new UpdateQueryBuilder<DB, T>(parts);
  }

  // One column to change, which may be set to null.
  setColumn<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    value: DB[T][C],
  ): UpdateQueryBuilder<DB, T> {
    let parts = this.parts.clone();
    parts.names.push(column);
    const v: QueryValue = value;
    parts.assigned.push(v);
    return new UpdateQueryBuilder<DB, T>(parts);
  }

  where<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    op: ComparisonOperator,
    value: DB[T][C],
  ): UpdateQueryBuilder<DB, T> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.conditions.push({ column: column, op: op, value: v });
    return new UpdateQueryBuilder<DB, T>(parts);
  }

  compile(this: Ref<this>): CompiledQuery<{}> throws TypeError {
    if (this.parts.names.length === 0)
      throw new TypeError(
        "an update needs a column to set; add one with set()",
      );
    let w = new Writer(this.parts.dialect);
    w.text("update " + quoted(this.parts.table) + " set ");
    // A null value is an element like any other, so the values are read by looping, not by index.
    let i: usize = 0;
    for (const v of this.parts.assigned) {
      if (i > 0) w.text(", ");
      w.text(quoted(this.parts.names[i]!) + " = ");
      w.value(v.clone());
      i++;
    }
    conditions(w, this.parts);
    return new CompiledQuery<{}>(w.sql, w.parameters);
  }
}

export class DeleteQueryBuilder<DB, T extends keyof DB> {
  parts: Parts;
  constructor(parts: Parts) {
    this.parts = parts;
  }

  where<C extends keyof DB[T]>(
    this: Ref<this>,
    column: C,
    op: ComparisonOperator,
    value: DB[T][C],
  ): DeleteQueryBuilder<DB, T> {
    let parts = this.parts.clone();
    const v: QueryValue = value;
    parts.conditions.push({ column: column, op: op, value: v });
    return new DeleteQueryBuilder<DB, T>(parts);
  }

  compile(this: Ref<this>): CompiledQuery<{}> {
    let w = new Writer(this.parts.dialect);
    w.text("delete from " + quoted(this.parts.table));
    conditions(w, this.parts);
    return new CompiledQuery<{}>(w.sql, w.parameters);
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
