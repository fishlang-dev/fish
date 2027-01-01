import { noUses, unusedIn, usesIn } from "./deadcode.fsh";
import { existsSync, readFileSync } from "std:fs";
import { loweredFile, type Checked, type CheckerParts } from "./check.fsh";
import { relinkedFile, reparsedFile, type Loaded, type Module } from "./modules.fsh";
import type { Stmt } from "./parser.fsh";
import { memberKey, type Replaced } from "./edits.fsh";
import type { CompileError } from "./diag.fsh";
import type { InstanceId } from "./arenas.fsh";
import { walkWhile, type NodeSet } from "./nodes.fsh";
import { benchOf } from "./benches.fsh";
import { fuzzOf } from "./fuzz.fsh";
import { groupOf, hasNodeTest, hookOf, testOf } from "./tests.fsh";
import type { Emitted } from "./emit.fsh";
import type { HotPatchSnapshot } from "./hotpatch.fsh";

// What `fishc watch` keeps from one build for the next: the checked program, what its checker held
// besides its tables, the files it was loaded from, and each file a build of it reads or looked
// for with its text then, undefined for one that was missing; and how many builds in a row have
// started from what an earlier one kept, 0 for one checked afresh.
// `parts` is absent after a check whose build keeps nothing, which no rebuild starts from.
// `emitted` is what the last build's codegen made, absent while only a check has run,
// `rechecked` the instances checked again since it, and `units` each unit's last text and the
// object built from it, by the unit's name.
export type Kept = {
  checked: Checked;
  parts: CheckerParts | undefined;
  loaded: Loaded;
  contents: Map<string, string | undefined>;
  carried: usize;
  emitted?: Emitted;
  rechecked?: Set<InstanceId>;
  units?: Map<string, string[]>;
  hotPatchSnapshot?: HotPatchSnapshot;
};

// The text each of the program's own files was loaded with, by path, then each other file in
// `looked` as it reads now, and `manifest` as it read before the build. Std's modules aren't
// files; a declaration file's path follows its `dts:` key.
/** @throws {IoError} */
export function loadedContents(
  loaded: Ref<Loaded>,
  looked: Ref<string[]>,
  manifest: string | undefined,
  manifestText: string | undefined,
  open: Ref<Map<string, string>>,
): Map<string, string | undefined> {
  let contents = new Map<string, string | undefined>();
  for (const m of loaded.modules) {
    // `build:` is made from its script, among `looked`, and the files its package lets it read.
    if (m.path.startsWith("std:") || m.path === "build:") continue;
    contents.set(m.path.startsWith("dts:") ? m.path.slice(4) : m.path, m.src);
  }
  for (const f of looked)
    if (!contents.has(f)) contents.set(f, textIn(open, f));
  if (manifest !== undefined) contents.set(manifest, manifestText);
  return contents;
}

// Whether every file in `contents` still reads as it did.
/** @throws {IoError} */
export function unchanged(
  contents: Ref<Map<string, string | undefined>>,
  open: Ref<Map<string, string>>,
): boolean {
  for (const [f, text] of contents) if (textIn(open, f) !== text) return false;
  return true;
}

/** @throws {IoError} */
export function textOf(f: string): string | undefined {
  return existsSync(f) ? readFileSync(f, "utf8") : undefined;
}

// The file as whoever drives the check holds it: an editor's unsaved text where there is one, and
// the disk otherwise. A check compares and reloads through this, so a document nobody has saved is
// what its program is checked from.
/** @throws {IoError} */
export function textIn(
  open: Ref<Map<string, string>>,
  f: string,
): string | undefined {
  const held = open.get(f);
  return held !== undefined ? held! : textOf(f);
}

// The file at `index` of the kept program read again from `text`: parsed, its tests left out,
// linked and lowered as a build does each, ready to check in place of what it held; or why it
// can't be. Either way the kept program holds the new file now. A kept check is never a library's,
// as `checkedAfresh` takes nothing, so the file is linked and lowered as a program's.
/** @throws {CompileError} */
export function reloaded(
  kept: Mut<Kept>,
  index: usize,
  text: string,
): {
  statements: Stmt[];
  fallback: string | undefined;
  unused: CompileError[];
} {
  let parsed = reparsedFile(kept.checked.tables.ids, kept.loaded, index, text);
  if (parsed.fallback !== undefined)
    return { statements: [], fallback: parsed.fallback, unused: [] };
  // Collect name uses before stripping tests so test-only callers still count as uses.
  const m: Ref<Module> = kept.loaded.modules[index]!;
  const isOwn =
    m.pkg === kept.loaded.modules[0]!.pkg &&
    !m.path.startsWith("std:") &&
    !m.path.startsWith("pkg:") &&
    !m.path.startsWith("rust:") &&
    m.owner === undefined;
  let u = noUses();
  if (isOwn)
    usesIn(
      { of: "stmts", node: parsed.statements },
      kept.checked.tables.generated,
      kept.loaded.sources,
      u,
    );
  const nodeTest = hasNodeTest(parsed.statements);
  let statements: Stmt[] = [];
  parsed.statements.reverse();
  while (parsed.statements.length > 0) {
    const s = parsed.statements.pop()!;
    if (
      !groupOf(s, nodeTest) &&
      testOf(s) === undefined &&
      hookOf(s, nodeTest) === undefined &&
      fuzzOf(s) === undefined &&
      benchOf(s) === undefined
    )
      statements.push(s);
  }
  let unused: CompileError[] = [];
  if (isOwn) {
    const prev = kept.loaded.modules[index]!.statements.splice(0);
    const prevSrc = kept.loaded.modules[index]!.src;
    kept.loaded.modules[index]!.statements = statements;
    kept.loaded.modules[index]!.src = text;
    unused = unusedIn(
      kept.loaded.modules[index]!,
      kept.checked.tables.generated,
      kept.loaded.sources,
      u,
    );
    statements = kept.loaded.modules[index]!.statements.splice(0);
    kept.loaded.modules[index]!.statements = prev;
    kept.loaded.modules[index]!.src = prevSrc;
  }
  let linked = relinkedFile(
    kept.checked.tables.ids,
    kept.loaded,
    index,
    text,
    statements,
    false,
  );
  if (linked.fallback !== undefined)
    return { statements: [], fallback: linked.fallback, unused: [] };
  if (hasUnannotatedCycle(kept, linked.statements))
    return {
      statements: [],
      fallback: "unannotated functions call each other in a cycle",
      unused: [],
    };
  const lowered = loweredFile(kept.checked.tables, linked.statements, false);
  return {
    statements: lowered.statements,
    fallback: lowered.fallback,
    unused,
  };
}

// Whether unannotated top-level functions across the kept program and the edited file form a
// call cycle of two or more functions, which a clean check must reject with E0104.
function hasUnannotatedCycle(
  kept: Ref<Kept>,
  edited: Ref<Stmt[]>,
): boolean {
  let editedBodies = new Map<string, usize>();
  let editedList: Ref<Stmt[]>[] = [];
  for (const s of edited) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "function" && d.returnType === undefined && d.body !== undefined) {
      editedBodies.set(d.name, editedList.length);
      editedList.push(d.body!);
    }
  }
  let names = new Set<string>([...editedBodies.keys()]);
  if (kept.parts !== undefined) {
    for (const [name, id] of kept.parts!.byName) {
      if (names.has(name)) continue;
      const body = kept.checked.tables.arenas.bodyOf(id);
      if (body.returnType === undefined && body.foreign !== true)
        names.add(name);
    }
  }
  if (names.size < 2) return false;
  let edges = new Map<string, string[]>();
  const collect = (from: string, stmts: Ref<Stmt[]>) => {
    let called = new Set<string>();
    walkWhile({ of: "stmts", node: stmts }, (n) => {
      if (
        n.of === "expr" &&
        n.node.kind === "ident" &&
        n.node.name !== from &&
        names.has(n.node.name)
      )
        called.add(n.node.name);
      return true;
    });
    edges.set(from, [...called]);
  };
  for (const [name, idx] of editedBodies) collect(name, editedList[idx]!);
  if (kept.parts !== undefined) {
    for (const [name, id] of kept.parts!.byName) {
      if (!names.has(name) || editedBodies.has(name)) continue;
      const body = kept.checked.tables.arenas.bodyOf(id);
      collect(name, kept.checked.tables.arenas.treeOf(body.tree));
    }
  }
  // 0 = unvisited, 1 = visiting, 2 = done
  let state = new Map<string, i64>();
  const dfs = (u: string): boolean => {
    state.set(u, 1);
    const nexts = edges.get(u);
    if (nexts !== undefined) {
      for (const v of nexts) {
        const s = state.get(v) ?? 0;
        if (s === 1) return true;
        if (s === 0 && dfs(v)) return true;
      }
    }
    state.set(u, 2);
    return false;
  };
  for (const name of names) {
    if ((state.get(name) ?? 0) === 0 && dfs(name)) return true;
  }
  return false;
}

// The map from the kept check's positions in a file to its text after an edit, from `was`, the
// map to its text before, undefined when the kept positions are that text's own, `length` long,
// and the edit's unchanged stretches `moves`. A kept position the edit changed maps to nothing.
export function composedMoves(
  was: Ref<[usize, usize, usize][] | undefined>,
  length: usize,
  moves: Ref<[usize, usize, usize][]>,
): [usize, usize, usize][] {
  let before: [usize, usize, usize][] = [];
  if (was === undefined) before.push([0, length, 0]);
  else for (const [a, b, x] of was!) before.push([a, b, x]);
  let out: [usize, usize, usize][] = [];
  for (const [a, b, x] of before) {
    const y = x + (b - a);
    for (const [c, d, z] of moves) {
      const lo = x > c ? x : c;
      const hi = y < d ? y : d;
      if (lo < hi || (lo === hi && a === b))
        out.push([a + (lo - x), a + (hi - x), z + (lo - c)]);
    }
  }
  return out;
}

// A file's text `now` laid out by its map `moves`, so that each kept position reads what is there
// now; what no kept position maps to is blank.
export function keptText(
  now: string,
  moves: Ref<[usize, usize, usize][]>,
): string {
  let out = "";
  for (const [a, b, x] of moves.toSorted(
    (p, q) => (p[0] as i64) - (q[0] as i64),
  ))
    out = out.padEnd(a) + now.slice(x as i64, (x + (b - a)) as i64);
  return out;
}

// The first kept position past every one a file's map, or its text `length` long, has used, where
// a body read again is put.
export function spillFrom(
  was: Ref<[usize, usize, usize][] | undefined>,
  length: usize,
): usize {
  let at = length + 1;
  if (was !== undefined)
    for (const [_a, b, _x] of was!) if (b + 1 > at) at = b + 1;
  return at;
}

// The statements of each body `wanted` names, out of a file read again: a function's by its name,
// a member's by its class's name and its key. Gives undefined when one isn't found, or when a body
// alone starts with `prologues`' statements: a default or destructured parameter's lowering writes
// them at the parameter, outside the body's text, so they can't be moved with it.
export function takenBodies(
  given: Stmt[],
  wanted: Ref<{ owner: string | undefined; name: string }[]>,
  prologues: Ref<NodeSet<Stmt>>,
): Replaced[] | undefined {
  let statements = given;
  let out: Replaced[] = [];
  statements.reverse();
  while (statements.length > 0) {
    let s = statements.pop()!;
    let d = s.kind === "export" ? s.body : s;
    if (d.kind === "function") {
      const named = d.name;
      const w = wanted.find((w) => w.owner === undefined && w.name === named);
      if (w === undefined) continue;
      if (d.body === undefined) return undefined;
      if (d.body!.length > 0 && prologues.has(d.body![0]!)) return undefined;
      out.push({ owner: undefined, name: named, statements: d.body! });
      continue;
    }
    if (d.kind !== "class" || d.name === undefined) continue;
    const owner = d.name!;
    d.members.reverse();
    while (d.members.length > 0) {
      let m = d.members.pop()!;
      const key = memberKey(m);
      if (!wanted.some((w) => w.owner === owner && w.name === key)) continue;
      if (m.kind !== "method" && m.kind !== "get" && m.kind !== "set")
        return undefined;
      if (
        m.body === undefined ||
        (m.body!.length > 0 && prologues.has(m.body![0]!))
      )
        return undefined;
      out.push({ owner, name: key, statements: m.body! });
    }
  }
  return out.length === wanted.length ? out : undefined;
}
