// `fishc test --mutate`: the places in a file's code, outside its tests, where swapping an operator
// or negating a condition ought to make some test fail, each as an edit of the file's text.
import { forEachChild, type AnyNode } from "./walk.fsh";
import { type Ids } from "./nodes.fsh";
import { parse, type Expr, type Stmt } from "./parser.fsh";

// One mutant: the text from `start` to `end` replaced with `to`, and how the report names it.
export type Mutant = { start: usize; end: usize; to: string; what: string };

// Each operator and the one it is swapped for: arithmetic to its inverse, a comparison to its
// boundary neighbour or its opposite, and `&&` and `||` to each other.
const SWAPS = new Map<string, string>([
  ["+", "-"],
  ["-", "+"],
  ["*", "/"],
  ["/", "*"],
  ["%", "*"],
  ["<", "<="],
  ["<=", "<"],
  [">", ">="],
  [">=", ">"],
  ["===", "!=="],
  ["!==", "==="],
  ["==", "!="],
  ["!=", "=="],
  ["&&", "||"],
  ["||", "&&"],
]);

// The top-level calls that declare tests, their groups, hooks, properties, fuzz targets and
// benchmarks, whose code is the tests' own and isn't mutated.
const TESTING = new Set([
  "test",
  "it",
  "describe",
  "property",
  "fuzz",
  "bench",
  "beforeAll",
  "beforeEach",
  "afterEach",
  "afterAll",
]);

// The mutants of the file text `src`, in source order; none when it doesn't parse, which its build
// reports.
export function mutantsIn(src: string): Mutant[] {
  let ids: Ids = { last: 0 };
  let found: Mutant[] = [];
  let statements: Stmt[] = [];
  try {
    statements = parse(src, ids);
  } catch (_e) {
    return found;
  }
  for (const s of statements)
    if (!testing(s)) visit({ of: "stmt", node: s }, src, found);
  found.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return found;
}

// `src` with `m` applied.
export function mutated(src: string, m: Ref<Mutant>): string {
  return src.slice(0, m.start as i64) + m.to + src.slice(m.end as i64);
}

function testing(s: Ref<Stmt>): boolean {
  return (
    s.kind === "expr" &&
    s.expr.kind === "call" &&
    TESTING.has(rootName(s.expr.callee))
  );
}

// The name a callee such as `test.each(rows)` or `describe.skip` starts from.
function rootName(e: Ref<Expr>): string {
  if (e.kind === "ident") return e.name;
  if (e.kind === "member") return rootName(e.object);
  if (e.kind === "call") return rootName(e.callee);
  return "";
}

function visit(n: AnyNode, src: string, found: Mut<Mutant[]>): void {
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "binary") {
      const to = SWAPS.get(e.op);
      const at =
        to === undefined
          ? undefined
          : operatorAt(src, e.left.end, e.right.start, e.op);
      if (at !== undefined)
        found.push({
          start: at!,
          end: at! + e.op.length,
          to: to!,
          what: `'${e.op}' replaced with '${to!}'`,
        });
    } else if (
      e.kind === "unary" &&
      e.op === "!" &&
      src.charAt(e.start as i64) === "!"
    ) {
      found.push({
        start: e.start,
        end: e.start + 1,
        to: "",
        what: "'!' removed",
      });
    } else if (e.kind === "conditional") negated(src, e.cond, found);
  } else if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "if") negated(src, s.cond, found);
    else if (s.kind === "while") negated(src, s.cond, found);
    else if (s.kind === "doWhile") negated(src, s.cond, found);
    else if (s.kind === "for" && s.test !== undefined)
      negated(src, s.test!, found);
  }
  forEachChild(n, (c) => visit(c, src, found));
}

// Where `op` is written between a binary expression's operands, which the parser doesn't keep;
// undefined when anything but parentheses and space stands beside it, such as a comment.
function operatorAt(
  src: string,
  from: usize,
  to: usize,
  op: string,
): usize | undefined {
  if (to <= from) return undefined;
  const between = src.slice(from as i64, to as i64);
  if (between.replace(/[\s()]/g, "") !== op) return undefined;
  return from + (between.indexOf(op) as usize);
}

function negated(src: string, cond: Ref<Expr>, found: Mut<Mutant[]>) {
  const text = src.slice(cond.start as i64, cond.end as i64);
  const line = text.split("\n")[0]!;
  const shown =
    line.length > 40 || line !== text ? `${line.slice(0, 40)}...` : line;
  found.push({
    start: cond.start,
    end: cond.end,
    to: `!(${text})`,
    what: `condition '${shown}' negated`,
  });
}
