// Built-in `.length: usize` satisfying `<T extends { length: usize }>` and `{ length: usize }`.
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
  const dir = scratch(`fish-length-constraint-${name}-`);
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
  const dir = scratch(`fish-length-constraint-err-${name}-`);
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

test("generic <T extends { length: usize }> reads each type's own length", () => {
  const out = runProgram(
    "generic",
    `
class Boxed {
  length: usize;
  constructor(length: usize) {
    this.length = length;
  }
}

function len<T extends { length: usize }>(x: T): usize {
  return x.length;
}

function lenRef<T extends { length: usize }>(x: Ref<T>): usize {
  return x.length;
}

function main() {
  const s = "hello";
  const dyn = "hel" + "lo!";
  const emoji = "hi🐟";
  const arr: i64[] = [10, 20, 30];
  const tup: [string, i64] = ["a", 42];
  const optTup1: [string, i64?] = ["only"];
  const optTup2: [string, i64?] = ["two", 2];
  const restTup: [string, ...i64[]] = ["head", 1, 2, 3];
  const u8s = new Uint8Array(4);
  const i32s = new Int32Array(7);
  const f64s = new Float64Array(2);
  const obj = { length: 5 as usize };
  const cls = new Boxed(9);

  console.log(lenRef(s), lenRef(dyn), lenRef(emoji), lenRef(arr), lenRef(tup));
  console.log(lenRef(optTup1), lenRef(optTup2), lenRef(restTup));
  console.log(lenRef(u8s), lenRef(i32s), lenRef(f64s));
  console.log(lenRef(obj), lenRef(cls));
  console.log(len(s), len(dyn), len(arr), len(tup), len(u8s), len(f64s), len(obj));
  console.log(len("lit"), len([1, 2]));
}
`,
  );
  same(out, "5 6 4 3 2\n1 2 4\n4 7 2\n5 9\n5 6 3 2 4 2 5\n3 2\n", "generic lengths");
});

test("non-generic { length: usize } and Ref<{ length: usize }> accept strings, arrays, tuples, typed arrays", () => {
  const out = runProgram(
    "param",
    `
function lenOf(x: { length: usize }): usize {
  return x.length;
}

function lenOfRef(x: Ref<{ length: usize }>): usize {
  return x.length;
}

function lenOfOpt(x: { length: usize } | null): usize {
  return x === null ? 0 : x.length;
}

function makeStr(): string {
  return "ab" + "cde";
}

function makeArr(): i64[] {
  return [1, 2, 3, 4];
}

function retStr(): { length: usize } {
  return makeStr();
}

function retArr(): { length: usize } {
  return makeArr();
}

function retTup(): { length: usize } {
  const t: [string, i64] = [makeStr(), 9];
  return t;
}

function retTyped(): { length: usize } {
  return new Uint8Array(6);
}

function main() {
  const s = "hello";
  const dyn = "hel" + "lo!";
  const emoji = "hi🐟";
  const arr: i64[] = [10, 20, 30];
  const tup: [string, i64] = ["a", 42];
  const optTup: [string, i64?] = ["only"];
  const restTup: [string, ...i64[]] = ["head", 1, 2, 3];
  const u8s = new Uint8Array(4);
  const f64s = new Float64Array(3);
  const obj = { length: 5 as usize };
  const both: string | i64[] = arr.length > 0 ? "union!" : [1];

  console.log(lenOf(s), lenOf(emoji), lenOf(arr), lenOf(tup));
  console.log(lenOf(optTup), lenOf(restTup), lenOf(u8s), lenOf(f64s), lenOf(obj));
  console.log(lenOf("lit"), lenOf("a" + "bc"), lenOf([7, 8]), lenOf(makeArr()));
  console.log(lenOf(both), lenOfOpt(s), lenOfOpt(null));
  console.log(lenOfRef(s), lenOfRef(arr), lenOfRef(tup), lenOfRef(u8s), lenOfRef(obj));
  console.log(retStr().length, retArr().length, retTup().length, retTyped().length);
  // Owned values remain usable after passing to { length: usize } and Ref<{ length: usize }>.
  console.log(s.length, arr.length, tup[1], u8s.length);
}
`,
  );
  same(
    out,
    "5 4 3 2\n1 4 4 3 5\n3 3 2 4\n6 5 0\n5 3 2 4 5\n5 4 2 6\n5 3 42 4\n",
    "param lengths",
  );
});

test("unions, optional extra fields, branded strings, patterns, fixed arrays, readonly and optional length", () => {
  const out = runProgram(
    "edge-cases",
    `
type Tag = Brand<string, "Tag">;
type Px = \`\${i64}px\`;

function lenGeneric<T extends { length: usize }>(x: T): usize {
  return x.length;
}

function lenReadonly(x: { readonly length: usize }): usize {
  return x.length;
}

function lenOptionalField(x: { length: usize; extra?: string }): usize {
  return x.length;
}

function lenOptionalProp(x: { length?: usize }): usize {
  return x.length ?? 0;
}

function retOptStr(ok: boolean): { length: usize } | null {
  return ok ? "ab" + "cde" : null;
}

function retOptArr(ok: boolean): { length: usize } | null {
  return ok ? [1, 2, 3, 4] : null;
}

function callIntoOpt(fn: () => { length: usize } | null): usize {
  const r = fn();
  return r === null ? 0 : r.length;
}

function makeTag(): Tag {
  return ("br" + "anded") as Tag;
}

function retTag(): { length: usize } {
  return makeTag();
}

function retTagOpt(): { length: usize } | null {
  return makeTag();
}

function main() {
  const tag: Tag = makeTag();
  const px: Px = "12px";
  const fixed: FixedArray<i64, 4> = [1, 2, 3, 4];
  const tup: [string, i64] = ["hi" + "!", 7];
  const copied: { length: usize; extra?: string } = tup;

  console.log(lenGeneric(tag), lenGeneric(px), lenGeneric(fixed));
  console.log(lenReadonly(tag), lenReadonly(px), lenReadonly(fixed));
  console.log(copied.length, lenOptionalField(tup), lenOptionalField(tag));
  console.log(lenOptionalProp("hello"), lenOptionalProp([1, 2, 3]));
  console.log(
    callIntoOpt(() => retOptStr(true)),
    callIntoOpt(() => retOptArr(true)),
    callIntoOpt(() => retOptStr(false)),
  );
  const tagOpt = retTagOpt();
  console.log(retTag().length, tagOpt === null ? 0 : tagOpt.length);
  console.log(tup[1], tag.length);
}
`,
  );
  same(
    out,
    "7 4 4\n7 4 4\n2 2 7\n5 3\n5 4 0\n7 7\n7 7\n",
    "edge cases",
  );
});

test("types without length: usize or missing other required fields are refused", () => {
  expectCode(
    "generic-i64",
    `
function len<T extends { length: usize }>(x: T): usize { return x.length; }
function main() { console.log(len(42)); }
`,
    "E0107",
  );
  expectCode(
    "generic-bool",
    `
function len<T extends { length: usize }>(x: T): usize { return x.length; }
function main() { console.log(len(true)); }
`,
    "E0107",
  );
  expectCode(
    "generic-size-obj",
    `
function len<T extends { length: usize }>(x: T): usize { return x.length; }
function main() { console.log(len({ size: 1 as usize })); }
`,
    "E0107",
  );
  expectCode(
    "generic-length-string",
    `
function len<T extends { length: usize }>(x: T): usize { return x.length; }
function main() { console.log(len({ length: "no" })); }
`,
    "E0107",
  );
  expectCode(
    "generic-multi-field-string",
    `
function f<T extends { length: usize; name: string }>(x: T): usize { return x.length; }
function main() { console.log(f("hello")); }
`,
    "E0107",
  );
  expectCode(
    "generic-multi-field-array",
    `
function f<T extends { length: usize; name: string }>(x: T): usize { return x.length; }
function main() { console.log(f([1, 2, 3])); }
`,
    "E0107",
  );
  expectCode(
    "param-i64",
    `
function lenOf(x: { length: usize }): usize { return x.length; }
function main() { console.log(lenOf(42)); }
`,
    "E0101",
  );
  expectCode(
    "param-size-obj",
    `
function lenOf(x: { length: usize }): usize { return x.length; }
function main() { console.log(lenOf({ size: 1 as usize })); }
`,
    "E0101",
  );
  expectCode(
    "param-length-string",
    `
function lenOf(x: { length: usize }): usize { return x.length; }
function main() { console.log(lenOf({ length: "no" })); }
`,
    "E0101",
  );
  expectCode(
    "param-multi-field-string",
    `
function f(x: { length: usize; name: string }): usize { return x.length; }
function main() { console.log(f("hello")); }
`,
    "E0101",
  );
  expectCode(
    "param-wrong-length-type",
    `
function f(x: { length: string }): string { return x.length; }
function main() { console.log(f("hello")); }
`,
    "E0101",
  );
  expectCode(
    "param-length-i64",
    `
function f(x: { length: i64 }): i64 { return x.length; }
function main() { console.log(f("hello")); }
`,
    "E0101",
  );
  expectCode(
    "generic-length-i64",
    `
function f<T extends { length: i64 }>(x: T): i64 { return x.length; }
function main() { console.log(f("hello")); }
`,
    "E0107",
  );
  expectCode(
    "mut-ref-string",
    `
function f(x: Mut<{ length: usize }>): void { x.length = 0; }
function main() { let s = "hello"; f(s); }
`,
    "E0206",
  );
  expectCode(
    "mut-ref-array",
    `
function f(x: Mut<{ length: usize }>): void { x.length = 0; }
function main() { let xs: i64[] = [1, 2]; f(xs); }
`,
    "E0206",
  );
});
