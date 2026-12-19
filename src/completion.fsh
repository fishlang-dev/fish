// Name completion: the names in scope where a word is being typed, and the exports of the
// package's other files and of std's modules, each with the edit adding the import it needs.
import { readFileSync, statSync } from "std:fs";
import { dirname, relative } from "std:path";
import { patternNames } from "./flow.fsh";
import { findManifest } from "./manifest.fsh";
import type { Ids } from "./ids.fsh";
import { parse, type Stmt } from "./parser.fsh";
import { STD_INTERNAL, STD_MODULES, stdModuleNames } from "./std.fsh";
import { sources } from "./survey.fsh";
import { unwrapped } from "./typings.fsh";
import { forEachChild, nodeSpanKey, type AnyNode } from "./walk.fsh";

// LSP's completion item kinds.
const FUNCTION: i64 = 3;
const VARIABLE: i64 = 6;
const CLASS: i64 = 7;
const INTERFACE: i64 = 8;
const MODULE: i64 = 9;
const ENUM: i64 = 13;

// `nodeSpanKey` packs a span as `start * SPAN + end`.
const SPAN: usize = 1048576;

export type Named = { name: string; kind: i64 };

// A name offered: one in scope, or one exported by `from`, which `edit` imports.
export type Offered = {
  name: string;
  kind: i64;
  from?: string;
  edit?: { at: usize; text: string };
};

// The exports of files read for completion, kept by the file's size and time, or its open text,
// and std's modules' exports, read once.
export class Importable {
  files: Map<string, { stamp: string; names: Named[] }> = new Map();
  std: Map<string, Named[]> = new Map();

  // The names `file` exports, read from `open` when it is open there.
  exportsOf(
    this: Mut<this>,
    file: string,
    open: Ref<Map<string, string>>,
  ): Named[] {
    const text = open.get(file);
    let stamp = "";
    if (text !== undefined) stamp = `open:${text!}`;
    else {
      try {
        const st = statSync(file);
        stamp = `${st.size}:${st.mtimeMs}`;
      } catch (_e) {
        return [];
      }
    }
    const known = this.files.get(file);
    if (known !== undefined && known!.stamp === stamp)
      return copied(known!.names);
    let names: Named[] = [];
    try {
      let ids: Ids = { last: 0 };
      const program = parse(
        text !== undefined ? text! : readFileSync(file, "utf8"),
        ids,
      );
      names = exportsIn(program);
    } catch (_e) {
      names = [];
    }
    this.files.set(file, { stamp, names: copied(names) });
    return names;
  }

  // The names std's module `name` exports, past its internals.
  stdExports(this: Mut<this>, name: string): Named[] {
    const known = this.std.get(name);
    if (known !== undefined) return copied(known!);
    let names: Named[] = [];
    // Std's modules always parse; one that didn't would export nothing.
    let ids: Ids = { last: 0 };
    try {
      for (const n of exportsIn(parse(STD_MODULES[name]!, ids)))
        if (!n.name.startsWith("__") && !STD_INTERNAL.has(n.name))
          names.push({ name: n.name, kind: n.kind });
    } catch (_e) {
      names = [];
    }
    this.std.set(name, copied(names));
    return names;
  }
}

function copied(names: Ref<Named[]>): Named[] {
  let out: Named[] = [];
  for (const n of names) out.push({ name: n.name, kind: n.kind });
  return out;
}

// The names typed at `start`, the start of the word ending at `offset`, could complete to in
// `text`, the document at `path`: those in scope, then the package's and std's exports starting
// with the word's first letter. Undefined when the document doesn't parse, with or without the word.
export function offered(
  path: string,
  text: string,
  start: usize,
  offset: usize,
  open: Ref<Map<string, string>>,
  cache: Mut<Importable>,
): Offered[] | undefined {
  let program: Stmt[] = [];
  let ids: Ids = { last: 0 };
  try {
    program = parse(text, ids);
  } catch (_e) {
    try {
      program = parse(
        text.slice(0, start as i64) + text.slice(offset as i64),
        ids,
      );
    } catch (_e2) {
      return undefined;
    }
  }
  let out: Offered[] = [];
  let seen = new Set<string>();
  let visible: Named[] = [];
  for (const s of program) declaredBy(s, visible);
  inScope({ of: "stmts", node: program }, start, visible);
  for (const n of visible) {
    if (seen.has(n.name)) continue;
    seen.add(n.name);
    out.push({ name: n.name, kind: n.kind });
  }
  const first = text.slice(start as i64, (start + 1) as i64).toLowerCase();
  if (first === "") return out;
  const manifest = findManifest(path);
  const root = dirname(manifest !== undefined ? manifest! : path);
  // ponytail: every file of the package is stat'ed per request; parses are cached by stamp.
  for (const file of sources(root, true)) {
    if (!file.endsWith(".fsh") || file === path) continue;
    let spec = relative(dirname(path), file);
    if (!spec.startsWith(".")) spec = `./${spec}`;
    for (const n of cache.exportsOf(file, open))
      importable(program, text, n, spec, first, seen, out);
  }
  for (const m of stdModuleNames())
    for (const n of cache.stdExports(m))
      importable(program, text, n, `std:${m}`, first, seen, out);
  return out;
}

function importable(
  program: Ref<Stmt[]>,
  text: string,
  n: Ref<Named>,
  spec: string,
  first: string,
  seen: Ref<Set<string>>,
  out: Mut<Offered[]>,
): void {
  if (seen.has(n.name) || !n.name.toLowerCase().startsWith(first)) return;
  out.push({
    name: n.name,
    kind: n.kind,
    from: spec,
    edit: importEdit(program, text, n.name, spec),
  });
}

// Where and what to insert so `name` is imported from `spec`: into an import naming `spec` already,
// else a line of its own after the last import, or above the first statement.
export function importEdit(
  program: Ref<Stmt[]>,
  text: string,
  name: string,
  spec: string,
): { at: usize; text: string } {
  const line = `import { ${name} } from ${JSON.stringify(spec)};`;
  let after: i64 = -1;
  for (const s of program) {
    if (s.kind !== "import") continue;
    after = s.end as i64;
    if (
      s.module === spec &&
      !s.typeOnly &&
      s.named !== undefined &&
      s.named!.length > 0
    )
      return { at: s.named![s.named!.length - 1]!.end, text: `, ${name}` };
  }
  if (after >= 0) return { at: after as usize, text: `\n${line}` };
  if (program.length === 0) return { at: 0, text: `${line}\n` };
  const begins = program[0]!.start;
  const at = begins === 0 ? 0 : text.lastIndexOf("\n", (begins - 1) as i64) + 1;
  return { at: at as usize, text: `${line}\n` };
}

// The names a statement declares where it stands: a variable's, a function's, a class's, a type's,
// an enum's, a namespace's, or an import's.
function declaredBy(s: Ref<Stmt>, out: Mut<Named[]>): void {
  const d = unwrapped(s);
  if (d.kind === "let") {
    for (const x of d.declarations)
      for (const name of patternNames(x.target))
        out.push({ name, kind: VARIABLE });
  } else if (d.kind === "function") out.push({ name: d.name, kind: FUNCTION });
  else if (d.kind === "class") {
    if (d.name !== undefined) out.push({ name: d.name!, kind: CLASS });
  } else if (d.kind === "interface" || d.kind === "typeAlias")
    out.push({ name: d.name, kind: INTERFACE });
  else if (d.kind === "enum") out.push({ name: d.name, kind: ENUM });
  else if (d.kind === "namespace") {
    if (!d.quoted && !d.global) out.push({ name: d.name, kind: MODULE });
  } else if (d.kind === "import") {
    if (d.default !== undefined) out.push({ name: d.default!, kind: VARIABLE });
    if (d.namespace !== undefined)
      out.push({ name: d.namespace!, kind: MODULE });
    if (d.named !== undefined)
      for (const sp of d.named!)
        out.push({
          name: sp.alias !== undefined ? sp.alias! : sp.name,
          kind: VARIABLE,
        });
  } else if (d.kind === "importEquals")
    out.push({ name: d.name, kind: VARIABLE });
}

// The names declared inside `n` that `offset` sees: the parameters of each function holding it,
// a catch clause's binding, and what each statement before it declares, in every node holding it.
function inScope(n: AnyNode, offset: usize, out: Mut<Named[]>): void {
  if (n.of === "stmt" && n.node.kind === "try" && n.node.param !== undefined)
    for (const name of patternNames(n.node.param!))
      out.push({ name, kind: VARIABLE });
  forEachChild(n, (c) => {
    if (c.of === "param")
      for (const name of patternNames(c.node.pattern))
        out.push({ name, kind: VARIABLE });
    if (c.of === "stmt" && c.node.start < offset) declaredBy(c.node, out);
    const key = nodeSpanKey(c);
    if (key === 0 || (key / SPAN <= offset && offset <= key % SPAN))
      inScope(c, offset, out);
  });
}

// The names a file exports by declaration or by `export { ... }` without a source.
export function exportsIn(program: Ref<Stmt[]>): Named[] {
  let own: Named[] = [];
  for (const s of program) declaredBy(s, own);
  let out: Named[] = [];
  for (const s of program) {
    if (s.kind === "export") declaredBy(s.body, out);
    else if (s.kind === "exportNamed" && s.module === undefined) {
      for (const sp of s.specifiers) {
        let kind = VARIABLE;
        for (const o of own) if (o.name === sp.name) kind = o.kind;
        out.push({ name: sp.alias !== undefined ? sp.alias! : sp.name, kind });
      }
    }
  }
  return out;
}
