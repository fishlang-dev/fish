// `fishc db check`: each std:query `sql` template of a program, already checked against its schema
// while compiling, planned by a real Postgres as a generic plan, and warned about when
// the plan reads a whole table: a filter no index serves, or no filter at all.
import { Pool, PostgresError, RowError } from "std:postgres";
import { catalogued, CompileError, type Source } from "./diag.fsh";
import { newCompilation, type Session } from "./compilation.fsh";
import { load } from "./modules.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// One `sql` template: its text with `$n` for each of its `values`, and where it is.
export type PlannedQuery = {
  sql: string;
  values: i64;
  start: usize;
  end: usize;
};

// A table the plan reads whole, the filter it applies to each row, "" when it applies none, and
// whether the scan is the whole plan rather than one side of a join or below another node.
export type FullScan = { table: string; filter: string; top: boolean };

// The sql templates of the program's own files and its dependencies', in source order, with the
// files they're in for rendering.
/** @throws {CompileError | Error | IoError} */
export function queriesOf(
  session: Session,
  file: string,
  src: string,
): { queries: PlannedQuery[]; sources: Source[] } {
  let compilation = newCompilation(session);
  const loaded = load(compilation, file, src);
  let queries: PlannedQuery[] = [];
  for (const m of loaded.modules) {
    if (m.path.startsWith("std:")) continue;
    let tags = new Set<string>();
    for (const s of m.statements) {
      if (
        s.kind !== "import" ||
        s.module !== "std:query" ||
        s.named === undefined
      )
        continue;
      for (const sp of s.named)
        if (sp.name === "sql")
          tags.add(sp.alias !== undefined ? sp.alias : sp.name);
    }
    if (tags.size > 0)
      found({ of: "stmts", node: m.statements }, tags, queries);
  }
  let sources: Source[] = [];
  for (const s of loaded.sources)
    sources.push({ base: s.base, src: s.src, file: s.file });
  return { queries, sources };
}

function found(
  n: AnyNode,
  tags: Ref<Set<string>>,
  out: Mut<PlannedQuery[]>,
): void {
  if (n.of === "expr") {
    const e = n.node;
    if (
      e.kind === "tagged" &&
      e.tag.kind === "ident" &&
      tags.has(e.tag.name) &&
      e.template.kind === "template"
    ) {
      let text = e.template.quasis[0]!;
      for (let i: usize = 1; i < e.template.quasis.length; i++)
        text += `$${i}${e.template.quasis[i]!}`;
      out.push({
        sql: text,
        values: (e.template.quasis.length as i64) - 1,
        start: e.start,
        end: e.end,
      });
    }
  }
  forEachChild(n, (c) => found(c, tags, out));
}

// The whole-table reads in EXPLAIN's text form: each `Seq Scan on <table>` node, with the
// `Filter:` line among its own details, before the next node's `->`.
export function fullScans(plan: Ref<string[]>): FullScan[] {
  let scans: FullScan[] = [];
  let open = false;
  for (let i: usize = 0; i < plan.length; i++) {
    const line = plan[i]!;
    const node = /(?:^|->\s+)(?:Parallel )?Seq Scan on ([A-Za-z0-9_."]+)/.exec(
      line,
    );
    if (node !== null) {
      const name = node[1]!.replaceAll('"', "");
      scans.push({ table: name, filter: "", top: i === 0 });
      open = true;
      continue;
    }
    if (line.includes("->")) {
      open = false;
      continue;
    }
    const filter = /^\s*Filter: (.*)$/.exec(line);
    if (open && filter !== null && scans.length > 0)
      scans[scans.length - 1]!.filter = filter[1]!;
  }
  return scans;
}

// The columns of `columns` a filter names, in the table's order.
export function filtered(filter: string, columns: Ref<string[]>): string[] {
  let out: string[] = [];
  for (const c of columns) if (named(filter, c)) out.push(c.clone());
  return out;
}

function wordChar(ch: string): boolean {
  return /^[A-Za-z0-9_]$/.test(ch);
}

// Whether `filter` names the column `c` as a word of its own, not part of a longer name, a
// qualified one's table, or a function's name.
function named(filter: string, c: string): boolean {
  let at = filter.indexOf(c);
  while (at >= 0) {
    const before = at === 0 ? "" : filter.slice(at - 1, at);
    const end = at + (c.length as i64);
    const after =
      end >= (filter.length as i64) ? "" : filter.slice(end, end + 1);
    if (!wordChar(before) && !wordChar(after) && after !== "(" && after !== ".")
      return true;
    at = filter.indexOf(c, end);
  }
  return false;
}

type PlanLine = { "QUERY PLAN": string };
type Named = { name: string };

// The warnings for one query's plan, or an error carrying Postgres's own when it can't plan it.
async function planned(
  pool: Ref<Pool>,
  q: Ref<PlannedQuery>,
): Promise<CompileError[]> throws
  PostgresError | IoError | AbortError | RowError {
  let warnings: CompileError[] = [];
  let lines: string[] = [];
  // A prepared statement planned as a generic plan shows how every run of it reads, whatever its
  // values: the plan the program's own prepared query gets once Postgres stops replanning it.
  let args: string[] = [];
  for (let i = 0; i < q.values; i++) args.push("NULL");
  // ponytail: these run on the pool's one connection, which a pool used one call at a time keeps
  // reusing; the compiler's stage 0 std:postgres has no Transaction to pin it. Use begin() once it does.
  try {
    await pool.execute(`PREPARE fish_db_check AS ${q.sql}`);
  } catch (e) {
    if (!(e instanceof PostgresError)) throw e;
    return [catalogued("E1109", "sql.unplanned", [e.message], q.start, q.end)];
  }
  const explain = `EXPLAIN EXECUTE fish_db_check${args.length === 0 ? "" : `(${args.join(", ")})`}`;
  try {
    const rows = await pool.query<PlanLine>(explain);
    for (const r of rows) lines.push(r["QUERY PLAN"]);
  } catch (e) {
    await pool.execute("DEALLOCATE fish_db_check");
    throw e;
  }
  await pool.execute("DEALLOCATE fish_db_check");
  for (const scan of fullScans(lines)) {
    if (scan.filter === "") {
      // A join or a sort reading all of one side is the query's shape, not a lookup gone wrong.
      if (!scan.top) continue;
      warnings.push(
        catalogued("W0019", "sql.fullScan", [scan.table], q.start, q.end),
      );
      continue;
    }
    let columns: string[] = [];
    try {
      const named = await pool.query<Named>(
        "SELECT attname::text AS name FROM pg_attribute WHERE attrelid = $1::regclass AND attnum > 0 AND NOT attisdropped ORDER BY attnum",
        [scan.table],
      );
      for (const n of named) columns.push(n.name);
    } catch (e) {
      if (!(e instanceof PostgresError)) throw e;
    }
    const used = filtered(scan.filter, columns);
    let indexed = false;
    for (const c of used) {
      try {
        const first = await pool.query<Named>(
          "SELECT i.indexrelid::regclass::text AS name FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = i.indkey[0] WHERE i.indrelid = $1::regclass AND a.attname = $2",
          [scan.table, c],
        );
        if (first.length > 0) indexed = true;
      } catch (e) {
        if (!(e instanceof PostgresError)) throw e;
      }
    }
    // An index Postgres passed over is its choice for the rows it has now, not a missing index.
    if (indexed) continue;
    if (used.length === 0)
      warnings.push(
        catalogued(
          "W0019",
          "sql.filterScan",
          [scan.table, scan.filter],
          q.start,
          q.end,
        ),
      );
    else
      warnings.push(
        catalogued(
          "W0019",
          "sql.filterScanIndex",
          [scan.table, scan.filter, used.join(" or "), used.join(", ")],
          q.start,
          q.end,
        ),
      );
  }
  return warnings;
}

// Plans every query against the database at url, giving what each found, in source order.
export async function planAll(
  url: string,
  queries: Ref<PlannedQuery[]>,
): Promise<CompileError[]> throws
  IoError | AbortError | RowError | PostgresError | TypeError {
  const pool = await Pool.connect(url);
  await pool.execute("SET plan_cache_mode = force_generic_plan");
  let found: CompileError[] = [];
  for (const q of queries) {
    const made = await planned(pool, q);
    found = found.concat(made);
  }
  return found;
}
