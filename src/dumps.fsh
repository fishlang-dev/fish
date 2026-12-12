// `fishc build --emit-ast` and `--emit-types`: a file's parsed tree, and each of its expressions
// with the type the check gave it, as text for a person to read.
import type { Checked } from "./check.fsh";
import {
  lineStarts,
  locateIn,
  shown,
  written,
  type CompileError,
  type Source,
} from "./diag.fsh";
import type { Module } from "./modules.fsh";
import { Index } from "./navigate.fsh";
import { parse } from "./parser.fsh";
import { quoteTree, type QuoteField, type QuoteValue } from "./walk.fsh";

// The file's statements as parsed, before macros or linking: one node per line, indented by depth,
// with its kind and `line:col`, then its fields. Ids, spans and absent fields are left out.
/** @throws {CompileError} */
export function astDump(src: string): string {
  const program = parse(src, { last: 0 });
  const tree = quoteTree({ of: "stmts", node: program });
  const starts = lineStarts(src);
  let out: string[] = [];
  if (tree.kind === "list")
    for (const s of tree.items) value(s, src, starts, 0, out);
  return out.join("\n");
}

function value(
  v: Ref<QuoteValue>,
  src: string,
  starts: Ref<usize[]>,
  depth: usize,
  out: Mut<string[]>,
): void {
  const pad = "  ".repeat(depth);
  switch (v.kind) {
    case "node": {
      let head = v.of;
      let at = "";
      for (const f of v.fields) {
        if (f.name === "kind" && f.value.kind === "text") head = f.value.value;
        if (f.name === "start" && f.value.kind === "int") {
          const p = locateIn(src, starts, f.value.value as usize);
          at = ` ${p.line}:${p.col}`;
        }
      }
      out.push(`${pad}${head}${at}`);
      fields(v.fields, src, starts, depth + 1, out);
      return;
    }
    case "record":
      out.push(`${pad}{}`);
      fields(v.fields, src, starts, depth + 1, out);
      return;
    case "list":
      for (const x of v.items) value(x, src, starts, depth, out);
      return;
    default:
      out.push(`${pad}${scalar(v)}`);
  }
}

function fields(
  fs: Ref<QuoteField[]>,
  src: string,
  starts: Ref<usize[]>,
  depth: usize,
  out: Mut<string[]>,
): void {
  const pad = "  ".repeat(depth);
  for (const f of fs) {
    if (
      f.name === "kind" ||
      f.name === "start" ||
      f.name === "end" ||
      f.name === "id"
    )
      continue;
    const v: Ref<QuoteValue> = f.value;
    if (v.kind === "none") continue;
    if (v.kind === "list" && v.items.length === 0)
      out.push(`${pad}${f.name}: []`);
    else if (v.kind === "node" || v.kind === "record" || v.kind === "list") {
      out.push(`${pad}${f.name}:`);
      value(v, src, starts, depth + 1, out);
    } else out.push(`${pad}${f.name}: ${scalar(v)}`);
  }
}

function scalar(v: Ref<QuoteValue>): string {
  switch (v.kind) {
    case "text":
      return JSON.stringify(v.value);
    case "boolean":
      return v.value ? "true" : "false";
    case "int":
      return `${v.value}`;
    case "bigint":
      return `${v.value}n`;
    case "float":
      return `${v.value}`;
    default:
      return "";
  }
}

// Each expression written in the entry module, the program's first, with its checked type as a
// hover shows it: `line:col  text: type`, in source order with an enclosing expression first.
export function typesDump(
  checked: Ref<Checked>,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
): string {
  const entry: Ref<Module> = modules[0]!;
  const index = new Index(checked, modules, sources);
  const starts = lineStarts(entry.src);
  let rows: [usize, usize, string][] = [];
  for (const t of index.typed) {
    if (t.start < entry.base || t.end > entry.base + entry.src.length) continue;
    const from = t.start - entry.base;
    const p = locateIn(entry.src, starts, from);
    let text = entry.src
      .slice(from as i64, (t.end - entry.base) as i64)
      .replace(/\s+/g, " ");
    if (text.length > 60) text = `${text.slice(0, 57)}...`;
    const type = shown(
      written(checked.tables.typing.show(t.type), checked.tables.names),
      checked.tables.names,
    );
    rows.push([t.start, t.end, `${p.line}:${p.col}  ${text}: ${type}`]);
  }
  rows.sort((a, b) =>
    a[0] !== b[0]
      ? a[0] < b[0]
        ? -1
        : 1
      : a[1] > b[1]
        ? -1
        : a[1] < b[1]
          ? 1
          : 0,
  );
  let out: string[] = [];
  for (const r of rows) out.push(r[2]);
  return out.join("\n");
}
