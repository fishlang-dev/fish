// Indexing an object by a finite union of literal keys: Colors[c], permissions[role],
// heterogeneous unions, optional fields, borrowing non-Copy fields, and compile-time checks.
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
  const dir = scratch(`fish-key-union-index-${name}-`);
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
  const dir = scratch(`fish-key-union-index-err-${name}-`);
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

test("Colors[c] on as const object with keyof typeof Colors (string literals and numbers)", () => {
  const out = runProgram(
    "as_const_colors",
    `
const Colors = { red: "#f00", green: "#0f0", blue: "#00f" } as const;
const Codes = { red: 1, green: 2, blue: 3 } as const;

function hexOf(c: keyof typeof Colors): string {
  return Colors[c];
}

function codeOf(c: keyof typeof Codes): i64 {
  return Codes[c];
}

function main() {
  const c1: keyof typeof Colors = "red";
  const c2: keyof typeof Colors = "green";
  const c3: keyof typeof Colors = "blue";
  print(hexOf(c1), hexOf(c2), hexOf(c3));
  print(Colors[c1], Colors[c2], Colors[c3]);
  print(codeOf(c1), codeOf(c2), codeOf(c3));

  const keys: (keyof typeof Colors)[] = ["red", "green", "blue"];
  for (const k of keys) {
    print(k, Colors[k], Codes[k]);
  }
}
`,
  );
  same(
    out,
    "#f00 #0f0 #00f\n#f00 #0f0 #00f\n1 2 3\nred #f00 1\ngreen #0f0 2\nblue #00f 3\n",
    "as const Colors[c]",
  );
});

test("Record<Role, boolean>, Record<Role, string>, and Record<Role, string[]> (borrowed non-Copy)", () => {
  const out = runProgram(
    "record_roles",
    `
type Role = "admin" | "editor" | "viewer";

function canWrite(perms: Ref<Record<Role, boolean>>, role: Role): boolean {
  return perms[role];
}

function main() {
  const perms: Record<Role, boolean> = { admin: true, editor: true, viewer: false };
  const roles: Role[] = ["admin", "editor", "viewer"];
  for (const r of roles) {
    print(r, canWrite(perms, r));
  }

  const labels: Record<Role, string> = {
    admin: "Administrator",
    editor: "Editor",
    viewer: "Viewer",
  };
  for (const r of roles) {
    const label = labels[r];
    print(label, labels[r]);
  }

  const scopes: Record<Role, string[]> = {
    admin: ["read", "write", "delete"],
    editor: ["read", "write"],
    viewer: ["read"],
  };
  for (const r of roles) {
    const xs = scopes[r];
    print(r, xs.length, scopes[r].length, xs[0]);
  }
}
`,
  );
  same(
    out,
    "admin true\neditor true\nviewer false\nAdministrator Administrator\nEditor Editor\nViewer Viewer\nadmin 3 3 read\neditor 2 2 read\nviewer 1 1 read\n",
    "Record<Role, T> indexing",
  );
});

test("heterogeneous object indexed by key union yields union of field types", () => {
  const out = runProgram(
    "heterogeneous",
    `
function describe(obj: Ref<{ a: i64; b: string }>, k: "a" | "b"): string {
  const v = obj[k];
  if (typeof v === "string") return "str:" + v;
  return "num:" + String(v);
}

function main() {
  const o = { a: 42, b: "two" };
  const ks: ("a" | "b")[] = ["a", "b"];
  for (const k of ks) {
    print(describe(o, k));
  }
}
`,
  );
  same(out, "num:42\nstr:two\n", "heterogeneous object key union");
});

test("object with optional fields (Copy and non-Copy) preserves optionality", () => {
  const out = runProgram(
    "optional_fields",
    `
type OptNums = { a: i64; b?: i64 };
type OptLists = { a: string[]; b?: string[] };

function main() {
  const n1: OptNums = { a: 10 };
  const n2: OptNums = { a: 10, b: 20 };
  const ks: ("a" | "b")[] = ["a", "b"];
  for (const k of ks) {
    const v = n1[k];
    print(v ?? -1);
  }
  for (const k of ks) {
    const v = n2[k];
    print(v ?? -1);
  }

  const l1: OptLists = { a: ["x", "y"] };
  const l2: OptLists = { a: ["x"], b: ["p", "q", "r"] };
  for (const k of ks) {
    const xs = l1[k];
    print(xs !== undefined ? (xs.length as i64) : -1);
  }
  for (const k of ks) {
    const xs = l2[k];
    print(xs !== undefined ? (xs.length as i64) : -1);
  }
}
`,
  );
  same(
    out,
    "10\n-1\n10\n20\n2\n-1\n1\n3\n",
    "optional fields with key union",
  );
});

test("comptime evaluation of key-union indexing", () => {
  const out = runProgram(
    "comptime_key_union",
    `
const Colors = { red: "#f00", green: "#0f0", blue: "#00f" } as const;

function pick(c: keyof typeof Colors): string {
  return Colors[c];
}

const RED = pick("red");
const BLUE = pick("blue");

function main() {
  print(RED, BLUE);
}
`,
  );
  same(out, "#f00 #00f\n", "comptime key-union indexing");
});

test("compile error: key union containing a key missing from the object", () => {
  expectError(
    "missing_key",
    `
function main() {
  const obj = { a: 1, b: 2 };
  const k: "a" | "c" = "a";
  print(obj[k]);
}
`,
    "E0502",
    "'c'",
  );
});

test("compile error: plain string key on a non-dict object still rejected with E0120", () => {
  expectError(
    "plain_string_key",
    `
function read(obj: Ref<{ a: i64; b: i64 }>, k: string): i64 {
  return obj[k];
}
`,
    "E0120",
    "string",
  );
});

test("compile error: mutating object while a borrow from obj[k] is live", () => {
  expectError(
    "mutate_while_borrowed",
    `
type Role = "admin" | "user";
function main() {
  let perms: Record<Role, string[]> = { admin: ["read"], user: ["read"] };
  const role: Role = "admin";
  const xs = perms[role];
  perms.admin.push("write");
  print(xs.length);
}
`,
    "",
    "borrow",
  );
});

test("compile error: moving object while a borrow from obj[k] is live", () => {
  expectError(
    "move_while_borrowed",
    `
type Role = "admin" | "user";
function main() {
  const perms: Record<Role, string[]> = { admin: ["read"], user: ["read"] };
  const role: Role = "admin";
  const xs = perms[role];
  const moved = perms;
  print(xs.length, moved.admin.length);
}
`,
    "",
    "borrow",
  );
});

test("compile error: writing obj[k] = v with a key union is cleanly refused", () => {
  expectError(
    "write_key_union",
    `
type Role = "admin" | "user";
function main() {
  let perms: Record<Role, boolean> = { admin: true, user: false };
  const role: Role = "admin";
  perms[role] = false;
}
`,
    "E0120",
    "",
  );
});

test("optional non-Copy object field indexed by key union", () => {
  const out = runProgram(
    "optional_noncopy_object",
    `
type Box = { x: string[] };
type OptBoxes = { a: Box; b?: Box };

function main() {
  const o1: OptBoxes = { a: { x: ["one", "two"] } };
  const o2: OptBoxes = { a: { x: ["a"] }, b: { x: ["b1", "b2", "b3"] } };
  const ks: ("a" | "b")[] = ["a", "b"];
  for (const k of ks) {
    const v = o1[k];
    print(v !== undefined ? (v.x.length as i64) : -1);
  }
  for (const k of ks) {
    const v = o2[k];
    print(v !== undefined ? (v.x.length as i64) : -1);
  }
}
`,
  );
  same(out, "2\n-1\n1\n3\n", "optional non-Copy object field");
});

test("union of objects indexed by key union (homogeneous non-Copy and heterogeneous)", () => {
  const out = runProgram(
    "union_of_objects",
    `
type HomoA = { a: string[]; b: string[]; tag: "a" };
type HomoB = { a: string[]; b: string[]; tag: "b" };
type Homo = HomoA | HomoB;

type HeteroA = { a: i64; b: i64 };
type HeteroB = { a: string[]; b: string[] };
type Hetero = HeteroA | HeteroB;

function readHomo(u: Ref<Homo>, k: "a" | "b"): usize {
  return u[k].length;
}

function describeHetero(u: Ref<Hetero>, k: "a" | "b"): string {
  const v = u[k];
  if (typeof v === "number") return "num:" + String(v);
  return "arr:" + String(v.length);
}

function main() {
  const h1: Homo = { a: ["x"], b: ["y", "z"], tag: "a" };
  const h2: Homo = { a: ["p", "q", "r"], b: [], tag: "b" };
  const ks: ("a" | "b")[] = ["a", "b"];
  for (const k of ks) print(readHomo(h1, k));
  for (const k of ks) print(readHomo(h2, k));

  const u1: Hetero = { a: 7, b: 9 };
  const u2: Hetero = { a: ["one"], b: ["two", "three"] };
  for (const k of ks) print(describeHetero(u1, k));
  for (const k of ks) print(describeHetero(u2, k));
}
`,
  );
  same(
    out,
    "1\n2\n3\n0\nnum:7\nnum:9\narr:1\narr:2\n",
    "union of objects indexed by key union",
  );
});

test("recursive field indexed by key union", () => {
  const out = runProgram(
    "recursive_field",
    `
type Node = { val: i64; next?: Node };
type Pair = { left: Node; right: Node };

function sumNode(n: Ref<Node>): i64 {
  return n.next !== undefined ? n.val + sumNode(n.next) : n.val;
}

function main() {
  const pair: Pair = {
    left: { val: 1, next: { val: 2 } },
    right: { val: 10, next: { val: 20, next: { val: 30 } } },
  };
  const ks: ("left" | "right")[] = ["left", "right"];
  for (const k of ks) {
    const n = pair[k];
    print(n.val, sumNode(n));
  }

  const root: Node = { val: 7, next: { val: 11 } };
  const nodeKeys: ("val" | "next")[] = ["val", "next"];
  for (const k of nodeKeys) {
    const v = root[k];
    if (typeof v === "number") print("val:" + String(v));
    else if (v !== undefined) print("next:" + String(v.val));
    else print("none");
  }
}
`,
  );
  same(
    out,
    "1 3\n10 60\nval:7\nnext:11\n",
    "recursive field indexed by key union",
  );
});

test("Mut<T> field read through shared Ref<Obj> via key union", () => {
  const out = runProgram(
    "mut_field_shared_ref",
    `
type Holders = { a: Mut<i64>; b: Mut<i64> };

function readHeld(h: Ref<Holders>, k: "a" | "b"): i64 {
  const r = h[k];
  return r;
}

function main() {
  let x: i64 = 100;
  let y: i64 = 200;
  const h: Holders = { a: x, b: y };
  const ks: ("a" | "b")[] = ["a", "b"];
  for (const k of ks) {
    print(readHeld(h, k));
  }
}
`,
  );
  same(out, "100\n200\n", "Mut<T> field through shared Ref<Obj>");
});

test("class instance indexed by key union", () => {
  const out = runProgram(
    "class_instance",
    `
class Stats {
  hits: i64;
  misses: i64;
  tags: string[];

  constructor(hits: i64, misses: i64, tags: string[]) {
    this.hits = hits;
    this.misses = misses;
    this.tags = tags;
  }
}

function main() {
  const s = new Stats(12, 3, ["fast", "warm"]);
  const numKeys: ("hits" | "misses")[] = ["hits", "misses"];
  for (const k of numKeys) {
    print(s[k]);
  }
  const mixKeys: ("hits" | "tags")[] = ["hits", "tags"];
  for (const k of mixKeys) {
    const v = s[k];
    if (typeof v === "number") print("n:" + String(v));
    else print("t:" + String(v.length));
  }
}
`,
  );
  same(out, "12\n3\nn:12\nt:2\n", "class instance indexed by key union");
});

test("compile error: compound assignment obj[k] += 1 and delete obj[k] are refused", () => {
  expectError(
    "compound_assign_key_union",
    `
function main() {
  let obj = { a: 1, b: 2 };
  const k: "a" | "b" = "a";
  obj[k] += 1;
}
`,
    "E0120",
    "",
  );
  expectError(
    "delete_key_union",
    `
function main() {
  let obj: { a?: i64; b?: i64 } = { a: 1, b: 2 };
  const k: "a" | "b" = "a";
  delete obj[k];
}
`,
    "E0801",
    "",
  );
});
