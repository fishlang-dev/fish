import { apartKey, MADE_BASE, type Made, type Source } from "./diag.fsh";
import {
  forEachChild,
  nodeIdOf,
  placeClassMember,
  placeStmt,
  reborrowNode,
  type AnyNode,
} from "./nodes.fsh";
import type { ClassMember, Span, Stmt } from "./parser.fsh";
import { writtenAt, writtenSpan, type SourceFile } from "./program.fsh";

// The checks after macros read the order code runs in, and what is written inside what, off where
// each node is. In what a macro gives, the nodes of a quote are all at the quote, and those spliced
// among them elsewhere, so each function, or other declaration, whose nodes aren't in order gets
// places of its own past every file, in the order the same code written by hand would have them.
// `made` in the program's files and sources says where each such place is written.

// `s`, a declaration a macro gave, with its nodes in order.
export function ordered(
  s: Stmt,
  files: Mut<SourceFile[]>,
  sources: Mut<Source[]>,
): Stmt {
  let out = s;
  if (out.kind === "export") {
    out.body = ordered(out.body, files, sources);
    return out;
  }
  // Members are checked one by one, so those the macro was given stay where they are.
  if (out.kind === "class") {
    let members: ClassMember[] = [];
    let given = out.members.splice(0);
    given.reverse();
    while (given.length > 0) {
      const m = given.pop()!;
      if (inOrder({ of: "classMember", node: m })) {
        members.push(m);
        continue;
      }
      const spans = laid({ of: "classMember", node: m }, files, sources);
      members.push(placeClassMember(m, spans));
    }
    out.members = members;
    return out;
  }
  if (inOrder({ of: "stmt", node: out })) return out;
  const spans = laid({ of: "stmt", node: out }, files, sources);
  return placeStmt(out, spans);
}

// Whether no node under `n` is before what comes ahead of it, and none stands where the one holding
// it does, as `await x` never does by hand: the parser gives each a place of its own.
function inOrder(n: AnyNode): boolean {
  let at = { last: 0 as usize, good: true };
  follow(n, undefined, at);
  return at.good;
}

function follow(
  n: AnyNode,
  outer: Span | undefined,
  at: Mut<{ last: usize; good: boolean }>,
): void {
  // A type runs nothing, and a function writes its `throws` after the result it lists first.
  if (!at.good || n.of === "typeNode") return;
  const span = spanOf(n);
  if (span === undefined) {
    forEachChild(n, (c) => follow(c, undefined, at));
    return;
  }
  if (
    span.start < at.last ||
    (n.of === "expr" &&
      outer !== undefined &&
      outer!.start === span.start &&
      outer!.end === span.end)
  )
    at.good = false;
  at.last = span.start;
  const { start, end } = span;
  // Only what is its one expression and nothing more stands where that does.
  const own = !(
    (n.of === "stmt" && n.node.kind === "expr") ||
    (n.of === "pattern" && PARTED.has(n.node.kind))
  );
  forEachChild(n, (c) => follow(c, own ? { start, end } : undefined, at));
  if (end < at.last) at.good = false;
  at.last = end;
}

// What laying a declaration out has so far: the places from `base` on, each node's own by its id,
// and where each is written, the parts of a node before it.
type Laying = {
  base: usize;
  at: usize[];
  spans: Map<usize, [usize, usize]>;
  written: [usize, usize, usize, usize][];
};

// Lays the nodes under `n` out in order, past what is laid out already: the span of each by its id.
function laid(
  n: AnyNode,
  files: Mut<SourceFile[]>,
  sources: Mut<Source[]>,
): Map<usize, [usize, usize]> {
  let held = files.findIndex((f) => f.made !== undefined);
  if (held < 0) {
    const none = (): Made => ({ at: [], apart: new Map() });
    held = files.length as i64;
    files.push({
      base: MADE_BASE,
      file: "",
      src: "",
      std: false,
      made: none(),
    });
    // Sources are in the order of their bases, std's prelude last.
    const after = sources.findIndex((s) => s.base > MADE_BASE);
    sources.splice(after < 0 ? (sources.length as i64) : after, 0, {
      base: MADE_BASE,
      src: "",
      file: "",
      made: none(),
    });
  }
  let l: Laying = {
    base: MADE_BASE + files[held as usize]!.made!.at.length,
    at: [],
    spans: new Map(),
    written: [],
  };
  lay(n, undefined, files, l);
  let apart: [usize, usize, usize][] = [];
  for (const [start, end, from, to] of l.written)
    if (l.at[start - l.base]! !== from || l.at[end - l.base]! !== to)
      apart.push([apartKey(start, end), from, to]);
  let file: Mut<SourceFile> = files[held as usize]!;
  if (file.made !== undefined) add(file.made, l.at, apart);
  const told = sources.findIndex((s) => s.made !== undefined);
  let source: Mut<Source> = sources[told as usize]!;
  if (source.made !== undefined) add(source.made, l.at, apart);
  return l.spans;
}

function add(
  made: Mut<Made>,
  at: Ref<usize[]>,
  apart: Ref<[usize, usize, usize][]>,
): void {
  for (const x of at) made.at.push(x);
  // Of nodes standing in one place the innermost is told, which comes first.
  for (const [key, from, to] of apart)
    if (!made.apart.has(key)) made.apart.set(key, [from, to]);
}

// Gives `n` and the nodes under it their places, and returns `n`'s. As the parser has it, a node
// starts where its first part does when nothing is written ahead of that, as `a` in `a.b`, and ends
// where its last part does when nothing follows that, as `x` in `await x`. `outer` is where the node
// holding `n` stood.
function lay(
  n: AnyNode,
  outer: Span | undefined,
  files: Ref<SourceFile[]>,
  l: Mut<Laying>,
): Span | undefined {
  const id = nodeIdOf(n);
  const given = spanOf(n);
  // A name a macro makes from text is written nowhere: it is told as what holds it is.
  const nowhere = given === undefined || (given.start === 0 && given.end === 0);
  let was: Span = { start: 0, end: 0 };
  if (!nowhere) was = { start: given!.start, end: given!.end };
  else if (outer !== undefined) was = { start: outer!.start, end: outer!.end };
  if (
    id >= 0 &&
    !nowhere &&
    outer !== undefined &&
    (was.start !== outer!.start || was.end !== outer!.end) &&
    whole(reborrowNode(n), was)
  )
    return stretch(n, was, files, l);
  const at = writtenSpan(files, was);
  const trailing = trails(n);
  let from: usize | undefined = undefined;
  if (id >= 0 && !leads(n)) from = place(l, at.start, 1, 12);
  let last: usize | undefined = undefined;
  forEachChild(n, (c) => {
    const child = lay(c, { start: was.start, end: was.end }, files, l);
    if (id >= 0 && from === undefined)
      from = child?.start ?? place(l, at.start, 1, 12);
    last = child?.end;
  });
  if (id < 0) return undefined;
  const start = from ?? place(l, at.start, 1, 12);
  // An offset alone is told as the node starting there that holds the others.
  write(l, start, at.start, 1, 1);
  const end = (trailing ? last : undefined) ?? place(l, at.end, 12, 2);
  l.spans.set(id as usize, [start, end]);
  l.written.push([start, end, at.start, at.end]);
  return { start, end };
}

// Whether `n`, which stands at `at`, is code written in one piece, as what a macro was given is.
function whole(n: AnyNode, at: Ref<Span>): boolean {
  return at.end > at.start && inOrder(reborrowNode(n)) && within(n, at);
}

function within(n: AnyNode, at: Ref<Span>): boolean {
  const span = spanOf(n);
  if (span !== undefined && (span.start < at.start || span.end > at.end))
    return false;
  let good = true;
  forEachChild(n, (c) => {
    if (good) good = within(c, at);
  });
  return good;
}

// Lays code written in one piece as one piece, so each offset in it is told as its own.
function stretch(
  n: AnyNode,
  at: Span,
  files: Ref<SourceFile[]>,
  l: Mut<Laying>,
): Span {
  const start = l.base + l.at.length + 1;
  l.at.push(writtenAt(files, at.start > 0 ? at.start - 1 : 0));
  for (let i = at.start; i <= at.end + 1; i++) l.at.push(writtenAt(files, i));
  shift(n, at.start, start, files, l);
  return { start, end: start + (at.end - at.start) };
}

function shift(
  n: AnyNode,
  from: usize,
  to: usize,
  files: Ref<SourceFile[]>,
  l: Mut<Laying>,
): void {
  const id = nodeIdOf(n);
  const span = spanOf(n);
  if (id >= 0 && span !== undefined) {
    const start = to + (span.start - from);
    const end = to + (span.end - from);
    const told = writtenSpan(files, span);
    l.spans.set(id as usize, [start, end]);
    l.written.push([start, end, told.start, told.end]);
  }
  forEachChild(n, (c) => shift(c, from, to, files, l));
}

// Whether `n` starts where its first part does.
function leads(n: Ref<AnyNode>): boolean {
  switch (n.of) {
    case "typeNode":
      return LEADING_TYPES.has(n.node.kind);
    case "expr":
      return n.node.kind === "update"
        ? !n.node.prefix
        : LEADING.has(n.node.kind);
    case "stmt":
      return n.node.kind === "expr";
    case "pattern":
      return PARTED.has(n.node.kind);
    case "param":
      return (
        !n.node.rest &&
        !n.node.comptime &&
        n.node.modifiers.length === 0 &&
        n.node.decorators.length === 0
      );
    case "patternProp":
      return (
        n.node.value.kind === "ident" &&
        typeof n.node.key === "string" &&
        n.node.value.name === n.node.key
      );
    case "tupleElement":
    case "declarator":
      return true;
    default:
      return false;
  }
}

// Whether `n` ends where its last part does.
function trails(n: Ref<AnyNode>): boolean {
  switch (n.of) {
    case "typeNode":
      return TRAILING_TYPES.has(n.node.kind);
    case "expr":
      if (n.node.kind === "arrow") return !Array.isArray(n.node.body);
      return n.node.kind === "update"
        ? n.node.prefix
        : TRAILING.has(n.node.kind);
    case "stmt":
      return TRAILING_STATEMENTS.has(n.node.kind);
    case "pattern":
      return PARTED.has(n.node.kind);
    case "objectProp":
      return n.node.kind === "property" || n.node.kind === "spread";
    case "matchArm":
    case "param":
    case "tupleElement":
    case "declarator":
    case "patternProp":
    case "typeMember":
    case "typeParam":
      return true;
    default:
      return false;
  }
}

const LEADING = new Set<string>([
  "as",
  "assign",
  "binary",
  "call",
  "conditional",
  "destructure",
  "index",
  "instantiation",
  "matches",
  "matchesPattern",
  "member",
  "nonNull",
  "pipe",
  "satisfies",
  "sequence",
  "tagged",
]);
const TRAILING = new Set<string>([
  "as",
  "assertion",
  "assign",
  "binary",
  "comptime",
  "conditional",
  "destructure",
  "matches",
  "matchesPattern",
  "pipe",
  "satisfies",
  "sequence",
  "spread",
  "tagged",
  "throw",
  "unary",
  "yield",
]);
const TRAILING_STATEMENTS = new Set<string>([
  "declare",
  "export",
  "expr",
  "labeled",
  "let",
  "return",
  "throw",
  "typeAlias",
]);
const LEADING_TYPES = new Set<string>([
  "array",
  "conditional",
  "indexed",
  "intersection",
  "literal",
  "union",
]);
const TRAILING_TYPES = new Set<string>([
  "conditional",
  "function",
  "intersection",
  "literal",
  "operator",
  "predicate",
  "union",
]);
// The patterns that are their parts and nothing around them.
const PARTED = new Set<string>(["default", "expr", "literal", "or", "typed"]);

// The next place, for what is written at `at`, with room for the offsets `before` it and up to
// `after` past it, which a message may point at, as at the keyword a statement starts with.
function place(l: Mut<Laying>, at: usize, before: usize, after: usize): usize {
  const made = l.base + l.at.length + before;
  for (let i: usize = 0; i < before + after; i++) l.at.push(0);
  write(l, made, at, before, after);
  return made;
}

function write(
  l: Mut<Laying>,
  made: usize,
  at: usize,
  before: usize,
  after: usize,
): void {
  const i = made - l.base;
  for (let k: usize = 1; k <= before; k++) l.at[i - k] = at > k ? at - k : 0;
  for (let k: usize = 0; k < after; k++) l.at[i + k] = at + k;
}

// `s` with each node where it is written again, for printing it beside its file's text.
export function restored(s: Stmt, files: Ref<SourceFile[]>): Stmt {
  let spans = new Map<usize, [usize, usize]>();
  back({ of: "stmt", node: s }, files, spans);
  return spans.size === 0 ? s : placeStmt(s, spans);
}

function back(
  n: AnyNode,
  files: Ref<SourceFile[]>,
  spans: Mut<Map<usize, [usize, usize]>>,
): void {
  const id = nodeIdOf(n);
  const at = spanOf(n);
  if (id >= 0 && at !== undefined && at.start >= MADE_BASE) {
    const { start, end } = writtenSpan(files, at);
    spans.set(id as usize, [start, end]);
  }
  forEachChild(n, (c) => back(c, files, spans));
}

function spanOf(n: Ref<AnyNode>): Span | undefined {
  switch (n.of) {
    case "typeNode":
      return { start: n.node.start, end: n.node.end };
    case "expr":
      return { start: n.node.start, end: n.node.end };
    case "stmt":
      return { start: n.node.start, end: n.node.end };
    case "tupleElement":
      return { start: n.node.start, end: n.node.end };
    case "typeMember":
      return { start: n.node.start, end: n.node.end };
    case "objectProp":
      return { start: n.node.start, end: n.node.end };
    case "classNode":
      return { start: n.node.start, end: n.node.end };
    case "classMember":
      return { start: n.node.start, end: n.node.end };
    case "param":
      return { start: n.node.start, end: n.node.end };
    case "pattern":
      return { start: n.node.start, end: n.node.end };
    case "matchArm":
      return { start: n.node.start, end: n.node.end };
    case "patternProp":
      return { start: n.node.start, end: n.node.end };
    case "specifier":
      return { start: n.node.start, end: n.node.end };
    case "enumMember":
      return { start: n.node.start, end: n.node.end };
    case "switchCase":
      return { start: n.node.start, end: n.node.end };
    case "declarator":
      return { start: n.node.start, end: n.node.end };
    case "typeParam":
      return { start: n.node.start, end: n.node.end };
    case "typeAlias":
      return { start: n.node.start, end: n.node.end };
    case "interface":
      return { start: n.node.start, end: n.node.end };
    case "func":
      return { start: n.node.start, end: n.node.end };
    case "jsName":
    case "stmts":
      return undefined;
  }
}
