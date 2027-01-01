import {
  isLock,
  integerInfo,
  isInteger,
  TypeMap,
  type Field,
  type Type,
  type UnionType,
  type Typing,
} from "./typing.fsh";
import { needsDrop, soleOf } from "./places.fsh";

type Sizes = TypeMap<Type, [usize, usize]>;

// A type's size in bytes as it is laid out.
export const byteSize = (typing: Ref<Typing>, t: Type): usize =>
  size(typing, t, new TypeMap<Type, [usize, usize]>())[0];

// Whether a pointer to a `stored` points at a `read` too: `read` is the fields `stored` starts with.
// A pattern's name can then borrow the part where it lives, though a type parameter's bound reads
// it as less than the type argument stores. Codegen and the move check both ask.
export function startsWith(
  typing: Mut<Typing>,
  stored: Type,
  read: Type,
): boolean {
  if (typeof stored === "string" || typeof read === "string") return false;
  const [whole, start] = [typing.rec(stored), typing.rec(read)];
  if (whole.kind === "union" && start.kind === "union") {
    const [held, given] = [soleOf(typing, stored), soleOf(typing, read)];
    if (held === undefined || given === undefined) return false;
    // A union that leads back to itself keeps a large member in a block of its own.
    if (byteSize(typing, held) > INLINE_BYTES && typing.holdsRecursive(stored))
      return false;
    if (typing.keptWhole(held) !== typing.keptWhole(given)) return false;
    return (
      whole.members.indexOf("null") === start.members.indexOf("null") &&
      startsWith(typing, held, given)
    );
  }
  if (start.kind !== "object") return false;
  if (whole.kind !== "object" && whole.kind !== "class") return false;
  if (whole.kind === "class" && whole.base !== undefined)
    return startsWith(typing, whole.base, read);
  const wholeFields = typing.storedFields(stored);
  const startFields = typing.storedFields(read);
  if (startFields.length > wholeFields.length) return false;
  for (let i: usize = 0; i < startFields.length; i++) {
    const a: Ref<Field> = wholeFields[i]!;
    const b: Ref<Field> = startFields[i]!;
    if (a.name !== b.name) return false;
    const [held, given] = [typing.lower(a.type), typing.lower(b.type)];
    if (held === given) continue;
    // More in a field moves those after it, and may align it further along itself.
    if (i + 1 < startFields.length || !startsWith(typing, held, given))
      return false;
    if (
      placedParts(typing, stored)[i]!.offset !==
      placedParts(typing, read)[i]!.offset
    )
      return false;
  }
  return true;
}

// Whether a pointer to a `from` is one to a `to` as it is: the base an instance starts with, or the
// fields an object does.
export function pointsAt(typing: Mut<Typing>, from: Type, to: Type): boolean {
  return (
    typing.lower(from) === typing.lower(to) ||
    (typing.kindOf(from) === "class" && typing.isSubclass(from, to)) ||
    startsWith(typing, from, to)
  );
}

// How many 64-bit words a union's payload takes: enough for its largest member.
export function words(typing: Ref<Typing>, t: UnionType): usize {
  const known = typing.unionWords.get(t);
  if (known !== undefined) return known;
  return wordsOf(typing, t, new TypeMap<Type, [usize, usize]>());
}

// Every union's payload words, for codegen, which asks for them over and over: a union's size
// walks every member's layout, and nested unions walk theirs again.
export function allWords(typing: Ref<Typing>): TypeMap<UnionType, usize> {
  let memo = new TypeMap<Type, [usize, usize]>();
  let out = new TypeMap<UnionType, usize>();
  for (const t of typing.unionTypes()) out.set(t, wordsOf(typing, t, memo));
  return out;
}

function wordsOf(typing: Ref<Typing>, t: UnionType, memo: Mut<Sizes>): usize {
  let max: usize = 0;
  const members = typing.rec(t).members;
  const large = largeMembers(typing, t, memo);
  for (const m of members) {
    const bytes: usize = large.includes(m) ? 8 : size(typing, m, memo)[0];
    max = Math.max(max as f64, bytes as f64) as usize;
  }
  return Math.ceil((max as f64) / 8) as usize;
}

// The most bytes an object takes in a union's payload: with the tag, a cache line.
const INLINE_BYTES: usize = 56;

// The members a union keeps behind a pointer to a block of their own, so that a tree's nodes take
// what most of them hold rather than what the largest does: each object over INLINE_BYTES that owns
// something, in a union that leads back to itself, as a tree's does. One owning nothing is copied
// freely, which a block can't be. Nothing about the union's other members counts: what narrowing
// reads a union as has fewer members, or a recursive one's in its place, and must hold the same
// member the same way, since reading makes no block.
// A member holding a Cell, a Lock or an Atomic in itself is kept so in every union, since what a
// narrowed union or a `!` reads would otherwise be a copy, which changes apart from it.
function largeMembers(
  typing: Ref<Typing>,
  t: UnionType,
  memo: Mut<Sizes>,
): Type[] {
  const r = typing.recUnion(t);
  if (r.unknown === true) return [];
  const recursive = typing.holdsRecursive(t);
  let large: Type[] = [];
  for (const m of r.members) {
    const held = typing.unboxed(m);
    if (typing.keptWhole(held)) {
      large.push(m);
      continue;
    }
    if (!recursive) continue;
    if (typeof held === "string") continue;
    const o = typing.recRef(held);
    if (o.kind !== "object" || o.tuple === true || o.match === true) continue;
    if (size(typing, held, memo)[0] > INLINE_BYTES && needsDrop(typing, held))
      large.push(m);
  }
  return large;
}

// Has each union hold its large members as pointers to them, as every later look at its members
// lays them out, until `unboxMembers`. For codegen alone: the checker sees every member as it is
// written.
export function boxMembers(typing: Mut<Typing>): void {
  let memo = new TypeMap<Type, [usize, usize]>();
  // Lowering a member may make a union, which is held the same way.
  let seen: usize = 0;
  for (;;) {
    const all = typing.unionTypes();
    if (seen === all.length) break;
    for (const t of all.slice(seen as i64)) {
      typing.orderAsRead(t);
      const large = largeMembers(typing, t, memo);
      if (large.length > 0) typing.boxIn(t, large);
    }
    seen = all.length;
  }
  typing.boxing = true;
}

export function unboxMembers(typing: Mut<Typing>): void {
  typing.boxing = false;
  for (const t of typing.unionTypes()) typing.unboxIn(t);
}

// A type's size and alignment in bytes, as LLVM lays out its IR type on the 64-bit targets
// Fish supports.
function size(typing: Ref<Typing>, t: Type, memo: Mut<Sizes>): [usize, usize] {
  const known = memo.get(t);
  if (known !== undefined) return known;
  const found = measured(typing, t, memo);
  memo.set(t, found);
  return found;
}

function measured(
  typing: Ref<Typing>,
  t: Type,
  memo: Mut<Sizes>,
): [usize, usize] {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  if (r?.kind === "brand") return size(typing, r.base, memo);
  if (r?.kind === "pattern") return [8, 8];
  if (r?.kind === "array") return [24, 8];
  if (r?.kind === "fixed") {
    const [bytes, align] = size(typing, r.element, memo);
    return [
      (Math.ceil((bytes as f64) / (align as f64)) as usize) * align * r.size,
      align,
    ];
  }
  if (r?.kind === "dyn") return [16, 8];
  if (isInteger(t)) {
    const b = integerInfo(t).bits / 8;
    return [b, b];
  }
  if (t === "f32") return [4, 4];
  if (t === "f64") return [8, 8];
  if (t === "boolean") return [1, 1];
  if (t === "null" || t === "never" || t === "void") return [0, 1];
  if (t === "string" || t === "bigint" || t === "symbol") return [8, 8];
  if (r === undefined) return [0, 1];
  if (
    r.kind === "ref" ||
    r.kind === "pointer" ||
    r.kind === "handle" ||
    r.kind === "shared" ||
    r.kind === "block" ||
    r.kind === "map" ||
    r.kind === "regex" ||
    r.kind === "recursive"
  )
    return [8, 8];
  if (typing.heldFrame(t)) return [8, 8];
  // The tag is padded to the 8-byte alignment of the payload words, even when there are none.
  if (r.kind === "union")
    return [8 + 8 * wordsOf(typing, t as UnionType, memo), 8];
  if (r.kind === "interior" && !isLock(r)) return size(typing, r.of, memo);
  const parts: [usize, usize][] = partsOf(typing, t).map(([, p]) =>
    size(typing, p, memo),
  );
  let align: usize = 1;
  for (const [, a] of parts) align = Math.max(align as f64, a as f64) as usize;
  let bytes: usize = 0;
  for (const [n, a] of parts)
    bytes = (Math.ceil((bytes as f64) / (a as f64)) as usize) * a + n;
  return [(Math.ceil((bytes as f64) / (align as f64)) as usize) * align, align];
}

// The parts a struct-like type is laid out from, in order, each by name: the base an instance
// embeds, then its fields; a lock's state, then what it guards.
function partsOf(typing: Ref<Typing>, t: Type): [string, Type][] {
  const r = typing.rec(t as Exclude<Type, string>);
  if (r.kind === "interior")
    return [
      ["lock", "i32"],
      ["value", r.of],
    ];
  let out: [string, Type][] = [];
  if (r.kind === "class" && r.base !== undefined) out.push(["(base)", r.base]);
  const fields: Field[] =
    r.kind === "generator" || r.kind === "future"
      ? r.frame
      : typing.storedFields(t as Exclude<Type, string>);
  for (const f of fields) out.push([f.name, f.type]);
  if (r.kind === "closure") out.push(["(fnId)", "u64"]);
  return out;
}

// A part of a struct-like type where it is laid out.
export type Placed = {
  name: string;
  type: Type;
  offset: usize;
  size: usize;
  align: usize;
};

// A type's size and alignment in bytes.
export const sizeOf = (typing: Ref<Typing>, t: Type): [usize, usize] =>
  size(typing, t, new TypeMap<Type, [usize, usize]>());

// Where each part of a struct-like type sits, as `fishc layout` prints it.
export function placedParts(typing: Ref<Typing>, t: Type): Placed[] {
  let memo = new TypeMap<Type, [usize, usize]>();
  let parts: Placed[] = [];
  let at: usize = 0;
  for (const [name, p] of partsOf(typing, t)) {
    const [n, a] = size(typing, p, memo);
    at = (Math.ceil((at as f64) / (a as f64)) as usize) * a;
    parts.push({ name, type: p, offset: at, size: n, align: a });
    at += n;
  }
  return parts;
}
