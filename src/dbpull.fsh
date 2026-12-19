// `fishc db pull`: a live database's tables read as Fish types, a row type per table and a `DB`
// type naming them all, the shape std:query's `Kysely<DB>` and a `sql<Row>` template take. The
// columns are read by a small Fish program over std:postgres or std:sqlite, which fishc builds once
// and keeps, so fishc itself links neither client.

// A column as the program reports it: its table or view, its name, the type the database gives
// it, and 1 when it can be null.
export type DbColumn = {
  table: string;
  column: string;
  type: string;
  nullable: i64;
};

export type Dialect = "postgres" | "sqlite";

// The program fishc builds to read a database's columns, or with a second argument `views` the
// names of its views: it prints them as JSON, or why they can't be read on stderr, exiting 1. A
// SQLite file is opened read-only, so nothing is made or changed; an INTEGER PRIMARY KEY alone in
// its table is the rowid, which is never null.
export const PULL_PROGRAM = `import { Pool } from "std:postgres";
import { Database } from "std:sqlite";

type Column = { table: string; column: string; type: string; nullable: i64 };
type View = { name: string };

const POSTGRES = "select c.table_name as \\"table\\", c.column_name as \\"column\\", c.udt_name as \\"type\\", case when c.is_nullable = 'YES' then 1 else 0 end as nullable from information_schema.columns c where c.table_schema = current_schema() order by c.table_name, c.ordinal_position";

const SQLITE = "select m.name as \\"table\\", p.name as \\"column\\", p.type as \\"type\\", case when p.\\"notnull\\" = 1 or (p.pk = 1 and upper(p.type) = 'INTEGER' and (select count(*) from pragma_table_info(m.name) k where k.pk > 0) = 1) then 0 else 1 end as nullable from sqlite_master m join pragma_table_info(m.name) p where m.type in ('table', 'view') and m.name not like 'sqlite_%' order by m.name, p.cid";

const POSTGRES_VIEWS = "select table_name as name from information_schema.views where table_schema = current_schema()";

const SQLITE_VIEWS = "select name from sqlite_master where type = 'view'";

async function main(): Promise<void> {
  const url = process.argv.length > 2 ? process.argv[2] : "";
  const views = process.argv.length > 3 && process.argv[3] === "views";
  try {
    if (url.startsWith("postgres://") || url.startsWith("postgresql://")) {
      const pool = await Pool.connect(url);
      if (views) console.log(JSON.stringify(await pool.query<View>(POSTGRES_VIEWS)));
      else console.log(JSON.stringify(await pool.query<Column>(POSTGRES)));
    } else {
      const db = await Database.open(url, { readonly: true });
      if (views) console.log(JSON.stringify(await db.query<View>(SQLITE_VIEWS)));
      else console.log(JSON.stringify(await db.query<Column>(SQLITE)));
    }
  } catch (e) {
    console.error(e.message);
    process.exit(1);
  }
}
`;

// Which client reads `url`: a postgres:// or postgresql:// URL is a Postgres server, anything
// else the path of a SQLite file.
export function dialectOf(url: string): Dialect {
  return url.startsWith("postgres://") || url.startsWith("postgresql://")
    ? "postgres"
    : "sqlite";
}

// The Fish type std's client reads a column of `type` into. Postgres names its type by udt_name;
// what it has no closer type for is read as the server's text. SQLite goes by the declared type's
// affinity, as SQLite itself decides it, with dates and times, which it keeps as text, as strings.
export function fishType(dialect: Dialect, type: string): string {
  const t = type.toLowerCase();
  if (dialect === "postgres") {
    if (t === "bool") return "boolean";
    if (t === "int2" || t === "int4" || t === "int8" || t === "oid")
      return "i64";
    if (t === "float4" || t === "float8") return "f64";
    if (t === "json" || t === "jsonb") return "Json";
    if (t === "bytea") return "u8[]";
    return "string";
  }
  if (t.includes("int")) return "i64";
  if (t.includes("char") || t.includes("clob") || t.includes("text"))
    return "string";
  if (t.includes("blob")) return "u8[]";
  if (t === "") return "Json";
  if (t.includes("real") || t.includes("floa") || t.includes("doub"))
    return "f64";
  if (t.includes("date") || t.includes("time")) return "string";
  if (t.includes("bool")) return "i64";
  return "f64";
}

// A table's or column's name as a property: bare when it is an identifier, else quoted.
function key(name: string): string {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) ? name : JSON.stringify(name);
}

// A table's name as a type's: its words capitalized and joined, `user_accounts` as `UserAccounts`,
// made unique among `taken`.
function typeName(table: string, taken: Ref<Set<string>>): string {
  let name = "";
  for (const word of table.split(/[^A-Za-z0-9]+/))
    if (word.length > 0) name += word.slice(0, 1).toUpperCase() + word.slice(1);
  if (name === "" || /^[0-9]/.test(name)) name = `Table${name}`;
  let unique = name;
  for (let n = 2; taken.has(unique); n++) unique = `${name}${n}`;
  return unique;
}

// The Fish source `fishc db pull` writes for `columns`, in the order the database gave them.
export function tableTypes(dialect: Dialect, columns: Ref<DbColumn[]>): string {
  let taken = new Set<string>(["DB", "Json"]);
  let lines = [
    `// Written by \`fishc db pull\` from a ${dialect === "postgres" ? "Postgres" : "SQLite"} database; run it again when the schema changes.`,
  ];
  let tables: string[] = [];
  let i: usize = 0;
  while (i < columns.length) {
    const table = columns[i]!.table;
    const name = typeName(table, taken);
    taken.add(name);
    let fields: string[] = [];
    while (i < columns.length && columns[i]!.table === table) {
      const c: Ref<DbColumn> = columns[i]!;
      fields.push(
        `${key(c.column)}: ${fishType(dialect, c.type)}${c.nullable === 1 ? " | null" : ""}`,
      );
      i++;
    }
    lines.push(`export type ${name} = { ${fields.join("; ")} };`);
    tables.push(`${key(table)}: ${name}`);
  }
  lines.push(
    tables.length === 0
      ? "export type DB = {};"
      : `export type DB = { ${tables.join("; ")} };`,
  );
  return `${lines.join("\n")}\n`;
}
