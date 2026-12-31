import type { InstanceId } from "./ids.fsh";
import {
  catalogued,
  MADE_BASE,
  type CompileError,
  type Fix,
  type TextEdit,
} from "./diag.fsh";
import {
  nextId,
  type Ids,
  type NodeMap,
  type NodeSet,
  type Rewrites,
  type SiteTable,
} from "./nodes.fsh";
import type { Expr, JsName, MatchArm, Pattern } from "./parser.fsh";
import { cloneExpr, clonePattern } from "./rebuild.fsh";
import { unsupported } from "./unsupported.fsh";
import {
  isInteger,
  isNumeric,
  range,
  redundantBang,
  type Integer,
  type ClassType,
  type Field,
  type LiteralType,
  type ObjectType,
  type ParamType,
  type RecursiveType,
  type RefType,
  type RegexType,
  type Type,
  type VariantType,
  type Typing,
} from "./typing.fsh";

// What `match` knows about patterns apart from checking expressions: what each pattern tests,
// the names they bind, and which values of the matched type no arm covers.

// What the checker found a pattern to test, with the type of the value it meets:
// - `any`: everything, as `_` and a binding name do;
// - `literal`: equality with the literal in the pattern, a C-like enum member's included;
// - `variant`: a data-carrying enum's member, then its payload's patterns;
// - `some`: an Option holding a value, then the pattern for that value, of type `inner`;
// - `none`: an empty Option;
// - `or`: any of its alternatives.
export type PatternTest =
  | { kind: "any" }
  | { kind: "literal"; value: LiteralValue; member?: LiteralType }
  | { kind: "variant"; variant: VariantType; args: Pattern[] }
  | { kind: "some"; inner: Type; arg: Pattern }
  | { kind: "none" }
  | { kind: "or"; alternatives: Pattern[] }
  // An object pattern: the members of a union it can match, each holding every field it names,
  // and for each field its name, its pattern and the field's type across those members; with
  // `...name`, that pattern and the object of the one shape's other fields it binds.
  | {
      kind: "object";
      shapes: Type[];
      fields: [string, Pattern, Type][];
      rest?: [Pattern, Type];
    }
  // An array of exactly this many elements, each tested by its pattern.
  | { kind: "array"; element: Type; items: Pattern[] }
  // A `member`, an integer type or `string`, from `low` to `high`, both included: the integer, or
  // the code point of a string of one character.
  | { kind: "range"; member: Type; low: bigint; high: bigint }
  // A string with these pieces around its holes: each hole but the last ends where the next
  // piece is first found, and the last ends where the final piece starts the string's end.
  | { kind: "template"; quasis: string[]; holes: Pattern[] }
  // A string `regex` finds a match in, each hole a name binding the named group it names.
  | { kind: "regex"; regex: RegexType; holes: Pattern[] }
  // The members of a union that are a written type, `held`, as one value of type `inner`, which
  // `arg`, a name or `_`, binds.
  | { kind: "typed"; held: Type[]; inner: Type; arg: Pattern }
  // What `pattern` tests, with `target` binding the whole value.
  | { kind: "at"; target: Pattern; pattern: Pattern };
export type PatternInfo = { type: Type } & PatternTest;

export type LiteralValue = string | bigint | boolean | f64 | null;

// What an object pattern can take apart: an object, an instance, or a type parameter bounded by
// an object type or an interface, as a parameter typed with one is, or a union's member holding
// the union again, whose fields are in its block.
export type Shape = ObjectType | ClassType | ParamType | RecursiveType;

// A pattern's information with each type it holds as an instance sees it.
/** @throws {CompileError} */
export function lowerPattern(
  typing: Mut<Typing>,
  info: PatternInfo,
): PatternInfo {
  const type = typing.lower(info.type);
  if (info.kind === "variant")
    return {
      ...info,
      type,
      variant: typing.lower(info.variant) as VariantType,
    };
  if (info.kind === "some")
    return { ...info, type, inner: typing.lower(info.inner) };
  if (info.kind === "object") {
    const shapes = info.shapes.map((t) => typing.lower(t));
    // An interface's field may be an accessor in the instance that meets it.
    for (let i: usize = 0; i < info.fields.length; i++) {
      const key = info.fields[i]![0];
      const p = clonePattern(info.fields[i]![1]);
      const getter = (s: Type) => {
        const r = typeof s === "string" ? undefined : typing.rec(s);
        return (
          r?.kind === "class" &&
          !objectFields(typing, s as ClassType).some((f) => f.name === key)
        );
      };
      if (shapes.some((s) => getter(s)))
        throw unsupported(
          "unsupported.objectPatternsReadingFieldGetterProvides",
          { start: p.start, end: p.end },
        );
    }
    const fields = info.fields.map(([k, p, t]): [string, Pattern, Type] => [
      k,
      clonePattern(p),
      typing.lower(t),
    ]);
    if (info.rest === undefined) return { ...info, type, shapes, fields };
    return {
      ...info,
      type,
      shapes,
      fields,
      rest: [clonePattern(info.rest[0]), typing.lower(info.rest[1])],
    };
  }
  if (info.kind === "array")
    return { ...info, type, element: typing.lower(info.element) };
  if (info.kind === "literal") return { ...info, type };
  if (info.kind === "or") return { ...info, type };
  if (info.kind === "range") return { ...info, type };
  if (info.kind === "at")
    return {
      ...info,
      type,
      target: clonePattern(info.target),
      pattern: clonePattern(info.pattern),
    };
  if (info.kind === "typed")
    return {
      ...info,
      type,
      held: info.held.map((t) => typing.lower(t)),
      inner: typing.lower(info.inner),
      arg: clonePattern(info.arg),
    };
  if (info.kind === "template")
    return { ...info, type, holes: info.holes.map((h) => clonePattern(h)) };
  if (info.kind === "regex")
    return { ...info, type, holes: info.holes.map((h) => clonePattern(h)) };
  if (info.kind === "none") return { kind: "none", type };
  return { kind: "any", type };
}

// The value a literal pattern stands for, or null for `null`.
export function literalOf(e: Ref<Expr>): LiteralValue {
  if (e.kind === "int") return e.value;
  if (e.kind === "unary" && e.operand.kind === "int") return -e.operand.value;
  if (e.kind === "string") return e.value;
  if (e.kind === "bool") return e.value;
  if (e.kind === "null") return null;
  // A float pattern is never a case that can be listed, so no case is ever this value.
  const zero: f64 = 0;
  return zero / zero;
}

function valueTypeOf(
  types: Ref<SiteTable<Type>>,
  coercions: Ref<SiteTable<Type>>,
  rewrites: Ref<Rewrites>,
  e: Ref<Expr>,
): Type | undefined {
  const now = rewrites.rewritten(e);
  if (now !== undefined) return coercions.get(now) ?? types.get(now);
  return coercions.get(e) ?? types.get(e);
}

function widensAs(
  typing: Mut<Typing>,
  types: Ref<SiteTable<Type>>,
  coercions: Ref<SiteTable<Type>>,
  rewrites: Ref<Rewrites>,
  e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
): boolean {
  const fromRaw = valueTypeOf(types, coercions, rewrites, e.expr);
  const toRaw = types.get(e);
  if (fromRaw === undefined || toRaw === undefined) return false;
  const from = typing.lower(fromRaw);
  const to = typing.lower(toRaw);
  if (typing.kindOf(from) === "union" && from !== to && !typing.fits(from, to))
    return false;
  return !isNumeric(to) && to !== "bigint" && typing.kindOf(to) !== "pointer";
}

function indexesType(typing: Mut<Typing>, t: Type): boolean {
  const lowered = typing.lower(t);
  const held =
    typeof lowered !== "string" && typing.rec(lowered).kind === "ref"
      ? typing.lower(typing.rec(lowered as RefType).to)
      : lowered;
  const kind = typing.kindOf(held);
  return kind === "array" || kind === "fixed";
}

// Whether an expression makes a value of its own, which a match then owns, rather than reading
// one that lives somewhere, which a match borrows. Mirrors `Codegen.fresh` without `needsDrop`.
export function made(
  typing: Mut<Typing>,
  types: Ref<SiteTable<Type>>,
  coercions: Ref<SiteTable<Type>>,
  calls: Ref<SiteTable<InstanceId>>,
  copiesOut: Ref<NodeSet<Expr>>,
  computed: Ref<NodeSet<Expr>>,
  jsMembers: Ref<NodeSet<Expr>>,
  jsStatics: Ref<NodeMap<Expr, JsName>>,
  jsExports: Ref<NodeMap<Expr, JsName>>,
  rewrites: Ref<Rewrites>,
  eGiven: Expr,
): boolean {
  let e: Expr = eGiven;
  while (true) {
    const now = rewrites.rewritten(e);
    if (now !== undefined) e = now;
    const outerRaw = types.get(e);
    if (outerRaw === undefined) return false;
    const outerType = typing.lower(outerRaw);
    if (typing.kindOf(outerType) === "ref") return false;
    if (
      e.kind === "satisfies" ||
      e.kind === "unsafe" ||
      (e.kind === "as" && widensAs(typing, types, coercions, rewrites, e))
    ) {
      e = cloneExpr(e.expr);
      continue;
    }
    switch (e.kind) {
      case "call":
      case "new":
      case "object":
      case "arrow":
      case "comptime":
      case "template":
      case "conditional":
      case "array":
      case "match":
      case "pipe":
      case "yield":
        return true;
      case "unary":
        return e.op === "await" || outerType === "bigint";
      case "binary":
        return e.op === "+" || e.op === "??" || outerType === "bigint";
      case "member":
        return (
          calls.has(e) ||
          copiesOut.has(e) ||
          computed.has(e) ||
          jsMembers.has(e) ||
          jsStatics.has(e)
        );
      case "ident":
        return copiesOut.has(e) || jsExports.has(e);
      case "index": {
        const obj = valueTypeOf(types, coercions, rewrites, e.object);
        return obj !== undefined && !indexesType(typing, obj);
      }
      case "nonNull": {
        if (e.narrows !== undefined || redundantBang(e)) return false;
        const innerRaw = valueTypeOf(types, coercions, rewrites, e.expr);
        if (innerRaw === undefined || typing.lower(innerRaw) === "null")
          return false;
        e = cloneExpr(e.expr);
        continue;
      }
      default:
        return false;
    }
  }
}

// The names a pattern binds, in order.
export function bindings(
  p: Ref<Pattern>,
): Extract<Pattern, { kind: "ident" }>[] {
  switch (p.kind) {
    case "ident":
      return [{ ...p }];
    case "or":
      return bindings(p.patterns[0]!);
    case "variant":
      return p.args === undefined ? [] : p.args.flatMap((a) => bindings(a));
    case "object": {
      let found = p.props.flatMap((prop) => bindings(prop.value));
      if (p.rest !== undefined) found = found.concat(bindings(p.rest));
      return found;
    }
    case "array":
      return p.elements.flatMap((e): Extract<Pattern, { kind: "ident" }>[] =>
        e !== undefined ? bindings(e) : [],
      );
    case "template":
    case "regex":
      return p.holes.flatMap((h) => bindings(h));
    case "typed":
      return bindings(p.target);
    case "at":
      return [...bindings(p.target), ...bindings(p.pattern)];
    default:
      return [];
  }
}

// Where each hole of a template pattern starts and ends in `s`, in UTF-16 units, or undefined
// when `s` doesn't match. Codegen emits the same steps.
export function templateBounds(
  s: string,
  quasis: Ref<string[]>,
): [i64, i64][] | undefined {
  const first = quasis[0]!;
  if (!s.startsWith(first)) return undefined;
  const holes = quasis.length - 1;
  if (holes === 0) return s.length === first.length ? [] : undefined;
  let out: [i64, i64][] = [];
  let at: i64 = first.length as i64;
  for (let k: usize = 0; k < holes; k++) {
    const next = quasis[k + 1]!;
    if (k + 1 === holes) {
      const end: i64 = (s.length as i64) - (next.length as i64);
      if (!s.endsWith(next) || end < at) return undefined;
      out.push([at, end]);
    } else {
      const found = s.indexOf(next, at);
      if (found < 0) return undefined;
      out.push([at, found]);
      at = found + (next.length as i64);
    }
  }
  return out;
}

// The kinds of value a type has, for coverage: each literal, the empty value, each variant, or
// a whole open type, which only a catch-all covers. An Option is its empty value and `Some` of
// the rest.
type Case =
  | { kind: "literal"; type: LiteralType }
  | { kind: "none" }
  | { kind: "some"; inner: Type }
  | { kind: "variant"; variant: VariantType }
  | { kind: "object"; type: Shape }
  // The integers from `low` to `high`, between the ends of the ranges and literals a column
  // tests, so each is wholly inside or outside every one of them.
  | { kind: "range"; type: Integer; low: bigint; high: bigint }
  | { kind: "open"; type: Type };

function cases(typing: Mut<Typing>, t: Type): Case[] {
  if (t === "boolean")
    return [typing.literalType(true), typing.literalType(false)].map(
      (type): Case => ({ kind: "literal", type }),
    );
  const r = typeof t === "string" ? undefined : typing.rec(t);
  const members: Type[] = r?.kind === "union" ? r.members : [t];
  if (members.some((m) => m === "null") && members.length > 1)
    return [
      { kind: "none" },
      {
        kind: "some",
        inner: typing.unionType(members.filter((m) => m !== "null")),
      },
    ];
  let out: Case[] = [];
  for (const m of members) {
    if (m === "boolean") {
      out.push({ kind: "literal", type: typing.literalType(true) });
      out.push({ kind: "literal", type: typing.literalType(false) });
      continue;
    }
    if (m === "null") {
      out.push({ kind: "none" });
      continue;
    }
    if (typeof m === "string") {
      out.push({ kind: "open", type: m });
      continue;
    }
    const r = typing.rec(m);
    if (r.kind === "literal") {
      out.push({ kind: "literal", type: m as LiteralType });
      continue;
    }
    if (r.kind === "variant") {
      out.push({ kind: "variant", variant: m as VariantType });
      continue;
    }
    if (
      r.kind === "object" ||
      r.kind === "class" ||
      (r.kind === "param" &&
        (typing.kindOf(r.bound) === "object" ||
          typing.kindOf(r.bound) === "interface"))
    ) {
      out.push({ kind: "object", type: m as Shape });
      continue;
    }
    const boxed = r.kind === "recursive" ? typing.kindOf(r.of) : undefined;
    if (boxed === "object" || boxed === "class") {
      out.push({ kind: "object", type: m as Shape });
      continue;
    }
    out.push({ kind: "open", type: m });
  }
  return out;
}

// One row of patterns still to try, and the types of the values they meet.
type Row = Pattern[];

// A value no row covers, as it reads in a message, or undefined when every value is covered.
// This is the usefulness check Rust's compiler uses: the first column is split by the case each
// value of its type falls into, keeping the rows whose first pattern can match that case.
// `recorded` is the table rather than a callback reading it: each recursion handing on a closure
// of its own would make another instance of these functions, without end, under Fish.
export function uncovered(
  typing: Mut<Typing>,
  ids: Mut<Ids>,
  rows: Row[],
  types: Type[],
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
): string[] | undefined {
  if (types.length === 0) return rows.length === 0 ? [] : undefined;
  const type = types[0]!;
  const rest = types.slice(1);
  let expanded: Row[] = [];
  for (const row of rows) {
    const tail = row.slice(1);
    for (const p of alternatives(row[0]!, recorded))
      expanded.push([clonePattern(p), ...tail]);
  }
  const ranged =
    isInteger(type) &&
    expanded.some((row) => info(recorded, row[0]!).kind === "range");
  const all = ranged
    ? intervals(type as Integer, expanded, recorded)
    : cases(typing, type);
  // A member holding the union again splits into fields of the union, without end; where no row
  // takes the column apart, every value of it is covered alike, so it needs no split.
  if (
    expanded.every((row) => info(recorded, row[0]!).kind === "any") &&
    all.some(
      (c) => c.kind === "object" && typing.kindOf(c.type) === "recursive",
    )
  ) {
    const missing = uncovered(
      typing,
      ids,
      expanded.map((row) => row.slice(1)),
      rest,
      recorded,
    );
    return missing !== undefined ? ["_", ...missing] : undefined;
  }
  for (const c of all) {
    const fields = fieldTypes(typing, c);
    let kept: Row[] = [];
    for (const row of expanded) {
      const p = clonePattern(row[0]!);
      const tail = row.slice(1);
      const parts = specialize(typing, ids, p, c, fields.length, recorded);
      if (parts !== undefined) kept.push([...parts, ...tail]);
    }
    const missing = uncovered(
      typing,
      ids,
      kept,
      [...fields, ...rest],
      recorded,
    );
    if (missing !== undefined)
      return [
        render(typing, c, missing.slice(0, fields.length as i64)),
        ...missing.slice(fields.length as i64),
      ];
  }
  return undefined;
}

// An integer type's values cut at each end of the ranges and literals the first column tests.
function intervals(
  t: Integer,
  rows: Ref<Row[]>,
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
): Case[] {
  const [least, most] = range(t);
  let cuts: bigint[] = [least, most + 1n];
  const cut = (n: bigint) => {
    if (n > least && n <= most) cuts.push(n);
  };
  for (const row of rows) {
    const found = info(recorded, row[0]!);
    if (found.kind === "range" && found.member === t) {
      cut(found.low);
      cut(found.high + 1n);
    }
    if (
      found.kind === "literal" &&
      typeof found.value === "bigint" &&
      found.member === undefined
    ) {
      cut(found.value);
      cut(found.value + 1n);
    }
  }
  cuts.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  let out: Case[] = [];
  for (let i: usize = 0; i + 1 < cuts.length; i++) {
    if (cuts[i]! < cuts[i + 1]!)
      out.push({
        kind: "range",
        type: t,
        low: cuts[i]!,
        high: cuts[i + 1]! - 1n,
      });
  }
  return out;
}

// Whether `row` can match at least one value of `types` that none of the earlier `rows` match.
export function useful(
  typing: Mut<Typing>,
  ids: Mut<Ids>,
  rows: Ref<Row[]>,
  row: Ref<Row>,
  types: Ref<Type[]>,
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
): boolean {
  if (types.length === 0) return rows.length === 0;
  const type = types[0]!;
  const rest = types.slice(1);
  const qTail = row.slice(1);
  const qAlts = alternatives(row[0]!, recorded);
  if (qAlts.length > 1) {
    for (const alt of qAlts) {
      if (
        useful(
          typing,
          ids,
          rows,
          [clonePattern(alt), ...qTail.map((x) => clonePattern(x))],
          types,
          recorded,
        )
      )
        return true;
    }
    return false;
  }
  const q = clonePattern(qAlts[0]!);
  let expanded: Row[] = [];
  for (const r of rows) {
    const tail = r.slice(1);
    for (const p of alternatives(r[0]!, recorded))
      expanded.push([clonePattern(p), ...tail]);
  }
  if (expanded.length === 0) return true;
  let withQ: Row[] = expanded.map((r) => r.map((p) => clonePattern(p)));
  withQ.push([clonePattern(q)]);
  let all: Case[] = [];
  for (const c of cases(typing, type)) {
    if (c.kind === "open" && isInteger(c.type)) {
      const ct = c.type as Integer;
      const splitInt = withQ.some((r) => {
        const f = info(recorded, r[0]!);
        return (
          (f.kind === "range" && f.member === ct) ||
          (f.kind === "literal" &&
            typeof f.value === "bigint" &&
            f.member === undefined)
        );
      });
      if (splitInt) {
        for (const iv of intervals(ct, withQ, recorded)) all.push(iv.clone());
        continue;
      }
    }
    all.push(c.clone());
  }
  if (
    info(recorded, q).kind === "any" &&
    expanded.every((r) => info(recorded, r[0]!).kind === "any") &&
    all.some(
      (c) => c.kind === "object" && typing.kindOf(c.type) === "recursive",
    )
  )
    return useful(
      typing,
      ids,
      expanded.map((r) => r.slice(1)),
      qTail,
      rest,
      recorded,
    );
  const qf = info(recorded, q);
  for (const c of all) {
    if (c.kind !== "open") {
      const fields = fieldTypes(typing, c);
      const qParts = specialize(
        typing,
        ids,
        clonePattern(q),
        c,
        fields.length,
        recorded,
      );
      if (qParts === undefined) continue;
      let kept: Row[] = [];
      for (const r of expanded) {
        const parts = specialize(
          typing,
          ids,
          clonePattern(r[0]!),
          c,
          fields.length,
          recorded,
        );
        if (parts !== undefined) kept.push([...parts, ...r.slice(1)]);
      }
      if (
        useful(
          typing,
          ids,
          kept,
          [...qParts, ...qTail.map((x) => clonePattern(x))],
          [...fields, ...rest],
          recorded,
        )
      )
        return true;
      continue;
    }
    if (
      qf.kind === "any" ||
      (qf.kind === "typed" && typedCovers(typing, qf.held, c))
    ) {
      let kept: Row[] = [];
      for (const r of expanded)
        if (
          specialize(typing, ids, clonePattern(r[0]!), c, 0, recorded) !==
          undefined
        )
          kept.push(r.slice(1));
      if (useful(typing, ids, kept, qTail, rest, recorded)) return true;
      continue;
    }
    if (qf.kind === "literal") {
      const matchesOpen =
        qf.member === undefined &&
        ((typeof qf.value === "string" && c.type === "string") ||
          (typeof qf.value === "number" &&
            (c.type === "f32" || c.type === "f64")) ||
          (typeof qf.value === "bigint" &&
            (isInteger(c.type) || c.type === "bigint")));
      if (!matchesOpen) continue;
      let kept: Row[] = [];
      for (const r of expanded) {
        const rf = info(recorded, r[0]!);
        if (
          rf.kind === "any" ||
          (rf.kind === "typed" && typedCovers(typing, rf.held, c)) ||
          (rf.kind === "literal" &&
            rf.member === undefined &&
            rf.value === qf.value)
        )
          kept.push(r.slice(1));
      }
      if (useful(typing, ids, kept, qTail, rest, recorded)) return true;
      continue;
    }
    if (qf.kind === "range") {
      if (c.type !== "string" || qf.member !== "string") continue;
      let kept: Row[] = [];
      for (const r of expanded) {
        const rf = info(recorded, r[0]!);
        if (
          rf.kind === "any" ||
          (rf.kind === "typed" && typedCovers(typing, rf.held, c)) ||
          (rf.kind === "range" &&
            rf.member === "string" &&
            rf.low <= qf.low &&
            qf.high <= rf.high)
        )
          kept.push(r.slice(1));
      }
      if (useful(typing, ids, kept, qTail, rest, recorded)) return true;
      continue;
    }
    if (qf.kind === "array") {
      if (typing.kindOf(c.type) !== "array") continue;
      const n = qf.items.length;
      const start = q.start;
      const end = q.end;
      let kept: Row[] = [];
      for (const r of expanded) {
        const rf = info(recorded, r[0]!);
        if (
          rf.kind === "any" ||
          (rf.kind === "typed" && typedCovers(typing, rf.held, c))
        ) {
          const wild: Pattern[] = Array.from({ length: n }, (): Pattern => ({
            id: nextId(ids),
            kind: "wildcard",
            start,
            end,
          }));
          kept.push([...wild, ...r.slice(1)]);
        } else if (rf.kind === "array" && rf.items.length === n) {
          kept.push([...rf.items.map((x) => clonePattern(x)), ...r.slice(1)]);
        }
      }
      const elemTypes = Array.from({ length: n }, () => qf.element);
      if (
        useful(
          typing,
          ids,
          kept,
          [
            ...qf.items.map((x) => clonePattern(x)),
            ...qTail.map((x) => clonePattern(x)),
          ],
          [...elemTypes, ...rest],
          recorded,
        )
      )
        return true;
      continue;
    }
    if (qf.kind === "template" || qf.kind === "regex") {
      if (c.type !== "string") continue;
      let kept: Row[] = [];
      for (const r of expanded) {
        const rf = info(recorded, r[0]!);
        if (
          rf.kind === "any" ||
          (rf.kind === "typed" && typedCovers(typing, rf.held, c))
        )
          kept.push(r.slice(1));
      }
      if (useful(typing, ids, kept, qTail, rest, recorded)) return true;
    }
  }
  return false;
}

// What checking recorded for `p`; the wildcards made while splitting columns were never checked,
// and match anything.
function info(
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
  p: Ref<Pattern>,
): PatternInfo {
  const found = recorded.get(p);
  return found !== undefined ? found : { kind: "any", type: "void" };
}

function alternatives(
  p: Ref<Pattern>,
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
): Pattern[] {
  const found = info(recorded, p);
  if (found.kind === "at") return alternatives(found.pattern, recorded);
  if (found.kind !== "or") return [clonePattern(p)];
  let out: Pattern[] = [];
  for (const a of found.alternatives)
    for (const alt of alternatives(a, recorded)) out.push(clonePattern(alt));
  return out;
}

function fieldTypes(typing: Ref<Typing>, c: Ref<Case>): Type[] {
  if (c.kind === "variant")
    return typing.rec(c.variant).fields.map((f) => f.type);
  if (c.kind === "object")
    return objectFields(typing, c.type).map((f) => f.type);
  if (c.kind === "some") return [c.inner];
  return [];
}

// The patterns for a case's fields when `p` can match a value of that case, or undefined.
function specialize(
  typing: Ref<Typing>,
  ids: Mut<Ids>,
  p: Pattern,
  c: Ref<Case>,
  arity: usize,
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
): Pattern[] | undefined {
  const found = info(recorded, p);
  const start = p.start;
  const end = p.end;
  const wild: Pattern[] = Array.from({ length: arity }, (): Pattern => ({
    id: nextId(ids),
    kind: "wildcard",
    start,
    end,
  }));
  // On an Option, a pattern for a value is a pattern for what `Some` holds.
  if (
    c.kind === "some" &&
    found.kind !== "some" &&
    found.kind !== "none" &&
    found.kind !== "any"
  )
    return [p];
  switch (found.kind) {
    case "any":
      return wild;
    case "literal":
      if (c.kind === "range")
        return found.member === undefined &&
          c.low === c.high &&
          c.low === found.value
          ? []
          : undefined;
      return c.kind === "literal" &&
        ((found.member !== undefined && c.type === found.member) ||
          typing.rec(c.type).value === found.value)
        ? []
        : undefined;
    case "range":
      return c.kind === "range" &&
        found.member === c.type &&
        found.low <= c.low &&
        c.high <= found.high
        ? []
        : undefined;
    case "typed":
      return typedCovers(typing, found.held, c) ? wild : undefined;
    case "none":
      return c.kind === "none" ? [] : undefined;
    case "some":
      return c.kind === "some" ? [found.arg] : undefined;
    case "variant":
      return c.kind === "variant" && c.variant === found.variant
        ? found.args
        : undefined;
    case "object": {
      // A field the pattern leaves out matches anything.
      if (c.kind !== "object" || !found.shapes.some((s) => s === c.type))
        return undefined;
      return objectFields(typing, c.type).map((f): Pattern => {
        const pair = found.fields.find(([k]) => k === f.name);
        return pair !== undefined
          ? pair[1]
          : { id: nextId(ids), kind: "wildcard", start, end };
      });
    }
    default:
      return undefined;
  }
}

// Whether a type pattern's members take in every value of a case.
function typedCovers(
  typing: Ref<Typing>,
  held: Ref<Type[]>,
  c: Ref<Case>,
): boolean {
  switch (c.kind) {
    case "literal": {
      const r = typing.rec(c.type);
      if (
        held.includes(c.type) ||
        (r.owner?.of !== undefined && held.includes(r.owner!.of!))
      )
        return true;
      return (
        (typeof r.value === "boolean" && held.includes("boolean")) ||
        (typeof r.value === "string" && held.includes("string"))
      );
    }
    case "none":
      return held.includes("null");
    case "variant":
      return held.includes(c.variant);
    case "object":
      return held.includes(c.type);
    case "open":
      return held.includes(c.type);
    case "range":
      return held.includes(c.type);
    default:
      return false;
  }
}

// The fields an object pattern can test: an object's, or an instance's public ones, its bases'
// included.
export function objectFields(typing: Ref<Typing>, t: Shape): Field[] {
  const r = typing.rec(t);
  if (r.kind === "recursive")
    return typing.kindOf(r.of) === "object" || typing.kindOf(r.of) === "class"
      ? objectFields(typing, r.of as Shape)
      : [];
  if (r.kind === "param" || r.kind === "object") return typing.fieldsOf(t);
  const baseFields: Field[] =
    r.base !== undefined ? objectFields(typing, r.base) : [];
  return [...baseFields, ...r.fields].filter(
    (f) => (f.access ?? "public") === "public",
  );
}

function render(typing: Mut<Typing>, c: Ref<Case>, fields: string[]): string {
  switch (c.kind) {
    case "literal":
      return typing.show(c.type);
    case "none":
      return "null";
    case "range":
      return c.low === c.high ? `${c.low}` : `${c.low}..=${c.high}`;
    case "some":
      return fields[0]!;
    case "variant":
      return fields.length > 0
        ? `${typing.rec(c.variant).name}(${fields.join(", ")})`
        : typing.rec(c.variant).name;
    case "object": {
      // A tuple reads as its elements in order, its fields' names being their positions.
      if (typing.isTuple(c.type)) {
        const own = objectFields(typing, c.type);
        let shown: string[] = [];
        for (let k: usize = 0; k < own.length; k++)
          shown.push(
            fields[own.findIndex((f) => f.name === String(k)) as usize]!,
          );
        return shown.every((s) => s === "_") ? "_" : `[${shown.join(", ")}]`;
      }
      // A field left out of an object pattern matches anything, so only the telling ones show.
      const shown = objectFields(typing, c.type).flatMap((f, i): string[] =>
        fields[i as usize] === "_" ? [] : [`${f.name}: ${fields[i as usize]}`],
      );
      // An instance is named by its class, as a class pattern names it.
      const r = typing.rec(c.type);
      if (r.kind === "class")
        return shown.length > 0
          ? `${r.name}({ ${shown.join(", ")} })`
          : `${r.name}()`;
      return shown.length > 0 ? `{ ${shown.join(", ")} }` : "_";
    }
    default:
      return "_";
  }
}

// The error for a value no arm covers, naming the case to add, or the catch-all.
export function missing(
  typing: Mut<Typing>,
  example: string,
  type: Type,
  start: usize,
  end: usize,
): CompileError {
  if (example === "_")
    return catalogued(
      "E0607",
      "match.uncoveredType",
      [typing.show(type)],
      start,
      end,
    );
  return catalogued("E0607", "match.uncovered", [example], start, end);
}

const MAX_MISSING_ARMS: usize = 64;

const RESERVED_BINDINGS = new Set<string>([
  "as",
  "async",
  "await",
  "break",
  "case",
  "catch",
  "class",
  "const",
  "continue",
  "debugger",
  "default",
  "delete",
  "do",
  "else",
  "enum",
  "export",
  "extends",
  "false",
  "finally",
  "for",
  "function",
  "if",
  "import",
  "in",
  "instanceof",
  "interface",
  "let",
  "match",
  "new",
  "null",
  "of",
  "return",
  "super",
  "switch",
  "this",
  "throw",
  "true",
  "try",
  "type",
  "typeof",
  "undefined",
  "var",
  "void",
  "while",
  "with",
  "yield",
  "Some",
  "None",
  "todo",
]);

function isValidIdent(name: string): boolean {
  return (
    /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) && !RESERVED_BINDINGS.has(name)
  );
}

function cleanSourceName(name: string): string {
  return name.replace(/-fsh\d+$/, "").replace(/@m?\d+$/, "");
}

function freshBinding(base: string, used: Mut<Set<string>>): string {
  let stem = isValidIdent(base) ? base : "v";
  if (!used.has(stem)) {
    used.add(stem);
    return stem;
  }
  for (let n: usize = 1; ; n++) {
    const candidate = `${stem}${n}`;
    if (!used.has(candidate)) {
      used.add(candidate);
      return candidate;
    }
  }
}

function copyNameSet(src: Ref<Set<string>>): Set<string> {
  let out = new Set<string>();
  for (const s of src) out.add(s);
  return out;
}

function renderLiteralPattern(
  typing: Mut<Typing>,
  lit: LiteralType,
  all: Ref<Case[]>,
  inScope: Ref<Set<string>>,
  qualifyEnums: boolean,
): string {
  const r = typing.rec(lit);
  if (r.owner !== undefined) {
    const enumName = cleanSourceName(r.owner!.enum);
    const member = r.owner!.member;
    let memberCount: usize = 0;
    for (const c of all) {
      if (c.kind === "literal") {
        const cr = typing.rec(c.type);
        if (cr.owner?.member === member) memberCount++;
      }
    }
    const unambiguous = memberCount <= 1;
    if (
      !qualifyEnums &&
      unambiguous &&
      !inScope.has(enumName) &&
      isValidIdent(member)
    )
      return member;
    if (isValidIdent(enumName)) return `${enumName}.${member}`;
    return member;
  }
  return typing.show(lit);
}

function variantHead(
  typing: Ref<Typing>,
  variant: VariantType,
  all: Ref<Case[]>,
  qualifyVariants: boolean,
): string {
  const r = typing.rec(variant);
  let memberCount: usize = 0;
  for (const c of all) {
    if (c.kind === "variant" && typing.rec(c.variant).member === r.member)
      memberCount++;
  }
  const enumName = cleanSourceName(r.enum);
  if (
    (memberCount > 1 || qualifyVariants) &&
    r.enum === enumName &&
    isValidIdent(enumName)
  )
    return `${enumName}.${r.member}`;
  return r.member;
}

function writableTypeName(typing: Mut<Typing>, t: Type): string | undefined {
  if (t === "f64") return "number";
  if (
    t === "string" ||
    t === "i8" ||
    t === "i16" ||
    t === "i32" ||
    t === "i64" ||
    t === "u8" ||
    t === "u16" ||
    t === "u32" ||
    t === "u64" ||
    t === "isize" ||
    t === "usize" ||
    t === "f32" ||
    t === "bigint"
  )
    return t;
  if (typeof t === "string") return undefined;
  const r = typing.rec(t);
  if (r.kind === "array" && r.typed !== undefined) return r.typed!;
  if (r.kind === "array") {
    const elem = writableTypeName(typing, r.element);
    if (elem !== undefined) return `${elem}[]`;
  }
  return undefined;
}

function renderObjectField(
  typing: Mut<Typing>,
  f: Ref<Field>,
  sub: string | undefined,
  armUsed: Mut<Set<string>>,
  inScope: Ref<Set<string>>,
  qualifyEnums: boolean,
): string {
  const key = /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(f.name)
    ? f.name
    : JSON.stringify(f.name);
  if (typeof f.type !== "string" && typing.rec(f.type).kind === "literal") {
    const lit = renderLiteralPattern(
      typing,
      f.type as LiteralType,
      [],
      inScope,
      qualifyEnums,
    );
    return `${key}: ${lit}`;
  }
  if (f.type === "null") return `${key}: null`;
  if (sub !== undefined && sub !== "_") return `${key}: ${sub}`;
  const binding = freshBinding(f.name, armUsed);
  if (key === f.name && binding === f.name) return f.name;
  return `${key}: ${binding}`;
}

function renderWholeCase(
  typing: Mut<Typing>,
  c: Ref<Case>,
  all: Ref<Case[]>,
  armUsed: Mut<Set<string>>,
  inScope: Ref<Set<string>>,
  qualifyVariants: boolean,
  qualifyEnums: boolean,
  useNone: boolean,
): string {
  switch (c.kind) {
    case "literal":
      return renderLiteralPattern(typing, c.type, all, inScope, qualifyEnums);
    case "none":
      return useNone ? "None" : "null";
    case "some":
      return `Some(${freshBinding("value", armUsed)})`;
    case "variant": {
      const head = variantHead(typing, c.variant, all, qualifyVariants);
      const fields = typing.rec(c.variant).fields;
      if (fields.length === 0) return head;
      let args: string[] = [];
      for (let i: usize = 0; i < fields.length; i++) {
        const stem = fields.length === 1 ? "v" : `v${i}`;
        args.push(freshBinding(stem, armUsed));
      }
      return `${head}(${args.join(", ")})`;
    }
    case "object": {
      if (typing.isTuple(c.type)) {
        const own = objectFields(typing, c.type);
        let elems: string[] = [];
        for (let k: usize = 0; k < own.length; k++) {
          const idx = own.findIndex((f) => f.name === String(k));
          const ft: Type | undefined =
            idx >= 0 ? own[idx as usize]!.type : undefined;
          if (
            ft !== undefined &&
            typeof ft !== "string" &&
            typing.rec(ft).kind === "literal"
          ) {
            elems.push(
              renderLiteralPattern(
                typing,
                ft as LiteralType,
                [],
                inScope,
                qualifyEnums,
              ),
            );
          } else {
            elems.push(freshBinding(`v${k}`, armUsed));
          }
        }
        return `[${elems.join(", ")}]`;
      }
      const own = objectFields(typing, c.type);
      const r0 = typing.rec(c.type);
      const r =
        r0.kind === "recursive" && typeof r0.of !== "string"
          ? typing.rec(r0.of)
          : r0;
      let litParts: string[] = [];
      let bindParts: string[] = [];
      for (const f of own) {
        const rendered = renderObjectField(
          typing,
          f,
          undefined,
          armUsed,
          inScope,
          qualifyEnums,
        );
        if (
          (typeof f.type !== "string" && typing.rec(f.type).kind === "literal") ||
          f.type === "null"
        )
          litParts.push(rendered);
        else bindParts.push(rendered);
      }
      const parts = [...litParts, ...bindParts];
      if (r.kind === "class") {
        const clsName =
          r.generic !== undefined ? r.generic!.name : cleanSourceName(r.name);
        return parts.length > 0
          ? `${clsName}({ ${parts.join(", ")} })`
          : `${clsName}()`;
      }
      return parts.length > 0 ? `{ ${parts.join(", ")} }` : "{}";
    }
    case "range": {
      const [least, most] = range(c.type);
      if (c.low < -9223372036854775807n) return "_";
      if (c.low === c.high) return `${c.low}`;
      const wide =
        c.type === "i64" ||
        c.type === "u64" ||
        c.type === "isize" ||
        c.type === "usize";
      if (wide && (c.low === least || c.high === most)) return "_";
      return `${c.low}..=${c.high}`;
    }
    case "open": {
      if (all.length <= 1) return "_";
      const typeName = writableTypeName(typing, c.type);
      if (typeName === undefined) return "_";
      return `${freshBinding("v", armUsed)}: ${typeName}`;
    }
    default:
      return "_";
  }
}

function renderPartialCase(
  typing: Mut<Typing>,
  c: Ref<Case>,
  subFields: Ref<string[]>,
  all: Ref<Case[]>,
  armUsed: Mut<Set<string>>,
  inScope: Ref<Set<string>>,
  qualifyVariants: boolean,
  qualifyEnums: boolean,
  useNone: boolean,
): string {
  switch (c.kind) {
    case "some": {
      const inner = subFields[0]!;
      if (inner === "_") return `Some(${freshBinding("value", armUsed)})`;
      return useNone ? `Some(${inner})` : inner;
    }
    case "variant": {
      const head = variantHead(typing, c.variant, all, qualifyVariants);
      if (subFields.length === 0) return head;
      let args: string[] = [];
      for (let i: usize = 0; i < subFields.length; i++) {
        const s = subFields[i]!;
        if (s === "_") {
          const stem = subFields.length === 1 ? "v" : `v${i}`;
          args.push(freshBinding(stem, armUsed));
        } else {
          args.push(s);
        }
      }
      return `${head}(${args.join(", ")})`;
    }
    case "object": {
      const own = objectFields(typing, c.type);
      if (typing.isTuple(c.type)) {
        let elems: string[] = [];
        for (let k: usize = 0; k < own.length; k++) {
          const idx = own.findIndex((f) => f.name === String(k));
          const s = idx >= 0 ? subFields[idx as usize]! : "_";
          elems.push(s === "_" ? freshBinding(`v${k}`, armUsed) : s);
        }
        return `[${elems.join(", ")}]`;
      }
      const r0 = typing.rec(c.type);
      const r =
        r0.kind === "recursive" && typeof r0.of !== "string"
          ? typing.rec(r0.of)
          : r0;
      let litParts: string[] = [];
      let bindParts: string[] = [];
      for (let i: usize = 0; i < own.length; i++) {
        const f: Ref<Field> = own[i]!;
        const rendered = renderObjectField(
          typing,
          f,
          subFields[i]!,
          armUsed,
          inScope,
          qualifyEnums,
        );
        if (
          (typeof f.type !== "string" && typing.rec(f.type).kind === "literal") ||
          f.type === "null"
        )
          litParts.push(rendered);
        else bindParts.push(rendered);
      }
      const parts = [...litParts, ...bindParts];
      if (r.kind === "class") {
        const clsName =
          r.generic !== undefined ? r.generic!.name : cleanSourceName(r.name);
        return parts.length > 0
          ? `${clsName}({ ${parts.join(", ")} })`
          : `${clsName}()`;
      }
      return parts.length > 0 ? `{ ${parts.join(", ")} }` : "{}";
    }
    default:
      return renderWholeCase(
        typing,
        c,
        all,
        armUsed,
        inScope,
        qualifyVariants,
        qualifyEnums,
        useNone,
      );
  }
}

type MissingRow = { pats: string[]; used: Set<string> };

function collectMissing(
  typing: Mut<Typing>,
  ids: Mut<Ids>,
  rows: Row[],
  types: Type[],
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
  baseUsed: Ref<Set<string>>,
  inScope: Ref<Set<string>>,
  qualifyVariants: boolean,
  qualifyEnums: boolean,
  useNone: boolean,
  limit: usize,
): MissingRow[] {
  if (types.length === 0) {
    if (rows.length === 0) return [{ pats: [], used: copyNameSet(baseUsed) }];
    return [];
  }
  const type = types[0]!;
  const rest = types.slice(1);
  let expanded: Row[] = [];
  for (const row of rows) {
    const tail = row.slice(1);
    for (const p of alternatives(row[0]!, recorded))
      expanded.push([clonePattern(p), ...tail]);
  }
  const ranged =
    isInteger(type) &&
    expanded.some((row) => info(recorded, row[0]!).kind === "range");
  const all = ranged
    ? intervals(type as Integer, expanded, recorded)
    : cases(typing, type);
  if (
    expanded.every((row) => info(recorded, row[0]!).kind === "any") &&
    all.some(
      (c) => c.kind === "object" && typing.kindOf(c.type) === "recursive",
    )
  ) {
    const tails = collectMissing(
      typing,
      ids,
      expanded.map((row) => row.slice(1)),
      rest,
      recorded,
      baseUsed,
      inScope,
      qualifyVariants,
      qualifyEnums,
      useNone,
      limit,
    );
    return tails.map(
      (t): MissingRow => ({ pats: ["_", ...t.pats], used: copyNameSet(t.used) }),
    );
  }
  let out: MissingRow[] = [];
  for (const c of all) {
    if (out.length >= limit) break;
    const fields = fieldTypes(typing, c);
    let kept: Row[] = [];
    for (const row of expanded) {
      const p = clonePattern(row[0]!);
      const tail = row.slice(1);
      const parts = specialize(typing, ids, p, c, fields.length, recorded);
      if (parts !== undefined) kept.push([...parts, ...tail]);
    }
    if (kept.length === 0) {
      let armUsed = copyNameSet(baseUsed);
      const pat = renderWholeCase(
        typing,
        c,
        all,
        armUsed,
        inScope,
        qualifyVariants,
        qualifyEnums,
        useNone,
      );
      let rowOut: string[] = [pat];
      for (let k: usize = 0; k < rest.length; k++) rowOut.push("_");
      out.push({ pats: rowOut, used: armUsed });
      continue;
    }
    const subLimit = limit - out.length;
    const subs = collectMissing(
      typing,
      ids,
      kept,
      [...fields, ...rest],
      recorded,
      baseUsed,
      inScope,
      qualifyVariants,
      qualifyEnums,
      useNone,
      subLimit,
    );
    for (const sub of subs) {
      if (out.length >= limit) break;
      let armUsed = copyNameSet(sub.used);
      const head = renderPartialCase(
        typing,
        c,
        sub.pats.slice(0, fields.length as i64),
        all,
        armUsed,
        inScope,
        qualifyVariants,
        qualifyEnums,
        useNone,
      );
      out.push({
        pats: [head, ...sub.pats.slice(fields.length as i64)],
        used: armUsed,
      });
    }
  }
  return out;
}

export type MatchArmStyle = { qualifyVariants: boolean; useNone: boolean };

// Infers existing arms' style for qualified variants and None vs null.
export function matchArmStyle(existingArms: Ref<MatchArm[]>): MatchArmStyle {
  let qualifyVariants = false;
  let sawNull = false;
  let sawSomeOrNone = false;
  for (const arm of existingArms) {
    const p: Ref<Pattern> = arm.pattern;
    if (p.kind === "variant") {
      if (p.name === "Some") sawSomeOrNone = true;
      else if (p.name.includes(".")) qualifyVariants = true;
    } else if (p.kind === "ident") {
      if (p.name === "None") sawSomeOrNone = true;
    } else if (p.kind === "literal" && p.value.kind === "null") {
      sawNull = true;
    }
  }
  return { qualifyVariants, useNone: sawSomeOrNone || !sawNull };
}

// Every pattern a non-exhaustive `match` leaves out, each binding what its case holds.
export function missingPatterns(
  typing: Mut<Typing>,
  ids: Mut<Ids>,
  rows: Row[],
  subject: Type,
  recorded: Ref<NodeMap<Pattern, PatternInfo>>,
  inScopeNames: Ref<string[]>,
  style: Ref<MatchArmStyle>,
): string[] {
  let inScope = new Set<string>();
  let baseUsed = new Set<string>();
  for (const name of inScopeNames) {
    inScope.add(name);
    baseUsed.add(name);
  }
  // Avoid binding names that match unit variants or C-like enum members of `subject`.
  for (const c of cases(typing, subject)) {
    if (c.kind === "variant" && typing.rec(c.variant).fields.length === 0)
      baseUsed.add(typing.rec(c.variant).member);
    if (c.kind === "literal") {
      const r = typing.rec(c.type);
      if (r.owner !== undefined) baseUsed.add(r.owner!.member);
    }
  }
  const raw = collectMissing(
    typing,
    ids,
    rows,
    [subject],
    recorded,
    baseUsed,
    inScope,
    style.qualifyVariants,
    true,
    style.useNone,
    MAX_MISSING_ARMS + 1,
  );
  let out: string[] = [];
  let seen = new Set<string>();
  const overflowed = raw.length > MAX_MISSING_ARMS;
  const take = overflowed ? MAX_MISSING_ARMS : raw.length;
  for (let i: usize = 0; i < take; i++) {
    const pat = raw[i]!.pats[0]!;
    if (pat === "_") {
      if (!seen.has("_")) {
        seen.add("_");
        out.push("_");
      }
      break;
    }
    if (!seen.has(pat)) {
      seen.add(pat);
      out.push(pat);
    }
  }
  if (overflowed && !seen.has("_")) out.push("_");
  return out;
}

function lineIndentAt(src: string, offset: usize): string {
  let lineStart: usize = offset;
  while (lineStart > 0 && src.charAt((lineStart - 1) as i64) !== "\n")
    lineStart--;
  let i: usize = lineStart;
  while (
    i < offset &&
    (src.charAt(i as i64) === " " || src.charAt(i as i64) === "\t")
  )
    i++;
  return src.slice(lineStart as i64, i as i64);
}

function isOwnLine(src: string, offset: usize): boolean {
  let i: usize = offset;
  while (i > 0 && src.charAt((i - 1) as i64) !== "\n") {
    const ch = src.charAt((i - 1) as i64);
    if (ch !== " " && ch !== "\t") return false;
    i--;
  }
  return true;
}

function detectIndentUnit(src: string): string {
  let i: usize = 0;
  while (i < src.length) {
    let end = src.indexOf("\n", i as i64);
    const lineEnd: usize = end < 0 ? src.length : (end as usize);
    let ws: usize = i;
    while (
      ws < lineEnd &&
      (src.charAt(ws as i64) === " " || src.charAt(ws as i64) === "\t")
    )
      ws++;
    if (ws > i && ws < lineEnd) {
      const ch = src.charAt(ws as i64);
      if (ch !== "\r" && ch !== "/" && ch !== "*") {
        const leading = src.slice(i as i64, ws as i64);
        if (leading.startsWith("\t")) return "\t";
        if (leading.length === 4 || leading.length === 2) return leading;
      }
    }
    i = lineEnd + 1;
  }
  return "  ";
}

function findOpenBrace(src: string, from: usize, limit: usize): usize | undefined {
  for (let i: usize = from; i < limit; i++) {
    const ch = src.charAt(i as i64);
    if (ch === "{") return i;
    if (ch === "/" && i + 1 < limit && src.charAt((i + 1) as i64) === "/") {
      while (i < limit && src.charAt(i as i64) !== "\n") i++;
    } else if (
      ch === "/" &&
      i + 1 < limit &&
      src.charAt((i + 1) as i64) === "*"
    ) {
      i += 2;
      while (
        i + 1 < limit &&
        !(src.charAt(i as i64) === "*" && src.charAt((i + 1) as i64) === "/")
      )
        i++;
      i++;
    }
  }
  return undefined;
}

function isOnlyWhitespace(text: string): boolean {
  for (let i: usize = 0; i < text.length; i++) {
    const ch = text.charAt(i as i64);
    if (ch !== " " && ch !== "\t" && ch !== "\r" && ch !== "\n") return false;
  }
  return true;
}

// Builds a Fix inserting a `case P => todo(),` arm for each missing pattern into `e`, matching
// the file's indentation and line endings. Returns undefined when the match is outside user source.
export function matchArmsFix(
  src: string,
  base: usize,
  e: Ref<Extract<Expr, { kind: "match" }>>,
  patterns: Ref<string[]>,
): Fix | undefined {
  if (patterns.length === 0) return undefined;
  if (e.start >= MADE_BASE || e.end >= MADE_BASE || e.start < base)
    return undefined;
  const localStart: usize = e.start - base;
  const localEnd: usize = e.end - base;
  if (localEnd === 0 || localEnd > src.length || localStart >= localEnd)
    return undefined;
  const braceClose: usize = localEnd - 1;
  if (src.charAt(braceClose as i64) !== "}") return undefined;
  const subjectEnd: usize =
    e.subject.end >= base ? e.subject.end - base : localStart;
  const braceOpen = findOpenBrace(src, subjectEnd, braceClose);
  if (braceOpen === undefined) return undefined;

  const eol = src.includes("\r\n") ? "\r\n" : "\n";
  const baseIndent = lineIndentAt(src, localStart);
  let armIndent = baseIndent + detectIndentUnit(src);
  if (e.arms.length > 0) {
    const lastArmStart: usize = e.arms[e.arms.length - 1]!.start - base;
    if (lastArmStart < localEnd && isOwnLine(src, lastArmStart))
      armIndent = lineIndentAt(src, lastArmStart);
  }
  let lines: string[] = [];
  for (const pat of patterns) lines.push(`${armIndent}case ${pat} => todo(),`);
  const inserted = lines.join(eol);

  const inside = src.slice((braceOpen! + 1) as i64, braceClose as i64);
  const multiLine = inside.includes("\n");

  let edit: TextEdit;
  if (e.arms.length === 0) {
    if (isOnlyWhitespace(inside)) {
      edit = {
        start: base + braceOpen! + 1,
        end: base + braceClose,
        text: `${eol}${inserted}${eol}${baseIndent}`,
      };
    } else {
      // Preserve comments inside an empty match body.
      let cut: usize = braceClose;
      while (
        cut > braceOpen! + 1 &&
        (src.charAt((cut - 1) as i64) === " " ||
          src.charAt((cut - 1) as i64) === "\t")
      )
        cut--;
      const needLead =
        cut > braceOpen! + 1 && src.charAt((cut - 1) as i64) !== "\n";
      edit = {
        start: base + cut,
        end: base + braceClose,
        text: `${needLead ? eol : ""}${inserted}${eol}${baseIndent}`,
      };
    }
  } else if (!multiLine) {
    // Expand a single-line match cleanly onto one arm per line.
    const existingText = inside.trim();
    const withComma = existingText.endsWith(",")
      ? existingText
      : `${existingText},`;
    edit = {
      start: base + braceOpen! + 1,
      end: base + braceClose,
      text: `${eol}${armIndent}${withComma}${eol}${inserted}${eol}${baseIndent}`,
    };
  } else {
    const lastArmEnd: usize = e.arms[e.arms.length - 1]!.end - base;
    if (lastArmEnd > braceClose) return undefined;
    let afterEnd: usize = lastArmEnd;
    while (
      afterEnd < braceClose &&
      (src.charAt(afterEnd as i64) === " " ||
        src.charAt(afterEnd as i64) === "\t")
    )
      afterEnd++;
    const hasComma =
      afterEnd < braceClose && src.charAt(afterEnd as i64) === ",";
    const afterComma: usize = hasComma ? afterEnd + 1 : lastArmEnd;
    const tail = src.slice(afterComma as i64, braceClose as i64);
    if (isOnlyWhitespace(tail)) {
      edit = {
        start: base + afterComma,
        end: base + braceClose,
        text: `${hasComma ? "" : ","}${eol}${inserted}${eol}${baseIndent}`,
      };
    } else {
      // Preserve trailing comments after the last arm.
      let cut: usize = braceClose;
      while (
        cut > afterComma &&
        (src.charAt((cut - 1) as i64) === " " ||
          src.charAt((cut - 1) as i64) === "\t")
      )
        cut--;
      const preserved = src.slice(afterComma as i64, cut as i64);
      const needLead = !preserved.endsWith("\n");
      edit = {
        start: base + afterComma,
        end: base + braceClose,
        text: `${hasComma ? "" : ","}${preserved}${needLead ? eol : ""}${inserted}${eol}${baseIndent}`,
      };
    }
  }
  return {
    message: "Fill in missing match arms",
    edits: [edit],
    kind: "match",
  };
}
