// `fishc build --addon`: the declarations and wrappers generated for a file's exports, in process,
// and an addon built by the native fishc. Loading one takes Node or Bun, which no test runs; the
// declarations are what a JavaScript caller sees, so they are what is checked here.
import { spawnSync } from "std:child_process";
import { existsSync, readFileSync, statSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { addonOf, type Addon } from "../../src/addon.fsh";
import {
  fishc,
  fishcPath,
  removed,
  same,
  scratch,
  type Ran,
} from "./support.fsh";

const SAMPLE = `export type Point = { x: f64; y: f64 };
interface Tagged { name: string; score?: i32; tags: string[] }
export function add(a: i64, b: i64): i64 {
  return a + b;
}
export function mid(p: Point, q: Point): Point {
  return { x: (p.x + q.x) / 2, y: (p.y + q.y) / 2 };
}
export function first(xs: string[]): string | null {
  return xs.length > 0 ? xs[0] : null;
}
export function tagged(t: Tagged): Tagged {
  return t;
}
export function bytes(b: u8[]): u8[] {
  return b;
}
export function big(n: bigint): bigint {
  return n;
}
export function fail(message: string): void throws Error {
  throw new Error(message);
}
export async function later(n: i64): Promise<Point> {
  return { x: n as f64, y: 0 };
}
@allow("dead-code") function hidden(): void {}
`;

function sampleAddon(): Addon {
  try {
    return addonOf(SAMPLE, "./sample.fsh");
  } catch (e) {
    assert(false, `the sample: ${e.message}`);
    return { fish: "", glue: "", dts: "" };
  }
}

test("an addon's .d.ts declares each export as JavaScript sees it", () => {
  const made = sampleAddon();
  same(
    made.dts,
    `export declare function add(a: number, b: number): number;
export declare function mid(p: { x: number; y: number }, q: { x: number; y: number }): { x: number; y: number };
export declare function first(xs: (string)[]): string | null;
export declare function tagged(t: { name: string; score?: number; tags: (string)[] }): { name: string; score?: number; tags: (string)[] };
export declare function bytes(b: Uint8Array): Uint8Array;
export declare function big(n: bigint): bigint;
export declare function fail(message: string): void;
export declare function later(n: number): Promise<{ x: number; y: number }>;
`,
    "the declarations",
  );
  assert(
    made.fish.startsWith(
      `import { add, mid, first, tagged, bytes, big, fail, later } from "./sample.fsh";`,
    ),
    "the generated entry imports every export",
  );
  assert(
    made.glue.includes(
      `napi_create_function(env, cString("later"), 5, fishaddon_cb_later, nullPtr<u8>() as Ptr<u8>, mutPtrOf(fnVal));`,
    ) && made.glue.includes("export function napi_register_module_v1("),
    "the Fish glue registers each export under its own name",
  );
});

function refusal(src: string): string {
  try {
    addonOf(src, "./x.fsh");
  } catch (e) {
    return e.message;
  }
  return "";
}

test("what can't cross to JavaScript is refused, naming why", () => {
  same(
    refusal(`export function f(x: [i64, i64]): void {}`),
    "an addon can't pass a tuple to JavaScript; use an object type",
    "a tuple",
  );
  same(
    refusal(`export function f(x: i64 | string): void {}`),
    "an addon can't pass this union to JavaScript; only 'T | null' and 'T | undefined' cross",
    "a union",
  );
  same(
    refusal(`export function f(x: Missing): void {}`),
    "an addon can't pass 'Missing' to JavaScript; it isn't a type this file declares; declare it here with 'type Missing = ...'",
    "an unknown name",
  );
  same(
    refusal(
      `type Tree = { kids: Tree[] };\nexport function f(t: Tree): void {}`,
    ),
    "an addon can't pass 'Tree' to JavaScript; it holds itself, which a JavaScript value can't",
    "a type holding itself",
  );
  same(
    refusal(`export function f<T>(x: T): void {}`),
    "an addon can't export a generic function, which JavaScript calls with no types; export one for each type",
    "a generic",
  );
  same(
    refusal(`export function f(x: i64) {}`),
    "'f' needs its return type written to be exported to JavaScript, 'void' if it returns nothing",
    "no return type",
  );
  same(
    refusal(`export async function f(): Promise<u8[]> { return []; }`),
    "an async export's result crosses back to JavaScript as JSON, which has no bigint or bytes; give it as a string",
    "bytes from an async export",
  );
  same(
    refusal(`function f(): void {}`),
    "an addon has nothing for JavaScript to call; mark functions with 'export'",
    "no exports",
  );
});

test(
  "fishc build --addon writes the .node and its .d.ts",
  () => {
    const root = scratch("fish-addon-");
    try {
      builds(root);
    } catch (e) {
      assert(false, `the addon's files: ${e.message}`);
    }
    removed(root);
  },
  { timeout: 120_000 },
);

/** @throws {IoError} */
function builds(root: string): void {
  writeFileSync(join(root, "sample.fsh"), SAMPLE);
  const built = fishc(root, ["build", "--addon", "sample.fsh"]);
  same(`${built.code} ${built.err}`, "0 ", "the build");
  assert(existsSync(join(root, "sample.node")), "no sample.node");
  same(
    readFileSync(join(root, "sample.d.ts"), "utf8"),
    sampleAddon().dts,
    "the .d.ts beside it",
  );
  const named = fishc(root, [
    "build",
    "--addon",
    "sample.fsh",
    "-o",
    "out/lib.node",
  ]);
  assert(
    named.code === 1 && named.err.length > 0,
    "a missing output directory is an error",
  );
  writeFileSync(
    join(root, "bad.fsh"),
    `export function f(x: [i64, i64]): void {}\n`,
  );
  const refused = fishc(root, ["build", "--addon", "bad.fsh"]);
  assert(
    refused.code === 1 &&
      refused.err.includes(
        "bad.fsh:1:22: error[E1003]: an addon can't pass a tuple to JavaScript",
      ),
    `the refusal: ${refused.err}`,
  );
}

test(
  "fishc build --addon --cache keeps the addon in the cache and its declarations beside the file",
  () => {
    const root = scratch("fish-addon-cache-");
    try {
      caches(root);
    } catch (e) {
      assert(false, `the cached addon: ${e.message}`);
    }
    removed(root);
  },
  { timeout: 240_000 },
);

// fishc in `root` with its cache in `root/cache`, as a Bun plugin runs it.
function cached(root: string, args: string[]): Ran {
  const run = spawnSync(
    "env",
    [`FISH_CACHE_DIR=${join(root, "cache")}`, fishcPath(), ...args],
    { cwd: root },
  );
  const decoder = new TextDecoder();
  return {
    code: run.status ?? -1,
    out: decoder.decode(run.stdout),
    err: decoder.decode(run.stderr),
  };
}

/** @throws {IoError} */
function caches(root: string): void {
  writeFileSync(
    join(root, "math.fsh"),
    `export function add(a: i64, b: i64): i64 {\n  return a + b;\n}\n`,
  );
  const first = cached(root, ["build", "--addon", "math.fsh", "--cache"]);
  same(`${first.code} ${first.err}`, "0 ", "the first build");
  const path = first.out.trim();
  assert(
    path.startsWith(join(root, "cache", "addons", "dev")) &&
      path.endsWith("addon.node") &&
      existsSync(path),
    `the path printed: ${first.out}`,
  );
  assert(
    !existsSync(join(root, "math.node")),
    "nothing is written beside the file but its declarations",
  );
  same(
    readFileSync(join(root, "math.d.fsh.ts"), "utf8"),
    "export declare function add(a: number, b: number): number;\n",
    "the declarations TypeScript finds for ./math.fsh",
  );
  const built = statSync(path).mtimeMs;
  const again = cached(root, ["build", "--addon", "math.fsh", "--cache"]);
  same(
    `${again.code} ${again.out.trim()} ${again.err}`,
    `0 ${path} `,
    "the second import",
  );
  assert(
    statSync(path).mtimeMs === built,
    "an unchanged file isn't built again",
  );
  writeFileSync(
    join(root, "math.fsh"),
    `export function add(a: i64, b: i64): i64 {\n  return a + b;\n}\nexport function neg(a: i64): i64 {\n  return -a;\n}\n`,
  );
  const edited = cached(root, ["build", "--addon", "math.fsh", "--cache"]);
  same(
    `${edited.code} ${edited.out.trim()} ${edited.err}`,
    `0 ${path} `,
    "the import after an edit",
  );
  assert(statSync(path).mtimeMs !== built, "an edited file is built again");
  same(
    readFileSync(join(root, "math.d.fsh.ts"), "utf8"),
    "export declare function add(a: number, b: number): number;\nexport declare function neg(a: number): number;\n",
    "the declarations after the edit",
  );
  const release = cached(root, [
    "build",
    "--addon",
    "math.fsh",
    "--cache",
    "--release",
  ]);
  assert(
    release.code === 0 &&
      release.out.trim().startsWith(join(root, "cache", "addons", "release")),
    `a release build is kept apart: ${release.out}${release.err}`,
  );
  for (const args of [
    ["build", "--addon", "math.fsh", "--cache", "-o", "x.node"],
    ["build", "--addon", "math.fsh", "--cache", "-g"],
    ["build", "math.fsh", "--cache"],
  ]) {
    const refused = cached(root, args.clone());
    assert(
      refused.code !== 0 &&
        refused.err.includes(
          "fishc build --addon <file.fsh> --cache [--release]",
        ),
      `fishc ${args.join(" ")}: ${refused.err}`,
    );
  }
}
