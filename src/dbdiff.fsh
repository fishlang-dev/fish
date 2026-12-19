// `fishc db diff`: the SQL taking a database from one set of tables to another, each side either a
// file of Fish table types, as `fishc db pull` writes them, or a live database. A table or column
// gone on one side while another appears is asked about, since only a person knows whether it was
// renamed or dropped and made anew.
import { locate, type CompileError } from "./diag.fsh";
import { fishType, type DbColumn, type Dialect } from "./dbpull.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type PropertyName,
  type Stmt,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";

// A column with its type as the dialect writes it in a table's definition.
export type Column = { name: string; type: string; nullable: boolean };
export type Table = { name: string; columns: Column[] };

// The table std:migrations records applied migrations in, which no table types name.
const MIGRATIONS = "fish_migrations";

// A database's tables from the columns `fishc db pull`'s program reads, leaving out its views and
// the migrations table. Postgres names an array type by its element's with `_` in front.
export function databaseTables(
  columns: Ref<DbColumn[]>,
  views: Ref<string[]>,
): Table[] {
  let tables: Table[] = [];
  for (const c of columns) {
    if (views.includes(c.table) || c.table === MIGRATIONS) continue;
    if (tables.length === 0 || tables[tables.length - 1]!.name !== c.table)
      tables.push({ name: c.table.clone(), columns: [] });
    const type = c.type.startsWith("_")
      ? `${c.type.slice(1)}[]`
      : c.type.clone();
    tables[tables.length - 1]!.columns.push({
      name: c.column.clone(),
      type,
      nullable: c.nullable === 1,
    });
  }
  return tables;
}

// The tables a file of Fish table types declares: `DB`, a type alias or interface, names each table
// and its row type, written in place or as another alias or interface in the file.
/** @throws {Error | CompileError} */
export function typeTables(
  dialect: Dialect,
  path: string,
  src: string,
): Table[] {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  const db = membersOf(program, "DB");
  if (db === undefined)
    throw new Error(
      `${path}: there's no DB type naming the tables; write \`type DB = { users: Users; ... }\`, as \`fishc db pull\` does`,
    );
  let tables: Table[] = [];
  for (const m of db!) {
    const table = memberName(path, src, m);
    if (m.kind !== "property" || m.type === undefined)
      throw new Error(
        `${at(path, src, m.start)}: DB's \`${table}\` isn't a table's row type`,
      );
    const row = rowMembers(program, m.type!);
    if (row === undefined)
      throw new Error(
        `${at(path, src, m.type!.start)}: \`${table}\`'s row type isn't an object type, or an alias or interface of one, in this file`,
      );
    let columns: Column[] = [];
    for (const c of row!) {
      const column = memberName(path, src, c);
      if (c.kind !== "property" || c.type === undefined)
        throw new Error(
          `${at(path, src, c.start)}: \`${table}.${column}\` isn't a column`,
        );
      const { type, nullable } = sqlType(dialect, c.type!);
      if (type === undefined)
        throw new Error(
          `${at(path, src, c.type!.start)}: \`${table}.${column}\`'s type has no SQL column type; give it string, i64, i32, i16, f64, f32, boolean, Json or u8[], with | null when it can be null`,
        );
      columns.push({
        name: column,
        type: type!,
        nullable: nullable || c.optional,
      });
    }
    tables.push({ name: table, columns });
  }
  return tables;
}

function at(path: string, src: string, offset: usize): string {
  const { line, col } = locate(src, offset);
  return `${path}:${line}:${col}`;
}

/** @throws {Error} */
function memberName(path: string, src: string, m: Ref<TypeMember>): string {
  if (
    m.kind === "property" ||
    m.kind === "method" ||
    m.kind === "get" ||
    m.kind === "set"
  ) {
    const name: PropertyName = m.name.clone();
    if (typeof name === "string") return name.clone();
    if (name.kind === "string") return name.value.clone();
  }
  throw new Error(
    `${at(path, src, m.start)}: a table or column needs a plain name`,
  );
}

// The members of the type alias or interface `name` declares, when it is an object type.
function membersOf(
  program: Ref<Stmt[]>,
  name: string,
): TypeMember[] | undefined {
  for (const s of program) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "typeAlias" && d.name === name && d.type.kind === "object")
      return d.type.members.clone();
    if (d.kind === "interface" && d.name === name) return d.members.clone();
  }
  return undefined;
}

function rowMembers(
  program: Ref<Stmt[]>,
  t: Ref<TypeNode>,
): TypeMember[] | undefined {
  if (t.kind === "object") return t.members.clone();
  if (t.kind === "ref" && t.args.length === 0)
    return membersOf(program, t.name);
  return undefined;
}

// A column's Fish type as the dialect's SQL type, the one `fishc db pull` reads back as the same
// Fish type, and whether `null` is among it. A union of string literals is text.
function sqlType(
  dialect: Dialect,
  t: Ref<TypeNode>,
): { type: string | undefined; nullable: boolean } {
  let nullable = false;
  let named: string | undefined = undefined;
  let literals = 0;
  let others = 0;
  const parts: TypeNode[] = t.kind === "union" ? t.types.clone() : [t.clone()];
  for (const p of parts) {
    if (p.kind === "ref" && (p.name === "null" || p.name === "undefined"))
      nullable = true;
    else if (p.kind === "literal" && p.value.kind === "string") literals++;
    else if (p.kind === "ref" && p.args.length === 0) {
      named = p.name.clone();
      others++;
    } else if (
      p.kind === "array" &&
      p.element.kind === "ref" &&
      p.element.name === "u8"
    ) {
      named = "u8[]";
      others++;
    } else others++;
  }
  if (others === 0 && literals > 0) named = "string";
  else if (others !== 1 || literals > 0) return { type: undefined, nullable };
  return { type: columnType(dialect, named!), nullable };
}

function columnType(dialect: Dialect, fish: string): string | undefined {
  const postgres = dialect === "postgres";
  if (fish === "string") return postgres ? "text" : "TEXT";
  if (fish === "i64") return postgres ? "int8" : "INTEGER";
  if (fish === "i32") return postgres ? "int4" : "INTEGER";
  if (fish === "i16") return postgres ? "int2" : "INTEGER";
  if (fish === "f64") return postgres ? "float8" : "REAL";
  if (fish === "f32") return postgres ? "float4" : "REAL";
  if (fish === "boolean") return postgres ? "bool" : "INTEGER";
  // SQLite reads a column declared with no type, which holds any value, as Json.
  if (fish === "Json") return postgres ? "jsonb" : "";
  if (fish === "u8[]") return postgres ? "bytea" : "BLOB";
  return undefined;
}

function quoted(name: string): string {
  return `"${name.replaceAll('"', '""')}"`;
}

function definition(c: Ref<Column>): string {
  return `${quoted(c.name)}${c.type === "" ? "" : ` ${c.type}`}${c.nullable ? "" : " NOT NULL"}`;
}

// Two columns differ when std's client reads them as different Fish types, or one can be null.
function changed(dialect: Dialect, a: Ref<Column>, b: Ref<Column>): boolean {
  return (
    a.nullable !== b.nullable ||
    fishType(dialect, a.type) !== fishType(dialect, b.type)
  );
}

function find(tables: Ref<Table[]>, name: string): i64 {
  for (let i: usize = 0; i < tables.length; i++)
    if (tables[i]!.name === name) return i as i64;
  return -1;
}

function findColumn(columns: Ref<Column[]>, name: string): i64 {
  for (let i: usize = 0; i < columns.length; i++)
    if (columns[i]!.name === name) return i as i64;
  return -1;
}

// Each name only `to` has paired with one only `from` has when `ask` says it was renamed, asked in
// `to`'s order and then `from`'s, the first yes taken: [from name, to name] per rename.
function renames(
  what: string,
  from: string[],
  to: string[],
  ask: (question: string) => boolean,
): [string, string][] {
  let paired: [string, string][] = [];
  let taken = new Set<string>();
  for (const b of to) {
    if (from.includes(b)) continue;
    for (const a of from) {
      if (to.includes(a) || taken.has(a)) continue;
      if (ask(`is ${what}${quoted(a)} renamed to ${quoted(b)}?`)) {
        taken.add(a.clone());
        paired.push([a.clone(), b.clone()]);
        break;
      }
    }
  }
  return paired;
}

function names(tables: Ref<Table[]>): string[] {
  let out: string[] = [];
  for (const t of tables) out.push(t.name.clone());
  return out;
}

function columnNames(columns: Ref<Column[]>): string[] {
  let out: string[] = [];
  for (const c of columns) out.push(c.name.clone());
  return out;
}

function createTable(name: string, columns: Ref<Column[]>): string {
  let defs: string[] = [];
  for (const c of columns) defs.push(definition(c));
  return `CREATE TABLE ${quoted(name)} (\n  ${defs.join(",\n  ")}\n);`;
}

// The statements taking table `a` to `b`, named `name` by then. SQLite can't change a column's type
// or nullability, nor add a NOT NULL column, in place, so such a table is made anew under its own
// name and its rows copied across, as SQLite's documentation lays out. That remake's rename runs in
// legacy mode, so views naming the table aren't checked while it is briefly gone, and keep its name.
function alterTable(
  dialect: Dialect,
  name: string,
  a: Ref<Table>,
  b: Ref<Table>,
  ask: (question: string) => boolean,
): string[] {
  const t = quoted(name);
  let out: string[] = [];
  const renamed = renames(
    `${t}.`,
    columnNames(a.columns),
    columnNames(b.columns),
    ask.clone(),
  );
  // The column of `a` each column of `b` holds the values of, or undefined for a new one.
  let sources: (string | undefined)[] = [];
  let rebuild = false;
  for (const c of b.columns) {
    let source: string | undefined = undefined;
    for (const [old, now] of renamed) if (now === c.name) source = old.clone();
    if (source === undefined && findColumn(a.columns, c.name) >= 0)
      source = c.name.clone();
    if (dialect === "sqlite") {
      if (source === undefined && !c.nullable) rebuild = true;
      if (
        source !== undefined &&
        changed(dialect, a.columns[findColumn(a.columns, source!) as usize]!, c)
      )
        rebuild = true;
    }
    sources.push(source);
  }
  if (rebuild) {
    const temporary = quoted(`__new_${name}`);
    let into: string[] = [];
    let picked: string[] = [];
    for (let i: usize = 0; i < b.columns.length; i++) {
      if (sources[i] === undefined) continue;
      into.push(quoted(b.columns[i]!.name));
      picked.push(quoted(sources[i]!));
    }
    out.push(createTable(`__new_${name}`, b.columns));
    if (into.length > 0)
      out.push(
        `INSERT INTO ${temporary} (${into.join(", ")}) SELECT ${picked.join(", ")} FROM ${t};`,
      );
    out.push("PRAGMA legacy_alter_table=ON;");
    out.push(`DROP TABLE ${t};`);
    out.push(`ALTER TABLE ${temporary} RENAME TO ${t};`);
    out.push("PRAGMA legacy_alter_table=OFF;");
    return out;
  }
  for (const [old, now] of renamed)
    out.push(
      `ALTER TABLE ${t} RENAME COLUMN ${quoted(old)} TO ${quoted(now)};`,
    );
  for (let i: usize = 0; i < b.columns.length; i++) {
    const c: Ref<Column> = b.columns[i]!;
    const column = quoted(c.name);
    if (sources[i] === undefined) {
      if (!c.nullable)
        out.push(
          `-- ${t}.${column} is NOT NULL with no default, so adding it fails while ${t} has rows.`,
        );
      out.push(`ALTER TABLE ${t} ADD COLUMN ${definition(c)};`);
      continue;
    }
    const was: Ref<Column> =
      a.columns[findColumn(a.columns, sources[i]!) as usize]!;
    if (fishType(dialect, was.type) !== fishType(dialect, c.type))
      out.push(
        `ALTER TABLE ${t} ALTER COLUMN ${column} TYPE ${c.type} USING ${column}::${c.type};`,
      );
    if (was.nullable && !c.nullable)
      out.push(`ALTER TABLE ${t} ALTER COLUMN ${column} SET NOT NULL;`);
    if (!was.nullable && c.nullable)
      out.push(`ALTER TABLE ${t} ALTER COLUMN ${column} DROP NOT NULL;`);
  }
  for (const c of a.columns) {
    let kept = findColumn(b.columns, c.name) >= 0;
    for (const [old, _] of renamed) if (old === c.name) kept = true;
    if (!kept) out.push(`ALTER TABLE ${t} DROP COLUMN ${quoted(c.name)};`);
  }
  return out;
}

// The SQL migrating a database holding `from`'s tables to `to`'s, empty when they match: table
// renames, new tables, each kept table's changes, then dropped tables.
export function diffSql(
  dialect: Dialect,
  from: Ref<Table[]>,
  to: Ref<Table[]>,
  ask: (question: string) => boolean,
): string {
  const renamed = renames("the table ", names(from), names(to), ask.clone());
  let out: string[] = [];
  for (const [old, now] of renamed)
    out.push(`ALTER TABLE ${quoted(old)} RENAME TO ${quoted(now)};`);
  for (const b of to) {
    let source = find(from, b.name) >= 0 ? b.name.clone() : "";
    for (const [old, now] of renamed) if (now === b.name) source = old.clone();
    if (source === "") out.push(createTable(b.name, b.columns));
  }
  for (const b of to) {
    let source = find(from, b.name) >= 0 ? b.name.clone() : "";
    for (const [old, now] of renamed) if (now === b.name) source = old.clone();
    if (source !== "")
      for (const s of alterTable(
        dialect,
        b.name,
        from[find(from, source) as usize]!,
        b,
        ask.clone(),
      ))
        out.push(s);
  }
  for (const a of from) {
    let kept = find(to, a.name) >= 0;
    for (const [old, _] of renamed) if (old === a.name) kept = true;
    if (!kept) out.push(`DROP TABLE ${quoted(a.name)};`);
  }
  if (out.length === 0) return "";
  // A rename carries views and triggers along only with legacy_alter_table off, which Apple's
  // system SQLite doesn't default to.
  if (dialect === "sqlite" && out.some((s) => s.includes(" RENAME ")))
    out.unshift("PRAGMA legacy_alter_table=OFF;");
  return `${out.join("\n")}\n`;
}
