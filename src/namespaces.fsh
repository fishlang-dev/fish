// Namespaces: `namespace Util { export function slug() {} }` groups declarations under one name.
// A namespace is a scope, not a value. Its declarations become the file's own, each named by its
// path, `Util::slug`, which no program can write; `Util.slug` and the type `Util.Point` are
// rewritten to that name, and a member a namespace doesn't export is reached only from inside it.
// Two blocks of one name merge, each seeing all of its own members and the ones the others export.
import { catalogued, CompileError } from "./diag.fsh";
import type { Expr, PropertyName, Specifier, Stmt } from "./parser.fsh";
import { nextId, Rewrites, type AnyNode, type Ids } from "./nodes.fsh";
import { clonePattern, cloneTypeNode, rebuiltStmts } from "./rebuild.fsh";
import { namesOf, renameIn, scopedWalk, type Scoping } from "./scoping.fsh";

// A namespace's members by the names written in it, and the ones it exports. A file's `Spaces`
// holds each namespace by its path, `Util` or `Util::Inner`. When a namespace merges with a
// function, class, or enum of the same name, `merged` records that kind and `own` records the
// class's static members or the enum's variants.
export type MergedKind = "function" | "class" | "enum";
export type Space = {
  members: Set<string>;
  exported: Set<string>;
  exportedSpaces?: Set<string>;
  merged?: MergedKind;
  own?: Set<string>;
};
export type Spaces = Map<string, Space>;

// What lowering a file's own namespaces gives: every namespace by its path, and the ones the
// file exports, as an importing file reaches them.
export type Lowered = { spaces: Spaces; exported: Spaces };

// A copy of one `space`.
export function copySpace(space: Ref<Space>): Space {
  let out: Space = {
    members: new Set<string>([...space.members]),
    exported: new Set<string>([...space.exported]),
  };
  if (space.exportedSpaces !== undefined)
    out.exportedSpaces = new Set<string>([...space.exportedSpaces]);
  if (space.merged !== undefined) out.merged = space.merged;
  if (space.own !== undefined) out.own = new Set<string>([...space.own]);
  return out;
}

// A copy of `spaces`.
export function copied(spaces: Ref<Spaces>): Spaces {
  let out: Spaces = new Map<string, Space>();
  for (const [path, space] of spaces) out.set(path, copySpace(space));
  return out;
}

// The name a namespace's member is declared under.
export function memberPath(path: string, name: string): string {
  return `${path}::${name}`;
}

// How a namespace's path reads in a message.
export function shownPath(path: string): string {
  return path.split("::").join(".");
}

// The namespace a statement declares with a block, `export` taken off.
function spaceOf(
  s: Ref<Stmt>,
): { name: string; exported: boolean } | undefined {
  const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
  if (
    inner.kind !== "namespace" ||
    inner.quoted ||
    inner.global ||
    inner.body === undefined
  )
    return undefined;
  const dot = inner.name.indexOf(".");
  return {
    name: dot < 0 ? inner.name : inner.name.slice(0, dot),
    exported: s.kind === "export",
  };
}

// The statements a namespace's block holds: its body, or for `namespace A.B { }` A's block
// holding `export namespace B { }`.
function blockOf(ids: Mut<Ids>, s: Stmt): Stmt[] {
  if (s.kind === "export") return blockOf(ids, s.body);
  if (s.kind !== "namespace") return [];
  const body: Stmt[] = s.body !== undefined ? s.body! : [];
  const dot = s.name.indexOf(".");
  if (dot < 0) return body;
  const inner: Stmt = {
    id: nextId(ids),
    kind: "namespace",
    name: s.name.slice(dot + 1),
    quoted: false,
    global: false,
    body,
    start: s.start,
    end: s.end,
  };
  return [
    {
      id: nextId(ids),
      kind: "export",
      body: inner,
      start: s.start,
      end: s.end,
    },
  ];
}

// The names a namespace's declaration adds to it; anything but a declaration is refused, since
// a namespace's body runs nowhere.
/** @throws {CompileError} */
function declaredIn(s: Ref<Stmt>): string[] {
  const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
  switch (inner.kind) {
    case "function":
    case "class":
    case "enum":
    case "typeAlias":
    case "interface":
    case "let":
      return namesOf(inner);
    case "empty":
      return [];
    default:
      throw catalogued(
        "E0801",
        "namespaces.onlyDeclarations",
        [],
        s.start,
        s.end,
      );
  }
}

// A non-namespace declaration that a namespace of the same name may merge with.
type MergeDecl = {
  kind: MergedKind;
  exported: boolean;
  own?: Set<string>;
};

// The static member names declared directly on a class.
function staticMembersOf(s: Ref<Stmt>): Set<string> {
  let out = new Set<string>();
  if (s.kind !== "class") return out;
  for (const m of s.members) {
    if (!m.modifiers.includes("static")) continue;
    if (
      m.kind === "field" ||
      m.kind === "method" ||
      m.kind === "get" ||
      m.kind === "set"
    ) {
      const prop: Ref<PropertyName> = m.name;
      if (typeof prop === "string") out.add(prop);
    }
  }
  return out;
}

// The variant names declared on an enum.
function enumMembersOf(s: Ref<Stmt>): Set<string> {
  let out = new Set<string>();
  if (s.kind !== "enum") return out;
  for (const m of s.members) out.add(m.name);
  return out;
}

// Records a non-namespace declaration as either mergeable with a namespace or conflicting with one.
function recordDecl(
  decls: Mut<Map<string, MergeDecl>>,
  unmergeable: Mut<Set<string>>,
  s: Ref<Stmt>,
): void {
  const isExport = s.kind === "export";
  const inner: Ref<Stmt> =
    s.kind === "export"
      ? s.body
      : s.kind === "exportDefault" && s.declaration !== undefined
        ? s.declaration
        : s;
  if (inner.kind === "function") {
    const prev = decls.get(inner.name);
    if (prev === undefined)
      decls.set(inner.name, { kind: "function", exported: isExport });
    else if (prev.kind === "function" && isExport)
      decls.set(inner.name, { kind: "function", exported: true });
    return;
  }
  if (inner.kind === "class" && inner.name !== undefined) {
    if (!decls.has(inner.name))
      decls.set(inner.name, {
        kind: "class",
        exported: isExport,
        own: staticMembersOf(inner),
      });
    return;
  }
  if (inner.kind === "enum") {
    if (!decls.has(inner.name))
      decls.set(inner.name, {
        kind: "enum",
        exported: isExport,
        own: enumMembersOf(inner),
      });
    return;
  }
  for (const name of namesOf(inner)) unmergeable.add(name);
}

// The span of the flattened declaration matching `target`, or `fallback` when none matches.
function memberSpan(
  blocks: Ref<Stmt[][]>,
  target: string,
  fallback: Ref<Stmt>,
): { start: usize; end: usize } {
  for (const block of blocks) {
    for (const s of block) {
      const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
      if (namesOf(inner).includes(target))
        return { start: s.start, end: s.end };
    }
  }
  return { start: fallback.start, end: fallback.end };
}

// Marks `path` as merged with `decl` and refuses exported namespace members that collide with
// a class's static members or an enum's variants.
/** @throws {CompileError} */
function applyMerge(
  spaces: Mut<Spaces>,
  path: string,
  decl: Ref<MergeDecl>,
  blocks: Ref<Stmt[][]>,
  fallback: Ref<Stmt>,
): void {
  let space = copySpace(spaces.get(path)!);
  space.merged = decl.kind;
  if (decl.own !== undefined) {
    space.own = new Set<string>([...decl.own]);
    for (const m of space.exported) {
      if (!decl.own.has(m)) continue;
      const at = memberSpan(blocks, memberPath(path, m), fallback);
      const key =
        decl.kind === "class"
          ? "namespaces.classMemberCollision"
          : "namespaces.enumMemberCollision";
      throw catalogued("E0907", key, [shownPath(path), m], at.start, at.end);
    }
  }
  spaces.set(path, space);
}

// One nested namespace's blocks, each with the block of its parent it was written in and its
// place among that block's pieces.
type Nested = {
  name: string;
  bodies: Stmt[][];
  from: usize[];
  at: usize[];
  exported: boolean;
  start: usize;
  end: usize;
};

// Moves every statement of `from` onto the end of `to`.
function append(to: Mut<Stmt[]>, from: Stmt[]): void {
  from.reverse();
  while (from.length > 0) to.push(from.pop()!);
}

// The blocks of the namespace at `path`, each flattened into the statements it declares in the
// order written, its nested namespaces' in their place, each named under its path. `exporting`
// is whether the file exports the namespace, so its exported members stay exported.
/** @throws {CompileError} */
function flattened(
  ids: Mut<Ids>,
  spaces: Mut<Spaces>,
  mergedExported: Mut<Set<string>>,
  path: string,
  blocks: Stmt[][],
  exporting: boolean,
): Stmt[][] {
  let members = new Set<string>();
  let exported = new Set<string>();
  let exportedSpaces = new Set<string>();
  let owns: Set<string>[] = [];
  let decls = new Map<string, MergeDecl>();
  let unmergeable = new Set<string>();
  // Each block as pieces: its own statements, with an empty piece where each nested block goes.
  let pieces: Stmt[][][] = [];
  let nested: Nested[] = [];
  let nestedAt = new Map<string, usize>();
  blocks.reverse();
  while (blocks.length > 0) {
    let body = blocks.pop()!;
    const i = pieces.length;
    let own = new Set<string>();
    let parts: Stmt[][] = [[]];
    body.reverse();
    while (body.length > 0) {
      const s = body.pop()!;
      const space = spaceOf(s);
      if (space !== undefined) {
        members.add(space.name);
        own.add(space.name);
        if (space.exported) {
          exported.add(space.name);
          exportedSpaces.add(space.name);
        }
        if (!nestedAt.has(space.name)) {
          nestedAt.set(space.name, nested.length);
          nested.push({
            name: space.name,
            bodies: [],
            from: [],
            at: [],
            exported: false,
            start: s.start,
            end: s.end,
          });
        }
        const k = nestedAt.get(space.name)!;
        if (space.exported) nested[k]!.exported = true;
        nested[k]!.from.push(i);
        nested[k]!.at.push(parts.length);
        nested[k]!.bodies.push(blockOf(ids, s));
        parts.push([]);
        parts.push([]);
        continue;
      }
      const names = declaredIn(s);
      recordDecl(decls, unmergeable, s);
      const isExport = s.kind === "export";
      for (const name of names) {
        members.add(name);
        own.add(name);
        if (isExport) exported.add(name);
      }
      if (s.kind === "empty") continue;
      const last = parts.length - 1;
      if (s.kind === "export" && !exporting) parts[last]!.push(s.body);
      else parts[last]!.push(s);
    }
    owns.push(own);
    pieces.push(parts);
  }
  for (let k: usize = 0; k < nested.length; k++) {
    const name = nested[k]!.name;
    if (unmergeable.has(name))
      throw catalogued(
        "E0801",
        "namespaces.sharedName",
        [name],
        nested[k]!.start,
        nested[k]!.end,
      );
    const inner = memberPath(path, name);
    let made = flattened(
      ids,
      spaces,
      mergedExported,
      inner,
      nested[k]!.bodies.splice(0),
      exporting && nested[k]!.exported,
    );
    const decl = decls.get(name);
    if (decl !== undefined) {
      const fallback: Stmt = {
        id: 0,
        kind: "empty",
        start: nested[k]!.start,
        end: nested[k]!.end,
      };
      applyMerge(spaces, inner, decl, made, fallback);
      if (exporting && decl.exported) mergedExported.add(inner);
    }
    for (let j: usize = 0; j < made.length; j++)
      append(
        pieces[nested[k]!.from[j]!]![nested[k]!.at[j]!]!,
        made[j]!.splice(0),
      );
  }
  let out: Stmt[][] = [];
  for (let i: usize = 0; i < pieces.length; i++) {
    let joined: Stmt[] = [];
    for (let j: usize = 0; j < pieces[i]!.length; j++)
      append(joined, pieces[i]![j]!.splice(0));
    const own: Ref<Set<string>> = owns[i]!;
    renameIn(ids, joined, (name) =>
      own.has(name) || exported.has(name) ? memberPath(path, name) : undefined,
    );
    out.push(joined);
  }
  spaces.set(path, {
    members,
    exported,
    exportedSpaces: exportedSpaces.size > 0 ? exportedSpaces : undefined,
  });
  return out;
}

// One top-level namespace's blocks, and where each was in the file.
type Group = { name: string; bodies: Stmt[][]; at: usize[]; exported: boolean };

// One expando property assigned to a top-level function, e.g. `f.label = "x"`.
type ExpandoEntry = { prop: string; start: usize; end: usize };
type ExpandoGroup = {
  fn: string;
  seen: Set<string>;
  entries: ExpandoEntry[];
};

// Top-level `f.prop = expr;` (simple assignment to a non-optional member of an identifier).
function expandoOf(s: Ref<Stmt>): { fn: string; prop: string } | undefined {
  if (s.kind !== "expr" || s.expr.kind !== "assign" || s.expr.op !== "=")
    return undefined;
  const target: Ref<Expr> = s.expr.target;
  if (
    target.kind !== "member" ||
    target.optional ||
    target.object.kind !== "ident"
  )
    return undefined;
  return { fn: target.object.name, prop: target.name };
}

// The name of a top-level function declaration, `export` or `export default` taken off.
function topFuncName(s: Ref<Stmt>): string | undefined {
  const inner: Ref<Stmt> =
    s.kind === "export"
      ? s.body
      : s.kind === "exportDefault" && s.declaration !== undefined
        ? s.declaration
        : s;
  return inner.kind === "function" ? inner.name : undefined;
}

// Turns a top-level `f.prop = expr;` into `[export] const f::prop = expr;`, keeping `expr`
// in the file's own scope rather than inside `f`'s namespace.
function expandoDecl(
  ids: Mut<Ids>,
  s: Stmt,
  fn: string,
  prop: string,
  exported: boolean,
): Stmt {
  if (s.kind !== "expr" || s.expr.kind !== "assign") return s;
  const start = s.start;
  const end = s.end;
  const tStart = s.expr.target.start;
  const tEnd = s.expr.target.end;
  const init = s.expr.value;
  const decl: Stmt = {
    id: nextId(ids),
    kind: "let",
    keyword: "const",
    declarations: [
      {
        id: nextId(ids),
        target: {
          id: nextId(ids),
          kind: "ident",
          name: memberPath(fn, prop),
          start: tStart,
          end: tEnd,
        },
        type: undefined,
        init,
        start,
        end,
      },
    ],
    start,
    end,
  };
  if (!exported) return decl;
  return {
    id: nextId(ids),
    kind: "export",
    body: decl,
    start,
    end,
  };
}

// Flattens the namespaces a file declares at its top level into the file's own declarations, and
// rewrites what reaches their members by name. Also lowers top-level `f.prop = expr` expando
// property assignments after `function f()`. Gives undefined when the file has neither.
/** @throws {CompileError} */
export function lowerNamespaces(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
): Lowered | undefined {
  let topFuncs = new Set<string>();
  let hasSpace = false;
  for (const s of statements) {
    if (spaceOf(s) !== undefined) hasSpace = true;
    const fn = topFuncName(s);
    if (fn !== undefined) topFuncs.add(fn);
  }
  let hasExpando = false;
  if (topFuncs.size > 0) {
    for (const s of statements) {
      const exp = expandoOf(s);
      if (exp !== undefined && topFuncs.has(exp.fn)) {
        hasExpando = true;
        break;
      }
    }
  }
  if (!hasSpace && !hasExpando) return undefined;
  let taken = statements.splice(0);
  let kept: Stmt[] = [];
  let groups: Group[] = [];
  let groupAt = new Map<string, usize>();
  let decls = new Map<string, MergeDecl>();
  let unmergeable = new Set<string>();
  let expandos: ExpandoGroup[] = [];
  let expandoAt = new Map<string, usize>();
  taken.reverse();
  while (taken.length > 0) {
    const s = taken.pop()!;
    const space = spaceOf(s);
    if (space === undefined) {
      const exp = expandoOf(s);
      if (exp !== undefined && topFuncs.has(exp.fn)) {
        const decl = decls.get(exp.fn);
        if (decl === undefined || decl.kind !== "function") {
          throw catalogued(
            "E0801",
            "namespaces.expandoBeforeFunction",
            [exp.fn, exp.prop],
            s.start,
            s.end,
          );
        }
        if (!expandoAt.has(exp.fn)) {
          expandoAt.set(exp.fn, expandos.length);
          expandos.push({
            fn: exp.fn,
            seen: new Set<string>(),
            entries: [],
          });
        }
        const ei = expandoAt.get(exp.fn)!;
        if (expandos[ei]!.seen.has(exp.prop)) {
          throw catalogued(
            "E0907",
            "namespaces.expandoDuplicate",
            [exp.fn, exp.prop],
            s.start,
            s.end,
          );
        }
        expandos[ei]!.seen.add(exp.prop);
        expandos[ei]!.entries.push({
          prop: exp.prop,
          start: s.start,
          end: s.end,
        });
        kept.push(expandoDecl(ids, s, exp.fn, exp.prop, decl.exported));
        continue;
      }
      recordDecl(decls, unmergeable, s);
      kept.push(s);
      continue;
    }
    if (!groupAt.has(space.name)) {
      groupAt.set(space.name, groups.length);
      groups.push({ name: space.name, bodies: [], at: [], exported: false });
    }
    const g = groupAt.get(space.name)!;
    if (space.exported) groups[g]!.exported = true;
    groups[g]!.at.push(kept.length);
    kept.push({ id: nextId(ids), kind: "empty", start: s.start, end: s.end });
    groups[g]!.bodies.push(blockOf(ids, s));
  }
  let spaces: Spaces = new Map<string, Space>();
  let mergedExported = new Set<string>();
  // Each block flattened, and which of them goes where each namespace was.
  let flat: Stmt[][] = [];
  let slots = new Map<usize, usize>();
  let fileExported: string[] = [];
  for (let k: usize = 0; k < groups.length; k++) {
    const name = groups[k]!.name;
    if (unmergeable.has(name)) {
      const at: Ref<Stmt> = kept[groups[k]!.at[0]!]!;
      throw catalogued(
        "E0801",
        "namespaces.sharedName",
        [name],
        at.start,
        at.end,
      );
    }
    if (groups[k]!.exported) fileExported.push(name);
    let blocks = flattened(
      ids,
      spaces,
      mergedExported,
      name,
      groups[k]!.bodies.splice(0),
      groups[k]!.exported,
    );
    const decl = decls.get(name);
    if (decl !== undefined) {
      applyMerge(spaces, name, decl, blocks, kept[groups[k]!.at[0]!]!);
      if (decl.exported) mergedExported.add(name);
    }
    for (let j: usize = 0; j < blocks.length; j++) {
      slots.set(groups[k]!.at[j]!, flat.length);
      flat.push(blocks[j]!.splice(0));
    }
  }
  let expandoOnlyExported = new Map<string, Set<string>>();
  let expandoNotExported = new Map<string, Set<string>>();
  for (let ei: usize = 0; ei < expandos.length; ei++) {
    const fn = expandos[ei]!.fn;
    const decl = decls.get(fn)!;
    const existing = spaces.get(fn);
    if (existing !== undefined) {
      let updated = copySpace(existing);
      for (const e of expandos[ei]!.entries) {
        if (updated.members.has(e.prop)) {
          throw catalogued(
            "E0907",
            "namespaces.expandoNamespaceCollision",
            [fn, e.prop],
            e.start,
            e.end,
          );
        }
        updated.members.add(e.prop);
        updated.exported.add(e.prop);
      }
      spaces.set(fn, updated);
      if (decl.exported && !fileExported.includes(fn)) {
        fileExported.push(fn);
        mergedExported.add(fn);
        let only = new Set<string>();
        for (const e of expandos[ei]!.entries) only.add(e.prop);
        expandoOnlyExported.set(fn, only);
      } else if (!decl.exported && fileExported.includes(fn)) {
        let hidden = new Set<string>();
        for (const e of expandos[ei]!.entries) hidden.add(e.prop);
        expandoNotExported.set(fn, hidden);
      }
    } else {
      let members = new Set<string>();
      let exportedSet = new Set<string>();
      for (const e of expandos[ei]!.entries) {
        members.add(e.prop);
        exportedSet.add(e.prop);
      }
      spaces.set(fn, {
        members,
        exported: exportedSet,
        merged: "function",
      });
      if (decl.exported) {
        fileExported.push(fn);
        mergedExported.add(fn);
      }
    }
  }
  kept.reverse();
  for (let i: usize = 0; kept.length > 0; i++) {
    const s = kept.pop()!;
    const slot = slots.get(i);
    if (slot === undefined) statements.push(s);
    else append(statements, flat[slot]!.splice(0));
  }
  qualify(ids, statements, spaces);
  let exported: Spaces = new Map<string, Space>();
  for (const [path, space] of spaces) {
    const root = path.split("::")[0]!;
    if (path !== root && expandoOnlyExported.has(root)) continue;
    if (
      fileExported.some(
        (name) => path === name || path.startsWith(`${name}::`),
      ) &&
      reachable(spaces, path)
    ) {
      const only = expandoOnlyExported.get(path);
      let c: Space =
        only !== undefined
          ? {
              members: new Set<string>([...only]),
              exported: new Set<string>([...only]),
              merged: space.merged,
            }
          : copySpace(space);
      const hidden = expandoNotExported.get(path);
      if (hidden !== undefined) {
        for (const name of hidden) {
          c.members.delete(name);
          c.exported.delete(name);
        }
      }
      if (c.merged !== undefined && !mergedExported.has(path)) {
        c.merged = undefined;
        c.own = undefined;
      }
      exported.set(path, c);
    }
  }
  return { spaces, exported };
}

// The global Intl's members, which std declares under their paths in a namespace of its own.
export const INTL_CORE_MEMBERS = [
  "NumberFormat",
  "NumberFormatOptions",
  "DateTimeFormat",
  "DateTimeFormatOptions",
];

export const INTL_PLURAL_MEMBERS = [
  "PluralRules",
  "PluralRulesOptions",
  "ResolvedPluralRulesOptions",
  "PluralCategory",
  "PluralRuleType",
];

export const INTL_SEGMENTER_MEMBERS = [
  "Segmenter",
  "Segments",
  "SegmentData",
  "SegmenterOptions",
  "ResolvedSegmenterOptions",
  "SegmenterGranularity",
];

export const INTL_RELATIVE_TIME_MEMBERS = [
  "RelativeTimeFormat",
  "RelativeTimeFormatStyle",
  "RelativeTimeFormatNumeric",
  "RelativeTimeFormatUnit",
  "RelativeTimeFormatOptions",
  "ResolvedRelativeTimeFormatOptions",
  "RelativeTimeFormatPart",
];

export const INTL_LIST_FORMAT_MEMBERS = [
  "ListFormat",
  "ListFormatType",
  "ListFormatStyle",
  "ListFormatOptions",
  "ResolvedListFormatOptions",
  "ListFormatPart",
];

export const INTL_COLLATOR_MEMBERS = [
  "Collator",
  "CollatorUsage",
  "CollatorSensitivity",
  "CollatorCaseFirst",
  "CollatorOptions",
  "ResolvedCollatorOptions",
];

export const INTL_MEMBERS = [
  ...INTL_CORE_MEMBERS,
  ...INTL_PLURAL_MEMBERS,
  ...INTL_SEGMENTER_MEMBERS,
  ...INTL_RELATIVE_TIME_MEMBERS,
  ...INTL_LIST_FORMAT_MEMBERS,
  ...INTL_COLLATOR_MEMBERS,
];

// Rewrites a file's `Intl.NumberFormat` to std's member, as a namespace's members are reached,
// unless the file has an Intl of its own, as `spaced` says one of its namespaces is. Gives whether
// it walked the file.
/** @throws {CompileError} */
export function qualifyIntl(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  spaced: boolean,
): boolean {
  if (spaced || statements.some((s) => declaresIntl(s))) return false;
  let spaces: Spaces = new Map<string, Space>();
  spaces.set("Intl", {
    members: new Set<string>([...INTL_MEMBERS]),
    exported: new Set<string>([...INTL_MEMBERS]),
  });
  qualify(ids, statements, spaces);
  return true;
}

function declaresIntl(s: Ref<Stmt>): boolean {
  if (s.kind === "import")
    return (
      s.default === "Intl" ||
      s.namespace === "Intl" ||
      (s.named !== undefined &&
        s.named!.some((n) => (n.alias ?? n.name) === "Intl"))
    );
  return namesOf(
    s.kind === "export" || s.kind === "declare" ? s.body : s,
  ).includes("Intl");
}

// Whether each namespace on the way to `path` exports the next.
function reachable(spaces: Ref<Spaces>, path: string): boolean {
  const parts = path.split("::");
  let at = parts[0]!;
  for (let i: usize = 1; i < parts.length; i++) {
    const space = spaces.get(at);
    const part = parts[i]!;
    if (
      space === undefined ||
      space.exportedSpaces === undefined ||
      !space.exportedSpaces.has(part)
    )
      return false;
    at = memberPath(at, part);
  }
  return true;
}

// The namespaces a file imports by name: each import naming a namespace another file exports
// imports that namespace's exported members instead, under the name it is imported as, and the
// file's uses of them are rewritten. `exportsOf` gives what the file an import names exports.
/** @throws {CompileError} */
export function importNamespaces(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  exportsOf: (s: Ref<Stmt>) => Spaces | undefined,
): boolean {
  let spaces: Spaces = new Map<string, Space>();
  for (let i: usize = 0; i < statements.length; i++) {
    const s: Ref<Stmt> = statements[i]!;
    if (s.kind !== "import" || s.named === undefined) continue;
    const theirs = exportsOf(s);
    if (theirs === undefined || theirs.size === 0) continue;
    let named: Specifier[] = [];
    let changed = false;
    for (const sp of s.named!) {
      if (!theirs.has(sp.name)) {
        named.push({
          id: sp.id,
          name: sp.name,
          alias: sp.alias,
          typeOnly: sp.typeOnly,
          start: sp.start,
          end: sp.end,
        });
        continue;
      }
      changed = true;
      const local = sp.alias !== undefined ? sp.alias! : sp.name;
      if (theirs.get(sp.name)!.merged !== undefined) {
        named.push({
          id: sp.id,
          name: sp.name,
          alias: sp.alias,
          typeOnly: sp.typeOnly,
          start: sp.start,
          end: sp.end,
        });
      }
      for (const [path, space] of theirs) {
        if (path !== sp.name && !path.startsWith(`${sp.name}::`)) continue;
        const here = local + path.slice(sp.name.length as i64);
        spaces.set(here, copySpace(space));
        for (const m of space.exported) {
          const child = theirs.get(memberPath(path, m));
          if (child !== undefined && child.merged === undefined) continue;
          named.push({
            id: nextId(ids),
            name: memberPath(path, m),
            alias: memberPath(here, m),
            typeOnly: sp.typeOnly,
            start: sp.start,
            end: sp.end,
          });
        }
      }
    }
    if (!changed) continue;
    let target: Mut<Stmt> = statements[i]!;
    if (target.kind === "import") target.named = named;
  }
  if (spaces.size === 0) return false;
  qualify(ids, statements, spaces);
  return true;
}

// Rewrites each name reaching a namespace's member through the namespace, as `Util.slug`,
// `Util.Inner.x` or the type `Util.Point`, to the member's own name.
/** @throws {CompileError} */
function qualify(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  spaces: Ref<Spaces>,
): void {
  let q = new Qualify();
  q.spaces = copied(spaces);
  q.ids = { last: ids.last };
  const empty = new Set<string>();
  for (const s of statements) scopedWalk(q, { of: "stmt", node: s }, empty);
  ids.last = q.ids.last;
  if (q.failure !== undefined) throw q.failure;
  rebuiltStmts(statements, q.rewrites);
}

// The dotted name a chain of members on a name reads, as `Util.Inner.x`.
function dotted(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind !== "member" || e.optional) return undefined;
  const object = dotted(e.object);
  return object === undefined ? undefined : `${object}.${e.name}`;
}

class Qualify implements Scoping {
  spaces: Spaces = new Map<string, Space>();
  rewrites: Rewrites = new Rewrites();
  ids: Ids = { last: 0 };
  failure: CompileError | undefined = undefined;

  matters(name: string): boolean {
    return this.spaces.has(name);
  }

  stopped(): boolean {
    return this.failure !== undefined;
  }

  fail(this: Mut<this>, e: CompileError): boolean {
    if (this.failure === undefined) this.failure = e;
    return true;
  }

  // The member a dotted name reaches through namespaces, as its own name, and how many of the
  // name's parts it took; undefined when no rewrite is needed (a merged declaration's own name or
  // member) or with the walk failed when it reaches a member not exported or none.
  resolved(
    this: Mut<this>,
    name: string,
    start: usize,
    end: usize,
  ): { name: string; used: usize } | undefined {
    const parts = name.split(".");
    let path = parts[0]!;
    for (let i: usize = 1; i < parts.length; i++) {
      const space = this.spaces.get(path)!;
      const part = parts[i]!;
      if (
        !space.members.has(part) ||
        (space.own !== undefined &&
          space.own.has(part) &&
          !space.exported.has(part))
      ) {
        if (space.merged !== undefined)
          return i === 1 ? undefined : { name: path, used: i };
        return this.failed(
          catalogued(
            "E0902",
            "namespaces.noMember",
            [shownPath(path), part],
            start,
            end,
          ),
        );
      }
      if (!space.exported.has(part))
        return this.failed(
          catalogued(
            "E0902",
            "namespaces.notExported",
            [part, shownPath(path)],
            start,
            end,
          ),
        );
      const next = memberPath(path, part);
      if (
        !this.spaces.has(next) ||
        space.exportedSpaces === undefined ||
        !space.exportedSpaces.has(part)
      )
        return { name: next, used: i + 1 };
      path = next;
    }
    if (this.spaces.get(path)!.merged !== undefined)
      return parts.length === 1
        ? undefined
        : { name: path, used: parts.length };
    return this.failed(
      catalogued(
        "E0801",
        "namespaces.notValueOrType",
        [shownPath(path)],
        start,
        end,
      ),
    );
  }

  failed(this: Mut<this>, e: CompileError): undefined {
    this.fail(e);
    return undefined;
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (x.of === "typeNode") {
      const t = x.node;
      if (t.kind !== "ref") return false;
      const head = t.name.split(".")[0]!;
      if (!this.spaces.has(head)) return false;
      const r = this.resolved(t.name, t.start, t.end);
      if (r === undefined) return this.failure !== undefined;
      const rest = t.name.split(".").slice(r.used as i64);
      const name = rest.length > 0 ? `${r.name}.${rest.join(".")}` : r.name;
      let made = cloneTypeNode(t);
      if (made.kind === "ref") made.name = name;
      this.rewrites.replaceTypeNode(t, made);
      return false;
    }
    if (x.of === "pattern") {
      const p = x.node;
      if (p.kind !== "variant" || !this.spaces.has(p.name.split(".")[0]!))
        return false;
      const r = this.resolved(p.name, p.start, p.end);
      if (r === undefined) return this.failure !== undefined;
      const rest = p.name.split(".").slice(r.used as i64);
      let made = clonePattern(p);
      if (made.kind === "variant")
        made.name = rest.length > 0 ? `${r.name}.${rest.join(".")}` : r.name;
      this.rewrites.replacePattern(p, made);
      return false;
    }
    if (x.of !== "expr") return false;
    const n = x.node;
    if (n.kind === "ident") {
      if (!this.spaces.has(n.name) || hidden.has(n.name)) return false;
      if (this.spaces.get(n.name)!.merged !== undefined) return false;
      return this.fail(
        catalogued(
          "E0801",
          "namespaces.notValue",
          [shownPath(n.name)],
          n.start,
          n.end,
        ),
      );
    }
    if (n.kind !== "member") return false;
    const name = dotted(n);
    if (name === undefined) return false;
    const head = name.split(".")[0]!;
    if (!this.spaces.has(head) || hidden.has(head)) return false;
    const r = this.resolved(name, n.start, n.end);
    if (r === undefined) return this.failure !== undefined;
    // A longer chain, as `Util.Point.origin`, reaches the member on the way and goes on from it.
    if (r.used < name.split(".").length) return false;
    this.rewrites.replaceAt(n.id, {
      id: nextId(this.ids),
      kind: "ident",
      name: r.name,
      start: n.start,
      end: n.end,
    });
    return true;
  }
}

// What a module re-exported under one name exports: its names, a namespace's members named by
// their paths, and its namespaces.
export type Reexported = { names: string[]; spaces: Spaces };

// `export * as ns from "./mod"`: each name the module exports re-exported as `ns::name`, with `ns`
// a namespace the file exports, as an importer reaches it. `exportsOf` gives what the module a
// re-export names exports, or undefined for one not re-exported this way. `taken` is what else
// the file exports. Gives the namespaces made, or undefined for none.
/** @throws {CompileError} */
export function reexportSpaces(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  taken: Ref<Set<string>>,
  exportsOf: (s: Ref<Stmt>) => Reexported | undefined,
): Spaces | undefined {
  let out: Spaces = new Map<string, Space>();
  for (let i: usize = 0; i < statements.length; i++) {
    const s: Ref<Stmt> = statements[i]!;
    if (s.kind !== "exportAll" || s.alias === undefined) continue;
    const ns = s.alias!;
    const theirs = exportsOf(s);
    if (theirs === undefined) continue;
    if (out.has(ns) || taken.has(ns))
      throw new CompileError(
        "E0907",
        `'${ns}' is already exported from this file`,
        s.start,
        s.end,
      );
    let top = new Set<string>();
    let specifiers: Specifier[] = [];
    for (const name of theirs.names) {
      top.add(name.split("::")[0]!);
      specifiers.push({
        id: nextId(ids),
        name,
        alias: memberPath(ns, name),
        typeOnly: false,
        start: s.start,
        end: s.end,
      });
    }
    let exportedSpaces = new Set<string>();
    for (const [path, space] of theirs.spaces) {
      if (!path.includes("::")) exportedSpaces.add(path);
      out.set(memberPath(ns, path), copySpace(space));
    }
    out.set(ns, {
      members: new Set<string>([...top]),
      exported: top,
      exportedSpaces: exportedSpaces.size > 0 ? exportedSpaces : undefined,
    });
    const made: Stmt = {
      id: s.id,
      kind: "exportNamed",
      typeOnly: s.typeOnly,
      specifiers,
      module: s.module,
      start: s.start,
      end: s.end,
    };
    statements[i] = made;
  }
  return out.size > 0 ? out : undefined;
}
