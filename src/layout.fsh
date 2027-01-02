import type { Builder } from "./arithmetic.fsh";
import assert from "std:assert";
import { category, ofKind, typeofTest } from "./narrow.fsh";
import type { Expr } from "./parser.fsh";
import { rustClassOf } from "./rust.fsh";
import { soaElementClass, soaFields, soaLlvm } from "./soa.fsh";
import {
  byteSize,
  computeClassSlots,
  llvmAlignOf,
  nullPointerMember,
  placedParts,
  pointsAt,
  sizeOf,
  words,
} from "./sizes.fsh";
import { handsBlock } from "./places.fsh";
import { isWasm } from "./target.fsh";
import {
  floatEquality,
  type FloatEquality,
  type Tables,
  type Kind,
  type Verdict,
} from "./compilation.fsh";
import {
  idOf,
  integerInfo,
  isInteger,
  isLock,
  isNumeric,
  literalText,
  range,
  TypeMap,
  type ArrayType,
  type ClassType,
  type Field,
  type FixedType,
  type FutureType,
  type GeneratorType,
  type Hole,
  type Integer,
  type LiteralType,
  type Numeric,
  type ObjectType,
  type Refinement,
  type Type,
  type UnionType,
  type Typing,
} from "./typing.fsh";

// How each type is laid out in LLVM IR, and how a value moves between two types that hold it
// differently.

function primitive(t: string): string {
  if (t === "i8" || t === "u8") return "i8";
  if (t === "i16" || t === "u16") return "i16";
  if (t === "i32" || t === "u32") return "i32";
  if (
    t === "i64" ||
    t === "u64" ||
    t === "isize" ||
    t === "usize" ||
    t === "symbol"
  )
    return "i64";
  if (t === "i128" || t === "u128") return "i128";
  if (t === "f32") return "float";
  if (t === "f64") return "double";
  if (t === "boolean") return "i1";
  // A type parameter may stand for `void`, whose one value is then held as `undefined` is.
  if (t === "null" || t === "never" || t === "void") return "{}";
  return "ptr";
}

// A type with a brand, a pattern or a settled type parameter read through, without making any new
// type.
function settled(typing: Ref<Typing>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = typing.recRef(t);
  if (r.kind === "brand") return r.base;
  if (r.kind === "pattern") return "string";
  if (r.kind === "param" && r.concrete !== undefined && r.within !== true)
    return settled(typing, r.concrete);
  return t;
}

// A type's own part of its color, apart from the types inside it, and those types in order.
type Shape = { text: string; inner: Type[] };

function shapeOf(typing: Ref<Typing>, t: Type): Shape {
  if (typeof t === "string") return { text: t, inner: [] };
  const r = typing.recRef(t);
  // A generic class's arguments don't settle its layout: a field's type may ask whether one is a
  // given brand or a Map of something. So it is colored by its base and fields too, and by which
  // arguments are branded, as `nameFrom` names those apart from what they are based on.
  if (r.kind === "class" && r.generic !== undefined) {
    const args: Ref<Type[]> = r.generic.args;
    let inner: Type[] = [...args];
    if (r.base !== undefined) inner.push(r.base);
    for (const f of r.fields) inner.push(f.type);
    return {
      text: `class ${r.generic.name}<${args.map((a) => (unbranded(typing, a) !== a ? "#" : "")).join(",")}>`,
      inner,
    };
  }
  if (r.kind === "class") return { text: `class ${r.name}`, inner: [] };
  if (r.kind === "object")
    return {
      text: `{${r.fields.map((f) => f.name).join(",")}}${r.tuple === true ? "t" : ""}`,
      inner: r.fields.map((f) => f.type),
    };
  if (r.kind === "union") return { text: "|", inner: [...r.members] };
  if (r.kind === "array") return { text: "[]", inner: [r.element] };
  if (r.kind === "fixed") return { text: `[${r.size}]`, inner: [r.element] };
  if (r.kind === "literal")
    return {
      text:
        typeof r.value === "string"
          ? JSON.stringify(r.value)
          : typeof r.value === "boolean"
            ? `${r.value}`
            : `${literalText(r.value)}n`,
      inner: [],
    };
  if (r.kind === "interior") return { text: `${r.which}<>`, inner: [r.of] };
  // Any other type is laid out as what it holds, as `layoutOf` reads it, so it is colored by that. A
  // frame's fields are named after its locals' numbers, which every edit to a program moves.
  if (r.kind === "generator" || r.kind === "future")
    return {
      text: `${r.kind}(${r.frame.length})`,
      inner: r.frame.map((f) => f.type),
    };
  return {
    text: `${r.kind}(${r.fields.map((f) => f.name).join(",")})`,
    inner: r.fields.map((f) => f.type),
  };
}

// The color of every type `roots` reach, from only what each holds, so a type is colored the same
// whatever else the program has or the order its types were made in, which a name spelled from
// wherever a self-referring type was first met isn't. A type that reaches no cycle is hashed from
// its shape and its inner types' colors, however deep they go. The types of one cycle, each of
// which reaches every other, are refined together: first their shapes, then each round their inner
// types' colors from the round before, until a round splits them no further, which tells apart
// any two of them that differ. A color is two hashes, each scrambled and combined modulo a prime
// below 2^31, so the arithmetic stays exact in an i64 and in a double.
// `known` holds the colors of types already colored, and `signatures` the color of each cycle's
// type by what it holds, which a type made later and holding the same is colored as; the
// signatures this coloring finds are added to `found`.
function colored(
  typing: Ref<Typing>,
  roots: Ref<Type[]>,
  known: Ref<TypeMap<Type, [i64, i64]>>,
  signatures: Ref<Map<string, [i64, i64]>>,
  found: Mut<Map<string, [i64, i64]>>,
): TypeMap<Type, [i64, i64]> {
  let index = new TypeMap<Type, usize>();
  let types: Type[] = [];
  let shapes: Shape[] = [];
  let queue: Type[] = [];
  for (const t of roots) queue.push(unbranded(typing, t));
  while (queue.length > 0) {
    const t = queue.pop()!;
    if (typeof t === "string" || index.has(t)) continue;
    index.set(t, types.length);
    types.push(t);
    // A type colored already keeps its color, and nothing it reaches needs coloring again: it
    // can't reach a type made after it.
    if (known.has(t)) {
      shapes.push({ text: "", inner: [] });
      continue;
    }
    let shape = shapeOf(typing, t);
    // A brand is laid out as its base and held as one, so it is colored as its base, and a
    // pattern as a string.
    shape.inner = shape.inner.map((c) => unbranded(typing, c));
    for (const c of shape.inner)
      if (typeof c !== "string" && !index.has(c)) queue.push(c);
    shapes.push(shape);
  }
  // Each type's shape hashed once, and each inner type as its index, or as a primitive's place
  // among the primitives, below 0.
  let shapeA: i64[] = [];
  let shapeB: i64[] = [];
  let inner: i64[][] = [];
  let primitives: string[] = [];
  for (const x of shapes) {
    shapeA.push(hashed(x.text, 131, PRIME_A));
    shapeB.push(hashed(x.text, 137, PRIME_B));
    let edges: i64[] = [];
    for (const c of x.inner)
      edges.push(
        typeof c === "string"
          ? -1 - (primitiveAt(primitives, c) as i64)
          : (index.get(c)! as i64),
      );
    inner.push(edges);
  }
  // A primitive's hash in each lane, worked out once.
  let primitiveA: i64[] = [];
  let primitiveB: i64[] = [];
  for (const p of primitives) {
    primitiveA.push(hashed(p, 131, PRIME_A));
    primitiveB.push(hashed(p, 137, PRIME_B));
  }
  let colorA: i64[] = [...shapeA];
  let colorB: i64[] = [...shapeB];
  for (let i: usize = 0; i < types.length; i++) {
    const was = known.get(types[i]!);
    if (was !== undefined) {
      colorA[i] = was![0];
      colorB[i] = was![1];
    }
  }
  // Types that are told apart by nothing they hold are one type to color, as codegen holds them
  // alike: a record with optional fields and its copy with them required, the one inside a cycle
  // and the other only reaching it, would otherwise be colored by two different methods.
  let groups = cyclesOf(inner);
  let kept: boolean[] = [];
  for (const t of types) kept.push(known.has(t));
  let reaches: boolean[] = [];
  for (let i: usize = 0; i < types.length; i++) reaches.push(false);
  for (const group of groups) {
    const cyclic =
      group.length > 1 || inner[group[0]!]!.includes(group[0]! as i64);
    let r = cyclic;
    for (const i of group)
      for (const c of inner[i]!) if (c >= 0 && reaches[c as usize]!) r = true;
    for (const i of group) reaches[i] = r && !kept[i]!;
  }
  // Types reaching no cycle are colored exactly first, from what they hold.
  for (const group of groups) {
    const i = group[0]!;
    if (group.length > 1 || reaches[i]! || kept[i]!) continue;
    const [x, y] = combined(
      shapeA[i]!,
      shapeB[i]!,
      inner[i]!,
      colorA,
      colorB,
      primitiveA,
      primitiveB,
      undefined,
      1,
    );
    const key = signatureOf(
      shapeA[i]!,
      shapeB[i]!,
      inner[i]!,
      colorA,
      colorB,
      primitiveA,
      primitiveB,
    );
    const same = signatures.get(key);
    colorA[i] = same !== undefined ? same![0] : x;
    colorB[i] = same !== undefined ? same![1] : y;
  }
  // The rest are partitioned by what they hold until the partition splits no further.
  let cls: i64[] = [];
  let count: usize;
  {
    let ids = new Map<string, i64>();
    for (let i: usize = 0; i < types.length; i++) {
      if (!reaches[i]!) {
        cls.push(-1);
        continue;
      }
      const key = `${shapeA[i]!}.${shapeB[i]!}.${inner[i]!.length}`;
      if (!ids.has(key)) ids.set(key, ids.size as i64);
      cls.push(ids.get(key)!);
    }
    count = ids.size;
  }
  for (;;) {
    let ids = new Map<string, i64>();
    let next: i64[] = [];
    for (let i: usize = 0; i < types.length; i++) {
      if (!reaches[i]!) {
        next.push(-1);
        continue;
      }
      let key = `${cls[i]!}`;
      for (const c of inner[i]!)
        key +=
          c < 0
            ? `,p${-1 - c}`
            : reaches[c as usize]!
              ? `,c${cls[c as usize]!}`
              : `,x${colorA[c as usize]!}.${colorB[c as usize]!}`;
      if (!ids.has(key)) ids.set(key, ids.size as i64);
      next.push(ids.get(key)!);
    }
    cls = next;
    if (ids.size === count) break;
    count = ids.size;
  }
  // Each class is colored through one of its types, the first met, which every edge then leads to.
  let first = new Map<i64, usize>();
  for (let i: usize = 0; i < types.length; i++)
    if (reaches[i]! && !first.has(cls[i]!)) first.set(cls[i]!, i);
  let merged: i64[][] = [];
  for (let i: usize = 0; i < types.length; i++) {
    let edges: i64[] = [];
    for (const c of inner[i]!)
      edges.push(
        c >= 0 && reaches[c as usize]!
          ? (first.get(cls[c as usize]!)! as i64)
          : c,
      );
    merged.push(edges);
  }
  for (const group of cyclesOf(merged)) {
    const lead = group[0]!;
    if (!reaches[lead]!) continue;
    if (group.length === 1 && first.get(cls[lead]!) !== lead) continue;
    let member = new Set<i64>();
    for (const i of group) member.add(i as i64);
    const cyclic =
      group.length > 1 || merged[group[0]!]!.includes(group[0]! as i64);
    // Refinement stops a round after it splits the cycle's members no further, which its own
    // structure decides, whatever else the program holds.
    let classes: usize = 0;
    let settled = false;
    // ponytail: at most ROUNDS rounds, so two members of one cycle differing only deeper than that
    // would share a color, which `typeDefinitions` refuses; raise it if that ever happens.
    const rounds = cyclic
      ? group.length + 1 < ROUNDS
        ? group.length + 1
        : ROUNDS
      : 1;
    for (let round: usize = 0; round < rounds && !settled; round++) {
      let nextA: i64[] = [];
      let nextB: i64[] = [];
      for (const i of group) {
        const [x, y] = combined(
          shapeA[i]!,
          shapeB[i]!,
          merged[i]!,
          colorA,
          colorB,
          primitiveA,
          primitiveB,
          cyclic ? member : undefined,
          cyclic ? 5 : 1,
        );
        nextA.push(x);
        nextB.push(y);
      }
      for (let k: usize = 0; k < group.length; k++) {
        colorA[group[k]!] = nextA[k]!;
        colorB[group[k]!] = nextB[k]!;
      }
      if (cyclic) {
        let seen = new Set<string>();
        for (let k: usize = 0; k < group.length; k++)
          seen.add(`${nextA[k]!}.${nextB[k]!}`);
        if (seen.size === classes) settled = true;
        classes = seen.size;
      }
    }
  }
  for (let i: usize = 0; i < types.length; i++) {
    if (!reaches[i]!) continue;
    const lead = first.get(cls[i]!)!;
    colorA[i] = colorA[lead]!;
    colorB[i] = colorB[lead]!;
    // A type made later holding what this one holds is this one, colored the same.
    if (lead === i)
      found.set(
        signatureOf(
          shapeA[i]!,
          shapeB[i]!,
          merged[i]!,
          colorA,
          colorB,
          primitiveA,
          primitiveB,
        ),
        [colorA[i]!, colorB[i]!],
      );
  }
  let out = new TypeMap<Type, [i64, i64]>();
  for (let i: usize = 0; i < types.length; i++) {
    const pair: [i64, i64] = [colorA[i]!, colorB[i]!];
    out.set(types[i]!, pair);
  }
  for (const t of roots) {
    const base = unbranded(typing, t);
    if (typeof t !== "string" && base !== t && typeof base !== "string") {
      const c = out.get(base);
      if (c !== undefined) {
        const pair: [i64, i64] = [c![0], c![1]];
        out.set(t, pair);
      }
    }
  }
  return out;
}

// A type's color from its shape's hashes and its inner types' colors, in each lane; `member`
// marks the inner types of the same cycle, told from those outside it, and `end` closes the hash.
function combined(
  shapeA: i64,
  shapeB: i64,
  edges: Ref<i64[]>,
  colorA: Ref<i64[]>,
  colorB: Ref<i64[]>,
  primitiveA: Ref<i64[]>,
  primitiveB: Ref<i64[]>,
  member: Ref<Set<i64>> | undefined,
  end: i64,
): [i64, i64] {
  let x = shapeA;
  let y = shapeB;
  for (const c of edges) {
    const ca = c < 0 ? primitiveA[(-1 - c) as usize]! : colorA[c as usize]!;
    const cb = c < 0 ? primitiveB[(-1 - c) as usize]! : colorB[c as usize]!;
    const mark: i64 = c >= 0 && member !== undefined && member!.has(c) ? 3 : 7;
    x = (mixed(x, PRIME_A) * 131 + ca + mark) % PRIME_A;
    y = (mixed(y, PRIME_B) * 137 + cb + mark) % PRIME_B;
  }
  return [
    mixed((x * 131 + end) % PRIME_A, PRIME_A),
    mixed((y * 137 + end) % PRIME_B, PRIME_B),
  ];
}

// What a type holds, by its shape and its inner types' colors, as a key.
function signatureOf(
  shapeA: i64,
  shapeB: i64,
  edges: Ref<i64[]>,
  colorA: Ref<i64[]>,
  colorB: Ref<i64[]>,
  primitiveA: Ref<i64[]>,
  _primitiveB: Ref<i64[]>,
): string {
  let key = `${shapeA}.${shapeB}`;
  for (const c of edges)
    key +=
      c < 0
        ? `,${primitiveA[(-1 - c) as usize]!}`
        : `,${colorA[c as usize]!}.${colorB[c as usize]!}`;
  return key;
}

// A type with its brands taken off, and a pattern as the string it is.
function unbranded(typing: Ref<Typing>, given: Type): Type {
  let t = given;
  for (;;) {
    if (typeof t === "string") return t;
    const r = typing.recRef(t);
    if (r.kind === "pattern") return "string";
    if (r.kind !== "brand") return t;
    t = r.base;
  }
}

// The groups of nodes that reach one another, each a cycle or a node alone, those a group reaches
// first: Tarjan's algorithm, with its stack kept by hand rather than by recursion. A node's edges
// are its entries in `edges` at or above 0.
function cyclesOf(edges: Ref<i64[][]>): usize[][] {
  const n = edges.length;
  let order: i64[] = [];
  let low: usize[] = [];
  for (let i: usize = 0; i < n; i++) {
    order.push(-1);
    low.push(0);
  }
  let onStack: boolean[] = [];
  for (let i: usize = 0; i < n; i++) onStack.push(false);
  let stack: usize[] = [];
  let groups: usize[][] = [];
  let counter: usize = 0;
  for (let root: usize = 0; root < n; root++) {
    if (order[root]! >= 0) continue;
    // Each frame is a node and the next of its edges to follow.
    let frames: [usize, usize][] = [[root, 0]];
    order[root] = counter as i64;
    low[root] = counter;
    counter++;
    stack.push(root);
    onStack[root] = true;
    while (frames.length > 0) {
      const [v, next] = frames[frames.length - 1]!;
      const out: Ref<i64[]> = edges[v]!;
      if (next < out.length) {
        frames[frames.length - 1] = [v, next + 1];
        const e = out[next]!;
        if (e < 0) continue;
        const w = e as usize;
        if (order[w]! < 0) {
          order[w] = counter as i64;
          low[w] = counter;
          counter++;
          stack.push(w);
          onStack[w] = true;
          frames.push([w, 0]);
        } else if (onStack[w]! && (order[w]! as usize) < low[v]!)
          low[v] = order[w]! as usize;
        continue;
      }
      frames.pop();
      if (frames.length > 0) {
        const [u, _n] = frames[frames.length - 1]!;
        if (low[v]! < low[u]!) low[u] = low[v]!;
      }
      if (low[v]! === (order[v]! as usize)) {
        let group: usize[] = [];
        for (;;) {
          const w = stack.pop()!;
          onStack[w] = false;
          group.push(w);
          if (w === v) break;
        }
        group.sort((a, b) => (a as i64) - (b as i64));
        groups.push(group);
      }
    }
  }
  return groups;
}

const ROUNDS: usize = 64;

// Where `name` is in `primitives`, added at the end when it isn't yet.
function primitiveAt(primitives: Mut<string[]>, name: string): usize {
  const at = primitives.indexOf(name);
  if (at >= 0) return at as usize;
  primitives.push(name);
  return primitives.length - 1;
}

const PRIME_A: i64 = 2147483647;
const PRIME_B: i64 = 2147483629;

// `x` below 2^31 scrambled, so that hashes combined from it don't cancel the way sums of powers
// do: two inner types swapped across levels would otherwise give the same color. Every step stays
// below 2^53, exact in a double, and the xors below 2^31, exact in JavaScript's 32-bit ones.
function mixed(x: i64, prime: i64): i64 {
  const y = ((x ^ (x >> 15)) * 1000003) % prime;
  return ((y ^ (y >> 13)) * 999983) % prime;
}

// A number below 2^31 in base 36, six digits wide.
function base36(n: i64): string {
  const digits = "0123456789abcdefghijklmnopqrstuvwxyz";
  let out = "";
  let rest = n;
  for (let i: usize = 0; i < 6; i++) {
    out = digits.charAt(rest % 36) + out;
    rest = (rest - (rest % 36)) / 36;
  }
  return out;
}

// A text's polynomial hash modulo `prime`, by its UTF-16 units.
function hashed(text: string, base: i64, prime: i64): i64 {
  let h: i64 = 0;
  for (let i: usize = 0; i < text.length; i++)
    h = (h * base + (text.charCodeAt(i) as i64) + 1) % prime;
  return h;
}

// The name of the named struct a value of `t` is held as, for a class, object or union, from the
// colors of the types it reaches; undefined for a type written out where it is used. A class is
// named by its name and type arguments, an object or union by its color. Types colored alike get
// one name, so a class's name says nothing its color doesn't hold.
function nameFrom(
  typing: Ref<Typing>,
  t: Type,
  colors: Ref<TypeMap<Type, [i64, i64]>>,
): string | undefined {
  if (!nameable(typing, t)) return undefined;
  const r = typing.rec(t as Exclude<Type, string>);
  const color = colorText(colors, t);
  if (r.kind !== "class")
    return `%"<${r.kind === "union" ? "u" : r.kind === "object" ? "o" : "f"}.${color}>"`;
  // A type argument is shown by its name when it has one a reader knows, else by the class's color,
  // since the argument's own leaves out what a brand, a Map or a function type holds.
  const shown = (a: Type): string => {
    if (typeof a === "string") return a;
    const x = typing.rec(a);
    return x.kind === "class" && x.generic === undefined ? x.name : `#${color}`;
  };
  const text =
    r.generic !== undefined
      ? `${r.generic.name}<${r.generic.args.map((a) => shown(a)).join(",")}>`
      : r.name;
  // A class name holding a quote or a backslash would need escaping in the IR, so it takes its color.
  return /^[\w$.<>,:|\[\]{}=+#-]+$/.test(text)
    ? `%"<${text}>"`
    : `%"<c.${color}>"`;
}

// Whether a value of `t` is held as a named struct: a class with a field, an object with one, a
// generator or future with a frame, whose frame holds those of what it awaits, or a union.
function nameable(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  const r = typing.recRef(t);
  return (
    (r.kind === "class" &&
      (r.base !== undefined || r.fields.length > 0) &&
      rustClassOf(typing, t) === undefined) ||
    (r.kind === "object" && r.fields.length > 0) ||
    ((r.kind === "generator" || r.kind === "future") && r.frame.length > 0) ||
    (r.kind === "union" && nullPointerMember(typing, t) === undefined)
  );
}

// A color as a name writes it: nine digits, since a big module's IR repeats each name thousands of
// times, and few enough types reach one for two to share them.
function colorText(colors: Ref<TypeMap<Type, [i64, i64]>>, t: Type): string {
  const c = colors.get(t);
  return c !== undefined ? `${base36(c![0]).slice(3)}${base36(c![1])}` : "";
}

// The name of the named struct a value of `t` is held as, for a type made after `structNames`,
// colored from the colors it kept.
export function typeName(typing: Ref<Typing>, t: Type): string | undefined {
  // Coloring walks everything `t` reaches, which a type with no name needn't pay for.
  if (!nameable(typing, t)) return undefined;
  let found = new Map<string, [i64, i64]>();
  const colors = colored(
    typing,
    [t],
    typing.structColors,
    typing.structSignatures,
    found,
  );
  return nameFrom(typing, t, colors);
}

// What a generator's or future's frame holds, as one text to compare, whatever its locals' numbers.
export function frameShape(
  typing: Ref<Typing>,
  t: GeneratorType | FutureType,
): string {
  let found = new Map<string, [i64, i64]>();
  const none = new TypeMap<Type, [i64, i64]>();
  return colorText(
    colored(typing, [t], none, new Map<string, [i64, i64]>(), found),
    t,
  );
}

// Every type's named struct, and the colors the names come from, made once for codegen to read.
export function structNames(typing: Ref<Typing>): {
  names: TypeMap<Type, string>;
  colors: TypeMap<Type, [i64, i64]>;
  signatures: Map<string, [i64, i64]>;
} {
  const ids = typing.typeIds();
  let signatures = new Map<string, [i64, i64]>();
  const colors = colored(
    typing,
    ids,
    new TypeMap<Type, [i64, i64]>(),
    new Map<string, [i64, i64]>(),
    signatures,
  );
  let names = new TypeMap<Type, string>();
  for (const t of ids) {
    if (typing.collapsed.has(t as UnionType)) continue;
    const n = nameFrom(typing, t, colors);
    if (n !== undefined) names.set(t, n);
  }
  return { names, colors, signatures };
}

// The definitions of the named structs `text` uses, each once and in name order, with those their
// own layouts use. A name two types with different layouts share would hold one of them where the
// other was meant, so it is an internal error.
// Each named struct type IR text uses, as `%"<...>"`, once, in the order first used: what
// `/%"<[^"]*>"/g` matches, found without the regex engine, which a module's size makes slow.
export function typeNamesIn(text: string): string[] {
  let out: string[] = [];
  let seen = new Set<string>();
  let at: i64 = 0;
  for (;;) {
    const start = text.indexOf('%"<', at);
    if (start < 0) break;
    const close = text.indexOf('"', start + 3);
    if (close < 0) break;
    if (text.charCodeAt((close - 1) as usize) === 62) {
      const name = text.slice(start, close + 1);
      if (!seen.has(name)) {
        seen.add(name);
        out.push(name);
      }
      at = close + 1;
    } else at = start + 1;
  }
  return out;
}

// What the struct values in `text` cost clang: the square of each named struct's scalars, at every
// use but a stack slot and an address computation, which cost nothing. Clang takes a value apart a
// scalar at a time, and each part it puts in or takes out goes through all of them again. The
// part's own type definitions, which `typed` puts first, give each struct's scalars.
export function structCost(text: string): i64 {
  let defined = new Map<string, string>();
  let at: i64 = 0;
  while (text.startsWith('%"<', at)) {
    const end = text.indexOf("\n", at);
    const line = text.slice(at, end < 0 ? (text.length as i64) : end);
    const split = line.indexOf(" = type ");
    if (split > 0) defined.set(line.slice(0, split), line.slice(split + 8));
    if (end < 0) return 0;
    at = end + 1;
  }
  let counted = new Map<string, i64>();
  let total: i64 = 0;
  for (;;) {
    const start = text.indexOf('%"<', at);
    if (start < 0) break;
    const close = text.indexOf('"', start + 3);
    if (close < 0) break;
    at = close + 1;
    if (
      text.startsWith("getelementptr ", start - 14) ||
      text.startsWith("getelementptr (", start - 15) ||
      text.startsWith("alloca ", start - 7)
    )
      continue;
    const scalars = scalarsOf(text.slice(start, at), defined, counted);
    total += scalars * scalars;
  }
  return total;
}

// The scalars of a named struct type, from its definition, counted once per name.
function scalarsOf(
  name: string,
  defined: Ref<Map<string, string>>,
  counted: Mut<Map<string, i64>>,
): i64 {
  const known = counted.get(name);
  if (known !== undefined) return known;
  // A type that holds itself, through no pointer, can't be; a guess stops the loop all the same.
  counted.set(name, 1);
  const body = defined.get(name);
  const n = body === undefined ? 1 : scalarsAt(body, 0, defined, counted).n;
  counted.set(name, n);
  return n;
}

// The scalars of the type written at `at` in `text`, and where it ends.
function scalarsAt(
  text: string,
  at: usize,
  defined: Ref<Map<string, string>>,
  counted: Mut<Map<string, i64>>,
): { n: i64; end: usize } {
  let i = at;
  while (i < text.length && text[i]! === " ") i++;
  if (text.startsWith('%"<', i as i64)) {
    const close = text.indexOf('"', (i + 3) as i64);
    return {
      n: scalarsOf(text.slice(i as i64, close + 1), defined, counted),
      end: (close + 1) as usize,
    };
  }
  if (text[i]! === "{" || text[i]! === "<") {
    const closing = text[i]! === "{" ? "}" : ">";
    let n: i64 = 0;
    i++;
    for (;;) {
      while (i < text.length && (text[i]! === " " || text[i]! === ",")) i++;
      if (i >= text.length) return { n, end: i };
      if (text[i]! === closing) return { n: n === 0 ? 1 : n, end: i + 1 };
      const field = scalarsAt(text, i, defined, counted);
      n += field.n;
      i = field.end;
    }
  }
  if (text[i]! === "[") {
    const x = text.indexOf(" x ", i as i64);
    const count = parseInt(text.slice((i + 1) as i64, x)) ?? 1;
    const element = scalarsAt(text, (x + 3) as usize, defined, counted);
    let end = element.end;
    while (end < text.length && text[end]! !== "]") end++;
    return { n: count * element.n, end: end + 1 };
  }
  while (
    i < text.length &&
    text[i]! !== "," &&
    text[i]! !== "}" &&
    text[i]! !== "]" &&
    text[i]! !== ">" &&
    text[i]! !== " "
  )
    i++;
  return { n: 1, end: i };
}

// Whether a code unit is one an unquoted IR name holds: a letter, a digit, `_`, `.`, `$` or `-`.
function nameUnit(c: u16): boolean {
  return (
    (c >= 48 && c <= 57) ||
    (c >= 65 && c <= 90) ||
    (c >= 97 && c <= 122) ||
    c === 95 ||
    c === 46 ||
    c === 36 ||
    c === 45
  );
}

// Every `@` name IR text uses, quoted names with their quotes, leaving out what string constants'
// bytes hold: what `/@("[^"]*"|[\w.$-]+)/g` matches over the text with each `x i8] c"..."` taken
// out, found without the regex engine.
export function atNamesIn(text: string): string[] {
  let out: string[] = [];
  let at: i64 = 0;
  let constant = text.indexOf('x i8] c"', 0);
  for (;;) {
    const sign = text.indexOf("@", at);
    if (sign < 0) break;
    if (constant >= 0 && constant < sign) {
      const close = text.indexOf('"', constant + 8);
      if (close < 0) break;
      if (close >= sign) {
        at = close + 1;
        constant = text.indexOf('x i8] c"', at);
        continue;
      }
      constant = text.indexOf('x i8] c"', close + 1);
      continue;
    }
    const name = nameAt(text, sign);
    if (name !== undefined) out.push(name);
    at = sign + 1 + (name !== undefined ? (name.length as i64) : 0);
  }
  return out;
}

// The name after the `@` at `sign`, quotes and all, if one is there.
export function nameAt(text: string, sign: i64): string | undefined {
  if (
    sign + 1 < (text.length as i64) &&
    text.charCodeAt((sign + 1) as usize) === 34
  ) {
    const close = text.indexOf('"', sign + 2);
    return close < 0 ? undefined : text.slice(sign + 1, close + 1);
  }
  let end = sign + 1;
  while (end < (text.length as i64) && nameUnit(text.charCodeAt(end as usize)))
    end++;
  return end > sign + 1 ? text.slice(sign + 1, end) : undefined;
}

// The first name after an `@` in `text`, as `/@("[^"]*"|[\w.$-]+)/` finds it.
export function firstNameIn(text: string): string | undefined {
  for (
    let sign = text.indexOf("@");
    sign >= 0;
    sign = text.indexOf("@", sign + 1)
  ) {
    const name = nameAt(text, sign);
    if (name !== undefined) return name;
  }
  return undefined;
}

export function typeDefinitions(
  typing: Ref<Typing>,
  texts: Ref<string[]>,
): string[] {
  const used = (s: string): string[] => typeNamesIn(s);
  // The first type given each name, and every later one, which must be laid out as the first is.
  let byName = new Map<string, Type>();
  let again: [string, Type][] = [];
  for (const t of typing.typeIds()) {
    if (typing.collapsed.has(t as UnionType)) continue;
    const n = typing.structNames.get(t) ?? typeName(typing, t);
    if (n === undefined) continue;
    if (byName.has(n)) again.push([n, t]);
    else byName.set(n, t);
  }
  let wanted: string[] = [];
  for (const text of texts) for (const n of used(text)) wanted.push(n);
  let defs = new Map<string, string>();
  while (wanted.length > 0) {
    const n = wanted.pop()!;
    if (defs.has(n)) continue;
    const first = byName.get(n);
    assert(first !== undefined, `internal error: no type is named ${n}`);
    const body = layoutOf(typing, first!);
    defs.set(n, `${n} = type ${body}`);
    for (const m of used(body)) wanted.push(m);
  }
  // Each later type given a name the IR defines is checked once against the first's layout.
  for (const [m, t] of again) {
    if (!defs.has(m)) continue;
    const first = byName.get(m)!;
    const body = layoutOf(typing, first);
    assert(
      layoutOf(typing, t) === body,
      `internal error: types laid out differently share the name ${m}: '${typing.show(first)}' as ${body} and '${typing.show(t)}' as ${layoutOf(typing, t)}`,
    );
  }
  return [...defs.keys()].toSorted().map((n) => defs.get(n)!);
}

// The LLVM type a value of `t` is held as: a class, object or union by the name its definition
// has, `typeName`, and anything else as it is laid out.
export function llvmOf(typing: Ref<Typing>, t: Type): string {
  if (typeof t === "string") return primitive(t);
  if (typing.heldFrame(t)) return "ptr";
  return frameOf(typing, t);
}

// The LLVM type of the frame a generator or future runs in, which is any other type's own.
export function frameOf(typing: Ref<Typing>, t: Type): string {
  // Spelling a type walks all of it, so the names are made once, before codegen; a type codegen
  // makes is spelled when it is first asked for.
  const known = typing.structNames.get(t);
  if (known !== undefined) return known;
  // A union no value is held as has no name, so asking for its layout ends here rather than reading
  // a tag its value doesn't have.
  if (typing.collapsed.has(t as UnionType))
    assert(
      false,
      `internal error: '${typing.show(t)}' is laid out as it is written, not as its values are held`,
    );
  return typeName(typing, t) ?? layoutOf(typing, t);
}

// The LLVM type a function giving a `t` returns.
export function returnOf(typing: Ref<Typing>, t: Type): string {
  return t === "void" ? "void" : llvmOf(typing, t);
}

// How a value of `t` is laid out, as a named struct's definition writes it. An object is a struct
// of its fields, in their sorted order. An instance is a struct of the base it embeds, if any,
// then its own fields in declaration order. A union is its member's index, then enough 64-bit
// words for its largest member.
export function layoutOf(typing: Ref<Typing>, t: Type): string {
  if (typeof t === "string") return primitive(t);
  const r = typing.recRef(t);
  if (r.kind === "brand") return llvmOf(typing, r.base);
  if (r.kind === "pattern") return primitive("string");
  // A Rust type's handle is the pointer to its boxed value, the one field its class has.
  if (
    r.kind === "ref" ||
    r.kind === "pointer" ||
    r.kind === "handle" ||
    r.kind === "shared" ||
    r.kind === "block" ||
    r.kind === "map" ||
    r.kind === "regex" ||
    r.kind === "recursive" ||
    rustClassOf(typing, t) !== undefined
  )
    return "ptr";
  if (r.kind === "array") {
    const soa = soaElementClass(typing, t);
    if (soa !== undefined) return soaLlvm(typing, soa, ARRAY);
    return ARRAY;
  }
  if (r.kind === "fixed") return `[${r.size} x ${llvmOf(typing, r.element)}]`;
  if (r.kind === "dyn") return DYN;
  if (r.kind === "union") {
    if (nullPointerMember(typing, t) !== undefined) return "ptr";
    return `{ i32, [${words(typing, t as UnionType)} x i64] }`;
  }
  // Atomic instructions need whole bytes, so an atomic boolean is a byte.
  if (r.kind === "interior")
    return isLock(r)
      ? `{ i32, ${llvmOf(typing, r.of)} }`
      : r.which === "Atomic" && settled(typing, r.of) === "boolean"
        ? "i8"
        : llvmOf(typing, r.of);
  if (r.kind === "class" && r.cUnion === true) {
    const [bytes] = sizeOf(typing, t);
    return bytes === 0 ? "{}" : `{ [${bytes} x i8] }`;
  }
  let parts: string[] = [];
  if (r.kind === "class" && r.base !== undefined)
    parts.push(llvmOf(typing, r.base));
  if (r.kind === "generator" || r.kind === "future") {
    for (const f of r.frame) parts.push(llvmOf(typing, f.type));
  } else if (r.kind === "class") {
    const padded = computeClassSlots(typing, t as ClassType);
    const stored = typing.storedFields(t);
    for (let i: usize = 0; i < stored.length; i++) {
      const pad = padded !== undefined ? padded.pads.get(i) : undefined;
      if (pad !== undefined && pad > 0) parts.push(`[${pad} x i8]`);
      parts.push(llvmOf(typing, stored[i]!.type));
    }
    if (padded !== undefined && padded.tailPad > 0)
      parts.push(`[${padded.tailPad} x i8]`);
  } else {
    for (const f of typing.storedFields(t)) parts.push(llvmOf(typing, f.type));
  }
  if (r.kind === "closure") parts.push("i64");
  return parts.length === 0 ? "{}" : `{ ${parts.join(", ")} }`;
}

// An array is its elements' buffer, its length and its capacity, in elements.
export const ARRAY = "{ ptr, i64, i64 }";
// A Dyn is a pointer to its value's block, then to its vtable.
export const DYN = "{ ptr, ptr }";

// What converting needs besides emitting: a slot in the function's entry block.
// `text` gives a pointer to a literal's string block, which lives for the whole program.
// `deep` compares two values of one type holding objects, arrays or instances, part by part.
// `inspect` gives the string `console.log` prints for a value laid out as Node lays one out.
// `tables` holds what checking recorded, the program's types among it. `operandOf` gives the value of an operand of a test,
// and `valueType` its type.
export interface Slots extends Builder {
  tables: Tables;
  // Each union member's scalar parts as `leavesOf` found them, asked for at every use.
  leaves: TypeMap<Type, Leaf[]>;
  // The block code is emitted into.
  block: string;
  // How the comparison being emitted takes floats.
  floats: FloatEquality;
  // An i1 telling whether `v`, of a refinement's base, holds to it.
  refinementHolds(
    this: Mut<this>,
    v: string,
    base: Type,
    refine: Ref<Refinement>,
  ): string;
  // Set while a conversion's result is only lent, so nothing will drop it.
  lending: boolean;
  // Set with it while even the blocks of a type written as recursive go in the frame.
  framing: boolean;
  text(this: Mut<this>, value: string): string;
  units(this: Mut<this>, s: string): string;
  deep(this: Mut<this>, a: string, aType: Type, b: string, bType: Type): string;
  // An i1 telling whether everything in `v`, held as `held`, is what a `part` holds.
  insideHolds(this: Mut<this>, v: string, held: Type, part: Type): string;
  inspect(this: Mut<this>, v: string, type: Type): string;
  operandOf(
    this: Mut<this>,
    x: Ref<Expr>,
    test: Ref<Expr>,
    guarded: boolean,
  ): string;
  valueType(this: Mut<this>, e: Ref<Expr>): Type;
  // The slot a copy lent to a reference to a `type` is made in.
  lentSlot(this: Mut<this>, type: Type): string;
  // Space for a `type` block inside the current kept buffer, or undefined when none is active.
  keptBlock(this: Mut<this>, type: Type): string | undefined;
  // Refuses a copy lent across a pause that the frame can't keep.
  unkept(this: Mut<this>): void;
  // Refuses to lend a `to` made from part of a `from` that holds a Cell, a Lock or an Atomic.
  refusesCopy(this: Mut<this>, from: Type, to: Type): void;
  // The frame field of the buffer keeping the copy being made, lent across a pause.
  keeping: usize | undefined;
  // Whether what is being converted is only read, so a copy made of it is never changed.
  reading: boolean;
  // `v` as a `to` nothing will drop, so the blocks codegen alone makes for it are in the frame.
  lentConvert(this: Mut<this>, v: string, from: Type, to: Type): string;
  // A value copied into another recursive type's blocks, by a function of the two types.
  rebuilt(this: Mut<this>, v: string, from: Type, to: Type): string;
  // `v`, a `from` some place holds, as the `to` that `slot` is about to lend it as.
  lentCopy(
    this: Mut<this>,
    v: string,
    from: Type,
    to: Type,
    slot: string,
  ): string;
}

// A scalar part of a value: the indices that reach it, for `extractvalue` and `insertvalue`, its
// LLVM type and its byte offset. A type whose parts can't each sit inside one 64-bit word, such as
// an i128, has the one leaf `UNSPLIT`.
export type Leaf = { path: string; ll: string; at: usize };
const UNSPLIT: Leaf = { path: "", ll: "", at: 0 };
const SCALARS = ["i1", "i8", "i16", "i32", "i64", "float", "double", "ptr"];

function scalarBytes(ll: string): usize {
  if (ll === "i1" || ll === "i8") return 1;
  if (ll === "i16") return 2;
  if (ll === "i32" || ll === "float") return 4;
  return 8;
}

function deeper(path: string, i: usize): string {
  return path === "" ? `${i}` : `${path}, ${i}`;
}

// Pushes the scalar parts of a `t` laid out at byte `at` onto `out`, giving false when one of them
// spans two words or isn't a scalar this splits.
function leavesInto(
  typing: Ref<Typing>,
  t: Type,
  at: usize,
  path: string,
  out: Mut<Leaf[]>,
): boolean {
  const ll = llvmOf(typing, t);
  if (SCALARS.includes(ll)) {
    if ((at % 8) + scalarBytes(ll) > 8) return false;
    out.push({ path, ll, at });
    return true;
  }
  if (ll === "{}") return true;
  if (ll === ARRAY) {
    out.push({ path: deeper(path, 0), ll: "ptr", at });
    out.push({ path: deeper(path, 1), ll: "i64", at: at + 8 });
    out.push({ path: deeper(path, 2), ll: "i64", at: at + 16 });
    return true;
  }
  if (ll === DYN) {
    out.push({ path: deeper(path, 0), ll: "ptr", at });
    out.push({ path: deeper(path, 1), ll: "ptr", at: at + 8 });
    return true;
  }
  if (typeof t === "string") return false;
  const r = typing.recRef(t);
  if (r.kind === "brand") return leavesInto(typing, r.base, at, path, out);
  if (r.kind === "pattern") return leavesInto(typing, "string", at, path, out);
  if (r.kind === "array") {
    const soa = soaElementClass(typing, t);
    if (soa !== undefined) {
      const n = soaFields(typing, soa).length;
      for (let k: usize = 0; k < n; k++) {
        const colAt = at + 24 * k;
        const colPath = deeper(path, k);
        out.push({ path: deeper(colPath, 0), ll: "ptr", at: colAt });
        out.push({ path: deeper(colPath, 1), ll: "i64", at: colAt + 8 });
        out.push({ path: deeper(colPath, 2), ll: "i64", at: colAt + 16 });
      }
      return true;
    }
  }
  if (r.kind === "union") {
    if (at % 8 !== 0) return false;
    out.push({ path: deeper(path, 0), ll: "i32", at });
    const n = words(typing, t as UnionType);
    for (let k: usize = 0; k < n; k++)
      out.push({
        path: `${deeper(path, 1)}, ${k}`,
        ll: "i64",
        at: at + 8 + 8 * k,
      });
    return true;
  }
  if (r.kind === "fixed") {
    const [bytes, align] = sizeOf(typing, r.element);
    const stride =
      (Math.ceil((bytes as f64) / (align as f64)) as usize) * align;
    for (let i: usize = 0; i < r.size; i++)
      if (!leavesInto(typing, r.element, at + i * stride, deeper(path, i), out))
        return false;
    return true;
  }
  if (r.kind === "interior" && !isLock(r))
    return leavesInto(typing, r.of, at, path, out);
  if (!ll.startsWith("%") && !ll.startsWith("{")) return false;
  const parts = placedParts(typing, t);
  for (let i: usize = 0; i < parts.length; i++)
    if (
      !leavesInto(
        typing,
        parts[i]!.type,
        at + parts[i]!.offset,
        deeper(path, i),
        out,
      )
    )
      return false;
  return true;
}

// The scalar parts of a `t`, or `[UNSPLIT]`.
export function leavesOf(typing: Ref<Typing>, t: Type): Leaf[] {
  let out: Leaf[] = [];
  return leavesInto(typing, t, 0, "", out) ? out : [UNSPLIT.clone()];
}

// Up to how many scalar parts a member is moved into and out of a union word by word, with no
// slot; a larger one goes through a slot, which takes fewer lines. Measured on src: 2, 4 and 8
// gave the same clang -O0 time, and 2 the least text.
const SPLIT_LIMIT: usize = 2;

// Whether values of a type compare part by part rather than as one word.
export const compound = (typing: Ref<Typing>, t: Type): boolean =>
  typeof t !== "string" &&
  ["object", "class", "array", "fixed", "recursive", "variant"].includes(
    typing.kindOf(t),
  );

// Which members of a union a test asks for: those of a kind (`instanceof Map`), of a `typeof`
// category, having the key a narrowing test named, holding a value, or giving a type.
export type Wanted =
  | { by: "kind"; kind: Kind }
  | { by: "category"; name: string }
  | { by: "key"; test: usize }
  | { by: "present" }
  // With `converts`, so does a number of another kind, or only one the type has exactly. With
  // `doubles`, one an `unknown` holds is a `number` only where it is one exactly.
  | {
      by: "gives";
      type: Type;
      unknown: boolean;
      converts?: "any" | "exact";
      doubles?: boolean;
    }
  | { by: "left"; type: Type }
  // Not being told by its own value, where only that tells, to be none of a type's parts.
  | { by: "traits"; parts: Type[] };

// A branch per member of a union, each giving its result to the `phi` where the branches join:
// `incoming` holds each value with the block it comes from, the switch's own block first, for
// a tag no case takes.
export type Branch = {
  incoming: string[];
  cases: string[];
  end: string;
  members: Type[];
};

// A template literal type as the runtime reads one: its holes, each ended by a `;`, then after a `|`
// its first piece, its last and those between, each after its length in bytes. A hole is `s` for any
// text, `n` for a number, or the digits an integer's text may have at most when negative and when
// not.
function patternText(quasis: Ref<string[]>, holes: Ref<Hole[]>): string {
  let text = "";
  for (const h of holes) {
    if (h === "string") text += "s;";
    else if (!isInteger(h)) text += "n;";
    else {
      const [min, max] = range(h);
      text += `${-min} ${max};`;
    }
  }
  const last = quasis.length - 1;
  let pieces: string[] = [quasis[0]!, quasis[last]!];
  for (const q of quasis.slice(1, last as i64)) pieces.push(q);
  text += "|";
  for (const q of pieces) text += `${new TextEncoder().encode(q).length}:${q}`;
  return text;
}

// The operand a kind test looks at.
function testedOf(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "call") return e.args[0]!;
  if (e.kind === "binary") return e.left;
  return e;
}

export const textOf = (e: Ref<Expr>): string =>
  e.kind === "string" ? e.value : "";

// A literal type's value as text, or undefined for any other type.
export function literalOf(typing: Ref<Typing>, t: Type): string | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.rec(t);
  return r.kind === "literal" ? literalText(r.value) : undefined;
}

export class Conversions<H extends Slots> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  ll(t: Type): string {
    return llvmOf(this.host.tables.typing, t);
  }

  // A union's members, or none for any other type.
  membersOf(t: Type): Type[] {
    let out: Type[] = [];
    if (typeof t === "string") return out;
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "union") for (const m of r.members) out.push(m);
    return out;
  }

  isUnion(t: Type): boolean {
    return (
      typeof t !== "string" && this.host.tables.typing.kindOf(t) === "union"
    );
  }

  // What a reference points to or a recursive type's block holds, or undefined.
  heldIn(t: Type): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.host.tables.typing.rec(t);
    return r.kind === "ref" ? r.to : r.kind === "recursive" ? r.of : undefined;
  }

  // What a recursive type's block holds, or undefined.
  blockOf(t: Type): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.host.tables.typing.rec(t);
    return r.kind === "recursive" ? r.of : undefined;
  }

  // What a reference points to, or undefined.
  refTo(t: Type): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.host.tables.typing.rec(t);
    return r.kind === "ref" ? r.to : undefined;
  }

  verdict(test: usize, m: Type): Verdict {
    return this.host.tables.keyTests
      .getById(test)!
      .get(this.host.tables.typing.unboxed(m))!;
  }

  wants(this: Mut<this>, w: Ref<Wanted>, m: Type): boolean {
    if (w.by === "kind") return ofKind(this.host.tables.typing, m, w.kind);
    if (w.by === "category")
      return category(this.host.tables.typing, m) === w.name;
    if (w.by === "key") return this.verdict(w.test, m) === "yes";
    if (w.by === "present") return m !== "null";
    if (w.by === "left") return this.leftIn(m, w.type);
    if (w.by === "traits")
      return this.host.tables.typing.traitsOf(m, w.parts).length === 0;
    if (!w.unknown) return this.host.tables.typing.fits(m, w.type);
    if (w.doubles === true && this.convertsTo(m, w) === "f64") return false;
    return (
      this.host.tables.typing.unknownGives(m, w.type) ||
      (this.kindOf(m) === "literal" && this.literalsFor(m, w.type).length > 0)
    );
  }

  // The enum members and other literals of `type` that a value held as `m` may equal, where `m`
  // itself isn't one of its members: an `unknown` holds an enum's member as its string once the
  // program puts any string in one, and a union may hold it as the base of a brand beside it.
  private literalsFor(this: Mut<this>, m: Type, type: Type): Type[] {
    const literals = this.isUnion(type) ? this.membersOf(type) : [type];
    if (literals.includes(m)) return [];
    const known = this.kindOf(m) === "literal";
    const kind = category(this.host.tables.typing, m);
    let equal: Type[] = [];
    for (const l of literals)
      if (
        this.kindOf(l) === "literal" &&
        category(this.host.tables.typing, l) === kind &&
        (!known || this.sameLiteral(l, m))
      )
        equal.push(l);
    return equal;
  }

  // Whether a value held as `m` equals the literal `l`.
  private isLiteral(this: Mut<this>, v: string, m: Type, l: Type): string {
    if (!isNumeric(m)) return this.equals(v, m, "zeroinitializer", l);
    const value = literalOf(this.host.tables.typing, l)!;
    const plain = this.host.tables.typing.plainOf(l);
    return this.sameNumber(v, m, value, plain);
  }

  // A type with each reference in it, alone or as a union's member, read as what it points to.
  pointedAt(this: Mut<this>, type: Type): Type {
    const whole = this.refTo(type) ?? type;
    if (!this.membersOf(whole).some((m) => this.refTo(m) !== undefined))
      return whole;
    const members = this.membersOf(whole).map((m) => this.refTo(m) ?? m);
    return this.host.tables.typing.unionType(members);
  }

  // Whether a value held as `m` may be one narrowing left as `type`, an earlier check having left
  // only a literal or a subclass of it.
  private leftIn(this: Mut<this>, m: Type, type: Type): boolean {
    const held = this.host.tables.typing.unboxed(m);
    const members = this.isUnion(type) ? this.membersOf(type) : [type];
    for (const x of members) {
      const t = this.host.tables.typing.unboxed(x);
      // A literal of a number or a string is told from the value.
      const kind = isNumeric(held) || held === "string" ? "" : this.kindOf(t);
      if (
        t === held ||
        ((kind === "literal" || kind === "class") &&
          this.host.tables.typing.fits(t, held))
      )
        return true;
    }
    return false;
  }

  // The literals of `type` that a value held as the number or string `m` is told by its value to be:
  // a brand of `number` beside a number enum may hold one of the enum's members.
  private valuedIn(this: Mut<this>, m: Type, type: Type): Type[] {
    return isNumeric(m) || m === "string" ? this.literalsFor(m, type) : [];
  }

  // Whether some member of `held` that isn't one of `type` is told by its value to be one.
  toldByValue(this: Mut<this>, held: Type, type: Type): boolean {
    if (this.host.tables.typing.isUnknown(held)) return false;
    const members = this.isUnion(held) ? this.membersOf(held) : [held];
    return members.some(
      (m) => !this.within(m, type) && this.valuedIn(m, type).length > 0,
    );
  }

  // Lowers `typeof x === "name"`, `x instanceof Map` and `Array.isArray(x)`, or `x === v` with
  // x a union, to a check of x's tag, and of its payload when v isn't a literal. Undefined for
  // any other comparison. `guarded` says the test's left operand is kept from its right one.
  test(this: Mut<this>, e: Ref<Expr>, guarded: boolean): string | undefined {
    const instance = this.host.tables.kindTests.get(e);
    if (instance !== undefined) {
      const tested = testedOf(e);
      const type = this.host.valueType(tested);
      const v = this.host.operandOf(tested, e, guarded);
      return this.holdsWhere(v, type, { by: "kind", kind: instance });
    }
    if (e.kind !== "binary") return undefined;
    if (this.host.tables.keyTests.has(e)) {
      const v = this.host.operandOf(e.right, e, guarded);
      const type = this.host.valueType(e.right);
      return this.hasKey(v, type, e.id, textOf(e.left));
    }
    if (e.op === "instanceof") {
      const type = this.host.valueType(e.left);
      const c = this.host.valueType(e.right);
      const v = this.host.operandOf(e.left, e, guarded);
      if (!this.isUnion(type))
        return String(this.host.tables.typing.isSubclass(type, c));
      let sub: Type[] = [];
      for (const m of this.membersOf(type))
        if (
          this.host.tables.typing.isSubclass(
            this.host.tables.typing.unboxed(m),
            c,
          )
        )
          sub.push(m);
      return this.holds(v, type as UnionType, sub);
    }
    if (e.op !== "===" && e.op !== "!==") return undefined;
    const kind = typeofTest(this.host.tables.typeofChains, e);
    let result: string;
    if (kind !== undefined) {
      const type = this.host.valueType(kind.operand);
      const name = textOf(kind.name);
      const to = this.refTo(type);
      const through = to !== undefined && this.host.tables.typing.isPlainJs(to);
      if (this.host.tables.typing.isPlainJs(type) || through) {
        const v = this.host.operandOf(kind.operand, e, guarded);
        const box = through ? this.host.temp() : v;
        const found = this.host.temp();
        if (through) this.host.emit(`${box} = load ptr, ptr ${v}`);
        const text = this.host.text(name);
        this.host.emit(
          `${found} = call i32 @fsh_rt_js_typeof(ptr ${box}, ptr ${text})`,
        );
        result = this.host.temp();
        this.host.emit(`${result} = icmp ne i32 ${found}, 0`);
      } else {
        const needsValue =
          this.isUnion(type) ||
          (to !== undefined && this.isUnion(to)) ||
          kind.operand.kind !== "ident";
        const v = needsValue
          ? this.host.operandOf(kind.operand, e, guarded)
          : "";
        result = this.holdsWhere(v, type, { by: "category", name });
      }
    } else {
      const left = this.host.valueType(e.left);
      const right = this.host.valueType(e.right);
      if (!this.isUnion(left) && !this.isUnion(right)) return undefined;
      const u = this.host.operandOf(e.left, e, guarded);
      const o = this.host.operandOf(e.right, e, guarded);
      const floats = floatEquality(this.host.tables, e);
      result = this.equalsAs(floats, u, left, o, right);
    }
    if (e.op === "===") return result;
    const negated = this.host.temp();
    this.host.emit(`${negated} = xor i1 ${result}, true`);
    return negated;
  }

  // Whether `v` has `key`, by the member it holds; a member whose `key` is optional has it when
  // the field holds a value, as Fish can't tell one left out from one set empty. `test` is the
  // narrowing test whose verdicts on each member the checker recorded.
  hasKey(
    this: Mut<this>,
    v: string,
    type: Type,
    test: usize,
    key: string,
  ): string {
    const inner = this.heldIn(type);
    if (inner !== undefined) {
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(inner)}, ptr ${v}`);
      return this.hasKey(loaded, inner, test, key);
    }
    if (this.isUnion(type)) {
      let both = false;
      for (const m of this.membersOf(type))
        if (this.verdict(test, m) === "both") both = true;
      if (!both) return this.holdsWhere(v, type, { by: "key", test });
      let b = this.branch(v, type as UnionType, "boolean");
      for (let i: usize = 0; i < b.members.length; i++) {
        const part = this.arm(b, i, v, type as UnionType);
        const made = this.hasKey(part, b.members[i]!, test, key);
        this.armDone(b, "boolean", made);
      }
      return this.joined(b, "boolean");
    }
    const verdict = this.verdict(test, type);
    if (verdict !== "both") return String(verdict === "yes");
    const holder = type as ObjectType | ClassType;
    const field = this.host.tables.typing.field(holder, key)!.type;
    const read = this.host.temp();
    const path = this.host.tables.typing.fieldPath(holder, key).join(", ");
    this.host.emit(`${read} = extractvalue ${this.ll(type)} ${v}, ${path}`);
    return this.holdsWhere(read, field, { by: "present" });
  }

  // `equals`, taking floats as `floats` says.
  equalsAs(
    this: Mut<this>,
    floats: FloatEquality,
    a: string,
    aType: Type,
    b: string,
    bType: Type,
  ): string {
    this.host.floats = floats;
    const same = this.equals(a, aType, b, bType);
    this.host.floats = "eq";
    return same;
  }

  // Whether two values are equal, as JavaScript's `===` would find them. A union is compared
  // by the member it holds, so only that member's payload is read; literals compare by value,
  // so two enum members that share a value are equal.
  equals(
    this: Mut<this>,
    a: string,
    aType: Type,
    b: string,
    bType: Type,
  ): string {
    if (this.host.tables.typing.lower(aType) === "void")
      return this.equals(a, "null", b, bType);
    if (this.host.tables.typing.lower(bType) === "void")
      return this.equals(a, aType, b, "null");
    // A member that holds itself is compared as what its block holds, unless both sides are it.
    const aBlock = this.blockOf(aType);
    if (aBlock !== undefined && aType !== bType) {
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(aBlock)}, ptr ${a}`);
      return this.equals(loaded, aBlock, b, bType);
    }
    if (this.blockOf(bType) !== undefined && aType !== bType)
      return this.equals(b, bType, a, aType);
    if (this.isUnion(aType)) {
      const unknown =
        this.host.tables.typing.rec(aType as UnionType).unknown === true;
      // Two values of one union are equal when they hold the same member, equal as that member.
      if (
        !unknown &&
        aType === bType &&
        this.apart(aType as UnionType) &&
        !this.membersMeet(aType as UnionType)
      )
        return this.sameMember(a, b, aType as UnionType);
      const byTag = unknown
        ? undefined
        : this.tagsEqual(aType as UnionType, bType);
      if (byTag !== undefined) {
        if (byTag.length === 0) return "false";
        if (nullPointerMember(this.host.tables.typing, aType) !== undefined) {
          const nullIdx = this.membersOf(aType).indexOf("null");
          const hasNull = byTag.includes(nullIdx as usize);
          const hasOther = byTag.includes((1 - nullIdx) as usize);
          if (hasNull && hasOther) return "true";
          const cmp = this.host.temp();
          this.host.emit(
            `${cmp} = icmp ${hasNull ? "eq" : "ne"} ptr ${a}, null`,
          );
          return cmp;
        }
        const tag = this.host.temp();
        this.host.emit(`${tag} = extractvalue ${this.ll(aType)} ${a}, 0`);
        let result = "";
        for (const i of byTag) {
          const same = this.host.temp();
          this.host.emit(`${same} = icmp eq i32 ${tag}, ${i}`);
          if (result === "") result = same;
          else {
            const either = this.host.temp();
            this.host.emit(`${either} = or i1 ${result}, ${same}`);
            result = either;
          }
        }
        return result;
      }
      let u = this.branch(a, aType as UnionType, "boolean");
      for (let i: usize = 0; i < u.members.length; i++) {
        const m = u.members[i]!;
        const part = this.arm(u, i, a, aType as UnionType);
        const made = this.equals(part, m, b, bType);
        this.armDone(u, "boolean", made);
      }
      return this.joined(u, "boolean");
    }
    if (this.isUnion(bType)) return this.equals(b, bType, a, aType);
    // A reference held in a value is compared through, as a reference on its own is.
    const aTo = this.refTo(aType);
    if (aTo !== undefined) {
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(aTo)}, ptr ${a}`);
      return this.equals(loaded, aTo, b, bType);
    }
    if (this.refTo(bType) !== undefined) return this.equals(b, bType, a, aType);
    const aLiteral = literalOf(this.host.tables.typing, aType);
    const bLiteral = literalOf(this.host.tables.typing, bType);
    if (aLiteral !== undefined && bLiteral !== undefined)
      return String(this.sameLiteral(aType, bType));
    const aBase = this.host.tables.typing.plainOf(aType);
    const bBase = this.host.tables.typing.plainOf(bType);
    // Numbers of the different kinds Fish has are equal by value, as JavaScript's one kind is.
    if (aBase !== bBase && isNumeric(aBase) && isNumeric(bBase))
      return this.sameNumber(aLiteral ?? a, aBase, bLiteral ?? b, bBase);
    if (aBase === bBase && compound(this.host.tables.typing, aType))
      return this.host.deep(a, aType, b, bType);
    if (aBase !== bBase && this.meets(aBase, bBase))
      return this.host.deep(a, aBase, b, bBase);
    if (aBase !== bBase || typeof aBase !== "string") return "false";
    if (aBase === "null") return "true";
    if (aBase === "bigint") {
      const same = this.host.temp();
      this.host.emit(`${same} = call i1 @fsh_rt_big_equal(ptr ${a}, ptr ${b})`);
      return same;
    }
    if (aBase === "string") {
      const order = this.host.temp();
      const left = this.convert(a, aType, "string");
      const right = this.convert(b, bType, "string");
      this.host.emit(
        `${order} = call i32 @fsh_rt_str_compare(ptr ${left}, ptr ${right})`,
      );
      const same = this.host.temp();
      this.host.emit(`${same} = icmp eq i32 ${order}, 0`);
      return same;
    }
    if (aBase === "f32" || aBase === "f64")
      return this.equalFloats(aLiteral ?? a, bLiteral ?? b, aBase);
    const result = this.host.temp();
    this.host.emit(
      `${result} = icmp eq ${this.ll(aBase)} ${aLiteral ?? a}, ${bLiteral ?? b}`,
    );
    return result;
  }

  // Whether two floats are equal, as the comparison being emitted takes them.
  equalFloats(this: Mut<this>, a: string, b: string, type: Type): string {
    if (this.host.floats === "same") return this.sameFloat(a, b, type);
    const ll = this.ll(type);
    const same = this.host.temp();
    this.host.emit(`${same} = fcmp oeq ${ll} ${a}, ${b}`);
    if (this.host.floats === "eq") return same;
    const [na, nb, both, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${na} = fcmp uno ${ll} ${a}, ${a}`);
    this.host.emit(`${nb} = fcmp uno ${ll} ${b}, ${b}`);
    this.host.emit(`${both} = and i1 ${na}, ${nb}`);
    this.host.emit(`${result} = or i1 ${same}, ${both}`);
    return result;
  }

  // SameValue on two floats: both NaN, or the same bits, so -0 and 0 differ.
  sameFloat(this: Mut<this>, a: string, b: string, type: Type): string {
    const [ll, bits] = [this.ll(type), type === "f32" ? "i32" : "i64"];
    const [na, nb, both, x, y, same, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${na} = fcmp uno ${ll} ${a}, ${a}`);
    this.host.emit(`${nb} = fcmp uno ${ll} ${b}, ${b}`);
    this.host.emit(`${both} = and i1 ${na}, ${nb}`);
    this.host.emit(`${x} = bitcast ${ll} ${a} to ${bits}`);
    this.host.emit(`${y} = bitcast ${ll} ${b} to ${bits}`);
    this.host.emit(`${same} = icmp eq ${bits} ${x}, ${y}`);
    this.host.emit(`${result} = or i1 ${both}, ${same}`);
    return result;
  }

  // Whether two types of objects, tuples or arrays may hold equal values: they have the same
  // fields, but for ones that may be empty, each of types that may.
  meets(this: Mut<this>, a: Type, b: Type): boolean {
    if (typeof a === "string" || typeof b === "string") return false;
    const ra = this.host.tables.typing.rec(a);
    const rb = this.host.tables.typing.rec(b);
    if (
      (ra.kind === "array" || ra.kind === "fixed") &&
      (rb.kind === "array" || rb.kind === "fixed")
    )
      return true;
    if (
      (ra.kind === "array" || ra.kind === "fixed") &&
      rb.kind === "object" &&
      rb.tuple === true &&
      rb.rest === undefined
    ) {
      const elem = ra.element;
      const fields = rb.fields.slice();
      return fields.every((f) => this.mayEqual(elem, f.type));
    }
    if (
      (rb.kind === "array" || rb.kind === "fixed") &&
      ra.kind === "object" &&
      ra.tuple === true &&
      ra.rest === undefined
    ) {
      const elem = rb.element;
      const fields = ra.fields.slice();
      return fields.every((f) => this.mayEqual(f.type, elem));
    }
    if (
      ra.kind === "array" ||
      ra.kind === "fixed" ||
      rb.kind === "array" ||
      rb.kind === "fixed"
    )
      return false;
    if (ra.kind !== "object" || rb.kind !== "object") return false;
    if ((ra.tuple === true) !== (rb.tuple === true)) return false;
    for (const f of ra.fields) {
      const other = this.host.tables.typing.field(b, f.name);
      const against = other === undefined ? "null" : other.type;
      if (!this.mayEqual(f.type, against)) return false;
    }
    for (const f of rb.fields) {
      if (this.host.tables.typing.field(a, f.name) !== undefined) continue;
      if (!this.mayEqual(f.type, "null")) return false;
    }
    return true;
  }

  private mayEqual(this: Mut<this>, a: Type, b: Type): boolean {
    if (a === b) return true;
    // What holds itself is left to the comparison, as looking into it might not end.
    if (this.blockOf(a) !== undefined || this.blockOf(b) !== undefined)
      return true;
    const [to, from] = [this.refTo(a), this.refTo(b)];
    if (to !== undefined || from !== undefined)
      return this.mayEqual(to ?? a, from ?? b);
    if (this.isUnion(a))
      return this.membersOf(a).some((m) => this.mayEqual(m, b));
    if (this.isUnion(b)) return this.mayEqual(b, a);
    const x = this.host.tables.typing.plainOf(a);
    const y = this.host.tables.typing.plainOf(b);
    if (isNumeric(x) && isNumeric(y)) return true;
    if (x !== y) return this.meets(x, y);
    return (
      literalOf(this.host.tables.typing, a) === undefined ||
      literalOf(this.host.tables.typing, b) === undefined ||
      this.sameLiteral(a, b)
    );
  }

  // Whether a value of one member of `union` may equal one of another, both holding parts.
  private membersMeet(this: Mut<this>, union: UnionType): boolean {
    const members = this.membersOf(union);
    for (let i: usize = 0; i < members.length; i++) {
      const a = this.blockOf(members[i]!) ?? members[i]!;
      for (let j = i + 1; j < members.length; j++) {
        const b = this.blockOf(members[j]!) ?? members[j]!;
        if (this.meets(a, b)) return true;
      }
    }
    return false;
  }

  // Whether no value of one member of `union` can equal a value of another: no two literals hold
  // one value, no literal's base type is a member too, and its numbers are all of one kind.
  apart(u: UnionType): boolean {
    const members = this.membersOf(u);
    let kinds = new Set<string>();
    for (const m of members) {
      // A member that holds itself may hold a number too.
      const held = this.blockOf(m) ?? m;
      for (const x of this.isUnion(held) ? this.membersOf(held) : [held]) {
        const base = this.host.tables.typing.plainOf(x);
        if (isNumeric(base)) kinds.add(base);
      }
    }
    if (kinds.size > 1) return false;
    let seen: string[] = [];
    for (const m of members) {
      const text = literalOf(this.host.tables.typing, m);
      if (text === undefined) continue;
      if (
        seen.includes(text) ||
        members.includes(this.host.tables.typing.plainOf(m))
      )
        return false;
      seen.push(text);
    }
    return true;
  }

  // Extracts the member index tag of `v` (of union type `union`): for a null-pointer union,
  // compares `v` against `null` and selects the null or non-null member index.
  unionTag(this: Mut<this>, v: string, union: UnionType): string {
    if (nullPointerMember(this.host.tables.typing, union) !== undefined) {
      const nullIdx = this.membersOf(union).indexOf("null");
      const otherIdx = 1 - nullIdx;
      const isNull = this.host.temp();
      const tag = this.host.temp();
      this.host.emit(`${isNull} = icmp eq ptr ${v}, null`);
      this.host.emit(
        `${tag} = select i1 ${isNull}, i32 ${nullIdx}, i32 ${otherIdx}`,
      );
      return tag;
    }
    const tag = this.host.temp();
    this.host.emit(`${tag} = extractvalue ${this.ll(union)} ${v}, 0`);
    return tag;
  }

  // Whether two values of `union` hold the same member and are equal as it. The payloads are read
  // only once the tags agree, as a member's payload words mean nothing as another member's.
  sameMember(this: Mut<this>, a: string, b: string, union: UnionType): string {
    const same = this.host.temp();
    if (nullPointerMember(this.host.tables.typing, union) !== undefined) {
      const [aNull, bNull] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${aNull} = icmp eq ptr ${a}, null`);
      this.host.emit(`${bNull} = icmp eq ptr ${b}, null`);
      this.host.emit(`${same} = icmp eq i1 ${aNull}, ${bNull}`);
    } else {
      const [ta, tb] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${ta} = extractvalue ${this.ll(union)} ${a}, 0`);
      this.host.emit(`${tb} = extractvalue ${this.ll(union)} ${b}, 0`);
      this.host.emit(`${same} = icmp eq i32 ${ta}, ${tb}`);
    }
    const [parts, differ, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${same}, label %${parts}, label %${differ}`);
    this.host.startBlock(parts);
    let u = this.branch(a, union, "boolean");
    for (let i: usize = 0; i < u.members.length; i++) {
      const m = u.members[i]!;
      this.host.startBlock(u.cases[i]!);
      if (this.kindOf(m) === "literal" || this.ll(m) === "{}") {
        this.armDone(u, "boolean", "true");
        continue;
      }
      const pa = this.payload(a, union, m);
      const pb = this.payload(b, union, m);
      const made = this.equals(pa, m, pb, m);
      this.armDone(u, "boolean", made);
    }
    const found = this.joined(u, "boolean");
    const foundIn = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(differ);
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    const out = this.host.temp();
    this.host.emit(
      `${out} = phi i1 [ ${found}, %${foundIn} ], [ false, %${differ} ]`,
    );
    return out;
  }

  // When a union's members are all literals or null, compared with a literal `b`: the indices of
  // the members equal to it, so the tag alone decides. Undefined otherwise.
  tagsEqual(u: UnionType, b: Type): usize[] | undefined {
    const empty = b === "null";
    if (!empty && literalOf(this.host.tables.typing, b) === undefined)
      return undefined;
    let out: usize[] = [];
    const members = this.membersOf(u);
    for (let i: usize = 0; i < members.length; i++) {
      const m = members[i]!;
      if (m === "null") {
        if (empty) out.push(i);
        continue;
      }
      // Compared with null, a value of any of these kinds is never equal.
      if (
        empty &&
        (typeof m === "string" ||
          [
            "object",
            "class",
            "array",
            "literal",
            "fixed",
            "map",
            "dyn",
            "interior",
          ].includes(this.kindOf(this.host.tables.typing.unboxed(m))))
      )
        continue;
      if (empty || literalOf(this.host.tables.typing, m) === undefined)
        return undefined;
      if (this.sameLiteral(m, b)) out.push(i);
    }
    return out;
  }

  // Whether two literal types hold one value.
  sameLiteral(a: Type, b: Type): boolean {
    const x = this.host.tables.typing.recLiteral(a as LiteralType);
    const y = this.host.tables.typing.recLiteral(b as LiteralType);
    return x.value === y.value;
  }

  // What reading an optional field that a type leaves out gives. A type a check narrowed to a value
  // is read only by code that never runs, so any value of it will do.
  noField(this: Mut<this>, to: Type): string {
    return this.host.tables.typing.fits("null", to)
      ? this.convert("zeroinitializer", "null", to)
      : "zeroinitializer";
  }

  // A field read from whichever member the union holds, empty for one that leaves it out.
  // When `framed` is true, any new box block created while converting the field into `to`
  // is placed in the current frame because the caller only reads or copies out of it.
  unionField(
    this: Mut<this>,
    v: string,
    union: UnionType,
    name: string,
    to: Type,
    framed = false,
  ): string {
    const [lending, wasFraming, reading] = [
      this.host.lending,
      this.host.framing,
      this.host.reading,
    ];
    if (framed) {
      this.host.lending = true;
      this.host.framing = true;
      this.host.reading = true;
    }
    const out = this.unionFieldBody(v, union, name, to);
    if (framed) {
      this.host.lending = lending;
      this.host.framing = wasFraming;
      this.host.reading = reading;
    }
    return out;
  }

  private unionFieldBody(
    this: Mut<this>,
    v: string,
    union: UnionType,
    name: string,
    to: Type,
  ): string {
    let b = this.branch(v, union, to);
    for (let i: usize = 0; i < b.members.length; i++) {
      const member = b.members[i]!;
      const within = this.blockOf(member) ?? member;
      if (
        name === "length" &&
        this.host.tables.typing.hasBuiltinLength(within)
      ) {
        const literal = literalOf(this.host.tables.typing, within);
        if (literal !== undefined) {
          this.host.startBlock(b.cases[i]!);
          const text = this.host.text(literal);
          const len = this.host.units(text);
          const made = this.convert(len, "usize", to);
          this.armDone(b, to, made);
          continue;
        }
        const part = this.arm(b, i, v, union);
        let held = part;
        if (within !== member) {
          held = this.host.temp();
          this.host.emit(`${held} = load ${this.ll(within)}, ptr ${part}`);
        }
        const len = this.builtinLength(held, within);
        const made = this.convert(len, "usize", to);
        this.armDone(b, to, made);
        continue;
      }
      if (
        !this.isUnion(within) &&
        this.host.tables.typing.field(
          within as ObjectType | ClassType,
          name,
        ) === undefined
      ) {
        this.host.startBlock(b.cases[i]!);
        const none = this.noField(to);
        this.armDone(b, to, none);
        continue;
      }
      // A field whose type has one value is known from the tag alone, with no block to read.
      const of = this.blockOf(member);
      if (of !== undefined && !this.isUnion(of)) {
        const type = this.host.tables.typing.field(
          of as ObjectType | ClassType,
          name,
        )!.type;
        if (this.ll(type) === "{}") {
          this.host.startBlock(b.cases[i]!);
          const made = this.convert("zeroinitializer", type, to);
          this.armDone(b, to, made);
          continue;
        }
      }
      if (of === undefined) {
        this.host.startBlock(b.cases[i]!);
        const read = this.fieldInPayload(v, union, member, name);
        if (read !== undefined) {
          const made = this.convert(
            read,
            this.host.tables.typing.field(
              member as ObjectType | ClassType,
              name,
            )!.type,
            to,
          );
          this.armDone(b, to, made);
          continue;
        }
        const part = this.payload(v, union, member);
        const made = this.memberField(part, member, name, to);
        this.armDone(b, to, made);
        continue;
      }
      const part = this.arm(b, i, v, union);
      const made = this.memberField(part, member, name, to);
      this.armDone(b, to, made);
    }
    return this.joined(b, to);
  }

  // A field of the object or instance a union holds, read from the payload words it sits in
  // without the rest of the member, or undefined when its parts can't be read word by word.
  fieldInPayload(
    this: Mut<this>,
    v: string,
    union: UnionType,
    member: Type,
    name: string,
  ): string | undefined {
    const holder = member as ObjectType | ClassType;
    const type = this.host.tables.typing.field(holder, name)!.type;
    if (this.kindOf(type) === "literal" || this.ll(type) === "{}")
      return "zeroinitializer";
    let at: usize = 0;
    let within: Type = member;
    for (const i of this.host.tables.typing.fieldPath(holder, name)) {
      const parts = placedParts(this.host.tables.typing, within);
      at += parts[i as usize]!.offset;
      within = parts[i as usize]!.type;
    }
    const leaves = this.leaves(type);
    if (!this.split(leaves)) return undefined;
    for (const leaf of leaves)
      if (((leaf.at + at) % 8) + scalarBytes(leaf.ll) > 8) return undefined;
    return this.readWords(v, union, type, leaves, at);
  }

  memberField(
    this: Mut<this>,
    part: string,
    member: Type,
    name: string,
    to: Type,
  ): string {
    // A member holding the union again keeps its value in a block.
    const of = this.blockOf(member);
    if (of !== undefined) {
      if (this.host.tables.typing.unboxed(member) === of) {
        const at = this.host.temp();
        const read = this.host.temp();
        const path = this.host.tables.typing
          .fieldPath(of as ObjectType, name)
          .map((i) => `i32 ${i}`)
          .join(", ");
        const type = this.host.tables.typing.field(
          of as ObjectType,
          name,
        )!.type;
        this.host.emit(
          `${at} = getelementptr ${this.ll(of)}, ptr ${part}, i32 0, ${path}`,
        );
        const box = this.linkedAs(type, to);
        if (box !== undefined) return this.convert(at, box, to);
        this.host.emit(`${read} = load ${this.ll(type)}, ptr ${at}`);
        return this.convert(read, type, to);
      }
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(of)}, ptr ${part}`);
      if (this.isUnion(of))
        return this.unionField(loaded, of as UnionType, name, to);
      part = loaded;
      member = of;
    }
    // The checker found the field on every member, so each is an object or an instance.
    const holder = member as ObjectType | ClassType;
    const type = this.host.tables.typing.field(holder, name)!.type;
    const hr = this.host.tables.typing.recRef(holder);
    if (hr.kind === "class" && hr.cUnion === true) {
      const [, align] = sizeOf(this.host.tables.typing, holder);
      const slot =
        align > llvmAlignOf(this.host.tables.typing, holder)
          ? this.host.allocaAligned(this.ll(member), align)
          : this.host.alloca(this.ll(member));
      this.host.emit(`store ${this.ll(member)} ${part}, ptr ${slot}`);
      const value = this.host.temp();
      this.host.emit(`${value} = load ${this.ll(type)}, ptr ${slot}`);
      return this.convert(value, type, to);
    }
    const value = this.host.temp();
    const path = this.host.tables.typing.fieldPath(holder, name).join(", ");
    this.host.emit(
      `${value} = extractvalue ${this.ll(member)} ${part}, ${path}`,
    );
    return this.convert(value, type, to);
  }

  // Starts a value of `to` made from whichever member the union holds, branching on its tag.
  // The caller makes each member's value between `arm` and `armDone`, then reads it with
  // `joined`. This also reads an enum, a union of integer literals, as an i64.
  branch(this: Mut<this>, v: string, union: UnionType, _to: Type): Branch {
    const members = this.membersOf(union);
    let cases: string[] = [];
    for (let i: usize = 0; i < members.length; i++)
      cases.push(this.host.label());
    const end = this.host.label();
    if (nullPointerMember(this.host.tables.typing, union) !== undefined) {
      const nullIdx = members.indexOf("null") as usize;
      const otherIdx: usize = 1 - nullIdx;
      const isNull = this.host.temp();
      this.host.emit(`${isNull} = icmp eq ptr ${v}, null`);
      this.host.emit(
        `br i1 ${isNull}, label %${cases[nullIdx]!}, label %${cases[otherIdx]!}`,
      );
      return {
        incoming: [],
        cases,
        end,
        members,
      };
    }
    const tag = this.host.temp();
    this.host.emit(`${tag} = extractvalue ${this.ll(union)} ${v}, 0`);
    this.host.emit(
      `switch i32 ${tag}, label %${end} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
    );
    return {
      incoming: [`[ undef, %${this.host.block} ]`],
      cases,
      end,
      members,
    };
  }

  // Enters the branch for member `i`, giving that member's payload.
  arm(
    this: Mut<this>,
    b: Ref<Branch>,
    i: usize,
    v: string,
    union: UnionType,
  ): string {
    this.host.startBlock(b.cases[i]!);
    return this.payload(v, union, b.members[i]!);
  }

  armDone(this: Mut<this>, b: Mut<Branch>, _to: Type, value: string): void {
    b.incoming.push(`[ ${value}, %${this.host.block} ]`);
    this.host.emit(`br label %${b.end}`);
  }

  joined(this: Mut<this>, b: Ref<Branch>, to: Type): string {
    this.host.startBlock(b.end);
    const out = this.host.temp();
    // Unions holding a tag and no payload differ in the tag alone, so only it is chosen.
    const bare = this.isUnion(to)
      ? this.bareTags(b, to as UnionType)
      : undefined;
    if (bare !== undefined) {
      const tag = this.host.temp();
      this.host.emit(`${tag} = phi i32 ${bare.join(", ")}`);
      this.host.emit(
        `${out} = insertvalue ${this.ll(to)} zeroinitializer, i32 ${tag}, 0`,
      );
      return out;
    }
    this.host.emit(`${out} = phi ${this.ll(to)} ${b.incoming.join(", ")}`);
    return out;
  }

  // The tag each of a branch's values has, as a phi takes them, when every one is a constant with
  // an empty payload.
  bareTags(b: Ref<Branch>, to: UnionType): string[] | undefined {
    if (nullPointerMember(this.host.tables.typing, to) !== undefined)
      return undefined;
    const payload = `, [${words(this.host.tables.typing, to)} x i64] zeroinitializer }, `;
    let tags: string[] = [];
    for (const value of b.incoming) {
      const at = value.indexOf(payload);
      if (value.startsWith("[ undef, ")) tags.push(value);
      else if (value.startsWith("[ { i32 ") && at >= 0)
        tags.push(
          `[ ${value.slice(8, at)}, ${value.slice(at + (payload.length as i64))}`,
        );
      else return undefined;
    }
    return tags;
  }

  // A value of `to` read from an unknown that narrowing has shown holds a member giving one. A
  // number read as JavaScript's `number` is converted to an f64.
  fromUnknown(this: Mut<this>, v: string, from: UnionType, to: Type): string {
    if (isNumeric(to)) return this.numberFrom(v, from, to);
    const members = this.membersOf(from);
    let held: Type[] = [];
    for (const m of members)
      if (
        this.host.tables.typing.unknownGives(m, to) ||
        this.literalsFor(m, to).length > 0 ||
        this.host.tables.typing.numberInto(m, to) !== undefined
      )
        held.push(m);
    if (held.length === 1 && held[0] === to) return this.payload(v, from, to);
    const result = this.host.alloca(this.ll(to));
    const tag = this.host.temp();
    this.host.emit(`${tag} = extractvalue ${this.ll(from)} ${v}, 0`);
    let cases: string[] = [];
    for (let i: usize = 0; i < held.length; i++) cases.push(this.host.label());
    const end = this.host.label();
    this.host.emit(
      `switch i32 ${tag}, label %${end} [ ${held.map((m, i) => `i32 ${members.indexOf(m)}, label %${cases[i as usize]}`).join(" ")} ]`,
    );
    for (let i: usize = 0; i < held.length; i++) {
      const member = held[i]!;
      this.host.startBlock(cases[i]!);
      const part = this.payload(v, from, member);
      const kept =
        this.isUnion(to) &&
        this.host.tables.typing.membersFor(member, to as UnionType).length > 0;
      const plain = this.host.tables.typing.plainOf(member);
      let literals: Type[] = [];
      let kind: Type | undefined = undefined;
      if (!this.host.tables.typing.unknownGives(member, to)) {
        literals = this.literalsFor(member, to);
        kind = this.host.tables.typing.numberInto(member, to);
      }
      let made: string;
      if (literals.length > 0)
        made = this.asLiteral(part, member, literals, to);
      else if (kind !== undefined && isNumeric(kind) && isNumeric(plain)) {
        const held = this.convert(part, member, plain);
        const number = this.cast(held, plain, kind);
        made = this.convert(number, kind, to);
      } else if (isNumeric(plain) && plain !== "f64" && !kept) {
        const held = this.convert(part, member, plain);
        const double = this.asDouble(held, plain);
        made = this.convert(double, "f64", to);
      } else made = this.convert(part, member, to);
      this.host.emit(`store ${this.ll(to)} ${made}, ptr ${result}`);
      this.host.emit(`br label %${end}`);
    }
    this.host.startBlock(end);
    const out = this.host.temp();
    this.host.emit(`${out} = load ${this.ll(to)}, ptr ${result}`);
    return out;
  }

  private extendInt(
    this: Mut<this>,
    v: string,
    fromBits: usize,
    toBits: usize,
    signed: boolean,
  ): string {
    if (fromBits === toBits) return v;
    const out = this.host.temp();
    this.host.emit(
      `${out} = ${signed ? "sext" : "zext"} i${fromBits} ${v} to i${toBits}`,
    );
    return out;
  }

  // Exact mathematical comparison of two integers across any combination of signs and widths.
  compareIntegers(
    this: Mut<this>,
    op: string,
    a: string,
    aType: Integer,
    b: string,
    bType: Integer,
  ): string {
    const aInfo = integerInfo(aType);
    const bInfo = integerInfo(bType);
    const pred = (signed: boolean): string => {
      if (op === "===") return "eq";
      if (op === "!==") return "ne";
      if (op === "<") return signed ? "slt" : "ult";
      if (op === "<=") return signed ? "sle" : "ule";
      if (op === ">") return signed ? "sgt" : "ugt";
      return signed ? "sge" : "uge";
    };
    // Same signedness: extend both to the wider width and compare.
    if (aInfo.signed === bInfo.signed) {
      const bits = aInfo.bits >= bInfo.bits ? aInfo.bits : bInfo.bits;
      const la = this.extendInt(a, aInfo.bits, bits, aInfo.signed);
      const lb = this.extendInt(b, bInfo.bits, bits, bInfo.signed);
      const result = this.host.temp();
      this.host.emit(
        `${result} = icmp ${pred(aInfo.signed)} i${bits} ${la}, ${lb}`,
      );
      return result;
    }
    // Signed type strictly wider than unsigned: every unsigned value fits non-negatively in signed.
    if (aInfo.signed && aInfo.bits > bInfo.bits) {
      const lb = this.extendInt(b, bInfo.bits, aInfo.bits, false);
      const result = this.host.temp();
      this.host.emit(
        `${result} = icmp ${pred(true)} i${aInfo.bits} ${a}, ${lb}`,
      );
      return result;
    }
    if (bInfo.signed && bInfo.bits > aInfo.bits) {
      const la = this.extendInt(a, aInfo.bits, bInfo.bits, false);
      const result = this.host.temp();
      this.host.emit(
        `${result} = icmp ${pred(true)} i${bInfo.bits} ${la}, ${b}`,
      );
      return result;
    }
    // Signed width <= unsigned width: a negative signed value is strictly less than every unsigned
    // value; non-negative signed values zero-extend into the unsigned width without loss.
    const uBits = aInfo.signed ? bInfo.bits : aInfo.bits;
    const sBits = aInfo.signed ? aInfo.bits : bInfo.bits;
    const sVal = aInfo.signed ? a : b;
    const la = aInfo.signed ? this.extendInt(a, aInfo.bits, uBits, false) : a;
    const lb = bInfo.signed ? this.extendInt(b, bInfo.bits, uBits, false) : b;
    const cmp = this.host.temp();
    this.host.emit(`${cmp} = icmp ${pred(false)} i${uBits} ${la}, ${lb}`);
    const trueWhenNeg =
      op === "!==" ||
      (aInfo.signed ? op === "<" || op === "<=" : op === ">" || op === ">=");
    const signCheck = this.host.temp();
    const result = this.host.temp();
    if (trueWhenNeg) {
      this.host.emit(`${signCheck} = icmp slt i${sBits} ${sVal}, 0`);
      this.host.emit(`${result} = or i1 ${signCheck}, ${cmp}`);
    } else {
      this.host.emit(`${signCheck} = icmp sge i${sBits} ${sVal}, 0`);
      this.host.emit(`${result} = and i1 ${signCheck}, ${cmp}`);
    }
    return result;
  }

  // Whether two numbers of different kinds have the same value: integers compare by exact value,
  // and floats compare as doubles.
  sameNumber(
    this: Mut<this>,
    a: string,
    aType: Type,
    b: string,
    bType: Type,
  ): string {
    if (isInteger(aType) && isInteger(bType))
      return this.compareIntegers("===", a, aType, b, bType);
    const left = this.asDouble(a, aType);
    const right = this.asDouble(b, bType);
    return this.equalFloats(left, right, "f64");
  }

  wide(this: Mut<this>, v: string, from: Type): string {
    if (from === "i128" || from === "u128") return v;
    const result = this.host.temp();
    const signed = isInteger(from) && integerInfo(from).signed;
    this.host.emit(
      `${result} = ${signed ? "sext" : "zext"} ${this.ll(from)} ${v} to i128`,
    );
    return result;
  }

  asDouble(this: Mut<this>, v: string, from: Type): string {
    if (from === "f64") return v;
    const result = this.host.temp();
    if (from === "f32")
      this.host.emit(`${result} = fpext float ${v} to double`);
    else {
      const signed = isInteger(from) && integerInfo(from).signed;
      this.host.emit(
        `${result} = ${signed ? "sitofp" : "uitofp"} ${this.ll(from)} ${v} to double`,
      );
    }
    return result;
  }

  // Whether a member holds itself with members `w` answers differently for, so its block has
  // to be looked into.
  mixed(this: Mut<this>, m: Type, w: Ref<Wanted>): boolean {
    const inner = this.host.tables.typing.unfold(m);
    if (inner === m || !this.isUnion(inner)) return false;
    let yes = false;
    let no = false;
    for (const x of this.membersOf(inner)) {
      if (this.wants(w, x)) yes = true;
      else no = true;
    }
    return yes && no;
  }

  // The literals a predicate asks about that a value held as `m` is told from by its value.
  private askedOf(this: Mut<this>, m: Type, wanted: Ref<Wanted>): Type[] {
    if (wanted.by === "left") return this.valuedIn(m, wanted.type);
    if (wanted.by !== "gives") return [];
    return wanted.unknown
      ? this.literalsFor(m, wanted.type)
      : this.valuedIn(m, wanted.type);
  }

  // The kind of number one held as `m` is converted to, where `wanted` takes one converted.
  private convertsTo(
    this: Mut<this>,
    m: Type,
    wanted: Ref<Wanted>,
  ): Type | undefined {
    if (wanted.by !== "gives") return undefined;
    if (wanted.converts === undefined && wanted.doubles !== true)
      return undefined;
    // One out of an `unknown` is read as a literal of the type or as its kind of number, not either.
    if (wanted.unknown && this.literalsFor(m, wanted.type).length > 0)
      return undefined;
    const into = this.host.tables.typing.numberInto(m, wanted.type);
    return wanted.converts === undefined && into !== "f64" ? undefined : into;
  }

  // Whether the number `v`, held as `from`, is the same number as a `to`.
  private exactly(this: Mut<this>, v: string, from: Type, to: Type): string {
    const plain = this.host.tables.typing.plainOf(from) as Numeric;
    const kind = to as Numeric;
    const whole = isInteger(plain) ? plain : kind;
    if (!isInteger(whole)) {
      if (kind === "f64") return "true";
    } else if (kind === "f64" && integerInfo(whole).bits <= 32) return "true";
    const held = this.convert(v, from, plain);
    const made = this.cast(held, plain, kind);
    if (isInteger(plain) && isInteger(kind))
      return this.sameNumber(held, plain, made, kind);
    const back = this.cast(made, kind, plain);
    const same = this.host.temp();
    const ll = this.ll(plain);
    this.host.emit(
      `${same} = ${isInteger(plain) ? "icmp eq" : "fcmp ueq"} ${ll} ${back}, ${held}`,
    );
    if (!isInteger(whole)) return same;
    // One past the integer's range, which turns into its largest, isn't that.
    const { bits, signed } = integerInfo(whole);
    const double = isInteger(plain)
      ? this.asDouble(made, kind)
      : this.asDouble(held, plain);
    const [below, both] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${below} = fcmp olt double ${double}, 0x${(1023 + (bits as i64) - (signed ? 1 : 0)).toString(16).toUpperCase()}0000000000000`,
    );
    this.host.emit(`${both} = and i1 ${same}, ${below}`);
    return both;
  }

  // One number type to another, as `as` converts it.
  cast(this: Mut<this>, v: string, from: Type, to: Numeric): string {
    if (
      from === to ||
      (this.ll(from) === this.ll(to) && isInteger(from) && isInteger(to))
    )
      return v;
    const result = this.host.temp();
    const [a, b] = [this.ll(from), this.ll(to)];
    if (from === "boolean") this.host.emit(`${result} = zext i1 ${v} to ${b}`);
    else if (isInteger(from) && isInteger(to)) {
      const [wide, narrow] = [integerInfo(from).bits, integerInfo(to).bits];
      this.host.emit(
        `${result} = ${narrow < wide ? "trunc" : integerInfo(from).signed ? "sext" : "zext"} ${a} ${v} to ${b}`,
      );
    } else if (isInteger(from))
      this.host.emit(
        `${result} = ${integerInfo(from).signed ? "sitofp" : "uitofp"} ${a} ${v} to ${b}`,
      );
    else if (isInteger(to)) {
      const intrinsic = `@llvm.fpto${integerInfo(to).signed ? "s" : "u"}i.sat.${b}.${a === "double" ? "f64" : "f32"}`;
      this.host.intrinsics.add(`declare ${b} ${intrinsic}(${a})`);
      this.host.emit(`${result} = call ${b} ${intrinsic}(${a} ${v})`);
    } else
      this.host.emit(
        `${result} = ${to === "f64" ? "fpext" : "fptrunc"} ${a} ${v} to ${b}`,
      );
    return result;
  }

  // Whether `v` holds a member `wanted` says yes to, looking into the block of a member that
  // holds itself, whose own members may answer differently.
  holdsWhere(
    this: Mut<this>,
    v: string,
    type: Type,
    wanted: Ref<Wanted>,
  ): string {
    const block = this.blockOf(type);
    if (block !== undefined) {
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(block)}, ptr ${v}`);
      return this.holdsWhere(loaded, block, wanted);
    }
    // A predicate asks about what the reference in an Option of one points to.
    const predicate =
      wanted.by === "gives" || wanted.by === "left" || wanted.by === "traits";
    const to = predicate ? this.refTo(type) : undefined;
    if (to !== undefined) {
      const inside = this.host.temp();
      this.host.emit(`${inside} = load ${this.ll(to)}, ptr ${v}`);
      return this.holdsWhere(inside, to, wanted);
    }
    if (!this.isUnion(type)) {
      if (wanted.by === "traits") return this.hasTrait(v, type, wanted.parts);
      let held = String(this.wants(wanted, type));
      if (held === "true") return held;
      for (const l of this.askedOf(type, wanted)) {
        const is = this.isLiteral(v, type, l);
        const either = this.host.temp();
        this.host.emit(`${either} = or i1 ${held}, ${is}`);
        held = either;
      }
      const into = this.convertsTo(type, wanted);
      if (into === undefined) return held;
      if (wanted.by === "gives" && wanted.converts === "any") return "true";
      const exact = this.exactly(v, type, into);
      if (exact === "true" || held === "false") return exact;
      const kept = this.host.temp();
      this.host.emit(`${kept} = or i1 ${held}, ${exact}`);
      return kept;
    }
    const members = this.membersOf(type);
    let nested: Type[] = [];
    let plain: Type[] = [];
    for (const m of members) {
      if (this.mixed(m, wanted) || (predicate && this.refTo(m) !== undefined))
        nested.push(m);
      else if (this.wants(wanted, m)) plain.push(m);
      else if (
        wanted.by === "traits" ||
        this.askedOf(m, wanted).length > 0 ||
        this.convertsTo(m, wanted) !== undefined
      )
        nested.push(m);
    }
    const direct = this.holds(v, type as UnionType, plain);
    if (nested.length === 0) return direct;
    const result = this.host.alloca("i1");
    this.host.emit(`store i1 ${direct}, ptr ${result}`);
    const tag = this.unionTag(v, type as UnionType);
    const done = this.host.label();
    for (const m of nested) {
      const is = this.host.temp();
      const inside = this.host.label();
      const next = this.host.label();
      this.host.emit(`${is} = icmp eq i32 ${tag}, ${members.indexOf(m)}`);
      this.host.emit(`br i1 ${is}, label %${inside}, label %${next}`);
      this.host.startBlock(inside);
      const part = this.payload(v, type as UnionType, m);
      const held = this.holdsWhere(part, m, wanted);
      this.host.emit(`store i1 ${held}, ptr ${result}`);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(next);
    }
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const answer = this.host.temp();
    this.host.emit(`${answer} = load i1, ptr ${result}`);
    return answer;
  }

  // Whether `v`, held as `type`, is one of a type's `parts`, by its value.
  private hasTrait(
    this: Mut<this>,
    v: string,
    type: Type,
    parts: Ref<Type[]>,
  ): string {
    const traits = this.host.tables.typing.traitsOf(type, parts);
    if (traits.length === 0) return "true";
    const plain = this.host.tables.typing.plainOf(type);
    const x = this.convert(v, type, plain);
    let any = "";
    for (const t of traits) {
      let is: string;
      if (t.kind === "literal") is = this.isLiteral(x, plain, t.type);
      else if (t.kind === "inside") is = this.host.insideHolds(v, type, t.type);
      else if (t.kind === "pattern") {
        const [fits, told] = [this.host.temp(), this.host.temp()];
        const wants = this.host.cString(patternText(t.quasis, t.holes));
        this.host.emit(
          `${fits} = call i32 @fsh_rt_str_fits(ptr ${x}, ptr ${wants})`,
        );
        this.host.emit(`${told} = icmp ne i32 ${fits}, 0`);
        is = told;
      }
      // The type's own kind of integer may have bounds that the one held doesn't reach.
      else if (isInteger(plain) && t.refine.range !== undefined) {
        const [least, most] = range(plain);
        const { min, max } = t.refine.range;
        const [low, high] = [
          min > least ? min : least,
          max < most ? max : most,
        ];
        is =
          low > high
            ? "false"
            : this.host.refinementHolds(x, plain, {
                range: { min: low, max: high },
              });
      } else is = this.host.refinementHolds(x, plain, t.refine);
      if (any === "") {
        any = is;
        continue;
      }
      const either = this.host.temp();
      this.host.emit(`${either} = or i1 ${any}, ${is}`);
      any = either;
    }
    return any;
  }

  // Whether a union holds one of these members.
  holds(
    this: Mut<this>,
    v: string,
    union: UnionType,
    members: Ref<Type[]>,
  ): string {
    const other = nullPointerMember(this.host.tables.typing, union);
    if (other !== undefined) {
      const otherUnboxed = this.host.tables.typing.unboxed(other);
      let wantNull = false;
      let wantOther = false;
      for (const m of members) {
        const u = this.host.tables.typing.unboxed(m);
        if (u === "null") wantNull = true;
        else if (u === otherUnboxed) wantOther = true;
      }
      if (!wantNull && !wantOther) return "false";
      if (wantNull && wantOther) return "true";
      const is = this.host.temp();
      this.host.emit(`${is} = icmp ${wantNull ? "eq" : "ne"} ptr ${v}, null`);
      return is;
    }
    const tag = this.host.temp();
    this.host.emit(`${tag} = extractvalue ${this.ll(union)} ${v}, 0`);
    let result = "false";
    const all = this.membersOf(union).map((m) =>
      this.host.tables.typing.unboxed(m),
    );
    for (const m of members) {
      const is = this.host.temp();
      const next = this.host.temp();
      this.host.emit(
        `${is} = icmp eq i32 ${tag}, ${all.indexOf(this.host.tables.typing.unboxed(m))}`,
      );
      this.host.emit(`${next} = or i1 ${result}, ${is}`);
      result = next;
    }
    return result;
  }

  // Whether some member of the union `from` is a number of another kind than `to`, which one read
  // as a `to` after a type predicate's yes is converted from.
  private convertsInto(this: Mut<this>, from: Type, to: Type): boolean {
    return (
      isNumeric(to) &&
      this.membersOf(from).some(
        (m) => this.host.tables.typing.numberInto(m, to) !== undefined,
      )
    );
  }

  // The number a union holds, of whichever kind, as a `to`.
  private numberFrom(
    this: Mut<this>,
    v: string,
    from: UnionType,
    to: Numeric,
  ): string {
    let b = this.branch(v, from, to);
    for (let i: usize = 0; i < b.members.length; i++) {
      const member = b.members[i]!;
      const plain = this.host.tables.typing.plainOf(member);
      if (!isNumeric(plain)) {
        this.host.startBlock(b.cases[i]!);
        this.armDone(b, to, "undef");
        continue;
      }
      const part = this.arm(b, i, v, from);
      const held = this.convert(part, member, plain);
      if (this.host.tables.typing.isUnknown(from))
        this.checkExactNumber(part, member, to);
      const made = this.cast(held, plain, to);
      this.armDone(b, to, made);
    }
    return this.joined(b, to);
  }

  // Panics when a number read out of an `unknown` cannot be represented exactly as `to`.
  private checkExactNumber(
    this: Mut<this>,
    part: string,
    member: Type,
    to: Numeric,
  ): void {
    const exact = this.exactly(part, member, to);
    if (exact === "true") return;
    const [ok, bad] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${exact}, label %${ok}, label %${bad}`);
    this.host.startBlock(bad);
    const shownTo = this.host.tables.typing.show(to);
    const shownFrom = this.host.tables.typing.show(
      this.host.tables.typing.plainOf(member),
    );
    const message = `panicked:\nthe number has no exact '${shownTo}', as it is a '${shownFrom}'\n`;
    const text = this.host.cString(message);
    this.host.emit(`call void @fsh_rt_panic(ptr ${text})`);
    this.host.emit("unreachable");
    this.host.startBlock(ok);
  }

  // Whether a union holds `t` as one of its members.
  within(t: Type, u: Type): boolean {
    return this.membersOf(u).includes(t);
  }

  // Whether a union takes the block a `from` points to as it is, for a member or inside one's own
  // block. `opened`, which says what blocks a conversion leaves to be freed, counts on it.
  private takesBlock(this: Mut<this>, from: Type, to: Type): boolean {
    if (this.within(from, to)) return true;
    if (!this.isUnion(to)) return false;
    const typing: Mut<Typing> = this.host.tables.typing;
    return typing
      .membersFor(from, to as UnionType)
      .some((m) => typing.sameBlock(from, m) || handsBlock(typing, from, m));
  }

  // Whether a union holding `to` holds another member a `to` is read from, as an object with more
  // fields: the payload is laid out as `to` only where the tag says so.
  othersGive(this: Mut<this>, from: UnionType, to: Type): boolean {
    const kind = this.kindOf(to);
    if (kind !== "object" && kind !== "class") return false;
    const box = this.boxHolding(from, to);
    for (const m of this.membersOf(from)) {
      const held = this.host.tables.typing.unboxed(m);
      if (
        m !== box &&
        held !== to &&
        typeof held !== "string" &&
        this.host.tables.typing.fits(held, to)
      )
        return true;
    }
    return false;
  }

  isJsValue(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.host.tables.typing.rec(t);
    return r.kind === "block" && r.which === "JsValue";
  }

  kindOf(t: Type): string {
    return typeof t === "string" ? "" : this.host.tables.typing.kindOf(t);
  }

  // A member of another kind than the narrowed type, an empty one or a scalar where an
  // aggregate is wanted, is one narrowing has left out, so it isn't there.
  // So is a string or boolean literal where the narrowed type is of another kind.
  absent(member: Type, to: Type): boolean {
    if (typeof member !== "string") {
      const lit = this.host.tables.typing.rec(member);
      if (lit.kind === "literal")
        return (
          (typeof lit.value === "string" && to !== "string") ||
          (typeof lit.value === "boolean" && to !== "boolean")
        );
      return false;
    }
    return (
      member !== to &&
      (member === "null" ||
        member === "never" ||
        typeof to !== "string" ||
        (member === "string") !== (to === "string") ||
        (member === "boolean") !== (to === "boolean"))
    );
  }

  // `v`, a value of `from`, as a value of `to`: copied down to fewer fields, built into a class,
  // put into a union, taken out of one, or moved between unions. The checker has made sure
  // `from` fits `to`, through exactly one member when `to` is a union.
  convert(this: Mut<this>, v: string, from: Type, to: Type): string {
    // Types that lower to the same one, as a field's type written with `?` and the type read from
    // it do, are laid out the same.
    if (from === to) return v;
    const lowFrom = this.host.tables.typing.lower(from);
    const lowTo = this.host.tables.typing.lower(to);
    if (lowFrom === lowTo) return v;
    if (lowFrom === "void") return this.convert(v, "null", to);
    if (lowTo === "void") return this.convert(v, from, "null");
    // A recursive type's value lives in its block: read where another type is wanted, it is
    // loaded, and a value meeting one moves into a new block.
    // A union holding the block itself takes it, or gives it, as is.
    if (this.host.tables.typing.sameBlock(from, to)) return v;
    // A value converted into another recursive type's blocks is a copy, all of it. A union's own
    // member is only read out of it, though its other members would be copied.
    if (
      this.host.tables.typing.rebuilds(from, to) &&
      !(this.kindOf(from) === "union" && this.within(to, from))
    )
      return this.host.rebuilt(v, from, to);
    const fromBlock = this.blockOf(from);
    const toBlock = this.blockOf(to);
    // Lent as less of itself, a block whose bytes can't be copied is still that block.
    if (
      this.host.lending &&
      fromBlock !== undefined &&
      toBlock !== undefined &&
      this.host.tables.typing.splits(toBlock) &&
      pointsAt(this.host.tables.typing, fromBlock, toBlock)
    )
      return v;
    // So does a union in a block of its own.
    const handed = handsBlock(this.host.tables.typing, from, to);
    if (fromBlock !== undefined && !handed && !this.takesBlock(from, to)) {
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(fromBlock)}, ptr ${v}`);
      return this.convert(loaded, fromBlock, to);
    }
    // What a reference points at, already in a block, is read as that block. A new one, made to hold
    // what is only lent, would have no owner to free it.
    const lent = toBlock !== undefined ? this.refTo(from) : undefined;
    if (
      lent !== undefined &&
      (this.host.tables.typing.sameBlock(lent, to) ||
        (this.isUnion(lent) && this.within(to, lent)))
    ) {
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(lent)}, ptr ${v}`);
      return this.convert(loaded, lent, to);
    }
    if (toBlock !== undefined && !this.within(to, from)) {
      // One codegen made, for a value only lent, is in the frame, as the value is.
      const framed =
        this.host.lending &&
        (this.host.framing || this.host.tables.typing.unboxed(to) !== to);
      if (
        framed &&
        !this.host.framing &&
        !this.host.reading &&
        this.host.tables.typing.splits(toBlock)
      )
        this.host.refusesCopy(from, toBlock);
      // A block on the stack is gone at a pause; keep it inside the frame's copy buffer when one
      // is active, and refuse otherwise.
      let block: string;
      if (framed && this.host.keeping !== undefined) {
        const kept = this.host.keptBlock(toBlock);
        if (kept !== undefined) block = kept;
        else {
          this.host.unkept();
          block = this.host.alloca(this.ll(toBlock));
        }
      } else if (framed) block = this.host.alloca(this.ll(toBlock));
      else {
        block = this.host.temp();
        this.host.emit(
          `${block} = call ptr @fsh_rt_alloc(i64 ${byteSize(this.host.tables.typing, toBlock)})`,
        );
      }
      const inner = this.convert(v, from, toBlock);
      this.host.emit(`store ${this.ll(toBlock)} ${inner}, ptr ${block}`);
      return block;
    }
    const fk = this.kindOf(from);
    const tk = this.kindOf(to);
    // Raw pointers are addresses, whatever they point at or may write.
    if (fk === "pointer" && tk === "pointer") return v;
    // Every regex is a pointer to its program.
    if (fk === "regex" && tk === "regex") return v;
    // Stored callables taking and giving the same types share a layout and a vtable shape.
    if (fk === "dyn" && tk === "dyn") return v;
    // A string literal's type takes no space; as a string, it is its static block.
    const literal = literalOf(this.host.tables.typing, from);
    if (to === "string" && literal !== undefined)
      return this.host.text(literal);
    // Code holding a `never` value never runs.
    if (from === "never") return "undef";
    // A JS value is the same box whichever declared shape it meets.
    if (this.isJsValue(from) && this.isJsValue(to)) return v;
    // An empty array literal holds no element to convert, and an array of JS values holds the
    // same boxes whichever shape each is declared to have.
    if (fk === "array" && tk === "array") {
      const fromElement = this.host.tables.typing.rec(
        from as ArrayType,
      ).element;
      const toElement = this.host.tables.typing.rec(to as ArrayType).element;
      if (
        fromElement === "never" ||
        (this.isJsValue(fromElement) && this.isJsValue(toElement))
      )
        return v;
    }
    // A reference read where its value is wanted loads it; a mutable one lent as shared is the
    // same pointer.
    // A reference going into a `Ref<T> | null` is its pointer, as the payload, unless it points at
    // such an Option, which is what is read.
    const fromTo = this.refTo(from);
    const toOptionRef = this.host.tables.typing.optionRef(to);
    if (
      fromTo !== undefined &&
      toOptionRef !== undefined &&
      this.host.tables.typing.optionRef(fromTo) === undefined &&
      this.host.tables.typing.membersFor(from, to as UnionType).length === 0
    ) {
      const lentTo = this.refTo(toOptionRef);
      if (lentTo !== undefined) {
        const narrowed = this.lend(v, fromTo, lentTo);
        return this.inject(narrowed, toOptionRef, to as UnionType);
      }
    }
    if (
      fromTo !== undefined &&
      !(
        tk === "union" &&
        this.host.tables.typing.membersFor(from, to as UnionType).length > 0
      ) &&
      (toOptionRef === undefined ||
        (this.host.tables.typing.optionRef(fromTo) !== undefined &&
          this.host.tables.typing.membersFor(from, to as UnionType).length ===
            0))
    ) {
      const toTo = this.refTo(to);
      // A check that found a reference in such an Option reads that reference.
      const taken =
        this.host.tables.typing.optionRef(fromTo) !== undefined &&
        this.host.tables.typing.optionRef(toTo) === undefined;
      if (toTo !== undefined && !taken) return this.lend(v, fromTo, toTo);
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(fromTo)}, ptr ${v}`);
      return this.convert(loaded, fromTo, to);
    }
    // A string, array, typed array, tuple, or fixed array converted to a structural object
    // type with `length: usize` reads through that type's own length.
    if (
      tk === "object" &&
      !this.host.tables.typing.isTuple(to) &&
      this.host.tables.typing.hasBuiltinLength(from)
    ) {
      if (literal !== undefined) {
        const text = this.host.text(literal);
        return this.convert(text, "string", to);
      }
      const length = this.builtinLength(v, from);
      let result = "undef";
      const fields = this.fieldsOf(to as ObjectType);
      for (let i: usize = 0; i < fields.length; i++) {
        const name = fields[i]![0];
        const type = fields[i]![1];
        const at = this.host.tables.typing.fieldSlot(to as ObjectType, i);
        if (name === "length") {
          const made = this.convert(length, "usize", type);
          result = this.inserted(result, to, made, type, at);
        } else {
          const empty = this.convert("zeroinitializer", "null", type);
          result = this.inserted(result, to, empty, type, at);
        }
      }
      return result;
    }
    // A literal's value is known, so entering one keeps nothing, and leaving one makes a constant.
    if (tk === "literal") return "zeroinitializer";
    if (literal !== undefined && tk !== "union") {
      const plain = this.host.tables.typing.plainOf(from);
      return isNumeric(plain) && isNumeric(to)
        ? this.cast(literal, plain, to as Numeric)
        : literal;
    }
    if (
      fk === "union" &&
      this.host.tables.typing.rec(from as UnionType).unknown === true
    )
      return this.fromUnknown(v, from as UnionType, to);
    if (tk === "union") {
      return fk === "union"
        ? this.retag(v, from as UnionType, to as UnionType)
        : this.inject(v, from, to as UnionType);
    }
    if (fk === "union") {
      const several = this.othersGive(from as UnionType, to);
      if (this.convertsInto(from, to))
        return this.numberFrom(v, from as UnionType, to as Numeric);
      if (this.within(to, from) && !several)
        return this.payload(v, from as UnionType, to);
      const box = this.boxHolding(from as UnionType, to);
      const holds = this.within(to, from) || box !== undefined;
      if (box !== undefined && !several) {
        const block = this.payload(v, from as UnionType, box);
        return this.convert(block, box, to);
      }
      let b = this.branch(v, from as UnionType, to);
      for (let i: usize = 0; i < b.members.length; i++) {
        const member = b.members[i]!;
        // A member narrowing left out needs nothing of its payload.
        if (
          this.absent(member, to) ||
          (member !== to &&
            member !== box &&
            holds &&
            !this.host.tables.typing.fits(
              this.host.tables.typing.unboxed(member),
              to,
            ))
        ) {
          this.host.startBlock(b.cases[i]!);
          const gone = "undef";
          this.armDone(b, to, gone);
          continue;
        }
        const part = this.arm(b, i, v, from as UnionType);
        const made = this.convert(part, member, to);
        this.armDone(b, to, made);
      }
      return this.joined(b, to);
    }
    if (isNumeric(from) && isNumeric(to))
      return this.cast(v, from, to as Numeric);
    if (typeof from === "string" || typeof to === "string") return v;
    if (fk === "closure" || tk === "closure") return v;
    assert(
      fk !== "interface" &&
        tk !== "interface" &&
        fk !== "param" &&
        tk !== "param" &&
        fk !== "function" &&
        tk !== "function",
      "internal error: an interface or a type parameter reached codegen",
    );
    // A class built from a literal starts with its embedded base, built the same way.
    const embeds = this.baseClass(to);
    let result = "undef";
    if (embeds !== undefined) {
      const base = this.convert(v, from, embeds);
      result = this.inserted(result, to, base, embeds, 0);
    }
    const fields = this.fieldsOf(to);
    for (let i: usize = 0; i < fields.length; i++) {
      const name = fields[i]![0];
      const type = fields[i]![1];
      const at = this.host.tables.typing.fieldSlot(to, i);
      // An optional field the value leaves out is empty.
      const given = this.host.tables.typing.field(from, name);
      if (given === undefined) {
        const empty = this.convert("zeroinitializer", "null", type);
        result = this.inserted(result, to, empty, type, at);
        continue;
      }
      const givenType = given.type;
      const part = this.host.temp();
      const path = this.host.tables.typing
        .fieldPath(from as ObjectType | ClassType, name)
        .join(", ");
      this.host.emit(`${part} = extractvalue ${this.ll(from)} ${v}, ${path}`);
      const made = this.convert(part, givenType, type);
      result = this.inserted(result, to, made, type, at);
    }
    return result;
  }

  // The `usize` length of a string, array, typed array, fixed array, or tuple.
  private builtinLength(this: Mut<this>, v: string, from: Type): string {
    let plain = from;
    while (typeof plain !== "string") {
      const r = this.host.tables.typing.rec(plain);
      if (r.kind !== "brand") break;
      plain = r.base;
    }
    const fk = this.kindOf(plain);
    if (plain === "string" || fk === "pattern") return this.host.units(v);
    if (fk === "array") {
      const length = this.host.temp();
      this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
      return length;
    }
    if (fk === "fixed")
      return String(this.host.tables.typing.rec(plain as FixedType).size);
    const t = plain as ObjectType;
    const count = this.host.tables.typing.elementsOf(t).length;
    let length = String(this.host.tables.typing.rec(t).required ?? count);
    for (
      let i = this.host.tables.typing.rec(t).required ?? count;
      i < count;
      i++
    ) {
      const [x, next] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${x} = extractvalue ${this.ll(t)} ${v}, ${this.host.tables.typing.fieldPath(t, String(i)).join(", ")}`,
      );
      const union = this.host.tables.typing.field(t, String(i))!
        .type as UnionType;
      const line = `${next} = select i1 ${this.holds(
        x,
        union,
        this.host.tables.typing.rec(union).members.filter((m) => m !== "null"),
      )}, i64 ${i + 1}, i64 ${length}`;
      this.host.emit(line);
      length = next;
    }
    if (this.host.tables.typing.rec(t).rest !== undefined) {
      const [many, more, sum] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${many} = extractvalue ${this.ll(t)} ${v}, ${this.host.tables.typing.fieldPath(t, "...").join(", ")}`,
      );
      this.host.emit(`${more} = extractvalue ${ARRAY} ${many}, 1`);
      this.host.emit(`${sum} = add i64 ${length}, ${more}`);
      length = sum;
    }
    const tail = this.host.tables.typing.tailOf(t).length;
    if (tail > 0) {
      const sum = this.host.temp();
      this.host.emit(`${sum} = add i64 ${length}, ${tail}`);
      length = sum;
    }
    return length;
  }

  // The class a class embeds as its base, or undefined.
  baseClass(t: Type): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.host.tables.typing.rec(t);
    return r.kind === "class" ? r.base : undefined;
  }

  // The own fields of an object, an instance or a variant, each as its name and type.
  fieldsOf(t: Exclude<Type, string>): [string, Type][] {
    let out: [string, Type][] = [];
    for (const f of this.host.tables.typing.fieldsOf(t))
      out.push([f.name, f.type]);
    return out;
  }

  // `result` with `part`, a value of `type`, put in at field `i`.
  inserted(
    this: Mut<this>,
    result: string,
    to: Type,
    part: string,
    type: Type,
    i: usize,
  ): string {
    const next = this.host.temp();
    this.host.emit(
      `${next} = insertvalue ${this.ll(to)} ${result}, ${this.ll(type)} ${part}, ${i}`,
    );
    return next;
  }

  // A pointer to a `from` lent as one to a `to`: the same pointer, its payload when `to` is
  // one member of the union `from`, or else a slot holding a copy converted to `to`.
  lend(this: Mut<this>, v: string, from: Type, to: Type): string {
    // A type holding itself has several records, opened up more or less, all laid out alike.
    if (from === to || this.alike(from, to, new Map<string, boolean>()))
      return v;
    // A reference to a place holding a recursive type's block lends the block itself.
    const of = this.blockOf(from);
    if (of !== undefined && to !== from) {
      const block = this.host.temp();
      this.host.emit(`${block} = load ptr, ptr ${v}`);
      return this.lend(block, of, to);
    }
    // What a `Ref<T> | null` found to hold a reference points at is lent from where it lives.
    const held = this.refTo(this.host.tables.typing.optionRef(from) ?? "null");
    if (
      held !== undefined &&
      this.refTo(to) === undefined &&
      !this.isUnion(to)
    ) {
      let at = v;
      if (nullPointerMember(this.host.tables.typing, from) === undefined) {
        at = this.host.temp();
        this.host.emit(
          `${at} = getelementptr ${this.ll(from)}, ptr ${v}, i32 0, i32 1`,
        );
      }
      const place = this.host.temp();
      this.host.emit(`${place} = load ptr, ptr ${at}`);
      return this.lend(place, held, to);
    }
    // An unknown narrowed to a number may hold another kind of number, converted on its way out.
    if (
      this.within(to, from) &&
      (to !== "f64" || !this.host.tables.typing.isUnknown(from)) &&
      this.convertsInto(from, to)
    )
      return this.lendNumber(v, from as UnionType, to as Numeric);
    if (this.isUnion(from) && this.lendsPayload(from as UnionType, to)) {
      let at = v;
      if (nullPointerMember(this.host.tables.typing, from) === undefined) {
        at = this.host.temp();
        this.host.emit(
          `${at} = getelementptr ${this.ll(from)}, ptr ${v}, i32 0, i32 1`,
        );
      }
      if (this.boxHolding(from as UnionType, to) === undefined) return at;
      const block = this.host.temp();
      this.host.emit(`${block} = load ptr, ptr ${at}`);
      return block;
    }
    // A member holding its union in a block lends what a check found there from the block.
    if (this.isUnion(from)) {
      for (const m of this.membersOf(from as UnionType)) {
        const within = this.blockOf(m);
        if (within === undefined || !this.isUnion(within)) continue;
        if (!this.lendsPayload(within as UnionType, to)) continue;
        let at = v;
        if (nullPointerMember(this.host.tables.typing, from) === undefined) {
          at = this.host.temp();
          this.host.emit(
            `${at} = getelementptr ${this.ll(from)}, ptr ${v}, i32 0, i32 1`,
          );
        }
        const block = this.host.temp();
        this.host.emit(`${block} = load ptr, ptr ${at}`);
        return this.lend(block, within, to);
      }
    }
    const split = this.host.tables.typing.splits(from);
    if (split && pointsAt(this.host.tables.typing, from, to)) return v;
    const slot = this.host.lentSlot(to);
    // A member the union `to` keeps behind a pointer is lent as that pointer, to where it is.
    const box =
      this.isUnion(to) && !this.isUnion(from)
        ? (this.boxHolding(to as UnionType, from) ??
          (split ? this.boxStarting(to as UnionType, from) : undefined))
        : undefined;
    let made: string;
    if (box !== undefined) made = this.convert(v, box, to);
    else {
      // Lent as a type that holds none of what can't be copied, it is only read.
      if (
        this.host.tables.typing.splits(to) ||
        (split && this.host.tables.typing.changesApart(to))
      )
        this.host.refusesCopy(from, to);
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.ll(from)}, ptr ${v}`);
      made = this.host.lentCopy(loaded, from, to, slot);
    }
    this.host.emit(`store ${this.ll(to)} ${made}, ptr ${slot}`);
    return slot;
  }

  // The member of a union kept behind a pointer that `from` starts with.
  boxStarting(this: Mut<this>, union: UnionType, from: Type): Type | undefined {
    for (const m of this.membersOf(union)) {
      const held = this.host.tables.typing.unboxed(m);
      if (held !== m && pointsAt(this.host.tables.typing, from, held)) return m;
    }
    return undefined;
  }

  // A pointer to the `to` a union holds, or to one made from a number it holds of another kind.
  private lendNumber(
    this: Mut<this>,
    v: string,
    from: UnionType,
    to: Numeric,
  ): string {
    const ll = this.ll(from);
    const held = this.host.temp();
    this.host.emit(`${held} = load ${ll}, ptr ${v}`);
    const made = this.numberFrom(held, from, to);
    const slot = this.host.lentSlot(to);
    this.host.emit(`store ${this.ll(to)} ${made}, ptr ${slot}`);
    const own = this.holds(held, from, [to]);
    const [at, out] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${at} = getelementptr ${ll}, ptr ${v}, i32 0, i32 1`);
    this.host.emit(`${out} = select i1 ${own}, ptr ${at}, ptr ${slot}`);
    return out;
  }

  // Whether a union's payload is already a `to`: it holds `to`, or an object laid out alike,
  // and isn't an unknown holding another member that gives one.
  lendsPayload(this: Mut<this>, from: UnionType, to: Type): boolean {
    const typing: Ref<Typing> = this.host.tables.typing;
    const members = this.membersOf(from).map((m) => typing.unboxed(m));
    const unknown = typing.isUnknown(from);
    let holds = false;
    for (const m of members) {
      if (
        m === to ||
        (unknown && typing.isSubclass(m, to)) ||
        (this.kindOf(m) === "object" &&
          this.alike(m, to, new Map<string, boolean>()))
      ) {
        holds = true;
        break;
      }
    }
    if (!holds) return false;
    if (!unknown) return true;
    if (isNumeric(to))
      return !members.some((m) => m !== to && isNumeric(typing.plainOf(m)));
    // An instance starts with the class it extends.
    for (const m of members)
      if (
        m !== to &&
        !this.host.tables.typing.isSubclass(m, to) &&
        this.host.tables.typing.unknownGives(m, to)
      )
        return false;
    return true;
  }

  // `v`, an `of`, as an Option holding it where `got` is true, or where it is false with `unless`,
  // and empty elsewhere. A value the Option keeps in a block is put in one only where it is there.
  optionWhere(
    this: Mut<this>,
    got: string,
    v: string,
    of: Type,
    option: Type,
    unless = false,
  ): string {
    // A type parameter standing for `void` leaves an Option nothing to tell apart.
    if (option === "null") return "zeroinitializer";
    const none = this.convert("zeroinitializer", "null", option);
    const result = this.host.temp();
    const ll = this.ll(option);
    if (this.boxHolding(option as UnionType, of) === undefined) {
      const some = this.convert(v, of, option);
      const [first, second] = unless ? [none, some] : [some, none];
      this.host.emit(
        `${result} = select i1 ${got}, ${ll} ${first}, ${ll} ${second}`,
      );
      return result;
    }
    const [there, end] = [this.host.label(), this.host.label()];
    const before = this.host.block;
    const [yes, no] = unless ? [end, there] : [there, end];
    this.host.emit(`br i1 ${got}, label %${yes}, label %${no}`);
    this.host.startBlock(there);
    const some = this.convert(v, of, option);
    const after = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    this.host.emit(
      `${result} = phi ${ll} [ ${none}, %${before} ], [ ${some}, %${after} ]`,
    );
    return result;
  }

  // The pointer a union holds its member `to` as, when that member is kept behind one.
  boxHolding(from: UnionType, to: Type): Type | undefined {
    const typing: Ref<Typing> = this.host.tables.typing;
    const members = this.membersOf(from);
    const boxes = members.filter((m) => typing.unboxed(m) !== m);
    return (
      boxes.find((m) => typing.unboxed(m) === to) ??
      boxes.find((m) =>
        this.alike(typing.unboxed(m), to, new Map<string, boolean>()),
      )
    );
  }

  // The pointer an Option read by a link of an optional chain holds what a place keeps as: where
  // it is, as a copy would change apart from it. Undefined where a copy is read.
  linkedAs(type: Type, option: Type): Type | undefined {
    return this.isUnion(option) && this.host.tables.typing.splits(type)
      ? this.boxHolding(option as UnionType, type)
      : undefined;
  }

  // `v`, read from a place that still holds it, as a `to`. The blocks unions in it keep members
  // behind pointers in are in the frame, as nothing frees them.
  readAs(this: Mut<this>, v: string, from: Type, to: Type): string {
    const splits = this.host.tables.typing.splits(from);
    if (!splits) return this.convert(v, from, to);
    this.host.reading = true;
    let read = "";
    const into: Type[] = this.isUnion(to)
      ? this.host.tables.typing.membersFor(from, to as UnionType)
      : [];
    const held =
      into.length === 1 ? this.host.tables.typing.unboxed(into[0]!) : undefined;
    if (held !== undefined && held !== into[0]!) {
      let block: string;
      if (this.host.keeping !== undefined) {
        const kept = this.host.keptBlock(held);
        if (kept !== undefined) block = kept;
        else {
          this.host.unkept();
          block = this.host.alloca(this.ll(held));
        }
      } else block = this.host.alloca(this.ll(held));
      const inner = this.host.lentConvert(v, from, held);
      this.host.emit(`store ${this.ll(held)} ${inner}, ptr ${block}`);
      read = this.convert(block, into[0]!, to);
    } else read = this.host.lentConvert(v, from, to);
    this.host.reading = false;
    return read;
  }

  // Whether two types are laid out alike: a union holding itself keeps its own records for
  // codegen, while a type narrowed to one of its members was lowered to fresh ones of the same
  // shape. A pair met again inside itself is taken as alike, and each pair is decided once.
  alike(a: Type, b: Type, seen: Mut<Map<string, boolean>>): boolean {
    if (a === b) return true;
    if (typeof a === "string" || typeof b === "string") return false;
    const ak = this.kindOf(a);
    if (ak !== this.kindOf(b)) return false;
    const pair = `${idOf(a)},${idOf(b)}`;
    const known = seen.get(pair);
    if (known !== undefined) return known;
    seen.set(pair, true);
    let same = false;
    if (ak === "recursive")
      same = this.alike(this.blockOf(a)!, this.blockOf(b)!, seen);
    else if (ak === "array")
      same = this.alike(
        this.host.tables.typing.rec(a as ArrayType).element,
        this.host.tables.typing.rec(b as ArrayType).element,
        seen,
      );
    else if (ak === "union") {
      const xs = this.membersOf(a);
      const ys = this.membersOf(b);
      same = xs.length === ys.length;
      for (let i: usize = 0; same && i < xs.length; i++)
        same = this.alike(xs[i]!, ys[i]!, seen);
    } else if (
      ak === "object" &&
      this.host.tables.typing.rec(a as ObjectType).tuple ===
        this.host.tables.typing.rec(b as ObjectType).tuple
    ) {
      const xs = this.fieldsOf(a as ObjectType);
      const ys = this.fieldsOf(b as ObjectType);
      same = xs.length === ys.length;
      for (let i: usize = 0; same && i < xs.length; i++)
        same =
          xs[i]![0] === ys[i]![0] && this.alike(xs[i]![1], ys[i]![1], seen);
    }
    seen.set(pair, same);
    return same;
  }

  // Whether a place holding an `a` is one holding a `b`: they lower to one type, or to records of
  // one shape.
  laidAlike(this: Mut<this>, a: Type, b: Type): boolean {
    const typing: Mut<Typing> = this.host.tables.typing;
    return (
      a === b ||
      typing.lower(a) === typing.lower(b) ||
      this.alike(a, b, new Map<string, boolean>())
    );
  }

  // Whether an optional field's value `v` is there. One whose type is `null` never is.
  present(this: Mut<this>, v: string, type: Type): string {
    const held = this.host.tables.typing.lower(type);
    if (held === "null") return "false";
    const option = held as UnionType;
    const some = this.membersOf(option).filter((m) => m !== "null");
    return this.holds(v, option, some);
  }

  // Sets the tag of the member `from` goes into, and stores its value as the payload.
  inject(this: Mut<this>, v: string, from: Type, to: UnionType): string {
    const found = this.host.tables.typing.membersFor(from, to);
    // A brand beside literals of its base is held as that base, so a check that found one of them
    // is read by its value.
    let literals: Type[] = [];
    if (found.length === 0) literals = this.valuedIn(from, to);
    // A number the union has another kind for goes in as that kind, or as a literal beside it where
    // the kind has no such number.
    if (found.length === 0) {
      const number = this.host.tables.typing.numberInto(from, to);
      if (number !== undefined) {
        const turned = this.convert(v, from, number);
        const made = this.inject(turned, number, to);
        if (literals.length === 0) return made;
        const exact = this.exactly(v, from, number);
        const literal = this.asLiteral(v, from, literals, to);
        const either = this.host.temp();
        const ll = this.ll(to);
        this.host.emit(
          `${either} = select i1 ${exact}, ${ll} ${made}, ${ll} ${literal}`,
        );
        return either;
      }
    }
    if (literals.length > 0) return this.asLiteral(v, from, literals, to);
    assert(
      found.length > 0,
      `internal error: '${this.host.tables.typing.show(from)}' has no member in '${this.host.tables.typing.show(to)}' to go into`,
    );
    const member = found[0]!;
    const value = this.convert(v, from, member);
    if (nullPointerMember(this.host.tables.typing, to) !== undefined)
      return member === "null" ? "null" : value;
    const tag = this.membersOf(to).indexOf(member);
    // A member with no payload is a constant: its tag, then zero words.
    let result = `{ i32 ${tag}, [${words(this.host.tables.typing, to)} x i64] zeroinitializer }`;
    if (this.kindOf(member) === "literal" || this.ll(member) === "{}")
      return result;
    const leaves = this.leaves(member);
    if (this.split(leaves)) {
      // Each payload word is the parts that sit in it, shifted to their offsets and joined.
      let i: usize = 0;
      while (i < leaves.length) {
        const word = leaves[i]!.at / 8;
        let joined = "";
        for (; i < leaves.length && leaves[i]!.at / 8 === word; i++) {
          const leaf = leaves[i]!.clone();
          let part = value.clone();
          if (leaf.path !== "") {
            part = this.host.temp();
            this.host.emit(
              `${part} = extractvalue ${this.ll(member)} ${value}, ${leaf.path}`,
            );
          }
          let bits = this.toWord(part, leaf.ll);
          if (leaf.at % 8 !== 0) {
            const shifted = this.host.temp();
            this.host.emit(
              `${shifted} = shl i64 ${bits}, ${(leaf.at % 8) * 8}`,
            );
            bits = shifted;
          }
          if (joined === "") joined = bits;
          else {
            const both = this.host.temp();
            this.host.emit(`${both} = or i64 ${joined}, ${bits}`);
            joined = both;
          }
        }
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${this.ll(to)} ${result}, i64 ${joined}, 1, ${word}`,
        );
        result = next;
      }
      return result;
    }
    const slot = this.host.alloca(this.ll(to));
    this.host.emit(`store i32 ${tag}, ptr ${slot}`);
    const at = this.host.temp();
    this.host.emit(
      `${at} = getelementptr ${this.ll(to)}, ptr ${slot}, i32 0, i32 1`,
    );
    // The payload is i64 words, aligned to 8 however wide a member is.
    this.host.emit(`store ${this.ll(member)} ${value}, ptr ${at}, align 8`);
    const loaded = this.host.temp();
    this.host.emit(`${loaded} = load ${this.ll(to)}, ptr ${slot}`);
    return loaded;
  }

  // The payload of a union known to hold a member of type `to`, or a union of some members.
  payload(this: Mut<this>, v: string, from: UnionType, to: Type): string {
    if (this.kindOf(to) === "literal" || this.ll(to) === "{}")
      return "zeroinitializer";
    if (nullPointerMember(this.host.tables.typing, from) !== undefined)
      return v;
    const leaves = this.leaves(to);
    if (this.split(leaves)) return this.readWords(v, from, to, leaves, 0);
    const slot = this.host.alloca(this.ll(from));
    this.host.emit(`store ${this.ll(from)} ${v}, ptr ${slot}`);
    const at = this.host.temp();
    this.host.emit(
      `${at} = getelementptr ${this.ll(from)}, ptr ${slot}, i32 0, i32 1`,
    );
    const result = this.host.temp();
    this.host.emit(`${result} = load ${this.ll(to)}, ptr ${at}, align 8`);
    return result;
  }

  // A `to` whose parts `leaves` sit `at` bytes into the payload of `v`, each read from the word
  // it sits in, as the payload's memory would give it.
  readWords(
    this: Mut<this>,
    v: string,
    from: UnionType,
    to: Type,
    leaves: Ref<Leaf[]>,
    at: usize,
  ): string {
    let result = "undef";
    for (const leaf of leaves) {
      const offset = leaf.at + at;
      let bits = this.host.temp();
      this.host.emit(
        `${bits} = extractvalue ${this.ll(from)} ${v}, 1, ${offset / 8}`,
      );
      if (offset % 8 !== 0) {
        const shifted = this.host.temp();
        this.host.emit(`${shifted} = lshr i64 ${bits}, ${(offset % 8) * 8}`);
        bits = shifted;
      }
      const part = this.fromWord(bits, leaf.ll);
      if (leaf.path === "") return part;
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${this.ll(to)} ${result}, ${leaf.ll} ${part}, ${leaf.path}`,
      );
      result = next;
    }
    return result;
  }

  // A type's scalar parts, found once per type.
  leaves(this: Mut<this>, t: Type): Leaf[] {
    const known = this.host.leaves.get(t);
    if (known !== undefined) return known.clone();
    // Leaves sit at offsets laid out for 64-bit pointers, which wasm32's are not, so there a value
    // always goes into and out of a union through a slot, laid out as LLVM lays it out.
    const found = isWasm(this.host.tables.session.build?.triple ?? "")
      ? [UNSPLIT.clone()]
      : leavesOf(this.host.tables.typing, t);
    this.host.leaves.set(t, found.clone());
    return found;
  }

  // Whether parts go into and out of a union word by word: few enough of them, each a scalar.
  split(leaves: Ref<Leaf[]>): boolean {
    return (
      leaves.length > 0 && leaves.length <= SPLIT_LIMIT && leaves[0]!.ll !== ""
    );
  }

  // A scalar as the bits of a payload word, in its low bits.
  toWord(this: Mut<this>, x: string, ll: string): string {
    if (ll === "i64") return x;
    const out = this.host.temp();
    if (ll === "ptr") this.host.emit(`${out} = ptrtoint ptr ${x} to i64`);
    else if (ll === "double")
      this.host.emit(`${out} = bitcast double ${x} to i64`);
    else if (ll === "float") {
      const raw = this.host.temp();
      this.host.emit(`${raw} = bitcast float ${x} to i32`);
      this.host.emit(`${out} = zext i32 ${raw} to i64`);
    } else this.host.emit(`${out} = zext ${ll} ${x} to i64`);
    return out;
  }

  // A scalar read from the low bits of a payload word.
  fromWord(this: Mut<this>, w: string, ll: string): string {
    if (ll === "i64") return w;
    const out = this.host.temp();
    if (ll === "ptr") this.host.emit(`${out} = inttoptr i64 ${w} to ptr`);
    else if (ll === "double")
      this.host.emit(`${out} = bitcast i64 ${w} to double`);
    else if (ll === "float") {
      const raw = this.host.temp();
      this.host.emit(`${raw} = trunc i64 ${w} to i32`);
      this.host.emit(`${out} = bitcast i32 ${raw} to float`);
    } else this.host.emit(`${out} = trunc i64 ${w} to ${ll}`);
    return out;
  }

  // Whether a reference, or a member that holds itself, which narrowing opened up, gives a member
  // `to` holds through what it points to. One going into an optional reference is lent, not read.
  opened(this: Mut<this>, m: Type, to: UnionType): boolean {
    const lent = this.host.tables.typing.optionRef(to) !== undefined;
    if (lent && this.refTo(m) !== undefined) return true;
    const of = this.heldIn(m);
    if (of === undefined) return false;
    if (this.host.tables.typing.membersFor(m, to).length > 0) return false;
    if (!this.isUnion(of))
      return this.host.tables.typing.membersFor(of, to).length > 0;
    for (const x of this.membersOf(of))
      if (this.host.tables.typing.membersFor(x, to).length > 0) return true;
    return false;
  }

  // Whether narrowing `from` to `to` ruled the member `m` out: `to` holds it neither as itself, nor
  // through what it points to, nor told by its value.
  ruledOut(this: Mut<this>, m: Type, from: UnionType, to: Type): boolean {
    if (this.isUnion(to))
      return (
        this.host.tables.typing.membersFor(m, to as UnionType).length === 0 &&
        !this.opened(m, to as UnionType) &&
        this.valuedIn(m, to).length === 0
      );
    if (this.absent(m, to)) return true;
    if (this.gives(m, to)) return false;
    const others = this.membersOf(from);
    return others.some((x) => this.gives(x, to));
  }

  // Whether a union's member, or one of those it stands for, fits `to`.
  private gives(this: Mut<this>, m: Type, to: Type): boolean {
    const held = this.host.tables.typing.unfold(m);
    const members = this.isUnion(held) ? this.membersOf(held) : [held];
    return members.some((x) =>
      this.host.tables.typing.fits(this.host.tables.typing.unboxed(x), to),
    );
  }

  // Moves a value between unions: each member the source may hold goes into the target's
  // member for it, which may sit at another index. Narrowing to fewer members leaves some
  // that can't be held here, and those get no case.
  retag(this: Mut<this>, v: string, from: UnionType, to: UnionType): string {
    const fromNiche =
      nullPointerMember(this.host.tables.typing, from) !== undefined;
    const toNiche =
      nullPointerMember(this.host.tables.typing, to) !== undefined;
    const members = this.membersOf(from);
    const targets = this.membersOf(to);
    let held: Type[] = [];
    let open: boolean[] = [];
    // A member that goes into the target as itself keeps its payload words: only its tag changes.
    let same: boolean[] = [];
    for (const m of members) {
      const into = this.host.tables.typing.membersFor(m, to);
      const direct = into.length > 0;
      const through = !direct && this.opened(m, to);
      if (
        !direct &&
        !through &&
        this.host.tables.typing.numberInto(m, to) === undefined &&
        this.valuedIn(m, to).length === 0
      ) {
        // Narrowing leaves a member out, but never what a reference points to.
        assert(
          this.refTo(m) === undefined,
          "internal error: a reference is left out of the union it is read as",
        );
        continue;
      }
      held.push(m);
      open.push(through);
      same.push(direct && into[0]! === m);
    }
    assert(
      held.length > 0,
      "internal error: a union is read as one that holds none of its members",
    );
    if (fromNiche && toNiche && same.every((x) => x)) return v;
    const tag = this.unionTag(v, from);
    if (!fromNiche && !toNiche && held.length > 0 && same.every((x) => x)) {
      let memberIndex = new TypeMap<Type, i64>();
      for (let i: usize = 0; i < members.length; i++)
        memberIndex.set(members[i]!, i as i64);
      let targetIndex = new TypeMap<Type, i64>();
      for (let i: usize = 0; i < targets.length; i++)
        targetIndex.set(targets[i]!, i as i64);
      let kept = true;
      for (const m of held)
        if (targetIndex.get(m)! !== memberIndex.get(m)!) kept = false;
      let moved = tag;
      if (!kept) {
        const steps = held.map(
          (m) => targetIndex.get(m)! - memberIndex.get(m)!,
        );
        // Members keep their order, so most tags change by one step, taken without a branch.
        let counts = new Map<i64, usize>();
        let step: i64 = steps[0]!;
        let most: usize = 0;
        for (const s of steps) {
          const n = (counts.get(s) ?? 0) + 1;
          counts.set(s, n);
          if (n > most) {
            most = n;
            step = s;
          }
        }
        const others = held.filter((_, i) => steps[i as usize]! !== step);
        const stepped = this.host.temp();
        this.host.emit(`${stepped} = add i32 ${tag}, ${step}`);
        moved = stepped;
        if (others.length > 0) {
          const cases = others.map(() => this.host.label());
          const end = this.host.label();
          this.host.emit(
            `switch i32 ${tag}, label %${end} [ ${others.map((m, i) => `i32 ${memberIndex.get(m)!}, label %${cases[i as usize]}`).join(" ")} ]`,
          );
          let incoming = [`[ ${stepped}, %${this.host.block} ]`];
          for (let i: usize = 0; i < others.length; i++) {
            this.host.startBlock(cases[i]!);
            incoming.push(
              `[ ${targetIndex.get(others[i]!)!}, %${this.host.block} ]`,
            );
            this.host.emit(`br label %${end}`);
          }
          this.host.startBlock(end);
          moved = this.host.temp();
          this.host.emit(`${moved} = phi i32 ${incoming.join(", ")}`);
        }
      }
      return this.reworded(v, from, to, moved);
    }
    let cases: string[] = [];
    for (let i: usize = 0; i < held.length; i++) cases.push(this.host.label());
    const end = this.host.label();
    this.host.emit(
      `switch i32 ${tag}, label %${end} [ ${held.map((m, i) => `i32 ${members.indexOf(m)}, label %${cases[i as usize]}`).join(" ")} ]`,
    );
    let incoming = [`[ undef, %${this.host.block} ]`];
    for (let i: usize = 0; i < held.length; i++) {
      const member = held[i]!;
      this.host.startBlock(cases[i]!);
      let made: string;
      if (same[i]! && !fromNiche && !toNiche)
        made = this.reworded(v, from, to, `${targets.indexOf(member)}`);
      else {
        const part = this.payload(v, from, member);
        const lent = this.host.tables.typing.optionRef(to);
        if (!open[i]!) made = this.inject(part, member, to);
        else if (lent === undefined) made = this.convert(part, member, to);
        else {
          const pointer = this.convert(part, member, lent);
          made = this.inject(pointer, lent, to);
        }
      }
      incoming.push(`[ ${made}, %${this.host.block} ]`);
      this.host.emit(`br label %${end}`);
    }
    this.host.startBlock(end);
    const out = this.host.temp();
    this.host.emit(`${out} = phi ${this.ll(to)} ${incoming.join(", ")}`);
    return out;
  }

  // `x`, held as `m` and found by a check to be one of `literals`, as that one in `to`.
  private asLiteral(
    this: Mut<this>,
    x: string,
    m: Type,
    literals: Ref<Type[]>,
    to: Type,
  ): string {
    let made = this.convert("zeroinitializer", literals[0]!, to);
    for (const l of literals.slice(1)) {
      const is = this.isLiteral(x, m, l);
      const into = this.convert("zeroinitializer", l, to);
      const next = this.host.temp();
      this.host.emit(
        `${next} = select i1 ${is}, ${this.ll(to)} ${into}, ${this.ll(to)} ${made}`,
      );
      made = next;
    }
    return made;
  }

  // A `to` holding the payload words of `v` under the tag `tag`: all of them when the two unions
  // have as many, else as many as the smaller has, the rest zero.
  reworded(
    this: Mut<this>,
    v: string,
    from: UnionType,
    to: UnionType,
    tag: string,
  ): string {
    const n = words(this.host.tables.typing, from);
    const m = words(this.host.tables.typing, to);
    let result = `{ i32 0, [${m} x i64] zeroinitializer }`;
    if (n === m && n > 0) {
      const all = this.host.temp();
      this.host.emit(`${all} = extractvalue ${this.ll(from)} ${v}, 1`);
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${this.ll(to)} ${result}, [${n} x i64] ${all}, 1`,
      );
      result = next;
    } else {
      for (let k: usize = 0; k < (n < m ? n : m); k++) {
        const word = this.host.temp();
        this.host.emit(`${word} = extractvalue ${this.ll(from)} ${v}, 1, ${k}`);
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${this.ll(to)} ${result}, i64 ${word}, 1, ${k}`,
        );
        result = next;
      }
    }
    const out = this.host.temp();
    this.host.emit(
      `${out} = insertvalue ${this.ll(to)} ${result}, i32 ${tag}, 0`,
    );
    return out;
  }
}
