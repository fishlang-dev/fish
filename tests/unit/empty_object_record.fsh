// Empty object literal cast to a dictionary type (`{} as Record<string, T>` and `{ [k: string]: T }`).
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-empty-obj-record-${name}-`);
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

function expectCode(name: string, src: string, code: string): void {
  const dir = scratch(`fish-empty-obj-record-err-${name}-`);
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
      `${name}: expected compile error ${code}, but succeeded`,
    );
    same(gotCode, code, `${name} error code (message: ${gotMsg})`);
  } finally {
    removed(dir);
  }
}

test("empty object cast to Record, index signature, alias, generic, reduce, optional, and comptime", () => {
  const out = runProgram(
    "positive",
    `
type Counts = Record<string, i64>;
type Lookup<T> = Record<string, T>;

function empty<T>(): Record<string, T> {
  return {} as Record<string, T>;
}

function emptyOptional<T>(): Record<string, T> | null {
  return {} as Record<string, T> | null;
}

function ctCount(): usize {
  let d = {} as Record<string, i64>;
  d["x"] = 7;
  return Object.keys(d).length;
}

const CT_COUNT = comptime ctCount();

function main() {
  const plain = {} as Record<string, i64>;
  console.log(Object.keys(plain).length);

  const words = ["a", "b", "a", "c", "a"];
  const counts = words.reduce((acc, w) => {
    acc[w] = (acc[w] ?? 0) + 1;
    return acc;
  }, {} as Record<string, i64>);
  console.log(counts["a"], counts["b"], counts["c"], counts["z"]);

  const grouped = ["apple", "apricot", "banana"].reduce((acc, word) => {
    const key = word.slice(0, 1);
    let list = acc[key] ?? [];
    list.push(word);
    acc[key] = list;
    return acc;
  }, {} as Record<string, string[]>);
  console.log(grouped["a"]?.length, grouped["b"]?.length);

  let indexed = {} as { [k: string]: string };
  indexed["greet"] = "hello";
  console.log(indexed["greet"]);

  let aliased = {} as Counts;
  aliased["n"] = 99;
  let genericAlias = {} as Lookup<string>;
  genericAlias["k"] = "v";
  console.log(aliased["n"], genericAlias["k"]);

  let nums = empty<i64>();
  nums["one"] = 1;
  let strs = empty<string>();
  strs["two"] = "2";
  console.log(nums["one"], strs["two"]);

  const opt = emptyOptional<i64>();
  console.log(opt !== null ? Object.keys(opt).length : 99);

  console.log(CT_COUNT);
}
`,
  );
  same(
    out,
    "0\n3 1 1 null\n2 1\nhello\n99 v\n1 2\n0\n1\n",
    "positive stdout",
  );
});

test("jsgen emits Map for empty object cast to Record", () => {
  const src = [
    "function main() {",
    "  const d = {} as Record<string, i64>;",
    '  const c = ["a", "a"].reduce((acc, k) => {',
    "    acc[k] = (acc[k] ?? 0) + 1;",
    "    return acc;",
    "  }, {} as Record<string, i64>);",
    "  console.log(Object.keys(d).length, c);",
    "}",
  ].join("\n");
  let js = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    js = jsModule(checked, {
      src,
      file: "empty_object_record_js.fsh",
      sources: [],
      release: false,
      library: false,
    }).js;
  } catch (e) {
    assert(false, `jsModule failed: ${e.message}`);
  }
  assert(
    js.includes("new Map()"),
    `expected emitted JS to construct new Map():\n${js}`,
  );
});

test("refuses required fields, closed Record, non-empty object, and non-dictionary types", () => {
  expectCode(
    "required_fields",
    "function main() { const o = {} as { a: i64 }; console.log(o.a); }",
    "E0111",
  );
  expectCode(
    "closed_record",
    'function main() { const o = {} as Record<"a" | "b", i64>; console.log(o.a); }',
    "E0111",
  );
  expectCode(
    "non_empty_record",
    "function main() { const d = { a: 1 } as Record<string, i64>; console.log(d); }",
    "E0111",
  );
  expectCode(
    "non_dict_i64",
    "function main() { const n = {} as i64; console.log(n); }",
    "E0111",
  );
  expectCode(
    "non_dict_string",
    "function main() { const s = {} as string; console.log(s); }",
    "E0111",
  );
  expectCode(
    "plain_map",
    "function main() { const m = {} as Map<string, i64>; console.log(m.size); }",
    "E0111",
  );
  expectCode(
    "new_map_as_record",
    "function main() { const d = new Map() as Record<string, i64>; console.log(d); }",
    "E0104",
  );
  expectCode(
    "typed_map_as_record",
    "function main() { const d = new Map<string, i64>() as Record<string, i64>; console.log(d); }",
    "E0111",
  );
});
