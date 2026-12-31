import { catalogued, CompileError } from "./diag.fsh";
import type { Tables, Kind, Verdict } from "./compilation.fsh";
import {
  bodyOf,
  type DynTestKind,
  type InstanceId,
  type Told,
} from "./arenas.fsh";
import { unsupported } from "./unsupported.fsh";
import { JS_TYPEOF, literalValue, TYPEOF, typeofTest } from "./narrow.fsh";
import type { Expr, ObjectProp, Span } from "./parser.fsh";
import { TypeMap, TypeSet, isInteger, isNumeric } from "./typing.fsh";
import type {
  ClassType,
  ClosureType,
  DynType,
  Field,
  FunctionRecord,
  LiteralType,
  Type,
  Typing,
  UnionType,
} from "./typing.fsh";
import { type SiteTable } from "./nodes.fsh";
import { cloneExpr, cloneOneOf2 } from "./rebuild.fsh";

// The checker's rules for unions: what goes into one, and what comparing one means.

// What these rules need from expression checking.
export interface UnionContext {
  // The instance being checked, whose tables are in the arenas.
  checking(): InstanceId;
  tables(this: Mut<this>): Mut<Tables>;
  told(this: Mut<this>): Mut<Told>;
  types(this: Mut<this>): Mut<SiteTable<Type>>;
  coercions(this: Mut<this>): Mut<SiteTable<Type>>;
  numberUnread(this: Mut<this>, at: usize): void;
}
export interface Union<B extends UnionContext> {
  ctx: Mut<B>;
  /** @throws {CompileError} */
  read(this: Mut<this>, e: Ref<Expr>): Type;
  // What `e`, read as `type`, is read as to be compared with a `beside`.
  readBeside(this: Mut<this>, e: Ref<Expr>, type: Type, beside: Type): Type;
  /** @throws {CompileError} */
  excess(this: Mut<this>, e: Ref<Expr>, to: Type): void;
  // The class a name declares, unless a variable shadows it.
  classNamed(this: Mut<this>, name: string): ClassType | undefined;
  // Whether a class or a base it embeds declares a method, getter or setter of this name.
  /** @throws {CompileError} */
  declares(this: Mut<this>, c: ClassType, name: string): boolean;
  // Gives an expression of only number literals the number type it meets.
  /** @throws {CompileError} */
  adapt(this: Mut<this>, e: Ref<Expr>, to: Type): boolean;
  /** @throws {CompileError} */
  coerce(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: Type,
    message: string,
  ): void;
  /** @throws {CompileError} */
  coerceAs(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: Type,
    key: string,
    args: string[],
  ): void;
}

// The shape a fresh object literal takes when its literal-valued properties fit the literal
// fields of `to`, and what recording it writes, in order: each such property is coerced to its
// field's literal type, and the literal gets the shape. Undefined when it doesn't fit that way.
export type LiteralShape = { type: Type; writes: ShapeWrite[] };
// A coercion, a type, or a coercion made only when the node's type isn't already the one given.
type ShapeWrite = {
  table: "coercion" | "type" | "untyped";
  node: Expr;
  type: Type;
};

export function literalShape(
  typing: Mut<Typing>,
  e: Ref<Expr>,
  meets: Type,
  types: Ref<SiteTable<Type>>,
): LiteralShape | undefined {
  const to = typing.unfold(meets);
  if (typeof to === "string") return undefined;
  const r = typing.rec(to);
  if (e.kind === "conditional") {
    const thenHave = types.get(e.then);
    const elseHave = types.get(e.else);
    if (thenHave === undefined || elseHave === undefined) return undefined;
    const thenShape = typing.fits(thenHave, to)
      ? undefined
      : literalShape(typing, e.then, to, types);
    if (thenShape === undefined && !typing.fits(thenHave, to)) return undefined;
    const elseShape = typing.fits(elseHave, to)
      ? undefined
      : literalShape(typing, e.else, to, types);
    if (elseShape === undefined && !typing.fits(elseHave, to)) return undefined;
    let writes: ShapeWrite[] = [];
    if (thenShape !== undefined) writes = writes.concat(thenShape.writes);
    writes.push({ table: "untyped", node: cloneExpr(e.then), type: to });
    if (elseShape !== undefined) writes = writes.concat(elseShape.writes);
    writes.push({ table: "untyped", node: cloneExpr(e.else), type: to });
    writes.push({ table: "type", node: cloneExpr(e), type: to });
    return { type: to, writes };
  }
  // Meeting a union, it takes the shape of the first member it can, as a nested literal of a
  // recursive type does.
  if ((e.kind === "object" || e.kind === "array") && r.kind === "union") {
    for (const m of r.members) {
      const shape = literalShape(typing, e, m, types);
      if (shape !== undefined) return shape;
    }
    return undefined;
  }
  // An array literal takes the shape of the array it meets, each element shaped as its element.
  if (
    e.kind === "array" &&
    r.kind === "array" &&
    e.elements.every((x) => x !== undefined && x.kind !== "spread")
  ) {
    let writes: ShapeWrite[] = [];
    const element = r.element;
    for (const x of e.elements) {
      if (x === undefined) continue;
      const have = types.get(x)!;
      const shape = typing.fits(have, element)
        ? undefined
        : literalShape(typing, x, element, types);
      if (shape === undefined && !typing.fits(have, element)) return undefined;
      if (shape !== undefined) writes = writes.concat(shape.writes);
      writes.push({ table: "untyped", node: cloneExpr(x), type: element });
    }
    writes.push({ table: "type", node: cloneExpr(e), type: to });
    return { type: to, writes };
  }
  if (e.kind !== "object" || r.kind !== "object") return undefined;
  let fields: Field[] = [];
  let writes: ShapeWrite[] = [];
  const own = types.get(e) as Exclude<Type, string>;
  for (let i: usize = 0; i < e.props.length; i++) {
    const p: Ref<ObjectProp> = e.props[i]!;
    if (p.kind === "spread") continue;
    let name = "";
    if (p.kind === "shorthand") name = p.name;
    else {
      const key = cloneOneOf2(p.key);
      if (typeof key === "string") name = key;
    }
    // A field a later spread gives holds the spread's value, added with the spreads' below.
    if (spreadOver(typing, e, i, name, types)) continue;
    const wanted = typing.field(to, name);
    if (wanted === undefined) return undefined;
    const want = wanted.type;
    const have = typing.field(own, name)!.type;
    const value: Ref<Expr> | undefined =
      p.kind === "property" ? p.value : undefined;
    // A literal's value takes the literal type wanted, alone or in a union of them.
    const w = typeof want === "string" ? undefined : typing.rec(want);
    const choices: Type[] =
      w !== undefined && w.kind === "union" ? w.members : [want];
    let literal: LiteralType | undefined = undefined;
    if (value !== undefined) {
      const v = literalValue(value);
      for (const c of choices) {
        const cr = typeof c === "string" ? undefined : typing.rec(c);
        if (
          cr !== undefined &&
          cr.kind === "literal" &&
          cr.owner === undefined &&
          v === cr.value
        ) {
          literal = c as LiteralType;
          break;
        }
      }
    }
    const nested =
      value !== undefined && literal === undefined && !typing.fits(have, want)
        ? literalShape(typing, value, want, types)
        : undefined;
    if (
      literal === undefined &&
      nested === undefined &&
      !typing.fits(have, want)
    )
      return undefined;
    fields.push({
      name,
      type:
        literal !== undefined
          ? literal
          : nested !== undefined
            ? nested.type
            : have,
    });
    if (literal !== undefined && value !== undefined)
      writes.push({ table: "coercion", node: cloneExpr(value), type: literal });
    if (nested !== undefined) writes = writes.concat(nested.writes);
  }
  // A spread's fields keep their types.
  for (const f of typing.fieldsOf(own)) {
    if (fields.some((g) => g.name === f.name)) continue;
    const wanted = typing.field(to, f.name);
    if (wanted === undefined || !typing.fits(f.type, wanted.type))
      return undefined;
    fields.push({ name: f.name, type: f.type });
  }
  // An optional field left out is filled in empty when the value meets the type.
  if (
    r.fields.some(
      (f) => f.optional === undefined && !fields.some((g) => g.name === f.name),
    )
  )
    return undefined;
  const type = typing.objectType(fields);
  writes.push({ table: "type", node: cloneExpr(e), type });
  return { type, writes };
}

// Whether a spread after the `at`-th member of an object literal gives the field `name`, which
// then holds the spread's value rather than the one written there.
function spreadOver(
  typing: Mut<Typing>,
  e: Ref<Expr>,
  at: usize,
  name: string,
  types: Ref<SiteTable<Type>>,
): boolean {
  if (e.kind !== "object") return false;
  for (let i = at + 1; i < e.props.length; i++) {
    const p: Ref<ObjectProp> = e.props[i]!;
    if (p.kind !== "spread") continue;
    const t = types.get(p.value);
    if (
      t === undefined ||
      typeof t === "string" ||
      typing.field(t, name) !== undefined
    )
      return true;
  }
  return false;
}

// A literal's type `have` with each literal value inside it, through nested object and array
// literals, taking its literal type where `want` takes only that and `have` doesn't fit, as
// TypeScript infers a type argument from a literal meeting its bound. `literalShape` gives the
// literal the same type when it meets the result.
export function literalRetyped(
  typing: Mut<Typing>,
  e: Ref<Expr>,
  have: Type,
  want: Type,
  types: Ref<SiteTable<Type>>,
): Type {
  const v = literalValue(e);
  if (v !== undefined) {
    const literal = typing.literalType(v);
    return !typing.fits(have, want) && typing.fits(literal, want)
      ? literal
      : have;
  }
  if (typeof have === "string" || typeof want === "string") return have;
  const h = typing.rec(have);
  const w = typing.rec(want);
  if (e.kind === "object" && h.kind === "object" && w.kind === "object") {
    let fields: Field[] = [];
    let changed = false;
    for (const f of typing.fieldsOf(have)) {
      let value: Expr | undefined = undefined;
      for (let i: usize = 0; i < e.props.length; i++) {
        const p: Ref<ObjectProp> = e.props[i]!;
        if (
          p.kind === "property" &&
          typeof p.key === "string" &&
          p.key === f.name &&
          !spreadOver(typing, e, i, f.name, types)
        )
          value = cloneExpr(p.value);
      }
      const wanted = typing.field(want, f.name);
      const t =
        value !== undefined && wanted !== undefined
          ? literalRetyped(typing, value, f.type, wanted.type, types)
          : f.type;
      if (t !== f.type) changed = true;
      fields.push({ ...f, type: t });
    }
    return changed ? typing.objectType(fields) : have;
  }
  if (e.kind === "array" && h.kind === "array" && w.kind === "array") {
    let one: Type | undefined = undefined;
    for (const x of e.elements) {
      if (x === undefined || x.kind === "spread") return have;
      const t = literalRetyped(typing, x, h.element, w.element, types);
      if (one !== undefined && one !== t) return have;
      one = t;
    }
    return one !== undefined && one !== h.element
      ? typing.arrayType(one)
      : have;
  }
  return have;
}

// Records a literal's shape: its coercions, and the types it and its parts take.
export function applyShape(
  shape: Ref<LiteralShape>,
  coercions: Mut<SiteTable<Type>>,
  types: Mut<SiteTable<Type>>,
): void {
  for (const w of shape.writes) {
    if (w.table === "type") types.set(w.node, w.type);
    else if (w.table === "coercion" || types.get(w.node) !== w.type)
      coercions.set(w.node, w.type);
    else coercions.delete(w.node);
  }
}

// A field write must reach one member: through a union, which may hold any of several, the
// field could sit anywhere, so the union has to be narrowed to one member first.
/** @throws {CompileError} */
export function intoMember(
  typing: Mut<Typing>,
  target: Ref<Expr>,
  types: Ref<SiteTable<Type>>,
  action = "assign to",
) {
  intoMemberAt(typing, target, target, types, action);
}

/** @throws {CompileError} */
function intoMemberAt(
  typing: Mut<Typing>,
  e: Ref<Expr>,
  target: Ref<Expr>,
  types: Ref<SiteTable<Type>>,
  action: string,
): void {
  if (e.kind === "member") {
    const found = types.get(e.object);
    const f =
      found === undefined || typeof found === "string"
        ? undefined
        : typing.rec(found);
    const object = f !== undefined && f.kind === "ref" ? f.to : found;
    const o =
      object === undefined || typeof object === "string"
        ? undefined
        : typing.rec(object);
    // A union of string literals is a string, which the string rules reject writing to.
    if (
      o !== undefined &&
      o.kind === "union" &&
      commonField(typing, object!, e.name) === undefined &&
      !o.members.every((m) => textLiteral(typing, m))
    ) {
      throw action === "assign to"
        ? catalogued(
            "E0109",
            "expr.assignThroughUnion",
            [
              e.name,
              typing.show(object!),
              declareAs(typing, object!, e.object, true),
            ],
            target.start,
            target.end,
          )
        : catalogued(
            "E0109",
            "unions.throughUnion",
            [
              action,
              e.name,
              typing.show(object!),
              declareAs(typing, object!, e.object, true),
            ],
            target.start,
            target.end,
          );
    }
    intoMemberAt(typing, e.object, target, types, action);
  }
  // A redundant `!` and an element both sit inside what they are read from, so a write reaches
  // that too.
  if (e.kind === "nonNull") intoMemberAt(typing, e.expr, target, types, action);
  if (e.kind === "index") intoMemberAt(typing, e.object, target, types, action);
}

// The type of a field that every member of a union, each an object or an instance, holds as that type
// and lets change: the field then has one place, whichever member the union holds.
export function commonField(
  typing: Mut<Typing>,
  union: Type,
  name: string,
): Type | undefined {
  if (typeof union === "string") return undefined;
  const r = typing.rec(union);
  if (r.kind !== "union") return undefined;
  let found: Type | undefined = undefined;
  for (const member of r.members) {
    const m = typing.unboxed(member);
    const kind = typing.kindOf(m);
    if (kind !== "object" && kind !== "class") return undefined;
    const f = typing.field(m as Exclude<Type, string>, name);
    if (
      f === undefined ||
      f.readonly === true ||
      (f.access ?? "public") !== "public" ||
      (found !== undefined && f.type !== found)
    )
      return undefined;
    found = f.type;
  }
  return found;
}

// What to write for a union of objects, or of arrays of them, to be read as its member that every
// other one has the fields of: "; declare 'x' as 'Ref<P>'", or ", or declare ...", or nothing where no member is that one.
export function declareAs(
  typing: Mut<Typing>,
  t: Type,
  read: Ref<Expr> | undefined,
  or = false,
): string {
  const ref = typing.recOf(t);
  const lent = ref?.kind === "ref";
  const union = typing.recOf(ref?.kind === "ref" ? ref.to : t);
  if (union?.kind !== "union") return "";
  const members = union.members.slice();
  const held = members.map((m) => {
    const r = typing.recOf(m);
    return r?.kind === "array" ? r.element : m;
  });
  for (const [i, m] of held.entries()) {
    const kind = typing.kindOf(m);
    if (
      (kind === "object" || kind === "class") &&
      held.every((x) => typing.fits(x, m))
    ) {
      const one = typing.show(members[i as usize]!);
      return `${or ? ", or" : ";"} declare ${read !== undefined && read.kind === "ident" ? `'${read.name}'` : "a variable for it"} as '${lent ? `Ref<${one}>` : one}'`;
    }
  }
  return "";
}

function textLiteral(typing: Ref<Typing>, m: Type): boolean {
  const r = typeof m === "string" ? undefined : typing.rec(m);
  return r !== undefined && r.kind === "literal" && typeof r.value === "string";
}

// A field every member of a union has, read without narrowing first: its type is the union
// of the members' field types. This is how a discriminant like `x.kind` is read. A member that
// holds the union again is read through the type its block holds.
export function unionField(
  typing: Mut<Typing>,
  union: UnionType,
  name: string,
  at: Ref<Span>,
): Type | undefined {
  const r = typing.rec(union);
  let found: Type[] = [];
  for (const m of r.members) {
    const held = typing.unfold(m);
    if (typeof held === "string") return undefined;
    if (held !== m && typing.kindOf(held) === "union") {
      const inner = unionField(typing, held as UnionType, name, at);
      if (inner === undefined) return undefined;
      found.push(inner);
      continue;
    }
    const f = typing.field(held, name);
    if (f === undefined || (f.access ?? "public") !== "public")
      return undefined;
    found.push(f.type);
  }
  return typing.unionType(found);
}

// Whether no value of type `t` is a number, so that comparing one with a value that may be a number
// asks only what kind of value it is.
export function noNumber(typing: Mut<Typing>, t: Type): boolean {
  const low = typing.lower(t);
  if (typeof low === "string") return !isNumeric(low);
  const r = typing.rec(low);
  if (r.kind === "ref") return noNumber(typing, r.to);
  if (r.kind === "literal")
    return !isNumeric(typing.baseOf(low as LiteralType));
  if (r.kind !== "union" || r.unknown === true) return false;
  return r.members.slice().every((m) => noNumber(typing, m));
}

// An operand a check only looks at, read through the reference an Option of one holds.
export function lookedAt<B extends UnionContext>(
  ctx: Mut<B>,
  e: Ref<Expr>,
  t: Type,
): Type {
  ctx.numberUnread(e.id);
  const ref = ctx.tables().typing.optionRef(t);
  if (ref === undefined) return t;
  const to = ctx.tables().typing.rec(ref).to;
  const held = ctx.tables().typing.unionType([to, "null"]);
  ctx.coercions().set(e, held);
  return held;
}

// Notes a test of whether `held` is a `kind` for each Dyn it may hold, which can't be told by its
// value: `message` refuses it where the program stores such a value in that Dyn.
export function testsDyns<B extends UnionContext>(
  ctx: Mut<B>,
  held: Type,
  kind: DynTestKind,
  message: string,
  at: Ref<Span>,
): void {
  let seen = new TypeSet<Type>();
  let left: Type[] = [held];
  while (left.length > 0) {
    const t = left.pop()!;
    if (typeof t === "string" || seen.has(t)) continue;
    seen.add(t);
    const r = ctx.tables().typing.rec(t);
    if (r.kind === "union") left.push(...r.members);
    else if (r.kind === "ref") left.push(r.to);
    else if (r.kind === "recursive") left.push(r.of);
    else if (r.kind === "param" && r.concrete !== undefined)
      left.push(r.concrete);
    else if (r.kind === "dyn")
      ctx.told().dynUses.push({
        dyn: t as DynType,
        kind: kind.clone(),
        message,
        start: at.start,
        end: at.end,
      });
  }
}

// `x instanceof C` checks whether x holds an instance of C or of a class extending it; each
// keeps its own type when narrowed, its base's fields reached through the base it embeds.
/** @throws {CompileError} */
export function instanceofCheck<B extends UnionContext, H extends Union<B>>(
  e: Ref<Extract<Expr, { kind: "binary" }>>,
  host: Mut<H>,
): Type {
  const read = host.read(e.left);
  const left = lookedAt(host.ctx, e.left, read);
  const l =
    typeof left === "string" ? undefined : host.ctx.tables().typing.rec(left);
  const held = l !== undefined && l.kind === "ref" ? l.to : left;
  const h =
    typeof held === "string" ? undefined : host.ctx.tables().typing.rec(held);
  if (h !== undefined && h.kind === "dyn") {
    throw catalogued(
      "E0109",
      "unions.instanceofDyn",
      [host.ctx.tables().typing.show(held)],
      e.start,
      e.end,
    );
  }
  const c =
    e.right.kind === "ident" ? host.classNamed(e.right.name) : undefined;
  // `Map`, `Set` and `Array` aren't classes in Fish; testing for one picks a union's member.
  // Nor is `Promise`: it picks a union's stored Promise.
  if (
    c === undefined &&
    e.right.kind === "ident" &&
    (e.right.name === "Map" ||
      e.right.name === "Set" ||
      e.right.name === "Array" ||
      e.right.name === "Promise")
  ) {
    if (h === undefined || h.kind === "literal" || h.kind === "pattern") {
      throw catalogued(
        "E0109",
        "unions.instanceofNever",
        [host.ctx.tables().typing.show(held), e.right.name],
        e.start,
        e.end,
      );
    }
    const kind: Kind =
      e.right.name === "Map"
        ? "Map"
        : e.right.name === "Set"
          ? "Set"
          : e.right.name === "Promise"
            ? "Promise"
            : "Array";
    host.ctx.tables().kindTests.set(cloneExpr(e), kind);
    // A Dyn holds instances alone, and a stored Promise is a Dyn itself.
    if (kind === "Map" || kind === "Set")
      testsDyns(host.ctx, held, kind, "unions.instanceofDyn", {
        start: e.start,
        end: e.end,
      });
    return "boolean";
  }
  // A generic class written without its type arguments is the instance of it the value may be.
  const name = e.right.kind === "ident" ? e.right.name : undefined;
  const members: Type[] =
    h !== undefined && h.kind === "union" ? h.members : [held];
  // A member may be one through its base, as `Words extends List<string>` is a `List`.
  let instances = new TypeSet<Type>();
  if (c === undefined && name !== undefined) {
    for (const m of members) {
      if (typeof m === "string") continue;
      const r = host.ctx.tables().typing.rec(m);
      let x: ClassType | undefined =
        r.kind === "class" ? (m as ClassType) : undefined;
      while (x !== undefined) {
        const xr = host.ctx.tables().typing.rec(x);
        if (xr.generic !== undefined && xr.generic.name === name) {
          instances.add(x);
          break;
        }
        x = xr.base;
      }
    }
  }
  const found = [...instances];
  if (found.length > 1)
    throw catalogued(
      "E0109",
      "unions.instanceofGeneric",
      [name!],
      e.right.start,
      e.right.end,
    );
  const tested = c !== undefined ? c : found.length > 0 ? found[0] : undefined;
  if (tested === undefined)
    throw catalogued(
      "E0109",
      "unions.instanceofRight",
      [],
      e.right.start,
      e.right.end,
    );
  host.ctx.types().set(e.right, tested);
  testsDyns(host.ctx, held, tested as ClassType, "unions.instanceofDyn", {
    start: e.start,
    end: e.end,
  });
  return "boolean";
}

// `"x" in v` checks whether v has key x, as JavaScript sees the value: an object by its fields, an
// instance by its fields and its class's methods and accessors, known while compiling as for
// `instanceof`. Each member's answer is recorded for narrowing and codegen.
/** @throws {CompileError} */
export function keyCheck<B extends UnionContext, H extends Union<B>>(
  e: Ref<Extract<Expr, { kind: "binary" }>>,
  host: Mut<H>,
): Type {
  if (e.left.kind !== "string") {
    throw catalogued(
      "E0801",
      "unions.inLiteralKey",
      [],
      e.left.start,
      e.left.end,
    );
  }
  host.read(e.left);
  const key = e.left.value;
  const known = host.ctx.tables().keyTests.get(e);
  let verdicts = known !== undefined ? known : new TypeMap<Type, Verdict>();
  let visiting = new TypeSet<Type>();
  const read = host.read(e.right);
  const right = lookedAt(host.ctx, e.right, read);
  keyVerdict<B, H>(host, e, key, right, verdicts, visiting);
  host.ctx.tables().keyTests.set(cloneExpr(e), verdicts);
  return "boolean";
}

// Whether a value of `t` has key `key`, recorded in `verdicts` for it and for it lowered.
/** @throws {CompileError} */
function keyVerdict<B extends UnionContext, H extends Union<B>>(
  host: Mut<H>,
  e: Ref<Extract<Expr, { kind: "binary" }>>,
  key: string,
  t: Type,
  verdicts: Mut<TypeMap<Type, Verdict>>,
  visiting: Mut<TypeSet<Type>>,
): Verdict {
  const r = typeof t === "string" ? undefined : host.ctx.tables().typing.rec(t);
  const known = verdicts.get(t);
  if (known !== undefined) return known;
  // A type that holds itself answers for its own members, which decide it.
  if (visiting.has(t)) return "both";
  visiting.add(t);
  let found: Verdict = "both";
  if (r !== undefined && r.kind === "param") {
    // An instance's type parameter is judged by its type argument, which the same parameter
    // differs in from one instance to the next, so it isn't recorded; the definition's check
    // has none, so either answer may hold.
    visiting.delete(t);
    return r.concrete === undefined
      ? "both"
      : keyVerdict<B, H>(host, e, key, r.concrete, verdicts, visiting);
  }
  if (r !== undefined && (r.kind === "union" || r.kind === "recursive")) {
    let parts = new Set<string>();
    for (const m of r.kind === "union" ? r.members : [r.of])
      parts.add(keyVerdict<B, H>(host, e, key, m, verdicts, visiting));
    found =
      parts.size === 1
        ? parts.has("yes")
          ? "yes"
          : parts.has("no")
            ? "no"
            : "both"
        : "both";
  } else if (r !== undefined && (r.kind === "object" || r.kind === "class")) {
    // A string key never names a `#` member. A class's declared field is always its own
    // property in JavaScript, even an optional one left unset.
    const field = key.startsWith("#")
      ? undefined
      : host.ctx.tables().typing.field(t as Exclude<Type, string>, key);
    const method =
      !key.startsWith("#") &&
      r.kind === "class" &&
      !host.ctx.tables().ownKeyTests.has(e) &&
      host.declares(t as ClassType, key);
    found =
      field !== undefined && field.optional !== undefined && r.kind === "object"
        ? "both"
        : field !== undefined || method
          ? "yes"
          : "no";
  } else if (r !== undefined && r.kind === "dyn") {
    throw catalogued(
      "E0109",
      "unions.inDyn",
      [host.ctx.tables().typing.show(t)],
      e.start,
      e.end,
    );
  } else {
    const shown = host.ctx.tables().typing.show(t);
    throw catalogued(
      "E0109",
      /^[aeiou]/.test(shown) ? "unions.inNoKeysAn" : "unions.inNoKeys",
      [shown],
      e.right.start,
      e.right.end,
    );
  }
  visiting.delete(t);
  verdicts.set(t, found);
  // Codegen sees the type lowered, which drops the marks that say a field is optional.
  const lowered = host.ctx.tables().typing.lower(t);
  if (!verdicts.has(lowered)) {
    verdicts.set(lowered, found);
    // A generic alias's instance lowers to the union made for its arguments, whose members are
    // other records than the instance's, and codegen tests each of them.
    const l =
      typeof lowered === "string"
        ? undefined
        : host.ctx.tables().typing.rec(lowered);
    if (l !== undefined && l.kind === "union")
      for (const m of l.members)
        keyVerdict<B, H>(host, e, key, m, verdicts, visiting);
  }
  return found;
}

// The number types a union holds. In an instance, a union holding a type parameter is read as
// the union it flattens into, so a literal meeting `T | 0` with T = `i32 | string` is an i32 as
// it is meeting `i32 | string | 0`. `open` reads a member that holds the union again as the
// members it holds.
export function numberMembers(
  typing: Mut<Typing>,
  t: Type,
  open = false,
): Type[] {
  if (typeof t === "string") return [];
  const r = typing.rec(t);
  if (r.kind !== "union") return [];
  const flat = holdsArgument(typing, t as UnionType) ? typing.lower(t) : t;
  const f = typeof flat === "string" ? undefined : typing.rec(flat);
  const all =
    f !== undefined && f.kind === "union"
      ? open
        ? opened(typing, flat)
        : f.members
      : [flat];
  return all.filter((m) => isNumeric(m));
}

// Whether an instance's union holds a type parameter, which stands for its type argument there.
export function holdsArgument(typing: Ref<Typing>, t: UnionType): boolean {
  return typing.rec(t).members.some((m) => {
    const r = typeof m === "string" ? undefined : typing.rec(m);
    return r !== undefined && r.kind === "param" && r.concrete !== undefined;
  });
}

// A `?:` whose sides have different types makes the union of both, as in TypeScript.
/** @throws {CompileError} */
export function bothSides<B extends UnionContext, H extends Union<B>>(
  host: Mut<H>,
  e: Ref<Extract<Expr, { kind: "conditional" }>>,
  then: Type,
  otherwise: Type,
): Type {
  const kinds = [then, otherwise].map((t) =>
    typeof t === "string" ? t : host.ctx.tables().typing.kindOf(t),
  );
  // `c ? undefined : () => ...` holds the function as a stored callable of its own signature, or nothing.
  if (kinds.includes("closure") && kinds.includes("null"))
    return optionalClosure<B, H>(host, e, then, otherwise);
  if (kinds.includes("closure"))
    throw unsupported("unsupported.unionsHoldingFunctions", {
      start: e.start,
      end: e.end,
    });
  const openParam = (t: Type) => {
    if (typeof t === "string") return false;
    const r = host.ctx.tables().typing.rec(t);
    return (
      r.kind === "param" &&
      (r.bound === undefined ||
        host.ctx.tables().typing.kindOf(r.bound) !== "object")
    );
  };
  if (
    kinds.includes("void") ||
    kinds.includes("interface") ||
    ((openParam(then) || openParam(otherwise)) && !kinds.includes("null"))
  ) {
    throw catalogued(
      "E0101",
      "unions.conditionalSides",
      [
        host.ctx.tables().typing.show(then),
        host.ctx.tables().typing.show(otherwise),
      ],
      e.start,
      e.end,
    );
  }
  const union = host.ctx.tables().typing.unionType([then, otherwise]);
  host.coerceAs(e.then, then, union, "expr.typeNotAssignable", []);
  host.coerceAs(e.else, otherwise, union, "expr.typeNotAssignable", []);
  return union;
}

/** @throws {CompileError} */
function optionalClosure<B extends UnionContext, H extends Union<B>>(
  host: Mut<H>,
  e: Ref<Extract<Expr, { kind: "conditional" }>>,
  then: Type,
  otherwise: Type,
): Type {
  const typing: Ref<Typing> = host.ctx.tables().typing;
  const closure = then === "null" ? otherwise : then;
  const fn = typing.rec(closure as ClosureType);
  if (
    fn.generic !== undefined ||
    typing.promiseElement(fn.returns) !== undefined
  )
    throw unsupported("unsupported.unionsHoldingFunctions", {
      start: e.start,
      end: e.end,
    });
  const names = fn.params.map((_, i) => `p${i}`);
  const shown = typing.show(closure);
  const signature: FunctionRecord =
    fn.throws !== undefined
      ? {
          kind: "function",
          names,
          shown,
          params: fn.params.slice(),
          returns: fn.returns,
          throws: fn.throws,
          fields: [],
        }
      : {
          kind: "function",
          names,
          shown,
          params: fn.params.slice(),
          returns: fn.returns,
          fields: [],
        };
  const own = host.ctx.tables().typing.callableFrom(signature);
  const union = host.ctx.tables().typing.unionType([own, "null"]);
  host.coerceAs(e.then, then, union, "expr.typeNotAssignable", []);
  host.coerceAs(e.else, otherwise, union, "expr.typeNotAssignable", []);
  return union;
}

// A value goes into the one union member it is or fits; a literal expression may also be a
// literal member with its value. A union goes into a wider one member by member.
/** @throws {CompileError} */
export function intoUnion<B extends UnionContext, H extends Union<B>>(
  e: Ref<Expr>,
  given: Type,
  to: UnionType,
  message: string,
  host: Mut<H>,
) {
  let type = given;
  // A literal goes into the one number type a union holds.
  const numbers = numberMembers(host.ctx.tables().typing, to);
  if (
    !host.ctx.tables().typing.rec(to).members.includes(type) &&
    numbers.length === 1 &&
    host.adapt(e, numbers[0]!)
  )
    type = numbers[0]!;
  // In an instance, a type parameter no member takes goes in as the members its type argument has.
  let sources: Type[] = [];
  for (const m of unionMembers(host.ctx.tables().typing, type))
    for (const s of sourceParts(host.ctx.tables().typing, m, to))
      sources.push(s);
  if (sources.some((s) => kindOf(host.ctx.tables().typing, s) === "generator"))
    throw unsupported("unsupported.unionsHoldingGenerators", {
      start: e.start,
      end: e.end,
    });
  if (sources.some((s) => kindOf(host.ctx.tables().typing, s) === "future"))
    throw unsupported("unsupported.unionsHoldingPromises", {
      start: e.start,
      end: e.end,
    });
  const targets = host.ctx.tables().typing.rec(to).members;
  for (const source of sources) {
    // A throw expression never gives a value, so it goes nowhere in particular.
    if (source === "never") continue;
    const value = literalValue(e);
    // A plain literal expression never becomes an enum's member.
    const literal = targets.find((m) => {
      const r =
        typeof m === "string" ? undefined : host.ctx.tables().typing.rec(m);
      return (
        r !== undefined &&
        r.kind === "literal" &&
        r.owner === undefined &&
        r.value === value
      );
    });
    const r =
      literal === undefined || typeof literal === "string"
        ? undefined
        : host.ctx.tables().typing.rec(literal);
    if (
      literal !== undefined &&
      r !== undefined &&
      r.kind === "literal" &&
      sources.length === 1 &&
      host.ctx.tables().typing.baseOf(literal as LiteralType) === type
    ) {
      host.ctx.types().set(e, literal);
      break;
    }
    let into = host.ctx.tables().typing.membersFor(source, to);
    // A fresh object literal may fit a member through its literal fields, as `{ ok: true }`
    // fits `{ ok: true }`; when exactly one member takes it that way, it becomes that shape.
    if (into.length === 0 && sources.length === 1) {
      let shaped: LiteralShape | undefined = undefined;
      let at: usize = 0;
      let count = 0;
      for (let i: usize = 0; i < targets.length; i++) {
        const checking = host.ctx.checking();
        const tb = host.ctx.tables();
        const shape = literalShape(
          tb.typing,
          e,
          targets[i]!,
          tb.arenas.instanceOf(checking).types,
        );
        if (shape === undefined) continue;
        count++;
        if (shaped === undefined) {
          shaped = shape;
          at = i;
        }
      }
      if (count === 1 && shaped !== undefined) {
        const checking = host.ctx.checking();
        const recorded = host.ctx.tables().arenas.instanceMut(checking);
        applyShape(shaped, recorded.coercions, recorded.types);
        into = [targets[at]!];
      }
    }
    if (into.length === 0)
      throw new CompileError("E0101", message, e.start, e.end);
    if (into.length > 1)
      throw fitsSeveral(host.ctx.tables().typing, source, to, into, e);
    if (sources.length === 1) host.excess(e, into[0]!);
  }
  host.ctx.coercions().set(e, to);
}

// The error for a `source` that goes into a union as any of several members.
export function fitsSeveral(
  typing: Ref<Typing>,
  source: Type,
  to: Type,
  into: Ref<Type[]>,
  at: Ref<Expr>,
): CompileError {
  return catalogued(
    "E0109",
    "unions.fitsSeveral",
    [
      typing.show(source),
      typing.show(to),
      into.map((m) => `'${typing.show(m)}'`).join(" and "),
    ],
    at.start,
    at.end,
  );
}

function kindOf(typing: Ref<Typing>, t: Type): string | undefined {
  return typeof t === "string" ? undefined : typing.kindOf(t);
}

function unionMembers(typing: Ref<Typing>, t: Type): Type[] {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  return r !== undefined && r.kind === "union" ? r.members : [t];
}

// What a source member goes into a union as: itself, or, for a type parameter or a name standing
// for a union that no member takes, the members of what it stands for.
function sourceParts(typing: Mut<Typing>, s: Type, to: UnionType): Type[] {
  const r = typeof s === "string" ? undefined : typing.rec(s);
  const held =
    r?.kind === "param"
      ? r.concrete
      : r?.kind === "recursive" && kindOf(typing, r.of) === "union"
        ? r.of
        : undefined;
  if (held === undefined || typing.membersFor(s, to).length > 0)
    return unionMembers(typing, s);
  let out: Type[] = [];
  for (const m of unionMembers(typing, held))
    for (const p of sourceParts(typing, m, to)) out.push(p);
  return out;
}

// `typeof x === "number"` checks which kind of value x holds, which for a union is its tag.
/** @throws {CompileError} */
export function typeofComparison<B extends UnionContext, H extends Union<B>>(
  e: Ref<Expr>,
  host: Mut<H>,
): Type | undefined {
  const test = typeofTest(host.ctx.tables().typeofChains, e);
  if (test === undefined) return undefined;
  const read = host.read(test.operand);
  const tested = lookedAt(host.ctx, test.operand, read);
  const t =
    typeof tested === "string"
      ? undefined
      : host.ctx.tables().typing.rec(tested);
  const held = t !== undefined && t.kind === "ref" ? t.to : tested;
  const h =
    typeof held === "string" ? undefined : host.ctx.tables().typing.rec(held);
  if (
    h !== undefined &&
    h.kind === "union" &&
    h.members.some((m) => host.ctx.tables().typing.isPlainJs(m))
  )
    throw catalogued(
      "E1005",
      "unions.typeofJsValue",
      [],
      test.operand.start,
      test.operand.end,
    );
  const names = host.ctx.tables().typing.isPlainJs(held) ? JS_TYPEOF : TYPEOF;
  if (test.name.kind !== "string" || !names.has(test.name.value)) {
    throw catalogued(
      "E0109",
      "unions.typeofNames",
      [[...names].map((n) => `"${n}"`).join(", ")],
      test.name.start,
      test.name.end,
    );
  }
  return "boolean";
}

// `x === v` with x a union compares the member x holds with v, so it needs a member v might
// equal.
/** @throws {CompileError} */
export function unionComparison<B extends UnionContext, H extends Union<B>>(
  e: Ref<Extract<Expr, { kind: "binary" }>>,
  host: Mut<H>,
): Type | undefined {
  let left = host.read(e.left);
  let right = host.read(e.right);
  left = host.readBeside(e.left, left, right);
  right = host.readBeside(e.right, right, left);
  // An `unknown` equals a value of the type it holds, compared as that type.
  if (
    host.ctx.tables().typing.isUnknown(left) ||
    host.ctx.tables().typing.isUnknown(right)
  )
    return "boolean";
  // A literal compared with a union holding one number type takes that type.
  const leftNumbers = numberMembers(host.ctx.tables().typing, left, true);
  if (leftNumbers.length === 1 && host.adapt(e.right, leftNumbers[0]!))
    right = leftNumbers[0]!;
  const rightNumbers = numberMembers(host.ctx.tables().typing, right, true);
  if (rightNumbers.length === 1 && host.adapt(e.left, rightNumbers[0]!))
    left = rightNumbers[0]!;
  // In an instance, a union holding a type parameter is the union its type argument flattens into.
  // So is a type parameter the type it stands for.
  const flatLeft = flat(host.ctx.tables().typing, left);
  const flatRight = flat(host.ctx.tables().typing, right);
  const instanced = flatLeft !== left || flatRight !== right;
  left = flatLeft;
  right = flatRight;
  if (
    host.ctx.tables().typing.isUnknown(left) ||
    host.ctx.tables().typing.isUnknown(right)
  )
    return "boolean";
  if (
    !isUnion(host.ctx.tables().typing, left) &&
    !isUnion(host.ctx.tables().typing, right)
  ) {
    if (!instanced) {
      const id = host.ctx.checking();
      if (!argumentLiterals(host.ctx.tables(), id, left, right))
        return undefined;
      const base = host.ctx.tables().typing.baseOf(left as LiteralType);
      host.ctx.coercions().set(e.left, base);
      host.ctx.coercions().set(e.right, base);
      return "boolean";
    }
    if (isNumeric(left)) host.adapt(e.right, left);
    if (isNumeric(right)) host.adapt(e.left, right);
  }
  // When one side lowers to a plain string (e.g. a union of a string brand and a string enum)
  // and the other is a single string literal (lowered as `{}`), coerce the literal to `string`
  // so string comparison receives two string pointers.
  if (
    host.ctx.tables().typing.lower(left) === "string" &&
    host.ctx.tables().typing.lower(right) !== "string" &&
    host.ctx.tables().typing.widenLet(right) === "string"
  )
    host.ctx.coercions().set(e.right, "string");
  if (
    host.ctx.tables().typing.lower(right) === "string" &&
    host.ctx.tables().typing.lower(left) !== "string" &&
    host.ctx.tables().typing.widenLet(left) === "string"
  )
    host.ctx.coercions().set(e.left, "string");
  if (objectsMeet(host.ctx.tables().typing, left, right))
    throw unsupported("unsupported.comparisonsObjects", {
      start: e.start,
      end: e.end,
    });
  // A type parameter's argument may miss a value its bound has, which the definition compared.
  if (
    !comparable(host.ctx.tables().typing, left, right) &&
    !paramRead<B, H>(host, e.left) &&
    !paramRead<B, H>(host, e.right)
  ) {
    throw catalogued(
      "E0112",
      "expr.noOverlap",
      [
        host.ctx.tables().typing.show(left),
        host.ctx.tables().typing.show(right),
      ],
      e.start,
      e.end,
    );
  }
  return "boolean";
}

// Whether these are two literals of one base type, compared in an instance: its definition compared
// what a type argument has narrowed to one of them.
export function argumentLiterals(
  tables: Ref<Tables>,
  id: InstanceId,
  a: Type,
  b: Type,
): boolean {
  const instance = tables.arenas.instanceOf(id);
  if (!instance.concrete) return false;
  const scope: Ref<Map<string, Type> | undefined> = bodyOf(
    tables.arenas,
    instance,
  ).scope;
  if (instance.bindings.size === 0 && (scope === undefined || scope.size === 0))
    return false;
  return (
    literalOf(tables.typing, a) !== undefined &&
    literalOf(tables.typing, b) !== undefined &&
    tables.typing.baseOf(a as LiteralType) ===
      tables.typing.baseOf(b as LiteralType)
  );
}

function unionOf(typing: Ref<Typing>, t: Type): UnionType | undefined {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  return r !== undefined && r.kind === "union" ? (t as UnionType) : undefined;
}

function isUnion(typing: Mut<Typing>, t: Type): boolean {
  return unionOf(typing, t) !== undefined;
}

function flat(typing: Mut<Typing>, t: Type): Type {
  const unfolded = typing.unfolded(t);
  const u = unionOf(typing, unfolded);
  const r = typeof unfolded === "string" ? undefined : typing.rec(unfolded);
  if (r !== undefined && r.kind === "param" && r.concrete !== undefined)
    return typing.lower(r.concrete);
  return u !== undefined && holdsArgument(typing, u)
    ? typing.lower(unfolded)
    : unfolded;
}

function isParam(typing: Ref<Typing>, t: Type): boolean {
  return typeof t !== "string" && typing.kindOf(t) === "param";
}

// Whether a side, as read, is a type parameter, or in an instance a union holding one.
/** @throws {CompileError} */
function paramRead<B extends UnionContext, H extends Union<B>>(
  host: Mut<H>,
  e: Ref<Expr>,
): boolean {
  const t = host.read(e);
  if (isParam(host.ctx.tables().typing, t)) return true;
  const u = unionOf(host.ctx.tables().typing, t);
  return u !== undefined && holdsArgument(host.ctx.tables().typing, u);
}

// Objects and instances have no equality until `Eq`, so a comparison where both sides might
// hold one is rejected, whether or not they are unions. Any two object members may meet,
// since a wider object fits an unrelated narrower type.
export function objectsMeet(typing: Ref<Typing>, a: Type, b: Type): boolean {
  return (
    unionMembers(typing, a).some((t) => isObject(typing, t)) &&
    unionMembers(typing, b).some((t) => isObject(typing, t))
  );
}

function isObject(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  const kind = typing.kindOf(t);
  return kind !== "literal" && kind !== "pattern" && kind !== "brand";
}

// A type's members, a member that holds itself standing for the members it holds.
function opened(typing: Mut<Typing>, t: Type): Type[] {
  let out: Type[] = [];
  const u = unionOf(typing, t);
  const ur = u !== undefined ? typing.rec(u) : undefined;
  for (const m of ur !== undefined && ur.kind === "union" ? ur.members : [t]) {
    const inner = typing.unfold(m);
    const held = inner !== m ? unionOf(typing, inner) : undefined;
    if (held !== undefined) {
      const hr = typing.rec(held);
      for (const x of hr.members) out.push(x);
    } else out.push(m);
  }
  return out;
}

// Whether a value of `a` might equal one of `b`: the same primitive, a literal and its base,
// or two literals of one value, for any members of either when it is a union.
export function comparable(typing: Mut<Typing>, a: Type, b: Type): boolean {
  const xs = opened(typing, a);
  const ys = opened(typing, b);
  for (const x of xs)
    for (const y of ys) if (memberComparable(typing, x, y)) return true;
  return false;
}

function memberComparable(typing: Mut<Typing>, x: Type, y: Type): boolean {
  const lx = literalOf(typing, x);
  const ly = literalOf(typing, y);
  if (lx !== undefined && ly !== undefined) return lx.value === ly.value;
  const bx = typeof x !== "string" && typing.kindOf(x) === "brand";
  const by = typeof y !== "string" && typing.kindOf(y) === "brand";
  if (x === y && bx) return true;
  const ux = bx !== by ? typing.unbranded(x) : x;
  const uy = bx !== by ? typing.unbranded(y) : y;
  const base = baseOf(typing, ux);
  const other = baseOf(typing, uy);
  if (isInteger(base) && isInteger(other)) return true;
  return base === other && typeof base === "string";
}

function literalOf(
  typing: Ref<Typing>,
  t: Type,
): { value: string | bigint | boolean } | undefined {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  return r !== undefined && r.kind === "literal"
    ? { value: r.value }
    : undefined;
}

function baseOf(typing: Ref<Typing>, t: Type): Type {
  if (literalOf(typing, t) !== undefined)
    return typing.baseOf(t as LiteralType);
  return typeof t !== "string" && typing.kindOf(t) === "pattern" ? "string" : t;
}
