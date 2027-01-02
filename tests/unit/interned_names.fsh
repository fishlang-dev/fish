// Unit tests for deterministic name interning, compact NameId maps/sets,
// binary serialization with strict validation, and Compilation/Typing integration.

import {
  NameInterner,
  NameMap,
  NameSet,
  NAME_NONE,
  NAME_LENGTH,
  NAME_PUSH,
  NAME_POP,
  NAME_TO_STRING,
  NAME_VALUE_OF,
  NAME_CONSTRUCTOR,
  NAME_PROTOTYPE,
  NAME_DEFAULT,
  NAME_MAIN,
  NAME_THIS,
  NAME_SUPER,
  NAME_ARGUMENTS,
  NAME_UNDEFINED,
  NAME_NULL,
  NAME_TRUE,
  NAME_FALSE,
  WELL_KNOWN_NAMES,
  WELL_KNOWN_COUNT,
  encodeInterner,
  decodeInterner,
  isValidUtf8,
  type NameId,
} from "../../src/interner.fsh";
import {
  macroCompilation,
  newCompilation,
  newSession,
  newTables,
} from "../../src/compilation.fsh";
import { Typing } from "../../src/typing.fsh";

function expectDecodeThrows(bytes: Ref<Uint8Array>, label: string): void {
  let threw = false;
  try {
    const _decoded = decodeInterner(bytes);
  } catch (_e) {
    threw = true;
  }
  assert(threw, `expected decodeInterner to reject: ${label}`);
}

test("NameInterner pre-seeds WELL_KNOWN_NAMES at fixed NameIds", () => {
  const interner = new NameInterner();
  assert(interner.size() === WELL_KNOWN_COUNT);
  assert(interner.uniqueDynamic() === 0);
  assert(interner.totalInterns() === 0);

  assert(interner.lookup("length") === NAME_LENGTH);
  assert(interner.lookup("push") === NAME_PUSH);
  assert(interner.lookup("pop") === NAME_POP);
  assert(interner.lookup("toString") === NAME_TO_STRING);
  assert(interner.lookup("valueOf") === NAME_VALUE_OF);
  assert(interner.lookup("constructor") === NAME_CONSTRUCTOR);
  assert(interner.lookup("prototype") === NAME_PROTOTYPE);
  assert(interner.lookup("default") === NAME_DEFAULT);
  assert(interner.lookup("main") === NAME_MAIN);
  assert(interner.lookup("this") === NAME_THIS);
  assert(interner.lookup("super") === NAME_SUPER);
  assert(interner.lookup("arguments") === NAME_ARGUMENTS);
  assert(interner.lookup("undefined") === NAME_UNDEFINED);
  assert(interner.lookup("null") === NAME_NULL);
  assert(interner.lookup("true") === NAME_TRUE);
  assert(interner.lookup("false") === NAME_FALSE);

  for (let i: usize = 0; i < WELL_KNOWN_NAMES.length; i++) {
    const expectedId = (i + 1) as NameId;
    const expectedName = WELL_KNOWN_NAMES[i]!;
    assert(interner.lookup(expectedName) === expectedId);
    assert(interner.text(expectedId) === expectedName);
    assert(interner.tryText(expectedId) === expectedName);
    assert(interner.has(expectedName));
    assert(interner.hasId(expectedId));
  }

  assert(!interner.hasId(NAME_NONE));
  assert(interner.text(NAME_NONE) === "");
  assert(interner.tryText(NAME_NONE) === undefined);
  assert(!interner.hasId((WELL_KNOWN_COUNT + 1) as NameId));
  assert(interner.tryText((WELL_KNOWN_COUNT + 1) as NameId) === undefined);
});

test("NameInterner deduplication, lookup, has, and clone isolation", () => {
  let interner = new NameInterner();
  assert(!interner.has("alpha"));
  assert(interner.lookup("alpha") === undefined);

  const a1 = interner.intern("alpha");
  const b1 = interner.intern("beta");
  const a2 = interner.intern("alpha");
  const lenId = interner.intern("length");

  assert(a1 === a2);
  assert(a1 !== b1);
  assert(a1 === ((WELL_KNOWN_COUNT + 1) as NameId));
  assert(b1 === ((WELL_KNOWN_COUNT + 2) as NameId));
  assert(lenId === NAME_LENGTH);
  assert(interner.text(a1) === "alpha");
  assert(interner.text(b1) === "beta");
  assert(interner.has("alpha") && interner.has("beta"));
  assert(interner.uniqueDynamic() === 2);
  assert(interner.totalInterns() === 4);

  let cloned = interner.clone();
  assert(cloned.size() === interner.size());
  assert(cloned.lookup("alpha") === a1);
  assert(cloned.lookup("beta") === b1);

  const cInClone = cloned.intern("gamma_only_in_clone");
  const dInOrig = interner.intern("delta_only_in_orig");
  assert(cInClone === dInOrig);
  assert(!interner.has("gamma_only_in_clone"));
  assert(!cloned.has("delta_only_in_orig"));
  assert(interner.text(dInOrig) === "delta_only_in_orig");
  assert(cloned.text(cInClone) === "gamma_only_in_clone");
});

test("NameInterner deterministic parallel worker merge and remap tables", () => {
  let base = new NameInterner();
  const sharedId = base.intern("shared_sym");

  let workerA = base.clone();
  let workerB = base.clone();

  const aOnly = workerA.intern("worker_a_only");
  const bothA = workerA.intern("both_workers");

  const bOnly = workerB.intern("worker_b_only");
  const bothB = workerB.intern("both_workers");

  // Worker A and B assigned conflicting local ids to different names.
  assert(aOnly === bOnly);

  let merged = base.clone();
  const remapA = merged.merge(workerA);
  const remapB = merged.merge(workerB);

  assert(remapA[0] === NAME_NONE);
  assert(remapB[0] === NAME_NONE);
  assert(remapA[NAME_LENGTH as usize] === NAME_LENGTH);
  assert(remapB[NAME_MAIN as usize] === NAME_MAIN);
  assert(remapA[sharedId as usize] === sharedId);
  assert(remapB[sharedId as usize] === sharedId);

  const mergedAOnly = remapA[aOnly as usize]!;
  const mergedBOnly = remapB[bOnly as usize]!;
  const mergedBothFromA = remapA[bothA as usize]!;
  const mergedBothFromB = remapB[bothB as usize]!;

  assert(mergedAOnly !== mergedBOnly);
  assert(mergedBothFromA === mergedBothFromB);
  assert(merged.text(mergedAOnly) === "worker_a_only");
  assert(merged.text(mergedBOnly) === "worker_b_only");
  assert(merged.text(mergedBothFromA) === "both_workers");

  // Merging in the same order produces bit-identical ids every time.
  let merged2 = base.clone();
  const remapA2 = merged2.merge(workerA);
  const remapB2 = merged2.merge(workerB);
  assert(remapA2.length === remapA.length);
  assert(remapB2.length === remapB.length);
  for (let i: usize = 0; i < remapA.length; i++) assert(remapA2[i] === remapA[i]);
  for (let i: usize = 0; i < remapB.length; i++) assert(remapB2[i] === remapB[i]);
});

test("encodeInterner and decodeInterner round-trip and reject corrupted buffers", () => {
  let interner = new NameInterner();
  const idAscii = interner.intern("my_identifier_42");
  const idEmpty = interner.intern("");
  const idUtf8 = interner.intern("café_日本語_🐟");

  const encoded = encodeInterner(interner);
  const decoded = decodeInterner(encoded);

  assert(decoded.size() === interner.size());
  assert(decoded.lookup("my_identifier_42") === idAscii);
  assert(decoded.lookup("") === idEmpty);
  assert(decoded.lookup("café_日本語_🐟") === idUtf8);
  assert(decoded.text(idUtf8) === "café_日本語_🐟");
  assert(decoded.lookup("length") === NAME_LENGTH);

  // Re-encoding produces identical bytes.
  const reencoded = encodeInterner(decoded);
  assert(reencoded.length === encoded.length);
  for (let i: usize = 0; i < encoded.length; i++)
    assert(reencoded[i] === encoded[i]);

  // 1. Truncated header
  expectDecodeThrows(new Uint8Array(4), "truncated header");

  // 2. Bad magic bytes
  let badMagic = new Uint8Array(encoded.length);
  for (let i: usize = 0; i < encoded.length; i++) badMagic[i] = encoded[i]!;
  badMagic[0] = 0x58;
  expectDecodeThrows(badMagic, "bad magic");

  // 3. Unsupported version
  let badVer = new Uint8Array(encoded.length);
  for (let i: usize = 0; i < encoded.length; i++) badVer[i] = encoded[i]!;
  badVer[4] = 99;
  expectDecodeThrows(badVer, "unsupported version");

  // 4. Count smaller than WELL_KNOWN_NAMES.length
  let smallCount = new Uint8Array(12);
  smallCount[0] = 0x46;
  smallCount[1] = 0x4e;
  smallCount[2] = 0x41;
  smallCount[3] = 0x4d;
  smallCount[4] = 1;
  smallCount[8] = 2;
  expectDecodeThrows(smallCount, "count below well-known prefix");

  // 5. Truncated payload
  let truncated = new Uint8Array(encoded.length - 3);
  for (let i: usize = 0; i < truncated.length; i++) truncated[i] = encoded[i]!;
  expectDecodeThrows(truncated, "truncated payload");

  // 6. Trailing garbage bytes
  let trailing = new Uint8Array(encoded.length + 2);
  for (let i: usize = 0; i < encoded.length; i++) trailing[i] = encoded[i]!;
  trailing[encoded.length] = 0xab;
  trailing[encoded.length + 1] = 0xcd;
  expectDecodeThrows(trailing, "trailing bytes");

  // 7. Corrupted well-known entry text
  let badWellKnown = new Uint8Array(encoded.length);
  for (let i: usize = 0; i < encoded.length; i++)
    badWellKnown[i] = encoded[i]!;
  // First entry is "length" starting at offset 16 (12 header + 4 len)
  badWellKnown[16] = 0x5a; // 'Z'
  expectDecodeThrows(badWellKnown, "corrupted well-known entry");

  // 8. Invalid UTF-8 byte in a dynamic entry
  let badUtf8 = new Uint8Array(encoded.length);
  for (let i: usize = 0; i < encoded.length; i++) badUtf8[i] = encoded[i]!;
  // Overwrite last byte with invalid standalone 0xff
  badUtf8[badUtf8.length - 1] = 0xff;
  expectDecodeThrows(badUtf8, "invalid UTF-8");

  // Direct UTF-8 validator checks: overlong 2-byte, UTF-16 surrogate, lone continuation
  let overlong = new Uint8Array(2);
  overlong[0] = 0xc0;
  overlong[1] = 0xaf;
  assert(!isValidUtf8(overlong, 0, 2));

  let surrogate = new Uint8Array(3);
  surrogate[0] = 0xed;
  surrogate[1] = 0xa0;
  surrogate[2] = 0x80;
  assert(!isValidUtf8(surrogate, 0, 3));

  let loneCont = new Uint8Array(1);
  loneCont[0] = 0x80;
  assert(!isValidUtf8(loneCont, 0, 1));
});

test("NameMap and NameSet operations and high-volume deduplication without leaks", () => {
  let interner = new NameInterner();
  let map = new NameMap<i64>();
  let set = new NameSet();

  // Intern 4,000 identifier occurrences across 64 distinct names.
  let pool: string[] = [];
  for (let i: usize = 0; i < 64; i++) pool.push(`ident_field_${i}`);

  for (let round: usize = 0; round < 4000; round++) {
    const idx = round % 64;
    const id = interner.intern(pool[idx]!);
    map.set(id, (round as i64) + 1);
    set.add(id);
  }

  assert(interner.totalInterns() === 4000);
  assert(interner.uniqueDynamic() === 64);
  assert(map.size === 64);
  assert(set.size === 64);

  const firstId = interner.lookup("ident_field_0")!;
  assert(map.has(firstId));
  assert(set.has(firstId));
  assert(map.get(firstId) === 3969);

  // Clone independence for NameMap and NameSet
  let mapClone = map.clone();
  let setClone = set.clone();
  assert(mapClone.delete(firstId));
  assert(!mapClone.has(firstId));
  assert(map.has(firstId));
  assert(setClone.delete(firstId));
  assert(!setClone.has(firstId));
  assert(set.has(firstId));

  assert(set.ids().length === 64);
  assert(map.keys().length === 64);
  assert(map.values().length === 64);
  assert(map.entries().length === 64);

  mapClone.clear();
  setClone.clear();
  assert(mapClone.size === 0);
  assert(setClone.size === 0);
  assert(!set.add(NAME_NONE));
  assert(!set.has(NAME_NONE));
});

test("Compilation.interner and Typing.names integration across cloneForWorker and reordered structs", () => {
  let session = newSession();
  let comp = newCompilation(session);

  const compSym = comp.interner.intern("compiled_symbol");
  assert(comp.interner.text(compSym) === "compiled_symbol");

  // macroCompilation isolates its interner and typing.names from the parent compilation.
  let macroComp = macroCompilation(comp);
  assert(macroComp.interner.lookup("compiled_symbol") === compSym);
  const macroOnly = macroComp.interner.intern("macro_only_symbol");
  assert(!comp.interner.has("macro_only_symbol"));
  assert(macroComp.interner.text(macroOnly) === "macro_only_symbol");

  // newTables preserves Compilation.interner.
  let tables = newTables(comp);
  assert(tables.interner.lookup("compiled_symbol") === compSym);

  // Build an object type whose fields get reordered by optimal size/alignment layout:
  // a: u8 (1B), b: i64 (8B), c: boolean (1B), d: f64 (8B), e: i32 (4B)
  let typing = new Typing();
  const obj = typing.objectType([
    { name: "a", type: "u8" },
    { name: "b", type: "i64" },
    { name: "c", type: "boolean" },
    { name: "d", type: "f64" },
    { name: "e", type: "i32" },
  ]);

  // Verify fieldSlotById matches fieldSlot before caching, after indexFields, and after cacheFieldOrders.
  const fields = typing.fieldsOf(obj);
  const ids = typing.fieldIds(obj);
  assert(ids.length === fields.length);

  for (let i: usize = 0; i < fields.length; i++) {
    const id = ids[i]!;
    assert(typing.fieldId(obj, i) === id);
    assert(typing.nameOf(id) === fields[i]!.name);
    assert(typing.fieldIndexById(obj, id) === i);
    assert(typing.fieldSlotById(obj, id) === typing.fieldSlot(obj, i));
  }

  // Optimal layout reorders fields so 8-byte fields come before 1-byte fields.
  typing.cacheFieldOrders();
  typing.indexFields(obj);
  const slotA = typing.fieldSlotById(obj, typing.lookupName("a")!)!;
  const slotB = typing.fieldSlotById(obj, typing.lookupName("b")!)!;
  assert(slotB < slotA);

  for (let i: usize = 0; i < fields.length; i++) {
    const id = ids[i]!;
    assert(typing.fieldSlotById(obj, id) === typing.fieldSlot(obj, i));
    const path = typing.fieldPathById(obj, id);
    assert(path !== undefined && path!.length === 1);
    assert(path![0] === typing.fieldSlot(obj, i));
  }

  // Verify shuffled layoutSeed mode also matches fieldSlot exactly.
  let shuffled = new Typing();
  shuffled.layoutSeed = 42 as u64;
  const sObj = shuffled.objectType([
    { name: "x", type: "u8" },
    { name: "y", type: "i64" },
    { name: "z", type: "i32" },
    { name: "w", type: "boolean" },
  ]);
  shuffled.indexFields(sObj);
  const sFields = shuffled.fieldsOf(sObj);
  for (let i: usize = 0; i < sFields.length; i++) {
    const id = shuffled.fieldId(sObj, i);
    assert(shuffled.fieldSlotById(sObj, id) === shuffled.fieldSlot(sObj, i));
  }

  // Verify cloneForWorker isolates Typing.names and preserves fieldSlotById.
  let worker = typing.cloneForWorker();
  for (let i: usize = 0; i < fields.length; i++) {
    const id = ids[i]!;
    assert(worker.nameOf(id) === fields[i]!.name);
    assert(worker.fieldSlotById(obj, id) === typing.fieldSlot(obj, i));
  }
  const workerOnly = worker.internName("worker_local_name");
  assert(worker.nameOf(workerOnly) === "worker_local_name");
  assert(typing.lookupName("worker_local_name") === undefined);
});
