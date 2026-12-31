// Unit and end-to-end LSP tests for SQL completion and hover inside `sql` tagged templates.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import {
  sqlCompletions,
  sqlHover,
  sqlTemplateAt,
  type SqlCompletionItem,
} from "../../src/lsp_sql.fsh";
import { Server, type Params } from "../../src/lsp.fsh";
import { parseSchema, type SqlTable } from "../../src/sql.fsh";
import { removed, same, scratch } from "./support.fsh";

const SAMPLE_SCHEMA = [
  "CREATE TABLE users (",
  "  id INTEGER PRIMARY KEY,",
  "  email TEXT NOT NULL,",
  "  bio TEXT,",
  "  score REAL NOT NULL DEFAULT 0",
  ");",
  "",
  "CREATE TABLE posts (",
  "  id INTEGER PRIMARY KEY,",
  "  user_id INTEGER NOT NULL,",
  "  title TEXT NOT NULL,",
  "  body TEXT,",
  "  payload BLOB",
  ");",
  "",
  "CREATE TABLE comments (",
  "  id INTEGER PRIMARY KEY,",
  "  post_id INTEGER NOT NULL,",
  "  content TEXT NOT NULL",
  ");",
].join("\n");

function sampleTables(): SqlTable[] {
  try {
    return parseSchema(SAMPLE_SCHEMA, "schema.sql", { start: 0, end: 0 });
  } catch (e) {
    assert(false, `sample schema failed to parse: ${e.message}`);
    return [];
  }
}

function labelsOf(items: Ref<SqlCompletionItem[]>): string[] {
  let out: string[] = [];
  for (const item of items) out.push(item.label);
  return out;
}

function findItem(
  items: Ref<SqlCompletionItem[]>,
  label: string,
): SqlCompletionItem | undefined {
  for (const item of items) {
    if (item.label === label) return item.clone();
  }
  return undefined;
}

function cursorIn(srcWithPipe: string): { text: string; offset: usize } {
  const idx = srcWithPipe.indexOf("|");
  assert(idx >= 0, "test fixture must contain '|' cursor marker");
  const pos = idx as usize;
  return {
    text: srcWithPipe.slice(0, idx) + srcWithPipe.slice(idx + 1),
    offset: pos,
  };
}

function writeDoc(dir: string, name: string, content: string): string {
  const p = join(dir, name);
  try {
    writeFileSync(p, content);
  } catch (e) {
    assert(false, `failed to write ${p}: ${e.message}`);
  }
  return p;
}

test("table completion after FROM, JOIN, UPDATE, INSERT INTO, TABLE in unfinished queries", () => {
  const tables = sampleTables();

  // Unfinished SELECT ... FROM
  {
    const { text, offset } = cursorIn("const q = sql`SELECT * FROM |`;");
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completions after FROM");
    same(
      labelsOf(items!).join(","),
      "users,posts,comments",
      "all tables after FROM",
    );
    const u = findItem(items!, "users");
    assert(
      u !== undefined &&
        (u!.detail ?? "").includes("id") &&
        (u!.detail ?? "").includes("email") &&
        u!.documentation.value.includes("CREATE TABLE users"),
      "users table item should include column summary and markdown docs",
    );
  }

  // Unclosed backtick at EOF with prefix filtering
  {
    const { text, offset } = cursorIn("const q = sql`SELECT * FROM po|");
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completions in unclosed template");
    same(labelsOf(items!).join(","), "posts", "prefix-filtered table after FROM");
  }

  // JOIN and LEFT JOIN
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT * FROM users u LEFT JOIN |`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completions after LEFT JOIN");
    same(
      labelsOf(items!).join(","),
      "users,posts,comments",
      "all tables after LEFT JOIN",
    );
  }

  // UPDATE with prefix
  {
    const { text, offset } = cursorIn("const q = sql`UPDATE us|`;");
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completions after UPDATE");
    same(labelsOf(items!).join(","), "users", "filtered table after UPDATE");
  }

  // INSERT INTO
  {
    const { text, offset } = cursorIn("const q = sql`INSERT INTO c|`;");
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completions after INSERT INTO");
    same(
      labelsOf(items!).join(","),
      "comments",
      "filtered table after INSERT INTO",
    );
  }

  // TABLE keyword and generic sql<Row>`...`
  {
    const { text, offset } = cursorIn(
      "const q = sql<Row>`ALTER TABLE |`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completions in sql<Row> template");
    same(
      labelsOf(items!).join(","),
      "users,posts,comments",
      "all tables after TABLE",
    );
  }

  // Comma in FROM clause
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT * FROM users, |`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completions after FROM comma");
    same(
      labelsOf(items!).join(","),
      "users,posts,comments",
      "all tables after comma in FROM",
    );
  }
});

test("qualified column completion resolves table aliases and table names with nullability", () => {
  const tables = sampleTables();

  // Alias `u.` in SELECT before FROM is finished
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT u.| FROM users u JOIN posts p ON u.id = p.user_id`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions after u.");
    same(
      labelsOf(items!).join(","),
      "id,email,bio,score",
      "only users columns after u.",
    );
    const email = findItem(items!, "email");
    const bio = findItem(items!, "bio");
    assert(
      email !== undefined &&
        (email!.detail ?? "").includes("text") &&
        (email!.detail ?? "").includes("NOT NULL"),
      `email detail should show text NOT NULL, got ${email?.detail ?? ""}`,
    );
    assert(
      bio !== undefined &&
        (bio!.detail ?? "").includes("text") &&
        (bio!.detail ?? "").includes("nullable"),
      `bio detail should show text nullable, got ${bio?.detail ?? ""}`,
    );
  }

  // Prefix filter after `p.` in LEFT JOIN (all columns become nullable)
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT p.t| FROM users AS u LEFT JOIN posts p ON u.id = p.user_id`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions after p.t");
    same(labelsOf(items!).join(","), "title", "prefix-filtered p.t -> title");
    const title = findItem(items!, "title");
    assert(
      title !== undefined &&
        (title!.detail ?? "").includes("nullable") &&
        title!.documentation.value.includes("LEFT JOIN"),
      "LEFT JOIN column should be marked nullable",
    );
  }

  // Direct table name qualifier `users.`
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT users.s| FROM users`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions after users.s");
    same(labelsOf(items!).join(","), "score", "users.s -> score");
  }

  // Unknown alias returns empty
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT z.| FROM users u`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected SQL completion list for unknown alias");
    same(`${items!.length}`, "0", "unknown alias offers no columns");
  }
});

test("unqualified column completion across clauses and before FROM is typed", () => {
  const tables = sampleTables();

  // SELECT with FROM present
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT id, | FROM users`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions in SELECT");
    same(
      labelsOf(items!).join(","),
      "id,email,bio,score",
      "users columns in SELECT",
    );
  }

  // SELECT before FROM is typed yet -> all schema tables' columns, prefix-filtered
  {
    const { text, offset } = cursorIn("const q = sql`SELECT pay|`;");
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions before FROM");
    same(labelsOf(items!).join(","), "payload", "all-table fallback finds payload");
  }

  // WHERE clause with interpolation before cursor
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT id FROM users WHERE id = ${userId} AND em|`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions in WHERE");
    same(labelsOf(items!).join(","), "email", "WHERE prefix filter");
  }

  // UPDATE SET clause
  {
    const { text, offset } = cursorIn("const q = sql`UPDATE users SET |`;");
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions in SET");
    same(
      labelsOf(items!).join(","),
      "id,email,bio,score",
      "UPDATE SET columns",
    );
  }

  // ORDER BY, GROUP BY, HAVING, ON, RETURNING
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT id FROM posts ORDER BY t|`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions in ORDER BY");
    same(labelsOf(items!).join(","), "title", "ORDER BY column completion");
  }
  {
    const { text, offset } = cursorIn(
      "const q = sql`DELETE FROM users WHERE id = ${id} RETURNING |`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions in RETURNING");
    same(
      labelsOf(items!).join(","),
      "id,email,bio,score",
      "RETURNING column completion",
    );
  }

  // INSERT INTO tbl (...) column list
  {
    const { text, offset } = cursorIn(
      "const q = sql`INSERT INTO posts (user_id, |`;",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(items !== undefined, "expected completions in INSERT column list");
    same(
      labelsOf(items!).join(","),
      "id,user_id,title,body,payload",
      "INSERT column list offers posts columns",
    );
  }
});

test("hover on tables, aliases, qualified and unqualified columns, and non-hoverable tokens", () => {
  const tables = sampleTables();

  // Hover on table name in FROM
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT id FROM us|ers`;",
    );
    const h = sqlHover(text, offset, tables);
    assert(h !== undefined, "expected hover on table name");
    assert(
      h!.value.includes("table `users`") &&
        h!.value.includes("email TEXT NOT NULL") &&
        h!.value.includes("bio TEXT NULL"),
      `unexpected table hover: ${h!.value}`,
    );
  }

  // Hover on table alias in qualified ref `u.email`
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT |u.email FROM users u`;",
    );
    const h = sqlHover(text, offset, tables);
    assert(h !== undefined, "expected hover on table alias");
    assert(
      h!.value.includes("table `users`") && h!.value.includes("alias `u`"),
      `unexpected alias hover: ${h!.value}`,
    );
  }

  // Hover on qualified column `u.email` (NOT NULL)
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT u.em|ail FROM users u`;",
    );
    const h = sqlHover(text, offset, tables);
    assert(h !== undefined, "expected hover on qualified column u.email");
    assert(
      h!.value.includes("users.email") &&
        h!.value.includes("TEXT NOT NULL") &&
        h!.value.includes("`string`"),
      `unexpected qualified column hover: ${h!.value}`,
    );
  }

  // Hover on nullable qualified column `p.payload`
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT p.pay|load FROM posts p`;",
    );
    const h = sqlHover(text, offset, tables);
    assert(h !== undefined, "expected hover on p.payload");
    assert(
      h!.value.includes("posts.payload") &&
        h!.value.includes("BLOB nullable") &&
        h!.value.includes("`u8[] | null`"),
      `unexpected nullable blob hover: ${h!.value}`,
    );
  }

  // Hover on unqualified column `bio`
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT b|io FROM users`;",
    );
    const h = sqlHover(text, offset, tables);
    assert(h !== undefined, "expected hover on unqualified column bio");
    assert(
      h!.value.includes("users.bio") &&
        h!.value.includes("nullable") &&
        h!.value.includes("`string | null`"),
      `unexpected unqualified hover: ${h!.value}`,
    );
  }

  // Hover on keyword, whitespace, comment, string, unknown token -> undefined
  {
    const { text, offset } = cursorIn(
      "const q = sql`SEL|ECT id FROM users`;",
    );
    assert(
      sqlHover(text, offset, tables) === undefined,
      "hover on SQL keyword should be undefined",
    );
  }
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT | id FROM users`;",
    );
    assert(
      sqlHover(text, offset, tables) === undefined,
      "hover on whitespace should be undefined",
    );
  }
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT id FROM users WHERE email = 'em|ail'`;",
    );
    assert(
      sqlHover(text, offset, tables) === undefined,
      "hover inside SQL string literal should be undefined",
    );
  }
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT nope|col FROM users`;",
    );
    assert(
      sqlHover(text, offset, tables) === undefined,
      "hover on unknown column should be undefined",
    );
  }
});

test("cursor inside ${...} interpolation is not hijacked by SQL completion or hover", () => {
  const tables = sampleTables();

  // Cursor inside ${user|}
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT email FROM users WHERE id = ${user|}`;",
    );
    assert(
      sqlTemplateAt(text, offset) === undefined,
      "cursor inside ${...} must not be treated as SQL text",
    );
    assert(
      sqlCompletions(text, offset, tables) === undefined,
      "sqlCompletions must return undefined inside ${...}",
    );
    assert(
      sqlHover(text, offset, tables) === undefined,
      "sqlHover must return undefined inside ${...}",
    );
  }

  // Cursor inside nested braces inside ${...}
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT email FROM users WHERE id = ${(() => { return x|; })()}`;",
    );
    assert(
      sqlTemplateAt(text, offset) === undefined,
      "cursor inside nested braces in ${...} must not be treated as SQL text",
    );
  }

  // Cursor right after closing `}` IS back in SQL text
  {
    const { text, offset } = cursorIn(
      "const q = sql`SELECT email FROM users WHERE id = ${userId} AND |`;",
    );
    assert(
      sqlTemplateAt(text, offset) !== undefined,
      "cursor after ${...} should be in SQL text",
    );
    const items = sqlCompletions(text, offset, tables);
    assert(
      items !== undefined && findItem(items!, "email") !== undefined,
      "column completion should work after ${...}",
    );
  }

  // Non-sql identifier ending in sql is ignored
  {
    const { text, offset } = cursorIn(
      "const q = mysql`SELECT * FROM |`;",
    );
    assert(
      sqlTemplateAt(text, offset) === undefined,
      "mysql tagged template must not be treated as sql template",
    );
  }
});

test("end-to-end Server.request dispatches SQL completion and hover via [sql] schema", () => {
  const dir = scratch("fishc-lsp-sql-");
  writeDoc(
    dir,
    "fish.toml",
    '[package]\nname = "demo"\nversion = "0.1.0"\n\n[sql]\nschema = "schema.sql"\n',
  );
  writeDoc(dir, "schema.sql", SAMPLE_SCHEMA + "\n");
  const mainPath = writeDoc(
    dir,
    "main.fsh",
    [
      'import { sql } from "std:query";',
      "function demo(userId: i64) {",
      "  const q1 = sql`SELECT u.email, bio FROM users u WHERE id = ${userId}`;",
      "  const q2 = sql`SELECT * FROM `;",
      "  const q3 = sql`SELECT u. FROM users u`;",
      "}",
    ].join("\n") + "\n",
  );
  const uri = pathToFileURL(mainPath).href;
  const docText = [
    'import { sql } from "std:query";',
    "function demo(userId: i64) {",
    "  const q1 = sql`SELECT u.email, bio FROM users u WHERE id = ${userId}`;",
    "  const q2 = sql`SELECT * FROM `;",
    "  const q3 = sql`SELECT u. FROM users u`;",
    "}",
  ].join("\n") + "\n";

  let server = new Server();
  server.documents.set(uri, docText);

  // 1. Table completion after FROM on line 3, char 31
  const pTable: Params = {
    textDocument: { uri },
    position: { line: 3, character: 31 },
  };
  const tableReply = server.request("textDocument/completion", pTable);
  assert("result" in tableReply, "table completion reply should succeed");
  if ("result" in tableReply) {
    assert(
      tableReply.result.includes('"label":"users"') &&
        tableReply.result.includes('"label":"posts"') &&
        tableReply.result.includes('"label":"comments"'),
      `unexpected table completion JSON: ${tableReply.result}`,
    );
  }

  // 2. Qualified column completion after `u.` on line 4, char 26
  const pCol: Params = {
    textDocument: { uri },
    position: { line: 4, character: 26 },
  };
  const colReply = server.request("textDocument/completion", pCol);
  assert("result" in colReply, "column completion reply should succeed");
  if ("result" in colReply) {
    assert(
      colReply.result.includes('"label":"email"') &&
        colReply.result.includes('"label":"bio"') &&
        !colReply.result.includes('"label":"title"'),
      `unexpected qualified column completion JSON: ${colReply.result}`,
    );
  }

  // 3. Hover on qualified column `u.email` (line 2, char 27 is inside `email`)
  const pHoverCol: Params = {
    textDocument: { uri },
    position: { line: 2, character: 27 },
  };
  const hoverColReply = server.request("textDocument/hover", pHoverCol);
  assert("result" in hoverColReply, "column hover reply should succeed");
  if ("result" in hoverColReply) {
    assert(
      hoverColReply.result.includes('"kind":"markdown"') &&
        hoverColReply.result.includes("users.email") &&
        hoverColReply.result.includes("NOT NULL"),
      `unexpected column hover JSON: ${hoverColReply.result}`,
    );
  }

  // 4. Hover on table `users` (line 2, char 43)
  const pHoverTbl: Params = {
    textDocument: { uri },
    position: { line: 2, character: 43 },
  };
  const hoverTblReply = server.request("textDocument/hover", pHoverTbl);
  assert("result" in hoverTblReply, "table hover reply should succeed");
  if ("result" in hoverTblReply) {
    assert(
      hoverTblReply.result.includes("table `users`") &&
        hoverTblReply.result.includes("email TEXT NOT NULL"),
      `unexpected table hover JSON: ${hoverTblReply.result}`,
    );
  }

  // 5. Hover on SQL keyword `SELECT` (line 2, char 19) -> "null"
  const pHoverKw: Params = {
    textDocument: { uri },
    position: { line: 2, character: 19 },
  };
  const hoverKwReply = server.request("textDocument/hover", pHoverKw);
  if ("result" in hoverKwReply) {
    same(hoverKwReply.result, "null", "hover on SQL keyword returns null");
  }

  // 6. Graceful behavior when no [sql] schema is configured
  const noSchemaDir = scratch("fishc-lsp-nosql-");
  writeDoc(
    noSchemaDir,
    "fish.toml",
    '[package]\nname = "nosql"\nversion = "0.1.0"\n',
  );
  const noSchemaFile = writeDoc(
    noSchemaDir,
    "main.fsh",
    "const q = sql`SELECT * FROM `;\n",
  );
  const noSchemaUri = pathToFileURL(noSchemaFile).href;
  server.documents.set(noSchemaUri, "const q = sql`SELECT * FROM `;\n");
  const pNoSchemaComp: Params = {
    textDocument: { uri: noSchemaUri },
    position: { line: 0, character: 28 },
  };
  const noSchemaComp = server.request("textDocument/completion", pNoSchemaComp);
  if ("result" in noSchemaComp) {
    same(
      noSchemaComp.result,
      '{"isIncomplete":false,"items":[]}',
      "no schema returns empty completions without crashing",
    );
  }
  const pNoSchemaHover: Params = {
    textDocument: { uri: noSchemaUri },
    position: { line: 0, character: 15 },
  };
  const noSchemaHover = server.request("textDocument/hover", pNoSchemaHover);
  if ("result" in noSchemaHover) {
    same(
      noSchemaHover.result,
      "null",
      "no schema hover returns null without crashing",
    );
  }

  removed(dir);
  removed(noSchemaDir);
});
