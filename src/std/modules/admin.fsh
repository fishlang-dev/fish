// Admin UI derived from table types, imported as std:admin: list, create, edit, and delete
// pages over any std:db Database, gated by authentication, role checks, and CSRF tokens.
import { type FieldInfo } from "std:comptime";
import { hmac, randomBytes, timingSafeEqual } from "std:crypto";
import {
  DatabaseError,
  type Database,
  type DbValue,
  type Dialect,
} from "std:db";

export type AdminFieldType =
  | "string"
  | "text"
  | "integer"
  | "float"
  | "boolean";

export type AdminColumn = {
  name: string;
  label: string;
  type: AdminFieldType;
  nullable: boolean;
  primaryKey: boolean;
  autoIncrement: boolean;
  readOnly: boolean;
  searchable: boolean;
  options: string[];
};

export type AdminTableOptions = {
  label?: string;
  primaryKey?: string;
  autoIncrement?: boolean;
  readOnly?: string[];
  searchable?: string[];
  textFields?: string[];
  pageSize?: i64;
};

export type AdminTable = {
  name: string;
  label: string;
  primaryKey: string;
  columns: AdminColumn[];
  pageSize: i64;
};

export type AdminUser = {
  id: string;
  name?: string;
  roles: string[];
};

export type AdminAuthFn = (req: Request) => Promise<AdminUser | null>;

export type AdminOptions = {
  basePath?: string;
  title?: string;
  auth: AdminAuthFn;
  roles: string[];
  loginUrl?: string;
  csrfSecret?: string;
  csrfCookieName?: string;
  pageSize?: i64;
};

// --- Escaping & Formatting Helpers ---

export function escapeHtml(s: string): string {
  let out = "";
  for (let i: i64 = 0; i < (s.length as i64); i++) {
    const ch = s.charAt(i);
    if (ch === "&") out += "&amp;";
    else if (ch === "<") out += "&lt;";
    else if (ch === ">") out += "&gt;";
    else if (ch === '"') out += "&quot;";
    else if (ch === "'") out += "&#39;";
    else out += ch;
  }
  return out;
}

function humanizeName(name: Ref<string>): string {
  if (name.length === 0) return "";
  let words: string[] = [];
  let cur = "";
  for (let i: i64 = 0; i < (name.length as i64); i++) {
    const ch = name.charAt(i);
    if (ch === "_" || ch === "-" || ch === " ") {
      if (cur.length > 0) {
        words.push(cur);
        cur = "";
      }
      continue;
    }
    const isUpper = ch >= "A" && ch <= "Z";
    if (isUpper && cur.length > 0) {
      const prev = cur.charAt((cur.length as i64) - 1);
      if (prev >= "a" && prev <= "z") {
        words.push(cur);
        cur = ch;
        continue;
      }
    }
    cur += ch;
  }
  if (cur.length > 0) words.push(cur);
  let out = "";
  for (let i: usize = 0; i < words.length; i++) {
    const w = words[i]!;
    if (i > 0) out += " ";
    if (w.toLowerCase() === "id") out += "ID";
    else out += w.charAt(0).toUpperCase() + w.slice(1).toLowerCase();
  }
  return out;
}

function toSnakeCase(name: Ref<string>): string {
  let out = "";
  for (let i: i64 = 0; i < (name.length as i64); i++) {
    const ch = name.charAt(i);
    const isUpper = ch >= "A" && ch <= "Z";
    if (isUpper && i > 0) {
      const prev = name.charAt(i - 1);
      if ((prev >= "a" && prev <= "z") || (prev >= "0" && prev <= "9"))
        out += "_";
    }
    out += ch.toLowerCase();
  }
  return out;
}

function normalizeBasePath(raw: string | undefined): string {
  if (raw === undefined || raw === "" || raw === "/") return "";
  let p = raw.startsWith("/") ? raw.clone() : "/" + raw;
  while (p.length > 1 && p.endsWith("/")) p = p.slice(0, (p.length as i64) - 1);
  return p === "/" ? "" : p;
}

function quoteIdent(name: Ref<string>, dialect: Dialect): string {
  if (dialect === "mysql") return "`" + name.replaceAll("`", "``") + "`";
  return '"' + name.replaceAll('"', '""') + '"';
}

function urlPart(s: Ref<string>): string {
  try {
    return encodeURIComponent(s.clone());
  } catch (e) {
    return s.clone();
  }
}

function queryParamsOf(url: Ref<string>): URLSearchParams {
  const q = url.indexOf("?");
  if (q < 0) return new URLSearchParams("");
  const hash = url.indexOf("#", q);
  const raw = hash < 0 ? url.slice(q + 1) : url.slice(q + 1, hash);
  return new URLSearchParams(raw);
}

// --- Table Schema Derivation ---

type RawColumnSpec = {
  name: string;
  type: AdminFieldType;
  nullable: boolean;
  options: string[];
};

export function __rawCol(
  name: string,
  type: AdminFieldType,
  nullable: boolean,
  options: string[],
): RawColumnSpec {
  return { name, type, nullable, options };
}

export function __buildAdminTable(
  name: string,
  rawColumns: RawColumnSpec[],
  options?: AdminTableOptions,
): AdminTable {
  assert(name.length > 0, "admin table name cannot be empty");
  assert(
    rawColumns.length > 0,
    "admin table '" + name + "' must have at least one column",
  );

  let pkName = options?.primaryKey ?? "";
  if (pkName === "") {
    for (const c of rawColumns) {
      if (c.name === "id") {
        pkName = "id";
        break;
      }
    }
    if (pkName === "") pkName = rawColumns[0]!.name.clone();
  }

  let hasPk = false;
  for (const c of rawColumns) {
    if (c.name === pkName) {
      hasPk = true;
      break;
    }
  }
  assert(
    hasPk,
    "admin table '" + name + "' has no column matching primaryKey '" + pkName + "'",
  );

  const roList = options?.readOnly ?? [];
  const searchList = options?.searchable;
  const textList = options?.textFields ?? [];
  const optPageSize = options?.pageSize ?? 20;
  const pageSize = optPageSize > 0 ? optPageSize : 20;

  let columns: AdminColumn[] = [];
  for (const c of rawColumns) {
    const isPk = c.name === pkName;
    let colType: AdminFieldType = c.type;
    if (colType === "string" && textList.includes(c.name)) colType = "text";
    const autoInc =
      isPk &&
      (options?.autoIncrement ?? (c.name === "id" && colType === "integer"));
    const isReadOnly = isPk || roList.includes(c.name);
    const isSearchable =
      searchList !== undefined
        ? searchList.includes(c.name)
        : colType === "string" || colType === "text";
    columns.push({
      name: c.name.clone(),
      label: humanizeName(c.name),
      type: colType,
      nullable: c.nullable,
      primaryKey: isPk,
      autoIncrement: autoInc,
      readOnly: isReadOnly,
      searchable: isSearchable,
      options: c.options.clone(),
    });
  }

  return {
    name,
    label: options?.label ?? humanizeName(name),
    primaryKey: pkName,
    columns,
    pageSize,
  };
}

function parseFieldTypeText(typeText: string): {
  type: AdminFieldType;
  nullable: boolean;
  options: string[];
} {
  const parts = typeText
    .split("|")
    .map((p) => p.trim())
    .filter((p) => p.length > 0);
  let nullable = false;
  let nonNull: string[] = [];
  for (const p of parts) {
    if (p === "null" || p === "undefined") nullable = true;
    else nonNull.push(p);
  }
  if (nonNull.length === 0) {
    return { type: "string", nullable: true, options: [] };
  }
  let allStringLiterals = true;
  let lits: string[] = [];
  for (const p of nonNull) {
    if (
      p.length >= 2 &&
      ((p.startsWith('"') && p.endsWith('"')) ||
        (p.startsWith("'") && p.endsWith("'")))
    ) {
      lits.push(p.slice(1, (p.length as i64) - 1));
    } else {
      allStringLiterals = false;
      break;
    }
  }
  if (allStringLiterals && lits.length > 0) {
    return { type: "string", nullable, options: lits };
  }
  const head = nonNull[0]!;
  if (
    head === "i8" ||
    head === "i16" ||
    head === "i32" ||
    head === "i64" ||
    head === "u8" ||
    head === "u16" ||
    head === "u32" ||
    head === "u64" ||
    head === "isize" ||
    head === "usize"
  ) {
    return { type: "integer", nullable, options: [] };
  }
  if (head === "f32" || head === "f64" || head === "number") {
    return { type: "float", nullable, options: [] };
  }
  if (head === "boolean") {
    return { type: "boolean", nullable, options: [] };
  }
  return { type: "string", nullable, options: [] };
}

// Derives an AdminTable from `comptime fieldsOf<T>()` metadata.
export function adminTableFromFields(
  name: string,
  fields: Ref<FieldInfo[]>,
  options?: AdminTableOptions,
): AdminTable {
  let raw: RawColumnSpec[] = [];
  for (const f of fields) {
    const parsed = parseFieldTypeText(f.type);
    raw.push({
      name: f.name.clone(),
      type: parsed.type,
      nullable: parsed.nullable,
      options: parsed.options,
    });
  }
  return __buildAdminTable(name, raw, options);
}

// --- @table Macro ---

function adminStrExpr(value: string): AstExpr {
  return { kind: "string", value, start: 0, end: 0 };
}

function adminBoolExpr(value: boolean): AstExpr {
  return { kind: "bool", value, start: 0, end: 0 };
}

function adminFieldFromAst(
  t: Ref<AstType>,
  optional: boolean,
): { type: AdminFieldType; nullable: boolean; options: string[] } {
  let nullable = optional;
  let members: AstType[] = [];
  if (t.kind === "union") {
    for (const m of t.types) {
      if (m.kind === "ref" && (m.name === "null" || m.name === "undefined"))
        nullable = true;
      else if (m.kind === "literal" && m.value.kind === "null")
        nullable = true;
      else members.push(m.clone());
    }
  } else {
    members.push(t.clone());
  }

  if (members.length === 0) {
    return { type: "string", nullable: true, options: [] };
  }

  let allStrLit = true;
  let opts: string[] = [];
  for (const m of members) {
    if (m.kind === "literal" && m.value.kind === "string") {
      opts.push(m.value.value.clone());
    } else {
      allStrLit = false;
      break;
    }
  }
  if (allStrLit && opts.length > 0) {
    return { type: "string", nullable, options: opts };
  }

  const head = members[0]!.clone();
  let name = "";
  if (head.kind === "ref") name = head.name.clone();
  if (
    name === "i8" ||
    name === "i16" ||
    name === "i32" ||
    name === "i64" ||
    name === "u8" ||
    name === "u16" ||
    name === "u32" ||
    name === "u64" ||
    name === "isize" ||
    name === "usize"
  ) {
    return { type: "integer", nullable, options: [] };
  }
  if (name === "f32" || name === "f64" || name === "number") {
    return { type: "float", nullable, options: [] };
  }
  if (name === "boolean") {
    return { type: "boolean", nullable, options: [] };
  }
  return { type: "string", nullable, options: [] };
}

function adminArrayExpr(elements: AstExpr[]): AstExpr {
  let e = quote`[]`;
  if (e.kind === "array") {
    for (const x of elements) e.elements.push(x.clone());
  }
  return e;
}

function buildColumnsExpr(specs: Ref<RawColumnSpec[]>): AstExpr {
  let elems: AstExpr[] = [];
  for (const s of specs) {
    let optElems: AstExpr[] = [];
    for (const o of s.options) optElems.push(adminStrExpr(o));
    const optsArr = adminArrayExpr(optElems);
    const colName = adminStrExpr(s.name);
    const colType = adminStrExpr(s.type);
    const colNull = adminBoolExpr(s.nullable);
    elems.push(
      quote`__rawCol(${colName}, ${colType}, ${colNull}, ${optsArr})`,
    );
  }
  return adminArrayExpr(elems);
}

// @table("users") on a class, object type alias, or interface derives an AdminTable schema at
// compile time: a class gets `static adminTable(options?)`, and a type alias or interface gets
// a companion `<Name>Table(options?)` function.
export macro function table(input: AstStmt, tableName: string = ""): Ast[] {
  let specs: RawColumnSpec[] = [];
  let typeTitle = "";

  if (input.kind === "class") {
    assert(input.name !== null, "'@table' needs a named class");
    if (input.name === null) return [input];
    typeTitle = input.name;
    for (const m of input.members) {
      if (m.kind !== "field") continue;
      if (typeof m.name !== "string") continue;
      if (m.name.startsWith("#")) continue;
      let skip = false;
      for (const mod of m.modifiers) {
        if (mod === "private" || mod === "protected" || mod === "static")
          skip = true;
      }
      if (skip) continue;
      assert(
        m.type !== null,
        `'${m.name}' needs a type annotation for '@table'`,
      );
      if (m.type === null) continue;
      const info = adminFieldFromAst(m.type, m.optional);
      specs.push({
        name: m.name,
        type: info.type,
        nullable: info.nullable,
        options: info.options,
      });
    }
    assert(specs.length > 0, "'@table' class needs at least one public field");
    const sqlName = tableName.length > 0 ? tableName : toSnakeCase(typeTitle);
    const nameExpr = adminStrExpr(sqlName);
    const colsExpr = buildColumnsExpr(specs);
    const helper = quote`class X {
      static adminTable(options?: AdminTableOptions): AdminTable {
        return __buildAdminTable(${nameExpr}, ${colsExpr}, options);
      }
    }`;
    let out = input.clone();
    if (out.kind === "class" && helper.kind === "class") {
      out.members.push(helper.members[0]!.clone());
    }
    return [out];
  }

  if (input.kind === "typeAlias") {
    assert(
      input.type.kind === "object",
      "'@table' on a type alias needs an object type",
    );
    if (input.type.kind !== "object") return [input];
    typeTitle = input.name;
    for (const m of input.type.members) {
      if (m.kind !== "property") continue;
      if (typeof m.name !== "string") continue;
      assert(
        m.type !== null,
        `'${m.name}' needs a type annotation for '@table'`,
      );
      if (m.type === null) continue;
      const info = adminFieldFromAst(m.type, m.optional);
      specs.push({
        name: m.name,
        type: info.type,
        nullable: info.nullable,
        options: info.options,
      });
    }
    assert(
      specs.length > 0,
      "'@table' type alias needs at least one named field",
    );
    const sqlName = tableName.length > 0 ? tableName : toSnakeCase(typeTitle);
    const nameExpr = adminStrExpr(sqlName);
    const colsExpr = buildColumnsExpr(specs);
    const fnName = ident(typeTitle + "Table");
    const fn = quote`function ${fnName}(options?: AdminTableOptions): AdminTable {
      return __buildAdminTable(${nameExpr}, ${colsExpr}, options);
    }`;
    return [input, fn];
  }

  if (input.kind === "interface") {
    typeTitle = input.name;
    for (const m of input.members) {
      if (m.kind !== "property") continue;
      if (typeof m.name !== "string") continue;
      assert(
        m.type !== null,
        `'${m.name}' needs a type annotation for '@table'`,
      );
      if (m.type === null) continue;
      const info = adminFieldFromAst(m.type, m.optional);
      specs.push({
        name: m.name,
        type: info.type,
        nullable: info.nullable,
        options: info.options,
      });
    }
    assert(
      specs.length > 0,
      "'@table' interface needs at least one named field",
    );
    const sqlName = tableName.length > 0 ? tableName : toSnakeCase(typeTitle);
    const nameExpr = adminStrExpr(sqlName);
    const colsExpr = buildColumnsExpr(specs);
    const fnName = ident(typeTitle + "Table");
    const fn = quote`function ${fnName}(options?: AdminTableOptions): AdminTable {
      return __buildAdminTable(${nameExpr}, ${colsExpr}, options);
    }`;
    return [input, fn];
  }

  assert(
    false,
    "'@table' applies to a class, an object type alias, or an interface",
  );
  return [input];
}

// --- CSRF Token Signing & Verification ---

function signCsrfToken(token: Ref<string>, secret: Ref<string>): string {
  const sig = hmac("sha256", secret.clone(), token.clone()).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
  return token + "." + sig;
}

function verifyCsrfCookie(
  cookieVal: string | null,
  secret: Ref<string>,
): string | null {
  if (cookieVal === null) return null;
  const dot = cookieVal.lastIndexOf(".");
  if (dot <= 0) return null;
  const token = cookieVal.slice(0, dot);
  const sig = cookieVal.slice(dot + 1);
  const expected = hmac("sha256", secret.clone(), token.clone()).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
  const a = new TextEncoder().encode(sig);
  const b = new TextEncoder().encode(expected);
  if (a.length !== b.length) return null;
  return timingSafeEqual(a, b) ? token : null;
}

function ensureCsrfToken(
  req: Ref<Request>,
  secret: Ref<string>,
  cookieName: Ref<string>,
): { token: string; setCookie: string | null } {
  const existing = verifyCsrfCookie(req.cookies.get(cookieName.clone()), secret);
  if (existing !== null) return { token: existing, setCookie: null };
  const token = randomBytes(32).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
  return { token: token.clone(), setCookie: signCsrfToken(token, secret) };
}

function checkCsrfSubmission(
  req: Ref<Request>,
  form: Ref<FormData | null>,
  secret: Ref<string>,
  cookieName: Ref<string>,
): boolean {
  const expected = verifyCsrfCookie(req.cookies.get(cookieName.clone()), secret);
  if (expected === null) return false;
  let given = req.headers.get("x-csrf-token");
  if (given === null && form !== null) {
    const val = form.get("_csrf");
    if (typeof val === "string") given = val;
  }
  if (given === null) return false;
  const a = new TextEncoder().encode(given);
  const b = new TextEncoder().encode(expected);
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}

// --- Value Parsing & Formatting ---

function isStrictInt(s: Ref<string>): boolean {
  return /^-?\d+$/.test(s);
}

function isStrictFloat(s: Ref<string>): boolean {
  return /^-?(?:\d+\.?\d*|\.\d+)$/.test(s);
}

class ValidationError {
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

function parseColumnValue(
  col: Ref<AdminColumn>,
  raw: string | null,
): DbValue | ValidationError {
  const text = raw === null ? "" : raw.trim();

  if (col.type === "boolean") {
    if (
      raw === null ||
      text === "" ||
      text === "false" ||
      text === "0" ||
      text === "off" ||
      text === "no"
    ) {
      return false;
    }
    if (text === "true" || text === "1" || text === "on" || text === "yes") {
      return true;
    }
    return new ValidationError(col.label + " must be a boolean value");
  }

  if (text === "" && col.nullable) {
    return null;
  }

  if (col.type === "integer") {
    if (text === "") {
      return new ValidationError(col.label + " is required");
    }
    if (!isStrictInt(text)) {
      return new ValidationError(col.label + " must be an integer");
    }
    const n = parseInt(text);
    if (n === null) {
      return new ValidationError(col.label + " is out of integer range");
    }
    return n;
  }

  if (col.type === "float") {
    if (text === "") {
      return new ValidationError(col.label + " is required");
    }
    if (!isStrictFloat(text)) {
      return new ValidationError(col.label + " must be a number");
    }
    const n = parseFloat(text);
    if (n === null || !Number.isFinite(n)) {
      return new ValidationError(col.label + " must be a finite number");
    }
    return n;
  }

  // string or text: preserve original untrimmed content unless empty & nullable
  const strVal = raw === null ? "" : raw;
  if (col.options.length > 0) {
    if (!col.options.includes(strVal)) {
      return new ValidationError(
        col.label + " must be one of: " + col.options.join(", "),
      );
    }
  }
  return strVal;
}

function formatJsonCell(col: Ref<AdminColumn>, val: Ref<Json>): string {
  if (val === null) return "";
  if (col.type === "boolean") {
    if (typeof val === "boolean") return val ? "true" : "false";
    if (typeof val === "number") return val !== 0 ? "true" : "false";
    if (typeof val === "string")
      return val === "1" || val.toLowerCase() === "true" ? "true" : "false";
    return "false";
  }
  if (col.type === "integer") {
    if (typeof val === "number") return String(val as i64);
    if (typeof val === "string") return val.clone();
    return JSON.stringify(val);
  }
  if (col.type === "float") {
    if (typeof val === "number") return String(val);
    if (typeof val === "string") return val.clone();
    return JSON.stringify(val);
  }
  if (typeof val === "string") return val.clone();
  if (typeof val === "number") return String(val);
  if (typeof val === "boolean") return val ? "true" : "false";
  return JSON.stringify(val);
}

function isTruthyJson(val: Ref<Json>): boolean {
  if (val === null) return false;
  if (typeof val === "boolean") return val;
  if (typeof val === "number") return val !== 0;
  if (typeof val === "string")
    return val === "1" || val.toLowerCase() === "true" || val === "on";
  return false;
}

// --- Database Helpers ---

function dbHandle<D extends Database>(state: Ref<shared<AdminState<D>>>): D {
  return state.update((v) => v.db.clone());
}

async function runRows<D extends Database>(
  state: shared<AdminState<D>>,
  sql: string,
  params: DbValue[],
): Promise<Map<string, Json>[]> throws DatabaseError | IoError {
  const db = dbHandle<D>(state);
  const got = await db.rowsJson(sql, params);
  if (got instanceof DatabaseError) throw got;
  if (got instanceof IoError) throw got;
  let rows: Map<string, Json>[] = [];
  for (const text of got) {
    try {
      const parsed = JSON.parse(text);
      if (parsed instanceof Map) rows.push(parsed);
    } catch (e) {}
  }
  return rows;
}

async function runChanges<D extends Database>(
  state: shared<AdminState<D>>,
  sql: string,
  params: DbValue[],
): Promise<i64> throws DatabaseError | IoError {
  const db = dbHandle<D>(state);
  const got = await db.changes(sql, params);
  if (got instanceof DatabaseError) throw got;
  if (got instanceof IoError) throw got;
  return got;
}

async function countRows<D extends Database>(
  state: shared<AdminState<D>>,
  table: AdminTable,
  search: string,
): Promise<i64> throws DatabaseError | IoError {
  const d = state.dialect;
  const tbl = quoteIdent(table.name, d);
  let params: DbValue[] = [];
  let where = buildSearchWhere(table, search, d, params);
  const rows = await runRows<D>(
    state,
    "SELECT COUNT(*) AS count FROM " + tbl + where,
    params,
  );
  if (rows.length === 0) return 0;
  const v = rows[0]!.get("count");
  if (v === undefined || v === null) return 0;
  if (typeof v === "number") return v as i64;
  if (typeof v === "string") return parseInt(v) ?? 0;
  return 0;
}

function buildSearchWhere(
  table: Ref<AdminTable>,
  search: Ref<string>,
  dialect: Dialect,
  params: Mut<DbValue[]>,
): string {
  if (search.length === 0) return "";
  let clauses: string[] = [];
  const pattern = "%" + search + "%";
  for (const col of table.columns) {
    if (!col.searchable) continue;
    clauses.push("LOWER(" + quoteIdent(col.name, dialect) + ") LIKE LOWER(?)");
    params.push(pattern.clone());
  }
  if (clauses.length === 0) return "";
  return " WHERE (" + clauses.join(" OR ") + ")";
}

function selectColumnList(table: Ref<AdminTable>, dialect: Dialect): string {
  let parts: string[] = [];
  for (const c of table.columns) parts.push(quoteIdent(c.name, dialect));
  return parts.join(", ");
}

function primaryKeyColumn(table: Ref<AdminTable>): AdminColumn {
  for (const c of table.columns) {
    if (c.primaryKey) return c.clone();
  }
  return table.columns[0]!.clone();
}

// --- HTML Rendering ---

function htmlResponse(
  html: string,
  status: i64 = 200,
  csrfCookieName?: string,
  csrfCookieVal?: string | null,
  basePath?: string,
): Response {
  let headers = new Headers();
  headers.set("content-type", "text/html; charset=utf-8");
  headers.set("x-content-type-options", "nosniff");
  headers.set("x-frame-options", "DENY");
  headers.set("cache-control", "no-store");
  let res = new Response(html, { status, headers });
  if (
    csrfCookieName !== undefined &&
    csrfCookieVal !== undefined &&
    csrfCookieVal !== null
  ) {
    const cookiePath =
      basePath !== undefined && basePath.length > 0 ? basePath : "/";
    res.cookies.set(csrfCookieName, csrfCookieVal, {
      path: cookiePath,
      httpOnly: true,
      sameSite: "lax",
    });
  }
  return res;
}

function redirectResponse(location: string, status: i64 = 303): Response {
  let headers = new Headers();
  headers.set("location", location);
  headers.set("cache-control", "no-store");
  return new Response("", { status, headers });
}

function renderLayout(
  title: string,
  siteTitle: string,
  basePath: string,
  tables: Ref<AdminTable[]>,
  activeTable: string,
  user: Ref<AdminUser>,
  body: string,
): string {
  const home = basePath === "" ? "/" : basePath;
  let nav = "";
  for (const t of tables) {
    const href = basePath + "/" + urlPart(t.name);
    const active = t.name === activeTable ? ' class="active"' : "";
    nav +=
      '<li><a href="' +
      escapeHtml(href) +
      '"' +
      active +
      ">" +
      escapeHtml(t.label.clone()) +
      "</a></li>";
  }
  const userLabel =
    user.name !== undefined && user.name.length > 0 ? user.name : user.id;
  return (
    "<!doctype html>\n" +
    '<html lang="en"><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    "<title>" +
    escapeHtml(title) +
    " - " +
    escapeHtml(siteTitle) +
    "</title>" +
    "<style>" +
    "body{font-family:system-ui,-apple-system,sans-serif;margin:0;color:#111;background:#f7f8fa}" +
    "header{background:#111827;color:#fff;padding:12px 20px;display:flex;justify-content:space-between;align-items:center}" +
    "header a{color:#fff;text-decoration:none;font-weight:600}" +
    ".shell{display:flex;min-height:calc(100vh - 48px)}" +
    "nav{width:220px;background:#fff;border-right:1px solid #e5e7eb;padding:16px}" +
    "nav ul{list-style:none;padding:0;margin:0}" +
    "nav li{margin-bottom:6px}" +
    "nav a{display:block;padding:6px 10px;border-radius:6px;color:#374151;text-decoration:none}" +
    "nav a.active,nav a:hover{background:#eef2ff;color:#1d4ed8}" +
    "main{flex:1;padding:24px;max-width:1100px}" +
    "table{width:100%;border-collapse:collapse;background:#fff;border:1px solid #e5e7eb}" +
    "th,td{padding:8px 12px;border-bottom:1px solid #e5e7eb;text-align:left;font-size:14px}" +
    "th{background:#f9fafb;font-weight:600}" +
    ".btn{display:inline-block;padding:6px 12px;border-radius:6px;border:1px solid #d1d5db;background:#fff;color:#111;text-decoration:none;font-size:14px;cursor:pointer}" +
    ".btn-primary{background:#2563eb;border-color:#2563eb;color:#fff}" +
    ".btn-danger{background:#dc2626;border-color:#dc2626;color:#fff}" +
    ".errors{background:#fef2f2;border:1px solid #fecaca;color:#991b1b;padding:12px;border-radius:6px;margin-bottom:16px}" +
    ".field{margin-bottom:14px}" +
    ".field label{display:block;font-weight:600;margin-bottom:4px;font-size:14px}" +
    ".field input[type=text],.field input[type=number],.field textarea,.field select{width:100%;max-width:520px;padding:8px;border:1px solid #d1d5db;border-radius:6px;font-size:14px}" +
    ".toolbar{display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;gap:12px}" +
    ".pager{margin-top:16px;display:flex;gap:10px;align-items:center}" +
    "</style></head><body>" +
    "<header><a href=\"" +
    escapeHtml(home) +
    '">' +
    escapeHtml(siteTitle) +
    "</a><span>" +
    escapeHtml(userLabel.clone()) +
    "</span></header>" +
    '<div class="shell"><nav><ul>' +
    nav +
    "</ul></nav><main>" +
    body +
    "</main></div></body></html>"
  );
}

function renderIndexBody(
  basePath: string,
  tables: Ref<AdminTable[]>,
  counts: Ref<i64[]>,
): string {
  let rows = "";
  for (let i: usize = 0; i < tables.length; i++) {
    const t = tables[i]!.clone();
    const count = i < counts.length ? counts[i]! : 0;
    const listUrl = basePath + "/" + urlPart(t.name);
    const newUrl = listUrl + "/new";
    rows +=
      "<tr>" +
      '<td><a href="' +
      escapeHtml(listUrl) +
      '">' +
      escapeHtml(t.label.clone()) +
      "</a></td>" +
      "<td><code>" +
      escapeHtml(t.name.clone()) +
      "</code></td>" +
      "<td>" +
      String(t.columns.length) +
      "</td>" +
      "<td>" +
      String(count) +
      "</td>" +
      '<td><a class="btn" href="' +
      escapeHtml(listUrl) +
      '">Browse</a> ' +
      '<a class="btn btn-primary" href="' +
      escapeHtml(newUrl) +
      '">New</a></td>' +
      "</tr>";
  }
  return (
    "<h1>Tables</h1>" +
    "<table><thead><tr><th>Table</th><th>Name</th><th>Columns</th><th>Rows</th><th>Actions</th></tr></thead>" +
    "<tbody>" +
    rows +
    "</tbody></table>"
  );
}

function renderListBody(
  basePath: string,
  table: Ref<AdminTable>,
  rows: Ref<Map<string, Json>[]>,
  total: i64,
  page: i64,
  perPage: i64,
  search: Ref<string>,
): string {
  const listUrl = basePath + "/" + urlPart(table.name);
  const newUrl = listUrl + "/new";
  const pkCol = primaryKeyColumn(table);

  let hasSearchable = false;
  for (const c of table.columns) {
    if (c.searchable) {
      hasSearchable = true;
      break;
    }
  }

  let searchForm = "";
  if (hasSearchable) {
    searchForm =
      '<form method="GET" action="' +
      escapeHtml(listUrl) +
      '">' +
      '<input type="text" name="q" value="' +
      escapeHtml(search.clone()) +
      '" placeholder="Search ' +
      escapeHtml(table.label.clone()) +
      '..."> ' +
      '<button class="btn" type="submit">Search</button>' +
      (search.length > 0
        ? ' <a class="btn" href="' + escapeHtml(listUrl) + '">Clear</a>'
        : "") +
      "</form>";
  }

  let headers = "";
  for (const c of table.columns) {
    headers += "<th>" + escapeHtml(c.label.clone()) + "</th>";
  }
  headers += "<th>Actions</th>";

  let bodyRows = "";
  if (rows.length === 0) {
    bodyRows =
      '<tr><td colspan="' +
      String(table.columns.length + 1) +
      '">No records found.</td></tr>';
  } else {
    for (const row of rows) {
      const pkVal = row.get(pkCol.name);
      const pkStr =
        pkVal !== undefined ? formatJsonCell(pkCol, pkVal) : "";
      const editUrl = listUrl + "/" + urlPart(pkStr) + "/edit";
      const deleteUrl = listUrl + "/" + urlPart(pkStr) + "/delete";
      let cells = "";
      for (const c of table.columns) {
        const v = row.get(c.name);
        const display = v !== undefined ? formatJsonCell(c, v) : "";
        cells += "<td>" + escapeHtml(display) + "</td>";
      }
      cells +=
        '<td><a class="btn" href="' +
        escapeHtml(editUrl) +
        '">Edit</a> ' +
        '<a class="btn btn-danger" href="' +
        escapeHtml(deleteUrl) +
        '">Delete</a></td>';
      bodyRows += "<tr>" + cells + "</tr>";
    }
  }

  const totalPages = total === 0 ? 1 : (total + perPage - 1) / perPage;
  let pager = '<div class="pager">';
  pager +=
    "<span>Page " +
    String(page) +
    " of " +
    String(totalPages) +
    " (" +
    String(total) +
    " total)</span>";
  const qPart =
    search.length > 0 ? "&q=" + urlPart(search) : "";
  const ppPart = "&perPage=" + String(perPage);
  if (page > 1) {
    const prevUrl = listUrl + "?page=" + String(page - 1) + ppPart + qPart;
    pager +=
      ' <a class="btn" href="' + escapeHtml(prevUrl) + '">Previous</a>';
  }
  if (page < totalPages) {
    const nextUrl = listUrl + "?page=" + String(page + 1) + ppPart + qPart;
    pager += ' <a class="btn" href="' + escapeHtml(nextUrl) + '">Next</a>';
  }
  pager += "</div>";

  return (
    '<div class="toolbar">' +
    "<h1>" +
    escapeHtml(table.label.clone()) +
    "</h1>" +
    searchForm +
    '<a class="btn btn-primary" href="' +
    escapeHtml(newUrl) +
    '">New ' +
    escapeHtml(table.label.clone()) +
    "</a>" +
    "</div>" +
    "<table><thead><tr>" +
    headers +
    "</tr></thead><tbody>" +
    bodyRows +
    "</tbody></table>" +
    pager
  );
}

function renderFormBody(
  basePath: string,
  table: Ref<AdminTable>,
  mode: "create" | "edit",
  recordId: string,
  values: Ref<Map<string, string>>,
  boolValues: Ref<Map<string, boolean>>,
  csrfToken: Ref<string>,
  errors: Ref<string[]>,
): string {
  const listUrl = basePath + "/" + urlPart(table.name);
  const actionUrl =
    mode === "create"
      ? listUrl + "/new"
      : listUrl + "/" + urlPart(recordId) + "/edit";
  const heading =
    mode === "create"
      ? "New " + table.label
      : "Edit " + table.label + " #" + recordId;

  let errHtml = "";
  if (errors.length > 0) {
    let items = "";
    for (const e of errors) items += "<li>" + escapeHtml(e.clone()) + "</li>";
    errHtml = '<div class="errors"><ul>' + items + "</ul></div>";
  }

  let fieldsHtml = "";
  for (const col of table.columns) {
    if (mode === "create" && col.autoIncrement) continue;
    if (mode === "create" && col.readOnly && !col.primaryKey) continue;
    const isReadOnlyField = mode === "edit" && (col.primaryKey || col.readOnly);
    const idAttr = "field-" + col.name;
    const val = values.get(col.name) ?? "";
    const reqAttr =
      !col.nullable && col.type !== "boolean" && !isReadOnlyField
        ? " required"
        : "";
    const disabledAttr = isReadOnlyField ? " disabled" : "";

    fieldsHtml += '<div class="field">';
    fieldsHtml +=
      '<label for="' +
      escapeHtml(idAttr) +
      '">' +
      escapeHtml(col.label.clone()) +
      (col.nullable ? " (optional)" : "") +
      "</label>";

    if (col.type === "boolean") {
      const checked = boolValues.get(col.name) === true ? " checked" : "";
      fieldsHtml +=
        '<input type="checkbox" id="' +
        escapeHtml(idAttr) +
        '" name="' +
        escapeHtml(col.name.clone()) +
        '" value="true"' +
        checked +
        disabledAttr +
        ">";
    } else if (col.options.length > 0) {
      fieldsHtml +=
        '<select id="' +
        escapeHtml(idAttr) +
        '" name="' +
        escapeHtml(col.name.clone()) +
        '"' +
        disabledAttr +
        ">";
      if (col.nullable) {
        fieldsHtml +=
          '<option value=""' + (val === "" ? " selected" : "") + ">--</option>";
      }
      for (const opt of col.options) {
        const sel = opt === val ? " selected" : "";
        fieldsHtml +=
          '<option value="' +
          escapeHtml(opt.clone()) +
          '"' +
          sel +
          ">" +
          escapeHtml(opt.clone()) +
          "</option>";
      }
      fieldsHtml += "</select>";
    } else if (col.type === "text") {
      fieldsHtml +=
        '<textarea id="' +
        escapeHtml(idAttr) +
        '" name="' +
        escapeHtml(col.name.clone()) +
        '" rows="4"' +
        reqAttr +
        disabledAttr +
        ">" +
        escapeHtml(val.clone()) +
        "</textarea>";
    } else if (col.type === "integer" || col.type === "float") {
      const step = col.type === "float" ? ' step="any"' : ' step="1"';
      fieldsHtml +=
        '<input type="number" id="' +
        escapeHtml(idAttr) +
        '" name="' +
        escapeHtml(col.name.clone()) +
        '" value="' +
        escapeHtml(val.clone()) +
        '"' +
        step +
        reqAttr +
        disabledAttr +
        ">";
    } else {
      fieldsHtml +=
        '<input type="text" id="' +
        escapeHtml(idAttr) +
        '" name="' +
        escapeHtml(col.name.clone()) +
        '" value="' +
        escapeHtml(val.clone()) +
        '"' +
        reqAttr +
        disabledAttr +
        ">";
    }
    fieldsHtml += "</div>";
  }

  let deleteLink = "";
  if (mode === "edit") {
    const deleteUrl = listUrl + "/" + urlPart(recordId) + "/delete";
    deleteLink =
      ' <a class="btn btn-danger" href="' +
      escapeHtml(deleteUrl) +
      '">Delete</a>';
  }

  return (
    "<h1>" +
    escapeHtml(heading) +
    "</h1>" +
    errHtml +
    '<form method="POST" action="' +
    escapeHtml(actionUrl) +
    '">' +
    '<input type="hidden" name="_csrf" value="' +
    escapeHtml(csrfToken.clone()) +
    '">' +
    fieldsHtml +
    '<div><button class="btn btn-primary" type="submit">' +
    (mode === "create" ? "Create" : "Save") +
    '</button> <a class="btn" href="' +
    escapeHtml(listUrl) +
    '">Cancel</a>' +
    deleteLink +
    "</div>" +
    "</form>"
  );
}

function renderDeleteBody(
  basePath: string,
  table: Ref<AdminTable>,
  recordId: string,
  row: Ref<Map<string, Json>>,
  csrfToken: Ref<string>,
): string {
  const listUrl = basePath + "/" + urlPart(table.name);
  const actionUrl = listUrl + "/" + urlPart(recordId) + "/delete";
  let details = "";
  for (const c of table.columns) {
    const v = row.get(c.name);
    const display = v !== undefined ? formatJsonCell(c, v) : "";
    details +=
      "<tr><th>" +
      escapeHtml(c.label.clone()) +
      "</th><td>" +
      escapeHtml(display) +
      "</td></tr>";
  }
  return (
    "<h1>Delete " +
    escapeHtml(table.label.clone()) +
    " #" +
    escapeHtml(recordId) +
    "</h1>" +
    "<p>Are you sure you want to delete this record? This action cannot be undone.</p>" +
    "<table><tbody>" +
    details +
    "</tbody></table>" +
    '<form method="POST" action="' +
    escapeHtml(actionUrl) +
    '" style="margin-top:16px">' +
    '<input type="hidden" name="_csrf" value="' +
    escapeHtml(csrfToken.clone()) +
    '">' +
    '<button class="btn btn-danger" type="submit">Confirm Delete</button> ' +
    '<a class="btn" href="' +
    escapeHtml(listUrl) +
    '">Cancel</a>' +
    "</form>"
  );
}

// --- Auth & Role Gate ---

function hasRequiredRole(
  userRoles: Ref<string[]>,
  required: Ref<string[]>,
): boolean {
  if (required.length === 0) return false;
  for (const r of required) {
    if (userRoles.includes(r)) return true;
  }
  return false;
}

type AdminState<D extends Database> = {
  db: D;
  dialect: Dialect;
  tables: AdminTable[];
  tableMap: Map<string, usize>;
  basePath: string;
  title: string;
  auth: AdminAuthFn;
  roles: string[];
  loginUrl: string;
  csrfSecret: string;
  csrfCookieName: string;
  defaultPageSize: i64;
};

async function authenticate<D extends Database>(
  state: shared<AdminState<D>>,
  req: Request,
): Promise<AdminUser | Response> {
  const user = await state.auth(req.clone());
  if (user === null) {
    if (state.loginUrl.length > 0 && req.method === "GET") {
      return redirectResponse(state.loginUrl.clone(), 302);
    }
    return htmlResponse(
      "<!doctype html><html><body><h1>401 Unauthorized</h1><p>Authentication required.</p></body></html>",
      401,
    );
  }
  if (!hasRequiredRole(user.roles, state.roles)) {
    return htmlResponse(
      "<!doctype html><html><body><h1>403 Forbidden</h1><p>Insufficient role for admin access.</p></body></html>",
      403,
    );
  }
  return user;
}

function findTable<D extends Database>(
  state: Ref<shared<AdminState<D>>>,
  name: string,
): AdminTable | null {
  const idx = state.tableMap.get(name);
  if (idx === undefined) return null;
  return state.tables[idx]!.clone();
}

// --- Admin Router ---

// Builds a Router serving list, create, edit, and delete HTML pages for `tables` over `db`.
// Every route requires authentication via `options.auth` and at least one role in `options.roles`.
export function adminRouter<D extends Database>(
  db: D,
  tables: AdminTable[],
  options: AdminOptions,
): Router {
  const basePath = normalizeBasePath(options.basePath ?? "/admin");
  const title = options.title ?? "Admin";
  const loginUrl = options.loginUrl ?? "";
  const csrfSecret =
    options.csrfSecret !== undefined && options.csrfSecret.length > 0
      ? options.csrfSecret.clone()
      : randomBytes(32).toBase64({ alphabet: "base64url", omitPadding: true });
  const csrfCookieName = options.csrfCookieName ?? "admin_csrf";
  const optDefaultPage = options.pageSize ?? 20;
  const defaultPageSize = optDefaultPage > 0 ? optDefaultPage : 20;

  let tableMap = new Map<string, usize>();
  for (let i: usize = 0; i < tables.length; i++) {
    tableMap.set(tables[i]!.name.clone(), i);
  }

  const dialect = db.dialect();
  const bp = basePath.clone();
  const root = shared<AdminState<D>>({
    db,
    dialect,
    tables,
    tableMap,
    basePath,
    title,
    auth: options.auth,
    roles: options.roles.clone(),
    loginUrl,
    csrfSecret,
    csrfCookieName,
    defaultPageSize,
  });

  let router = new Router();

  {
    const state = root.clone();
    const indexHandler = async (req: Request): Promise<Response> => {
    const auth = await authenticate<D>(state.clone(), req.clone());
    if (auth instanceof Response) return auth;
    const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
    let counts: i64[] = [];
    for (const t of state.tables) {
      try {
        const cnt = await countRows<D>(state.clone(), t.clone(), "");
        counts.push(cnt);
      } catch (e) {
        counts.push(0);
      }
    }
    const body = renderIndexBody(state.basePath.clone(), state.tables, counts);
    const html = renderLayout(
      "Tables",
      state.title.clone(),
      state.basePath.clone(),
      state.tables,
      "",
      auth,
      body,
    );
    return htmlResponse(
      html,
      200,
      state.csrfCookieName.clone(),
      csrf.setCookie,
      state.basePath.clone(),
    );
  };

    const rootPath = bp === "" ? "/" : bp.clone();
    router.get(rootPath, indexHandler.clone());
    if (bp !== "") {
      router.get(bp + "/", indexHandler);
    }
  }

  // List rows with search and pagination.
  {
    const state = root.clone();
    router.get(bp + "/:table", async (req: Request): Promise<Response> => {
    const auth = await authenticate<D>(state.clone(), req.clone());
    if (auth instanceof Response) return auth;
    const tbl = findTable<D>(state, req.param("table"));
    if (tbl === null) {
      const html = renderLayout(
        "Not Found",
        state.title.clone(),
        state.basePath.clone(),
        state.tables,
        "",
        auth,
        "<h1>404 Not Found</h1><p>Table not found.</p>",
      );
      return htmlResponse(html, 404);
    }
    const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
    const qs = queryParamsOf(req.url);
    const search = (qs.get("q") ?? "").trim();
    const rawPage = qs.get("page");
    let page: i64 = rawPage !== null ? (parseInt(rawPage) ?? 1) : 1;
    if (page < 1) page = 1;
    const rawPerPage = qs.get("perPage");
    let perPage: i64 =
      rawPerPage !== null
        ? (parseInt(rawPerPage) ?? tbl.pageSize)
        : tbl.pageSize > 0
          ? tbl.pageSize
          : state.defaultPageSize;
    if (perPage < 1) perPage = 1;
    if (perPage > 100) perPage = 100;

    try {
      const total = await countRows<D>(state.clone(), tbl.clone(), search.clone());
      const d = state.dialect;
      let params: DbValue[] = [];
      const where = buildSearchWhere(tbl, search, d, params);
      const pk = primaryKeyColumn(tbl);
      const offset = (page - 1) * perPage;
      params.push(perPage);
      params.push(offset);
      const sql =
        "SELECT " +
        selectColumnList(tbl, d) +
        " FROM " +
        quoteIdent(tbl.name, d) +
        where +
        " ORDER BY " +
        quoteIdent(pk.name, d) +
        " ASC LIMIT ? OFFSET ?";
      const rows = await runRows<D>(state.clone(), sql, params);
      const body = renderListBody(
        state.basePath.clone(),
        tbl,
        rows,
        total,
        page,
        perPage,
        search,
      );
      const html = renderLayout(
        tbl.label.clone(),
        state.title.clone(),
        state.basePath.clone(),
        state.tables,
        tbl.name.clone(),
        auth,
        body,
      );
      return htmlResponse(
        html,
        200,
        state.csrfCookieName.clone(),
        csrf.setCookie,
        state.basePath.clone(),
      );
    } catch (e) {
      const html = renderLayout(
        "Error",
        state.title.clone(),
        state.basePath.clone(),
        state.tables,
        tbl.name.clone(),
        auth,
        "<h1>500 Error</h1><p>" + escapeHtml(e.message) + "</p>",
      );
      return htmlResponse(html, 500);
    }
  });

  }

  // Create form.
  {
    const state = root.clone();
    router.get(bp + "/:table/new", async (req: Request): Promise<Response> => {
    const auth = await authenticate<D>(state.clone(), req.clone());
    if (auth instanceof Response) return auth;
    const tbl = findTable<D>(state, req.param("table"));
    if (tbl === null) {
      const html = renderLayout(
        "Not Found",
        state.title.clone(),
        state.basePath.clone(),
        state.tables,
        "",
        auth,
        "<h1>404 Not Found</h1><p>Table not found.</p>",
      );
      return htmlResponse(html, 404);
    }
    const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
    const body = renderFormBody(
      state.basePath.clone(),
      tbl,
      "create",
      "",
      new Map<string, string>(),
      new Map<string, boolean>(),
      csrf.token,
      [],
    );
    const html = renderLayout(
      "New " + tbl.label,
      state.title.clone(),
      state.basePath.clone(),
      state.tables,
      tbl.name.clone(),
      auth,
      body,
    );
    return htmlResponse(
      html,
      200,
      state.csrfCookieName.clone(),
      csrf.setCookie,
      state.basePath.clone(),
    );
  });

  }

  // Create record.
  {
    const state = root.clone();
    router.post(bp + "/:table/new", async (req: Request): Promise<Response> => {
    const auth = await authenticate<D>(state.clone(), req.clone());
    if (auth instanceof Response) return auth;
    const tbl = findTable<D>(state, req.param("table"));
    if (tbl === null) {
      return htmlResponse(
        "<!doctype html><html><body><h1>404 Not Found</h1></body></html>",
        404,
      );
    }

    let form: FormData | null = null;
    try {
      const reqCopy = req.clone();
      form = await reqCopy.formData();
    } catch (e) {
      form = null;
    }

    if (
      !checkCsrfSubmission(req, form, state.csrfSecret, state.csrfCookieName)
    ) {
      return htmlResponse(
        "<!doctype html><html><body><h1>403 Forbidden</h1><p>Invalid CSRF token.</p></body></html>",
        403,
      );
    }
    if (form === null) {
      return htmlResponse(
        "<!doctype html><html><body><h1>400 Bad Request</h1><p>Expected form body.</p></body></html>",
        400,
      );
    }

    const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
    let colNames: string[] = [];
    let params: DbValue[] = [];
    let values = new Map<string, string>();
    let boolValues = new Map<string, boolean>();
    let errors: string[] = [];
    const d = state.dialect;

    for (const col of tbl.columns) {
      if (col.autoIncrement) continue;
      if (col.readOnly && !col.primaryKey) continue;
      const entry = form.get(col.name);
      const raw = typeof entry === "string" ? entry : null;
      if (col.type === "boolean") {
        const parsed = parseColumnValue(col, raw);
        if (parsed instanceof ValidationError) {
          errors.push(parsed.message);
        } else {
          const b = parsed === true;
          boolValues.set(col.name.clone(), b);
          colNames.push(quoteIdent(col.name, d));
          params.push(parsed);
        }
      } else {
        values.set(col.name.clone(), raw ?? "");
        const parsed = parseColumnValue(col, raw);
        if (parsed instanceof ValidationError) {
          errors.push(parsed.message);
        } else {
          colNames.push(quoteIdent(col.name, d));
          params.push(parsed);
        }
      }
    }

    if (errors.length === 0) {
      let placeholders: string[] = [];
      for (let i: usize = 0; i < colNames.length; i++) placeholders.push("?");
      const sql =
        "INSERT INTO " +
        quoteIdent(tbl.name, d) +
        " (" +
        colNames.join(", ") +
        ") VALUES (" +
        placeholders.join(", ") +
        ")";
      try {
        await runChanges<D>(state.clone(), sql, params);
        return redirectResponse(
          state.basePath + "/" + urlPart(tbl.name),
          303,
        );
      } catch (e) {
        errors.push(e.message.clone());
      }
    }

    const body = renderFormBody(
      state.basePath.clone(),
      tbl,
      "create",
      "",
      values,
      boolValues,
      csrf.token,
      errors,
    );
    const html = renderLayout(
      "New " + tbl.label,
      state.title.clone(),
      state.basePath.clone(),
      state.tables,
      tbl.name.clone(),
      auth,
      body,
    );
    return htmlResponse(html, 400);
  });

  }

  // Edit form.
  {
    const state = root.clone();
    router.get(
      bp + "/:table/:id/edit",
    async (req: Request): Promise<Response> => {
      const auth = await authenticate<D>(state.clone(), req.clone());
      if (auth instanceof Response) return auth;
      const tbl = findTable<D>(state, req.param("table"));
      if (tbl === null) {
        return htmlResponse(
          "<!doctype html><html><body><h1>404 Not Found</h1></body></html>",
          404,
        );
      }
      const pk = primaryKeyColumn(tbl);
      const idStr = req.param("id");
      const parsedId = parseColumnValue(pk, idStr);
      if (parsedId instanceof ValidationError) {
        return htmlResponse(
          "<!doctype html><html><body><h1>400 Bad Request</h1><p>" +
            escapeHtml(parsedId.message) +
            "</p></body></html>",
          400,
        );
      }
      const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
      const d = state.dialect;
      try {
        const sql =
          "SELECT " +
          selectColumnList(tbl, d) +
          " FROM " +
          quoteIdent(tbl.name, d) +
          " WHERE " +
          quoteIdent(pk.name, d) +
          " = ?";
        const rows = await runRows<D>(state.clone(), sql, [parsedId]);
        if (rows.length === 0) {
          const html = renderLayout(
            "Not Found",
            state.title.clone(),
            state.basePath.clone(),
            state.tables,
            tbl.name.clone(),
            auth,
            "<h1>404 Not Found</h1><p>Record not found.</p>",
          );
          return htmlResponse(html, 404);
        }
        const row = rows[0]!.clone();
        let values = new Map<string, string>();
        let boolValues = new Map<string, boolean>();
        for (const col of tbl.columns) {
          const v = row.get(col.name);
          if (col.type === "boolean") {
            boolValues.set(
              col.name.clone(),
              v !== undefined ? isTruthyJson(v) : false,
            );
          } else {
            values.set(
              col.name.clone(),
              v !== undefined ? formatJsonCell(col, v) : "",
            );
          }
        }
        const body = renderFormBody(
          state.basePath.clone(),
          tbl,
          "edit",
          idStr,
          values,
          boolValues,
          csrf.token,
          [],
        );
        const html = renderLayout(
          "Edit " + tbl.label,
          state.title.clone(),
          state.basePath.clone(),
          state.tables,
          tbl.name.clone(),
          auth,
          body,
        );
        return htmlResponse(
          html,
          200,
          state.csrfCookieName.clone(),
          csrf.setCookie,
          state.basePath.clone(),
        );
      } catch (e) {
        const html = renderLayout(
          "Error",
          state.title.clone(),
          state.basePath.clone(),
          state.tables,
          tbl.name.clone(),
          auth,
          "<h1>500 Error</h1><p>" + escapeHtml(e.message) + "</p>",
        );
        return htmlResponse(html, 500);
      }
    },
  );

  }

  // Update record.
  {
    const state = root.clone();
    router.post(
      bp + "/:table/:id/edit",
    async (req: Request): Promise<Response> => {
      const auth = await authenticate<D>(state.clone(), req.clone());
      if (auth instanceof Response) return auth;
      const tbl = findTable<D>(state, req.param("table"));
      if (tbl === null) {
        return htmlResponse(
          "<!doctype html><html><body><h1>404 Not Found</h1></body></html>",
          404,
        );
      }

      let form: FormData | null = null;
      try {
        const reqCopy = req.clone();
      form = await reqCopy.formData();
      } catch (e) {
        form = null;
      }

      if (
        !checkCsrfSubmission(req, form, state.csrfSecret, state.csrfCookieName)
      ) {
        return htmlResponse(
          "<!doctype html><html><body><h1>403 Forbidden</h1><p>Invalid CSRF token.</p></body></html>",
          403,
        );
      }
      if (form === null) {
        return htmlResponse(
          "<!doctype html><html><body><h1>400 Bad Request</h1><p>Expected form body.</p></body></html>",
          400,
        );
      }

      const pk = primaryKeyColumn(tbl);
      const idStr = req.param("id");
      const parsedId = parseColumnValue(pk, idStr);
      if (parsedId instanceof ValidationError) {
        return htmlResponse(
          "<!doctype html><html><body><h1>400 Bad Request</h1><p>" +
            escapeHtml(parsedId.message) +
            "</p></body></html>",
          400,
        );
      }

      const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
      const d = state.dialect;
      let setClauses: string[] = [];
      let params: DbValue[] = [];
      let values = new Map<string, string>();
      let boolValues = new Map<string, boolean>();
      let errors: string[] = [];
      values.set(pk.name.clone(), idStr.clone());

      for (const col of tbl.columns) {
        if (col.primaryKey || col.readOnly) continue;
        const entry = form.get(col.name);
        const raw = typeof entry === "string" ? entry : null;
        if (col.type === "boolean") {
          const parsed = parseColumnValue(col, raw);
          if (parsed instanceof ValidationError) {
            errors.push(parsed.message);
          } else {
            boolValues.set(col.name.clone(), parsed === true);
            setClauses.push(quoteIdent(col.name, d) + " = ?");
            params.push(parsed);
          }
        } else {
          values.set(col.name.clone(), raw ?? "");
          const parsed = parseColumnValue(col, raw);
          if (parsed instanceof ValidationError) {
            errors.push(parsed.message);
          } else {
            setClauses.push(quoteIdent(col.name, d) + " = ?");
            params.push(parsed);
          }
        }
      }

      if (errors.length === 0) {
        if (setClauses.length === 0) {
          return redirectResponse(
            state.basePath + "/" + urlPart(tbl.name),
            303,
          );
        }
        params.push(parsedId);
        const sql =
          "UPDATE " +
          quoteIdent(tbl.name, d) +
          " SET " +
          setClauses.join(", ") +
          " WHERE " +
          quoteIdent(pk.name, d) +
          " = ?";
        try {
          const updated = await runChanges<D>(state.clone(), sql, params);
          if (updated === 0) {
            const html = renderLayout(
              "Not Found",
              state.title.clone(),
              state.basePath.clone(),
              state.tables,
              tbl.name.clone(),
              auth,
              "<h1>404 Not Found</h1><p>Record not found.</p>",
            );
            return htmlResponse(html, 404);
          }
          return redirectResponse(
            state.basePath + "/" + urlPart(tbl.name),
            303,
          );
        } catch (e) {
          errors.push(e.message.clone());
        }
      }

      const body = renderFormBody(
        state.basePath.clone(),
        tbl,
        "edit",
        idStr,
        values,
        boolValues,
        csrf.token,
        errors,
      );
      const html = renderLayout(
        "Edit " + tbl.label,
        state.title.clone(),
        state.basePath.clone(),
        state.tables,
        tbl.name.clone(),
        auth,
        body,
      );
      return htmlResponse(html, 400);
    },
  );

  }

  // Delete confirmation page.
  {
    const state = root.clone();
    router.get(
      bp + "/:table/:id/delete",
    async (req: Request): Promise<Response> => {
      const auth = await authenticate<D>(state.clone(), req.clone());
      if (auth instanceof Response) return auth;
      const tbl = findTable<D>(state, req.param("table"));
      if (tbl === null) {
        return htmlResponse(
          "<!doctype html><html><body><h1>404 Not Found</h1></body></html>",
          404,
        );
      }
      const pk = primaryKeyColumn(tbl);
      const idStr = req.param("id");
      const parsedId = parseColumnValue(pk, idStr);
      if (parsedId instanceof ValidationError) {
        return htmlResponse(
          "<!doctype html><html><body><h1>400 Bad Request</h1><p>" +
            escapeHtml(parsedId.message) +
            "</p></body></html>",
          400,
        );
      }
      const csrf = ensureCsrfToken(req, state.csrfSecret, state.csrfCookieName);
      const d = state.dialect;
      try {
        const sql =
          "SELECT " +
          selectColumnList(tbl, d) +
          " FROM " +
          quoteIdent(tbl.name, d) +
          " WHERE " +
          quoteIdent(pk.name, d) +
          " = ?";
        const rows = await runRows<D>(state.clone(), sql, [parsedId]);
        if (rows.length === 0) {
          const html = renderLayout(
            "Not Found",
            state.title.clone(),
            state.basePath.clone(),
            state.tables,
            tbl.name.clone(),
            auth,
            "<h1>404 Not Found</h1><p>Record not found.</p>",
          );
          return htmlResponse(html, 404);
        }
        const body = renderDeleteBody(
          state.basePath.clone(),
          tbl,
          idStr,
          rows[0]!,
          csrf.token,
        );
        const html = renderLayout(
          "Delete " + tbl.label,
          state.title.clone(),
          state.basePath.clone(),
          state.tables,
          tbl.name.clone(),
          auth,
          body,
        );
        return htmlResponse(
          html,
          200,
          state.csrfCookieName.clone(),
          csrf.setCookie,
          state.basePath.clone(),
        );
      } catch (e) {
        const html = renderLayout(
          "Error",
          state.title.clone(),
          state.basePath.clone(),
          state.tables,
          tbl.name.clone(),
          auth,
          "<h1>500 Error</h1><p>" + escapeHtml(e.message) + "</p>",
        );
        return htmlResponse(html, 500);
      }
    },
  );

  }

  // Delete record.
  {
    const state = root.clone();
    router.post(
      bp + "/:table/:id/delete",
    async (req: Request): Promise<Response> => {
      const auth = await authenticate<D>(state.clone(), req.clone());
      if (auth instanceof Response) return auth;
      const tbl = findTable<D>(state, req.param("table"));
      if (tbl === null) {
        return htmlResponse(
          "<!doctype html><html><body><h1>404 Not Found</h1></body></html>",
          404,
        );
      }

      let form: FormData | null = null;
      try {
        const reqCopy = req.clone();
      form = await reqCopy.formData();
      } catch (e) {
        form = null;
      }

      if (
        !checkCsrfSubmission(req, form, state.csrfSecret, state.csrfCookieName)
      ) {
        return htmlResponse(
          "<!doctype html><html><body><h1>403 Forbidden</h1><p>Invalid CSRF token.</p></body></html>",
          403,
        );
      }

      const pk = primaryKeyColumn(tbl);
      const idStr = req.param("id");
      const parsedId = parseColumnValue(pk, idStr);
      if (parsedId instanceof ValidationError) {
        return htmlResponse(
          "<!doctype html><html><body><h1>400 Bad Request</h1><p>" +
            escapeHtml(parsedId.message) +
            "</p></body></html>",
          400,
        );
      }

      const d = state.dialect;
      const sql =
        "DELETE FROM " +
        quoteIdent(tbl.name, d) +
        " WHERE " +
        quoteIdent(pk.name, d) +
        " = ?";
      try {
        const deleted = await runChanges<D>(state.clone(), sql, [parsedId]);
        if (deleted === 0) {
          const html = renderLayout(
            "Not Found",
            state.title.clone(),
            state.basePath.clone(),
            state.tables,
            tbl.name.clone(),
            auth,
            "<h1>404 Not Found</h1><p>Record not found.</p>",
          );
          return htmlResponse(html, 404);
        }
        return redirectResponse(
          state.basePath + "/" + urlPart(tbl.name),
          303,
        );
      } catch (e) {
        const html = renderLayout(
          "Error",
          state.title.clone(),
          state.basePath.clone(),
          state.tables,
          tbl.name.clone(),
          auth,
          "<h1>500 Error</h1><p>" + escapeHtml(e.message) + "</p>",
        );
        return htmlResponse(html, 500);
      }
    },
  );

  }

  return router;
}

// Mounts the admin UI routes onto an existing Router.
export function mountAdmin<D extends Database>(
  app: Mut<Router>,
  db: D,
  tables: AdminTable[],
  options: AdminOptions,
): void {
  const child = adminRouter(db, tables, options);
  app.route("/", child);
}
