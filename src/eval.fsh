// `fishc eval`: a configuration file checked as a module of its own, its default export computed
// by the comptime interpreter, as a top-level const is, and written as JSON, YAML or TOML with no
// binary built. Its imports, types and asserts work as in any program, and its comptime reads
// follow its package's `[comptime] reads`.
import { expanded, sourced } from "./analysis.fsh";
import { bodyOf, type InstanceId } from "./arenas.fsh";
import { check, type Checked } from "./check.fsh";
import {
  comptimeBody,
  display,
  isItems,
  isMember,
  isRecord,
  type ComptimeHost,
} from "./comptime.fsh";
import {
  newCompilation,
  type Session,
  type Tables,
  type Value,
} from "./compilation.fsh";
import { catalogued, CompileError, copyNames } from "./diag.fsh";
import { readsOf } from "./manifest.fsh";
import { load, type Linked } from "./modules.fsh";
import type { Span, Stmt } from "./parser.fsh";

export type Format = "json" | "yaml" | "toml";

// A computed value as the three formats see it: a table keeps its keys in the order they were made.
export type Entry = { key: string; value: Data };
export type Data =
  | { kind: "null" }
  | { kind: "bool"; value: boolean }
  | { kind: "number"; text: string; float: boolean }
  | { kind: "string"; value: string }
  | { kind: "list"; items: Data[] }
  | { kind: "table"; entries: Entry[] };

class EvalHost implements ComptimeHost {
  tables: Tables;

  constructor(checked: Checked) {
    this.tables = checked.tables;
  }

  ensureChecked(this: Mut<this>, _id: InstanceId): boolean {
    return true;
  }
}

// The default export of the file at `file`, holding `src`, computed and written in `format`.
/** @throws {CompileError | Error | IoError} */
export function evaluate(
  session: Session,
  file: string,
  src: string,
  format: Format,
): string {
  let compilation = newCompilation(session);
  compilation.reads = readsOf(file);
  let loaded = load(compilation, file, src);
  let program: Stmt[] = [];
  try {
    program = expanded(compilation, loaded, false);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
  const at = defaultAt(loaded.modules[0]!.statements);
  if (at === undefined)
    throw catalogued("E1124", "eval.noDefault", [file], 0, 0);
  const name = exportedName(loaded.links!, 0, "default");
  try {
    const checked = check(compilation, program, false, false, true);
    let id: InstanceId | undefined = undefined;
    for (const i of checked.instances)
      if (
        bodyOf(checked.tables.arenas, checked.tables.arenas.instanceOf(i))
          .name === `const ${name ?? ""}`
      )
        id = i;
    let host = new EvalHost(checked);
    if (id === undefined)
      throw catalogued("E1124", "eval.notValue", [], at!.start, at!.end);
    const value = comptimeBody(host, id!);
    return written(dataOf(host.tables, value, at!), format, at!);
  } catch (e) {
    if (e instanceof CompileError) throw sourced(e, undefined, loaded.sources);
    throw e;
  }
}

function defaultAt(statements: Ref<Stmt[]>): Span | undefined {
  for (const s of statements)
    if (s.kind === "exportDefault") return { start: s.start, end: s.end };
  return undefined;
}

// The program-wide name of what file `index` exports as `name`, following re-exports.
function exportedName(
  links: Ref<Linked[]>,
  index: usize,
  name: string,
): string | undefined {
  const l: Ref<Linked> = links[index]!;
  const e = l.exports.get(name);
  if (e === undefined) return undefined;
  if ("from" in e) return exportedName(links, e.from, e.name);
  const d = l.own.get(e.local);
  return d === undefined ? undefined : d.unique;
}

/** @throws {CompileError} */
export function dataOf(
  tables: Ref<Tables>,
  v: Ref<Value>,
  at: Ref<Span>,
): Data {
  if (isMember(v)) return dataOf(tables, v.value, at);
  if (v === null || v === undefined) return { kind: "null" };
  if (typeof v === "boolean") return { kind: "bool", value: v === true };
  if (typeof v === "string") return { kind: "string", value: `${v}` };
  if (typeof v === "bigint")
    return { kind: "number", text: v.toString(), float: false };
  if (typeof v === "number") {
    if (v - v !== 0)
      throw catalogued(
        "E1124",
        "eval.notFinite",
        [display(v, undefined)],
        at.start,
        at.end,
      );
    return { kind: "number", text: display(v, undefined), float: true };
  }
  if (isItems(v))
    return { kind: "list", items: v.items.map((x) => dataOf(tables, x, at)) };
  if (isRecord(v)) {
    let entries: Entry[] = [];
    for (const [k, x] of v.fields)
      entries.push({ key: `${k}`, value: dataOf(tables, x, at) });
    const made: Data = { kind: "table", entries: entries };
    return made;
  }
  if (typeof v === "object" && v.kind === "map") {
    const r = tables.typing.rec(v.type);
    let items: Data[] = [];
    let entries: Entry[] = [];
    for (const [k, x] of v.entries.values()) {
      if (r.kind === "map" && r.set) items.push(dataOf(tables, k, at));
      else if (typeof k === "string")
        entries.push({ key: `${k}`, value: dataOf(tables, x, at) });
      else throw catalogued("E1124", "eval.mapKey", [], at.start, at.end);
    }
    const list: Data = { kind: "list", items: items };
    const table: Data = { kind: "table", entries: entries };
    return r.kind === "map" && r.set ? list : table;
  }
  throw catalogued("E1124", "eval.unwritable", [], at.start, at.end);
}

/** @throws {CompileError} */
export function written(d: Ref<Data>, format: Format, at: Ref<Span>): string {
  if (format === "json") return `${json(d, "")}\n`;
  if (format === "yaml") return `${yaml(d, "").join("\n")}\n`;
  if (d.kind !== "table")
    throw catalogued("E1124", "eval.tomlRoot", [], at.start, at.end);
  let out: string[] = [];
  toml(d, [], out, at);
  return out.length === 0 ? "" : `${out.join("\n")}\n`;
}

function scalar(d: Ref<Data>): string {
  if (d.kind === "null") return "null";
  if (d.kind === "bool") return d.value ? "true" : "false";
  if (d.kind === "number") return d.text;
  if (d.kind === "string") return JSON.stringify(d.value);
  return "";
}

// As `JSON.stringify(value, null, 2)` writes it.
function json(d: Ref<Data>, indent: string): string {
  const inner = `${indent}  `;
  if (d.kind === "list")
    return d.items.length === 0
      ? "[]"
      : `[\n${d.items.map((x) => inner + json(x, inner)).join(",\n")}\n${indent}]`;
  if (d.kind === "table")
    return d.entries.length === 0
      ? "{}"
      : `{\n${d.entries.map((e) => `${inner}${JSON.stringify(e.key)}: ${json(e.value, inner)}`).join(",\n")}\n${indent}}`;
  return scalar(d);
}

// A string YAML reads back as the same string without quotes.
function plain(s: string): boolean {
  return (
    /^[A-Za-z_][A-Za-z0-9_./-]*$/.test(s) &&
    !/^(true|false|null|yes|no|on|off|y|n)$/i.test(s)
  );
}

function yamlScalar(d: Ref<Data>): string {
  if (d.kind === "string" && plain(d.value)) return d.value;
  if (d.kind === "list") return "[]";
  if (d.kind === "table") return "{}";
  return scalar(d);
}

function nested(d: Ref<Data>): boolean {
  return (
    (d.kind === "list" && d.items.length > 0) ||
    (d.kind === "table" && d.entries.length > 0)
  );
}

// Block-style YAML, each line indented by `indent`.
function yaml(d: Ref<Data>, indent: string): string[] {
  let out: string[] = [];
  const inner = `${indent}  `;
  if (d.kind === "table" && d.entries.length > 0) {
    for (const e of d.entries) {
      const k = e.key;
      const x: Ref<Data> = e.value;
      const key = plain(k) ? k : JSON.stringify(k);
      if (!nested(x)) out.push(`${indent}${key}: ${yamlScalar(x)}`);
      else {
        out.push(`${indent}${key}:`);
        for (const line of yaml(x, inner)) out.push(line);
      }
    }
  } else if (d.kind === "list" && d.items.length > 0) {
    for (const x of d.items) {
      if (!nested(x)) {
        out.push(`${indent}- ${yamlScalar(x)}`);
        continue;
      }
      // The item's first line takes the dash in place of its indentation's last two spaces.
      const lines = yaml(x, inner);
      out.push(`${indent}- ${lines[0]!.slice(inner.length as i64)}`);
      for (let i: usize = 1; i < lines.length; i++) out.push(lines[i]!);
    }
  } else out.push(`${indent}${yamlScalar(d)}`);
  return out;
}

function tomlKey(k: string): string {
  return /^[A-Za-z0-9_-]+$/.test(k) ? k : JSON.stringify(k);
}

function tableList(d: Ref<Data>): boolean {
  return (
    d.kind === "list" &&
    d.items.length > 0 &&
    d.items.every((x) => x.kind === "table")
  );
}

/** @throws {CompileError} */
function tomlInline(d: Ref<Data>, at: Ref<Span>): string {
  if (d.kind === "null")
    throw catalogued("E1124", "eval.tomlNull", [], at.start, at.end);
  if (d.kind === "number" && d.float && /^-?\d+$/.test(d.text))
    return `${d.text}.0`;
  if (d.kind === "list")
    return `[${d.items.map((x) => tomlInline(x, at)).join(", ")}]`;
  if (d.kind === "table") {
    let parts: string[] = [];
    for (const e of d.entries)
      if (e.value.kind !== "null")
        parts.push(`${tomlKey(e.key)} = ${tomlInline(e.value, at)}`);
    return parts.length === 0 ? "{}" : `{ ${parts.join(", ")} }`;
  }
  return scalar(d);
}

// A table under `path`: its plain keys first, as TOML requires, then its tables and arrays of
// tables under headers. A null leaves its key out, since TOML has no null.
/** @throws {CompileError} */
function toml(
  d: Ref<Data>,
  path: Ref<string[]>,
  out: Mut<string[]>,
  at: Ref<Span>,
): void {
  if (d.kind !== "table") return;
  for (const e of d.entries)
    if (
      e.value.kind !== "null" &&
      e.value.kind !== "table" &&
      !tableList(e.value)
    )
      out.push(`${tomlKey(e.key)} = ${tomlInline(e.value, at)}`);
  for (const e of d.entries) {
    const k = e.key;
    const x: Ref<Data> = e.value;
    const under = [...path, tomlKey(k)];
    if (x.kind === "table") {
      if (out.length > 0) out.push("");
      out.push(`[${under.join(".")}]`);
      toml(x, under, out, at);
    } else if (tableList(x) && x.kind === "list") {
      for (const item of x.items) {
        if (out.length > 0) out.push("");
        out.push(`[[${under.join(".")}]]`);
        toml(item, under, out, at);
      }
    }
  }
}
