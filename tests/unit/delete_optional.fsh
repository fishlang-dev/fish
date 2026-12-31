// delete on optional fields and index-signature dictionaries.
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
  const dir = scratch(`fish-delete-opt-${name}-`);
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
  const dir = scratch(`fish-delete-opt-err-${name}-`);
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

test("delete optional primitive and owned fields on objects with zero leaks", () => {
  const out = runProgram(
    "object-fields",
    `
type Inner = { label: string };
type Config = {
  id: i64;
  count?: i64;
  name?: string;
  tags?: string[];
  inner?: Inner;
};

function main() {
  let c: Config = {
    id: 1,
    count: 42,
    name: "hello " + "world",
    tags: ["a", "b"],
    inner: { label: "nested" },
  };
  const r1: boolean = delete c.count;
  const r2: boolean = delete c.name;
  const r3: boolean = delete c.tags;
  const r4: boolean = delete c.inner;
  // Deleting an already-absent optional field still returns true and does not double-free.
  const r5: boolean = delete c.name;

  console.log(\`\${r1},\${r2},\${r3},\${r4},\${r5}\`);
  console.log(\`\${c.count === undefined},\${c.name === undefined},\${c.tags === undefined},\${c.inner === undefined}\`);
  console.log(Object.keys(c).join(","));
  console.log(JSON.stringify(c));
}
`,
  );
  same(
    out,
    'true,true,true,true,true\ntrue,true,true,true\nid\n{"id":1}\n',
    "object optional fields deleted cleanly",
  );
});

test("delete optional field via constant bracket key and nested mutable objects", () => {
  const out = runProgram(
    "bracket-and-nested",
    `
type Leaf = { note?: string; score?: i64 };
type Tree = { leaf: Leaf; branch?: Leaf };

function clearNote(l: Mut<Leaf>): boolean {
  return delete l.note;
}

function main() {
  let t: Tree = {
    leaf: { note: "keep-then-drop", score: 9 },
    branch: { note: "branch-note", score: 7 },
  };
  const a = delete t.leaf["note"];
  const b = delete t.leaf.score;
  let c = false;
  if (t.branch !== undefined) {
    c = clearNote(t.branch);
  }
  const branchNoteGone = t.branch !== undefined && t.branch.note === undefined;
  const d = delete t.branch;
  console.log(\`\${a},\${b},\${c},\${branchNoteGone},\${d}\`);
  console.log(\`\${t.leaf.note === undefined},\${t.leaf.score === undefined},\${t.branch === undefined}\`);
}
`,
  );
  same(
    out,
    "true,true,true,true,true\ntrue,true,true\n",
    "bracket key, nested mutable object, and Mut<T> delete",
  );
});

test("delete optional fields on classes including methods, inheritance, and private fields", () => {
  const out = runProgram(
    "class-fields",
    `
class Base {
  tag?: string;
  constructor(tag?: string) {
    this.tag = tag;
  }
}

class Entry extends Base {
  id: i64;
  payload?: string[];
  #secret?: string;

  constructor(id: i64, tag: string, payload: string[], secret: string) {
    super(tag);
    this.id = id;
    this.payload = payload;
    this.#secret = secret;
  }

  clearSecret(this: Mut<this>): boolean {
    return delete this.#secret;
  }

  hasSecret(): boolean {
    return this.#secret !== undefined;
  }
}

function main() {
  let e = new Entry(7, "v1", ["x", "y"], "shh");
  const r1 = delete e.tag;
  const r2 = delete e.payload;
  const before = e.hasSecret();
  const r3 = e.clearSecret();
  const after = e.hasSecret();
  console.log(\`\${r1},\${r2},\${r3},\${before},\${after}\`);
  console.log(\`\${e.tag === undefined},\${e.payload === undefined}\`);
}
`,
  );
  same(
    out,
    "true,true,true,true,false\ntrue,true\n",
    "class optional fields deleted cleanly",
  );
});

test("delete invalidates narrowing on optional field", () => {
  const out = runProgram(
    "narrowing",
    `
function main() {
  let o: { a?: string } = { a: "present" };
  let before = "";
  let after = false;
  if (o.a !== undefined) {
    before = o.a;
    delete o.a;
    after = o.a === undefined;
  }
  console.log(\`\${before}:\${after}\`);
}
`,
  );
  same(out, "present:true\n", "delete clears narrowed field fact");
});

test("delete on index-signature dicts and Record<string, T> with owned values", () => {
  const out = runProgram(
    "dict-delete",
    `
function main() {
  let scores: { [k: string]: i64 } = { alice: 10, bob: 20 };
  const r1: boolean = delete scores["alice"];
  const r2: boolean = delete scores["missing"];
  const r3: boolean = delete scores.bob;
  console.log(\`\${r1},\${r2},\${r3}\`);
  console.log(\`\${scores["alice"] === undefined},\${"alice" in scores},\${Object.keys(scores).length}\`);

  let labels: Record<string, string> = { a: "alpha", b: "beta" };
  const k = "a";
  const r4: boolean = delete labels[k];
  const r5: boolean = delete labels["nope"];
  console.log(\`\${r4},\${r5},\${labels["a"] === undefined},\${Object.keys(labels).join(",")}\`);
}
`,
  );
  same(
    out,
    "true,true,true\ntrue,false,0\ntrue,true,true,b\n",
    "dict and Record delete",
  );
});

test("compile errors for delete on required, readonly, const, Ref, nonexistent, and non-member targets", () => {
  expectError(
    "required-field",
    `
function main() {
  let t: { a: i64 } = { a: 1 };
  delete t.a;
}
`,
    "cannot delete required field 'a'",
  );

  expectError(
    "required-undefined-union",
    `
function main() {
  let t: { a: i64 | undefined } = { a: 1 };
  delete t.a;
}
`,
    "cannot delete required field 'a'",
  );

  expectError(
    "readonly-optional",
    `
function main() {
  let t: { readonly a?: i64 } = { a: 1 };
  delete t.a;
}
`,
    "read-only",
  );

  expectError(
    "const-object",
    `
function main() {
  const t: { a?: i64 } = { a: 1 };
  delete t.a;
}
`,
    "const",
  );

  expectError(
    "ref-object",
    `
function f(t: Ref<{ a?: i64 }>) {
  delete t.a;
}
function main() {}
`,
    "shared reference ('Ref')",
  );

  expectError(
    "const-dict",
    `
function main() {
  const d: Record<string, i64> = { a: 1 };
  delete d["a"];
}
`,
    "const",
  );

  expectError(
    "ref-dict",
    `
function f(d: Ref<Record<string, i64>>) {
  delete d["a"];
}
function main() {}
`,
    "shared reference ('Ref')",
  );

  expectError(
    "nonexistent-field",
    `
function main() {
  let t: { a?: i64 } = { a: 1 };
  delete t.nope;
}
`,
    "nope",
  );

  expectError(
    "plain-ident",
    `
function main() {
  let x = 1;
  delete x;
}
`,
    "only an optional field or a dictionary entry can be deleted",
  );

  expectError(
    "array-index",
    `
function main() {
  let xs = [1, 2, 3];
  delete xs[0];
}
`,
    "only an optional field or a dictionary entry can be deleted",
  );

  expectError(
    "this-readonly-method",
    `
class C {
  a?: i64;
  bad() {
    delete this.a;
  }
}
function main() {}
`,
    "this",
  );
});
