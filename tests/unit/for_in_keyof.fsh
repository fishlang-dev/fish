// Reading and writing an object's fields in a loop over its keys:
// `for (const k in obj)` and `Object.keys(obj) as (keyof typeof obj)[]`.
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
  const dir = scratch(`fish-for-in-keyof-${name}-`);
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

function expectError(
  name: string,
  src: string,
  code: string,
  contains: string,
): void {
  const dir = scratch(`fish-for-in-keyof-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let gotCode = "";
    let gotMsg = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) {
        gotCode = e.code;
        gotMsg = e.message;
      } else {
        gotMsg = e.message;
      }
    }
    assert(
      gotMsg !== "",
      `${name}: expected compile error ${code} containing ${JSON.stringify(contains)}, but succeeded`,
    );
    if (code !== "") {
      same(gotCode, code, `${name} error code (message: ${gotMsg})`);
    }
    assert(
      gotMsg.includes(contains),
      `${name}: expected error containing ${JSON.stringify(contains)}, got:\n${gotMsg}`,
    );
  } finally {
    removed(dir);
  }
}

test("for (const k in obj) reads homogeneous fields and uses k as a string", () => {
  const out = runProgram(
    "for_in_homogeneous",
    `
function tagKey(s: string): string {
  return "[" + s + "]";
}

function main() {
  const scores = { alpha: 10, beta: 20, gamma: 30 };
  let total: i64 = 0;
  let labels: string[] = [];
  for (const k in scores) {
    const v: i64 = scores[k];
    total += v;
    const asStr: string = k;
    labels.push(tagKey(asStr) + ":" + String(k.length) + "=" + String(v));
  }
  print(total, labels.join(" "));

  const names = { first: "Ada", last: "Lovelace" };
  let parts: string[] = [];
  for (const k in names) {
    parts.push(\`\${k}=\${names[k]}\`);
  }
  print(parts.join(","));
}
`,
  );
  same(
    out,
    "60 [alpha]:5=10 [beta]:4=20 [gamma]:5=30\nfirst=Ada,last=Lovelace\n",
    "for..in homogeneous read and string usage",
  );
});

test("for (const k in obj) reads heterogeneous fields as a union of their types", () => {
  const out = runProgram(
    "for_in_heterogeneous",
    `
function main() {
  const user = { name: "Ada", age: 36, active: true };
  let out: string[] = [];
  for (const k in user) {
    const v = user[k];
    if (typeof v === "string") {
      out.push(\`\${k}:str(\${v})\`);
    } else if (typeof v === "boolean") {
      out.push(\`\${k}:bool(\${v})\`);
    } else {
      out.push(\`\${k}:num(\${v + 1})\`);
    }
  }
  print(out.join(" "));
}
`,
  );
  same(
    out,
    "active:bool(true) age:num(37) name:str(Ada)\n",
    "for..in heterogeneous read",
  );
});

test("for (const k in obj) on single-field object, optional fields, and class instances", () => {
  const out = runProgram(
    "for_in_single_opt_class",
    `
class Point {
  x: i64 = 3;
  y: i64 = 4;
  private secret: i64 = 99;
}

function main() {
  let single = { only: 41 };
  for (const k in single) {
    single[k] = single[k] + 1;
    print(k, single[k]);
  }

  const opt: { a: i64; b?: i64 } = { a: 7 };
  let seen: string[] = [];
  for (const k in opt) {
    const v = opt[k];
    seen.push(\`\${k}=\${v === null ? "null" : String(v)}\`);
  }
  print(seen.join(" "));

  const p = new Point();
  let sum: i64 = 0;
  for (const k in p) {
    sum += p[k];
  }
  print(sum);
}
`,
  );
  same(out, "only 42\na=7\n7\n", "single field, optional field, and class");
});

test("Object.keys(obj) as (keyof typeof obj)[] reads homogeneous and heterogeneous objects", () => {
  const out = runProgram(
    "object_keys_cast",
    `
function main() {
  const counts = { x: 2, y: 5, z: 8 };
  const keys = Object.keys(counts) as (keyof typeof counts)[];
  let sum: i64 = 0;
  let names: string[] = [];
  for (const k of keys) {
    sum += counts[k];
    names.push(k + "(" + String(k.length) + ")");
  }
  print(sum, names.join(","));

  const mixed = { label: "ok", code: 200 };
  let parts: string[] = [];
  for (const k of Object.keys(mixed) as (keyof typeof mixed)[]) {
    const v = mixed[k];
    if (typeof v === "string") {
      parts.push(\`\${k}=\${v}\`);
    } else {
      parts.push(\`\${k}=\${v}\`);
    }
  }
  print(parts.join(" "));
}
`,
  );
  same(
    out,
    "15 x(1),y(1),z(1)\ncode=200 label=ok\n",
    "Object.keys cast to (keyof typeof obj)[]",
  );
});

test("dynamic field writes obj[k] = val and obj[k] += val on homogeneous fields", () => {
  const out = runProgram(
    "dynamic_field_writes",
    `
function scaleAll(obj: Mut<{ a: i64; b: i64; c: i64 }>, factor: i64) {
  for (const k in obj) {
    obj[k] = obj[k] * factor;
  }
}

function main() {
  let nums = { a: 1, b: 2, c: 3 };
  scaleAll(nums, 10);
  print(nums.a, nums.b, nums.c);

  for (const k of Object.keys(nums) as (keyof typeof nums)[]) {
    nums[k] += 5;
  }
  print(nums.a, nums.b, nums.c);

  let words = { first: "hello", second: "world" };
  for (const k in words) {
    words[k] = words[k] + "!";
  }
  print(words.first, words.second);

  for (const k in words) {
    words[k] += "?";
  }
  print(words.first, words.second);
}
`,
  );
  same(
    out,
    "10 20 30\n15 25 35\nhello! world!\nhello!? world!?\n",
    "homogeneous dynamic field writes",
  );
});

test("dynamic field writes to recursive fields and owned heap arrays", () => {
  const out = runProgram(
    "dynamic_recursive_and_heap_writes",
    `
type Node = { left: Node | null; right: Node | null };

function main() {
  let root: Node = { left: null, right: null };
  for (const k in root) {
    root[k] = { left: null, right: null };
  }
  const hasLeft = root.left !== null;
  const hasRight = root.right !== null;

  for (const k in root.left!) {
    root.left![k] = { left: null, right: null };
  }
  const hasGrandLeft = root.left!.left !== null;
  const hasGrandRight = root.left!.right !== null;

  for (const k in root) {
    root[k] = null;
  }
  print(hasLeft, hasRight, hasGrandLeft, hasGrandRight, root.left === null, root.right === null);

  let lists = { a: [1, 2], b: [3, 4] };
  for (const k in lists) {
    lists[k] = [10, 20, 30];
  }
  print(lists.a.length, lists.a[0], lists.b.length, lists.b[2]);
}
`,
  );
  same(
    out,
    "true true true true true true\n3 10 3 30\n",
    "recursive and owned heap field writes",
  );
});

test("compile-time rejections for invalid writes and invalid Object.keys casts", () => {
  expectError(
    "heterogeneous_write",
    `
function main() {
  let user = { name: "Ada", age: 36 };
  for (const k in user) {
    user[k] = 1;
  }
}
`,
    "E0109",
    "different types",
  );

  expectError(
    "readonly_field_write",
    `
function main() {
  let obj: { readonly a: i64; b: i64 } = { a: 1, b: 2 };
  for (const k in obj) {
    obj[k] = 3;
  }
}
`,
    "E0208",
    "read-only",
  );

  expectError(
    "const_object_write",
    `
function main() {
  const obj = { a: 1, b: 2 };
  for (const k in obj) {
    obj[k] = 3;
  }
}
`,
    "E0207",
    "",
  );

  expectError(
    "ref_object_write",
    `
function mutate(obj: Ref<{ a: i64; b: i64 }>) {
  for (const k in obj) {
    obj[k] = 3;
  }
}
function main() {
  const o = { a: 1, b: 2 };
  mutate(o);
}
`,
    "E0206",
    "",
  );

  expectError(
    "non_member_key_write",
    `
type Bad = "a" | "missing";
function main() {
  let obj = { a: 1, b: 2 };
  const k: Bad = "a";
  obj[k] = 3;
}
`,
    "E0502",
    "missing",
  );

  expectError(
    "object_keys_narrow_too_small",
    `
function main() {
  const obj = { a: 1, b: 2 };
  const ks = Object.keys(obj) as ("a")[];
  print(ks.length);
}
`,
    "E0111",
    "",
  );

  expectError(
    "object_keys_dict_cast",
    `
function main() {
  let d: Record<string, i64> = { a: 1, b: 2 };
  const ks = Object.keys(d) as ("a" | "b")[];
  print(ks.length);
}
`,
    "E0111",
    "",
  );
});
