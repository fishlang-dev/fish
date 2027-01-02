import {
  Typing,
  type ClassType,
  type Field,
  type ObjectType,
} from "../../src/typing.fsh";
import {
  byteSize,
  placedParts,
  sizeOf,
  type Placed,
} from "../../src/sizes.fsh";
import { partsOf } from "../../src/places.fsh";

test("fieldSlot and fieldPath agree for objects", () => {
  let typing = new Typing();
  const obj = typing.objectType([
    { name: "z", type: "i64" },
    { name: "a", type: "string" },
    { name: "m", type: "boolean" },
  ]);
  const logical = typing.fieldsOf(obj);
  const stored = typing.storedFields(obj);
  assert(stored.length === 3, `expected 3 fields, got ${stored.length}`);
  assert(stored[0]!.name === "a", stored[0]!.name);
  assert(stored[1]!.name === "z", stored[1]!.name);
  assert(stored[2]!.name === "m", stored[2]!.name);
  for (let i: usize = 0; i < logical.length; i++) {
    const slot = typing.fieldSlot(obj, i);
    const path = typing.fieldPath(obj, logical[i]!.name);
    assert(
      stored[slot]!.name === logical[i]!.name,
      `slot ${slot} holds ${stored[slot]!.name}, expected ${logical[i]!.name}`,
    );
    assert(
      path.length === 1 && path[0] === slot,
      `path ${path.join(",")} !== ${slot}`,
    );
  }
});

test("fieldSlot and fieldPath account for embedded base classes", () => {
  let typing = new Typing();
  const root = typing.classType("Root");
  let rootRec = typing.rec(root);
  rootRec.fields = [
    { name: "id", type: "i64" },
    { name: "tag", type: "u8" },
  ];
  typing.setRec(root, rootRec);

  const child = typing.classType("Child");
  let childRec = typing.rec(child);
  childRec.base = root;
  childRec.fields = [
    { name: "x", type: "f64" },
    { name: "y", type: "f64" },
  ];
  typing.setRec(child, childRec);

  const grand = typing.classType("Grand");
  let grandRec = typing.rec(grand);
  grandRec.base = child;
  grandRec.fields = [{ name: "z", type: "i32" }];
  typing.setRec(grand, grandRec);

  assert(typing.fieldSlot(root, 0) === 0, "root.id");
  assert(typing.fieldSlot(root, 1) === 1, "root.tag");
  assert(typing.fieldSlot(child, 0) === 1, "child.x");
  assert(typing.fieldSlot(child, 1) === 2, "child.y");
  assert(typing.fieldSlot(grand, 0) === 1, "grand.z");

  assert(typing.fieldPath(child, "x").join(",") === "1", "child.x path");
  assert(typing.fieldPath(child, "id").join(",") === "0,0", "child.id path");
  assert(typing.fieldPath(child, "tag").join(",") === "0,1", "child.tag path");
  assert(typing.fieldPath(grand, "z").join(",") === "1", "grand.z path");
  assert(typing.fieldPath(grand, "y").join(",") === "0,2", "grand.y path");
  assert(
    typing.fieldPath(grand as ClassType, "tag").join(",") === "0,0,1",
    "grand.tag path",
  );
});

test("fieldSlot and fieldPath work for closures, variants, and tuples", () => {
  let typing = new Typing();
  const closure = typing.closureType(
    ["x"],
    ["i64"],
    "i64",
    [
      { name: "a", type: "i64" },
      { name: "b", type: "string" },
    ],
    undefined,
    true,
  );
  assert(typing.storedFields(closure).length === 2, "closure storedFields");
  assert(typing.fieldSlot(closure, 0) === 0, "closure capture 0");
  assert(typing.fieldSlot(closure, 1) === 1, "closure capture 1");
  assert(typing.fieldPath(closure, "a").join(",") === "0", "closure.a");
  assert(typing.fieldPath(closure, "b").join(",") === "1", "closure.b");

  const variant = typing.variantType(
    "Shape",
    1,
    "Rect",
    [],
    ["f64", "f64", "u8"],
    0,
  );
  assert(typing.storedFields(variant).length === 3, "variant storedFields");
  for (let i: usize = 0; i < 3; i++) {
    assert(typing.fieldSlot(variant, i) === i, `variant slot ${i}`);
    assert(
      typing.fieldPath(variant, String(i)).join(",") === `${i}`,
      `variant path ${i}`,
    );
  }

  const tuple = typing.tupleType(["string", "i64", "boolean"]);
  const tupleFields = typing.storedFields(tuple);
  assert(tupleFields.length === 3, "tuple storedFields");
  for (let i: usize = 0; i < tupleFields.length; i++) {
    const slot = typing.fieldSlot(tuple, i);
    const path = typing.fieldPath(tuple, tupleFields[i]!.name);
    assert(slot === i, `tuple slot ${slot} !== ${i}`);
    assert(
      path.length === 1 && path[0] === slot,
      `tuple path ${path.join(",")} !== ${slot}`,
    );
  }
});

test("layoutSeed deterministically permutes object fields and varies by seed", () => {
  const fields: Field[] = [
    { name: "alpha", type: "u8" },
    { name: "beta", type: "i64" },
    { name: "gamma", type: "u16" },
    { name: "delta", type: "string" },
    { name: "epsilon", type: "boolean" },
  ];

  // Same seed produces the exact same order across separate Typing instances.
  let t1 = new Typing();
  t1.layoutSeed = 42 as u64;
  const o1 = t1.objectType(fields.clone());

  let t2 = new Typing();
  t2.layoutSeed = 42 as u64;
  let reversed = fields.clone();
  reversed.reverse();
  const o2 = t2.objectType(reversed);

  const s1 = t1.storedFields(o1).map((f) => f.name);
  const s2 = t2.storedFields(o2).map((f) => f.name);
  assert(s1.join(",") === s2.join(","), `determinism: ${s1} vs ${s2}`);

  // Different seeds produce distinct orders and at least one differs from canonical name order.
  const canonical = "alpha,beta,delta,epsilon,gamma";
  let seen = new Set<string>();
  let nonCanonical = false;
  for (let seed: u64 = 1 as u64; seed <= (8 as u64); seed++) {
    let t = new Typing();
    t.layoutSeed = seed;
    const o = t.objectType(fields.clone());
    const names = t.storedFields(o).map((f) => f.name);
    const key = names.join(",");
    seen.add(key);
    if (key !== canonical) nonCanonical = true;
    // Must be a permutation of all 5 fields.
    assert(names.length === 5, `expected 5 fields, got ${names.length}`);
    let sorted = [...names];
    sorted.sort();
    assert(sorted.join(",") === canonical, `not a permutation: ${key}`);
  }
  assert(nonCanonical, "expected at least one seed to differ from name order");
  assert(seen.size > 1, `expected multiple permutations, got ${seen.size}`);
});

test("fieldSlot, fieldPath, and places.partsOf match shuffled storedFields for objects and classes", () => {
  for (let seed: u64 = 1 as u64; seed <= (5 as u64); seed++) {
    let typing = new Typing();
    typing.layoutSeed = seed;

    const obj = typing.objectType([
      { name: "z", type: "u8" },
      { name: "a", type: "i64" },
      { name: "m", type: "u16" },
      { name: "b", type: "string" },
    ]);
    const logical = typing.fieldsOf(obj);
    const stored = typing.storedFields(obj);
    assert(stored.length === logical.length, "object field count");
    for (let i: usize = 0; i < logical.length; i++) {
      const slot = typing.fieldSlot(obj, i);
      assert(
        stored[slot]!.name === logical[i]!.name,
        `seed ${seed}: slot ${slot} holds ${stored[slot]!.name}, expected ${logical[i]!.name}`,
      );
      const path = typing.fieldPath(obj, logical[i]!.name);
      assert(
        path.length === 1 && path[0] === slot,
        `seed ${seed}: path ${path.join(",")} !== ${slot}`,
      );
    }
    const objParts = partsOf(typing, obj);
    assert(objParts.length === logical.length, "places.partsOf length");
    for (let i: usize = 0; i < logical.length; i++) {
      const [pt, pslot] = objParts[i]!;
      assert(pt === logical[i]!.type, "places.partsOf type");
      assert(pslot === typing.fieldSlot(obj, i), "places.partsOf slot");
    }

    // Class hierarchy: base stays at slot 0 while each class's own fields are shuffled in slots 1..n.
    const root = typing.classType("Root");
    let rootRec = typing.rec(root);
    rootRec.fields = [
      { name: "id", type: "i64" },
      { name: "tag", type: "u8" },
      { name: "flags", type: "u16" },
    ];
    typing.setRec(root, rootRec);

    const child = typing.classType("Child");
    let childRec = typing.rec(child);
    childRec.base = root;
    childRec.fields = [
      { name: "x", type: "f64" },
      { name: "y", type: "u8" },
      { name: "z", type: "i32" },
    ];
    typing.setRec(child, childRec);

    const rootLogical = typing.fieldsOf(root);
    const rootStored = typing.storedFields(root);
    for (let i: usize = 0; i < rootLogical.length; i++) {
      const slot = typing.fieldSlot(root, i);
      assert(rootStored[slot]!.name === rootLogical[i]!.name, "root slot");
      const path = typing.fieldPath(root, rootLogical[i]!.name);
      assert(path.length === 1 && path[0] === slot, "root path");
    }

    const childLogical = typing.fieldsOf(child);
    const childStored = typing.storedFields(child);
    for (let i: usize = 0; i < childLogical.length; i++) {
      const slot = typing.fieldSlot(child, i);
      assert(slot >= 1, `child own field slot must be >= 1, got ${slot}`);
      assert(
        childStored[slot - 1]!.name === childLogical[i]!.name,
        "child slot",
      );
      const path = typing.fieldPath(child, childLogical[i]!.name);
      assert(path.length === 1 && path[0] === slot, "child own path");
    }
    for (let i: usize = 0; i < rootLogical.length; i++) {
      const name = rootLogical[i]!.name;
      const rootSlot = typing.fieldSlot(root, i);
      const path = typing.fieldPath(child, name);
      assert(
        path.length === 2 && path[0] === 0 && path[1] === rootSlot,
        `inherited path for ${name}: ${path.join(",")}`,
      );
    }
  }
});

test("@c structs remain strictly exempt from layout shuffling", () => {
  for (let seed: u64 = 1 as u64; seed <= (10 as u64); seed++) {
    let typing = new Typing();
    typing.layoutSeed = seed;
    const cstruct = typing.classType("CPoint");
    let rec = typing.rec(cstruct);
    rec.c = true;
    rec.fields = [
      { name: "a", type: "u8" },
      { name: "b", type: "i64" },
      { name: "c", type: "u8" },
      { name: "d", type: "i32" },
    ];
    typing.setRec(cstruct, rec);

    const stored = typing.storedFields(cstruct);
    assert(
      stored.map((f) => f.name).join(",") === "a,b,c,d",
      `@c struct order changed under seed ${seed}`,
    );
    for (let i: usize = 0; i < stored.length; i++) {
      assert(typing.fieldSlot(cstruct, i) === i, `@c slot ${i}`);
      const path = typing.fieldPath(cstruct, stored[i]!.name);
      assert(path.length === 1 && path[0] === i, `@c path ${i}`);
    }
    const placed = placedParts(typing, cstruct);
    assert(
      placed.map((p) => p.name).join(",") === "a,b,c,d",
      "@c placed names",
    );
    assert(placed[0]!.offset === 0, "@c a offset");
    assert(placed[1]!.offset === 8, "@c b offset");
    assert(placed[2]!.offset === 16, "@c c offset");
    assert(placed[3]!.offset === 20, "@c d offset");
    assert(byteSize(typing, cstruct) === 24, "@c byteSize");
  }
});

test("sizes.fsh offsets and total size follow shuffled storedFields order", () => {
  for (let seed: u64 = 1 as u64; seed <= (6 as u64); seed++) {
    let typing = new Typing();
    typing.layoutSeed = seed;

    const obj: ObjectType = typing.objectType([
      { name: "a", type: "u8" },
      { name: "b", type: "i64" },
      { name: "c", type: "u8" },
      { name: "d", type: "i64" },
      { name: "e", type: "u16" },
    ]);
    const stored = typing.storedFields(obj);
    const placed = placedParts(typing, obj);
    assert(placed.length === stored.length, "placed length matches stored");

    let expectedAt: usize = 0;
    let maxAlign: usize = 1;
    for (let i: usize = 0; i < stored.length; i++) {
      const p: Ref<Placed> = placed[i]!;
      assert(
        p.name === stored[i]!.name,
        `seed ${seed}: placed[${i}] is ${p.name}, expected ${stored[i]!.name}`,
      );
      expectedAt =
        (Math.ceil((expectedAt as f64) / (p.align as f64)) as usize) * p.align;
      assert(
        p.offset === expectedAt,
        `seed ${seed}: ${p.name} offset ${p.offset} !== ${expectedAt}`,
      );
      expectedAt += p.size;
      if (p.align > maxAlign) maxAlign = p.align;
    }
    const expectedTotal =
      (Math.ceil((expectedAt as f64) / (maxAlign as f64)) as usize) * maxAlign;
    const [totalBytes, totalAlign] = sizeOf(typing, obj);
    assert(
      totalBytes === expectedTotal,
      `seed ${seed}: totalBytes ${totalBytes} !== ${expectedTotal}`,
    );
    assert(
      totalAlign === maxAlign,
      `seed ${seed}: totalAlign ${totalAlign} !== ${maxAlign}`,
    );

    // Embedded base class is placed first at offset 0, followed by shuffled own fields.
    const base = typing.classType("Base");
    let baseRec = typing.rec(base);
    baseRec.fields = [
      { name: "k", type: "u8" },
      { name: "v", type: "i64" },
    ];
    typing.setRec(base, baseRec);

    const sub = typing.classType("Sub");
    let subRec = typing.rec(sub);
    subRec.base = base;
    subRec.fields = [
      { name: "p", type: "u8" },
      { name: "q", type: "i32" },
      { name: "r", type: "i64" },
    ];
    typing.setRec(sub, subRec);

    const subPlaced = placedParts(typing, sub);
    const subStored = typing.storedFields(sub);
    assert(
      subPlaced[0]!.name === "(base)" && subPlaced[0]!.offset === 0,
      "base at 0",
    );
    assert(subPlaced.length === subStored.length + 1, "sub placed count");
    for (let i: usize = 0; i < subStored.length; i++) {
      assert(
        subPlaced[i + 1]!.name === subStored[i]!.name,
        `sub placed[${i + 1}] matches stored[${i}]`,
      );
    }
  }
});
