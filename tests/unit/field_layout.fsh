// Size-and-alignment field layout for Fish objects and classes:
// minimizes internal padding while preserving declaration/name order for checking,
// destructuring, printing, and JSON, exempting @c / @align / ABI-pinned structs,
// and preserving --layout-seed randomization when explicitly requested.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { partsOf } from "../../src/places.fsh";
import {
  boxMembers,
  byteSize,
  placedParts,
  sizeOf,
  unboxMembers,
} from "../../src/sizes.fsh";
import { hostTarget } from "../../src/target.fsh";
import {
  Typing,
  type ClassType,
  type Field,
  type ObjectType,
} from "../../src/typing.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-field-layout-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(
        cachedSession(),
        program,
        out,
        false,
        "unwind",
        [],
        hostTarget(),
        true,
      ))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    assert(
      ran.status === 0,
      `${name} exited ${ran.status ?? -1}:\nstdout: ${text(ran.stdout)}\nstderr: ${text(ran.stderr)}`,
    );
    same(text(ran.stdout).trim(), expected, `${name} stdout`);
    same(text(ran.stderr).trim(), "", `${name} stderr (leak check)`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch {}
    }
  }
}

test("object field packing shrinks { u8, i64, u8, i64 } from 32B to 24B and { u8, u32, u8, u16 } from 12B to 8B", () => {
  let typing = new Typing();

  const obj64 = typing.objectType([
    { name: "a", type: "u8" },
    { name: "b", type: "i64" },
    { name: "c", type: "u8" },
    { name: "d", type: "i64" },
  ]);
  const stored64 = typing.storedFields(obj64).map((f) => f.name);
  same(stored64.join(","), "b,d,a,c", "64-bit packed order");
  const [sz64, al64] = sizeOf(typing, obj64);
  assert(sz64 === 24 && al64 === 8, `expected 24/8, got ${sz64}/${al64}`);
  const placed64 = placedParts(typing, obj64);
  same(
    placed64.map((p) => `${p.name}@${p.offset}`).join(","),
    "b@0,d@8,a@16,c@17",
    "64-bit offsets",
  );

  const obj32 = typing.objectType([
    { name: "a", type: "u8" },
    { name: "b", type: "u32" },
    { name: "c", type: "u8" },
    { name: "d", type: "u16" },
  ]);
  const stored32 = typing.storedFields(obj32).map((f) => f.name);
  same(stored32.join(","), "b,d,a,c", "32-bit packed order");
  const [sz32, al32] = sizeOf(typing, obj32);
  assert(sz32 === 8 && al32 === 4, `expected 8/4, got ${sz32}/${al32}`);
  const placed32 = placedParts(typing, obj32);
  same(
    placed32.map((p) => `${p.name}@${p.offset}`).join(","),
    "b@0,d@4,a@6,c@7",
    "32-bit offsets",
  );
});

test("tiebreaking sorts by descending alignment, then descending size, then original index", () => {
  let typing = new Typing();
  const arr = typing.arrayType("i64");
  const cls = typing.classType("Mixed");
  let rec = typing.rec(cls);
  rec.fields = [
    { name: "flag", type: "u8" },
    { name: "second64", type: "i64" },
    { name: "items", type: arr },
    { name: "first64", type: "i64" },
    { name: "tag", type: "boolean" },
  ];
  typing.setRec(cls, rec);

  // align 8: items (24B) > second64 (8B, idx 1) > first64 (8B, idx 3)
  // align 1: flag (1B, idx 0) > tag (1B, idx 4)
  const stored = typing.storedFields(cls).map((f) => f.name);
  same(
    stored.join(","),
    "items,second64,first64,flag,tag",
    "size and index tiebreak",
  );
  assert(byteSize(typing, cls) === 48, `size ${byteSize(typing, cls)}`);

  // fieldSlot, fieldPath, and places.partsOf all agree with storedFields.
  const logical = typing.fieldsOf(cls);
  const parts = partsOf(typing, cls);
  for (let i: usize = 0; i < logical.length; i++) {
    const slot = typing.fieldSlot(cls, i);
    same(stored[slot]!, logical[i]!.name, `slot ${slot}`);
    const path = typing.fieldPath(cls, logical[i]!.name);
    assert(path.length === 1 && path[0] === slot, `path ${path.join(",")}`);
    assert(parts[i]![1] === slot, `partsOf slot ${parts[i]![1]} !== ${slot}`);
  }
});

test("@c classes, @c unions, and @align classes keep declaration order", () => {
  let typing = new Typing();

  const cstruct = typing.classType("CPadded");
  let crec = typing.rec(cstruct);
  crec.c = true;
  crec.fields = [
    { name: "a", type: "u8" },
    { name: "b", type: "i64" },
    { name: "c", type: "u8" },
    { name: "d", type: "i64" },
  ];
  typing.setRec(cstruct, crec);

  same(
    typing
      .storedFields(cstruct)
      .map((f) => f.name)
      .join(","),
    "a,b,c,d",
    "@c order preserved",
  );
  assert(byteSize(typing, cstruct) === 32, `@c size ${byteSize(typing, cstruct)}`);

  const aligned = typing.classType("OverAligned");
  let arec = typing.rec(aligned);
  arec.align = 16;
  arec.fields = [
    { name: "a", type: "u8" },
    { name: "b", type: "i64" },
  ];
  typing.setRec(aligned, arec);
  same(
    typing
      .storedFields(aligned)
      .map((f) => f.name)
      .join(","),
    "a,b",
    "@align class order preserved",
  );
});

test("layoutSeed overrides optimal order when explicitly set", () => {
  const fields: Field[] = [
    { name: "a", type: "u8" },
    { name: "b", type: "i64" },
    { name: "c", type: "u8" },
    { name: "d", type: "i64" },
  ];
  let optimal = new Typing();
  const oOpt = optimal.objectType(fields.clone());
  const optOrder = optimal
    .storedFields(oOpt)
    .map((f) => f.name)
    .join(",");
  same(optOrder, "b,d,a,c", "default optimal order");

  let differsFromOptimal = false;
  for (let seed: u64 = 1 as u64; seed <= (10 as u64); seed++) {
    let seeded = new Typing();
    seeded.layoutSeed = seed;
    const oSeed = seeded.objectType(fields.clone());
    const seedOrder = seeded
      .storedFields(oSeed)
      .map((f) => f.name)
      .join(",");
    if (seedOrder !== optOrder) differsFromOptimal = true;
  }
  assert(
    differsFromOptimal,
    "expected layoutSeed to override default optimal field order",
  );
});

test("runtime sizeOf, field access, mutation, printing, JSON, drop glue, and @c exemption", () => {
  const src = `
type Padded64 = { a: u8; b: i64; c: u8; d: i64 };
type Padded32 = { a: u8; b: u32; c: u8; d: u16 };
type DeclOrder = { z: u8; a: i64; m: u8; b: string };

@derive(Json)
class PackedClass {
  a: u8;
  b: i64;
  c: u8;
  d: i64;
  label: string;
  nums: i64[];
  constructor(a: u8, b: i64, c: u8, d: i64, label: string, nums: i64[]) {
    this.a = a;
    this.b = b;
    this.c = c;
    this.d = d;
    this.label = label;
    this.nums = nums;
  }
}

@c
class CStruct {
  a: u8 = 0;
  b: i64 = 0;
  c: u8 = 0;
  d: i64 = 0;
}

@c
@align(16)
class Aligned16 {
  x: u8 = 1;
  y: u32 = 2;
}

class HolderWithAligned {
  tag: u8 = 9;
  inner: Aligned16 = new Aligned16();
}

function main() {
  console.log(sizeOf<Padded64>(), alignOf<Padded64>());
  console.log(sizeOf<Padded32>(), alignOf<Padded32>());
  console.log(sizeOf<PackedClass>(), alignOf<PackedClass>());
  console.log(sizeOf<CStruct>(), alignOf<CStruct>());

  let p64: Padded64 = { a: 1 as u8, b: 1000, c: 2 as u8, d: 2000 };
  p64.a = 7 as u8;
  p64.d = 9999;
  const { a, b, c, d } = p64;
  console.log(a, b, c, d);
  console.log(p64);

  let p32: Padded32 = { a: 3 as u8, b: 400 as u32, c: 5 as u8, d: 600 as u16 };
  p32.c = 8 as u8;
  p32.b = 777 as u32;
  console.log(p32.a, p32.b, p32.c, p32.d);

  const decl: DeclOrder = { z: 1 as u8, a: 2, m: 3 as u8, b: "hi" };
  console.log(JSON.stringify(decl));

  let cls = new PackedClass(10 as u8, 200, 30 as u8, 400, "fish", [1, 2, 3]);
  cls.c = 33 as u8;
  cls.nums.push(4);
  console.log(cls.a, cls.b, cls.c, cls.d, cls.label, cls.nums.length);
  console.log(cls);
  console.log(JSON.stringify(cls));

  let cs = new CStruct();
  cs.a = 11 as u8;
  cs.b = 22;
  cs.c = 33 as u8;
  cs.d = 44;
  console.log(cs.a, cs.b, cs.c, cs.d);

  let h = new HolderWithAligned();
  h.tag = 42 as u8;
  h.inner.y = 88 as u32;
  console.log(h.tag, h.inner.x, h.inner.y);
}
`;
  runs(
    "runtime",
    src,
    [
      "24 8",
      "8 4",
      "56 8",
      "32 8",
      "7 1000 2 9999",
      "{ a: 7, b: 1000, c: 2, d: 9999 }",
      "3 777 8 600",
      '{"z":1,"a":2,"m":3,"b":"hi"}',
      "10 200 33 400 fish 4",
      "PackedClass {",
      "  a: 10,",
      "  b: 200,",
      "  c: 33,",
      "  d: 400,",
      "  label: 'fish',",
      "  nums: [ 1, 2, 3, 4 ]",
      "}",
      '{"a":10,"b":200,"c":33,"d":400,"label":"fish","nums":[1,2,3,4]}',
      "11 22 33 44",
      "42 1 88",
    ].join("\n"),
  );
});

test("forward-referenced class transitioning from padded to unpadded clears stale fieldSlots", () => {
  const src = `
@c
@align(16)
class Aligned16 {
  x: u64 = 1;
  y: u64 = 2;
}

class Holder {
  tag: u8 = 7;
  fwd: Forward15 = new Forward15();
  aligned: Aligned16 = new Aligned16();
}

class Forward15 {
  data: FixedArray<u8, 15> = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
}

function main() {
  let h = new Holder();
  h.tag = 99 as u8;
  h.fwd.data[0] = 42 as u8;
  h.fwd.data[14] = 77 as u8;
  h.aligned.x = 1234;
  h.aligned.y = 5678;
  console.log(sizeOf<Holder>(), alignOf<Holder>());
  console.log(h.tag, h.fwd.data[0], h.fwd.data[14], h.aligned.x, h.aligned.y);
}
`;
  runs("forward-ref", src, ["32 16", "99 42 77 1234 5678"].join("\n"));
});

test("recursive large object union keeps identical storedFields before and after boxMembers", () => {
  let typing = new Typing();
  const recSlot = typing.recursiveType("BigNode", []);
  const bigObj: ObjectType = typing.objectType([
    { name: "a", type: "i64" },
    { name: "b", type: "i64" },
    { name: "c", type: "i64" },
    { name: "d", type: "i64" },
    { name: "e", type: "i64" },
    { name: "f", type: "i64" },
    { name: "g", type: "i64" },
    { name: "label", type: "string" },
    { name: "next", type: recSlot },
  ]);
  const union = typing.unionType([bigObj, "null"]);
  let recRec = typing.rec(recSlot);
  recRec.of = union;
  typing.setRec(recSlot, recRec);

  const arr = typing.arrayType("i64");
  const outer = typing.objectType([
    { name: "tag", type: "u8" },
    { name: "node", type: union },
    { name: "small", type: arr },
  ]);

  const before = typing
    .storedFields(outer)
    .map((f) => f.name)
    .join(",");
  boxMembers(typing);
  const after = typing
    .storedFields(outer)
    .map((f) => f.name)
    .join(",");
  unboxMembers(typing);

  same(before, "small,node,tag", "pre-boxMembers order");
  same(after, before, "post-boxMembers order must match pre-boxMembers");
});
