// `fishc survey --node-std`: Node's modules as `@types/node` declares them, each runtime export
// compared with what the std module of the same name exports.
import { readdirSync, readFileSync, statSync } from "std:fs";
import { dirname, join } from "std:path";
import type { Ids } from "./ids.fsh";
import { parse, type Param, type Stmt } from "./parser.fsh";
import { STD_MODULES, stdModule } from "./std.fsh";
import { NODE_MODULES } from "./noderesolve.fsh";
import {
  DeclarationReader,
  declares,
  findTypings,
  unwrapped,
  type Declared,
  type Exports,
} from "./typings.fsh";

// How many arguments a signature takes: at least `min`, at most `max` unless it has a rest parameter.
export type Arity = { min: usize; max: usize; rest: boolean };
// What a name is at run time; a `type` has no value and isn't compared.
export type ShapeKind = "function" | "class" | "value" | "namespace" | "type";
type Shape = { kind: ShapeKind; arities: Arity[] };

export type Coverage = "present" | "missing" | "differing";
export type CoveredName = {
  name: string;
  kind: ShapeKind;
  coverage: Coverage;
  note?: string;
};
export type NodeModuleCoverage = {
  module: string;
  std?: string;
  present: usize;
  differing: usize;
  missing: usize;
  names: CoveredName[];
  problems: string[];
};
export type NodeCoverage = { typings: string; modules: NodeModuleCoverage[] };

function arityOf(params: Ref<Param[]>): Arity {
  let a: Arity = { min: 0, max: 0, rest: false };
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    if (p.rest) {
      a.rest = true;
      continue;
    }
    a.max++;
    if (!p.optional && p.default === undefined) a.min = a.max;
  }
  return a;
}

export function arityText(a: Ref<Arity>): string {
  if (a.rest) return `${a.min} or more`;
  return a.min === a.max ? `${a.min}` : `${a.min} to ${a.max}`;
}

// Whether `fish` takes every argument count `node` does.
export function covers(fish: Ref<Arity>, node: Ref<Arity>): boolean {
  return (
    fish.min <= node.min && (fish.rest || (!node.rest && fish.max >= node.max))
  );
}

// What `name` is among a scope's statements: a function with every signature written for it, or
// else the first of a class, a value, a namespace or a type declaring it.
function shapeIn(statements: Ref<Stmt[]>, name: string): Shape {
  let shape: Shape = { kind: "type", arities: [] };
  const rank = (k: ShapeKind): usize =>
    k === "function"
      ? 4
      : k === "class"
        ? 3
        : k === "value"
          ? 2
          : k === "namespace"
            ? 1
            : 0;
  for (const s of statements) {
    if (!declares(s).includes(name)) continue;
    const u = unwrapped(s);
    let kind: ShapeKind = "type";
    if (u.kind === "function") {
      kind = "function";
      shape.arities.push(arityOf(u.params));
    } else if (u.kind === "class") kind = "class";
    else if (u.kind === "let" || u.kind === "enum") kind = "value";
    else if (u.kind === "namespace") kind = "namespace";
    if (rank(kind) > rank(shape.kind)) shape.kind = kind;
  }
  return shape;
}

// What an export of a declaration file is: `export * as x` and `import x = require()` are namespaces.
function nodeShape(
  reader: Ref<DeclarationReader>,
  d: Ref<Declared>,
  exported: string,
): Shape {
  const u = unwrapped(d.at);
  if (u.kind === "exportAll" || u.kind === "importEquals")
    return { kind: "namespace", arities: [] };
  const own = declares(d.at);
  return shapeIn(
    reader.statementsOf(d),
    own.includes(exported) || own.length === 0 ? exported : own[0]!,
  );
}

// Global classes re-exported from a std module via `export { Name }`, whose declarations live in
// Fish's std prelude or libraries rather than the module's own source.
const STD_GLOBAL_CLASSES = new Set<string>([
  "Buffer",
  "URL",
  "URLSearchParams",
  "URLPattern",
  "TextEncoder",
  "TextDecoder",
  "Performance",
  "PerformanceEntry",
  "PerformanceMark",
  "PerformanceMeasure",
  "PerformanceObserver",
  "PerformanceObserverEntryList",
]);

// What a std module exports by name, as written in its source.
function stdShapes(name: string): Map<string, Shape> {
  let out = new Map<string, Shape>();
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  // Std's modules always parse; one that didn't would export nothing.
  try {
    program = parse(STD_MODULES[name]!, ids);
  } catch (_e) {
    program = [];
  }
  for (const s of program) {
    if (s.kind === "export")
      for (const n of declares(s.body)) out.set(n, shapeIn(program, n));
    if (s.kind === "exportNamed" && s.module === undefined)
      for (const sp of s.specifiers) {
        let shape = shapeIn(program, sp.name);
        if (shape.kind === "type" && STD_GLOBAL_CLASSES.has(sp.name))
          shape = { kind: "class", arities: [] };
        out.set(sp.alias ?? sp.name, shape);
      }
  }
  return out;
}

function compared(
  name: string,
  node: Ref<Shape>,
  fish: Ref<Shape | undefined>,
): CoveredName {
  if (fish === undefined || fish.kind === "type")
    return { name, kind: node.kind, coverage: "missing" };
  if (node.kind === "function") {
    if (fish.kind !== "function")
      return {
        name,
        kind: node.kind,
        coverage: "differing",
        note: `a ${fish.kind} in Fish`,
      };
    if (node.arities.some((n) => fish.arities.some((f) => covers(f, n))))
      return { name, kind: node.kind, coverage: "present" };
    const takes = (list: Ref<Arity[]>): string => {
      let texts: string[] = [];
      for (const a of list)
        if (!texts.includes(arityText(a))) texts.push(arityText(a));
      return texts.join(" or ");
    };
    return {
      name,
      kind: node.kind,
      coverage: "differing",
      note: `arguments: Fish ${takes(fish.arities)}, Node ${takes(node.arities)}`,
    };
  }
  if (node.kind === "class" && fish.kind !== "class")
    return {
      name,
      kind: node.kind,
      coverage: "differing",
      note: `a ${fish.kind} in Fish`,
    };
  return { name, kind: node.kind, coverage: "present" };
}

// Each `declare module "m"` in a declaration directory, by the first file declaring it: a
// directory's own files before those of its subdirectories, which skip `ts5.6` and the like,
// written for older TypeScript.
function declaredModules(dir: string, into: Mut<Map<string, string>>): void {
  let entries: string[] = [];
  try {
    entries = readdirSync(dir);
  } catch (_e) {
    return;
  }
  entries.sort();
  let dirs: string[] = [];
  for (const e of entries) {
    const path = join(dir, e);
    let isDir = false;
    try {
      isDir = statSync(path).isDirectory();
    } catch (_e) {
      continue;
    }
    if (isDir) {
      if (!/^ts\d/.test(e) && e !== "node_modules") dirs.push(path);
      continue;
    }
    if (!e.endsWith(".d.ts")) continue;
    let text = "";
    try {
      text = readFileSync(path, "utf8");
    } catch (_e) {
      continue;
    }
    for (const m of text.matchAll(/^declare module ["']([^"']+)["']/gm))
      if (!into.has(m[1]!)) into.set(m[1]!, path);
  }
  for (const d of dirs) declaredModules(d, into);
}

// Node's modules, all of them or those named, as `@types/node` found from `dir` declares them,
// compared with std's; or why `@types/node` can't be read.
export function nodeCoverage(
  dir: string,
  only: Ref<string[]>,
): NodeCoverage | string {
  const found = findTypings(join(dir, "index.ts"), "@types/node");
  if ("missing" in found) return found.missing;
  let files = new Map<string, string>();
  declaredModules(dirname(found.file), files);
  let names = [...NODE_MODULES, "fs/promises"];
  names.sort();
  for (const n of only)
    if (!names.includes(n.replace(/^node:/, "")))
      return `'${n}' isn't one of Node's modules`;
  let reader = new DeclarationReader();
  let ids: Ids = { last: 0 };
  let modules: NodeModuleCoverage[] = [];
  for (const module of names) {
    if (
      only.length > 0 &&
      !only.some((n) => n.replace(/^node:/, "") === module)
    )
      continue;
    // The bare name first: older `@types/node` declares it and re-exports it as `node:`, newer the other way.
    const specifier = files.has(module) ? module : `node:${module}`;
    const file = files.get(specifier);
    if (file === undefined) continue;
    const std = stdModule(module);
    const fish = std !== undefined ? stdShapes(std) : new Map<string, Shape>();
    let out: NodeModuleCoverage = {
      module,
      present: 0,
      differing: 0,
      missing: 0,
      names: [],
      problems: [],
    };
    if (std !== undefined) out.std = std;
    let exports: Exports | string = "";
    try {
      exports = reader.exportsOf(ids, file, specifier);
    } catch (e) {
      exports = `can't read '${file}': ${e.message}`;
    }
    if (typeof exports === "string") out.problems.push(exports);
    else {
      for (const p of exports.problems) out.problems.push(p);
      for (const [name, d] of exports.names) {
        if (name === "default") continue;
        const shape = nodeShape(reader, d, name);
        if (shape.kind === "type") continue;
        const c = compared(name, shape, fish.get(name));
        if (c.coverage === "present") out.present++;
        else if (c.coverage === "differing") out.differing++;
        else out.missing++;
        out.names.push(c);
      }
    }
    out.names.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
    modules.push(out);
  }
  return { typings: found.package, modules };
}

// The report as text: a line per module with its counts, then each name not present, and with
// `all`, each that is.
export function formatNodeCoverage(c: Ref<NodeCoverage>, all: boolean): string {
  let lines: string[] = [
    `Node's modules from ${c.typings}, against Fish's std`,
  ];
  let present: usize = 0;
  let total: usize = 0;
  for (const m of c.modules) {
    const n = m.present + m.differing + m.missing;
    present += m.present;
    total += n;
    const std = m.std;
    lines.push("");
    lines.push(
      `node:${m.module}${std !== undefined ? ` (std:${std})` : " (no std module)"}: ${m.present} of ${n} present, ${m.differing} differing, ${m.missing} missing`,
    );
    for (const p of m.problems) lines.push(`  note: ${p}`);
    for (const x of m.names) {
      if (x.coverage === "present" && !all) continue;
      const note = x.note;
      lines.push(
        `  ${x.coverage.padEnd(9)}  ${x.name} (${x.kind})${note !== undefined ? `: ${note}` : ""}`,
      );
    }
  }
  lines.push("");
  lines.push(`${present} of ${total} present`);
  return lines.join("\n");
}
