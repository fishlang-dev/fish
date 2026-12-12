// What an editor folds and selects in a document, read from its parse alone, so a document that
// doesn't check still folds.
import { spanOf } from "./comments.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type { Stmt } from "./parser.fsh";

// A span that folds, by offsets; `imports` marks a run of imports.
export type Fold = { start: usize; end: usize; imports: boolean };
export type Extent = { start: usize; end: usize };

const FOLDED = new Set([
  "function",
  "arrow",
  "class",
  "interface",
  "enum",
  "namespace",
  "method",
  "constructor",
  "get",
  "set",
]);

// Each function, class, interface, enum, namespace and `match` arm in `program`, and each run of
// consecutive imports at its top, however many lines each covers.
export function folds(program: Ref<Stmt[]>): Fold[] {
  let out: Fold[] = [];
  let first: usize = 0;
  let last: usize = 0;
  let imports: usize = 0;
  for (const s of program) {
    if (s.kind === "import" || s.kind === "importEquals") {
      if (imports === 0) first = s.start;
      last = s.end;
      imports++;
      continue;
    }
    if (imports > 0) out.push({ start: first, end: last, imports: true });
    imports = 0;
  }
  if (imports > 0) out.push({ start: first, end: last, imports: true });
  for (const s of program) folding({ of: "stmt", node: s }, out);
  return out;
}

function folding(n: AnyNode, out: Mut<Fold[]>): void {
  if (folded(n)) {
    const [start, end] = spanOf(n);
    out.push({ start, end, imports: false });
  }
  forEachChild(n, (c) => folding(c, out));
}

function folded(n: Ref<AnyNode>): boolean {
  switch (n.of) {
    case "stmt":
      return FOLDED.has(n.node.kind);
    case "expr":
      return FOLDED.has(n.node.kind);
    case "classMember":
      return FOLDED.has(n.node.kind);
    case "objectProp":
      return FOLDED.has(n.node.kind);
    case "matchArm":
      return true;
    default:
      return false;
  }
}

// The spans in `program`, a document `length` long, holding `offset`, innermost first, each given
// once: a node's, or a statement list's from its first statement to its last.
export function selection(
  program: Ref<Stmt[]>,
  offset: usize,
  length: usize,
): Extent[] {
  let chain: Extent[] = [];
  holding({ of: "stmts", node: program }, offset, 0, length, chain);
  return chain;
}

// Whether `n` holds `offset` inside its parent's span, `low` to `high`; the spans holding it, `n`'s
// last, are added to `chain` when it does. A node the parser made up, outside its parent, holds none.
function holding(
  n: AnyNode,
  offset: usize,
  low: usize,
  high: usize,
  chain: Mut<Extent[]>,
): boolean {
  const [start, end] = extent(n);
  if (
    end <= start ||
    offset < start ||
    offset > end ||
    start < low ||
    end > high
  )
    return false;
  let found = false;
  forEachChild(n, (c) => {
    if (!found) found = holding(c, offset, start, end, chain);
  });
  const last = chain.length - 1;
  if (
    chain.length === 0 ||
    chain[last]!.start !== start ||
    chain[last]!.end !== end
  )
    chain.push({ start, end });
  return true;
}

function extent(n: Ref<AnyNode>): [usize, usize] {
  if (n.of !== "stmts") return spanOf(n);
  if (n.node.length === 0) return [0, 0];
  return [n.node[0]!.start, n.node[n.node.length - 1]!.end];
}
