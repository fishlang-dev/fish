import {
  isLock,
  integerInfo,
  isInteger,
  TypeMap,
  type ClassType,
  type Field,
  type Type,
  type UnionType,
  type Typing,
} from "./typing.fsh";
import { needsDrop, soleOf } from "./places.fsh";
import { soaElementClass, soaFields } from "./soa.fsh";

type Sizes = TypeMap<Type, [usize, usize]>;

// Whether a value of `t` is laid out as a non-null LLVM `ptr` managed by Fish (never 0x0).
// Excludes `Pointer<T>` (since `nullPtr()` is 0x0), `@c` structs/unions, and Rust FFI handles.
export function isNonNullPointer(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return t === "string" || t === "bigint";
  const r = typing.recRef(t);
  if (r.kind === "brand") return isNonNullPointer(typing, r.base);
  if (r.kind === "param" && r.concrete !== undefined && r.within !== true)
    return isNonNullPointer(typing, r.concrete);
  if (r.kind === "pattern") return true;
  if (r.kind === "pointer" || r.kind === "class") return false;
  if (
    r.kind === "ref" ||
    r.kind === "handle" ||
    r.kind === "shared" ||
    r.kind === "block" ||
    r.kind === "map" ||
    r.kind === "regex" ||
    r.kind === "recursive"
  )
    return true;
  if (typing.heldFrame(t)) return true;
  return false;
}

// When `t` is a 2-member union of `"null"` and one Fish-managed non-null pointer type, returns
// that non-null member; `t` is then laid out as a single `ptr` (0x0 for null) with no tag.
export function nullPointerMember(
  typing: Ref<Typing>,
  t: Type,
): Type | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.recRef(t);
  if (r.kind !== "union" || r.unknown === true || r.members.length !== 2)
    return undefined;
  const a = r.members[0]!;
  const b = r.members[1]!;
  const other = a === "null" ? b : b === "null" ? a : undefined;
  if (other === undefined) return undefined;
  return isNonNullPointer(typing, other) ? other : undefined;
}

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
    if (
      (nullPointerMember(typing, stored) !== undefined) !==
      (nullPointerMember(typing, read) !== undefined)
    )
      return false;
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
  typing.cacheFieldOrders();
  // Populate padded LLVM slot indices for every class once all class fields are laid out.
  for (const t of typing.typeIds()) {
    if (typing.kindOf(t) !== "class") continue;
    const c = t as ClassType;
    const padded = computeClassSlots(typing, c);
    if (padded !== undefined) {
      let r = typing.rec(c);
      r.fieldSlots = padded.slots;
      typing.setRec(c, r);
    } else if (typing.recClass(c).fieldSlots !== undefined) {
      let r = typing.rec(c);
      r.fieldSlots = undefined;
      typing.setRec(c, r);
    }
  }
}

export function unboxMembers(typing: Mut<Typing>): void {
  typing.boxing = false;
  typing.layoutOrders.clear();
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
  if (r?.kind === "array") {
    const soa = soaElementClass(typing, t);
    if (soa !== undefined) return [24 * soaFields(typing, soa).length, 8];
    return [24, 8];
  }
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
  // The tag is padded to the 8-byte alignment of the payload words, even when there are none,
  // except when null joins a single non-null pointer (laid out as a single 8-byte `ptr`).
  if (r.kind === "union") {
    if (nullPointerMember(typing, t) !== undefined) return [8, 8];
    if (
      !typing.boxing &&
      r.unknown !== true &&
      r.members.length === 2 &&
      r.members.includes("null")
    ) {
      const other = r.members[0]! === "null" ? r.members[1]! : r.members[0]!;
      if (largeMembers(typing, t as UnionType, memo).includes(other))
        return [8, 8];
    }
    return [8 + 8 * wordsOf(typing, t as UnionType, memo), 8];
  }
  if (r.kind === "interior" && !isLock(r)) return size(typing, r.of, memo);
  if (r.kind === "class" && r.cUnion === true) {
    let align: usize = r.align ?? 1;
    let maxBytes: usize = 0;
    for (const f of r.fields) {
      const [n, a] = size(typing, f.type, memo);
      const eff = Math.max(a as f64, (f.align ?? 1) as f64) as usize;
      align = Math.max(align as f64, eff as f64) as usize;
      maxBytes = Math.max(maxBytes as f64, n as f64) as usize;
    }
    return [
      (Math.ceil((maxBytes as f64) / (align as f64)) as usize) * align,
      align,
    ];
  }
  const list = partsOf(typing, t);
  let align: usize = r.kind === "class" ? (r.align ?? 1) : 1;
  let bytes: usize = 0;
  for (const [, p, fieldAlign] of list) {
    const [n, a] = size(typing, p, memo);
    const eff = Math.max(a as f64, (fieldAlign ?? 1) as f64) as usize;
    align = Math.max(align as f64, eff as f64) as usize;
    bytes = (Math.ceil((bytes as f64) / (eff as f64)) as usize) * eff + n;
  }
  return [(Math.ceil((bytes as f64) / (align as f64)) as usize) * align, align];
}

// The alignment LLVM's DataLayout assigns to `llvmOf(typing, t)` without custom `@align` or
// `@c union` overrides. Used to determine when explicit padding fields or `, align N` annotations
// are needed in LLVM IR.
function llvmAlign(
  typing: Ref<Typing>,
  t: Type,
  memo: Mut<TypeMap<Type, usize>>,
): usize {
  const known = memo.get(t);
  if (known !== undefined) return known;
  const a = measuredLlvmAlign(typing, t, memo);
  memo.set(t, a);
  return a;
}

function measuredLlvmAlign(
  typing: Ref<Typing>,
  t: Type,
  memo: Mut<TypeMap<Type, usize>>,
): usize {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  if (r?.kind === "brand") return llvmAlign(typing, r.base, memo);
  if (r?.kind === "pattern" || r?.kind === "array" || r?.kind === "dyn")
    return 8;
  if (r?.kind === "fixed") return llvmAlign(typing, r.element, memo);
  if (isInteger(t)) return integerInfo(t).bits / 8;
  if (t === "f32") return 4;
  if (t === "f64") return 8;
  if (t === "boolean" || t === "null" || t === "never" || t === "void")
    return 1;
  if (t === "string" || t === "bigint" || t === "symbol") return 8;
  if (r === undefined) return 1;
  if (
    r.kind === "ref" ||
    r.kind === "pointer" ||
    r.kind === "handle" ||
    r.kind === "shared" ||
    r.kind === "block" ||
    r.kind === "map" ||
    r.kind === "regex" ||
    r.kind === "recursive" ||
    typing.heldFrame(t)
  )
    return 8;
  if (r.kind === "union") return 8;
  if (r.kind === "interior" && !isLock(r)) return llvmAlign(typing, r.of, memo);
  if (r.kind === "class" && r.cUnion === true) return 1;
  let align: usize = 1;
  for (const [, p] of partsOf(typing, t)) {
    const a = llvmAlign(typing, p, memo);
    align = Math.max(align as f64, a as f64) as usize;
  }
  return align;
}

export const llvmAlignOf = (typing: Ref<Typing>, t: Type): usize =>
  llvmAlign(typing, t, new TypeMap<Type, usize>());

// Padding and LLVM struct slot indices for a class when `@align` (on the class, a field, or a
// nested type) requires explicit `[N x i8]` padding fields in its LLVM struct definition.
// Returns undefined when LLVM's natural struct layout already matches `sizeOf` and `placedParts`.
export type PaddedLayout = {
  slots: usize[];
  pads: Map<usize, usize>;
  tailPad: usize;
};

export function computeClassSlots(
  typing: Ref<Typing>,
  t: ClassType,
): PaddedLayout | undefined {
  const r = typing.rec(t);
  if (r.cUnion === true) return undefined;
  let sizeMemo = new TypeMap<Type, [usize, usize]>();
  let llvmMemo = new TypeMap<Type, usize>();
  let slots: usize[] = [];
  let pads = new Map<usize, usize>();
  let at: usize = 0;
  let slot: usize = 0;
  let desiredStructAlign: usize = r.align ?? 1;
  let llvmStructAlign: usize = 1;
  let needsPad = false;
  if (r.base !== undefined) {
    const [bSize, bAlign] = size(typing, r.base, sizeMemo);
    const bLlvm = llvmAlign(typing, r.base, llvmMemo);
    desiredStructAlign = Math.max(
      desiredStructAlign as f64,
      bAlign as f64,
    ) as usize;
    llvmStructAlign = Math.max(llvmStructAlign as f64, bLlvm as f64) as usize;
    at = bSize;
    slot = 1;
  }
  const fields = typing.storedFields(t);
  const order = typing.fieldOrder(t);
  for (let i: usize = 0; i < fields.length; i++) slots.push(0);
  for (let i: usize = 0; i < fields.length; i++) {
    const f: Ref<Field> = fields[i]!;
    const [fSize, fAlign] = size(typing, f.type, sizeMemo);
    const fLlvm = llvmAlign(typing, f.type, llvmMemo);
    const effAlign = Math.max(fAlign as f64, (f.align ?? 1) as f64) as usize;
    desiredStructAlign = Math.max(
      desiredStructAlign as f64,
      effAlign as f64,
    ) as usize;
    llvmStructAlign = Math.max(llvmStructAlign as f64, fLlvm as f64) as usize;
    const naturalOffset =
      (Math.ceil((at as f64) / (fLlvm as f64)) as usize) * fLlvm;
    const desiredOffset =
      (Math.ceil((at as f64) / (effAlign as f64)) as usize) * effAlign;
    if (desiredOffset > naturalOffset) {
      pads.set(i, desiredOffset - at);
      slot++;
      needsPad = true;
    }
    slots[order[i]!] = slot;
    slot++;
    at = desiredOffset + fSize;
  }
  const desiredSize =
    (Math.ceil((at as f64) / (desiredStructAlign as f64)) as usize) *
    desiredStructAlign;
  const naturalSize =
    (Math.ceil((at as f64) / (llvmStructAlign as f64)) as usize) *
    llvmStructAlign;
  const tailPad: usize = desiredSize > naturalSize ? desiredSize - at : 0;
  if (tailPad > 0) needsPad = true;
  if (!needsPad) return undefined;
  return { slots, pads, tailPad };
}

// The parts a struct-like type is laid out from, in order, each by name: the base an instance
// embeds, then its fields; a lock's state, then what it guards.
function partsOf(
  typing: Ref<Typing>,
  t: Type,
): [string, Type, usize | undefined][] {
  const r = typing.rec(t as Exclude<Type, string>);
  if (r.kind === "interior")
    return [
      ["lock", "i32", undefined],
      ["value", r.of, undefined],
    ];
  let out: [string, Type, usize | undefined][] = [];
  if (r.kind === "class" && r.base !== undefined)
    out.push(["(base)", r.base, undefined]);
  const fields: Field[] =
    r.kind === "generator" || r.kind === "future"
      ? r.frame
      : typing.storedFields(t as Exclude<Type, string>);
  for (const f of fields) out.push([f.name, f.type, f.align]);
  if (r.kind === "closure") out.push(["(fnId)", "u64", undefined]);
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
  const r = typeof t === "string" ? undefined : typing.rec(t);
  if (r !== undefined && r.kind === "class" && r.cUnion === true) {
    let parts: Placed[] = [];
    for (const f of r.fields) {
      const [n, a] = size(typing, f.type, memo);
      const eff = Math.max(a as f64, (f.align ?? 1) as f64) as usize;
      parts.push({ name: f.name, type: f.type, offset: 0, size: n, align: eff });
    }
    return parts;
  }
  let parts: Placed[] = [];
  let at: usize = 0;
  for (const [name, p, fieldAlign] of partsOf(typing, t)) {
    const [n, a] = size(typing, p, memo);
    const eff = Math.max(a as f64, (fieldAlign ?? 1) as f64) as usize;
    at = (Math.ceil((at as f64) / (eff as f64)) as usize) * eff;
    parts.push({ name, type: p, offset: at, size: n, align: eff });
    at += n;
  }
  return parts;
}
