// Regex patterns a backtracking matcher can take exponential or polynomial time on: quantifiers
// that nest, as `(a+)+`, or overlap, as `(\w|\d)+` and `\d+\d+`, so the same text has many ways to
// match and a failing match tries them all. Fish's own engine runs in linear time but for
// backreferences and lookaround, so only a pattern that leaves it is judged: a regex's `.source`,
// and a pattern string given to a JS package or exported, which a backtracking engine may run.
import { catalogued, CompileError } from "./diag.fsh";
import type { Module } from "./modules.fsh";
import type { Expr } from "./parser.fsh";
import {
  complement,
  intersect,
  normalize,
  parsePattern,
  type Ranges,
  type RegexNode,
  type RegexTables,
} from "./regex.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

const TOP: u32 = 0x10ffff;

// A regex or string literal whose text may be a pattern; a string's has no flags.
type Literal = { pattern: string; flags: string; start: usize; end: usize };
// `js`: names bound to a JS package's values; `consts`: the `const`s a literal initializes, by
// name; `names`: the names whose pattern leaves; `leaving`: the literals that leave, by start.
type Seen = {
  js: Set<string>;
  consts: Map<string, Literal>;
  names: Set<string>;
  leaving: Map<usize, Literal>;
};

// The W0017 warnings for the patterns of one of the program's own files that leave Fish's engine.
// ponytail: names are matched within the file, not by scope, so a shadowing name can be taken for
// the const it shadows; resolve through the checker's locals if that misleads.
export function blowupsIn(
  m: Ref<Module>,
  tables: Mut<RegexTables>,
): CompileError[] {
  let seen: Seen = {
    js: jsImports(m),
    consts: new Map<string, Literal>(),
    names: new Set<string>(),
    leaving: new Map<usize, Literal>(),
  };
  patternsIn({ of: "stmts", node: m.statements }, seen);
  for (const n of seen.names) {
    const l = seen.consts.get(n);
    if (l !== undefined)
      seen.leaving.set(l.start, {
        pattern: l.pattern,
        flags: l.flags,
        start: l.start,
        end: l.end,
      });
  }
  let out: CompileError[] = [];
  for (const l of seen.leaving.values()) {
    const key = judge(l.pattern, l.flags, tables);
    if (key !== undefined)
      out.push(catalogued("W0017", key, [], l.start, l.end));
  }
  out.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return out;
}

// The names a file imports from JS packages.
function jsImports(m: Ref<Module>): Set<string> {
  let out = new Set<string>();
  for (const s of m.statements) {
    if (s.kind !== "import" || s.typeOnly) continue;
    const t = m.targets.get(s);
    if (t === undefined || !t.path.startsWith("pkg:")) continue;
    if (s.default !== undefined) out.add(s.default!);
    if (s.namespace !== undefined) out.add(s.namespace!);
    if (s.named !== undefined)
      for (const n of s.named!) if (!n.typeOnly) out.add(n.alias ?? n.name);
  }
  return out;
}

function patternsIn(n: AnyNode, seen: Mut<Seen>): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "export" && s.body.kind === "let") {
      for (const d of s.body.declarations)
        if (d.init !== undefined && d.init.kind === "string")
          given(d.init!, seen);
    }
    if (s.kind === "let" && s.keyword === "const") {
      for (const d of s.declarations) {
        if (d.target.kind !== "ident" || d.init === undefined) continue;
        const init: Ref<Expr> = d.init!;
        const l = literal(init);
        if (l !== undefined) seen.consts.set(d.target.name, l!);
        const root = rootName(init);
        if (root !== undefined && seen.js.has(root!))
          seen.js.add(d.target.name);
      }
    }
  } else if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "member" && e.name === "source") given(e.object, seen);
    if (e.kind === "call" || e.kind === "new") {
      const root = rootName(e.callee);
      if (root !== undefined && seen.js.has(root!)) {
        if (e.kind === "call") for (const a of e.args) given(a, seen);
        else if (e.args !== undefined) for (const a of e.args!) given(a, seen);
      }
    }
  }
  forEachChild(n, (c) => patternsIn(c, seen));
}

// Notes that the pattern an expression is, or names, leaves Fish's engine.
function given(e: Ref<Expr>, seen: Mut<Seen>): void {
  const l = literal(e);
  if (l !== undefined) seen.leaving.set(l.start, l!);
  else if (e.kind === "ident") seen.names.add(e.name);
}

function literal(e: Ref<Expr>): Literal | undefined {
  if (e.kind === "regex")
    return { pattern: e.pattern, flags: e.flags, start: e.start, end: e.end };
  if (e.kind === "string")
    return { pattern: e.value, flags: "", start: e.start, end: e.end };
  return undefined;
}

// The name a call, member read, `new` or `await` chain starts from, as `lib` in `lib.a.b()`.
function rootName(e: Ref<Expr>): string | undefined {
  switch (e.kind) {
    case "ident":
      return e.name;
    case "member":
      return rootName(e.object);
    case "call":
    case "new":
      return rootName(e.callee);
    case "unary":
      return e.op === "await" ? rootName(e.operand) : undefined;
    case "nonNull":
      return rootName(e.expr);
    default:
      return undefined;
  }
}

// The message key for what is wrong with a pattern, or undefined when nothing is. A pattern that
// doesn't parse is the checker's error, not this warning's.
export function judge(
  source: string,
  flags: string,
  tables: Mut<RegexTables>,
): string | undefined {
  try {
    return verdict(parsePattern(source, flags, tables).tree);
  } catch {
    return undefined;
  }
}

function verdict(n: Ref<RegexNode>): string | undefined {
  switch (n.kind) {
    case "repeat":
      if (n.max === undefined && loose(n.body)) return "warnings.regexNested";
      if (n.max === undefined && overlappingOptions(n.body))
        return "warnings.regexOverlap";
      return verdict(n.body);
    case "group":
    case "look":
      return verdict(n.body);
    case "alt":
      for (const o of n.options) {
        const v = verdict(o);
        if (v !== undefined) return v;
      }
      return undefined;
    case "seq":
      if (adjacentOverlap(n.items)) return "warnings.regexOverlap";
      for (const i of n.items) {
        const v = verdict(i);
        if (v !== undefined) return v;
      }
      return undefined;
    default:
      return undefined;
  }
}

function nullable(n: Ref<RegexNode>): boolean {
  switch (n.kind) {
    case "empty":
    case "assert":
    case "look":
      return true;
    case "group":
      return nullable(n.body);
    case "seq":
      return n.items.every((i) => nullable(i));
    case "alt":
      return n.options.some((o) => nullable(o));
    case "repeat":
      return n.min === 0 || nullable(n.body);
    default:
      return false;
  }
}

// Whether one pass of a repeat can be split into two: it matches through a repeat of variable
// length with nothing around it that has to match a character.
function loose(n: Ref<RegexNode>): boolean {
  switch (n.kind) {
    case "repeat":
      if (
        (n.max === undefined || (n.max! > n.min && n.max! > 1)) &&
        !nullableOnly(n.body)
      )
        return true;
      return n.min >= 1 && loose(n.body);
    case "group":
      return loose(n.body);
    case "alt":
      return n.options.some((o) => loose(o));
    case "seq":
      for (let i: usize = 0; i < n.items.length; i++) {
        if (!loose(n.items[i]!)) continue;
        let rest = true;
        for (let j: usize = 0; j < n.items.length; j++)
          if (j !== i && !nullable(n.items[j]!)) rest = false;
        if (rest) return true;
      }
      return false;
    default:
      return false;
  }
}

// A body that can only ever match empty, as `()` or `\b`, has no text to split.
function nullableOnly(n: Ref<RegexNode>): boolean {
  switch (n.kind) {
    case "empty":
    case "assert":
    case "look":
      return true;
    case "group":
      return nullableOnly(n.body);
    case "seq":
      return n.items.every((i) => nullableOnly(i));
    case "alt":
      return n.options.every((o) => nullableOnly(o));
    case "repeat":
      return n.max === 0 || nullableOnly(n.body);
    default:
      return false;
  }
}

// The characters a one-character part matches, or undefined for any other part.
function single(n: Ref<RegexNode>): Ranges | undefined {
  switch (n.kind) {
    case "char":
      return [[n.c, n.c]];
    case "dot":
      return [[0, TOP]];
    case "set":
      if (n.strings.length > 0) return undefined;
      return n.negated ? complement(n.ranges, TOP) : normalize(n.ranges);
    case "group":
      return single(n.body);
    default:
      return undefined;
  }
}

function overlaps(a: Ref<Ranges>, b: Ref<Ranges>): boolean {
  return intersect(a, b).length > 0;
}

// An alternation with two one-character options that can match the same character.
function overlappingOptions(n: Ref<RegexNode>): boolean {
  if (n.kind === "group") return overlappingOptions(n.body);
  if (n.kind !== "alt") return false;
  const sets = n.options.map((o) => single(o));
  for (let i: usize = 0; i < sets.length; i++) {
    for (let j: usize = i + 1; j < sets.length; j++) {
      if (
        sets[i] !== undefined &&
        sets[j] !== undefined &&
        overlaps(sets[i]!, sets[j]!)
      )
        return true;
    }
  }
  return false;
}

// The characters an unbounded repeat of one character matches, as `\d+` or `(.*?)`.
function star(n: Ref<RegexNode>): Ranges | undefined {
  if (n.kind === "group") return star(n.body);
  if (n.kind !== "repeat" || n.max !== undefined) return undefined;
  return single(n.body);
}

// Two unbounded one-character repeats in a row, with only parts that can match empty between
// them, that can match the same character.
function adjacentOverlap(items: Ref<RegexNode[]>): boolean {
  for (let i: usize = 0; i < items.length; i++) {
    const a = star(items[i]!);
    if (a === undefined) continue;
    for (let j: usize = i + 1; j < items.length; j++) {
      const b = star(items[j]!);
      if (b !== undefined && overlaps(a!, b!)) return true;
      if (!nullable(items[j]!)) break;
    }
  }
  return false;
}
