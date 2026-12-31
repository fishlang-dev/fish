// JSON.stringify replacer functions: top-down traversal, omitting with undefined vs keeping null,
// array omission as null, value transformation, indent formatting, named replacers, and zero leaks.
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
  const dir = scratch(`fish-json-replacer-${name}-`);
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
  const dir = scratch(`fish-json-replacer-err-${name}-`);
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

test("top-down order, omitting object keys with undefined, keeping null, and array undefined -> null", () => {
  const out = runProgram(
    "top_down_omit",
    `
function main() {
  const input = { a: 1, b: [2, { c: 3 }], d: null as i64 | null };
  let visited: string[] = [];
  const full = JSON.stringify(input, (k, v) => {
    visited.push(k);
    return v;
  });
  console.log(JSON.stringify(visited));
  console.log(full);

  // undefined omits object properties, null stays null
  const omitted = JSON.stringify(
    { a: 1, b: 2, c: null as i64 | null, d: 4 },
    (k, v) => {
      if (k === "b") return undefined;
      if (k === "d") return null;
      return v;
    },
  );
  console.log(omitted);

  // bare return; also omits
  const bareReturn = JSON.stringify({ x: 1, y: 2 }, (k, v) => {
    if (k === "x") return;
    return v;
  });
  console.log(bareReturn);

  // array elements returning undefined become null
  const arr = JSON.stringify([1, 2, 3], (k, v) => (k === "1" ? undefined : v));
  console.log(arr);
}
`,
  );
  same(
    out,
    '["","a","b","0","1","c","d"]\n' +
      '{"a":1,"b":[2,{"c":3}],"d":null}\n' +
      '{"a":1,"c":null,"d":null}\n' +
      '{"y":2}\n' +
      "[1,null,3]\n",
    "top-down traversal and omit semantics",
  );
});

test("transforming values, replacing object <-> primitive, and root undefined vs null", () => {
  const out = runProgram(
    "transform_root",
    `
function main() {
  // Redacting secrets and scaling numbers
  const s1 = JSON.stringify(
    { user: "ann", secret: "pw", count: 5 },
    (k, v) => {
      if (k === "secret") return "[redacted]";
      if (typeof v === "number") return v * 10;
      return v;
    },
  );
  console.log(s1);

  // Replacing an object with a primitive skips children
  let skippedChild = true;
  const s2 = JSON.stringify({ a: { b: 1 } }, (k, v) => {
    if (k === "b") skippedChild = false;
    if (k === "a") return 42;
    return v;
  });
  console.log(s2, skippedChild);

  // Replacing a primitive with an object traverses the new object's children
  let seen: string[] = [];
  const s3 = JSON.stringify({ a: 1 }, (k, v) => {
    seen.push(k);
    if (k === "a") return new Map<string, Json>([["x", 2]]);
    if (k === "x") return 99;
    return v;
  });
  console.log(JSON.stringify(seen), s3);

  // Root returning undefined vs null
  const rUndef = JSON.stringify({ a: 1 }, (k, v) => (k === "" ? undefined : v));
  const rNull = JSON.stringify({ a: 1 }, (k, v) => (k === "" ? null : v));
  console.log(JSON.stringify(rUndef), JSON.stringify(rNull));

  // Explicit Json | undefined return type annotation
  const annotated = JSON.stringify(
    { keep: 1, drop: 2 },
    (k: string, v: Json): Json | undefined => (k === "drop" ? undefined : v),
  );
  console.log(annotated);
}
`,
  );
  same(
    out,
    '{"user":"ann","secret":"[redacted]","count":50}\n' +
      '{"a":42} true\n' +
      '["","a","x"] {"a":{"x":99}}\n' +
      '"" "null"\n' +
      '{"keep":1}\n',
    "value transforms and root handling",
  );
});

test("indent formatting (number, i64, f64, string, clamped, empty), named replacer, and fast path", () => {
  const out = runProgram(
    "indent_named",
    `
@derive(Json)
class Item {
  constructor(
    public id: i64,
    public label: string,
  ) {}
}

function doubleNums(_k: string, v: Json): Json {
  return typeof v === "number" ? v * 2 : v;
}

function main() {
  const indented = JSON.stringify(
    { a: 1, b: 2, c: { d: 3, e: 4 } },
    (k, v) => (k === "b" || k === "d" ? undefined : v),
    2,
  );
  console.log(indented);

  const n: i64 = 0;
  console.log(JSON.stringify({ a: 1 }, doubleNums, n));

  const wide: f64 = 15.9;
  console.log(JSON.stringify({ a: 1 }, doubleNums, wide));

  console.log(JSON.stringify({ a: 1 }, doubleNums, "0123456789abcdef"));

  console.log(
    JSON.stringify({ a: 1, b: 2 }, (k, v) => (k === "" ? v : undefined), 2),
  );

  console.log(
    JSON.stringify(new Item(3, "hi"), (k, v) =>
      k === "label" && typeof v === "string" ? v.toUpperCase() : v,
    ),
  );

  // Fast path calls without a replacer function remain intact
  console.log(JSON.stringify({ a: 1, b: 2 }, ["b"]));
  console.log(JSON.stringify({ a: 1 }, null, 2));
}
`,
  );
  same(
    out,
    '{\n  "a": 1,\n  "c": {\n    "e": 4\n  }\n}\n' +
      '{"a":2}\n' +
      '{\n          "a": 2\n}\n' +
      '{\n0123456789"a": 2\n}\n' +
      "{}\n" +
      '{"id":3,"label":"HI"}\n' +
      '{"b":2}\n' +
      '{\n  "a": 1\n}\n',
    "indent, named replacer, and fast path",
  );
});

test("rejects bad replacer signature and bad indent type", () => {
  expectError(
    "bad_param",
    `function main() { console.log(JSON.stringify([1], (k: string, v: i64) => v)); }`,
    "is not assignable to",
  );
  expectError(
    "bad_indent",
    `function main() { console.log(JSON.stringify({ a: 1 }, (_k, v) => v, true)); }`,
    "indents by a number of spaces or a string",
  );
});
