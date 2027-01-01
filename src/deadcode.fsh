// Declarations nothing can reach: a file's functions, classes and types that it neither exports
// nor names anywhere outside their own declaration, and `#x` and `private` members their class
// never reads, as TypeScript's `noUnusedLocals` and Rust's `dead_code` report them.
import { catalogued, CompileError, placeOf, type Source } from "./diag.fsh";
import type { Module } from "./modules.fsh";
import type { Generated } from "./nodes.fsh";
import type { ClassNode, PropertyName, Stmt } from "./parser.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// Where a file names things: each name by the offsets it is written at, the names written by
// code a macro made, which count wherever they stand, each member name read and each assigned,
// and the private members of its classes.
export type Uses = {
  names: Map<string, usize[]>;
  free: Set<string>;
  reads: Map<string, usize[]>;
  writes: Map<string, usize[]>;
  privates: Private[];
};

// A private member: its name, where the name is written, whether it is a field, the span of its
// declaration, and the span of the class holding it.
type Private = {
  name: string;
  at: usize;
  field: boolean;
  start: usize;
  end: usize;
  classStart: usize;
  classEnd: usize;
};

export function noUses(): Uses {
  return {
    names: new Map(),
    free: new Set(),
    reads: new Map(),
    writes: new Map(),
    privates: [],
  };
}

function note(table: Mut<Map<string, usize[]>>, name: string, at: usize): void {
  let list: usize[] = table.has(name) ? table.get(name)! : [];
  list.push(at);
  table.set(name, list);
}

// A dotted name, as a qualified type or a variant pattern writes, names its first part here.
function head(name: string): string {
  const dot = name.indexOf(".");
  return dot < 0 ? name : name.slice(0, dot);
}

// Adds what `n` and the nodes under it name to `uses`.
// ponytail: names are matched by text, so a local shadowing a top-level name counts as a use of
// it; resolving through the checker's scopes would catch those too.
export function usesIn(
  n: AnyNode,
  generated: Ref<Generated>,
  sources: Ref<Source[]>,
  uses: Mut<Uses>,
): void {
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") {
      if (generated.hasId(e.id)) uses.free.add(e.name);
      else note(uses.names, e.name, placeOf(sources, e.start));
    } else if (e.kind === "member" || e.kind === "privateName")
      note(uses.reads, e.name, placeOf(sources, e.start));
    else if (e.kind === "index" && e.index.kind === "string")
      note(uses.reads, e.index.value, placeOf(sources, e.start));
    else if (e.kind === "class") privatesOf(e, sources, uses);
    else if (
      e.kind === "assign" &&
      e.op === "=" &&
      e.target.kind === "member"
    ) {
      // A plain assignment to a field writes it without reading it.
      note(uses.writes, e.target.name, placeOf(sources, e.start));
      usesIn({ of: "expr", node: e.target.object }, generated, sources, uses);
      usesIn({ of: "expr", node: e.value }, generated, sources, uses);
      return;
    }
  } else if (n.of === "typeNode") {
    const t = n.node;
    if (t.kind === "ref") {
      if (generated.hasId(t.id)) uses.free.add(head(t.name));
      else note(uses.names, head(t.name), placeOf(sources, t.start));
    }
  } else if (n.of === "pattern") {
    const p = n.node;
    if (p.kind === "variant")
      note(uses.names, head(p.name), placeOf(sources, p.start));
  } else if (n.of === "patternProp") {
    if (typeof n.node.key === "string")
      note(uses.reads, n.node.key, placeOf(sources, n.node.start));
  } else if (n.of === "objectProp") {
    const o = n.node;
    if (o.kind === "shorthand")
      note(uses.names, o.name, placeOf(sources, o.start));
  } else if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "class") privatesOf(s, sources, uses);
  }
  forEachChild(n, (c) => usesIn(c, generated, sources, uses));
}

// A class's `#x` and `private` members, parameter properties included. A class with a decorator
// or a derive has its fields read by what those make, so it has none to warn about.
function privatesOf(
  c: Ref<ClassNode>,
  sources: Ref<Source[]>,
  uses: Mut<Uses>,
): void {
  if (
    c.decorators.length > 0 ||
    (c.derives !== undefined && c.derives.length > 0)
  )
    return;
  for (const m of c.members) {
    if (m.decorators.length > 0) continue;
    if (m.kind === "constructor") {
      for (const p of m.params) {
        if (p.modifiers.includes("private") && p.pattern.kind === "ident")
          uses.privates.push({
            name: p.pattern.name,
            at: placeOf(sources, p.pattern.start),
            field: true,
            start: placeOf(sources, p.start),
            end: placeOf(sources, p.end),
            classStart: placeOf(sources, c.start),
            classEnd: placeOf(sources, c.end),
          });
      }
      continue;
    }
    if (
      m.kind !== "field" &&
      m.kind !== "method" &&
      m.kind !== "get" &&
      m.kind !== "set"
    )
      continue;
    const key: Ref<PropertyName> = m.name;
    if (typeof key !== "string") continue;
    const name: string = key.slice(0);
    if (!name.startsWith("#") && !m.modifiers.includes("private")) continue;
    uses.privates.push({
      name,
      at: placeOf(sources, m.start),
      field: m.kind === "field",
      start: placeOf(sources, m.start),
      end: placeOf(sources, m.end),
      classStart: placeOf(sources, c.start),
      classEnd: placeOf(sources, c.end),
    });
  }
}

// Whether any of `offsets` lies inside the span from `start` to `end` and outside every one of
// `own`, the declarations of the name itself.
function usedWithin(
  offsets: Ref<usize[] | undefined>,
  start: usize,
  end: usize,
  own: Ref<{ start: usize; end: usize }[]>,
): boolean {
  if (offsets === undefined) return false;
  for (const at of offsets)
    if (
      at >= start &&
      at < end &&
      !own.some((d) => at >= d.start && at < d.end)
    )
      return true;
  return false;
}

// A name `_` starts is meant to go unused, as in Rust and TypeScript.
function meant(name: string): boolean {
  return name.startsWith("_") || name.startsWith("#_");
}

// Where `name` is written as a word between two offsets of a file whose text starts at `base`,
// or the declaration's start when it isn't found.
function nameAt(
  src: string,
  base: usize,
  start: usize,
  end: usize,
  name: string,
): usize {
  let from = (start - base) as i64;
  const to = (end - base) as i64;
  const word = /[\w$]/;
  while (from < to) {
    const k = src.indexOf(name, from);
    if (k < 0 || k >= to) break;
    const before = k > 0 ? src.slice(k - 1, k) : "";
    const past = k + (name.length as i64);
    const after = src.slice(past, past + 1);
    if (!word.test(before) && !word.test(after)) return base + (k as usize);
    from = k + 1;
  }
  return start;
}

// The name a top-level declaration gives, and what it is called in a warning.
function declared(s: Ref<Stmt>): { name: string; what: string } | undefined {
  if (s.kind === "function" && s.name !== "")
    return { name: s.name, what: "function" };
  if (s.kind === "class" && s.name !== undefined)
    return { name: s.name!, what: "class" };
  if (s.kind === "typeAlias") return { name: s.name, what: "type" };
  if (s.kind === "interface") return { name: s.name, what: "interface" };
  if (s.kind === "enum") return { name: s.name, what: "enum" };
  return undefined;
}

// Whether a top-level declaration is one this warning may judge: written by the file's author,
// not a macro, an entry point, a package's, or something a decorator still applies to.
function judged(s: Ref<Stmt>, generated: Ref<Generated>): boolean {
  if (generated.hasId(s.id)) return false;
  if (s.kind === "function")
    return (
      !s.macro &&
      s.js === undefined &&
      s.name !== "main" &&
      s.init !== true &&
      (s.decorators === undefined || s.decorators!.length === 0)
    );
  if (s.kind === "class") return s.decorators.length === 0;
  if (s.kind === "typeAlias" || s.kind === "interface")
    return (
      s.js === undefined &&
      (s.decorators === undefined || s.decorators!.length === 0)
    );
  if (s.kind === "enum")
    return s.decorators === undefined || s.decorators!.length === 0;
  return false;
}

// The warnings for one of the program's own files, its macros expanded, given what it names.
export function unusedIn(
  m: Ref<Module>,
  generated: Ref<Generated>,
  sources: Ref<Source[]>,
  uses: Ref<Uses>,
): CompileError[] {
  // Names the file exports, or declares in any other way, are never warned about.
  let kept = new Set<string>();
  let decls = new Map<string, { start: usize; end: usize; what: string }[]>();
  for (const s of m.statements) {
    const d = declared(s);
    if (d !== undefined && judged(s, generated)) {
      let list: { start: usize; end: usize; what: string }[] = decls.has(d.name)
        ? decls.get(d.name)!
        : [];
      list.push({
        start: placeOf(sources, s.start),
        end: placeOf(sources, s.end),
        what: d.what,
      });
      decls.set(d.name, list);
    } else if (d !== undefined) kept.add(d.name);
    else if (s.kind === "export" || s.kind === "declare") {
      const inner = declared(s.body);
      if (inner !== undefined) kept.add(inner.name);
    } else if (s.kind === "exportDefault") {
      if (s.value !== undefined && s.value.kind === "ident")
        kept.add(s.value.name);
      if (s.declaration !== undefined) {
        const inner = declared(s.declaration!);
        if (inner !== undefined) kept.add(inner.name);
      }
    } else if (s.kind === "exportNamed" && s.module === undefined) {
      for (const sp of s.specifiers) kept.add(sp.name);
    } else if (s.kind === "namespace") kept.add(head(s.name));
  }
  const fileEnd = m.base + (m.src.length as usize) + 1;
  let out: CompileError[] = [];
  for (const [name, list] of decls) {
    if (kept.has(name) || uses.free.has(name) || meant(name)) continue;
    const own = list.map((d) => ({ start: d.start, end: d.end }));
    if (usedWithin(uses.names.get(name), m.base, fileEnd, own)) continue;
    const first = list[0]!.clone();
    const at = nameAt(m.src, m.base, first.start, first.end, name);
    out.push(
      catalogued(
        "W0015",
        "warnings.unusedDeclaration",
        [first.what, name],
        at,
        at + name.length,
      ),
    );
  }
  let seen = new Set<string>();
  for (const p of uses.privates) {
    const key = `${p.classStart}:${p.name}`;
    if (seen.has(key) || meant(p.name)) continue;
    seen.add(key);
    let own: { start: usize; end: usize }[] = [];
    let field = true;
    for (const q of uses.privates) {
      if (q.classStart !== p.classStart || q.name !== p.name) continue;
      own.push({ start: q.start, end: q.end });
      field = field && q.field;
    }
    if (usedWithin(uses.reads.get(p.name), p.classStart, p.classEnd, own))
      continue;
    // A method or an accessor is reached by an assignment too: a setter runs.
    if (
      !field &&
      usedWithin(uses.writes.get(p.name), p.classStart, p.classEnd, own)
    )
      continue;
    const at =
      p.at === p.start ? nameAt(m.src, m.base, p.start, p.end, p.name) : p.at;
    out.push(
      catalogued(
        "W0015",
        field ? "warnings.unusedPrivateField" : "warnings.unusedPrivateMethod",
        [p.name],
        at,
        at + p.name.length,
      ),
    );
  }
  return out;
}
