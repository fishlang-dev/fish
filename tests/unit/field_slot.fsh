import { Typing, type ClassType } from "../../src/typing.fsh";

test("fieldSlot and fieldPath agree for objects", () => {
  let typing = new Typing();
  const obj = typing.objectType([
    { name: "z", type: "i64" },
    { name: "a", type: "string" },
    { name: "m", type: "boolean" },
  ]);
  const stored = typing.storedFields(obj);
  assert(stored.length === 3, `expected 3 fields, got ${stored.length}`);
  assert(stored[0]!.name === "a", stored[0]!.name);
  assert(stored[1]!.name === "m", stored[1]!.name);
  assert(stored[2]!.name === "z", stored[2]!.name);
  for (let i: usize = 0; i < stored.length; i++) {
    const slot = typing.fieldSlot(obj, i);
    const path = typing.fieldPath(obj, stored[i]!.name);
    assert(slot === i, `slot ${slot} !== ${i}`);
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
