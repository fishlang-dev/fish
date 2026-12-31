// Versioned stored types: `@version(n)` on types, data-only interfaces, and `@derive(Json)`
// classes with compile-time-verified `migrate` chains and automatic upgrade on JSON read.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-versioned-types-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    const err = decode(ran.stderr);
    assert(
      ran.status === 0,
      `${name} exited with ${ran.status ?? -1}:\n${err}`,
    );
    same(err, "", `${name} stderr`);
    return decode(ran.stdout);
  } finally {
    removed(dir);
  }
}

function expectError(name: string, src: string, contains: string): void {
  const dir = scratch(`fish-versioned-types-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let got = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      got = e.message;
    }
    assert(
      got !== "",
      `${name}: expected compile error containing ${JSON.stringify(contains)}, but succeeded`,
    );
    assert(
      got.includes(contains),
      `${name}: expected error containing ${JSON.stringify(contains)}, got:\n${got}`,
    );
  } finally {
    removed(dir);
  }
}

test("versioned type chain V1 -> V2 -> V3 upgrades legacy, V1, V2, and round-trips V3", () => {
  const out = runProgram(
    "chain_v1_v2_v3",
    `
@version(1)
type UserV1 = { name: string };

@version(2, migrateUserV1ToV2)
type UserV2 = { name: string; email: string };

function migrateUserV1ToV2(old: UserV1): UserV2 {
  return { name: old.name, email: "unknown@example.com" };
}

@version(3, { from: UserV2, migrate: migrateUserV2ToV3 })
type UserV3 = { name: string; email: string; active: boolean };

function migrateUserV2ToV3(old: UserV2): UserV3 {
  return { name: old.name, email: old.email, active: true };
}

// Same shape as UserV1, but unversioned: must NOT emit "__v".
type PlainName = { name: string };

function main() {
  try {
    const plain: PlainName = { name: "Plain" };
    console.log(JSON.stringify(plain));

    const v1: UserV1 = { name: "Bob" };
    const v1Json = JSON.stringify(v1);
    console.log(v1Json);

    // Unversioned legacy JSON defaults to version 1 and upgrades 1 -> 2 -> 3.
    const fromLegacy = JSON.parse<UserV3>('{"name":"Alice"}');
    console.log(fromLegacy.name, fromLegacy.email, fromLegacy.active);

    // Explicit V1 JSON upgrades 1 -> 2 -> 3.
    const fromV1 = JSON.parse<UserV3>(v1Json);
    console.log(fromV1.name, fromV1.email, fromV1.active);

    // Explicit V2 JSON upgrades 2 -> 3.
    const fromV2 = JSON.parse<UserV3>('{"__v":2,"name":"Cara","email":"cara@test.io"}');
    console.log(fromV2.name, fromV2.email, fromV2.active);

    // V3 serializes with "__v":3 and round-trips directly without migration.
    const v3: UserV3 = { name: "Dan", email: "dan@test.io", active: false };
    const v3Json = JSON.stringify(v3);
    console.log(v3Json);
    const round = JSON.parse<UserV3>(v3Json);
    console.log(round.name, round.email, round.active);

    // Nested array of mixed versions upgrades each element.
    const list = JSON.parse<UserV3[]>('[{"name":"L1"},{"__v":2,"name":"L2","email":"l2@x"},{"__v":3,"name":"L3","email":"l3@x","active":false}]');
    console.log(list.length, list[0].name, list[0].active, list[1].email, list[2].active);
  } catch (e) {
    assert(false, e.message);
  }

  // Future version throws a clear error.
  try {
    const _future = JSON.parse<UserV3>('{"__v":99,"name":"Future"}');
    console.log("unexpected success");
  } catch (e) {
    console.log(e.message.includes("Unsupported record version 99"));
  }

  // Invalid version tags throw a clear error.
  try {
    const _zero = JSON.parse<UserV3>('{"__v":0,"name":"Zero"}');
    console.log("unexpected success");
  } catch (e) {
    console.log(e.message.includes("Invalid version tag '__v'"));
  }

  try {
    const _bad = JSON.parse<UserV3>('{"__v":"two","name":"Bad"}');
    console.log("unexpected success");
  } catch (e) {
    console.log(e.message.includes("Invalid version tag '__v'"));
  }

  // Duplicate "__v" keys: later invalid or future version must not be ignored.
  try {
    const _dupFuture = JSON.parse<UserV3>('{"__v":1,"name":"Dup","__v":99}');
    console.log("unexpected success");
  } catch (e) {
    console.log(e.message.includes("Unsupported record version 99"));
  }

  try {
    const _dupBad = JSON.parse<UserV3>('{"__v":1,"name":"Dup","__v":"bad"}');
    console.log("unexpected success");
  } catch (e) {
    console.log(e.message.includes("Invalid version tag '__v'"));
  }
}
`,
  );
  same(
    out,
    [
      '{"name":"Plain"}',
      '{"__v":1,"name":"Bob"}',
      "Alice unknown@example.com true",
      "Bob unknown@example.com true",
      "Cara cara@test.io true",
      '{"__v":3,"name":"Dan","email":"dan@test.io","active":false}',
      "Dan dan@test.io false",
      "3 L1 true l2@x false",
      "true",
      "true",
      "true",
      "true",
      "true",
      "",
    ].join("\n"),
    "chain_v1_v2_v3 stdout",
  );
});

test("union scoring, empty versioned object, and nested __v field", () => {
  const out = runProgram(
    "union_and_edge_cases",
    `
@version(1)
type EmptyV1 = {};

@version(2, upgradeEmpty)
type EmptyV2 = { tag: string };

function upgradeEmpty(_old: EmptyV1): EmptyV2 {
  return { tag: "upgraded" };
}

@version(1)
type ItemV1 = { name: string };

@version(2, upgradeItem)
type ItemV2 = { name: string; count: i64 };

function upgradeItem(old: ItemV1): ItemV2 {
  return { name: old.name, count: 1 };
}

type Other = { code: i64 };

function main() {
  try {
    const e1 = JSON.parse<EmptyV2>("{}");
    console.log(e1.tag);

    // Union parsing with versioned type when "__v" appears after other fields or is absent.
    const u1 = JSON.parse<ItemV2 | Other>('{"name":"x","__v":1}');
    console.log("name" in u1 ? u1.name + ":" + String(u1.count) : "other");

    const u2 = JSON.parse<ItemV2 | Other>('{"code":42}');
    console.log("code" in u2 ? String(u2.code) : "item");

    // Nested object containing its own "__v" must not confuse outer version peeking.
    const u3 = JSON.parse<ItemV2>('{"meta":{"__v":99},"name":"nested","__v":1}');
    console.log(u3.name, u3.count);

    // Future version on first union member falls through cleanly to matching second member.
    const u4 = JSON.parse<ItemV2 | Other>('{"__v":99,"code":7}');
    console.log("code" in u4 ? String(u4.code) : "item");
  } catch (e) {
    assert(false, e.message);
  }
}
`,
  );
  same(
    out,
    ["upgraded", "x:1", "42", "nested 1", "7", ""].join("\n"),
    "union_and_edge_cases stdout",
  );
});

test("versioned @derive(Json) classes and data-only interfaces with Ref migrate parameter", () => {
  const out = runProgram(
    "class_and_interface",
    `
@version(1)
@derive(Json)
class NoteV1 {
  constructor(public title: string) {}
}

@version(2, migrateNote)
@derive(Json)
class NoteV2 {
  constructor(public title: string, public pinned: boolean) {}
}

function migrateNote(old: Ref<NoteV1>): NoteV2 {
  return new NoteV2(old.title.clone(), false);
}

@version(1)
interface ConfigV1 {
  host: string;
}

@version(2, migrateConfig)
interface ConfigV2 {
  host: string;
  port: i64;
}

function migrateConfig(old: ConfigV1): ConfigV2 {
  return { host: old.host, port: 8080 };
}

function main() {
  try {
    const n1 = new NoteV1("hello");
    const n1Json = JSON.stringify(n1);
    console.log(n1Json);
    const n2 = JSON.parse<NoteV2>(n1Json);
    console.log(n2.title, n2.pinned);
    console.log(JSON.stringify(n2));

    const c1: ConfigV1 = { host: "localhost" };
    const c2 = JSON.parse<ConfigV2>(JSON.stringify(c1));
    console.log(c2.host, c2.port);
    console.log(JSON.stringify(c2));
  } catch (e) {
    assert(false, e.message);
  }
}
`,
  );
  same(
    out,
    [
      '{"__v":1,"title":"hello"}',
      "hello false",
      '{"__v":2,"title":"hello","pinned":false}',
      "localhost 8080",
      '{"__v":2,"host":"localhost","port":8080}',
      "",
    ].join("\n"),
    "class_and_interface stdout",
  );
});

test("integration with std:kv and std:sqlite JSON column upgrades stored records on read", () => {
  const out = runProgram(
    "storage_integration",
    `
import { KvStore } from "std:kv";
import { Database } from "std:sqlite";
import { mkdtempSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";

@version(1)
type AccountV1 = { handle: string };

@version(2, upgradeAccount)
type AccountV2 = { handle: string; tier: string };

function upgradeAccount(old: AccountV1): AccountV2 {
  return { handle: old.handle, tier: "free" };
}

async function main() {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-ver-kv-"));
    try {
      const kvPath = join(dir, "store.kv");
      {
        using kv = KvStore.open(kvPath, { create: true });
        const oldRec: AccountV1 = { handle: "ada" };
        kv.put("user:1", JSON.stringify(oldRec));
        kv.put("user:legacy", '{"handle":"grace"}');
      }
      {
        using kv = KvStore.open(kvPath);
        const raw1 = kv.get("user:1");
        const raw2 = kv.get("user:legacy");
        assert(typeof raw1 === "string" && typeof raw2 === "string");
        const a1 = JSON.parse<AccountV2>(raw1);
        const a2 = JSON.parse<AccountV2>(raw2);
        console.log("kv:", a1.handle, a1.tier, a2.handle, a2.tier);
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }

    // SQLite JSON column round-trip with automatic upgrade on read.
    const db = await Database.open(":memory:");
    await db.exec("CREATE TABLE records (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)");
    const v1: AccountV1 = { handle: "linus" };
    await db.run("INSERT INTO records (id, payload) VALUES (1, ?)", [JSON.stringify(v1)]);
    const row = await db.queryOne<{ id: i64; payload: string }>("SELECT id, payload FROM records WHERE id = 1");
    assert(row !== null);
    const upgraded = JSON.parse<AccountV2>(row.payload);
    console.log("sqlite:", row.id, upgraded.handle, upgraded.tier);
    await db.close();
  } catch (e) {
    assert(false, e.message);
  }
}
`,
  );
  same(
    out,
    "kv: ada free grace free\nsqlite: 1 linus free\n",
    "storage_integration stdout",
  );
});

test("compile errors: invalid @version numbers", () => {
  expectError(
    "version_zero",
    `
@version(0)
type Bad = { x: i64 };
function main() {}
`,
    "positive integer version number",
  );
  expectError(
    "version_negative",
    `
@version(-1)
type Bad = { x: i64 };
function main() {}
`,
    "positive integer version number",
  );
  expectError(
    "version_string",
    `
@version("a")
type Bad = { x: i64 };
function main() {}
`,
    "positive integer version number",
  );
  expectError(
    "version_1_with_migrate",
    `
@version(1, m)
type Bad = { x: i64 };
function m(x: Bad): Bad { return x; }
function main() {}
`,
    "does not take a migration function",
  );
  expectError(
    "version_2_missing_migrate",
    `
@version(2)
type Bad = { x: i64 };
function main() {}
`,
    "requires a migration function from version 1",
  );
});

test("compile errors: broken migration chains, mismatched types, non-function migrate, reserved field", () => {
  expectError(
    "non_function_migrate",
    `
const notAFn: i64 = 42;
@version(1)
type V1 = { a: string };
@version(2, notAFn)
type V2 = { a: string; b: i64 };
function main() {}
`,
    "must be a top-level function",
  );
  expectError(
    "gap_1_to_3",
    `
@version(1)
type V1 = { a: string };
@version(3, jump)
type V3 = { a: string; c: boolean };
function jump(old: V1): V3 { return { a: old.a, c: true }; }
function main() {}
`,
    "expected migration from version 2, but 'V1' is version 1",
  );
  expectError(
    "mismatched_param_unversioned",
    `
type Other = { a: string };
@version(2, badMig)
type V2 = { a: string; b: i64 };
function badMig(old: Other): V2 { return { a: old.a, b: 1 }; }
function main() {}
`,
    "must be annotated with '@version(1)'",
  );
  expectError(
    "mismatched_return_type",
    `
@version(1)
type V1 = { a: string };
@version(2, badRet)
type V2 = { a: string; b: i64 };
function badRet(old: V1): V1 { return old; }
function main() {}
`,
    "must return 'V2'",
  );
  expectError(
    "mismatched_from_option",
    `
@version(1)
type V1 = { a: string };
@version(1)
type AltV1 = { x: i64 };
@version(2, { from: AltV1, migrate: mig })
type V2 = { a: string; b: i64 };
function mig(old: V1): V2 { return { a: old.a, b: 1 }; }
function main() {}
`,
    "does not match 'from' type 'AltV1'",
  );
  expectError(
    "reserved_v_field",
    `
@version(1)
type BadField = { __v: i64; name: string };
function main() {}
`,
    "cannot declare a field named '__v'",
  );
  expectError(
    "class_missing_derive_json",
    `
@version(1)
class PlainClass {
  constructor(public name: string) {}
}
function main() {}
`,
    "requires '@derive(Json)'",
  );
  expectError(
    "inferred_throwing_migrate",
    `
@version(1)
type V1 = { a: string };
@version(2, badThrow)
type V2 = { a: string; b: i64 };
function badThrow(old: V1): V2 {
  if (old.a === "") throw new Error("empty");
  return { a: old.a, b: 1 };
}
function main() {}
`,
    "cannot throw",
  );
});
