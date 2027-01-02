import type { Arenas, Instance } from "./arenas.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { armReturns } from "./flow.fsh";
import { bindings } from "./match.fsh";
import { walkWhile, type AnyNode } from "./nodes.fsh";
import type { Expr, MatchArm, Stmt } from "./parser.fsh";
import { rustClassOf } from "./rust.fsh";
import {
  bare,
  idOf,
  isLock,
  isNumeric,
  readsFrom,
  redundantBang,
  type ArrayType,
  type ClassType,
  type DynType,
  type Field,
  type FixedType,
  type LiteralType,
  type MapType,
  type ObjectType,
  type Type,
  type Typing,
} from "./typing.fsh";

// Where values live, and what handing one over does to the place it is read from. The move check
// and codegen both ask here, so the place the move check takes a value to be moved out of is the
// one codegen leaves empty, and a read the move check takes for a copy is one codegen copies.

// A field read through a type parameter in a holder stored as one of several types, where the
// bound's one layout does not say where the field is.
export function heldAsSeveral(name: string, at: Ref<Expr>): CompileError {
  return catalogued("E0801", "places.heldAsSeveral", [name], at.start, at.end);
}

// The first field a `Places` could not place. The move check leaves it be: codegen asks about the
// same field, and reports it once the body is compiled.
export class PlaceFaults {
  first: CompileError | undefined;

  constructor() {
    this.first = undefined;
  }
}

// A union's members, or the one type that isn't one.
export function membersOf(typing: Ref<Typing>, t: Type): Type[] {
  if (typeof t === "string") return [t];
  const r = typing.recRef(t);
  return r.kind === "union" ? [...r.members] : [t];
}

// Whether a union holds each member of `read`, itself one or several of its members, and no other
// that would be read as one of them: only then is a value read as `read` found where the union is.
// Codegen tests a match subject's place with it and the move check its names' loans.
export function holdsAll(
  typing: Mut<Typing>,
  whole: Type,
  read: Type,
): boolean {
  if (typing.kindOf(whole) !== "union") return false;
  let held: Type[] = [];
  for (const m of membersOf(typing, whole))
    held.push(typing.lower(typing.unfold(typing.unboxed(m))));
  let wanted: Type[] = [];
  for (const m of membersOf(typing, read))
    wanted.push(typing.lower(typing.unfold(typing.unboxed(m))));
  return (
    wanted.every((m) => held.includes(m)) &&
    held.every(
      (h) => wanted.includes(h) || !wanted.some((m) => typing.fits(h, m)),
    )
  );
}

// Whether a union `read` is every member of what a place stored as `held` holds but `null`, as where a
// check left out only that: each member is then where it was, told by the tag of `held`.
export function opensNull(
  typing: Mut<Typing>,
  held: Type,
  read: Type,
): boolean {
  const all = membersOf(typing, held);
  const some: Type[] = all.filter((m) => m !== "null");
  if (some.length === all.length) return false;
  // One member that holds itself may stand for them all.
  const whole =
    some.length === 1
      ? membersOf(typing, typing.unfold(typing.unboxed(some[0]!)))
      : some;
  let kept: Type[] = [];
  for (const m of whole)
    kept.push(typing.lower(typing.unfold(typing.unboxed(m))));
  let given: Type[] = [];
  for (const m of membersOf(typing, typing.unfold(read)))
    given.push(typing.lower(typing.unfold(typing.unboxed(m))));
  return (
    given.length > 1 &&
    given.length === kept.length &&
    given.every((m) => kept.includes(m))
  );
}

// The one type a value holds besides `null`: itself, or an Option's only other member. Undefined
// for a union of several.
export function soleOf(typing: Ref<Typing>, t: Type): Type | undefined {
  const some = membersOf(typing, t).filter((m) => m !== "null");
  return some.length === 1 ? typing.unboxed(some[0]!) : undefined;
}

// Whether reading a `stored` as a `read` takes some fields of an instance whose disposer runs on the
// whole of it, so a value that is never copied can only be borrowed that way.
export function splitsDisposer(
  typing: Mut<Typing>,
  stored: Type,
  read: Type,
): boolean {
  const [from, to] = [typing.lower(stored), typing.lower(read)];
  if (from === to) return false;
  if (typing.kindOf(from) === "union")
    return membersOf(typing, from).some((m) => {
      const held = typing.unboxed(m);
      return typing.fits(held, to) && splitsDisposer(typing, held, to);
    });
  if (membersOf(typing, to).some((m) => typing.lower(m) === from)) return false;
  // A type holding itself could be looked into without end.
  if (typing.kindOf(from) === "recursive") return true;
  if (!hasFields(typing, from)) return false;
  if (typing.disposable(from)) return true;
  const some = soleOf(typing, to);
  if (some === undefined) return true;
  if (typeof some === "string" || !hasFields(typing, some)) return false;
  for (const f of typing.fieldsOf(some as ObjectType)) {
    const held = typing.field(from as ObjectType | ClassType, f.name);
    if (held !== undefined && splitsDisposer(typing, held.type, f.type))
      return true;
  }
  return false;
}

// Whether a type keeps its fields in place, as an object or an instance does.
export function hasFields(typing: Ref<Typing>, t: Type): boolean {
  const kind = typing.kindOf(t);
  return kind === "object" || kind === "class";
}

// How a choice is lent: as one of these only when all it may give are lent alike.
function alikeMut(ways: (LentMut | undefined)[]): LentMut {
  let way: LentMut | undefined = undefined;
  for (const w of ways) {
    if (w === undefined) continue;
    if (way !== undefined && way !== w) return "none";
    way = w;
  }
  return way ?? "made";
}

function makesFunction(n: Ref<AnyNode>): boolean {
  return (
    (n.of === "expr" && n.node.kind === "arrow") ||
    (n.of === "stmt" && n.node.kind === "function")
  );
}

// Adds the names a block's own declarations bind.
export function declaredIn(block: Ref<Stmt>, names: Mut<string[]>): void {
  walkWhile({ of: "stmt", node: block }, (n) => {
    if (makesFunction(n)) return false;
    if (n.of === "stmt" && n.node.kind === "let")
      for (const d of n.node.declarations)
        for (const b of bindings(d.target)) names.push(b.name);
    return true;
  });
}

// Whether `e` is one of `names`, or a field or an element of one.
function partOfOne(e: Ref<Expr>, names: Ref<string[]>): boolean {
  if (e.kind === "ident") return names.includes(e.name);
  if (e.kind === "member" || e.kind === "index")
    return partOfOne(e.object, names);
  return false;
}

// What `as`, `satisfies` or `unsafe` wraps.
export function innerOf<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  if (e.kind === "as") return e.expr;
  if (e.kind === "satisfies") return e.expr;
  if (e.kind === "unsafe") return e.expr;
  return e;
}

// What only wraps the value it gives, `!` included, taken off: one link, which gives anything else
// back as it is. The move check and codegen both take wrappers off a lent value by these links.
export function wrapped<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  if (e.kind === "nonNull") return e.expr;
  return innerOf(e);
}

// The object a member or index expression reads from.
export function partOf<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  if (e.kind === "member") return e.object;
  if (e.kind === "index") return e.object;
  return e;
}

// The parts of an aggregate value, each with its index: an instance's embedded base, then its
// fields; an object's or a closure's fields.
export function partsOf(
  typing: Ref<Typing>,
  type: Exclude<Type, string>,
): [Type, usize][] {
  const r = typing.recRef(type);
  // A lock is its word, then what it holds.
  if (r.kind === "interior") return isLock(r) ? [[r.of, 1]] : [];
  if (
    r.kind !== "object" &&
    r.kind !== "class" &&
    r.kind !== "closure" &&
    r.kind !== "variant" &&
    r.kind !== "generator" &&
    r.kind !== "future"
  )
    return [];
  let out: [Type, usize][] =
    r.kind === "class" && r.base !== undefined ? [[r.base, 0]] : [];
  if (r.kind === "generator" || r.kind === "future") {
    for (let i: usize = 0; i < r.frame.length; i++)
      out.push([r.frame[i]!.type, i]);
    return out;
  }
  for (let i: usize = 0; i < r.fields.length; i++)
    out.push([r.fields[i]!.type, typing.fieldSlot(type, i)]);
  return out;
}

// Whether a value of the type owns memory it gives back when dropped: a string, or anything
// holding one by value.
export function needsDrop(
  typing: Ref<Typing>,
  type: Type | undefined,
): boolean {
  if (
    type === "string" ||
    type === "bigint" ||
    (type !== undefined && rustClassOf(typing, type) !== undefined)
  )
    return true;
  if (type === undefined || typeof type === "string") return false;
  const r = typing.recRef(type);
  // A pattern is a string, owned as one; a regex may be heap-allocated at run time.
  if (r.kind === "handle" || r.kind === "pattern" || r.kind === "regex")
    return true;
  // A brand or a refinement is held as its base.
  if (r.kind === "brand") return needsDrop(typing, r.base);
  // A member kept behind a pointer owns the block that points to.
  if (r.kind === "union")
    return r.members.some(
      (m) =>
        needsDrop(typing, m) || (r.unknown !== true && typing.keptWhole(m)),
    );
  if (
    r.kind === "array" ||
    r.kind === "map" ||
    r.kind === "shared" ||
    r.kind === "block" ||
    r.kind === "dyn" ||
    r.kind === "recursive"
  )
    return true;
  if (r.kind === "fixed") return r.size > 0 && needsDrop(typing, r.element);
  if (r.kind === "interior" && !isLock(r)) return needsDrop(typing, r.of);
  // An instance with a disposer runs it when dropped, whatever its fields own.
  if (r.kind === "class" && r.disposes === true) return true;
  // An async generator owns the block its frame is in, and another stopped inside a `try` with a
  // `finally` runs it when dropped.
  if (r.kind === "generator" && (r.async === true || r.finalizes === true))
    return true;
  return partsOf(typing, type).some(([t]) => needsDrop(typing, t));
}

// Whether a value of `type` is plain data that may be created uninitialized inside `unsafe`
// without risking a drop of an uninitialized managed pointer or resource handle.
export function isUninitPod(typing: Ref<Typing>, type: Type): boolean {
  if (typeof type === "string") return isNumeric(type) || type === "boolean";
  const r = typing.recRef(type);
  if (r.kind === "pointer") return true;
  if (r.kind === "brand") return isUninitPod(typing, r.base);
  if (r.kind === "fixed") return isUninitPod(typing, r.element);
  if (r.kind === "param")
    return r.concrete !== undefined && isUninitPod(typing, r.concrete);
  if (r.kind === "class")
    return (
      r.c === true &&
      r.abstract !== true &&
      r.disposes !== true &&
      r.rust === undefined &&
      (r.base === undefined || isUninitPod(typing, r.base)) &&
      r.fields.every((f) => isUninitPod(typing, f.type))
    );
  return false;
}

// Whether converting a value reads some of it out of a recursive type's block.
export function unboxes(typing: Mut<Typing>, from: Type, to: Type): boolean {
  return opened(typing, from, to).length > 0;
}

// The members whose blocks converting a value of `from` to `to` reads it out of, or only those the
// program writes as recursive.
export function opened(
  typing: Mut<Typing>,
  from: Type,
  to: Type,
  written: boolean = false,
): Type[] {
  if (from === to) return [];
  // A recursive type's block holds its unfolded members as they are, so a value boxed into one
  // keeps the blocks its members own. Its own block, taken out of a union, is handed over as it is.
  const held = typing.kindOf(to) === "recursive" ? typing.unfolded(to) : to;
  const all = (t: Type): Type[] =>
    written ? writtenMembers(typing, t) : membersOf(typing, t);
  const fromAll = all(from);
  const toAll = all(held);
  return fromAll.filter(
    (m) =>
      typing.kindOf(m) === "recursive" &&
      !typing.sameBlock(m, to) &&
      !toAll.some(
        (t) => typing.sameBlock(m, t) || (!written && handsBlock(typing, m, t)),
      ),
  );
}

// Whether a value moving from `m` into the block of a recursive `to` hands that block its own as
// it is, a member of the union held there. What converts the value and what frees its blocks ask.
export function handsBlock(typing: Mut<Typing>, m: Type, to: Type): boolean {
  if (typing.kindOf(to) !== "recursive") return false;
  const held = membersOf(typing, typing.unfold(to));
  return holdsBlock(typing, held, m);
}

// Whether converting a value moves some of it into a recursive type's block. A recursive member
// whose block holds only what the target does is read out of it, and goes into no other.
export function boxes(typing: Mut<Typing>, from: Type, to: Type): boolean {
  if (from === to) return false;
  const pointed = typing.recOf(from);
  const given = pointed?.kind === "ref" ? pointed.to : from;
  const toAll = membersOf(typing, to);
  if (!toAll.some((m) => typing.kindOf(m) === "recursive")) return false;
  for (const m of membersOf(typing, given)) {
    if (holdsBlock(typing, toAll, m)) continue;
    const held = typing.unfold(m);
    if (typing.kindOf(held) !== "union") return true;
    for (const h of membersOf(typing, held))
      if (!holdsBlock(typing, toAll, h)) return true;
  }
  return false;
}

// Whether `m` is one of `members`, or points at what one of them does.
function holdsBlock(
  typing: Mut<Typing>,
  members: Ref<Type[]>,
  m: Type,
): boolean {
  return members.some((t) => typing.sameBlock(m, t));
}

// Whether a conversion moves some of a value into or out of the block of a type that is recursive
// as it is written. The move check asks this before codegen keeps large members behind pointers,
// and codegen while it does, and both must get one answer.
export function crossesBlock(
  typing: Mut<Typing>,
  from: Type,
  to: Type,
  lent: boolean,
): boolean {
  if (from === to) return false;
  const pointed = typing.recOf(from);
  const given = pointed?.kind === "ref" ? pointed.to : from;
  const fromAll = writtenMembers(typing, given);
  const toAll = writtenMembers(typing, to);
  if (
    toAll.some((m) => typing.kindOf(m) === "recursive") &&
    fromAll.some((m) => !toAll.some((t) => t === m || typing.twinned(m, t)))
  )
    return true;
  return !lent && opened(typing, from, to, true).length > 0;
}

// A type's members as the checker knows them, whichever of them codegen keeps behind a pointer.
function writtenMembers(typing: Ref<Typing>, t: Type): Type[] {
  return membersOf(typing, t).map((m) => typing.unboxed(m));
}

// Puts each brand's base in its place, giving whether there was one.
function unbrand(typing: Ref<Typing>, members: Mut<Type[]>): boolean {
  let found = false;
  for (let i: usize = 0; i < members.length; i++) {
    const m = members[i]!;
    if (typeof m === "string") continue;
    const r = typing.recRef(m);
    if (r.kind !== "brand") continue;
    members[i] = r.base;
    found = true;
  }
  return found;
}

// Whether converting a value from one type to another keeps all it owns: putting it in a
// union, taking a union's member out, or moving it to a union holding all its members.
export function keepsAll(typing: Mut<Typing>, from: Type, to: Type): boolean {
  let seen = new Set<string>();
  return keepsAllIn(typing, from, to, seen);
}

function keepsAllIn(
  typing: Mut<Typing>,
  from: Type,
  to: Type,
  seen: Mut<Set<string>>,
): boolean {
  if (
    !needsDrop(typing, from) ||
    typing.kindOf(to) === "dyn" ||
    typing.lower(from) === typing.lower(to)
  )
    return true;
  const key = `${idOf(from)}->${idOf(to)}`;
  if (seen.has(key)) return false;
  seen.add(key);
  try {
    let fromAll = writtenMembers(typing, from);
    // Until every body is checked an `unknown` has no members to look among. It will hold each
    // type stored in it as it is, but a literal as its base type and an enum's member as its enum.
    if (typing.kindOf(to) === "unknown") {
      return fromAll.every((m) => {
        const r = typing.recOf(m);
        return (
          r?.kind !== "literal" &&
          !(r?.kind === "variant" && r.of !== undefined)
        );
      });
    }
    let toAll = writtenMembers(typing, to);
    if (fromAll.every((m) => toAll.includes(m))) return true;
    // A brand is held as its base, so it is looked for among the members as that.
    unbrand(typing, fromAll);
    const whole =
      unbrand(typing, toAll) && toAll.every((t) => t === toAll[0])
        ? toAll[0]!
        : to;
    // A union read as its member is another member too, where that has the member's fields and more.
    if (fromAll.includes(whole))
      return !fromAll.some(
        (m) =>
          m !== whole &&
          typeof m !== "string" &&
          needsDrop(typing, m) &&
          typing.fits(m, whole) &&
          !keepsPartIn(typing, m, whole, seen),
      );
    for (const m of fromAll) {
      // A member both hold stays as it is, as `string[]` does from an unfolded `E | string[]` into
      // one holding `E`'s block.
      if (toAll.includes(m)) continue;
      let kept = false;
      for (const t of toAll) {
        if (!keepsPartIn(typing, m, t, seen)) continue;
        kept = true;
        break;
      }
      if (!kept) return false;
    }
    return true;
  } finally {
    seen.delete(key);
  }
}

// Whether a member converts to another keeping all it owns: moved into a recursive type's
// block, or an object whose fields each do.
export function keepsPart(typing: Mut<Typing>, from: Type, to: Type): boolean {
  let seen = new Set<string>();
  return keepsPartIn(typing, from, to, seen);
}

function keepsPartIn(
  typing: Mut<Typing>,
  from: Type,
  to: Type,
  seen: Mut<Set<string>>,
): boolean {
  if (typing.twinned(from, to)) return true;
  const target = typing.recOf(to);
  if (target !== undefined && target.kind === "dyn") return true;
  if (target !== undefined && target.kind === "recursive")
    return keepsAllIn(typing, from, target.of, seen);
  const source = typing.recOf(from);
  if (
    source === undefined ||
    (source.kind !== "object" && source.kind !== "variant") ||
    target === undefined ||
    target.kind !== source.kind
  )
    return false;
  const fields: Field[] = [...source.fields];
  for (const f of fields) {
    const kept = typing.field(to as ObjectType, f.name);
    if (
      kept !== undefined
        ? !keepsAllIn(typing, f.type, kept.type, seen)
        : needsDrop(typing, f.type)
    )
      return false;
  }
  return true;
}

// The type a field every member of a union holds is stored as, when each member is an object
// or an instance keeping it in the payload as the same type: then whichever member the union
// holds, the field has a place there.
export function sharedPlace(
  typing: Mut<Typing>,
  union: Type,
  name: string,
): Type | undefined {
  if (typeof union === "string") return undefined;
  const r = typing.rec(union);
  if (r.kind !== "union") return undefined;
  const members: Type[] = r.members.map((m) => typing.unboxed(m));
  let found: Type | undefined = undefined;
  for (const m of members) {
    const kind = typing.kindOf(m);
    if (kind !== "object" && kind !== "class") return undefined;
    const f = typing.field(m as ObjectType | ClassType, name);
    if (
      f === undefined ||
      (found !== undefined && typing.lower(f.type) !== typing.lower(found))
    )
      return undefined;
    found = f.type;
  }
  return found;
}

// Whether a place stored as `held` keeps the one type a check read it as where it is: it is stored
// as that type, or as a union with that member in its payload.
export function keptAsRead(
  typing: Mut<Typing>,
  held: Type,
  read: Type,
): boolean {
  if (typing.kindOf(read) === "union") return false;
  return (
    typing.lower(held) === typing.lower(read) || inUnion(typing, held, read)
  );
}

// One whose other members fit the type too may hold one of those instead, read as a copy.
function inUnion(typing: Mut<Typing>, held: Type, read: Type): boolean {
  const r = typing.recOf(held);
  if (r?.kind !== "union") return false;
  const members = [...r.members];
  let found = false;
  for (const m of members) {
    const member = typing.unboxed(m);
    if (typing.lower(member) === typing.lower(read)) found = true;
    else if (
      typing.fits(typing.unfold(member), read) ||
      (r.unknown === true && typing.unknownGives(member, read))
    )
      return false;
  }
  return found;
}

// Whether what an arm of a match gives is one of `names`, or part of one.
export function givesOne(given: Ref<Expr>, names: Ref<string[]>): boolean {
  switch (given.kind) {
    case "ident":
      return names.includes(given.name);
    case "member":
    case "index":
      return givesOne(given.object, names);
    case "nonNull":
    case "as":
    case "satisfies":
    case "unsafe":
      return givesOne(given.expr, names);
    case "conditional":
      return givesOne(given.then, names) || givesOne(given.else, names);
    case "binary":
      return givesOne(given.left, names) || givesOne(given.right, names);
    case "match":
      return given.arms.some(
        (a) => a.body.kind !== "block" && givesOne(a.body, names),
      );
    // The reference a call gives may point into what it was lent.
    case "call":
      return (
        givesOne(given.callee, names) ||
        given.args.some((a) => givesOne(a, names))
      );
    default:
      return false;
  }
}

// What a choice gives, as `?:`, `??` and a `match` do: whether it may be a place, whether some of it
// lives no longer than the choice, and each value the choice makes, with the type it is lent as.
export type Given = {
  place: boolean;
  passing: boolean;
  made: { id: usize; type: Type }[];
};

// How a value is lent to a `Mut`: as the place it is, as a value made for the statement, which owns
// it in a slot and drops it once, or not at all, since a change to it could be lost or meet a value
// already dropped.
export type LentMut = "place" | "made" | "none";

function joined(a: Given, b: Given): Given {
  return {
    place: a.place || b.place,
    passing: a.passing || b.passing,
    made: [...a.made, ...b.made],
  };
}

// A choice codegen could only read as a copy, though what it chooses changes where it is shared.
export function choiceCopied(at: Ref<Expr>): CompileError {
  return catalogued("E0212", "places.choiceCopied", [], at.start, at.end);
}

// One body's places, read from its instance's tables. Made where it is asked.
export class Places<I extends Instance> {
  typing: Mut<Typing>;
  arenas: Ref<Arenas>;
  instance: Ref<I>;
  // Whether the instance's tables hold each type parameter as the type it stands for, as they do
  // once its body is checked. The move check runs before that, and reads each type lowered.
  concrete: boolean;
  faults: Mut<PlaceFaults>;
  // Whether what `lentMut` was asked about is lent as a `Mut<T> | null`.
  optional: boolean = false;

  constructor(
    typing: Mut<Typing>,
    arenas: Ref<Arenas>,
    instance: Ref<I>,
    concrete: boolean,
    faults: Mut<PlaceFaults>,
  ) {
    this.faults = faults;
    this.typing = typing;
    this.arenas = arenas;
    this.instance = instance;
    this.concrete = concrete;
  }

  seen(this: Mut<this>, t: Type): Type {
    return this.concrete ? t : this.typing.lower(t);
  }

  typeOf(this: Mut<this>, e: Ref<Expr>): Type {
    return this.seen(this.instance.types.get(e)!);
  }

  // The type an expression is converted to where it stands, when it is.
  convertedTo(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    const to = this.instance.coercions.get(e);
    return to !== undefined ? this.seen(to) : undefined;
  }

  // The type of an expression's value: its own, or what it is converted to.
  valueType(this: Mut<this>, e: Ref<Expr>): Type {
    return this.convertedTo(e) ?? this.typeOf(e);
  }

  // What a reference points to, or the type itself.
  referent(t: Type): Type {
    const r = this.typing.recOf(t);
    return r?.kind === "ref" ? r.to : t;
  }

  // Whether indexing a value reads an element: an array's, or a fixed array's, through a
  // reference too.
  indexes(t: Type): boolean {
    const kind = this.typing.kindOf(this.referent(t));
    return kind === "array" || kind === "fixed";
  }

  // Whether a stored callable is boxed again, into one that throws more.
  relays(this: Mut<this>, from: Type, to: DynType): boolean {
    const r = this.typing.recOf(from);
    return (
      r?.kind === "dyn" &&
      this.typing.callableOf.has(r.of) &&
      this.typing.callableOf.has(this.typing.rec(to).of) &&
      !this.typing.sameCallable(from, to)
    );
  }

  // Whether an `as` gives its operand as it is, or widens it to a type that isn't a number, rather
  // than converting a number or checking a union's tag.
  widens(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
  ): boolean {
    const [from, to] = [this.valueType(e.expr), this.typeOf(e)];
    // A brand beside literals of its base is held as that base, which isn't always one of them.
    if (
      (this.typing.kindOf(from) === "union" ||
        isNumeric(from) ||
        from === "string") &&
      from !== to &&
      !this.typing.fits(from, to)
    )
      return false;
    return (
      from === to ||
      (!isNumeric(to) &&
        to !== "bigint" &&
        this.typing.kindOf(to) !== "pointer")
    );
  }

  // A wrapper whose value is its operand's, made for the statement exactly when the operand's is.
  wraps(this: Mut<this>, e: Ref<Expr>): boolean {
    return (
      e.kind === "satisfies" ||
      e.kind === "unsafe" ||
      (e.kind === "as" && this.widens(e))
    );
  }

  // Whether what `e` gives is where its operand is: a wrapper that converts nothing, or a `!` the
  // types made redundant. The move check and codegen both take these off a value to find its place.
  givesOperand(this: Mut<this>, e: Ref<Expr>): boolean {
    return redundantBang(e) || this.wraps(e);
  }

  // How `e` is lent to a `Mut`. Both lists are closed, and what is on neither is refused: the move
  // check refuses it, and codegen lends a place where it is and gives a value made here a slot.
  // `met` is the type `e` is lent as.
  lentMut(this: Mut<this>, e: Ref<Expr>, met: Type | undefined): LentMut {
    const own: string[] = [];
    this.optional = this.typing.optionRef(met) !== undefined;
    return this.lentMutIn(e, own);
  }

  // `lentMut` where `own` names what an arm or its block binds of a value made here, which moves
  // out with what the choice gives.
  private lentMutIn(
    this: Mut<this>,
    given: Ref<Expr>,
    own: Ref<string[]>,
  ): LentMut {
    const e = bare(given);
    const type = this.instance.types.get(e);
    if (type === undefined || type === "never") return "made";
    const whole = this.typing.kindOf(type) !== "ref";
    if (e.kind === "conditional") {
      const one = this.sideMut(e.then, own, whole);
      return alikeMut([one, this.sideMut(e.else, own, whole)]);
    }
    if (e.kind === "binary" && e.op === "??") {
      const one = this.sideMut(e.left, own, whole);
      return alikeMut([one, this.sideMut(e.right, own, whole)]);
    }
    if (e.kind === "match") return this.armsMut(e, own, whole);
    if (partOfOne(e, own)) return "made";
    if (this.typing.kindOf(type) === "ref") return "place";
    switch (e.kind) {
      case "this":
      case "super":
        return "place";
      case "ident":
        if (this.instance.copiesOut.has(e)) return "made";
        return this.instance.locals.has(e) ? "place" : "none";
      case "member":
        if (this.instance.calls.has(e) || this.instance.copiesOut.has(e))
          return "made";
        return this.partMut(e.object, e.optional, own);
      case "index":
        const held = this.valueType(e.object);
        if (!this.indexes(held)) return "made";
        return this.partMut(e.object, e.optional, own);
      case "nonNull":
        return this.lentMutIn(e.expr, own);
      case "as":
      case "satisfies":
      case "unsafe": {
        const inner = this.lentMutIn(innerOf(e), own);
        return inner !== "place" || this.givesPlace(e) ? inner : "none";
      }
      // What an assignment gives is in the place it stored to.
      case "assign": {
        if (e.op === "??=") {
          const t = bare(e.target);
          if ((t.kind === "index" || t.kind === "member") && !t.optional) {
            const held = this.valueType(t.object);
            if (
              typeof held !== "string" &&
              this.typing.kindOf(held) === "map" &&
              this.typing.rec(held as MapType).dict !== undefined
            )
              return this.partMut(t.object, false, own);
          }
        }
        return this.lentMutIn(e.target, own);
      }
      case "update":
        return e.prefix ? "none" : "made";
      case "int":
      case "float":
      case "bigint":
      case "string":
      case "bool":
      case "null":
      case "regex":
      case "template":
      case "tagged":
      case "array":
      case "object":
      case "arrow":
      case "function":
      case "class":
      case "call":
      case "new":
      case "instantiation":
      case "unary":
      case "binary":
      case "matches":
      case "matchesPattern":
      case "pipe":
      case "topic":
      case "comptime":
      case "yield":
        return "made";
      default:
        return "none";
    }
  }

  // How what a choice may give is lent, or undefined for one that never gives. A choice read as a
  // `whole` value copies what an assignment in it stored, so a change would miss the place.
  private sideMut(
    this: Mut<this>,
    e: Ref<Expr>,
    own: Ref<string[]>,
    whole: boolean,
  ): LentMut | undefined {
    const type = this.instance.types.get(e);
    if (type === undefined || type === "never") return undefined;
    let at: Ref<Expr> = e;
    while (wrapped(at).id !== at.id) at = wrapped(at);
    // The `null` of a `Mut<T> | null` is no value a change could be made to.
    if (this.optional && at.kind === "null") return undefined;
    return whole && at.kind === "assign" ? "none" : this.lentMutIn(e, own);
  }

  // How a field or an element of `object` is lent. Read with `?.`, it is a copy.
  private partMut(
    this: Mut<this>,
    object: Ref<Expr>,
    optional: boolean,
    own: Ref<string[]>,
  ): LentMut {
    const way = this.lentMutIn(object, own);
    return optional && way === "place" ? "none" : way;
  }

  private armsMut(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "match" }>>,
    own: Ref<string[]>,
    whole: boolean,
  ): LentMut {
    const made = this.lentMutIn(e.subject, own) === "made";
    let ways: (LentMut | undefined)[] = [];
    for (const arm of e.arms) {
      let names: string[] = [...own];
      if (made) for (const b of bindings(arm.pattern)) names.push(b.name);
      if (arm.body.kind !== "block") {
        ways.push(this.sideMut(arm.body, names, whole));
        continue;
      }
      declaredIn(arm.body, names);
      for (const x of armReturns(arm.body))
        ways.push(this.sideMut(x, names, whole));
    }
    return alikeMut(ways);
  }

  // Whether a wrapper around a place is that place still: the same type, with nothing converted or
  // checked, or the member read through a reference to its union.
  private givesPlace(this: Mut<this>, e: Ref<Expr>): boolean {
    if (this.instance.refinedAs?.has(e) === true) return false;
    if (this.readThrough(e) !== undefined) return true;
    const inner = innerOf(e);
    const from = this.instance.types.get(inner);
    const to = this.instance.types.get(e);
    return (
      from !== undefined &&
      to !== undefined &&
      !this.instance.coercions.has(inner) &&
      this.typing.lower(this.referent(from)) === this.typing.lower(to)
    );
  }

  // What a wrapper with no conversion of its own hands on, so it owns what its operand owns.
  handedOn<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> {
    let e: Ref<Expr, A> = given;
    while (this.wraps(e) && !this.instance.coercions.has(e)) e = innerOf(e);
    return e;
  }

  // The expression whose value handing `given` over hands over: `given` without the wrappers
  // that convert nothing and the `!`s the types made redundant, down to the first converted
  // where it stands.
  handedOver<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> {
    let e: Ref<Expr, A> = given;
    while (this.givesOperand(e) && !this.instance.coercions.has(e))
      e = readsFrom(e);
    return e;
  }

  // The place handing over a value that may be copied leaves empty, once the move check has
  // recorded the move on it, or undefined when what is handed over is a copy and the place it is
  // read from stays whole. The value moves when it is read straight from a place, through
  // nothing but what `handedOver` takes off, and is converted to nothing that leaves part of it
  // behind: a `!` or an `as` that picks one member out of a union gives a copy of it, and so does
  // a conversion to a type keeping only some of its fields. A value never copied is not asked
  // about here: it moves out of wherever it is read from.
  movedOutOf<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> | undefined {
    const e = this.handedOver(given);
    const at = bare(e);
    const to = this.convertedTo(e);
    if (to !== undefined) {
      const type = this.typeOf(e);
      const dyn =
        this.instance.boxedMembers?.get(e) ??
        (this.typing.kindOf(to) === "dyn" ? (to as DynType) : undefined);
      const lent = this.typing.kindOf(to) === "ref";
      // A value boxed into a Dyn, or moved into or out of a recursive type's block, is taken out
      // of the place the converted expression itself names.
      const blocked =
        (dyn !== undefined &&
          (this.typing.kindOf(type) !== "dyn" || this.relays(type, dyn))) ||
        crossesBlock(this.typing, type, to, lent);
      if (blocked)
        return at.id === e.id &&
          this.lendable(e, false, false) &&
          !this.typing.rebuilds(this.referent(type), to)
          ? e
          : undefined;
      if (!keepsAll(this.typing, type, to)) return undefined;
      // A value owning nothing is read as it is into a type that is never copied, or one held in
      // blocks.
      const from = this.referent(type);
      if (
        !needsDrop(this.typing, from) &&
        (this.typing.holdsMoveOnly(to) ||
          this.typing.holdsPart(
            to,
            (t) => this.typing.kindOf(t) === "recursive",
          ))
      )
        return undefined;
      // So is the value of a redundant `!` converted into a type that is never copied.
      if (at.id !== e.id && !lent && this.typing.holdsMoveOnly(to))
        return undefined;
    }
    if (!this.lendable(at, false, false)) return undefined;
    // A value converted into another recursive type's blocks is copied into them.
    if (to !== undefined) {
      const type = this.typeOf(e);
      if (this.typing.rebuilds(this.referent(type), to)) return undefined;
    }
    // Read through a parameter's bound, a field may be copied into another recursive type's blocks.
    const read = this.typeOf(at);
    if (at.kind === "member" && this.typing.holdsRecursive(read)) {
      const stored = this.stored(at);
      const declared = this.instance.narrowedFields?.get(at);
      if (
        this.typing.remakes(stored, read) ||
        (declared !== undefined && this.typing.remakes(stored, declared))
      )
        return undefined;
    }
    return at;
  }

  // What a reference to `given` points at: `given` without its redundant `!`s and the wrappers
  // that give their operand as it is, where it is.
  seenThrough<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> {
    let e: Ref<Expr, A> = bare(given);
    while (this.wraps(e) && this.unchanged(e)) e = bare(innerOf(e));
    return e;
  }

  // The reference a value is read through by wrappers that give what it points at as it lies there,
  // as `x as f64` reads a `Ref<f64 | string>`, so lending the value lends that place. Undefined
  // when nothing is read through one, or a wrapper gives another value, as a converted number is.
  readThrough<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> | undefined {
    let e: Ref<Expr, A> = given;
    while (e.kind === "as" || e.kind === "satisfies" || e.kind === "unsafe") {
      const inner = innerOf(e);
      const from = this.instance.types.get(inner);
      const to = this.instance.types.get(e);
      if (from === undefined || to === undefined) return undefined;
      const held = this.typing.lower(this.referent(from));
      const met = this.instance.coercions.get(inner);
      if (met !== undefined && this.typing.lower(this.referent(met)) !== held)
        return undefined;
      const read = this.typing.lower(this.referent(to));
      if (held !== read && !membersOf(this.typing, held).includes(read))
        return undefined;
      if (this.typing.kindOf(from) === "ref") return innerOf(e);
      e = innerOf(e);
    }
    return undefined;
  }

  // Whether a wrapper gives the type its operand is read as, with nothing converted or checked.
  unchanged(this: Mut<this>, e: Ref<Expr>): boolean {
    const inner = innerOf(e);
    // An `as` that checks a refinement as the program runs is no place's plain read.
    if (this.instance.refinedAs?.has(e) === true) return false;
    const from = this.instance.types.get(inner);
    const to = this.instance.types.get(e);
    if (from === undefined || to === undefined) return false;
    const read = this.typing.lower(from);
    const met = this.instance.coercions.get(inner);
    if (met !== undefined && this.typing.lower(met) !== read) return false;
    return read === this.typing.lower(to);
  }

  // The expression a path of fields starts at. `unwrapping` is as `lendable` takes it.
  root<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
    unwrapping: boolean,
  ): Ref<Expr, A> {
    let e: Ref<Expr, A> = unwrapping ? this.seenThrough(given) : bare(given);
    while (e.kind === "member" && !this.instance.calls.has(e))
      e = unwrapping ? this.seenThrough(partOf(e)) : bare(partOf(e));
    return e;
  }

  // What a path of fields and elements is read out of, when that may run something or choose between
  // places. Undefined for a path from a variable or `this`.
  pathStart<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> | undefined {
    let e: Ref<Expr, A> = this.seenThrough(given);
    for (;;) {
      const at = e;
      if (at.kind === "member") {
        if (at.optional || this.instance.calls.has(e)) return e;
        e = this.seenThrough(partOf(e));
      } else if (at.kind === "index") {
        const held = this.valueType(at.object);
        if (at.optional || !this.indexes(held)) return e;
        e = this.seenThrough(partOf(e));
      } else if (
        (at.kind === "nonNull" || at.kind === "as") &&
        this.typing.kindOf(this.instance.types.get(e)) !== "ref"
      )
        e = this.seenThrough(readsFrom(e));
      else break;
    }
    return e.kind === "ident" || e.kind === "this" || e.kind === "super"
      ? undefined
      : e;
  }

  // Whether a loop over a fixed array reads it where it lives, rather than from a copy the loop
  // owns. The move check, a frame's layout and codegen all ask here.
  loopsInPlace(this: Mut<this>, given: Ref<Expr>): boolean {
    const type = this.typeOf(given);
    if (this.typing.kindOf(type) === "ref") return true;
    if (this.instance.coercions.has(given)) return false;
    // Each `!` or narrowing `as` on the path gives a member where its operand's union holds it.
    let e: Ref<Expr> = given;
    let root: Ref<Expr>;
    while (true) {
      root = this.root(e, true);
      const member = this.unwrapsMember(root);
      if (!this.lendable(e, true, member)) return false;
      if (!member) break;
      e = readsFrom(root);
    }
    e = given;
    while (true) {
      root = this.root(e, true);
      if (!this.unwrapsMember(root)) break;
      e = readsFrom(root);
      const held = this.stored(e);
      const read = this.typeOf(root);
      if (
        !this.holdsMember(held, read) ||
        (root.kind === "as" && this.typing.othersFit(this.referent(held), read))
      )
        return false;
    }
    const stored = this.stored(given);
    return this.typing.lower(stored) === this.typing.lower(type);
  }

  // Whether an expression is a `!` or an `as` reading one member out of a union.
  private unwrapsMember(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull") {
      if (redundantBang(e) || e.narrows !== undefined) return false;
    } else if (e.kind !== "as" || this.wraps(e)) return false;
    return !this.instance.coercions.has(readsFrom(e));
  }

  // Whether a place stored as `held` keeps `read` in its union's payload, or in a member's block.
  private holdsMember(this: Mut<this>, held: Type, read: Type): boolean {
    const whole = this.typing.unfold(this.referent(held));
    if (
      this.typing.kindOf(whole) !== "union" ||
      this.typing.kindOf(read) === "union"
    )
      return false;
    const opened = this.typing.unfold(read);
    const want = this.typing.lower(opened);
    for (const m of membersOf(this.typing, whole)) {
      const block = this.typing.unfold(m);
      for (const n of membersOf(this.typing, block)) {
        const member = this.typing.unfold(n);
        if (this.typing.lower(member) === want) return true;
      }
    }
    return false;
  }

  // Whether a field lives in a place whose holder is read as a copy in new blocks, so that it is read
  // from the place. Undefined when a holder is no place, or is stored without the field read from it,
  // which is then in the copy alone. `unwraps` is as `lendable` takes it.
  partOfRemade(
    this: Mut<this>,
    given: Ref<Expr>,
    unwraps: boolean,
  ): boolean | undefined {
    const e = this.seenThrough(given);
    if (e.kind !== "member" || this.instance.calls.has(e)) {
      if (this.lendable(e, true, unwraps)) return false;
      // A reference a call gives points at a place.
      const gives = this.instance.types.get(e);
      return e.kind === "call" && this.typing.kindOf(gives) === "ref"
        ? false
        : undefined;
    }
    if (
      e.optional ||
      !this.instance.types.has(e.object) ||
      this.instance.copiesOut.has(e)
    )
      return undefined;
    // What stores the holder is asked first: where some type has no such field, asking what is
    // stored there is an error.
    const above = this.partOfRemade(e.object, unwraps);
    if (above === undefined) return undefined;
    const [held, read] = [this.stored(e.object), this.typeOf(e.object)];
    const pointed = this.typing.kindOf(held) === "ref";
    if (pointed !== (this.typing.kindOf(read) === "ref")) return undefined;
    const whole = this.typing.unfold(this.referent(held));
    const kept =
      this.typing.kindOf(whole) === "union"
        ? sharedPlace(this.typing, whole, e.name)
        : hasFields(this.typing, whole)
          ? this.typing.field(whole as ObjectType, e.name)?.type
          : undefined;
    if (kept === undefined) return undefined;
    // Below a reference, only what it points at counts.
    if (above && !pointed) return true;
    // A holder a check narrowed is read as its declared type first.
    const holder = this.seenThrough(e.object);
    const declared = this.instance.narrowedFields?.get(holder);
    const from = this.referent(held);
    const to = this.referent(read);
    return (
      this.typing.makesBlocks(from, to) ||
      (declared !== undefined &&
        this.typing.makesBlocks(from, this.referent(declared)))
    );
  }

  // Whether what is read out of `given` is in a copy codegen makes in new blocks, which the next
  // read there replaces, rather than in the place it was copied from.
  inRemade(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = this.seenThrough(given);
    if (!this.instance.types.has(e)) return false;
    const read = this.typeOf(e);
    if (this.opens(e)) {
      const inner = readsFrom(e);
      if (this.inRemade(inner)) return true;
      if (!this.instance.types.has(inner)) return false;
      const from = this.typeOf(inner);
      return this.copiesBlocks(from, read);
    }
    if (e.kind === "index") {
      if (this.inRemade(e.object)) return true;
      const held = this.placeType(e);
      return this.copiesBlocks(held, read);
    }
    if (e.kind !== "member" || this.instance.calls.has(e)) return false;
    // A reference read out of a copy points where it always did.
    if (
      this.typing.kindOf(read) !== "ref" &&
      this.inRemade(e.object) &&
      this.partOfRemade(e, false) !== true
    )
      return true;
    const declared = this.instance.narrowedFields?.get(e);
    const stored = this.stored(e);
    return (
      this.copiesBlocks(stored, read) ||
      (declared !== undefined && this.copiesBlocks(stored, declared))
    );
  }

  private copiesBlocks(this: Mut<this>, from: Type, to: Type): boolean {
    return this.typing.makesBlocks(
      this.referent(from),
      this.referent(to),
      false,
    );
  }

  // Whether an expression names somewhere a value lives: a variable, `this`, or a field of one,
  // but not a variable narrowed to part of a union, an enum's member or a union's shared field.
  // `unwrapping` counts what a `!` or a narrowing `as` reads out of such a place, and one read
  // through a wrapper that changes nothing, as a reference to it does, and `unwraps` is whether the
  // expression the path starts at is such a read giving its member where it lives; a move out of one
  // empties the place it reads instead.
  lendable(
    this: Mut<this>,
    given: Ref<Expr>,
    unwrapping: boolean,
    unwraps: boolean,
  ): boolean {
    let e: Ref<Expr> = unwrapping ? this.seenThrough(given) : bare(given);
    if (this.plainPath(e, unwrapping)) return true;
    let through = false;
    for (
      ;
      e.kind === "member" && !this.instance.calls.has(e);
      e = unwrapping ? this.seenThrough(partOf(e)) : bare(partOf(e))
    ) {
      const at = e;
      if (at.kind !== "member") break;
      // What is read through a reference field lives where the reference points, not in the field.
      const pointsThere = through && this.narrowedPointer(at) === true;
      const inside = through;
      through = true;
      // A field narrowed to several members is read as a copy, laid out as the narrower union. One
      // stored otherwise than the check saw is changed and lent where it lives, but moved out of
      // as a copy, which leaves its holder whole.
      if (
        this.instance.narrowedFields?.has(at) === true &&
        !pointsThere &&
        !(inside && unwrapping && this.nullable(at) !== undefined) &&
        !(unwrapping ? this.inPlace(at) : this.storedAsDeclared(at))
      )
        return false;
      // A string's or an array's `length` is computed, not a field.
      // A recursive member's fields live in its block, which is a place too.
      let object: Type | undefined = undefined;
      if (this.instance.types.has(at.object)) {
        const held = this.typeOf(at.object);
        object = this.typing.unfold(this.referent(held));
      }
      // A shared value's interior-mutable field lives in its block, wherever the handle is.
      const kind = this.typing.kindOf(object);
      if (kind === "shared") return !this.instance.copiesOut.has(at);
      if (
        kind !== "object" &&
        kind !== "class" &&
        !(
          unwrapping &&
          object !== undefined &&
          sharedPlace(this.typing, object, at.name) !== undefined
        )
      )
        return false;
      // An optional field its holder's type leaves out has no place.
      if (
        (kind === "object" || kind === "class") &&
        this.typing.field(object as ObjectType | ClassType, at.name) ===
          undefined
      )
        return false;
      if (this.pointsOut(at.object)) return true;
    }
    if (e.kind === "this") return true;
    if (unwraps) return true;
    // A field of what a reference points at lives there, whatever expression gives the reference. One
    // of a top-level const is copied out, unless a copy could miss a change.
    const given2 =
      e.kind === "ident" && this.instance.locals.has(e)
        ? undefined
        : this.instance.types.get(e);
    const read = given2 !== undefined ? this.seen(given2) : undefined;
    if (
      through &&
      read !== undefined &&
      this.typing.kindOf(read) === "ref" &&
      (e.kind !== "ident" || this.typing.interiorMutable(this.referent(read)))
    )
      return true;
    // An array's element lives in its buffer, wherever the array itself is; one read through
    // `?.`, its own or one before it in the chain, may be no element at all.
    const last = e;
    if (last.kind === "index") {
      const from = partOf(last);
      const indexed = this.valueType(from);
      return !last.optional && !this.linked(from) && this.indexes(indexed);
    }
    // A JsValue read out of JS lives nowhere until the read makes it.
    if (this.instance.copiesOut.has(e)) return false;
    const local = e.kind === "ident" ? this.instance.locals.get(e) : undefined;
    if (local === undefined) return false;
    const type = this.instance.types.has(e) ? this.typeOf(e) : undefined;
    const declared = this.seen(this.arenas.localOf(local).type);
    return (
      !this.unknownNumber(e) &&
      (type === declared ||
        this.typing.kindOf(type) !== "union" ||
        (through && opensNull(this.typing, declared, type!)))
    );
  }

  // Whether a variable is read as a number it may hold as another kind, as `readsNumber` says.
  unknownNumber(this: Mut<this>, e: Ref<Expr>): boolean {
    const local = e.kind === "ident" ? this.instance.locals.get(e) : undefined;
    if (local === undefined) return false;
    const declared = this.seen(this.arenas.localOf(local).type);
    return this.typing.readsNumber(declared, this.instance.types.get(e));
  }

  // Whether an expression is an Option the next link of an optional chain reads through.
  private linked(this: Mut<this>, e: Ref<Expr>): boolean {
    if (!this.instance.coercions.has(e)) return false;
    const type = this.typeOf(e);
    return this.typing.isOption(type);
  }

  // Whether an expression is a path of fields no check narrowed, each of an object or an instance,
  // from `this` or a variable that isn't a union, as most are: nothing more need be asked of it.
  private plainPath(
    this: Mut<this>,
    given: Ref<Expr>,
    unwrapping: boolean,
  ): boolean {
    let e: Ref<Expr> = given;
    while (e.kind === "member") {
      const at = e;
      if (at.kind !== "member") return false;
      if (
        this.instance.calls.has(at) ||
        this.instance.narrowedFields?.has(at) === true ||
        !this.instance.types.has(at.object)
      )
        return false;
      const held = this.typeOf(at.object);
      const kind = this.typing.kindOf(this.typing.unfold(this.referent(held)));
      if (kind !== "object" && kind !== "class") return false;
      e = unwrapping ? this.seenThrough(partOf(e)) : bare(partOf(e));
    }
    if (e.kind === "this") return true;
    if (e.kind !== "ident" || this.instance.copiesOut.has(e)) return false;
    if (this.unknownNumber(e)) return false;
    if (!this.instance.locals.has(e) || !this.instance.types.has(e))
      return false;
    const read = this.typeOf(e);
    return this.typing.kindOf(read) !== "union";
  }

  // Whether a holder is read as a reference to the very place its field points at. A copy of what
  // holds the reference still points there, so nothing further up the path matters.
  private pointsOut(this: Mut<this>, given: Ref<Expr>): boolean {
    const read = this.typeOf(given);
    const to = this.typing.recOf(read);
    if (to?.kind !== "ref") return false;
    let e: Ref<Expr> = bare(given);
    while (e.kind === "nonNull") e = bare(readsFrom(e));
    if (e.kind !== "member" || this.instance.calls.has(e)) return false;
    // A holder stored without the reference is only read, or never reached, so asking is no error.
    const kept = this.keptIn(e);
    const held = this.agreed(kept);
    if (held === undefined) return false;
    const narrowed = this.narrowedPointer(e);
    if (narrowed !== undefined) return narrowed;
    const pointee = this.pointeeIn(held);
    return (
      pointee !== undefined &&
      this.typing.lower(pointee) === this.typing.lower(to.to)
    );
  }

  // Whether a place is below a reference field that some stored holder has, but which is not known
  // to be read as pointing where it does, so that a change there would be made to a copy.
  copiesPointee(this: Mut<this>, given: Ref<Expr>): boolean {
    let e: Ref<Expr> = this.seenThrough(given);
    while (e.kind === "member" || e.kind === "index") {
      const holder = partOf(e);
      if (!this.instance.types.has(holder)) return false;
      const type = this.typeOf(holder);
      if (this.typing.kindOf(type) === "ref") {
        let at: Ref<Expr> = bare(holder);
        while (at.kind === "nonNull") at = bare(readsFrom(at));
        return (
          at.kind === "member" &&
          !this.instance.calls.has(at) &&
          this.keptIn(at).length > 0 &&
          !this.pointsOut(holder)
        );
      }
      // A growable array's elements are in its buffer, which a copy of the array shares.
      if (e.kind === "index" && this.typing.kindOf(type) !== "fixed")
        return false;
      e = this.seenThrough(partOf(e));
    }
    return false;
  }

  // Whether a field a check narrowed is read where it lives, in its union's payload or as the whole
  // field, which a type argument may store as the one member its bound lets a check narrow it to.
  private inPlace(this: Mut<this>, e: Ref<Expr>): boolean {
    const read = this.typeOf(e);
    // Stored as the union the check saw, it holds the very member the check left, whichever others
    // would fit that member's type too. What a reference points at is `narrowedPointer`'s to say.
    if (this.typing.kindOf(read) !== "ref" && this.storedAsDeclared(e))
      return true;
    const held = this.heldAs(e);
    if (held === undefined) return false;
    // A type argument holding `undefined` itself makes `T | undefined` the very type `T` is.
    return (
      this.typing.lower(held) === this.typing.lower(read) ||
      keptAsRead(this.typing, held, read)
    );
  }

  // Whether a field stored as a reference, which a check narrowed, still points at what it refers
  // to: read as the one member the check left, it points into the payload of the union it is
  // stored as pointing at, and narrowed to several members it points at a copy laid out as those.
  // Undefined for any other field.
  narrowedPointer(this: Mut<this>, e: Ref<Expr>): boolean | undefined {
    if (this.instance.narrowedFields?.has(e) !== true) return undefined;
    const held = this.heldAs(e);
    const read = this.typeOf(e);
    const to = this.typing.recOf(read);
    if (held === undefined || to?.kind !== "ref") return undefined;
    const pointee = this.pointeeIn(held);
    if (pointee === undefined) return undefined;
    // A number turned into another kind is a copy, never lent to be changed.
    if (!to.mutable && this.typing.readsNumber(pointee, to.to)) return false;
    // Pointing at the union the check saw, it points at the very member the check left.
    const declared = this.instance.narrowedFields?.get(e);
    const seen = declared !== undefined ? this.pointeeIn(declared) : undefined;
    if (
      seen !== undefined &&
      this.typing.kindOf(to.to) !== "union" &&
      this.typing.lower(pointee) === this.typing.lower(seen)
    )
      return true;
    return keptAsRead(this.typing, pointee, to.to);
  }

  // What the one reference in a type points at. An Option of a reference holds the reference
  // itself, which a check reads out of it.
  private pointeeIn(this: Mut<this>, t: Type): Type | undefined {
    let to: Type | undefined = undefined;
    for (const m of membersOf(this.typing, t)) {
      const r = this.typing.recOf(m);
      if (r?.kind !== "ref") continue;
      if (to !== undefined) return undefined;
      to = r.to;
    }
    return to;
  }

  // Whether a field a check narrowed to one member is stored as the union the check saw.
  private storedAsDeclared(this: Mut<this>, e: Ref<Expr>): boolean {
    const declared = this.instance.narrowedFields?.get(e);
    if (declared === undefined) return false;
    const read = this.typeOf(e);
    if (this.typing.kindOf(read) === "union") return false;
    if (this.typing.readsNumber(declared, read)) return false;
    const held = this.heldAs(e);
    if (held === undefined) return false;
    const [stored, seen] = [
      this.typing.lower(held),
      this.typing.lower(declared),
    ];
    if (stored === seen) return true;
    // A reference is held the same whichever lifetime its type is written with: a generic
    // holder stores its type argument without the one written, which the type the check read
    // the field as keeps.
    const a = this.typing.recOf(stored);
    const b = this.typing.recOf(seen);
    if (a?.kind !== "ref" || b?.kind !== "ref") return false;
    return a.mutable === b.mutable && a.to === b.to;
  }

  // A field read a check narrowed to one member, whose place is inside its union's payload,
  // where it is stored as it is read.
  inPayload(this: Mut<this>, e: Ref<Expr>): boolean {
    if (this.storedAsDeclared(e)) return true;
    if (this.instance.narrowedFields?.has(e) !== true) return false;
    // A reference read as one to the member the check left already points at that member.
    if (this.narrowedPointer(e) === true) return true;
    const read = this.typeOf(e);
    if (this.typing.kindOf(read) === "union") return false;
    const held = this.heldAs(e);
    if (held === undefined || this.typing.readsNumber(held, read)) return false;
    return inUnion(this.typing, held, read);
  }

  // Whether a check found in a field what its storage never holds, as an instance's caller may
  // store it, or a part below such a place: what reads there never runs.
  neverHeld(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = this.seenThrough(given);
    if (
      e.kind === "member" &&
      !this.instance.calls.has(e) &&
      this.neverHeld(e.object)
    )
      return true;
    if (e.kind === "index" && this.neverHeld(e.object)) return true;
    if (this.instance.narrowedFields?.has(e) !== true) return false;
    const held = this.heldAs(e);
    if (held === undefined) return false;
    const type = this.typeOf(e);
    const read = membersOf(this.typing, this.typing.unfold(type));
    let seen = new Set<string>();
    for (const h of membersOf(this.typing, this.typing.unfold(held))) {
      for (const r of read) if (this.memberCanHold(h, r, seen)) return false;
    }
    return true;
  }

  // Whether a stored member `h` can hold a value read as `r`, looking inside references
  // and boxed unions (including recursive unions).
  private memberCanHold(
    this: Mut<this>,
    h: Type,
    r: Type,
    seen: Mut<Set<string>>,
  ): boolean {
    const uh = this.typing.unfold(this.typing.unboxed(h));
    const ur = this.typing.unfold(this.typing.unboxed(r));
    if (
      this.typing.fits(uh, ur) ||
      this.typing.unknownGives(uh, ur) ||
      this.typing.numberInto(uh, ur) !== undefined
    )
      return true;
    const rKind = this.typing.kindOf(ur);
    if (rKind === "dyn" || rKind === "interface") return true;
    if (rKind === "literal" && this.typing.fits(ur, uh)) return true;
    const pair = `${this.typing.keyId(uh)} ${this.typing.keyId(ur)}`;
    if (seen.has(pair)) return false;
    seen.add(pair);
    if (this.typing.kindOf(uh) === "union") {
      for (const hm of membersOf(this.typing, uh))
        if (this.memberCanHold(hm, ur, seen)) return true;
      return false;
    }
    if (rKind === "union") {
      for (const rm of membersOf(this.typing, ur))
        if (this.memberCanHold(uh, rm, seen)) return true;
      return false;
    }
    if (this.typing.kindOf(uh) === "ref" && rKind === "ref") {
      const hTo = this.typing.unfold(this.referent(uh));
      const rTo = this.typing.unfold(this.referent(ur));
      const rMembers = membersOf(this.typing, rTo);
      for (const hm of membersOf(this.typing, hTo)) {
        for (const rm of rMembers)
          if (this.memberCanHold(hm, rm, seen)) return true;
      }
      return false;
    }
    return false;
  }

  // What a variable or a field holds, `null` with it, where a check left out only that and it is read
  // as the union of the rest: a field of that union is where it was. Undefined for anything else.
  nullable(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    const local = e.kind === "ident" ? this.instance.locals.get(e) : undefined;
    const held =
      local !== undefined
        ? this.seen(this.arenas.localOf(local).type)
        : this.instance.narrowedFields?.has(e) === true
          ? this.heldAs(e)
          : undefined;
    if (held === undefined || this.typing.kindOf(held) === "ref")
      return undefined;
    const read = this.typeOf(e);
    return opensNull(this.typing, held, read) ? held : undefined;
  }

  // What a field read is stored as, in the type its holder is stored as.
  private heldAs(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (e.kind !== "member") return undefined;
    if (this.neverHeld(e.object)) return undefined;
    const reference = this.referenceKept(e);
    if (reference !== undefined) return this.typing.unfolded(reference);
    const within = this.stored(e.object);
    const field = this.fieldIn(
      this.typing.unfold(this.referent(within)),
      e.name,
      e,
    );
    return field === undefined ? undefined : this.typing.unfolded(field);
  }

  // What a field read as a reference is stored as. The reference is read out of a copy of its
  // holder, so the field needs no one place.
  private referenceKept(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    const read = this.typeOf(e);
    const to = this.pointeeIn(read);
    if (to === undefined) return undefined;
    // Narrowed to several members it points at a copy, where a change to a `Cell` would be lost.
    if (
      this.instance.narrowedFields?.has(e) === true &&
      this.typing.kindOf(to) === "union" &&
      this.typing.interiorMutable(to)
    )
      return undefined;
    const kept = this.keptIn(e);
    return this.agreed(kept);
  }

  // The types a value may be stored as where it is read from, whether or not it has one place
  // there: under a union, a field is what each member that has it and fits what the holder is read
  // as keeps it as. The members may lay out what is between the union and a reference differently,
  // since the reference is read out of whichever the union holds.
  private keptIn(this: Mut<this>, given: Ref<Expr>): Type[] {
    const e = this.seenThrough(given);
    if (e.kind === "nonNull") return this.keptIn(readsFrom(e));
    if (e.kind === "index") return [this.placeType(e)];
    if (e.kind !== "member" || this.instance.calls.has(e))
      return [this.typeOf(e)];
    let holders: Type[] = [];
    for (const within of this.keptIn(e.object)) {
      const whole = this.typing.unfold(this.referent(within));
      const shared = this.typing.recOf(whole);
      const holder = shared?.kind === "shared" ? shared.of : whole;
      for (const m of membersOf(this.typing, holder))
        holders.push(this.typing.unfold(this.typing.unboxed(m)));
    }
    const holderRead = this.typeOf(e.object);
    const read = this.typing.unfold(this.referent(holderRead));
    let found: Type[] = [];
    for (const m of holders) {
      if (!hasFields(this.typing, m)) continue;
      if (holders.length > 1 && !this.typing.fits(m, read)) continue;
      const f = this.typing.field(m as ObjectType | ClassType, e.name);
      if (f !== undefined && !found.includes(f.type)) found.push(f.type);
    }
    return found;
  }

  // The first of the types a value may be stored as, where all keep it alike.
  private agreed(this: Mut<this>, kept: Ref<Type[]>): Type | undefined {
    if (kept.length === 0) return undefined;
    for (const t of kept) if (!this.keptAlike(kept[0]!, t)) return undefined;
    return kept[0]!;
  }

  // Whether two members keep a field alike: as one type, or as references to one.
  private keptAlike(this: Mut<this>, a: Type, b: Type): boolean {
    const [to, other] = [this.pointeeIn(a), this.pointeeIn(b)];
    if (to === undefined || other === undefined)
      return this.typing.lower(a) === this.typing.lower(b);
    return this.typing.lower(to) === this.typing.lower(other);
  }

  // The type a holder stores a field as. A holder stored as a union with no field of that name
  // has no one place for it, whichever member a check narrowed it to: that is recorded as a fault,
  // and nothing is given.
  fieldIn(
    this: Mut<this>,
    holder: Type,
    name: string,
    at: Ref<Expr>,
  ): Type | undefined {
    const own =
      typeof holder === "string" ? undefined : this.typing.field(holder, name);
    if (own !== undefined) return own.type;
    // An optional field an object or instance leaves out is read as empty, from no place.
    if (hasFields(this.typing, holder)) return undefined;
    if (this.faults.first === undefined)
      this.faults.first = heldAsSeveral(name, at);
    return undefined;
  }

  // The type a place holds its value as: a field's or an element's own, or the variable's.
  placeType(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "member") return this.stored(e);
    if (e.kind === "index") {
      const object = this.valueType(e.object);
      if (this.indexes(object))
        return this.typing.rec(this.referent(object) as ArrayType | FixedType)
          .element;
      const held = this.typing.unfold(this.referent(object));
      const heldKind = this.typing.kindOf(held);
      if (heldKind === "object" || heldKind === "class") {
        const idx = this.valueType(e.index);
        const key = this.referent(idx);
        const keyRec = this.typing.recOf(key);
        if (
          keyRec?.kind === "union" &&
          keyRec.members.length >= 2 &&
          keyRec.members.every((m) => this.typing.kindOf(m) === "literal")
        ) {
          let common: Type | undefined = undefined;
          let same = true;
          for (const m of keyRec.members) {
            const mr = this.typing.rec(m as LiteralType);
            const v = mr.value;
            const name =
              typeof v === "string"
                ? v
                : typeof v === "bigint"
                  ? v.toString()
                  : v
                    ? "true"
                    : "false";
            const field = this.typing.field(
              held as ObjectType | ClassType,
              name,
            );
            if (field === undefined) {
              same = false;
              break;
            }
            if (common === undefined) common = field.type;
            else if (field.type !== common) {
              same = false;
              break;
            }
          }
          if (same && common !== undefined) return common;
        }
      }
    }
    if (!this.unknownNumber(e)) return this.typeOf(e);
    const local = this.instance.locals.get(e)!;
    const declared = this.seen(this.arenas.localOf(local).type);
    return this.typing.isUnknown(declared)
      ? this.typing.unknownType()
      : declared;
  }

  // The type a place is stored as. Read through a type parameter's bound, a field may have a
  // wider type than the one it is stored with.
  stored(this: Mut<this>, given: Ref<Expr>): Type {
    const e = this.seenThrough(given);
    if (e.kind === "index") return this.placeType(e);
    if (e.kind !== "member" || this.instance.calls.has(e))
      return this.typeOf(e);
    const from = this.seenThrough(e.object);
    if (this.neverHeld(from)) return this.typeOf(e);
    const kept = this.referenceKept(e);
    const holders: Type[] = kept !== undefined ? this.keptIn(e.object) : [];
    if (kept !== undefined && holders.length > 1)
      return this.inPayload(e) ? this.typeOf(e) : kept;
    const within =
      holders.length === 1
        ? holders[0]!
        : this.nullable(from) !== undefined
          ? this.typeOf(e.object)
          : this.stored(e.object);
    const holder = this.typing.unfold(this.referent(within));
    // A shared value's field is stored in its block's value.
    const shared = this.typing.recOf(holder);
    const object = shared?.kind === "shared" ? shared.of : holder;
    const common = sharedPlace(this.typing, object, e.name);
    if (common !== undefined) return common;
    if (this.inPayload(e) || (object === "null" && this.neverHeld(e)))
      return this.typeOf(e);
    return kept ?? this.fieldIn(object, e.name, e) ?? this.typeOf(e);
  }

  // What a choice gives that may be a place, when a copy of what lives there would change apart from
  // it, as one holding a Cell would: it is read where it lives. Undefined for anything else.
  given(this: Mut<this>, e: Ref<Expr>): Given | undefined {
    const type = this.instance.types.get(e);
    if (
      !this.chooses(e) ||
      type === undefined ||
      !this.typing.changesApart(type) ||
      this.typing.kindOf(type) === "ref" ||
      this.instance.coercions.has(e)
    )
      return undefined;
    const to = this.seen(type);
    const given = this.gives(e, to, []);
    return given.place ? given : undefined;
  }

  // Whether an arm gives a name it binds that lives no longer than the arm.
  givesBound(this: Mut<this>, subject: Ref<Expr>, arm: Ref<MatchArm>): boolean {
    return (
      arm.body.kind !== "block" && givesOne(arm.body, this.passed(subject, arm))
    );
  }

  // The names an arm binds that live no longer than the arm: those holding their part rather than
  // pointing at it, or pointing into a subject made for the match.
  private passed(
    this: Mut<this>,
    subject: Ref<Expr>,
    arm: Ref<MatchArm>,
  ): string[] {
    const passing = this.passes(subject);
    let names: string[] = [];
    for (const b of bindings(arm.pattern)) {
      const local = this.instance.locals.getById(b.id);
      const type =
        local !== undefined ? this.arenas.localOf(local).type : undefined;
      if (passing || this.typing.kindOf(type) !== "ref") names.push(b.name);
    }
    return names;
  }

  // Whether an expression gives what its operand is, or a member of it.
  private opens(e: Ref<Expr>): boolean {
    return (
      e.kind === "nonNull" ||
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "unsafe"
    );
  }

  // Whether an expression picks one of several values, itself or in what it unwraps.
  private chooses(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = bare(given);
    if (this.opens(e)) return this.chooses(readsFrom(e));
    return (
      e.kind === "conditional" ||
      e.kind === "match" ||
      (e.kind === "binary" && e.op === "??")
    );
  }

  // What `given` is, lent as `to`. A name in `held` lives in an arm around it, so is no place.
  private gives(
    this: Mut<this>,
    given: Ref<Expr>,
    to: Type,
    held: Ref<string[]>,
  ): Given {
    let out: Given = { place: false, passing: false, made: [] };
    const type = this.instance.types.get(given);
    if (type === undefined || type === "never") return out;
    if (this.typing.kindOf(type) === "ref") return { ...out, place: true };
    const e = bare(given);
    if (this.opens(e) && this.chooses(e))
      return this.givesWhole(readsFrom(e), held);
    if (e.kind === "conditional")
      return joined(this.gives(e.then, to, held), this.gives(e.else, to, held));
    if (e.kind === "binary" && e.op === "??")
      return joined(
        this.givesWhole(e.left, held),
        this.gives(e.right, to, held),
      );
    if (e.kind === "match") {
      for (const arm of e.arms) {
        if (arm.body.kind === "block")
          out.made.push({ id: arm.body.id, type: to });
        else {
          const names = [...held, ...this.passed(e.subject, arm)];
          out = joined(out, this.gives(arm.body, to, names));
        }
      }
      return out;
    }
    if (this.makes(e))
      return {
        place: false,
        passing: this.typing.lower(type) !== this.typing.lower(to),
        made: [{ id: given.id, type: to }],
      };
    const own = givesOne(e, held);
    return { place: !own, passing: own || this.passes(e), made: [] };
  }

  private givesWhole(
    this: Mut<this>,
    e: Ref<Expr>,
    held: Ref<string[]>,
  ): Given {
    const type = this.instance.types.get(e) ?? "never";
    const to = this.seen(type);
    return this.gives(e, to, held);
  }

  // Whether an expression makes its value, rather than reading one that lives somewhere.
  private makes(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = bare(given);
    if (this.typing.kindOf(this.instance.types.get(e)) === "ref") return false;
    switch (e.kind) {
      case "ident":
      case "this":
      case "super":
      case "index":
      case "assign":
        return false;
      case "member":
        return this.instance.calls.has(e);
      default:
        return !this.opens(e) || this.makes(readsFrom(e));
    }
  }

  // Whether what an expression reads is, or is part of, a value made for it.
  private passes(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = bare(given);
    if (this.typing.kindOf(this.instance.types.get(e)) === "ref") return false;
    if (this.chooses(e)) {
      const out = this.givesWhole(e, []);
      return out.passing || out.made.length > 0;
    }
    if (this.makes(e)) return true;
    if (e.kind === "member" || e.kind === "index")
      return this.passes(partOf(e));
    if (this.opens(e)) return this.passes(readsFrom(e));
    return false;
  }
}
