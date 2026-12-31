import type { LocalId } from "./arenas.fsh";
import type { CompileError } from "./diag.fsh";
import type { Expr } from "./parser.fsh";
import type { Tables, Kind, Verdict } from "./compilation.fsh";
import {
  EMBEDDED,
  TypeSet,
  isInteger,
  isNumeric,
  range,
  type LiteralType,
  type ParamRecord,
  type ParamType,
  type RefType,
  type Type,
  type TypeMap,
  type Typing,
  type UnionType,
} from "./typing.fsh";
import { NodeMap } from "./nodes.fsh";
import { cloneExpr } from "./rebuild.fsh";

// Narrowing: what a condition proves about a variable's type, for the code it guards. A union
// narrows to the members a check leaves, and reading the variable there gives that narrower
// type, which codegen takes out of the union. A field path narrows too, keyed by its root's id or
// `this` and its field names, as `3.next.value`, until something could change it.

// A binding is keyed by its id, written as a string, so both kinds of key share one table.
export type Facts = Map<string, Type>;
export const bindingKey = (id: LocalId): string => String(id);
// Whether a string is one or more ASCII digits.
export function isDigits(s: string): boolean {
  if (s.length === 0) return false;
  for (let i: usize = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c < 48 || c > 57) return false;
  }
  return true;
}
// Whether a key is a field path's, or `this` as the root of some, rather than a binding's.
export const isPath = (key: string): boolean => !isDigits(key);
export type Guard = { yes: Facts; no: Facts };
// That a check found an interface's optional method on a value is kept under a key below the
// value's, so a change to the value forgets it. The type stored there only marks it.
export const presentKey = (root: string, name: string): string =>
  `${root}.${name}()`;

// What `typeof` says for a value of each type. Every sized number is "number", as in
// TypeScript, every function or stored callable "function", and every object and instance "object".
export function category(typing: Ref<Typing>, t: Type): string {
  if (isNumeric(t)) return "number";
  if (t === "null") return "undefined";
  if (typeof t === "string") return t;
  const r = typing.rec(t);
  if (r.kind === "brand") return category(typing, r.base);
  if (r.kind === "literal")
    return typeof r.value === "string"
      ? "string"
      : typeof r.value === "boolean"
        ? "boolean"
        : "number";
  if (r.kind === "pattern") return "string";
  if (
    r.kind === "closure" ||
    r.kind === "function" ||
    (r.kind === "dyn" && typing.callableOf.has(r.of))
  )
    return "function";
  return "object";
}

export function ofKind(typing: Ref<Typing>, t: Type, kind: Kind): boolean {
  const held = typing.unfold(t);
  if (typeof held === "string") return false;
  const r = typing.rec(held);
  if (kind === "Promise")
    return r.kind === "dyn" && typing.promiseElement(r.of) !== undefined;
  if (kind === "Error")
    return r.kind === "ref" ? isError(typing, r.to) : isError(typing, held);
  if (kind === "RawJSON") {
    const c = r.kind === "ref" ? typing.unfold(r.to) : held;
    if (typeof c === "string") return false;
    const rc = typing.rec(c);
    return rc.kind === "class" && rc.raw === true;
  }
  if (kind === "Array") return r.kind === "array";
  if (r.kind === "map") return r.set === (kind === "Set");
  // A class extending Map or Set is one, itself or through its bases.
  let c: Type | undefined = r.kind === "ref" ? typing.unfold(r.to) : held;
  while (c !== undefined && typeof c !== "string") {
    const x = typing.rec(c);
    if (x.kind !== "class") return false;
    const inner = x.fields.find((f) => f.name === EMBEDDED);
    if (inner !== undefined) return ofKind(typing, inner.type, kind);
    c = x.base;
  }
  return false;
}

// Whether a type is one `Error.isError` holds for: std's Error, or a class extending it, as std's
// other Error classes do.
export function isError(typing: Ref<Typing>, t: Type): boolean {
  let c: Type | undefined = t;
  while (c !== undefined && typeof c !== "string") {
    const r = typing.rec(c);
    if (r.kind !== "class") return false;
    if (r.name === "Error" && r.generic === undefined) return true;
    c = r.base;
  }
  return false;
}

// The names a `typeof` comparison can check for, and for a JsValue, all JS gives.
export const TYPEOF = new Set([
  "number",
  "boolean",
  "string",
  "bigint",
  "symbol",
  "object",
  "function",
  "undefined",
]);
export const JS_TYPEOF = new Set([
  "number",
  "boolean",
  "string",
  "object",
  "undefined",
  "function",
  "bigint",
  "symbol",
]);

// The operand of `typeof x === "name"` or `"name" !== typeof x`, and the name, if `e` is one.
// `chains` are the tests standing in for a `typeof` read as a value, as `typeofChains` says.
export function typeofTest(
  chains: Ref<Set<usize>>,
  e: Ref<Expr>,
): { operand: Expr; name: Expr } | undefined {
  if (e.kind !== "binary" || (e.op !== "===" && e.op !== "!=="))
    return undefined;
  const left = typeofOperand(chains, e.left);
  if (left !== undefined) return { operand: left, name: cloneExpr(e.right) };
  const right = typeofOperand(chains, e.right);
  if (right !== undefined) return { operand: right, name: cloneExpr(e.left) };
  return undefined;
}

// What `typeof` is applied to in `e`, as written or as the chain of tests a generic body's own
// check left in its place.
function typeofOperand(
  chains: Ref<Set<usize>>,
  e: Ref<Expr>,
): Expr | undefined {
  if (e.kind === "unary" && e.op === "typeof") return cloneExpr(e.operand);
  if (
    e.kind === "conditional" &&
    chains.has(e.id) &&
    e.cond.kind === "binary" &&
    e.cond.left.kind === "unary"
  )
    return cloneExpr(e.cond.left.operand);
  return undefined;
}

// The value a literal expression writes, if it is one.
export function literalValue(
  e: Ref<Expr>,
): string | bigint | boolean | undefined {
  if (e.kind === "string" || e.kind === "bool" || e.kind === "int")
    return e.value;
  if (e.kind === "unary" && e.op === "-" && e.operand.kind === "int")
    return -e.operand.value;
  return undefined;
}

// What a condition's check asks of each member of the type it splits: whether it fits a type
// predicate's, a recorded `in` verdict, a collection's kind, a class, a `typeof` name, being
// empty, being a literal, or having a field of a literal or an empty field.
type Test =
  | { kind: "fits"; type: Type }
  | { kind: "pattern"; type: Type }
  | { kind: "keyed"; verdicts: TypeMap<Type, Verdict> }
  | { kind: "of"; of: Kind }
  | { kind: "instance"; of: Type | undefined }
  | { kind: "category"; name: string }
  | { kind: "null" }
  | { kind: "literal"; value: string | bigint | boolean }
  | {
      kind: "field";
      name: string;
      optional: boolean;
      value: string | bigint | boolean;
    }
  | { kind: "emptyField"; name: string; optional: boolean };

// What narrowing needs from the body it checks: each expression's type and binding as checked,
// which variables may narrow, the key a field path narrows under, and a type predicate's call.
export interface GuardHost {
  tables(this: Mut<this>): Mut<Tables>;
  typeChecked(e: Ref<Expr>): Type | undefined;
  localRead(e: Ref<Expr>): LocalId | undefined;
  // What the variable or narrowed field `e` reads is declared as.
  declaredAs(this: Mut<this>, e: Ref<Expr>): Type | undefined;
  // A type an earlier check of a generic body gave, as this instance has it.
  /** @throws {CompileError} */
  typeHere(this: Mut<this>, t: Type): Type;
  factOf(key: string): Type | undefined;
  narrowableId(this: Mut<this>, lId: LocalId): boolean;
  // Whether a narrowed variable compared with what it can't be is read here as declared.
  readDeclared(e: Ref<Expr>): boolean;
  /** @throws {CompileError} */
  pathKey(this: Mut<this>, e: Ref<Expr>): string | undefined;
  // What a call of a function with a type predicate proves: which argument is narrowed, and to
  // what, or for `asserts c`, which argument holds; and whether it is an assertion.
  /** @throws {CompileError} */
  predicate(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
  ): { index: usize; type: Type | undefined; asserts: boolean } | undefined;
  // The narrowed array type an `every` call proves for its receiver when it returns true.
  everyNarrow(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
  ): Type | undefined;
  // Whether code under `side`, an answer of a predicate that leaves nothing of a type argument,
  // needs the value to be what the answer says, as `sideOf` names it.
  needsAnswer(this: Mut<this>, side: string): boolean;
  assumeFacts(this: Mut<this>, proven: Facts): void;
  forgetFacts(this: Mut<this>): void;
  // Notes whether a type predicate's true and false answers narrow, which codegen then checks,
  // and where a type argument leaves one answer that can be right, whether that is true.
  predicateNarrows(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
    index: usize,
    type: Type,
    yes: boolean,
    no: boolean,
    holds: boolean | undefined,
    found: Type | undefined,
    left: Type | undefined,
    wider: boolean,
    also: Type | undefined,
    converts: boolean,
  ): void;
  // The same for a `this is T` method called on a union of classes, noted on each arm's call.
  /** @throws {CompileError} */
  receiverNarrows(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "match" }>>,
    type: Type,
    yes: boolean,
    no: boolean,
  ): void;
}

// What a condition proves when it is true and when it is false.
/** @throws {CompileError} */
export function guard<H extends GuardHost>(
  host: Mut<H>,
  written: Ref<Expr>,
): Guard {
  const peeked = host.tables().rewrites.getExpr(written.id);
  const e: Ref<Expr> = peeked !== undefined ? peeked : written;
  // `isFish(x)` with `x is Fish` leaves x's members that are a Fish, and when false the rest.
  const proved = e.kind === "call" ? host.predicate(e) : undefined;
  if (
    proved !== undefined &&
    e.kind === "call" &&
    proved.index < e.args.length
  ) {
    // An assertion's call returns only when it holds, so it proves nothing for "no".
    if (proved.type === undefined)
      return { yes: guard(host, e.args[proved.index]!).yes, no: new Map() };
    let facts = split(
      host,
      e.args[proved.index]!,
      { kind: "fits", type: proved.type! },
      true,
      proved.type!,
      e.start,
    );
    host.predicateNarrows(
      e,
      proved.index,
      proved.type!,
      narrows(facts.yes),
      !proved.asserts && narrows(facts.no),
      holdsNever(facts.yes) ? false : holdsNever(facts.no) ? true : undefined,
      leftBy(facts.yes),
      leftBy(facts.no),
      // Only what a yes leaves beyond the type is noted beside a doubt of it.
      narrows(facts.yes) &&
        [...facts.yes.keys()].some((k) => suspectOf(k) !== undefined),
      saidBy(facts.yes),
      [...facts.yes.keys()].some(
        (k) => suspectOf(k)?.endsWith(CONVERTED) === true,
      ),
    );
    const about = placeOf(facts.yes);
    if (about !== undefined) facts.yes.set(toldKey(about, e.id), "void");
    return proved.asserts ? { yes: facts.yes, no: new Map() } : facts;
  }
  // `xs.every(cb)` with an explicit or inferred element predicate narrows `xs` to the narrowed
  // array type when true, and proves nothing when false.
  if (
    e.kind === "call" &&
    e.callee.kind === "member" &&
    e.callee.name === "every" &&
    !e.callee.optional
  ) {
    const narrowed = host.everyNarrow(e);
    if (narrowed !== undefined && e.callee.object.kind === "ident") {
      const localId = host.localRead(e.callee.object);
      if (localId !== undefined && host.narrowableId(localId)) {
        const k = bindingKey(localId);
        return {
          yes: new Map<string, Type>([
            [k, narrowed],
            [everyKey(k), "void"],
          ]),
          no: new Map(),
        };
      }
    }
  }
  // `pet.isFish()` on a union of classes whose methods say `this is Fish` is a match on pet, and
  // narrows it as `isFish(pet)` would.
  const proves =
    e.kind === "match" ? host.tables().thisPredicates.get(e.id) : undefined;
  if (proves !== undefined && e.kind === "match") {
    const onThis = host.typeHere(proves);
    const facts = split(
      host,
      e.subject,
      { kind: "fits", type: onThis },
      true,
      onThis,
      e.start,
    );
    host.receiverNarrows(e, onThis, narrows(facts.yes), narrows(facts.no));
    return facts;
  }
  // `s matches T` leaves s's members that are a T, a plain string becoming one, and when false the
  // members that aren't.
  const pattern = host.tables().patternTests.get(e);
  if (pattern !== undefined && (e.kind === "call" || e.kind === "matches"))
    return split(
      host,
      e.kind === "call" ? e.args[0]! : e.expr,
      { kind: "pattern", type: pattern },
      true,
    );
  if (e.kind === "unary" && e.op === "!") {
    const inner = guard(host, e.operand);
    return { yes: inner.no, no: inner.yes };
  }
  const presence = host.tables().presenceTests.get(e);
  if (presence !== undefined) {
    const root = host.pathKey(presence.object);
    if (root === undefined) return nothing();
    const there: Facts = new Map([
      [presentKey(root, presence.name), "boolean"],
    ]);
    return presence.when
      ? { yes: there, no: new Map() }
      : { yes: new Map(), no: there };
  }
  const keyed = host.tables().keyTests.get(e);
  if (keyed !== undefined && e.kind === "binary")
    return split(host, e.right, { kind: "keyed", verdicts: keyed }, true);
  const kind = host.tables().kindTests.get(e);
  if (kind !== undefined) {
    if (e.kind === "call")
      return split(host, e.args[0]!, { kind: "of", of: kind }, true);
    if (e.kind === "binary")
      return split(host, e.left, { kind: "of", of: kind }, true);
  }
  if (e.kind === "member") {
    const t = host.typeChecked(e);
    if (
      t !== undefined &&
      t !== "never" &&
      host.tables().typing.fits(t, "boolean")
    ) {
      const value = true;
      if (host.pathKey(e) !== undefined) {
        const own = split(host, e, { kind: "literal", value }, true);
        const whole = split(
          host,
          e.object,
          { kind: "field", name: e.name, optional: e.optional, value },
          true,
        );
        return {
          yes: fieldOf(host.tables().typing, own.yes, whole.yes),
          no: fieldOf(host.tables().typing, own.no, whole.no),
        };
      }
      return split(
        host,
        e.object,
        { kind: "field", name: e.name, optional: e.optional, value },
        true,
      );
    }
  }
  if (e.kind !== "binary") return nothing();
  if (e.op === "&&" || e.op === "||") {
    const a = guard(host, e.left);
    // The right side is asked about what the left has already left.
    const known: Facts = new Map([...(e.op === "&&" ? a.yes : a.no)]);
    host.assumeFacts(known);
    const b = guard(host, e.right);
    host.forgetFacts();
    // `a && b` is true when both are, and false when either is; `||` the other way round.
    const late =
      e.op === "&&"
        ? after(host.tables().typing, a.yes, b.no)
        : after(host.tables().typing, a.no, b.yes);
    return e.op === "&&"
      ? {
          yes: both(host.tables().typing, a.yes, b.yes),
          no: either(host.tables().typing, a.no, late),
        }
      : {
          yes: either(host.tables().typing, a.yes, late),
          no: both(host.tables().typing, a.no, b.no),
        };
  }
  if (e.op === "instanceof") {
    const c = host.typeChecked(e.right);
    return split(host, e.left, { kind: "instance", of: c }, true, c);
  }
  if (e.op !== "===" && e.op !== "!==") return nothing();
  const test = typeofTest(host.tables().typeofChains, e);
  if (test !== undefined) {
    const name = test.name.kind === "string" ? test.name.value : undefined;
    const localId =
      test.operand.kind === "ident" ? host.localRead(test.operand) : undefined;
    // A JsValue that is a string, number or boolean is read as a Fish one where that is known.
    const read = name !== undefined ? jsRead(name) : undefined;
    const tested = host.typeChecked(test.operand);
    const plainJs =
      tested !== undefined && host.tables().typing.holdsPlainJs(tested);
    if (
      localId !== undefined &&
      read !== undefined &&
      plainJs &&
      host.narrowableId(localId)
    ) {
      const facts: Guard = {
        yes: new Map([[bindingKey(localId), read]]),
        no: new Map(),
      };
      return e.op === "===" ? facts : { yes: facts.no, no: facts.yes };
    }
    if (localId !== undefined && plainJs) return nothing();
    return name !== undefined && name !== ""
      ? split(
          host,
          test.operand,
          { kind: "category", name },
          e.op === "===",
          unknownRead(name),
        )
      : nothing();
  }
  const fromLeft = compared(host, e.left, e.right, e.op === "===");
  if (fromLeft !== undefined) return fromLeft;
  const fromRight = compared(host, e.right, e.left, e.op === "===");
  if (fromRight !== undefined) return fromRight;
  return nothing();
}

// What comparing `subject` with `other` proves, if `other` is empty or a literal.
/** @throws {CompileError} */
function compared<H extends GuardHost>(
  host: Mut<H>,
  subject: Ref<Expr>,
  other: Ref<Expr>,
  positive: boolean,
): Guard | undefined {
  // `x === null` leaves x's empty member, and `x !== null` the rest. `x.error === null` also
  // leaves x's members whose `error` may be empty, as a literal field check does.
  const empty =
    other.kind === "null" ||
    (other.kind === "ident" &&
      other.name === "undefined" &&
      host.localRead(other) === undefined);
  if (empty && subject.kind === "ident")
    return split(host, subject, { kind: "null" }, positive, "null");
  if (empty && subject.kind === "member") {
    const own = split(host, subject, { kind: "null" }, positive, "null");
    const whole = split(
      host,
      subject.object,
      { kind: "emptyField", name: subject.name, optional: subject.optional },
      positive,
    );
    if (host.pathKey(subject) !== undefined)
      return {
        yes: fieldOf(host.tables().typing, own.yes, whole.yes),
        no: fieldOf(host.tables().typing, own.no, whole.no),
      };
    return {
      yes: both(host.tables().typing, own.yes, whole.yes),
      no: both(host.tables().typing, own.no, whole.no),
    };
  }
  const value = literalValue(other);
  if (value === undefined) return undefined;
  // `x === "up"` leaves x's member for that literal. `x.kind === "up"` leaves the members
  // whose `kind` is that literal, and any whose `kind` might be; a field of an object or a class
  // is a path that narrows itself. Through `?.`, an empty object has no `kind` to match.
  if (subject.kind === "ident")
    return split(host, subject, { kind: "literal", value }, positive);
  if (subject.kind === "member" && host.pathKey(subject) !== undefined) {
    // A path's object narrowed to its last member is still ruled out by a check its field fails.
    const own = split(host, subject, { kind: "literal", value }, positive);
    const whole = split(
      host,
      subject.object,
      { kind: "field", name: subject.name, optional: subject.optional, value },
      positive,
    );
    return {
      yes: fieldOf(host.tables().typing, own.yes, whole.yes),
      no: fieldOf(host.tables().typing, own.no, whole.no),
    };
  }
  if (subject.kind === "member")
    return split(
      host,
      subject.object,
      { kind: "field", name: subject.name, optional: subject.optional, value },
      positive,
    );
  return undefined;
}

// Splits a narrowable variable's or field path's members by whether a check holds for them. An
// `unknown`'s members aren't known while checking, so a check that proves it holds `unknownTo`
// narrows it to that, and its failing leaves it as it was.
/** @throws {CompileError} */
function split<H extends GuardHost>(
  host: Mut<H>,
  subject: Ref<Expr>,
  test: Test,
  positive: boolean,
  unknownTo?: Type,
  at?: usize,
): Guard {
  const localId =
    subject.kind === "ident" ? host.localRead(subject) : undefined;
  const key =
    localId !== undefined && host.narrowableId(localId)
      ? bindingKey(localId)
      : subject.kind === "member"
        ? host.pathKey(subject)
        : undefined;
  const written = host.typeChecked(subject);
  if (key === undefined || written === undefined) return nothing();
  // Read as declared to be compared with `null`, which a check has left out, it stays as it was.
  const before =
    test.kind === "null" && host.readDeclared(subject)
      ? host.factOf(key)
      : undefined;
  if (
    before !== undefined &&
    !membersOf(host.tables().typing, before).includes("null")
  ) {
    const same: Facts = new Map([[key, before]]);
    const never: Facts = new Map([[key, "never"]]);
    return positive ? { yes: never, no: same } : { yes: same, no: never };
  }
  const checked = borrowedOption(host.tables().typing, written) ?? written;
  // What earlier checks left of an Option read as declared, as `widelyLent` says.
  const holder = host.tables().typing.optionRef(checked);
  const known =
    holder !== undefined && !host.tables().typing.rec(holder).mutable
      ? host.factOf(key)
      : undefined;
  const type =
    known !== undefined && host.tables().typing.widelyLent(known)
      ? known
      : checked;
  // A reference narrows to a reference to fewer members; a mutable one only to a single
  // member, which it can point to inside the union. What an Option of a reference points to is
  // looked at too, apart from whether it is empty, which `x === null` asks alone.
  const option =
    test.kind === "null" || test.kind === "fits" || test.kind === "pattern"
      ? undefined
      : host.tables().typing.optionRef(type);
  const whole = option ?? type;
  const t =
    typeof whole === "string" ? undefined : host.tables().typing.rec(whole);
  const ref = t !== undefined && t.kind === "ref" ? t : undefined;
  // A type parameter bounded by a union or primitive splits as what it stands for.
  const read = ref !== undefined ? ref.to : type;
  const p =
    typeof read === "string" ? undefined : host.tables().typing.rec(read);
  const held =
    p !== undefined &&
    p.kind === "param" &&
    p.concrete !== undefined &&
    p.bound === undefined
      ? p.within === true
        ? p.concrete
        : host.tables().typing.lowerKeepingBrands(read)
      : read;
  const h =
    typeof held === "string" ? undefined : host.tables().typing.rec(held);
  // Where a type argument is `unknown`, so is a union holding its parameter.
  const unknown =
    (h !== undefined && h.kind === "unknown") ||
    (test.kind !== "null" &&
      membersOf(host.tables().typing, held).some((m) =>
        standsForUnknown(host.tables().typing, m),
      ));
  if (unknown) {
    if (
      unknownTo === undefined ||
      (option !== undefined && unknownTo === "null")
    )
      return nothing();
    // A number may be held as another kind, and a value of a type with several members as any one,
    // so a mutable reference to either can't point at it.
    const alone =
      unknownTo !== "f64" && host.tables().typing.kindOf(unknownTo) !== "union";
    keepsPlain(host.tables().typing, unknownTo, held);
    const facts: Guard = {
      yes: new Map([
        [
          key,
          ref !== undefined
            ? host.tables().typing.refType(unknownTo, ref.mutable && alone)
            : unknownTo,
        ],
      ]),
      no: new Map(),
    };
    return positive ? facts : { yes: facts.no, no: facts.yes };
  }
  // A member that holds itself stands for its own members, which the check may tell apart.
  let members: Type[] = [];
  const noted = host.factOf(argumentKey(key));
  const source = argumentIn(host.tables().typing, read, noted);
  const notedRest = asksKind(test) ? host.factOf(restKey(key)) : undefined;
  const remaining = restIn(host.tables().typing, read, notedRest);
  const all =
    test.kind === "fits"
      ? argumentMembers(
          host.tables().typing,
          source !== undefined ? source : held,
          p?.kind === "param" ? undefined : remaining?.left.slice(),
        )
      : membersOf(host.tables().typing, held);
  const within = remaining !== undefined && remaining.within;
  const among =
    remaining !== undefined && !within && p?.kind === "param"
      ? all.filter((m) => remaining.left.includes(m))
      : all;
  for (const m of among) {
    const inner = host.tables().typing.unfold(m);
    const r =
      inner === m || typeof inner === "string"
        ? undefined
        : host.tables().typing.rec(inner);
    if (r === undefined || r.kind !== "union") {
      members.push(m);
      continue;
    }
    let verdicts = new Set<string>();
    for (const x of r.members)
      verdicts.add(verdict(host.tables().typing, test, x));
    if (verdicts.size > 1) for (const x of r.members) members.push(x);
    else members.push(m);
  }
  // What a generic body finds of its own `T` is still a `T`.
  if (p?.kind === "param" && p.within === true)
    for (const m of members) host.tables().typing.takesAs(read as ParamType, m);
  const valued = byWorth(host.tables().typing, members, test);
  // A check that rules out every member leaves the branch unreachable, as `never`. A wider
  // member, such as `string` for `x === "hi"`, may still hold the literal, so it rules nothing out,
  // and neither does a check on a type parameter a generic definition has yet to fill in.
  let wider = false;
  if (test.kind === "literal")
    for (const m of members)
      if (holds(host.tables().typing, m, test.value)) wider = true;
  // A JsValue may be any JS value, so no check rules it out.
  for (const m of members)
    if (host.tables().typing.holdsPlainJs(m)) wider = true;
  const open =
    p !== undefined &&
    p.kind === "param" &&
    (held === read || p.within === true);
  // A type predicate answers as it runs, whatever fits its type, so neither answer rules anything
  // out, and a value none of whose members the answer leaves reads as before.
  const ruledOut = !open && !wider && test.kind !== "fits";
  // Where the definition is checked, a side the checks before leave nothing for is read as if they
  // hadn't been made, though no code there runs.
  const alone = p?.kind === "param";
  const noYes =
    within &&
    emptied(host.tables().typing, members, test, "no", remaining!, alone);
  const noNo =
    within &&
    emptied(host.tables().typing, members, test, "yes", remaining!, alone);
  const forYes = noYes ? undefined : remaining?.left.slice();
  const asked = members.filter((m) => !valued.read.includes(m));
  const able =
    test.kind === "fits" && p !== undefined && p.kind === "union"
      ? couldFit(host.tables().typing, asked, test, forYes?.slice())
      : amongLeft(asked, alone && within ? forYes?.slice() : undefined);
  const forNo = noNo ? undefined : remaining?.left.slice();
  // What an earlier check left several members of is still where a `Mut` declared points.
  const declared = host.declaredAs(subject);
  const from = host.tables().typing.recOf(declared);
  const heldIn = from?.kind === "ref" ? from.to : declared;
  const readOut = host.tables().typing.isUnknown(heldIn) ? heldIn : undefined;
  const mutable =
    ref !== undefined
      ? ref.mutable || (from?.kind === "ref" && from.mutable)
      : undefined;
  const sourceUnion =
    h !== undefined &&
    h.kind === "union" &&
    members.length === h.members.length &&
    test.kind !== "pattern" &&
    members.every((m, idx) => m === h.members[idx as usize]!) &&
    !h.members.some((m) => host.tables().typing.kindOf(m) === "param")
      ? (held as UnionType)
      : undefined;
  const yes = kept(
    host.tables().typing,
    able,
    test,
    valued.near,
    "no",
    key,
    mutable,
    readOut,
    ruledOut,
    option,
    forYes,
    able.length === members.length ? sourceUnion : undefined,
  );
  const noSourceUnion =
    alone && within && forNo !== undefined ? undefined : sourceUnion;
  const no = kept(
    host.tables().typing,
    amongLeft(members, alone && within ? forNo?.slice() : undefined),
    test,
    valued.near,
    "yes",
    key,
    mutable,
    readOut,
    ruledOut,
    option,
    forNo,
    noSourceUnion,
  );
  // A type parameter none of whose members are left is none of what the value may be.
  const spent =
    remaining !== undefined && !within && remaining.left.length === 0;
  const possible = spent
    ? members.filter((m) => host.tables().typing.kindOf(m) !== "param")
    : members.slice();
  let left = asDefined(
    host.tables().typing,
    yes,
    source ?? read,
    possible,
    test,
    "no",
    key,
    ref?.mutable,
  );
  let rest = asDefined(
    host.tables().typing,
    no,
    source ?? read,
    possible,
    test,
    "yes",
    key,
    ref?.mutable,
  );
  if (source !== undefined && option === undefined) {
    noteArgument(host.tables().typing, left, source, test, "no", key);
    noteArgument(host.tables().typing, rest, source, test, "yes", key);
  }
  if (noYes && left.has(key)) left.set(goneKey(key), "never");
  if (noNo && rest.has(key)) rest.set(goneKey(key), "never");
  if (asksKind(test) && option === undefined) {
    noteRest(
      host.tables().typing,
      left,
      test,
      "no",
      key,
      remaining?.left.slice(),
    );
    noteRest(
      host.tables().typing,
      rest,
      test,
      "yes",
      key,
      remaining?.left.slice(),
    );
  }
  if (
    test.kind === "fits" &&
    !open &&
    (source === undefined || p?.kind === "param") &&
    readOut !== undefined
  ) {
    const equal = byValue(host.tables().typing, members, test);
    if (equal !== undefined) host.tables().typing.readsOthers = true;
    // What it reads may be held as another member, so a mutable reference can't point at it.
    const lent = ref !== undefined ? false : undefined;
    const part = matchedIn(host.tables().typing, members, test.type);
    const said: Type =
      lent === undefined ? part : host.tables().typing.refType(part, false);
    if (equal !== undefined && equal.narrower)
      left = new Map([
        [key, readAs(host.tables().typing, equal.left, lent)],
        [saidKey(key), said],
        [beforeKey(key), type],
      ]);
    // One left as it was is only checked where some code reads it as the predicate's type.
    else if (equal !== undefined && left.size === 0 && at !== undefined)
      left = host.needsAnswer(sideOf(at, "yes"))
        ? new Map([
            [key, type],
            [saidKey(key), said],
          ])
        : new Map([[suspectKey(key, sideOf(at, "yes")), "void"]]);
  }
  let into: Type[] = [];
  if (
    test.kind === "fits" &&
    at !== undefined &&
    !open &&
    (source === undefined || p?.kind === "param") &&
    option === undefined &&
    readOut === undefined
  )
    into = convertedBy(host.tables().typing, members, test.type);
  const asHeld =
    test.kind === "fits" && into.length > 0
      ? heldAsOne(host.tables().typing, members, test.type, into)
      : undefined;
  // What a brand turned into another kind of number is read as where that kind doesn't do.
  let literal: Facts = new Map();
  // A brand may equal a literal of its base where no member checks before left is one. It is still
  // the brand, and a literal where one is wanted, so the answer is checked only then.
  if (
    test.kind === "fits" &&
    at !== undefined &&
    readOut === undefined &&
    option === undefined &&
    valued.stay.length === 0 &&
    !members.some((m) => host.tables().typing.fits(m, test.type))
  ) {
    const { brands, equal } = brandedAs(
      host.tables().typing,
      members,
      test.type,
    );
    if (equal.length > 0) {
      host.tables().typing.readsOthers = true;
      const lent = ref !== undefined ? false : undefined;
      const said = readAs(host.tables().typing, equal, lent);
      // What a type parameter's definition read as the literals is read so for its argument too.
      const defined = left.has(definedKey(key));
      const brand =
        brands.length === members.length
          ? type
          : readAs(host.tables().typing, brands, lent);
      const equals: Facts = new Map([
        [key, defined ? said : brand],
        [saidKey(key), said],
        [beforeKey(key), brand],
      ]);
      if (into.length > 0) literal = equals;
      else if (host.needsAnswer(sideOf(at, "yes"))) left = equals;
      else left = new Map([[suspectKey(key, sideOf(at, "yes")), "void"]]);
    }
  }
  if (test.kind === "fits" && at !== undefined) {
    const taken: Type[] =
      open ||
      (source !== undefined && p?.kind !== "param") ||
      option !== undefined ||
      readOut !== undefined
        ? []
        : takenBy(host.tables().typing, members, test.type).filter(
            (m) => !valued.stay.includes(m),
          );
    const fitting: Type[] =
      taken.length > 0 || into.length > 0
        ? members.filter(
            (m) =>
              valued.stay.includes(m) ||
              valued.near.includes(m) ||
              host.tables().typing.fits(m, test.type),
          )
        : [];
    const adds =
      fitting.length > 0 && into.some((m) => !fitting.includes(m)) ? WIDER : "";
    // Beside a number of a brand's own base, which a yes leaves, one of another kind is turned
    // into the brand.
    const branded =
      into.length > 0 &&
      taken.length > 0 &&
      taken.every((m) => {
        const made = turnedInto(host.tables().typing, m, test.type);
        return (
          made !== undefined &&
          host.tables().typing.lower(made) === host.tables().typing.lower(m)
        );
      });
    // Code that can't take the kind named may take the kinds held, as `-v` can't take a `u8`.
    const given: Type[] =
      into.length > 0 && fitting.length === 0 && !branded
        ? members.filter(
            (m) =>
              taken.includes(m) ||
              turnedInto(host.tables().typing, m, test.type) !== undefined,
          )
        : [];
    const fewer = given.length > taken.length && given.length < members.length;
    // A brand read as the literals it equals is one reading more.
    const end = literal.size > 0 ? "" : LAST;
    const turned = `${sideOf(at, "yes")}${fewer ? "" : end}${adds}${CONVERTED}`;
    const asGiven = `${sideOf(at, "yes")}${end}!${CONVERTED}`;
    const last = into.length > 0 ? "" : LAST;
    // Reading only what the type takes would leave out a number the answer turns into another kind.
    // `number` takes any as itself, where another type taking one by a literal doesn't.
    const whole = !members.some((m) => {
      if (fitting.includes(m)) return false;
      const made = turnedInto(host.tables().typing, m, test.type);
      if (made === undefined) return false;
      return (
        !taken.includes(m) ||
        (made !== "f64" &&
          host.tables().typing.lower(made) !== host.tables().typing.lower(m))
      );
    });
    // One the type takes beside others that are of it is read with them, unless some code needs
    // only those: then the answer panics for it.
    const numbers = taken.every(
      (m) =>
        fitting.includes(m) ||
        turnedInto(host.tables().typing, m, test.type) === "f64",
    )
      ? NUMBERS
      : "";
    const beside = `${sideOf(at, "yes")}${last}${numbers}${WIDER}`;
    if (
      whole &&
      taken.length > 0 &&
      fitting.length > 0 &&
      !host.needsAnswer(beside)
    ) {
      const read = members.filter(
        (m) => fitting.includes(m) || taken.includes(m),
      );
      left = widened(
        host.tables().typing,
        key,
        read,
        taken,
        test.type,
        beside,
        ref?.mutable,
      );
    }
    // Where some code needs only what is of the type, a number of another kind is turned into one.
    else if (
      (fitting.length > 0 || branded) &&
      !host.needsAnswer(turned) &&
      into.length > 0
    )
      left = converted(
        host.tables().typing,
        key,
        into.slice(),
        turned,
        ref?.mutable,
        asHeld?.slice(),
      );
    // An answer the value's own type rules out leaves it read as before.
    const wrong: Facts = new Map([
      [key, type],
      [goneKey(key), "never"],
    ]);
    if (!open && !wider && members.length > 0) {
      if (left.size === 0 && neverFits(host.tables().typing, possible, test))
        left = new Map([...wrong]);
      if (rest.size === 0 && alwaysFits(host.tables().typing, possible, test))
        rest = new Map([...wrong]);
    }
    if (left.has(goneKey(key))) {
      const own = `${sideOf(at, "yes")}${last}!`;
      if (!host.needsAnswer(sideOf(at, "yes")))
        left = new Map([[suspectKey(key, sideOf(at, "yes")), "void"]]);
      // Some code needs less than the whole, which may be only what the type takes.
      else if (whole && taken.length > 0 && !host.needsAnswer(own))
        left = widened(
          host.tables().typing,
          key,
          taken.slice(),
          taken,
          test.type,
          own,
          ref?.mutable,
        );
      else if (into.length > 0 && !host.needsAnswer(turned))
        left = converted(
          host.tables().typing,
          key,
          into.slice(),
          turned,
          ref?.mutable,
          asHeld?.slice(),
        );
      else if (fewer && !host.needsAnswer(asGiven))
        left = converted(
          host.tables().typing,
          key,
          given.slice(),
          asGiven,
          ref?.mutable,
          undefined,
        );
      else if (literal.size > 0) left = literal;
    }
    if (rest.has(goneKey(key)) && !host.needsAnswer(sideOf(at, "no")))
      rest = new Map([[suspectKey(key, sideOf(at, "no")), "void"]]);
  }
  return positive ? { yes: left, no: rest } : { yes: rest, no: left };
}

// What a yes leaves where it takes members that aren't of its type: `read`, each as itself, or where
// that doesn't do, and all of them were told to be of the type by their values, as the type. Doubted
// as `side` says.
function widened(
  typing: Mut<Typing>,
  key: string,
  read: Type[],
  taken: Ref<Type[]>,
  type: Type,
  side: string,
  mutable: boolean | undefined,
): Facts {
  const part = matchedIn(typing, read, type);
  let left: Facts = new Map([
    [key, readAs(typing, read, mutable)],
    [suspectKey(key, side), "void"],
  ]);
  if (untold(typing, taken, type)) return left;
  typing.readsOthers = true;
  left.set(
    saidKey(key),
    mutable === undefined ? part : typing.refType(part, false),
  );
  return left;
}

// The part of a guard's `type` that overlaps with what earlier checks left in `members`.
function matchedIn(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  type: Type,
): Type {
  const wanted = membersOf(typing, type);
  if (wanted.length <= 1) return type;
  let kept: Type[] = [];
  for (const w of wanted) {
    if (
      members.some(
        (m) =>
          typing.fits(w, m) ||
          typing.fits(m, w) ||
          heldAlike(typing, m, w),
      )
    )
      kept.push(w);
  }
  return kept.length > 0 && kept.length < wanted.length
    ? typing.unionType(kept)
    : type;
}

// Whether some of `taken` isn't told to be of `type` by its value: one can only be told to be a
// literal, or what holds its own numbers or strings.
function untold(typing: Mut<Typing>, taken: Ref<Type[]>, type: Type): boolean {
  const low = typing.lower(type);
  const lowered = membersOf(typing, low);
  return taken.some((m) => {
    const kind = category(typing, m);
    return (
      (kind === "number" && lowered.includes("f64")) ||
      !lowered.some(
        (w) =>
          w === typing.lower(m) ||
          (typing.kindOf(w) === "literal" && category(typing, w) === kind),
      )
    );
  });
}

// Whether `found` is only number literals, for a predicate whose type has any number: a value equal to
// one is of the type, whatever number it is held as.
export function numbersOf(
  typing: Ref<Typing>,
  type: Type,
  found: Type,
): boolean {
  return (
    membersOf(typing, type).includes("f64") &&
    membersOf(typing, found).every(
      (m) => typing.kindOf(m) === "literal" && category(typing, m) === "number",
    )
  );
}

// A type predicate's type with the numbers `found` has beside its own where any number is one of it:
// each is read as itself after a yes.
export function withNumbers(
  typing: Mut<Typing>,
  type: Type,
  found: Type,
): Type {
  let members = membersOf(typing, type);
  if (!members.includes("f64")) return type;
  for (const m of membersOf(typing, found))
    if (isNumeric(typing.plainOf(m)) && !members.includes(m)) members.push(m);
  return typing.unionType(members);
}

// The literals, enum members among them, that a predicate's type has by their value. Beside a member
// that is of the type by itself they are read as that one is (`read`). Where none is they `stay` on
// a yes, and so does what may hold a value of the type (`near`), which a no leaves too.
function byWorth(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
): { read: Type[]; stay: Type[]; near: Type[] } {
  let [read, stay, near]: [Type[], Type[], Type[]] = [[], [], []];
  if (test.kind !== "fits") return { read, stay, near };
  for (const m of members) {
    if (typing.fits(m, test.type) || !typing.literalHolds(m, test.type))
      continue;
    const plain = typing.plainOf(m);
    if (
      members.some(
        (x) => typing.lower(x) === plain && typing.fits(x, test.type),
      )
    )
      read.push(m);
    else stay.push(m);
  }
  for (const m of members)
    if (
      stay.some((x) => typing.plainOf(x) === typing.lower(m)) &&
      typing.mayBeBoth(m, test.type)
    )
      near.push(m);
  return { read, stay, near };
}

// The members that aren't of a predicate's type but that a right answer may still say are: any number
// where the type has `number`, and a number or a string that may equal one of its literals or be one
// of its brands.
function takenBy(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  type: Type,
): Type[] {
  const wanted = membersOf(typing, type);
  return members.filter((m) => {
    const kind = category(typing, m);
    if (kind !== "number" && kind !== "string") return false;
    const what = typing.kindOf(m);
    const takes = wanted.some((w) => {
      if (w === "f64") return kind === "number";
      if (typing.kindOf(w) === "literal") {
        if (what === "literal")
          return (
            typing.rec(m as LiteralType).value ===
            typing.rec(w as LiteralType).value
          );
        return category(typing, w) === kind;
      }
      if (typing.kindOf(w) === "pattern")
        return (
          kind === "string" &&
          (what !== "literal" || typing.literalHolds(m, w))
        );
      if (typing.kindOf(w) !== "brand") return false;
      if (what === "brand")
        return typing.lower(w) === typing.lower(m) && typing.mayBeBoth(m, w);
      const lowered = typing.lower(m);
      return (
        typing.lower(w) === typing.plainOf(lowered) &&
        (what !== "literal" ||
          !typing.toldByValue(w) ||
          typing.literalHolds(m, w))
      );
    });
    return takes && !typing.fits(m, type);
  });
}

// What a yes reads a value as where a number it holds is turned into the kind the predicate's type
// has: the members of the type, those kinds, and the string literals one it holds may equal. None
// where it holds no such number.
function convertedBy(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  type: Type,
): Type[] {
  let read: Type[] = [];
  let turns = false;
  for (const m of members) {
    if (typing.fits(m, type)) {
      read.push(m);
      continue;
    }
    const into = turnedInto(typing, m, type);
    if (into !== undefined) {
      if (typing.lower(into) !== typing.lower(m)) turns = true;
      if (!read.includes(into)) read.push(into);
      for (const w of literalsPast(typing, type, into))
        if (!read.includes(w)) read.push(w);
    } else if (m === "string")
      for (const w of membersOf(typing, type))
        if (typing.kindOf(w) === "literal" && category(typing, w) === m)
          read.push(w);
  }
  // A brand of the kind another member is turned into is read as that kind, for arithmetic on both.
  return turns
    ? read.filter(
        (m) => typing.kindOf(m) !== "brand" || !read.includes(typing.lower(m)),
      )
    : [];
}

// The literals of `type` that a number turned into an `into` can't equal, as 300 beside a `u8`.
function literalsPast(typing: Mut<Typing>, type: Type, into: Type): Type[] {
  const kind = typing.lower(into);
  if (!isInteger(kind)) return [];
  const [min, max] = range(kind);
  return membersOf(typing, type).filter((w) => {
    if (typing.kindOf(w) !== "literal") return false;
    const value = typing.rec(w as LiteralType).value;
    return typeof value === "bigint" && (value < min || value > max);
  });
}

// The kind of number of `type` that one held as `m` is turned into, a brand of that kind where the
// type has only the brand.
function turnedInto(
  typing: Mut<Typing>,
  m: Type,
  type: Type,
): Type | undefined {
  const held = typing.lower(m);
  const into = typing.numberInto(held, type);
  if (into !== undefined || !isNumeric(held)) return into;
  const low = typing.lower(type);
  const base = membersOf(typing, low).includes(held)
    ? held
    : typing.numberInto(held, low);
  return membersOf(typing, type).find(
    (w) => typing.kindOf(w) === "brand" && typing.lower(w) === base,
  );
}

// The members a yes leaves as they are held, for code that takes the number held and not the one it
// is turned into. None where they have several kinds of number, as one may not be exactly the other.
function heldAsOne(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  type: Type,
  into: Ref<Type[]>,
): Type[] | undefined {
  const held = members.filter(
    (m) => typing.fits(m, type) || turnedInto(typing, m, type) !== undefined,
  );
  const numbers = held.filter((m) => category(typing, m) === "number");
  return numbers.length === 1 &&
    isNumeric(numbers[0]!) &&
    held.length === into.length
    ? held
    : undefined;
}

// What a yes leaves read as `into`, or as `held` where that doesn't do, doubted as `side` says. A
// number turned into one is a value of its own, so no mutable reference points at it.
function converted(
  typing: Mut<Typing>,
  key: string,
  into: Type[],
  side: string,
  mutable: boolean | undefined,
  held: Type[] | undefined,
): Facts {
  const lent = mutable === undefined ? undefined : false;
  let left: Facts = new Map([
    [key, readAs(typing, into, lent)],
    [suspectKey(key, side), "void"],
  ]);
  if (held !== undefined) {
    typing.readsOthers = true;
    left.set(beforeKey(key), readAs(typing, held, lent));
  }
  return left;
}

// The brands among `members` that may equal a literal of `type`, and those literals.
function brandedAs(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  type: Type,
): { brands: Type[]; equal: Type[] } {
  let brands: Type[] = [];
  let equal: Type[] = [];
  for (const w of membersOf(typing, type))
    for (const m of members)
      if (
        typing.kindOf(w) === "literal" &&
        typing.kindOf(m) === "brand" &&
        category(typing, w) === category(typing, m)
      ) {
        if (!brands.includes(m)) brands.push(m);
        if (!equal.includes(w)) equal.push(w);
      }
  return { brands, equal };
}

// What a predicate's "yes" leaves of an `unknown` that checks before left as `members`, where some
// of it may equal one of the predicate's literals, numbers or strings without being its type, as a
// `number` may be a `Code`, and whether that is less than before. An `unknown` is read, and the
// answer checked, by value.
function byValue(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
): { left: Type[]; narrower: boolean } | undefined {
  if (test.kind !== "fits") return undefined;
  const wanted = membersOf(typing, test.type);
  let left: Type[] = [];
  let narrower = false;
  let fewer = false;
  let found = false;
  // A string alone stays one, as an enum's member has none of a string's methods.
  let alone = true;
  for (const m of members) if (typing.fits(m, test.type)) alone = false;
  let branded = false;
  for (const w of wanted)
    if (typing.kindOf(w) === "brand" && isNumeric(typing.lower(w)))
      branded = true;
  for (const m of members) {
    if (typing.fits(m, test.type)) {
      if (!left.includes(m)) left.push(m);
      continue;
    }
    if (typing.kindOf(m) === "param") continue;
    // A number is held as its brands are, so it may be any of them, and is still a number.
    if (
      branded &&
      isNumeric(typing.lower(m)) &&
      typing.kindOf(m) !== "literal"
    ) {
      found = true;
      narrower = true;
      left.push(m);
      continue;
    }
    let ruledOut = true;
    for (const w of wanted) {
      // A brand that is a member already is the one meant, not a literal beside it.
      const kept = typing.kindOf(w) === "brand" && members.includes(w);
      if (kept && typing.kindOf(m) === "literal") continue;
      const x = equalIn(typing, m, w, alone);
      if (x === undefined) continue;
      found = true;
      ruledOut = false;
      if (x !== m || !alone || category(typing, m) === "number")
        narrower = true;
      if (!left.includes(x)) left.push(x);
    }
    if (ruledOut) fewer = true;
  }
  // A string left as one is read as before, so that it may still be compared with a member.
  if (fewer && !left.includes("string")) narrower = true;
  return found ? { left, narrower } : undefined;
}

// What a value of type `m` that is also a `w`, a literal, a number or a string, is read as, or
// undefined where none may be both. A string stays one where `alone` says so.
function equalIn(
  typing: Mut<Typing>,
  m: Type,
  w: Type,
  alone: boolean,
): Type | undefined {
  if (typing.kindOf(w) === "param") return undefined;
  const kind = category(typing, w);
  if (category(typing, m) !== kind) return undefined;
  const x = typing.recOf(m);
  const y = typing.recOf(w);
  const number = isNumeric(typing.lower(m));
  if (y?.kind === "literal") {
    if (x?.kind === "literal") return x.value === y.value ? w : undefined;
    return number || !alone ? w : m;
  }
  // Brands and patterns of a string are held alike.
  if (typing.lower(w) === "string")
    return x?.kind === "literal" || alone ? m : w;
  if (!isNumeric(typing.lower(w))) return undefined;
  return isNumeric(m) ? w : number || x?.kind === "literal" ? m : undefined;
}

// Whether no value of these members is a value of the predicate's type, whatever it answers: none
// is one, nor held as one, nor may be one of a narrower type.
function neverFits(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
): boolean {
  if (test.kind !== "fits") return false;
  for (const m of members)
    if (
      typing.fits(m, test.type) ||
      typing.fits(test.type, m) ||
      heldAlike(typing, m, test.type)
    )
      return false;
  return true;
}

function alwaysFits(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
): boolean {
  for (const m of members) if (verdict(typing, test, m) !== "yes") return false;
  return true;
}

// Whether a check asks what kind of value one is, which each member of a type answers alone.
function asksKind(test: Ref<Test>): boolean {
  return (
    test.kind === "category" ||
    test.kind === "instance" ||
    test.kind === "of" ||
    test.kind === "fits"
  );
}

// What checks that failed left of the type parameter a value is still read as, and whether its
// definition is what is being checked.
type Rest = { left: Type[]; within: boolean };

function amongLeft(members: Ref<Type[]>, left: Type[] | undefined): Type[] {
  return left === undefined
    ? members.slice()
    : members.filter((m) => left.includes(m));
}

function restIn(
  typing: Ref<Typing>,
  read: Type,
  noted: Type | undefined,
): Rest | undefined {
  if (noted === undefined) return undefined;
  const param = onlyParam(typing, read);
  if (param === undefined) return undefined;
  let left: Type[] = [];
  if (noted !== "void") left = membersOf(typing, noted);
  // Where nothing at all is left and no bound says what the definition read, a check reads the value
  // as if none had been made.
  const alone = membersOf(typing, read).length === 1;
  if (left.length === 0 && alone && param.among === undefined) return undefined;
  return { left, within: param.within === true };
}

// The one type parameter whose members are known among a type's.
function onlyParam(typing: Ref<Typing>, t: Type): ParamRecord | undefined {
  let found: ParamRecord | undefined = undefined;
  for (const m of membersOf(typing, t)) {
    const r = typing.recOf(m);
    if (r?.kind !== "param") continue;
    if (found !== undefined || r.concrete === undefined) return undefined;
    found = r;
  }
  return found;
}

// Whether what the checks before left of a type parameter is all that keeps a side of this one from
// being taken.
function emptied(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
  drop: Verdict,
  rest: Ref<Rest>,
  alone: boolean,
): boolean {
  let before = false;
  for (const m of members) {
    const r = typing.recOf(m);
    const stands = r?.kind === "param" ? membersOf(typing, r.concrete!) : [m];
    for (const x of stands) {
      if (verdict(typing, test, x) === drop) continue;
      if (rest.left.includes(x) || (r?.kind !== "param" && !alone))
        return false;
      before = true;
    }
  }
  return before;
}

// Keeps what a failed check left of a type parameter the value still reads as, which a later check
// is asked about. A "no" about a brand or a pattern isn't tested as it runs, so it tells nothing.
function noteRest(
  typing: Mut<Typing>,
  facts: Mut<Facts>,
  test: Ref<Test>,
  drop: Verdict,
  key: string,
  before: Type[] | undefined,
): void {
  const found = facts.get(key);
  if (found === undefined || found === "never" || facts.has(goneKey(key)))
    return;
  if (
    test.kind === "fits" &&
    (typing.holdsBrand(test.type) || typing.holdsPattern(test.type))
  )
    return;
  const r = typing.recOf(found);
  const read = r?.kind === "ref" ? r.to : found;
  let whole: Type[] = [];
  let params = 0;
  for (const m of membersOf(typing, read)) {
    const p = typing.recOf(m);
    if (p?.kind !== "param") continue;
    params++;
    if (p.concrete === undefined) return;
    const stands =
      p.within === true ? p.concrete! : typing.lowerKeepingBrands(m);
    whole = membersOf(typing, stands);
  }
  if (params !== 1) return;
  for (const m of whole)
    if (m === "void" || typing.holdsPlainJs(m) || typing.isUnknown(m)) return;
  const left = whole.filter(
    (m) =>
      (before === undefined || before.includes(m)) &&
      verdict(typing, test, m) !== drop,
  );
  if (left.length === whole.length) return;
  facts.set(restKey(key), left.length === 0 ? "void" : typing.unionType(left));
}

// Keys below a value's, which no field has, so a change to the value forgets them with it: that
// nothing is left of it, what its definition's check left where that is so, the type argument it is
// what is left of, what failed checks left of the type parameter it still reads as (`void` for
// nothing), and the answer of a predicate that leaves nothing of its value, taken as wrong
// only once some code needs it.
export const goneKey = (key: string): string => `${key}.!`;
const definedKey = (key: string): string => `${key}.=`;
const argumentKey = (key: string): string => `${key}.&`;
const restKey = (key: string): string => `${key}.%`;
const everyKey = (key: string): string => `${key}.*`;
const suspectKey = (key: string, side: string): string => `${key}.?${side}`;
// What an `unknown` may be read as where the type it is narrowed to doesn't fit: the type the
// predicate that narrowed it named, and what it was read as before. Each tells of the value only
// beside the fact they were noted with.
export const saidKey = (key: string): string => `${key}.^`;
export const beforeKey = (key: string): string => `${key}.~`;
export const otherAbout = (key: string): string | undefined => {
  const at = key.lastIndexOf(".^");
  if (at >= 0) {
    const rest = key.slice(at + 2);
    if (rest.length === 0 || [...rest].every((c) => c >= "0" && c <= "9"))
      return key.slice(0, at);
  }
  return key.endsWith(".~") ? key.slice(0, -2) : undefined;
};
const isOther = (key: string): boolean => otherAbout(key) !== undefined;

// Ends the side of an answer that leaves more than is of the predicate's type.
export const WIDER = "+";

// Before that, says all it leaves more is numbers the type takes as a `number`.
export const NUMBERS = "#";

// Ends the side of an answer that reads numbers of other kinds as the predicate's type.
export const CONVERTED = "*";

// Before either ending, says no other reading of the answer is left to try.
const LAST = "=";

// How far through its readings the answer `side` says is: 0 before it is checked, 2 at the last one,
// after which a yes panics for every value that isn't of the predicate's type as it is held.
export const triedOf = (side: string): usize =>
  side.includes(LAST) ? 2 : settled(side) ? 1 : 0;

// One answer of the type predicate called at `at`.
export const sideOf = (at: usize, answer: "yes" | "no"): string =>
  `${at}:${answer}`;

// That the predicate called at the node `call` said what the value under `key` is.
const toldKey = (key: string, call: usize): string => `${key}.@${call}`;

// The call whose answer the fact `k` says the value under `key` was told by, if it does.
export const toldBy = (key: string, k: string): usize | undefined =>
  k.startsWith(`${key}.@`)
    ? ((Number.parseInt(k.slice((key.length as i64) + 2)) ?? 0) as usize)
    : undefined;

// The key a fact goes with when it is forgotten: a mark of who told of a value lasts as long as what
// was told. Its type, `void`, is no value's, so no field's fact is taken for one.
export const goesWith = (k: string, t: Type): string =>
  t === "void" ? k.replace(/\.@\d+$/, "") : k;

// Whether an answer in doubt is checked where it is given.
export const settled = (side: string): boolean =>
  !side.endsWith(":yes") && !side.endsWith(":no");

// Where the call `side` names an answer of is written.
export const sideAt = (side: string): usize =>
  (Number.parseInt(side.split(":")[0]!) ?? 0) as usize;

// The answer a fact's key says is in doubt, if it does.
export function suspectOf(key: string): string | undefined {
  const at = key.indexOf(".?");
  return at < 0 ? undefined : key.slice(at + 2);
}

// The place a key that says an answer is in doubt is about.
export const doubtedIn = (key: string): string =>
  key.slice(0, key.indexOf(".?") as i64);

// The type a predicate's answer reads its argument as.
function leftBy(facts: Ref<Facts>): Type | undefined {
  const key = placeOf(facts);
  return key === undefined ? undefined : facts.get(key);
}

// The key of the value a predicate's answer is about.
function placeOf(facts: Ref<Facts>): string | undefined {
  for (const k of facts.keys())
    if (
      ![".!", ".=", ".&", ".%"].some((m) => k.endsWith(m)) &&
      !isOther(k) &&
      !k.includes(".?")
    )
      return k;
  return undefined;
}

function saidBy(facts: Ref<Facts>): Type | undefined {
  for (const [k, t] of facts) if (k.endsWith(".^")) return t;
  return undefined;
}

function narrows(facts: Ref<Facts>): boolean {
  for (const k of facts.keys()) if (suspectOf(k) === undefined) return true;
  return false;
}

// The type parameter's instance `read` is, or is what earlier checks left of, if it is one whose
// definition was checked with the members of its bound.
function argumentIn(
  typing: Mut<Typing>,
  read: Type,
  noted: Type | undefined,
): Type | undefined {
  if (holdsArgument(typing, read)) return read;
  if (noted === undefined || typing.lower(noted) !== typing.lower(read))
    return undefined;
  return noted;
}

function holdsArgument(typing: Mut<Typing>, t: Type): boolean {
  for (const m of membersOf(typing, t)) {
    const r = typing.recOf(m);
    if (r?.kind === "param" && r.among !== undefined) return true;
  }
  return false;
}

// Keeps, beside what a check left of a type argument, what the definition's check left of its
// bound, which a later predicate is asked about.
function noteArgument(
  typing: Mut<Typing>,
  facts: Mut<Facts>,
  source: Type,
  test: Ref<Test>,
  drop: Verdict,
  key: string,
): void {
  const found = facts.get(key);
  if (found === undefined || found === "never" || facts.has(goneKey(key)))
    return;
  const r = typing.recOf(found);
  const left = r?.kind === "ref" ? r.to : found;
  if (holdsArgument(typing, left)) return;
  const defined = definedMembers(typing, source, test, drop).left;
  if (defined.length === 0) return;
  const among = typing.unionType(defined);
  facts.set(argumentKey(key), typing.wrapped("T", undefined, left, among));
}

// What a "yes" may leave of a type parameter beside other members where its definition is checked:
// those of its bound that fit. The value is still a `T` there, so each is taken as one, and an
// instance checks that its argument is.
function couldFit(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
  remaining: Type[] | undefined,
): Type[] {
  let out: Type[] = [];
  for (const m of members) {
    const r = typing.recOf(m);
    if (
      test.kind !== "fits" ||
      r?.kind !== "param" ||
      r.within !== true ||
      verdict(typing, test, m) !== "no"
    ) {
      out.push(m);
      continue;
    }
    const able = membersOf(typing, r.concrete!).filter(
      (x) => x !== "null" && (remaining === undefined || remaining.includes(x)),
    );
    const found = fitting(typing, able, test);
    for (const x of found) {
      typing.takesAs(m as ParamType, x);
      if (!out.includes(x)) out.push(x);
    }
  }
  return out;
}

// The members of a bound a predicate's "yes" may leave. A type narrower than one of them, or held as
// one is, as a brand of `string` is beside `string` or a string enum, is found as itself.
function fitting(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
): Type[] {
  const found = members.filter((x) => verdict(typing, test, x) !== "no");
  if (found.length > 0 || test.kind !== "fits") return found;
  for (const x of members)
    if (typing.fits(test.type, x) || heldAlike(typing, x, test.type))
      return [test.type];
  return [];
}

// Where a type argument leaves nothing of what the definition's check left, `facts` read the value
// as the definition did, so what it guards still checks. No code there runs, and a type predicate
// answering so is wrong, unless a value is held the same way as one the definition left, as two
// brands of one base are: then only the predicate, as it runs, can tell them apart.
function asDefined(
  typing: Mut<Typing>,
  facts: Facts,
  read: Type,
  members: Ref<Type[]>,
  test: Ref<Test>,
  drop: Verdict,
  key: string,
  mutable: boolean | undefined,
): Facts {
  const none =
    facts.get(key) === "never" || (test.kind === "fits" && facts.size === 0);
  if (!none) return facts;
  const { left: defined, bounded } = definedMembers(typing, read, test, drop);
  const narrows = bounded && defined.length > 0;
  if (test.kind === "fits") {
    const whole = typing.unionType(members.slice());
    const among = typing.unionType(defined.clone());
    if (narrows && typing.lower(among) === typing.lower(whole))
      return new Map([[key, readAs(typing, defined, mutable)]]);
    // What is held as no T is ruled out by a "yes", as `null` is by one of two brands of a string.
    if (drop === "no") {
      let alike: Type[] = [];
      for (const m of members)
        if (heldAlike(typing, m, test.type)) alike.push(m);
      if (alike.length > 0)
        return alike.length < members.length
          ? new Map([[key, readAs(typing, alike, mutable)]])
          : facts;
    }
    if (narrows)
      for (const m of members)
        for (const x of defined) if (heldAlike(typing, m, x)) return facts;
  }
  if (!narrows) {
    // One of no such bound may be the predicate's type, which the definition can't name.
    const unnamed =
      test.kind === "fits" && drop === "no"
        ? unnamedIn(typing, read)
        : undefined;
    if (unnamed === undefined) return facts;
    let unread: Facts = new Map([[key, "never"]]);
    if (unnamed.concrete !== undefined) unread.set(goneKey(key), "never");
    return unread;
  }
  for (const m of membersOf(typing, read))
    if (typing.kindOf(m) === "param")
      for (const x of defined) typing.takesAs(m as ParamType, x);
  const union = typing.unionType(defined.slice());
  return new Map([
    [key, readAs(typing, defined, mutable)],
    [goneKey(key), "never"],
    [definedKey(key), union],
  ]);
}

// The type parameter among a union's members that no union, primitive, literal or brand bounds.
function unnamedIn(typing: Mut<Typing>, read: Type): ParamRecord | undefined {
  const members = membersOf(typing, read);
  if (members.length < 2) return undefined;
  for (const m of members) {
    const r = typing.recOf(m);
    if (r?.kind === "param" && r.among === undefined && r.within !== true)
      return r;
  }
  return undefined;
}

// What the definition's check left of a type `read`, the members of a bounded parameter's bound
// among them, and whether there was such a parameter.
function definedMembers(
  typing: Mut<Typing>,
  read: Type,
  test: Ref<Test>,
  drop: Verdict,
): { left: Type[]; bounded: boolean } {
  let bounded = false;
  let left: Type[] = [];
  for (const m of membersOf(typing, read)) {
    const r = typing.recOf(m);
    const argument =
      r !== undefined &&
      r.kind === "param" &&
      r.concrete !== undefined &&
      r.within !== true;
    const among =
      argument && r !== undefined && r.kind === "param" ? r.among : undefined;
    if (among !== undefined) bounded = true;
    // A parameter with no such bound may be anything where the definition is checked.
    if (argument && among === undefined) {
      if (drop === "yes") left.push(m);
      continue;
    }
    if (among !== undefined && drop === "no") {
      const able = membersOf(typing, among);
      left.push(...fitting(typing, able, test));
      continue;
    }
    for (const x of among !== undefined ? membersOf(typing, among) : [m])
      if (verdict(typing, test, x) !== drop) left.push(x);
  }
  return { left, bounded };
}

// What a value left as one of `left` is read as: itself, or a reference to it.
function readAs(
  typing: Mut<Typing>,
  left: Type[],
  mutable: boolean | undefined,
): Type {
  const single = left.length === 1;
  const union = typing.unionType(left);
  return mutable !== undefined
    ? typing.refType(union, mutable && single)
    : union;
}

// Whether a value of `a` is held as one of `b` is, a literal beside a brand as its base.
function heldAlike(typing: Mut<Typing>, a: Type, b: Type): boolean {
  const la = typing.lower(a);
  const lb = typing.lower(b);
  if (la === lb) return true;
  if (typing.kindOf(b) === "brand" && typing.kindOf(la) === "literal")
    return typing.baseOf(la as LiteralType) === lb;
  if (typing.kindOf(a) === "brand" && typing.kindOf(lb) === "literal")
    return typing.baseOf(lb as LiteralType) === la;
  return false;
}

function holdsNever(facts: Ref<Facts>): boolean {
  for (const t of facts.values()) if (t === "never") return true;
  return false;
}

// A type's members, a bounded type parameter among them giving those of its argument, as its
// definition was checked with those of its bound.
function argumentMembers(
  typing: Mut<Typing>,
  t: Type,
  remaining: Type[] | undefined,
): Type[] {
  let out: Type[] = [];
  for (const m of membersOf(typing, t)) {
    const r = typing.recOf(m);
    if (r === undefined || r.kind !== "param" || r.among === undefined) {
      out.push(m);
      continue;
    }
    const argument = typing.lowerKeepingBrands(m);
    for (const x of membersOf(typing, argument))
      if (remaining === undefined || remaining.includes(x)) out.push(x);
  }
  return out;
}

// Whether a type parameter's argument is `unknown`.
function standsForUnknown(typing: Mut<Typing>, m: Type): boolean {
  const r = typing.recOf(m);
  if (r === undefined || r.kind !== "param" || r.concrete === undefined)
    return false;
  const stands = typing.lower(m);
  return typing.isUnknown(stands);
}

// The Option a `Ref<Ref<T> | null>` or `Mut` of one points at, which a check of it looks into. A
// `Mut` in one is only lent, so it is read as a `Ref`.
function borrowedOption(typing: Mut<Typing>, t: Type): Type | undefined {
  const r = typing.recOf(t);
  if (r?.kind !== "ref") return undefined;
  const inside = typing.optionRef(r.to);
  if (inside === undefined) return undefined;
  const lent = typing.rec(inside);
  if (!lent.mutable) return r.to;
  const shared = typing.refType(lent.to, false, lent.life);
  return typing.unionType([shared, "null"]);
}

// The members a type parameter among a union's stands for in an instance, where `test` asks what
// kind of value it holds, or undefined.
function standsFor(
  typing: Mut<Typing>,
  test: Ref<Test>,
  m: Type,
): Type[] | undefined {
  if (
    typeof m === "string" ||
    (test.kind !== "category" &&
      test.kind !== "instance" &&
      test.kind !== "of" &&
      test.kind !== "fits")
  )
    return undefined;
  const r = typing.rec(m);
  if (r.kind !== "param" || r.concrete === undefined) return undefined;
  // Where the definition is checked, `couldFit` says what a predicate leaves of one.
  if (test.kind === "fits" && r.within === true) return undefined;
  const concrete =
    r.within === true ? r.concrete! : typing.lowerKeepingBrands(m);
  return membersOf(typing, concrete);
}

// Has an `unknown` read as a string or an integer hold one as itself, and not only as an enum's
// member, so that a reference to it points where it is held. A number is read as an f64 whichever
// kind it is held as, so it is converted instead.
function keepsPlain(typing: Mut<Typing>, read: Type, unknown: Type): void {
  if (read === "string" || (isNumeric(read) && read !== "f64"))
    typing.fits(read, unknown);
}

// The facts for the members whose verdict isn't `drop`, under `key`. `unknown` is the `unknown` they
// were read out of, if they were. A mutable reference can
// point at one member inside the union, but to several only through a shared copy. `option` is the
// reference of an Option of one, which may be empty besides.
function kept(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
  near: Ref<Type[]>,
  drop: Verdict,
  key: string,
  mutable: boolean | undefined,
  unknown: Type | undefined,
  ruledOut: boolean,
  option: RefType | undefined,
  remaining: Type[] | undefined,
  sourceUnion?: UnionType,
): Facts {
  let left: Type[] = [];
  let none = true;
  let gone: Type[] = [];
  for (const m of members) {
    const whole = members.length > 1 ? standsFor(typing, test, m) : undefined;
    if (whole !== undefined) {
      const stands =
        remaining === undefined
          ? whole
          : whole.filter((x) => remaining.includes(x));
      // Where the check fails, what is left may still be any of `T`.
      const held = stands.filter((x) => verdict(typing, test, x) !== drop);
      // Beside other members they are read as one type, which `T` as a whole is not.
      const alone = members.every(
        (x) => x === m || verdict(typing, test, x) === drop,
      );
      // A member another takes in, as `string` does "a", is held as that one, not as part of `T`.
      const within = stands.some((x) =>
        members.some((o) => o !== m && o !== x && typing.fits(x, o)),
      );
      const kept =
        drop === "yes"
          ? !within
          : alone && held.length > 1 && held.length === stands.length;
      if (held.length > 0) none = false;
      // Where the definition is checked, what is left is still a `T`.
      const r = typing.recOf(m);
      if (r?.kind === "param" && r.within === true)
        for (const x of held) typing.takesAs(m as ParamType, x);
      if (held.length === 0 && drop === "yes") gone.push(m);
      if (kept) left.push(m);
      else if (
        test.kind === "fits" &&
        alone &&
        held.length === 1 &&
        typing.kindOf(held[0]!) === "literal"
      )
        // Still a value of `T` where a `let` or a field takes it, which would widen a literal.
        left.push(typing.wrapped("T", undefined, held[0]!));
      else for (const x of held) if (!left.includes(x)) left.push(x);
      continue;
    }
    const v = near.includes(m) ? "both" : verdict(typing, test, m);
    if (v === drop) continue;
    none = false;
    // A string that may match a pattern is a T where it does.
    left.push(
      test.kind === "pattern" && drop === "no" && v === "both" ? test.type : m,
    );
  }
  // Where nothing is left at all, the value still reads as `T`, though no code there runs.
  if (left.length === 0 && ruledOut) left.push(...gone);
  const empty = option !== undefined && verdict(typing, test, "null") !== drop;
  // What a `Mut` points to may change through it while an Option holds it, so only what is left
  // once it is known to be there, as the one member it can point at, is recorded.
  if (option !== undefined && mutable === true && left.length > 0) {
    if (empty) return new Map();
    if (left.length > 1) return new Map([[key, option]]);
  }
  if (left.length === 0) {
    if (ruledOut) return new Map([[key, empty ? "null" : "never"]]);
    return new Map();
  }
  // An unknown may hold a number as another kind than the one it is read as.
  const single =
    left.length === 1 && (unknown === undefined || left[0] !== "f64");
  if (unknown !== undefined)
    for (const m of left) keepsPlain(typing, m, unknown);
  const all = left.length === members.length;
  const union =
    sourceUnion !== undefined
      ? typing.unionSubset(sourceUnion, new TypeSet<Type>(left))
      : typing.unionType(left);
  let found: Type =
    mutable !== undefined ? typing.refType(union, mutable && single) : union;
  if (option !== undefined && all) found = option;
  let facts: Facts = new Map([
    [key, empty ? typing.unionType([found, "null"]) : found],
  ]);
  // A fact below the value, under a key no field has, says that nothing is left of it.
  if (none && ruledOut && !empty) facts.set(goneKey(key), "never");
  return facts;
}

// Whether `test` holds for a member `m`: always, never, or for some of its values.
function verdict(typing: Mut<Typing>, test: Ref<Test>, m: Type): Verdict {
  switch (test.kind) {
    case "fits":
      return typing.fits(m, test.type) || typing.literalHolds(m, test.type)
        ? "yes"
        : "no";
    case "pattern":
      if (typing.fits(m, test.type)) return "yes";
      return typing.kindOf(m) !== "literal" && typing.lower(m) === "string"
        ? "both"
        : "no";
    case "keyed":
      return test.verdicts.get(m) ?? "both";
    case "of":
      return ofKind(typing, m, test.of) ? "yes" : "no";
    case "instance":
      return test.of !== undefined && typing.isSubclass(m, test.of)
        ? "yes"
        : "no";
    case "category":
      return category(typing, m) === test.name ? "yes" : "no";
    case "null":
      return m === "null" ? "yes" : "no";
    case "literal":
      return is(typing, m, test.value) ? "yes" : "no";
    case "field": {
      if (m === "null" && test.optional) return "no";
      // A member holding the union again has the fields of the type its block holds.
      const held = typing.unfold(m);
      const found =
        typeof held === "string"
          ? undefined
          : typing.fieldsOf(held).find((f) => f.name === test.name);
      const kind = found !== undefined ? found.type : undefined;
      if (kind !== undefined && is(typing, kind, test.value)) return "yes";
      const r =
        kind === undefined || typeof kind === "string"
          ? undefined
          : typing.rec(kind);
      // A `kind` that is one of several literals is that literal only when it is among them.
      if (
        r !== undefined &&
        r.kind === "union" &&
        r.members.every(
          (k) => typeof k !== "string" && typing.kindOf(k) === "literal",
        )
      ) {
        return r.members.some((k) => is(typing, k, test.value)) ? "both" : "no";
      }
      return r !== undefined && r.kind === "literal" ? "no" : "both";
    }
    case "emptyField": {
      // Through `?.`, an empty object's field reads as empty.
      if (m === "null") return test.optional ? "yes" : "both";
      const held = typing.unfold(m);
      const found =
        typeof held === "string"
          ? undefined
          : typing.fieldsOf(held).find((f) => f.name === test.name);
      if (found === undefined) return "both";
      if (found.type === "null") return "yes";
      return mayBeNull(typing, found.type) ? "both" : "no";
    }
  }
  return "both";
}

function mayBeNull(typing: Mut<Typing>, t: Type): boolean {
  if (t === "null" || typing.holdsPlainJs(t)) return true;
  if (typeof t === "string") return false;
  const whole = typing.unfolded(t);
  if (typeof whole === "string") return whole === "null";
  const r = typing.rec(whole);
  if (r.kind === "union") return r.members.some((x) => mayBeNull(typing, x));
  if (r.kind === "param")
    return (
      r.bound === undefined &&
      (r.concrete === undefined || mayBeNull(typing, r.concrete))
    );
  return r.kind === "unknown" || r.kind === "ref";
}

// What a check of a field that narrows itself leaves of the field, `own`, and of its object. A type
// argument it leaves nothing of reads as its definition did, its field with it.
function fieldOf(
  typing: Mut<Typing>,
  own: Ref<Facts>,
  whole: Ref<Facts>,
): Facts {
  for (const k of whole.keys())
    if (k.endsWith(".=")) return new Map([...whole]);
  return both(typing, own, unreachable(whole));
}

// The facts that leave a variable `never`, and only those.
function unreachable(facts: Ref<Facts>): Facts {
  return new Map([...facts].filter(([, t]) => t === "never"));
}

function nothing(): Guard {
  return { yes: new Map(), no: new Map() };
}

// What holds where two checks both failed: a variable each narrowed keeps the members both left.
export function meet(typing: Mut<Typing>, x: Ref<Facts>, y: Ref<Facts>): Facts {
  let out: Facts = new Map([...x, ...y]);
  for (const [key, t] of x) {
    if (isOther(key) || key.endsWith(".*")) continue;
    const other = y.get(key);
    if (other !== undefined && key.endsWith(".&")) continue;
    // Either fact alone holds; a reference's members are left as the first check gave them,
    // unless an Option holds it.
    const lent = other === undefined ? undefined : lentBoth(typing, t, other);
    if (lent !== undefined) {
      out.set(key, lent);
      continue;
    }
    if (
      other === undefined ||
      typing.recOf(t)?.kind === "ref" ||
      typing.recOf(other)?.kind === "ref"
    ) {
      if (other !== undefined) out.set(key, t);
      continue;
    }
    const tArr = typing.recOf(t);
    const oArr = typing.recOf(other);
    if (
      x.has(everyKey(key)) &&
      y.has(everyKey(key)) &&
      tArr?.kind === "array" &&
      tArr.typed === undefined &&
      oArr?.kind === "array" &&
      oArr.typed === undefined
    ) {
      const theirElems = new TypeSet<Type>(membersOf(typing, oArr.element));
      const keptElems = membersOf(typing, tArr.element).filter((m) =>
        theirElems.has(m),
      );
      if (keptElems.length === 0) out.set(key, "never");
      else {
        const elem = typing.unionType(keptElems);
        out.set(key, typing.arrayType(elem));
      }
      continue;
    }
    const theirs = new TypeSet<Type>(membersOf(typing, other));
    const none: Type = key.endsWith(".%") ? "void" : "never";
    if (typing.kindOf(t) === "union" && !key.endsWith(".%")) {
      out.set(key, typing.unionSubset(t as UnionType, theirs));
    } else {
      const left = membersOf(typing, t).filter((m) => theirs.has(m));
      out.set(key, left.length === 0 ? none : typing.unionType(left));
    }
  }
  for (const [key, t] of x) {
    const other = y.get(key);
    if (other === undefined || !key.endsWith(".&")) continue;
    const both = argumentInBoth(typing, t, other, out.get(key.slice(0, -2)));
    if (both === undefined) out.delete(key);
    else out.set(key, both);
  }
  for (const key of [...out.keys()]) {
    const about = otherAbout(key);
    if (about !== undefined && x.has(about) && y.has(about)) out.delete(key);
  }
  return out;
}

// What the definition's checks left of a type argument read as `read` after two that both failed.
function argumentInBoth(
  typing: Mut<Typing>,
  x: Type,
  y: Type,
  read: Type | undefined,
): Type | undefined {
  const a = typing.recOf(x);
  const b = typing.recOf(y);
  if (read === undefined || a === undefined || b === undefined)
    return undefined;
  if (a.kind !== "param" || b.kind !== "param") return undefined;
  if (a.among === undefined || b.among === undefined) return undefined;
  const theirs = membersOf(typing, b.among);
  const left = membersOf(typing, a.among).filter((m) => theirs.includes(m));
  if (left.length === 0) return undefined;
  const r = typing.recOf(read);
  const held = r?.kind === "ref" ? r.to : read;
  const among = typing.unionType(left);
  return typing.wrapped("T", undefined, held, among);
}

// What two checks that both hold leave of an Option of a reference, or undefined where neither
// left one: the members both left, and empty only where both say it may be.
function lentBoth(typing: Mut<Typing>, x: Type, y: Type): Type | undefined {
  const [option, theirOption] = [typing.optionRef(x), typing.optionRef(y)];
  if (option === undefined && theirOption === undefined) return undefined;
  const [ref, theirRef] = [heldRef(typing, x), heldRef(typing, y)];
  if (ref === undefined || theirRef === undefined) {
    const other = ref === undefined ? x : y;
    return other === "null" || other === "never" ? other : undefined;
  }
  const [r, their] = [{ ...typing.rec(ref) }, { ...typing.rec(theirRef) }];
  // One that may hold several of a `Mut`'s members is read as declared, so what it points to may
  // have changed before the second check, which read it again.
  if (option !== undefined && !r.mutable && their.mutable) return y;
  const theirs = membersOf(typing, their.to);
  const left = membersOf(typing, r.to).filter((m) => theirs.includes(m));
  const empty = option !== undefined && theirOption !== undefined;
  if (left.length === 0) return empty ? "null" : "never";
  const to = typing.unionType(left);
  const lent = typing.refType(to, r.mutable && their.mutable, r.life);
  return empty ? typing.unionType([lent, "null"]) : lent;
}

// The reference a type is, or that an Option of one holds.
function heldRef(
  typing: Ref<Typing>,
  t: Type | undefined,
): RefType | undefined {
  return t !== undefined && typing.recOf(t)?.kind === "ref"
    ? (t as RefType)
    : typing.optionRef(t);
}

function membersOf(typing: Ref<Typing>, t: Type): Type[] {
  if (t === "never") return [];
  const r = typing.recOf(t);
  return r !== undefined && r.kind === "union" ? r.members.slice() : [t];
}

// How a switch case's value is told apart from the others, if it is a literal or `null`.
export function caseKey(
  typing: Ref<Typing>,
  test: Ref<Expr>,
  type: Type | undefined,
): string | undefined {
  if (test.kind === "null") return "null";
  const value = literalValue(test);
  if (value !== undefined) return valueKey(value);
  const r = type !== undefined ? typing.recOf(type) : undefined;
  return r !== undefined && r.kind === "literal"
    ? valueKey(r.value)
    : undefined;
}

const valueKey = (v: string | bigint | boolean): string =>
  typeof v === "string"
    ? `s${v}`
    : typeof v === "bigint"
      ? `n${v}`
      : v
        ? "true"
        : "false";

// Whether cases with these keys cover every value of `t`: each member a literal, `boolean` or `null`.
export function covered(
  typing: Ref<Typing>,
  t: Type,
  keys: Ref<Set<string>>,
): boolean {
  if (t === "never") return false;
  return membersOf(typing, t).every((m) => {
    if (m === "null") return keys.has("null");
    if (m === "boolean") return keys.has("true") && keys.has("false");
    const r = typing.recOf(m);
    return (
      r !== undefined && r.kind === "literal" && keys.has(valueKey(r.value))
    );
  });
}

// What the right side of `&&` or `||` shows, which is nothing where the answer it runs after leaves
// nothing.
function after(typing: Mut<Typing>, ran: Ref<Facts>, right: Ref<Facts>): Facts {
  return holdsNever(ran) ? both(typing, ran, right) : new Map([...right]);
}

function both(typing: Mut<Typing>, x: Ref<Facts>, y: Ref<Facts>): Facts {
  let out: Facts = new Map([...x, ...y]);
  dropOthers(out, x, y);
  for (const [key, t] of x) {
    const other = y.get(key);
    const lent = other === undefined ? undefined : lentBoth(typing, t, other);
    if (lent !== undefined) out.set(key, lent);
    // What the definition's first check left, its second narrowed further.
    if (!x.has(definedKey(key)) || y.has(definedKey(key))) continue;
    const r = other === undefined ? undefined : typing.recOf(other);
    if (other === "never" || doubts(y, key)) out.delete(definedKey(key));
    else if (other !== undefined)
      out.set(definedKey(key), r?.kind === "ref" ? r.to : other);
  }
  return out;
}

// Preserves earlier proved readings from `x` when `y` narrows the same place again, instead of
// dropping them after two checks.
function dropOthers(out: Mut<Facts>, x: Ref<Facts>, y: Ref<Facts>): void {
  let keptByAbout = new Map<string, Type[]>();
  for (const [key, t] of x) {
    const about = otherAbout(key);
    if (about === undefined || !y.has(about)) continue;
    if (key === beforeKey(about) && turnsNumber(x, about)) continue;
    let list = keptByAbout.get(about)?.slice() ?? [];
    if (!list.includes(t)) list.push(t);
    keptByAbout.set(about, list);
    if (!y.has(key)) out.delete(key);
  }
  for (const [key, t] of x) {
    if (otherAbout(key) !== undefined) continue;
    if (
      y.has(key) &&
      y.get(key) !== t &&
      (keptByAbout.has(key) || y.has(saidKey(key)))
    ) {
      let list = keptByAbout.get(key)?.slice() ?? [];
      if (!list.includes(t)) list.push(t);
      keptByAbout.set(key, list);
    }
  }
  for (const [about, list] of keptByAbout) {
    const cur = out.get(about);
    const curSaid = out.get(saidKey(about));
    const curBefore = out.get(beforeKey(about));
    let idx: usize = 0;
    for (const t of list) {
      if (t === cur || t === curSaid || t === curBefore) continue;
      while (out.has(`${about}.^${idx}`)) idx++;
      out.set(`${about}.^${idx}`, t);
      idx++;
    }
  }
}

// Whether an answer in `facts` turned the number under `key` into another kind.
export function turnsNumber(facts: Ref<Facts>, key: string): boolean {
  return [...facts.keys()].some(
    (k) => suspectOf(k)?.endsWith(CONVERTED) === true && doubtedIn(k) === key,
  );
}

// Whether a predicate's answer about the value under `key` is in doubt.
function doubts(facts: Ref<Facts>, key: string): boolean {
  for (const k of facts.keys())
    if (suspectOf(k) !== undefined && k.startsWith(`${key}.?`)) return true;
  return false;
}

function is(
  typing: Ref<Typing>,
  t: Type,
  value: string | bigint | boolean,
): boolean {
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  return r.kind === "literal" && r.value === value;
}

// Whether a wider type, such as the `string` a type parameter stands for, has the literal among
// its values.
function holds(
  typing: Ref<Typing>,
  t: Type,
  value: string | bigint | boolean,
): boolean {
  if (typeof t === "string")
    return typeof value === "string"
      ? t === "string"
      : typeof value === "bigint"
        ? isNumeric(t)
        : t === "boolean";
  const r = typing.rec(t);
  if (r.kind === "brand") return holds(typing, r.base, value);
  return r.kind === "pattern" && typeof value === "string";
}

// A JsValue that is a string, number or boolean is read as this Fish type where that is known.
function jsRead(name: string): Type | undefined {
  return name === "string"
    ? "string"
    : name === "number"
      ? "f64"
      : name === "boolean"
        ? "boolean"
        : undefined;
}

// What `typeof` narrows an `unknown` to: any number reads as JavaScript's, an f64.
function unknownRead(name: string): Type | undefined {
  return name === "string"
    ? "string"
    : name === "number"
      ? "f64"
      : name === "boolean"
        ? "boolean"
        : name === "bigint"
          ? "bigint"
          : name === "symbol"
            ? "symbol"
            : name === "undefined"
              ? "null"
              : undefined;
}

// `null`, or `undefined` where no variable takes the name.
export const isEmpty = (e: Expr, locals: NodeMap<Expr, LocalId>) =>
  e.kind === "null" ||
  (e.kind === "ident" && e.name === "undefined" && !locals.has(e));

// Whether a change under `changed` reaches what `key` narrows: the same binding or path, or a path
// below it.
export function covers(changed: string, key: string): boolean {
  return (
    changed === key ||
    (isPath(key) &&
      (key.startsWith(`${changed}.`) || key.startsWith(`${changed}[`)))
  );
}

// A variable either of two branches narrowed has, after them, whichever type it had.
export function either(
  typing: Mut<Typing>,
  x: Ref<Facts>,
  y: Ref<Facts>,
): Facts {
  // A branch nothing is left in is never the one taken, so the value is what the other leaves.
  const gone = holdsNever(x) !== holdsNever(y);
  const dead = holdsNever(x) ? x : y;
  let out: Facts = new Map();
  for (const [local, t] of x) {
    const other = y.get(local);
    if (other === undefined) continue;
    if (gone) {
      const [live, ruled] = holdsNever(x) ? [other, t] : [t, other];
      out.set(local, live);
      const defined =
        ruled === "never" ? undefined : dead.get(definedKey(local));
      if (defined !== undefined)
        noteEither(typing, out, local, live, defined, holdsNever(x) ? y : x);
      continue;
    }
    // Where neither is ever taken, the value reads as the definition did, if one of them says how.
    const [own, theirs] = [x.get(definedKey(local)), y.get(definedKey(local))];
    if (own !== undefined ? theirs === undefined : theirs !== undefined) {
      out.set(local, own !== undefined ? t : other);
      out.set(definedKey(local), (own ?? theirs)!);
      continue;
    }
    const [ref, theirRef] = [heldRef(typing, t), heldRef(typing, other)];
    if (ref !== undefined && theirRef !== undefined) {
      const [tr, or] = [typing.rec(ref), typing.rec(theirRef)];
      const to = joined(typing, tr.to, or.to);
      const both = typing.refType(
        to,
        tr.mutable && or.mutable && tr.to === or.to,
        tr.life === or.life ? tr.life : undefined,
      );
      const empty = typing.isOption(t) || typing.isOption(other);
      // As `kept` says, nothing is known of a `Mut` an Option may hold.
      if (empty && (tr.mutable || or.mutable)) continue;
      out.set(local, empty ? typing.unionType([both, "null"]) : both);
    } else {
      const tArr = typing.recOf(t);
      const oArr = typing.recOf(other);
      if (
        x.has(everyKey(local)) &&
        y.has(everyKey(local)) &&
        tArr?.kind === "array" &&
        tArr.typed === undefined &&
        oArr?.kind === "array" &&
        oArr.typed === undefined
      ) {
        const elem = joined(typing, tArr.element, oArr.element);
        out.set(local, typing.arrayType(elem));
        continue;
      }
      const ref = heldRef(typing, t) ?? heldRef(typing, other);
      if (ref !== undefined && typing.rec(ref).mutable) continue;
      if (local.endsWith(".%") && (t === "void" || other === "void"))
        out.set(local, t === "void" ? other : t);
      else out.set(local, joined(typing, t, other));
    }
  }
  noteRestOf(typing, out, x, y);
  noteRestOf(typing, out, y, x);
  // Nothing after two branches that are never taken runs either.
  if (holdsNever(x) && holdsNever(y) && !holdsNever(out))
    for (const [k, t] of x)
      if (t === "never") out.set(k.endsWith(".!") ? k : goneKey(k), t);
  // What follows a branch a predicate's wrong answer leads to may need to know it is wrong, and what
  // follows a right one which calls told it.
  for (const side of [x, y])
    for (const [k, t] of side)
      if (suspectOf(k) !== undefined || k.includes(".@")) out.set(k, t);
  return out;
}

// Keeps what failed checks in `side` left of a type parameter where the other branch is never taken
// or leaves only `null`, and so says nothing of its own.
function noteRestOf(
  typing: Mut<Typing>,
  out: Mut<Facts>,
  side: Ref<Facts>,
  other: Ref<Facts>,
): void {
  if (holdsNever(side)) return;
  const gone = holdsNever(other);
  for (const [k, t] of side) {
    if (!k.endsWith(".%") || other.has(k)) continue;
    if (gone) out.set(k, t);
    else if (other.get(k.slice(0, -2)) === "null")
      out.set(k, t === "void" ? "null" : typing.unionType([t, "null"]));
  }
}

// The type of a value either of two branches left, without the members its type argument, which the
// other left whole, is already one of.
function joined(typing: Mut<Typing>, x: Type, y: Type): Type {
  const members = [...membersOf(typing, x), ...membersOf(typing, y)];
  let held: Type[] = [];
  for (const m of members) {
    const r = typing.recOf(m);
    if (r?.kind === "param" && r.concrete !== undefined && r.within !== true) {
      const stands = typing.lowerKeepingBrands(m);
      held.push(...membersOf(typing, stands));
    }
  }
  if (held.length === 0) return typing.unionType([x, y]);
  return typing.unionType(members.filter((m) => !held.includes(m)));
}

// Keeps what the definition's checks left of a type argument in both of two branches, where the
// argument leaves only one of them, for a later check to be asked about.
function noteEither(
  typing: Mut<Typing>,
  out: Mut<Facts>,
  key: string,
  live: Type,
  defined: Type,
  side: Ref<Facts>,
): void {
  const r = typing.recOf(live);
  const left = r?.kind === "ref" ? r.to : live;
  if (holdsArgument(typing, left)) return;
  const noted = typing.recOf(side.get(argumentKey(key)) ?? left);
  const own = noted?.kind === "param" ? (noted.among ?? left) : left;
  const among = typing.unionType([own, defined]);
  out.set(argumentKey(key), typing.wrapped("T", undefined, left, among));
}
