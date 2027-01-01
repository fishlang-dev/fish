// Tests for std:test's fake<T>(seed?, overrides?): deterministic generation, field-name
// heuristics, JSON-representable types, refinement compliance, overrides, and compile-time refusal.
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
  const dir = scratch(`fish-fake-${name}-`);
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

function expectCompileError(name: string, src: string): string {
  const dir = scratch(`fish-fake-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) return `${e.code}: ${e.message}`;
      return e.message;
    }
    assert(false, `${name}: expected compile error, but succeeded`);
    return "";
  } finally {
    removed(dir);
  }
}

test("fake<T> is deterministic for the same seed, varies across seeds, and applies field heuristics", () => {
  const out = runProgram(
    "heuristics_and_seeds",
    `import { fake } from "std:test";

type Profile = {
  id: string;
  uuid: string;
  email: string;
  name: string;
  firstName: string;
  lastName: string;
  url: string;
  website: string;
  avatar: string;
  createdAt: string;
  updatedAt: string;
  birthDate: string;
  phone: string;
  slug: string;
  country: string;
  city: string;
  age: i64;
  price: f64;
};

function main() {
  const a = fake<Profile>(42);
  const b = fake<Profile>(42);
  assert(JSON.stringify(a) === JSON.stringify(b), "same seed gives same value");

  const c = fake<Profile>(99);
  assert(JSON.stringify(a) !== JSON.stringify(c), "different seeds vary");

  const def0 = fake<Profile>();
  const explicit0 = fake<Profile>(0);
  assert(JSON.stringify(def0) === JSON.stringify(explicit0), "default seed is 0");

  const neg = fake<Profile>(-17);
  assert(neg.email.includes("@"), "negative seed works");

  assert(a.email.includes("@") && a.email.endsWith(".com"), "email heuristic");
  assert(a.name.includes(" "), "name heuristic");
  assert(a.firstName.length > 0 && a.lastName.length > 0, "first/last name heuristic");
  assert(a.url.startsWith("https://"), "url heuristic");
  assert(a.website.startsWith("https://"), "website heuristic");
  assert(a.avatar.startsWith("https://"), "avatar heuristic");
  assert(a.createdAt.startsWith("2026-") && a.createdAt.includes("T") && a.createdAt.endsWith("Z"), "createdAt ISO-8601");
  assert(a.updatedAt.startsWith("2026-") && a.updatedAt.endsWith("Z"), "updatedAt ISO-8601");
  assert(a.birthDate.startsWith("2026-") && a.birthDate.length === 10, "birthDate ISO date");
  assert(a.uuid.length === 36 && a.uuid.charAt(8) === "-" && a.uuid.charAt(13) === "-", "uuid format");
  assert(a.id.startsWith("id-"), "id heuristic");
  assert(a.phone.startsWith("+1-555-"), "phone heuristic");
  assert(a.slug.includes("-"), "slug heuristic");
  assert(a.country.length > 0 && a.city.length > 0, "location heuristics");
  assert(a.age >= 18 && a.age <= 85, "age heuristic");
  assert(a.price >= 1.0 && a.price <= 10000.0, "price heuristic");

  console.log("ok");
}
`,
  );
  same(out.trim(), "ok", "heuristics_and_seeds");
});

test("fake<T> supports all JSON-representable types, refinements, recursive types, and overrides", () => {
  const out = runProgram(
    "types_refinements_overrides",
    `import { fake } from "std:test";

type Role = "admin" | "user" | "guest";
type Score = i64 & Range<10, 20>;
type NegRange = i64 & Range<-50, -10>;
type Unit = f64 & Range<0, 1>;
type Tag = string & MinLength<5> & MaxLength<10>;
type ShortEmail = string & MinLength<6> & MaxLength<12>;

type User = {
  id: i64;
  email: ShortEmail;
  role: Role;
  age: i64 & Range<100, 120>;
  active: boolean;
  score: Score;
  neg: NegRange;
  unit: Unit;
  tag: Tag;
  byte: u8;
  sbyte: i8;
  tags: string[];
  pair: [string, i64];
  meta: Record<string, i64>;
  bio?: string;
  nickname: string | null;
};

type Shape =
  | { kind: "circle"; radius: f64 }
  | { kind: "rect"; width: i64; height: i64 };

@derive(Json)
class Account {
  id: i64;
  owner: string;
  constructor(id: i64, owner: string) {
    this.id = id;
    this.owner = owner;
  }
}

@derive(Json)
enum Event {
  Ping,
  Message(string),
}

type Node = { value: i64; next: Node | null };
type Tree = { value: i64; children: Tree[] };

function main() {
  // Primitives and literals
  const s = fake<string>(1);
  assert(s.length > 0, "string");
  const n = fake<i64>(2);
  assert(n === fake<i64>(2), "i64 deterministic");
  const b = fake<boolean>(3);
  assert(b === fake<boolean>(3), "boolean deterministic");
  const lit = fake<"fixed">(4);
  assert(lit === "fixed", "string literal");
  const numLit = fake<42>(5);
  assert(numLit === 42, "number literal");
  const nullVal = fake<null>(6);
  assert(nullVal === null, "null");

  // Refinements across 20 seeds
  for (let seed: i64 = 0; seed < 20; seed++) {
    const u = fake<User>(seed);
    assert(u.score >= 10 && u.score <= 20, "Score range");
    assert(u.neg >= -50 && u.neg <= -10, "NegRange range");
    assert(u.unit >= 0.0 && u.unit <= 1.0, "Unit range");
    assert(u.tag.length >= 5 && u.tag.length <= 10, "Tag length");
    assert(u.email.length >= 6 && u.email.length <= 12, "ShortEmail length");
    assert(u.email.includes("@"), "ShortEmail keeps @");
    assert(u.age >= 100 && u.age <= 120, "Refinement overrides age heuristic");
    assert(u.role === "admin" || u.role === "user" || u.role === "guest", "union enum");
    assert(u.tags.length >= 1, "non-empty array");
  }

  // Discriminated union, @derive(Json) class & enum, Date, Map, recursive types
  const sh = fake<Shape>(7);
  assert(sh.kind === "circle" || sh.kind === "rect", "discriminated union");
  const acc = fake<Account>(8);
  assert(acc.id >= 1, "Json class");
  const ev = fake<Event>(9);
  assert(ev === Event.Ping || ev instanceof Event.Message, "Json enum");
  const d = fake<Date>(10);
  assert(d.getTime() > 0, "Date");
  const m = fake<Map<string, i64>>(11);
  assert(m.size >= 1, "Map<string, i64>");
  const node = fake<Node>(12);
  assert(node.value === fake<Node>(12).value, "recursive nullable");
  const tree = fake<Tree>(13);
  assert(tree.value === fake<Tree>(13).value, "recursive array");

  // Overrides keep all other fields identical to the same seed
  const base = fake<User>(42);
  const overridden = fake<User>(42, { role: "admin", active: false, id: 777 });
  assert(overridden.role === "admin", "override role");
  assert(overridden.active === false, "override false");
  assert(overridden.id === 777, "override id");
  assert(overridden.email === base.email, "other fields preserved");
  assert(overridden.score === base.score, "score preserved");
  assert(overridden.tag === base.tag, "tag preserved");

  const withUndefOv = fake<User>(42, undefined);
  assert(JSON.stringify(withUndefOv) === JSON.stringify(base), "undefined overrides");

  const withUndefSeed = fake<User>(undefined, { role: "guest" });
  const base0 = fake<User>(0);
  assert(withUndefSeed.role === "guest", "undefined seed with override");
  assert(withUndefSeed.email === base0.email, "undefined seed uses 0");

  console.log("ok");
}
`,
  );
  same(out.trim(), "ok", "types_refinements_overrides");
});

test("fake<T> refuses unmakeable types and invalid overrides at compile time", () => {
  const fnErr = expectCompileError(
    "fn_type",
    `import { fake } from "std:test";
function main() {
  const _x = fake<() => void>();
}
`,
  );
  assert(fnErr.includes("no JSON form"), `expected JSON error, got: ${fnErr}`);

  const chanErr = expectCompileError(
    "channel_type",
    `import { fake } from "std:test";
function main() {
  const _x = fake<Channel<i64>>();
}
`,
  );
  assert(
    chanErr.includes("JSON") || chanErr.includes("@derive(Json)"),
    `expected JSON error for Channel, got: ${chanErr}`,
  );

  const bigintErr = expectCompileError(
    "bigint_type",
    `import { fake } from "std:test";
function main() {
  const _x = fake<bigint>();
}
`,
  );
  assert(
    bigintErr.includes("no JSON form"),
    `expected JSON error for bigint, got: ${bigintErr}`,
  );

  const setErr = expectCompileError(
    "set_type",
    `import { fake } from "std:test";
function main() {
  const _x = fake<Set<string>>();
}
`,
  );
  assert(
    setErr.includes("no JSON form"),
    `expected JSON error for Set, got: ${setErr}`,
  );

  const badOvField = expectCompileError(
    "bad_override_field",
    `import { fake } from "std:test";
type User = { id: i64; name: string };
function main() {
  const _u = fake<User>(1, { nonexistent: 123 });
}
`,
  );
  assert(
    badOvField.includes("nonexistent"),
    `expected unknown field error, got: ${badOvField}`,
  );

  const badOvType = expectCompileError(
    "bad_override_type",
    `import { fake } from "std:test";
type User = { id: i64; name: string };
function main() {
  const _u = fake<User>(1, { id: "wrong" });
}
`,
  );
  assert(
    badOvType.includes("not assignable"),
    `expected type mismatch error, got: ${badOvType}`,
  );

  const primOv = expectCompileError(
    "primitive_override",
    `import { fake } from "std:test";
function main() {
  const _s = fake<string>(1, { a: 1 });
}
`,
  );
  assert(
    primOv.includes("Partial") || primOv.includes("object"),
    `expected Partial error for primitive override, got: ${primOv}`,
  );
});
