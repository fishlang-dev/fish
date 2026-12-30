// `Object.freeze(x)` returns x typed deeply read-only with zero runtime overhead,
// `Object.isFrozen(x)` is answered statically from x's type, and `Object.seal` /
// `Object.preventExtensions` are refused at compile time.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string): string {
  const dir = scratch("fish-freeze-");
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
    build(cachedSession(), file, out);
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, `${name}: ${formatError(e, `${name}.fsh`, src)}`);
    else assert(false, `${name}: ${e.message}`);
    return "";
  }
  const run = spawnSync("env", ["FISH_LEAKS=1", out]);
  removed(dir);
  same(text(run.stderr), "", `${name} stderr`);
  assert(
    run.status === 0,
    `${name} exited with ${run.status ?? -1}\n${text(run.stdout)}\n${text(run.stderr)}`,
  );
  return text(run.stdout);
}

function refused(name: string, src: string, expected: string): void {
  const dir = scratch("fish-freeze-err-");
  const file = join(dir, `${name}.fsh`);
  let shown = "";
  try {
    writeFileSync(file, src);
    const _w = checkProgram(cachedSession(), file);
  } catch (e) {
    if (e instanceof CompileError) shown = formatError(e, `${name}.fsh`, src);
    else shown = e.message;
  }
  removed(dir);
  assert(
    shown !== "" && shown.includes(expected),
    `${name}: expected compile error containing ${JSON.stringify(expected)}, got:\n${shown === "" ? "(compiled without error)" : shown}`,
  );
}

test("Object.freeze and Object.isFrozen work at runtime with no leaks", () => {
  const out = runProgram(
    "runtime",
    `class Point {
  x: i64;
  y: i64;
  constructor(x: i64, y: i64) {
    this.x = x;
    this.y = y;
  }
}

class FrozenPoint {
  readonly x: i64;
  readonly y: i64;
  constructor(x: i64, y: i64) {
    this.x = x;
    this.y = y;
  }
  sum(): i64 {
    return this.x + this.y;
  }
}

function main() {
  const cfg = Object.freeze({
    host: "localhost",
    nested: { port: 8080 },
    tags: ["a", "b"],
  });
  console.log(cfg.host, cfg.nested.port, cfg.tags[0], cfg.tags[1]);
  console.log(
    Object.isFrozen(cfg),
    Object.isFrozen(cfg.nested),
    Object.isFrozen(cfg.tags),
  );

  const mutable = { a: 1 };
  const empty = {};
  const frozenEmpty = Object.freeze({});
  console.log(
    Object.isFrozen(mutable),
    Object.isFrozen(empty),
    Object.isFrozen(frozenEmpty),
  );

  console.log(
    Object.isFrozen(42),
    Object.isFrozen("hi"),
    Object.isFrozen(true),
    Object.isFrozen(null),
    Object.freeze(42),
    Object.freeze("hi"),
  );

  const nums = [1, 2];
  const frozenNums = Object.freeze([10, 20]);
  console.log(
    Object.isFrozen(nums),
    Object.isFrozen(frozenNums),
    frozenNums[0],
    frozenNums[1],
  );

  const tup: [i64, string] = [1, "x"];
  const tup2: [i64, string] = [2, "y"];
  const frozenTup = Object.freeze(tup2);
  console.log(
    Object.isFrozen(tup),
    Object.isFrozen(frozenTup),
    frozenTup[0],
    frozenTup[1],
  );

  const m = new Map<string, i64>([["k", 1]]);
  const fm = Object.freeze(new Map<string, i64>([["k", 7]]));
  const fs = Object.freeze(new Set<i64>([3, 4]));
  console.log(
    Object.isFrozen(m),
    Object.isFrozen(fm),
    Object.isFrozen(fs),
    fm.get("k")!,
    fs.has(3),
  );

  const asConst = { a: 1 } as const;
  const roObj: { readonly a: i64 } = { a: 1 };
  const shallowRo: { readonly a: i64[] } = { a: [1] };
  console.log(
    Object.isFrozen(asConst),
    Object.isFrozen(roObj),
    Object.isFrozen(shallowRo),
  );

  const p = new Point(3, 4);
  const fp = Object.freeze(new Point(5, 6));
  const rp = new FrozenPoint(7, 8);
  console.log(
    Object.isFrozen(p),
    Object.isFrozen(fp),
    Object.isFrozen(rp),
    fp.x,
    fp.y,
    rp.sum(),
  );
}
`,
  );
  same(
    out,
    [
      "localhost 8080 a b",
      "true true true",
      "false false true",
      "true true true true 42 hi",
      "false true 10 20",
      "false true 2 y",
      "false true true 7 true",
      "true true false",
      "false true true 5 6 15",
      "",
    ].join("\n"),
    "runtime output",
  );
});

test("Object.freeze refuses writes to properties, nested properties, and arrays at compile time", () => {
  const setup = `let cfg = Object.freeze({ host: "localhost", nested: { port: 8080 }, tags: ["a", "b"] });`;
  refused(
    "write_prop",
    `function main() { ${setup} cfg.host = "x"; }`,
    "read-only",
  );
  refused(
    "write_nested_prop",
    `function main() { ${setup} cfg.nested.port = 9; }`,
    "read-only",
  );
  refused(
    "push_nested_array",
    `function main() { ${setup} cfg.tags.push("c"); }`,
    "read-only",
  );
  refused(
    "index_nested_array",
    `function main() { ${setup} cfg.tags[0] = "z"; }`,
    "read-only",
  );
  refused(
    "push_top_array",
    `function main() { let arr = Object.freeze([1, 2, 3]); arr.push(4); }`,
    "read-only",
  );
  refused(
    "pop_top_array",
    `function main() { let arr = Object.freeze([1, 2, 3]); arr.pop(); }`,
    "read-only",
  );
  refused(
    "sort_top_array",
    `function main() { let arr = Object.freeze([3, 1, 2]); arr.sort(); }`,
    "read-only",
  );
  refused(
    "index_top_array",
    `function main() { let arr = Object.freeze([1, 2, 3]); arr[0] = 9; }`,
    "read-only",
  );
  refused(
    "map_set",
    `function main() { let m = Object.freeze(new Map<string, i64>([["a", 1]])); m.set("b", 2); }`,
    "read-only",
  );
  refused(
    "set_add",
    `function main() { let s = Object.freeze(new Set<i64>([1])); s.add(2); }`,
    "read-only",
  );
  refused(
    "class_write",
    `class Point { x: i64; constructor(x: i64) { this.x = x; } }
function main() { let p = Object.freeze(new Point(1)); p.x = 2; }`,
    "read-only",
  );
  refused(
    "writable_field_frozen_array_push",
    `function main() { let o = { tags: Object.freeze(["a", "b"]) }; o.tags.push("c"); }`,
    "read-only",
  );
  refused(
    "outer_array_frozen_inner_push",
    `function main() { let a = [Object.freeze([1, 2])]; a[0]!.push(3); }`,
    "read-only",
  );
  refused(
    "writable_field_frozen_map_set",
    `function main() { let o = { m: Object.freeze(new Map<string, i64>([["a", 1]])) }; o.m.set("b", 2); }`,
    "read-only",
  );
  refused(
    "writable_field_frozen_map_delete",
    `function main() { let o = { m: Object.freeze(new Map<string, i64>([["a", 1]])) }; o.m.delete("a"); }`,
    "read-only",
  );
  refused(
    "writable_field_frozen_map_clear",
    `function main() { let o = { m: Object.freeze(new Map<string, i64>([["a", 1]])) }; o.m.clear(); }`,
    "read-only",
  );
  refused(
    "mut_borrow_frozen_array",
    `function add(xs: Mut<i64[]>) { xs.push(1); }
function main() { let arr = Object.freeze([1, 2]); add(arr); }`,
    "read-only",
  );
  refused(
    "mut_borrow_object_with_frozen_array",
    `function add(o: Mut<{ tags: string[] }>) { o.tags.push("c"); }
function main() { let o = { tags: Object.freeze(["a", "b"]) }; add(o); }`,
    "read-only",
  );
  refused(
    "mut_borrow_array_of_frozen_arrays",
    `function add(a: Mut<i64[][]>) { a[0]!.push(3); }
function main() { let a = [Object.freeze([1, 2])]; add(a); }`,
    "read-only",
  );
});

test("Object.freeze and Object.isFrozen handle recursive types without hanging", () => {
  const out = runProgram(
    "recursive",
    `type Node = { value: i64; next: Node | null };
type Tree = { value: i64; children: Tree[] };

function main() {
  const n: Node = { value: 1, next: { value: 2, next: null } };
  const fn = Object.freeze(n);
  const t: Tree = { value: 10, children: [{ value: 20, children: [] }] };
  const ft = Object.freeze(t);
  const n2: Node = { value: 3, next: { value: 4, next: null } };
  const fn2 = Object.freeze(n2.next!);
  console.log(
    fn.value,
    fn.next!.value,
    Object.isFrozen(fn),
    Object.isFrozen(fn.next!),
    fn2.value,
    Object.isFrozen(fn2),
  );
  console.log(
    ft.value,
    ft.children[0]!.value,
    Object.isFrozen(ft),
    Object.isFrozen(ft.children[0]!),
  );
}
`,
  );
  same(out, "1 2 true true 4 true\n10 20 true true\n", "recursive output");

  refused(
    "recursive_write_node",
    `type Node = { value: i64; next: Node | null };
function main() {
  const n: Node = { value: 1, next: { value: 2, next: null } };
  let fn = Object.freeze(n);
  if (fn.next !== null) {
    fn.next.value = 9;
  }
}`,
    "read-only",
  );
  refused(
    "recursive_freeze_next_write",
    `type Node = { value: i64; next: Node | null };
function main() {
  const n: Node = { value: 1, next: { value: 2, next: null } };
  let fn = Object.freeze(n.next!);
  fn.value = 9;
}`,
    "read-only",
  );
  refused(
    "recursive_write_tree",
    `type Tree = { value: i64; children: Tree[] };
function main() {
  const t: Tree = { value: 10, children: [{ value: 20, children: [] }] };
  let ft = Object.freeze(t);
  ft.children[0]!.value = 9;
}`,
    "read-only",
  );
  refused(
    "recursive_write_tree_child_extracted",
    `type Tree = { value: i64; children: Tree[] };
function main() {
  const t: Tree = { value: 10, children: [{ value: 20, children: [] }] };
  const ft = Object.freeze(t);
  let child = ft.children[0]!;
  child.value = 9;
}`,
    "read-only",
  );
});

test("Object.seal and Object.preventExtensions are refused at compile time", () => {
  refused(
    "seal",
    `function main() { const o = { a: 1 }; Object.seal(o); }`,
    "'Object.seal' isn't supported",
  );
  refused(
    "prevent_extensions",
    `function main() { const o = { a: 1 }; Object.preventExtensions(o); }`,
    "'Object.preventExtensions' isn't supported",
  );
});
