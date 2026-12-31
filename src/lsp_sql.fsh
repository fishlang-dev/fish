// Completion and hover inside `sql` tagged templates, backed by `[sql] schema` in `fish.toml`,
// `parseSchema`, and `checkQuery` from `src/sql.fsh`. Works on unfinished queries while leaving
// `${...}` interpolations to normal Fish LSP requests.
import { Lines } from "./diag.fsh";
import { sqlSchemaOf } from "./manifest.fsh";
import type { Span } from "./parser.fsh";
import {
  checkQuery,
  parseSchema,
  type QueryShape,
  type SqlColumn,
  type SqlTable,
  type SqlType,
} from "./sql.fsh";

// LSP CompletionItemKind constants.
const KIND_FIELD: i64 = 5;
const KIND_CLASS: i64 = 7;

export type SqlPosition = { line: usize; character: usize };
export type SqlRange = { start: SqlPosition; end: SqlPosition };

export type SqlCompletionItem = {
  label: string;
  kind: i64;
  detail?: string;
  documentation: { kind: "markdown"; value: string };
};

export type SqlHover = {
  value: string;
  range: SqlRange;
};

export type SqlPart = {
  text: string;
  start: usize;
  end: usize;
};

export type SqlTemplateContext = {
  parts: SqlPart[];
  cursorPart: usize;
  cursorOffsetInPart: usize;
  templateStart: usize;
  templateEnd: usize;
};

type SqlToken = {
  kind: "word" | "name" | "number" | "string" | "punct" | "param";
  text: string;
  raw: string;
  start: usize;
  end: usize;
  partIndex: usize;
};

type OffsetSpan = { start: usize; end: usize };

type QuerySource = {
  alias: string;
  table: string;
  nullable: boolean;
  tableStart: usize;
  tableEnd: usize;
  aliasStart: usize;
  aliasEnd: usize;
};

const SQL_KEYWORDS = [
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
  "first",
  "last",
  "distinct",
  "all",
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
  "table",
  "create",
  "alter",
  "drop",
  "exists",
  "cast",
];

function isFishIdentChar(c: string): boolean {
  return (
    (c >= "a" && c <= "z") ||
    (c >= "A" && c <= "Z") ||
    (c >= "0" && c <= "9") ||
    c === "_" ||
    c === "$"
  );
}

function isSqlWordStart(c: string): boolean {
  return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c === "_";
}

function isSqlWordChar(c: string): boolean {
  return isSqlWordStart(c) || (c >= "0" && c <= "9");
}

function isSpace(c: string): boolean {
  return c === " " || c === "\t" || c === "\n" || c === "\r";
}

function skipSpaces(text: string, pos: usize): usize {
  let i = pos;
  while (i < text.length && isSpace(text.charAt(i as i64))) i++;
  return i;
}

// Skip balanced `<...>` type arguments after `sql`, returning the index after `>` or -1 if
// malformed.
function skipTypeArgs(text: string, start: usize): i64 {
  if (start >= text.length || text.charAt(start as i64) !== "<") return -1;
  let i = start + 1;
  let angle: i64 = 1;
  let brace: i64 = 0;
  let paren: i64 = 0;
  let bracket: i64 = 0;
  while (i < text.length && angle > 0) {
    const c = text.charAt(i as i64);
    if (c === "/" && i + 1 < text.length && text.charAt((i + 1) as i64) === "/") {
      const nl = text.indexOf("\n", (i + 2) as i64);
      i = nl < 0 ? text.length : ((nl as usize) + 1);
      continue;
    }
    if (c === "/" && i + 1 < text.length && text.charAt((i + 1) as i64) === "*") {
      const close = text.indexOf("*/", (i + 2) as i64);
      if (close < 0) return -1;
      i = (close as usize) + 2;
      continue;
    }
    if (c === '"' || c === "'") {
      i = skipQuoted(text, i, c);
      continue;
    }
    if (c === "{") brace++;
    else if (c === "}") {
      if (brace > 0) brace--;
    } else if (c === "(") paren++;
    else if (c === ")") {
      if (paren > 0) paren--;
    } else if (c === "[") bracket++;
    else if (c === "]") {
      if (bracket > 0) bracket--;
    } else if (c === "<" && brace === 0 && paren === 0 && bracket === 0) {
      angle++;
    } else if (c === ">" && brace === 0 && paren === 0 && bracket === 0) {
      angle--;
    } else if (c === ";" && brace === 0 && paren === 0 && bracket === 0) {
      return -1;
    }
    i++;
  }
  return angle === 0 ? (i as i64) : -1;
}

function skipQuoted(text: string, start: usize, quote: string): usize {
  let i = start + 1;
  while (i < text.length) {
    const c = text.charAt(i as i64);
    if (c === "\\") {
      i += 2;
      continue;
    }
    if (c === quote) return i + 1;
    if (c === "\n") return i + 1;
    i++;
  }
  return text.length;
}

// Scan a Fish source range (either the whole file or the inside of a `${...}` interpolation)
// looking for a `sql` tagged template whose static SQL text contains `offset`.
// Returns `{ next, found }`, where `next` is the index after the scanned range (or closing `}`
// when `stopAtBrace` is true).
function scanForSqlTemplate(
  text: string,
  from: usize,
  offset: usize,
  stopAtBrace: boolean,
): { next: usize; found?: SqlTemplateContext } {
  let i = from;
  let braceDepth: i64 = stopAtBrace ? 1 : 0;
  while (i < text.length) {
    const c = text.charAt(i as i64);
    // Line comment
    if (c === "/" && i + 1 < text.length && text.charAt((i + 1) as i64) === "/") {
      const nl = text.indexOf("\n", (i + 2) as i64);
      i = nl < 0 ? text.length : ((nl as usize) + 1);
      continue;
    }
    // Block comment
    if (c === "/" && i + 1 < text.length && text.charAt((i + 1) as i64) === "*") {
      const close = text.indexOf("*/", (i + 2) as i64);
      i = close < 0 ? text.length : ((close as usize) + 2);
      continue;
    }
    // Quoted string
    if (c === '"' || c === "'") {
      i = skipQuoted(text, i, c);
      continue;
    }
    // Braces when inside `${...}`
    if (stopAtBrace) {
      if (c === "{") {
        braceDepth++;
        i++;
        continue;
      }
      if (c === "}") {
        braceDepth--;
        i++;
        if (braceDepth === 0) return { next: i };
        continue;
      }
    }
    // Non-sql template literal: scan its interpolations so nested `sql` templates still work.
    if (c === "`") {
      const inner = scanTemplateLiteral(text, i, offset, false);
      if (inner.found !== undefined) return { next: inner.next, found: inner.found };
      i = inner.next;
      continue;
    }
    // Potential `sql` tagged template
    if (
      c === "s" &&
      i + 3 <= text.length &&
      text.slice(i as i64, (i + 3) as i64) === "sql" &&
      (i === 0 || !isFishIdentChar(text.charAt((i - 1) as i64))) &&
      (i + 3 === text.length || !isFishIdentChar(text.charAt((i + 3) as i64)))
    ) {
      let after = skipSpaces(text, i + 3);
      if (after < text.length && text.charAt(after as i64) === "<") {
        const afterArgs = skipTypeArgs(text, after);
        if (afterArgs >= 0) after = skipSpaces(text, afterArgs as usize);
      }
      if (after < text.length && text.charAt(after as i64) === "`") {
        const scanned = scanTemplateLiteral(text, after, offset, true);
        if (scanned.found !== undefined)
          return { next: scanned.next, found: scanned.found };
        i = scanned.next;
        continue;
      }
      i += 3;
      continue;
    }
    i++;
  }
  return { next: i };
}

// Scan a template literal starting at the opening backtick `tickPos`.
function scanTemplateLiteral(
  text: string,
  tickPos: usize,
  offset: usize,
  isSql: boolean,
): { next: usize; found?: SqlTemplateContext } {
  let parts: SqlPart[] = [];
  let partStart = tickPos + 1;
  let i = tickPos + 1;
  let templateEnd = text.length;
  let closed = false;
  while (i < text.length) {
    const c = text.charAt(i as i64);
    if (c === "\\") {
      i += 2;
      continue;
    }
    if (c === "`") {
      if (isSql) {
        parts.push({
          text: text.slice(partStart as i64, i as i64),
          start: partStart,
          end: i,
        });
      }
      templateEnd = i + 1;
      closed = true;
      i = i + 1;
      break;
    }
    if (c === "$" && i + 1 < text.length && text.charAt((i + 1) as i64) === "{") {
      if (isSql) {
        parts.push({
          text: text.slice(partStart as i64, i as i64),
          start: partStart,
          end: i,
        });
      }
      const interp = scanForSqlTemplate(text, i + 2, offset, true);
      if (interp.found !== undefined)
        return { next: interp.next, found: interp.found };
      i = interp.next;
      partStart = i;
      continue;
    }
    i++;
  }
  // Unclosed template literal at EOF: still capture the trailing SQL part so completion works
  // while typing an unfinished query.
  if (!closed && isSql) {
    parts.push({
      text: text.slice(partStart as i64, text.length as i64),
      start: partStart,
      end: text.length,
    });
  }
  if (isSql) {
    for (let p: usize = 0; p < parts.length; p++) {
      const pStart = parts[p]!.start;
      const pEnd = parts[p]!.end;
      if (offset >= pStart && offset <= pEnd) {
        return {
          next: i,
          found: {
            parts,
            cursorPart: p,
            cursorOffsetInPart: offset - pStart,
            templateStart: tickPos,
            templateEnd,
          },
        };
      }
    }
  }
  return { next: i };
}

// Find the `sql` tagged template enclosing `offset` in Fish source `text`, or `undefined` when
// `offset` is outside any `sql` template or sits inside a `${...}` interpolation.
export function sqlTemplateAt(
  text: string,
  offset: usize,
): SqlTemplateContext | undefined {
  const clamped = Math.min(offset, text.length);
  return scanForSqlTemplate(text, 0, clamped, false).found;
}

// Load and parse the SQL schema configured by `[sql] schema` in the nearest `fish.toml`.
// Returns `undefined` when no schema is configured, unreadable, or fails to parse.
export function loadSqlSchema(
  entryPath: string,
  open: Ref<Map<string, string>>,
): SqlTable[] | undefined {
  const file = sqlSchemaOf(entryPath);
  if (file === undefined) return undefined;
  let schemaText = file!.text;
  const unsaved = open.get(file!.path);
  if (unsaved !== undefined) schemaText = unsaved!;
  if (schemaText === undefined) return undefined;
  const zero: Span = { start: 0, end: 0 };
  try {
    return parseSchema(schemaText!, file!.written, zero);
  } catch (_e) {
    return undefined;
  }
}

// Tolerantly lex all parts of a SQL template into tokens plus comment/string ranges. Never throws.
function lexSqlTolerant(parts: Ref<SqlPart[]>): {
  tokens: SqlToken[];
  comments: OffsetSpan[];
  strings: OffsetSpan[];
} {
  let tokens: SqlToken[] = [];
  let comments: OffsetSpan[] = [];
  let strings: OffsetSpan[] = [];
  for (let p: usize = 0; p < parts.length; p++) {
    if (p > 0) {
      tokens.push({
        kind: "param",
        text: "",
        raw: "",
        start: parts[p - 1]!.end,
        end: parts[p]!.start,
        partIndex: p,
      });
    }
    const part: Ref<SqlPart> = parts[p]!;
    const s = part.text;
    const base = part.start;
    let i: usize = 0;
    while (i < s.length) {
      const c = s.charAt(i as i64);
      if (isSpace(c)) {
        i++;
        continue;
      }
      if (c === "-" && i + 1 < s.length && s.charAt((i + 1) as i64) === "-") {
        const nl = s.indexOf("\n", (i + 2) as i64);
        const end: usize = nl < 0 ? s.length : (nl as usize);
        comments.push({ start: base + i, end: base + end });
        i = end;
        continue;
      }
      if (c === "/" && i + 1 < s.length && s.charAt((i + 1) as i64) === "*") {
        const close = s.indexOf("*/", (i + 2) as i64);
        const end: usize = close < 0 ? s.length : ((close as usize) + 2);
        comments.push({ start: base + i, end: base + end });
        i = end;
        continue;
      }
      if (isSqlWordStart(c)) {
        let j = i + 1;
        while (j < s.length && isSqlWordChar(s.charAt(j as i64))) j++;
        const raw = s.slice(i as i64, j as i64);
        tokens.push({
          kind: "word",
          text: raw.toLowerCase(),
          raw,
          start: base + i,
          end: base + j,
          partIndex: p,
        });
        i = j;
        continue;
      }
      if (c >= "0" && c <= "9") {
        let j = i + 1;
        while (j < s.length && s.charAt(j as i64) >= "0" && s.charAt(j as i64) <= "9")
          j++;
        if (
          j + 1 < s.length &&
          s.charAt(j as i64) === "." &&
          s.charAt((j + 1) as i64) >= "0" &&
          s.charAt((j + 1) as i64) <= "9"
        ) {
          j++;
          while (
            j < s.length &&
            s.charAt(j as i64) >= "0" &&
            s.charAt(j as i64) <= "9"
          )
            j++;
        }
        const raw = s.slice(i as i64, j as i64);
        tokens.push({
          kind: "number",
          text: raw,
          raw,
          start: base + i,
          end: base + j,
          partIndex: p,
        });
        i = j;
        continue;
      }
      if (c === "'" || c === '"') {
        let j = i + 1;
        let val = "";
        while (j < s.length) {
          if (
            s.charAt(j as i64) === c &&
            j + 1 < s.length &&
            s.charAt((j + 1) as i64) === c
          ) {
            val += c;
            j += 2;
          } else if (s.charAt(j as i64) === c) {
            j++;
            break;
          } else {
            val += s.charAt(j as i64);
            j++;
          }
        }
        const raw = s.slice(i as i64, j as i64);
        if (c === "'") {
          strings.push({ start: base + i, end: base + j });
          tokens.push({
            kind: "string",
            text: val,
            raw,
            start: base + i,
            end: base + j,
            partIndex: p,
          });
        } else {
          tokens.push({
            kind: "name",
            text: val.toLowerCase(),
            raw: val,
            start: base + i,
            end: base + j,
            partIndex: p,
          });
        }
        i = j;
        continue;
      }
      const two = s.slice(i as i64, Math.min(i + 2, s.length) as i64);
      if (
        two === "<>" ||
        two === "!=" ||
        two === "<=" ||
        two === ">=" ||
        two === "||"
      ) {
        tokens.push({
          kind: "punct",
          text: two,
          raw: two,
          start: base + i,
          end: base + i + 2,
          partIndex: p,
        });
        i += 2;
        continue;
      }
      tokens.push({
        kind: "punct",
        text: c,
        raw: c,
        start: base + i,
        end: base + i + 1,
        partIndex: p,
      });
      i++;
    }
  }
  return { tokens, comments, strings };
}

function insideAnySpan(spans: Ref<OffsetSpan[]>, offset: usize): boolean {
  for (const sp of spans) {
    if (offset > sp.start && offset <= sp.end) return true;
  }
  return false;
}

function isIdentToken(tok: Ref<SqlToken>): boolean {
  return (
    tok.kind === "name" ||
    (tok.kind === "word" && !SQL_KEYWORDS.includes(tok.text))
  );
}

function findTableIndex(tables: Ref<SqlTable[]>, nameLower: string): i64 {
  for (let i: usize = 0; i < tables.length; i++) {
    if (tables[i]!.name.toLowerCase() === nameLower) return i as i64;
  }
  return -1;
}

function findColumnIndex(table: Ref<SqlTable>, colLower: string): i64 {
  for (let i: usize = 0; i < table.columns.length; i++) {
    if (table.columns[i]!.name.toLowerCase() === colLower) return i as i64;
  }
  return -1;
}

// Extract referenced tables and aliases from `tokens` tolerantly, even on incomplete queries.
function extractSources(
  tokens: Ref<SqlToken[]>,
  tables: Ref<SqlTable[]>,
): QuerySource[] {
  let out: QuerySource[] = [];
  let depth: i64 = 0;
  let i: usize = 0;
  while (i < tokens.length) {
    const tok: Ref<SqlToken> = tokens[i]!;
    if (tok.kind === "punct" && tok.text === "(") {
      depth++;
      i++;
      continue;
    }
    if (tok.kind === "punct" && tok.text === ")") {
      if (depth > 0) depth--;
      i++;
      continue;
    }
    if (depth === 0 && tok.kind === "word") {
      if (tok.text === "from") {
        i++;
        while (i < tokens.length) {
          const parsed = readTableRef(tokens, i, tables, false);
          if (parsed.source !== undefined) out.push(parsed.source!);
          i = parsed.next;
          if (
            i < tokens.length &&
            tokens[i]!.kind === "punct" &&
            tokens[i]!.text === ","
          ) {
            i++;
            continue;
          }
          break;
        }
        continue;
      }
      if (tok.text === "join") {
        let isLeft = false;
        if (i >= 1 && tokens[i - 1]!.kind === "word" && tokens[i - 1]!.text === "left")
          isLeft = true;
        else if (
          i >= 2 &&
          tokens[i - 1]!.kind === "word" &&
          tokens[i - 1]!.text === "outer" &&
          tokens[i - 2]!.kind === "word" &&
          tokens[i - 2]!.text === "left"
        )
          isLeft = true;
        const parsed = readTableRef(tokens, i + 1, tables, isLeft);
        if (parsed.source !== undefined) out.push(parsed.source!);
        i = parsed.next;
        continue;
      }
      if (tok.text === "into" || tok.text === "update") {
        const parsed = readTableRef(tokens, i + 1, tables, false);
        if (parsed.source !== undefined) out.push(parsed.source!);
        i = parsed.next;
        continue;
      }
    }
    i++;
  }
  return out;
}

function readTableRef(
  tokens: Ref<SqlToken[]>,
  start: usize,
  tables: Ref<SqlTable[]>,
  nullable: boolean,
): { next: usize; source?: QuerySource } {
  if (start >= tokens.length) return { next: start };
  const nameTok: Ref<SqlToken> = tokens[start]!;
  if (!isIdentToken(nameTok)) return { next: start };
  const tblIdx = findTableIndex(tables, nameTok.text);
  let next = start + 1;
  let alias = nameTok.text;
  let aliasStart: usize = 0;
  let aliasEnd: usize = 0;
  if (
    next + 1 < tokens.length &&
    tokens[next]!.kind === "word" &&
    tokens[next]!.text === "as" &&
    isIdentToken(tokens[next + 1]!)
  ) {
    alias = tokens[next + 1]!.text;
    aliasStart = tokens[next + 1]!.start;
    aliasEnd = tokens[next + 1]!.end;
    next += 2;
  } else if (next < tokens.length && isIdentToken(tokens[next]!)) {
    alias = tokens[next]!.text;
    aliasStart = tokens[next]!.start;
    aliasEnd = tokens[next]!.end;
    next++;
  }
  if (tblIdx < 0) return { next };
  return {
    next,
    source: {
      alias,
      table: tables[tblIdx as usize]!.name,
      nullable,
      tableStart: nameTok.start,
      tableEnd: nameTok.end,
      aliasStart,
      aliasEnd,
    },
  };
}

function fishTypeOf(type: SqlType, nullable: boolean): string {
  let base = "i64";
  if (type === "real") base = "f64";
  else if (type === "text") base = "string";
  else if (type === "blob") base = "u8[]";
  return nullable ? `${base} | null` : base;
}

function nullabilityLabel(nullable: boolean): string {
  return nullable ? "nullable" : "NOT NULL";
}

function formatTableDetail(table: Ref<SqlTable>): string {
  let cols: string[] = [];
  const limit: usize = Math.min(table.columns.length, 6);
  for (let i: usize = 0; i < limit; i++) cols.push(table.columns[i]!.name);
  const suffix = table.columns.length > 6 ? ", ..." : "";
  return `table (${cols.join(", ")}${suffix})`;
}

function formatTableMarkdown(
  table: Ref<SqlTable>,
  alias?: string,
): string {
  const header =
    alias !== undefined && alias!.toLowerCase() !== table.name.toLowerCase()
      ? `**table \`${table.name}\`** (alias \`${alias!}\`)`
      : `**table \`${table.name}\`**`;
  let lines: string[] = [header, "", "```sql", `CREATE TABLE ${table.name} (`];
  for (let i: usize = 0; i < table.columns.length; i++) {
    const c: Ref<SqlColumn> = table.columns[i]!;
    const comma = i + 1 < table.columns.length ? "," : "";
    const nullTag = c.nullable ? "NULL" : "NOT NULL";
    const defTag = c.defaulted ? " DEFAULT" : "";
    lines.push(`  ${c.name} ${c.type.toUpperCase()} ${nullTag}${defTag}${comma}`);
  }
  lines.push(");");
  lines.push("```");
  return lines.join("\n");
}

function formatColumnDetail(
  tableName: string,
  col: Ref<SqlColumn>,
  effectiveNullable: boolean,
): string {
  return `${col.type} ${nullabilityLabel(effectiveNullable)} (${tableName})`;
}

function formatColumnMarkdown(
  tableName: string,
  col: Ref<SqlColumn>,
  effectiveNullable: boolean,
  viaLeftJoin: boolean,
): string {
  const nullText = viaLeftJoin
    ? "nullable (via LEFT JOIN)"
    : nullabilityLabel(effectiveNullable);
  const fish = fishTypeOf(col.type, effectiveNullable);
  let lines: string[] = [
    `\`\`\`sql\n${tableName}.${col.name}: ${col.type.toUpperCase()} ${nullabilityLabel(effectiveNullable)}\n\`\`\``,
    "",
    `- **Type**: \`${col.type}\` (Fish: \`${fish}\`)`,
    `- **Nullability**: ${nullText}`,
  ];
  if (col.defaulted) lines.push("- **Default**: has default / auto-generated");
  return lines.join("\n");
}

function makeTableCompletions(
  tables: Ref<SqlTable[]>,
  prefixLower: string,
): SqlCompletionItem[] {
  let out: SqlCompletionItem[] = [];
  for (const t of tables) {
    if (prefixLower !== "" && !t.name.toLowerCase().startsWith(prefixLower))
      continue;
    out.push({
      label: t.name,
      kind: KIND_CLASS,
      detail: formatTableDetail(t),
      documentation: { kind: "markdown", value: formatTableMarkdown(t) },
    });
  }
  return out;
}

function pushTableColumnCompletions(
  out: Mut<SqlCompletionItem[]>,
  table: Ref<SqlTable>,
  sourceNullable: boolean,
  prefixLower: string,
): void {
  for (const col of table.columns) {
    if (prefixLower !== "" && !col.name.toLowerCase().startsWith(prefixLower))
      continue;
    const effNull = col.nullable || sourceNullable;
    const viaLeft = sourceNullable && !col.nullable;
    out.push({
      label: col.name,
      kind: KIND_FIELD,
      detail: formatColumnDetail(table.name, col, effNull),
      documentation: {
        kind: "markdown",
        value: formatColumnMarkdown(table.name, col, effNull, viaLeft),
      },
    });
  }
}

// Check whether `beforeTokens` ends inside the column list of `INSERT INTO <table> ( ...`.
// Returns the matching `SqlTable` index, or -1.
function insertColumnListTable(
  beforeTokens: Ref<SqlToken[]>,
  tables: Ref<SqlTable[]>,
): i64 {
  let depth: i64 = 0;
  let openIdx: i64 = -1;
  for (let i = beforeTokens.length; i > 0; i--) {
    const t: Ref<SqlToken> = beforeTokens[i - 1]!;
    if (t.kind === "punct" && t.text === ")") depth++;
    else if (t.kind === "punct" && t.text === "(") {
      if (depth === 0) {
        openIdx = (i - 1) as i64;
        break;
      }
      depth--;
    }
  }
  if (openIdx < 2) return -1;
  const tblTok: Ref<SqlToken> = beforeTokens[(openIdx - 1) as usize]!;
  const intoTok: Ref<SqlToken> = beforeTokens[(openIdx - 2) as usize]!;
  if (
    intoTok.kind === "word" &&
    intoTok.text === "into" &&
    isIdentToken(tblTok)
  ) {
    return findTableIndex(tables, tblTok.text);
  }
  return -1;
}

// Find the most recent clause keyword in `beforeTokens` at paren depth 0.
function activeClause(beforeTokens: Ref<SqlToken[]>): string {
  let depth: i64 = 0;
  for (let i = beforeTokens.length; i > 0; i--) {
    const t: Ref<SqlToken> = beforeTokens[i - 1]!;
    if (t.kind === "punct" && t.text === ")") {
      depth++;
      continue;
    }
    if (t.kind === "punct" && t.text === "(") {
      if (depth > 0) depth--;
      continue;
    }
    if (depth !== 0 || t.kind !== "word") continue;
    const w = t.text;
    if (
      w === "select" ||
      w === "from" ||
      w === "join" ||
      w === "into" ||
      w === "update" ||
      w === "table" ||
      w === "where" ||
      w === "set" ||
      w === "having" ||
      w === "on" ||
      w === "returning" ||
      w === "values" ||
      w === "limit" ||
      w === "offset"
    )
      return w;
    if (w === "by" && i >= 2 && beforeTokens[i - 2]!.kind === "word") {
      const prevW = beforeTokens[i - 2]!.text;
      if (prevW === "order") return "order by";
      if (prevW === "group") return "group by";
    }
  }
  return "";
}

// SQL completion items at `offset` inside `text` against `tables`.
// Returns `undefined` when `offset` is not inside a `sql` tagged template (or is inside `${...}`).
export function sqlCompletions(
  text: string,
  offset: usize,
  tables: Ref<SqlTable[]>,
): SqlCompletionItem[] | undefined {
  const ctx = sqlTemplateAt(text, offset);
  if (ctx === undefined) return undefined;
  const { tokens, comments, strings } = lexSqlTolerant(ctx!.parts);
  if (insideAnySpan(comments, offset) || insideAnySpan(strings, offset))
    return [];

  const part: Ref<SqlPart> = ctx!.parts[ctx!.cursorPart]!;
  let wordStart = ctx!.cursorOffsetInPart;
  while (
    wordStart > 0 &&
    isSqlWordChar(part.text.charAt((wordStart - 1) as i64))
  ) {
    wordStart--;
  }
  const prefixLower = part.text
    .slice(wordStart as i64, ctx!.cursorOffsetInPart as i64)
    .toLowerCase();
  const beforeWordOffset = part.start + wordStart;

  let beforeTokens: SqlToken[] = [];
  for (const tok of tokens) {
    if (tok.end <= beforeWordOffset) beforeTokens.push(tok.clone());
  }

  const sources = extractSources(tokens, tables);
  const n = beforeTokens.length;

  // 1. Qualified column completion: `alias.` or `table.`
  if (
    n >= 2 &&
    beforeTokens[n - 1]!.kind === "punct" &&
    beforeTokens[n - 1]!.text === "." &&
    (beforeTokens[n - 2]!.kind === "word" ||
      beforeTokens[n - 2]!.kind === "name")
  ) {
    const qual = beforeTokens[n - 2]!.text.toLowerCase();
    let out: SqlCompletionItem[] = [];
    for (const s of sources) {
      if (s.alias === qual || s.table.toLowerCase() === qual) {
        const ti = findTableIndex(tables, s.table.toLowerCase());
        if (ti >= 0) {
          pushTableColumnCompletions(
            out,
            tables[ti as usize]!,
            s.nullable,
            prefixLower,
          );
          return out;
        }
      }
    }
    const direct = findTableIndex(tables, qual);
    if (direct >= 0) {
      pushTableColumnCompletions(
        out,
        tables[direct as usize]!,
        false,
        prefixLower,
      );
      return out;
    }
    return [];
  }

  // 2. Table name completion after FROM / JOIN / INTO / UPDATE / TABLE or comma in FROM.
  if (n >= 1 && beforeTokens[n - 1]!.kind === "word") {
    const w = beforeTokens[n - 1]!.text;
    if (
      w === "from" ||
      w === "join" ||
      w === "into" ||
      w === "update" ||
      w === "table"
    ) {
      return makeTableCompletions(tables, prefixLower);
    }
  }
  const clause = activeClause(beforeTokens);
  if (
    clause === "from" &&
    n >= 1 &&
    beforeTokens[n - 1]!.kind === "punct" &&
    beforeTokens[n - 1]!.text === ","
  ) {
    return makeTableCompletions(tables, prefixLower);
  }

  // 3. `INSERT INTO tbl ( ... )` column list.
  const insertTbl = insertColumnListTable(beforeTokens, tables);
  if (insertTbl >= 0) {
    let out: SqlCompletionItem[] = [];
    pushTableColumnCompletions(
      out,
      tables[insertTbl as usize]!,
      false,
      prefixLower,
    );
    return out;
  }

  // 4. Column completion in SELECT, WHERE, SET, ORDER BY, GROUP BY, HAVING, ON, RETURNING.
  if (
    clause === "select" ||
    clause === "where" ||
    clause === "set" ||
    clause === "order by" ||
    clause === "group by" ||
    clause === "having" ||
    clause === "on" ||
    clause === "returning"
  ) {
    let out: SqlCompletionItem[] = [];
    if (sources.length > 0) {
      let seenTables = new Set<string>();
      for (const s of sources) {
        const key = `${s.table.toLowerCase()}:${s.nullable ? "1" : "0"}`;
        if (seenTables.has(key)) continue;
        seenTables.add(key);
        const ti = findTableIndex(tables, s.table.toLowerCase());
        if (ti >= 0) {
          pushTableColumnCompletions(
            out,
            tables[ti as usize]!,
            s.nullable,
            prefixLower,
          );
        }
      }
    } else {
      for (const t of tables) {
        pushTableColumnCompletions(out, t, false, prefixLower);
      }
    }
    return out;
  }

  return [];
}

function makeRange(text: string, start: usize, end: usize): SqlRange {
  let lines = new Lines();
  const s = lines.locate("", text, Math.min(start, text.length));
  const e = lines.locate("", text, Math.min(end, text.length));
  return {
    start: { line: s.line - 1, character: s.col - 1 },
    end: { line: e.line - 1, character: e.col - 1 },
  };
}

// Run `checkQuery` best-effort to obtain checked output columns (e.g. SELECT aliases) without
// failing on unfinished queries.
function tryCheckQuery(
  tables: Ref<SqlTable[]>,
  parts: Ref<SqlPart[]>,
): QueryShape | undefined {
  let rawParts: string[] = [];
  let spans: Span[] = [];
  for (let i: usize = 0; i < parts.length; i++) {
    rawParts.push(parts[i]!.text);
    if (i + 1 < parts.length)
      spans.push({ start: parts[i]!.end, end: parts[i + 1]!.start });
  }
  const at: Span = {
    start: parts.length > 0 ? parts[0]!.start : 0,
    end: parts.length > 0 ? parts[parts.length - 1]!.end : 0,
  };
  try {
    return checkQuery(tables.clone(), rawParts, at, spans);
  } catch (_e) {
    return undefined;
  }
}

// SQL hover at `offset` inside `text` against `tables`.
// Returns `undefined` if outside a `sql` template, inside `${...}`, or on keywords/whitespace/unknown tokens.
export function sqlHover(
  text: string,
  offset: usize,
  tables: Ref<SqlTable[]>,
): SqlHover | undefined {
  const ctx = sqlTemplateAt(text, offset);
  if (ctx === undefined) return undefined;
  const { tokens, comments, strings } = lexSqlTolerant(ctx!.parts);
  if (insideAnySpan(comments, offset) || insideAnySpan(strings, offset))
    return undefined;

  let tokIdx: i64 = -1;
  for (let i: usize = 0; i < tokens.length; i++) {
    const t: Ref<SqlToken> = tokens[i]!;
    if (offset >= t.start && offset < t.end) {
      tokIdx = i as i64;
      break;
    }
  }
  if (tokIdx < 0) return undefined;
  const idx = tokIdx as usize;
  const tok: Ref<SqlToken> = tokens[idx]!;
  if (tok.kind !== "word" && tok.kind !== "name") return undefined;
  if (tok.kind === "word" && SQL_KEYWORDS.includes(tok.text)) return undefined;

  const sources = extractSources(tokens, tables);
  const range = makeRange(text, tok.start, tok.end);

  // 1. Qualified column: `qualifier.column`
  if (
    idx >= 2 &&
    tokens[idx - 1]!.kind === "punct" &&
    tokens[idx - 1]!.text === "." &&
    (tokens[idx - 2]!.kind === "word" || tokens[idx - 2]!.kind === "name")
  ) {
    const qual = tokens[idx - 2]!.text.toLowerCase();
    for (const s of sources) {
      if (s.alias === qual || s.table.toLowerCase() === qual) {
        const ti = findTableIndex(tables, s.table.toLowerCase());
        if (ti >= 0) {
          const tbl: Ref<SqlTable> = tables[ti as usize]!;
          const ci = findColumnIndex(tbl, tok.text);
          if (ci >= 0) {
            const col: Ref<SqlColumn> = tbl.columns[ci as usize]!;
            const effNull = col.nullable || s.nullable;
            return {
              value: formatColumnMarkdown(
                tbl.name,
                col,
                effNull,
                s.nullable && !col.nullable,
              ),
              range,
            };
          }
        }
      }
    }
    const direct = findTableIndex(tables, qual);
    if (direct >= 0) {
      const tbl: Ref<SqlTable> = tables[direct as usize]!;
      const ci = findColumnIndex(tbl, tok.text);
      if (ci >= 0) {
        const col: Ref<SqlColumn> = tbl.columns[ci as usize]!;
        return {
          value: formatColumnMarkdown(tbl.name, col, col.nullable, false),
          range,
        };
      }
    }
    return undefined;
  }

  // 2. Table name or table alias (in FROM/JOIN/INTO/UPDATE/TABLE or qualifier before `.`).
  const isQualifier =
    idx + 1 < tokens.length &&
    tokens[idx + 1]!.kind === "punct" &&
    tokens[idx + 1]!.text === ".";
  let isTablePos = isQualifier;
  if (!isTablePos && idx >= 1 && tokens[idx - 1]!.kind === "word") {
    const pw = tokens[idx - 1]!.text;
    if (
      pw === "from" ||
      pw === "join" ||
      pw === "into" ||
      pw === "update" ||
      pw === "table"
    )
      isTablePos = true;
  }
  for (const s of sources) {
    if (
      s.tableStart === tok.start ||
      (s.aliasStart !== 0 && s.aliasStart === tok.start)
    ) {
      const ti = findTableIndex(tables, s.table.toLowerCase());
      if (ti >= 0) {
        return {
          value: formatTableMarkdown(tables[ti as usize]!, s.alias),
          range,
        };
      }
    }
  }
  if (isTablePos) {
    for (const s of sources) {
      if (s.alias === tok.text || s.table.toLowerCase() === tok.text) {
        const ti = findTableIndex(tables, s.table.toLowerCase());
        if (ti >= 0) {
          return {
            value: formatTableMarkdown(tables[ti as usize]!, s.alias),
            range,
          };
        }
      }
    }
    const ti = findTableIndex(tables, tok.text);
    if (ti >= 0) {
      return {
        value: formatTableMarkdown(tables[ti as usize]!),
        range,
      };
    }
    return undefined;
  }

  // 3. Unqualified column name resolved against the query's sources (or all tables if no FROM yet).
  let matches: string[] = [];
  if (sources.length > 0) {
    let seen = new Set<string>();
    for (const s of sources) {
      const ti = findTableIndex(tables, s.table.toLowerCase());
      if (ti < 0) continue;
      const tbl: Ref<SqlTable> = tables[ti as usize]!;
      const ci = findColumnIndex(tbl, tok.text);
      if (ci < 0) continue;
      const key = `${tbl.name}.${tbl.columns[ci as usize]!.name}`;
      if (seen.has(key)) continue;
      seen.add(key);
      const col: Ref<SqlColumn> = tbl.columns[ci as usize]!;
      const effNull = col.nullable || s.nullable;
      matches.push(
        formatColumnMarkdown(tbl.name, col, effNull, s.nullable && !col.nullable),
      );
    }
  } else {
    for (const tbl of tables) {
      const ci = findColumnIndex(tbl, tok.text);
      if (ci < 0) continue;
      const col: Ref<SqlColumn> = tbl.columns[ci as usize]!;
      matches.push(formatColumnMarkdown(tbl.name, col, col.nullable, false));
    }
  }
  if (matches.length > 0) {
    return { value: matches.join("\n\n---\n\n"), range };
  }

  // 4. Fallback to `checkQuery` output columns (e.g. SELECT aliases referenced in ORDER BY).
  const shape = tryCheckQuery(tables, ctx!.parts);
  if (shape !== undefined) {
    for (const col of shape!.columns) {
      if (col.name.toLowerCase() === tok.text) {
        return {
          value: formatColumnMarkdown("result", col, col.nullable, false),
          range,
        };
      }
    }
  }

  return undefined;
}

// Document-level entry points used by `src/lsp.fsh`.
// Returns `{ handled: false }` when `offset` is outside a `sql` template (or inside `${...}`).
export function sqlCompletionsForDocument(
  path: string,
  text: string,
  offset: usize,
  open: Ref<Map<string, string>>,
): { handled: boolean; items: SqlCompletionItem[] } {
  const empty: SqlCompletionItem[] = [];
  if (sqlTemplateAt(text, offset) === undefined)
    return { handled: false, items: empty };
  const tables = loadSqlSchema(path, open);
  if (tables === undefined) return { handled: true, items: empty };
  const items = sqlCompletions(text, offset, tables!);
  if (items === undefined) return { handled: true, items: empty };
  return { handled: true, items: items! };
}

export function sqlHoverForDocument(
  path: string,
  text: string,
  offset: usize,
  open: Ref<Map<string, string>>,
): { handled: boolean; hover?: SqlHover } {
  if (sqlTemplateAt(text, offset) === undefined) return { handled: false };
  const tables = loadSqlSchema(path, open);
  if (tables === undefined) return { handled: true };
  return { handled: true, hover: sqlHover(text, offset, tables!) };
}
