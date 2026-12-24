import type { LocalId } from "./arenas.fsh";
import type { CompileError } from "./diag.fsh";
import type { Expr } from "./parser.fsh";
import type { Tables, Kind, Verdict } from "./compilation.fsh";
import {
  isNumeric,
  type RefType,
  type Type,
  type TypeMap,
  type Typing,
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
// Whether a key is a field path's, or `this` as the root of some, rather than a binding's.
export const isPath = (key: string): boolean => !/^\d+$/.test(key);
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
  return kind === "Array"
    ? r.kind === "array"
    : r.kind === "map" && r.set === (kind === "Set");
}

// Whether a type is one `Error.isError` holds for: std's Error, TypeError or AggregateError, or
// a class extending one, as std's other Error classes do.
function isError(typing: Ref<Typing>, t: Type): boolean {
  let c: Type | undefined = t;
  while (c !== undefined && typeof c !== "string") {
    const r = typing.rec(c);
    if (r.kind !== "class") return false;
    if (
      r.generic !== undefined
        ? r.generic.name === "AggregateError"
        : r.name === "Error" || r.name === "TypeError"
    )
      return true;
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
export function typeofTest(
  e: Ref<Expr>,
): { operand: Expr; name: Expr } | undefined {
  if (e.kind !== "binary" || (e.op !== "===" && e.op !== "!=="))
    return undefined;
  if (e.left.kind === "unary" && e.left.op === "typeof")
    return { operand: cloneExpr(e.left.operand), name: cloneExpr(e.right) };
  if (e.right.kind === "unary" && e.right.op === "typeof")
    return { operand: cloneExpr(e.right.operand), name: cloneExpr(e.left) };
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
  // A type an earlier check of a generic body gave, as this instance has it.
  /** @throws {CompileError} */
  typeHere(this: Mut<this>, t: Type): Type;
  factOf(key: string): Type | undefined;
  narrowableId(this: Mut<this>, lId: LocalId): boolean;
  /** @throws {CompileError} */
  pathKey(this: Mut<this>, e: Ref<Expr>): string | undefined;
  // What a call of a function with a type predicate proves: which argument is narrowed, and to
  // what, or for `asserts c`, which argument holds; and whether it is an assertion.
  /** @throws {CompileError} */
  predicate(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
  ): { index: usize; type: Type | undefined; asserts: boolean } | undefined;
  // Notes whether a type predicate's true and false answers narrow, which codegen then checks.
  predicateNarrows(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
    index: usize,
    type: Type,
    yes: boolean,
    no: boolean,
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
    const facts = split(
      host,
      e.args[proved.index]!,
      { kind: "fits", type: proved.type! },
      true,
      proved.type!,
    );
    host.predicateNarrows(
      e,
      proved.index,
      proved.type!,
      facts.yes.size > 0,
      !proved.asserts && facts.no.size > 0,
    );
    return proved.asserts ? { yes: facts.yes, no: new Map() } : facts;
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
    );
    host.receiverNarrows(e, onThis, facts.yes.size > 0, facts.no.size > 0);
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
  if (e.kind !== "binary") return nothing();
  if (e.op === "&&" || e.op === "||") {
    const a = guard(host, e.left);
    const b = guard(host, e.right);
    // `a && b` is true when both are, and false when either is; `||` the other way round.
    return e.op === "&&"
      ? {
          yes: both(host.tables().typing, a.yes, b.yes),
          no: either(host.tables().typing, a.no, b.no),
        }
      : {
          yes: either(host.tables().typing, a.yes, b.yes),
          no: both(host.tables().typing, a.no, b.no),
        };
  }
  if (e.op === "instanceof") {
    const c = host.typeChecked(e.right);
    return split(host, e.left, { kind: "instance", of: c }, true, c);
  }
  if (e.op !== "===" && e.op !== "!==") return nothing();
  const test = typeofTest(e);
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
        yes: both(host.tables().typing, own.yes, unreachable(whole.yes)),
        no: both(host.tables().typing, own.no, unreachable(whole.no)),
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
      yes: both(host.tables().typing, own.yes, unreachable(whole.yes)),
      no: both(host.tables().typing, own.no, unreachable(whole.no)),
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
  if (h !== undefined && h.kind === "unknown") {
    if (
      unknownTo === undefined ||
      (option !== undefined && unknownTo === "null")
    )
      return nothing();
    // A number may be held as another kind, so a mutable reference to one can't point at it.
    const facts: Guard = {
      yes: new Map([
        [
          key,
          ref !== undefined
            ? host
                .tables()
                .typing.refType(unknownTo, ref.mutable && unknownTo !== "f64")
            : unknownTo,
        ],
      ]),
      no: new Map(),
    };
    return positive ? facts : { yes: facts.no, no: facts.yes };
  }
  // A member that holds itself stands for its own members, which the check may tell apart.
  let members: Type[] = [];
  for (const m of h !== undefined && h.kind === "union" ? h.members : [held]) {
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
  // A check that rules out every member leaves the branch unreachable, as `never`. A wider
  // member, such as `string` for `x === "hi"`, may still hold the literal, so it rules nothing out,
  // and neither does a check on a type parameter a generic definition has yet to fill in.
  let wider = false;
  if (test.kind === "literal")
    for (const m of members)
      if (holds(host.tables().typing, m, test.value)) wider = true;
  // A predicate's type narrower than a member, as `Func` is than a declaration that may have no
  // body, may be what the member holds.
  if (test.kind === "fits")
    for (const m of members)
      if (host.tables().typing.fits(test.type, m)) wider = true;
  // A JsValue may be any JS value, so no check rules it out.
  for (const m of members)
    if (host.tables().typing.holdsPlainJs(m)) wider = true;
  const open =
    p !== undefined &&
    p.kind === "param" &&
    (held === read || p.within === true);
  const ruledOut = !open && !wider;
  const yes = kept(
    host.tables().typing,
    members,
    test,
    "no",
    key,
    ref !== undefined ? ref.mutable : undefined,
    ruledOut,
    option,
  );
  const no = kept(
    host.tables().typing,
    members,
    test,
    "yes",
    key,
    ref !== undefined ? ref.mutable : undefined,
    ruledOut,
    option,
  );
  return positive ? { yes, no } : { yes: no, no: yes };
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
    (test.kind !== "category" && test.kind !== "instance" && test.kind !== "of")
  )
    return undefined;
  const r = typing.rec(m);
  if (r.kind !== "param" || r.concrete === undefined) return undefined;
  const concrete = typing.lowerKeepingBrands(m);
  return membersOf(typing, concrete);
}

// The facts for the members whose verdict isn't `drop`, under `key`. A mutable reference can
// point at one member inside the union, but to several only through a shared copy. `option` is the
// reference of an Option of one, which may be empty besides.
function kept(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  test: Ref<Test>,
  drop: Verdict,
  key: string,
  mutable: boolean | undefined,
  ruledOut: boolean,
  option: RefType | undefined,
): Facts {
  let left: Type[] = [];
  for (const m of members) {
    const stands = members.length > 1 ? standsFor(typing, test, m) : undefined;
    if (stands !== undefined) {
      // Where the check fails, what is left may still be any of `T`.
      const held = stands.filter((x) => verdict(typing, test, x) !== "no");
      if (drop === "yes" || (held.length > 1 && held.length === stands.length))
        left.push(m);
      else for (const x of held) if (!left.includes(x)) left.push(x);
      continue;
    }
    const v = verdict(typing, test, m);
    if (v === drop) continue;
    // A string that may match a pattern is a T where it does.
    left.push(
      test.kind === "pattern" && drop === "no" && v === "both" ? test.type : m,
    );
  }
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
  const single = left.length === 1;
  const all = left.length === members.length;
  const union = typing.unionType(left);
  let found: Type =
    mutable !== undefined ? typing.refType(union, mutable && single) : union;
  if (option !== undefined && all) found = option;
  return new Map([[key, empty ? typing.unionType([found, "null"]) : found]]);
}

// Whether `test` holds for a member `m`: always, never, or for some of its values.
function verdict(typing: Mut<Typing>, test: Ref<Test>, m: Type): Verdict {
  switch (test.kind) {
    case "fits":
      return typing.fits(m, test.type) ? "yes" : "no";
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
      // A nullable field may be either, and so may a JsValue or a field whose type isn't known yet.
      if (typing.holdsPlainJs(found.type)) return "both";
      if (typeof found.type === "string") return "no";
      const r = typing.recRef(found.type);
      if (r.kind === "union") return r.members.includes("null") ? "both" : "no";
      return r.kind === "param" || r.kind === "unknown" || r.kind === "ref"
        ? "both"
        : "no";
    }
  }
  return "both";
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
    const other = y.get(key);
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
    const theirs = membersOf(typing, other);
    const left = membersOf(typing, t).filter((m) => theirs.includes(m));
    out.set(key, left.length === 0 ? "never" : typing.unionType(left));
  }
  return out;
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

function both(typing: Mut<Typing>, x: Ref<Facts>, y: Ref<Facts>): Facts {
  let out: Facts = new Map([...x, ...y]);
  for (const [key, t] of x) {
    const other = y.get(key);
    const lent = other === undefined ? undefined : lentBoth(typing, t, other);
    if (lent !== undefined) out.set(key, lent);
  }
  return out;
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
  let out: Facts = new Map();
  for (const [local, t] of x) {
    const other = y.get(local);
    if (other === undefined) continue;
    const [ref, theirRef] = [heldRef(typing, t), heldRef(typing, other)];
    if (ref !== undefined && theirRef !== undefined) {
      const [tr, or] = [typing.rec(ref), typing.rec(theirRef)];
      const to = typing.unionType([tr.to, or.to]);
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
      const ref = heldRef(typing, t) ?? heldRef(typing, other);
      if (ref !== undefined && typing.rec(ref).mutable) continue;
      out.set(local, typing.unionType([t, other]));
    }
  }
  return out;
}
