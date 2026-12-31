// Maps and objects built from lists of pairs: contextual tuple typing for
// `new Map(xs.map(...))`, `new Map<K, V>(xs.map(...))`, and `Object.fromEntries(...)`.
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
  const dir = scratch(`fish-map-from-pairs-${name}-`);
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

function expectErrorCode(
  name: string,
  src: string,
  expectedCode: string,
): void {
  const dir = scratch(`fish-map-from-pairs-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let code = "";
    let message = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) {
        code = e.code;
        message = e.message;
      } else {
        assert(false, `${name}: unexpected non-compile error: ${e.message}`);
      }
    }
    assert(
      code !== "",
      `${name}: expected compile error ${expectedCode}, but succeeded`,
    );
    same(code, expectedCode, `${name}: error code (got: ${message})`);
  } finally {
    removed(dir);
  }
}

test("new Map from xs.map with inferred and explicit types runs with zero leaks", () => {
  const out = runProgram(
    "map_pairs",
    `
type Point = { id: i64; score: i64 };
type User = { id: string; score: i64 };

function main() {
  const ids: i64[] = [1, 2];
  const im = new Map(ids.map((id) => [id, id * 10]));
  console.log(im.size, im.get(1), im.get(2));

  const pts: Point[] = [
    { id: 1, score: 10 },
    { id: 2, score: 20 },
  ];
  const pm = new Map(pts.map((p) => [p.id, p.clone()]));
  console.log(pm.size, pm.get(1)!.score, pm.get(2)!.score);

  const users: User[] = [
    { id: "alpha-long-key-for-heap", score: 10 },
    { id: "beta-long-key-for-heap", score: 20 },
  ];
  const inferred = new Map(users.map((u) => [u.id, u.clone()]));
  console.log(
    inferred.size,
    inferred.get("alpha-long-key-for-heap")!.score,
    inferred.get("beta-long-key-for-heap")!.score,
  );

  const explicit = new Map<string, User>(users.map((u) => [u.id, u.clone()]));
  console.log(
    explicit.size,
    explicit.get("alpha-long-key-for-heap")!.score,
    explicit.get("beta-long-key-for-heap")!.score,
  );

  const blockBody = new Map(
    users.map((u) => {
      const localArr = [u.score, u.score + 1];
      return [u.id, localArr];
    }),
  );
  console.log(
    blockBody.size,
    blockBody.get("alpha-long-key-for-heap")!.length,
    blockBody.get("beta-long-key-for-heap")![1],
  );

  const typedBlock = new Map<string, i64>(
    users.map((u) => {
      if (u.score > 15) return [u.id, u.score];
      return [u.id, 0];
    }),
  );
  console.log(
    typedBlock.size,
    typedBlock.get("alpha-long-key-for-heap"),
    typedBlock.get("beta-long-key-for-heap"),
  );

  const contextual: Map<string, f64> = new Map(users.map((u) => [u.id, 1]));
  console.log(
    contextual.size,
    contextual.get("alpha-long-key-for-heap"),
    contextual.get("beta-long-key-for-heap"),
  );
}
`,
  );
  same(
    out,
    "2 10 20\n2 10 20\n2 10 20\n2 10 20\n2 2 21\n2 0 20\n2 1 1\n",
    "map_pairs stdout",
  );
});

test("Object.fromEntries from xs.map and pair literals runs with zero leaks", () => {
  const out = runProgram(
    "object_from_entries",
    `
type Entry = { name: string; val: i64 };

function main() {
  const xs: Entry[] = [
    { name: "first-heap-entry-key", val: 10 },
    { name: "second-heap-entry-key", val: 20 },
  ];
  const prefix = "k-";
  const o1 = Object.fromEntries(xs.map((x) => [prefix + x.name, x.val]));
  console.log(o1["k-first-heap-entry-key"], o1["k-second-heap-entry-key"]);

  const o2 = Object.fromEntries(
    xs.map((x) => {
      return [x.name, x.val];
    }),
  );
  console.log(o2["first-heap-entry-key"], o2["second-heap-entry-key"]);

  const o3 = Object.fromEntries([
    ["a", 1],
    ["b", 2],
  ]);
  console.log(o3.a, o3.b);

  const d: Record<string, f64> = Object.fromEntries(
    xs.map((x) => [x.name, 1]),
  );
  console.log(d["first-heap-entry-key"], d["second-heap-entry-key"]);
}
`,
  );
  same(out, "10 20\n10 20\n1 2\n1 1\n", "object_from_entries stdout");
});

test("chained filter, slice, and flatMap work with Map and Object.fromEntries", () => {
  const out = runProgram(
    "chained_pairs",
    `
type Entry = { name: string; val: i64 };

function main() {
  const xs: Entry[] = [
    { name: "first-heap-entry-key", val: 0 },
    { name: "second-heap-entry-key", val: 10 },
    { name: "third-heap-entry-key", val: 20 },
  ];

  const mFiltered = new Map(
    xs.map((x) => [x.name, x.val]).filter((p) => p[1] > 0),
  );
  console.log(
    mFiltered.size,
    mFiltered.get("second-heap-entry-key"),
    mFiltered.get("third-heap-entry-key"),
  );

  const mSliced = new Map<string, i64>(
    xs.map((x) => [x.name, x.val]).slice(1, 3),
  );
  console.log(
    mSliced.size,
    mSliced.get("second-heap-entry-key"),
    mSliced.get("third-heap-entry-key"),
  );

  const mCoerced = new Map<string, f64>(
    xs.map((x) => [x.name, 1]).filter((p) => p[1] > 0),
  );
  console.log(mCoerced.size, mCoerced.get("first-heap-entry-key"));

  const mFlat = new Map<string, i64>(
    xs.flatMap((x) => (x.val > 0 ? [[x.name, x.val]] : [])),
  );
  console.log(
    mFlat.size,
    mFlat.get("second-heap-entry-key"),
    mFlat.get("third-heap-entry-key"),
  );

  const oFiltered = Object.fromEntries(
    xs.map((x) => [x.name, x.val]).filter((p) => p[1] > 0),
  );
  console.log(
    oFiltered["second-heap-entry-key"],
    oFiltered["third-heap-entry-key"],
  );

  const dFiltered: Record<string, i64> = Object.fromEntries(
    xs.map((x) => [x.name, x.val]).filter((p) => p[1] > 0),
  );
  console.log(
    dFiltered["second-heap-entry-key"],
    dFiltered["third-heap-entry-key"],
  );
}
`,
  );
  same(
    out,
    "2 10 20\n2 10 20\n3 1\n2 10 20\n10 20\n10 20\n",
    "chained_pairs stdout",
  );
});

test("array literals outside pair context keep their existing array typing", () => {
  const out = runProgram(
    "plain_arrays",
    `
type Entry = { name: string; val: i64 };

function main() {
  const x: Entry = { name: "a", val: 1 };
  let a = [x.name, x.val];
  a.push("more");

  const xs: Entry[] = [{ name: "a", val: 1 }];
  let b = xs.map((item) => [item.name, item.val]);
  b[0]!.push(2);
  console.log(a.length, b[0]!.length);
}
`,
  );
  same(out, "3 3\n", "plain_arrays stdout");
});

test("negative cases reject wrong tuple arity and mismatched key/value types", () => {
  expectErrorCode(
    "three_elem_inferred",
    `
type Entry = { id: string; val: i64 };
function main() {
  const xs: Entry[] = [{ id: "a", val: 1 }];
  const m = new Map(xs.map((x) => [x.id, x.val, 99]));
  console.log(m.size);
}
`,
    "E0504",
  );

  expectErrorCode(
    "three_elem_explicit",
    `
type Entry = { id: string; val: i64 };
function main() {
  const xs: Entry[] = [{ id: "a", val: 1 }];
  const m = new Map<string, i64>(xs.map((x) => [x.id, x.val, 99]));
  console.log(m.size);
}
`,
    "E0117",
  );

  expectErrorCode(
    "wrong_value_type_explicit",
    `
type Entry = { id: string; val: i64 };
function main() {
  const xs: Entry[] = [{ id: "a", val: 1 }];
  const m = new Map<string, i64>(xs.map((x) => [x.id, "wrong"]));
  console.log(m.size);
}
`,
    "E0101",
  );

  expectErrorCode(
    "wrong_key_type_explicit",
    `
type Entry = { id: string; val: i64 };
function main() {
  const xs: Entry[] = [{ id: "a", val: 1 }];
  const m = new Map<string, i64>(xs.map((x) => [x.val, x.val]));
  console.log(m.size);
}
`,
    "E0101",
  );

  expectErrorCode(
    "from_entries_non_string_key",
    `
type Entry = { id: string; val: i64 };
function main() {
  const xs: Entry[] = [{ id: "a", val: 1 }];
  const o = Object.fromEntries(xs.map((x) => [x.val, x.id]));
  console.log(o);
}
`,
    "E0504",
  );

  expectErrorCode(
    "from_entries_one_elem",
    `
type Entry = { id: string; val: i64 };
function main() {
  const xs: Entry[] = [{ id: "a", val: 1 }];
  const o = Object.fromEntries(xs.map((x) => [x.id]));
  console.log(o);
}
`,
    "E0504",
  );
});
