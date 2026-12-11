// `fishc survey --deps`: each dependency's exports, as its declarations give them, sorted into
// those Fish can type through a package's declarations and those it refuses, with why.
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { join, resolve } from "std:path";
import { analyze } from "./analysis.fsh";
import type { Checked } from "./check.fsh";
import { newSession } from "./compilation.fsh";
import { dependencies } from "./deps.fsh";
import { CompileError } from "./diag.fsh";
import type { BodyId, Ids } from "./ids.fsh";
import { jsDeclaration } from "./js.fsh";
import type { JsName } from "./parser.fsh";
import {
  DeclarationReader,
  findTypings,
  unwrapped,
  type Declared,
  type Exports,
} from "./typings.fsh";

export type ApiExport = { name: string; kind: string; refused?: string };
export type DependencyApi = {
  name: string;
  dev: boolean;
  typings?: string;
  usable: usize;
  refused: usize;
  exports: ApiExport[];
  problem?: string;
};

// What an export is, as a reader of the report names it.
function kindOf(d: Ref<Declared>): string {
  const k = unwrapped(d.at).kind;
  if (k === "let") return "value";
  if (k === "interface" || k === "typeAlias") return "type";
  if (k === "exportAll" || k === "importEquals") return "namespace";
  return k;
}

// Why each of `names` is refused, by checking a program importing them from `specifier`: a
// function whose signature can't cross is recorded as such, and a check failing outright is
// split until the name it fails on stands alone.
function refusals(
  entry: string,
  specifier: string,
  names: string[],
  into: Mut<Map<string, string>>,
): void {
  if (names.length === 0) return;
  let src = "";
  for (let i: usize = 0; i < names.length; i++) {
    const n = names[i]!;
    src +=
      n === "default"
        ? `import api${i} from ${JSON.stringify(specifier)};\n`
        : `import { ${n} as api${i} } from ${JSON.stringify(specifier)};\n`;
  }
  let checked: Checked | undefined = undefined;
  let failed = "";
  try {
    writeFileSync(entry, src);
    checked = analyze(newSession(), src, entry).checked;
  } catch (e) {
    failed =
      e instanceof CompileError
        ? e.message
        : `fishc failed checking it: ${e instanceof Error || e instanceof IoError ? e.message : "an internal error"}`;
  }
  if (checked === undefined) {
    if (names.length === 1) {
      into.set(names[0]!, failed);
      return;
    }
    const half = names.length / 2;
    refusals(entry, specifier, names.slice(0, half as i64), into);
    refusals(entry, specifier, names.slice(half as i64), into);
    return;
  }
  // One signature of a function declared more than once that crosses is enough to call it.
  let refused = new Map<string, string>();
  let usable = new Set<string>();
  const arenas = checked.tables.arenas;
  for (let id: usize = 1; id <= arenas.bodyCount(); id++) {
    const body = arenas.bodyOf(id as BodyId);
    const js: Ref<JsName | undefined> = body.js;
    if (js === undefined || js.module !== specifier || !names.includes(js.name))
      continue;
    const e = checked.tables.typing.jsUncalled.get(body);
    if (e === undefined) usable.add(js.name);
    else if (!refused.has(js.name)) refused.set(js.name, e.message);
  }
  for (const [n, why] of refused) if (!usable.has(n)) into.set(n, why);
}

// One dependency's exports from the declarations found from `dir`.
function surveyed(dir: string, name: string, dev: boolean): DependencyApi {
  let out: DependencyApi = { name, dev, usable: 0, refused: 0, exports: [] };
  const found = findTypings(join(dir, "index.ts"), name);
  if ("missing" in found) {
    out.problem = found.missing;
    return out;
  }
  out.typings = found.file;
  let reader = new DeclarationReader();
  let ids: Ids = { last: 0 };
  let exports: Exports | string = "";
  try {
    exports = reader.exportsOf(ids, found.file, name);
  } catch (e) {
    exports = `can't read '${found.file}': ${e.message}`;
  }
  if (typeof exports === "string") {
    out.problem = exports;
    return out;
  }
  let why = new Map<string, string>();
  let checking: string[] = [];
  for (const [n, d] of exports.names) {
    out.exports.push({ name: n, kind: kindOf(d) });
    if (n !== "default" && !/^[A-Za-z_$][\w$]*$/.test(n)) {
      why.set(n, "its name isn't one a Fish import can write");
      continue;
    }
    // A kind of declaration Fish can't import is refused without checking a program.
    try {
      jsDeclaration(ids, d, reader.statementsOf(d), n, name, 0, {
        start: d.at.start,
        end: d.at.end,
      });
      checking.push(n);
    } catch (e) {
      why.set(n, e.message);
    }
  }
  // Loading finds a program's packages from where its entry is on disk, so the program importing
  // them is written to a directory of its own inside the project while it is checked.
  let probe = "";
  try {
    probe = mkdtempSync(join(resolve(dir), ".fish-survey-deps-"));
  } catch (e) {
    out.problem = `can't make a directory to check the imports in: ${e.message}`;
    return out;
  }
  refusals(join(probe, "deps.fsh"), name, checking, why);
  try {
    rmSync(probe, { recursive: true, force: true });
  } catch (_e) {}
  out.exports.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  for (let i: usize = 0; i < out.exports.length; i++) {
    const r = why.get(out.exports[i]!.name);
    if (r !== undefined) {
      out.exports[i]!.refused = r;
      out.refused++;
    } else out.usable++;
  }
  if (exports.problems.length > 0) out.problem = exports.problems[0]!;
  return out;
}

// Each dependency `dir`'s package.json names, with its exports sorted, or why there are none.
export function dependencyApis(dir: string): DependencyApi[] | string {
  const deps = dependencies(dir);
  if (deps === undefined) return `there is no package.json in '${dir}'`;
  const problem = deps.problem;
  if (problem !== undefined && deps.list.length === 0) return problem;
  let out: DependencyApi[] = [];
  for (const d of deps.list) out.push(surveyed(dir, d.name, d.dev));
  return out;
}

// The report as text: a line per dependency with its counts, then each export refused and why,
// and with `all`, each usable one.
export function formatDependencyApis(
  apis: Ref<DependencyApi[]>,
  all: boolean,
): string {
  let lines: string[] = [
    "Dependencies' exports Fish can type from their declarations",
  ];
  let usable: usize = 0;
  let total: usize = 0;
  for (const a of apis) {
    lines.push("");
    const problem = a.problem;
    const dev = a.dev ? " (dev)" : "";
    if (a.typings === undefined) {
      lines.push(
        `${a.name}${dev}: no declarations: ${problem ?? "none found"}`,
      );
      continue;
    }
    usable += a.usable;
    total += a.usable + a.refused;
    lines.push(
      `${a.name}${dev}: ${a.usable} of ${a.usable + a.refused} usable`,
    );
    if (problem !== undefined) lines.push(`  note: ${problem}`);
    for (const x of a.exports) {
      const r = x.refused;
      if (r !== undefined)
        lines.push(
          `  refused  ${x.name} (${x.kind}): ${r.replace(/\s+/g, " ")}`,
        );
      else if (all) lines.push(`  usable   ${x.name} (${x.kind})`);
    }
  }
  lines.push("");
  lines.push(`${usable} of ${total} usable`);
  return lines.join("\n");
}
