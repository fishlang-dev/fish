// The public API a package's lib exports, and the changes between two versions that break code
// written against the older, in process through the compiler's compat module.
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { breakingChanges, publicApi } from "../../src/compat.fsh";
import { removed, same, scratch } from "./support.fsh";

// A package under `root` at `name` whose files are `files`, by path from the package.
function unpackedAt(
  root: string,
  name: string,
  files: Ref<[string, string][]>,
): string {
  const dir = join(root, name);
  for (const [path, contents] of files) {
    try {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), contents);
    } catch (e) {
      assert(false, `can't write ${path}: ${e.message}`);
    }
  }
  return dir;
}

// The breaking changes from a lib holding `before` to one holding `after`, one per line.
function changes(before: string, after: string): string {
  const root = scratch("fish-compat-");
  let found = "";
  try {
    const old = publicApi(
      unpackedAt(root, "old", [["src/lib.fsh", before]]),
      "src/lib.fsh",
    );
    const now = publicApi(
      unpackedAt(root, "new", [["src/lib.fsh", after]]),
      "src/lib.fsh",
    );
    found = breakingChanges(old, now).join("\n");
  } catch (e) {
    assert(false, `can't read the API: ${e.message}`);
  }
  removed(root);
  return found;
}

test(
  "the API is each exported name and public member, with the signatures as written",
  () => {
    const root = scratch("fish-compat-");
    try {
      const dir = unpackedAt(root, "p", [
        [
          "src/lib.fsh",
          `export function f<T>(a: i64, b?: string, ...rest: T[]): string { return ""; }\nfunction hidden(): void {}\nexport class C {\n  x: i64;\n  private y: i64;\n  #z: i64;\n  constructor(public readonly id: string) { this.x = 1; this.y = 2; this.#z = 3; }\n  get n(): i64 { return 1; }\n}\nexport interface I { a: i64; b?: string; m(x: i64): void }\nexport enum E { A, B = 2 }\nexport const K: i64 = 1;\nexport { f as g };\nexport * as more from "./more.fsh";\n`,
        ],
        ["src/more.fsh", `export type T = string | i64;\n`],
      ]);
      const api = publicApi(dir, "src/lib.fsh");
      same(
        api
          .map(
            (e) =>
              `${e.key}: ${e.text}${e.params !== undefined ? ` (${e.params!.map((p) => `${p.rest ? "..." : ""}${p.optional ? "?" : ""}${p.type}`).join(", ")})` : ""}${e.required ? " required" : ""}`,
          )
          .join("\n"),
        [
          "C: class",
          "C.constructor: constructor => inferred (string)",
          "C.get n: get => i64 ()",
          "C.id: field readonly: string",
          "C.x: field: i64",
          "E: enum",
          "E.A: member required",
          "E.B: member = 2 required",
          "I: interface",
          "I.a: property: i64 required",
          "I.b: property?: string",
          "I.m: method => void (i64) required",
          "K: const: i64",
          "f: function < T > => string (i64, ?string, ...T [ ])",
          "g: function < T > => string (i64, ?string, ...T [ ])",
          "more.T: type = string | i64",
        ].join("\n"),
        "the API",
      );
    } catch (e) {
      assert(false, `can't read the API: ${e.message}`);
    }
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "removed names, changed signatures and new required parameters break the API",
  () => {
    same(
      changes(
        `export function a(): i64 { return 1; }\nexport function b(x: i64): i64 { return x; }\n`,
        `export function b(x: i64, y: i64): i64 { return x; }\n`,
      ),
      "removed function 'a'\nfunction 'b' takes a new required parameter 2",
      "a removed function and a new parameter",
    );
    same(
      changes(
        `export function b(x: i64, y?: i64): i64 { return x; }\n`,
        `export function b(x: string, y: i64): i64 { return 1; }\n`,
      ),
      "changed parameter 1 of function 'b'\nparameter 2 of function 'b' is no longer optional",
      "changed parameters",
    );
    same(
      changes(
        `export function b(): i64 { return 1; }\n`,
        `export function b(): string { return ""; }\n`,
      ),
      "changed function 'b'",
      "a changed return type",
    );
    same(
      changes(
        `export interface I { a: i64 }\nexport enum E { A }\n`,
        `export interface I { a: i64; b: i64 }\nexport enum E { A, B }\n`,
      ),
      "added enum member 'E.B', which code written against the earlier version doesn't give or cover\nadded property 'I.b', which code written against the earlier version doesn't give or cover",
      "required members added",
    );
    same(
      changes(
        `export class C { x: i64 = 1; m(a: i64): i64 { return a; } }\n`,
        `export class C { x: string = ""; }\n`,
      ),
      "removed method 'C.m'\nchanged field 'C.x'",
      "class members",
    );
  },
  { timeout: 60_000 },
);

test(
  "additions, optional parameters, private members and layout keep the API compatible",
  () => {
    same(
      changes(
        `export function b(x: i64): i64 { return x; }\nexport interface I { a: i64 }\nexport class C { x: i64 = 1; }\n`,
        `// reformatted\nexport function b(\n  x: i64,\n  y?: i64,\n): i64 {\n  return x;\n}\nexport function c(): void {}\nexport interface I {\n  a: i64;\n  b?: string;\n}\nexport class C {\n  x: i64 = 1;\n  private y: i64 = 2;\n  m(): void {}\n}\n`,
      ),
      "",
      "compatible changes",
    );
  },
  { timeout: 60_000 },
);
