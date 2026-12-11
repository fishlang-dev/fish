// The npm bundler, in process: what a JS file imports and exports as its tokens say, where Node
// resolves an import, a .ts file's JavaScript with its types erased, and the bundle the engine
// loads, with the refusals a package gets.
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join, relative } from "std:path";
import {
  browserBundle,
  bundle,
  bundleKept,
  npmPartsIn,
  NPM_MARK,
  type NpmPart,
} from "../../src/bundle.fsh";
import { eraseTypes } from "../../src/erase.fsh";
import { scanJs } from "../../src/jsimports.fsh";
import { resolveJs } from "../../src/noderesolve.fsh";
import { removed, same, scratch, write } from "./support.fsh";

// A project directory holding these files.
function project(files: Ref<[string, string][]>): string {
  const dir = scratch("fish-bundle-");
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

// A .ts file's JavaScript, or the refusal's message.
function erased(src: string): string {
  try {
    return eraseTypes(src);
  } catch (e) {
    return `refused: ${e.message}`;
  }
}

// Each import a scan found, as `kind specifier [names]`.
function imports(src: string): string {
  return scanJs(src)
    .imports.map((i) => `${i.kind} ${i.specifier} [${i.names.join(",")}]`)
    .join("\n");
}

test("a scan finds static, dynamic and require imports with the names they take, past regexes and templates", () => {
  same(
    imports(`import def, { a as b, "c" } from "./x.js";
import * as ns from 'y';
import "side";
export * from "star";
export { q as r } from "re";
export const k = 1;
const re = /from "nope"/g, d = 4 / 2 / 1;
const t = \`a \${ require("inner") } b\`;
if (x) /import "z"/.test(s);
const m = await import("dyn");
obj.require("no");
`),
    "import ./x.js [default,a,c]\nimport y [*]\nimport side []\nimport star [*]\nimport re [q]\nrequire inner []\ndynamic dyn []",
    "the imports",
  );
});

test("a file is an ES module by a top-level import, export or import.meta, as Node detects one", () => {
  assert(scanJs("export const a = 1;\n").esm, "an export");
  assert(scanJs("console.log(import.meta.url);\n").esm, "import.meta");
  assert(
    !scanJs("const m = await import('x');\nmodule.exports = 1;\n").esm,
    "a dynamic import alone",
  );
  assert(
    !scanJs("function f() { return { export: 1 }; }\n").esm,
    "an export key",
  );
});

test("a CommonJS file's exports are found as cjs-module-lexer finds them", () => {
  const s = scanJs(`exports.foo = 1;
module.exports.bar = 2;
exports["baz-q"] = 3;
Object.defineProperty(exports, "qux", { value: 4 });
module.exports = { one, two: 2, ...require("spread"), get three() { return 3; } };
__exportStar(require("./star"), exports);
module.exports = require("./whole");
`);
  same(s.exported.join(","), "foo,bar,baz-q,qux,one,two,three", "the names");
  same(s.reexported.join(","), "spread,./star,./whole", "the re-exports");
});

test("a .ts file's types are blanked, keeping every line and column", () => {
  const src = `import type { T } from "./t";
interface Point { x: number }
export function f<A>(a: A, b?: string): A { return a as A; }
const g = (x: number): number => x!;
class C<T> extends Base<T> implements I {
  private n: number = 0;
  declare d: string;
  m(this: C<T>, x?: T): void {}
}
`;
  const out = erased(src);
  same(
    out.split("\n").length.toString(),
    src.split("\n").length.toString(),
    "the line count",
  );
  same(
    out.replace(/ +/g, " ").trim(),
    "export function f (a , b ) { return a ; }\nconst g = (x ) => x ;\nclass C extends Base {\n n = 0;\n \n m( x ) {}\n}",
    "the JavaScript",
  );
});

test("an enum becomes tsc's object, a parameter property an assignment, and a type-only import goes", () => {
  const out = erased(`import { Shape, make, type Kind } from "./shapes";
enum E { A, B = 5, C, D = "d" }
class P { constructor(public x: number, readonly y: string) { make(); } }
`);
  assert(
    !out.includes("Shape") &&
      !out.includes("Kind") &&
      out.includes(`import { make } from "./shapes";`),
    `the import: ${out}`,
  );
  assert(
    out.includes(
      `var E; (function (E) { E[E["A"] = 0] = "A"; E[E["B"] = 5] = "B"; E[E["C"] = 6] = "C"; E["D"] = "d"; })(E || (E = {}));`,
    ),
    `the enum: ${out}`,
  );
  assert(
    out.includes("{ this.x = x; this.y = y; make(); }"),
    `the parameter properties: ${out}`,
  );
});

test("a namespace holding values is refused where it is written", () => {
  same(
    erased("const a = 1;\nnamespace N { export const x = 1; }\n"),
    "refused: namespaces holding values aren't supported in a .ts file run in the JS engine yet",
    "the refusal",
  );
});

// Where `specifier` imported from `src/main.js` resolves, relative to the project.
function resolved(dir: string, specifier: string, required: boolean): string {
  const r = resolveJs(join(dir, "src", "main.js"), specifier, required);
  if (r.kind === "file") return relative(dir, r.file);
  return r.kind === "builtin" ? `builtin ${r.name}` : `missing: ${r.why}`;
}

test("imports resolve as Node resolves them: exports conditions and patterns, imports, main and index", () => {
  const dir = project([
    ["package.json", `{"name":"app","imports":{"#util":"./src/util.js"}}`],
    ["src/util.js", ""],
    ["src/local.ts", ""],
    [
      "node_modules/dual/package.json",
      `{"name":"dual","exports":{".":{"types":"./d.ts","import":"./i.mjs","require":"./r.cjs"},"./sub/*":"./lib/*.js","./hidden":null}}`,
    ],
    ["node_modules/dual/i.mjs", ""],
    ["node_modules/dual/r.cjs", ""],
    ["node_modules/dual/lib/a.js", ""],
    ["node_modules/old/package.json", `{"name":"old","main":"lib/index"}`],
    ["node_modules/old/lib/index.js", ""],
    ["node_modules/old/extra.js", ""],
    ["node_modules/bare/index.js", ""],
  ]);
  same(resolved(dir, "dual", false), "node_modules/dual/i.mjs", "an import");
  same(resolved(dir, "dual", true), "node_modules/dual/r.cjs", "a require");
  same(
    resolved(dir, "dual/sub/a", false),
    "node_modules/dual/lib/a.js",
    "a pattern",
  );
  assert(
    resolved(dir, "dual/hidden", false).startsWith(
      "missing: the package.json 'exports' of 'dual/hidden' gives no file for './hidden'",
    ),
    "an excluded subpath",
  );
  same(
    resolved(dir, "old", false),
    "node_modules/old/lib/index.js",
    "main without an extension",
  );
  same(
    resolved(dir, "old/extra", true),
    "node_modules/old/extra.js",
    "a subpath",
  );
  same(resolved(dir, "bare", false), "node_modules/bare/index.js", "an index");
  same(resolved(dir, "#util", false), "src/util.js", "a private import");
  same(
    resolved(dir, "./local.js", false),
    "src/local.ts",
    "a .js path's TypeScript source",
  );
  same(resolved(dir, "node:fs", false), "builtin fs", "node:");
  same(
    resolved(dir, "path/posix", true),
    "builtin path/posix",
    "a bare built-in",
  );
  same(resolved(dir, "bun:sqlite", false), "builtin bun:sqlite", "Bun's");
  assert(
    resolved(dir, "nothere", false).startsWith(
      "missing: can't find the package 'nothere'",
    ),
    "a missing package",
  );
  removed(dir);
});

const AT = { start: 0 as usize, end: 1 as usize };

// The bundle of the packages `specifiers` from `dir`, or the refusal's message.
function bundled(dir: string, specifiers: string[]): string {
  let packages: {
    specifier: string;
    dir: string;
    at: { start: usize; end: usize };
  }[] = [];
  for (const specifier of specifiers)
    packages.push({ specifier, dir, at: { start: AT.start, end: AT.end } });
  let used: usize[] = [];
  for (let i: usize = 0; i < packages.length; i++) used.push(i);
  try {
    return bundle(packages, used);
  } catch (e) {
    return `refused: ${e.message}`;
  }
}

type Bundle = {
  modules: Record<string, string>;
  links: Record<string, Record<string, string>>;
};

function parsed(text: string): Bundle {
  try {
    return JSON.parse<Bundle>(text);
  } catch (_e) {
    assert(false, `not a bundle: ${text}`);
    return { modules: {}, links: {} };
  }
}

test("a bundle holds each module by its path, ES modules as written and CommonJS through the registry", () => {
  const dir = project([
    [
      "node_modules/esm/package.json",
      `{"name":"esm","type":"module","main":"index.js"}`,
    ],
    [
      "node_modules/esm/index.js",
      `import dep, { named } from "dep";\nimport { join } from "node:path";\nexport const v = named;\n`,
    ],
    ["node_modules/dep/package.json", `{"name":"dep","main":"main.js"}`],
    [
      "node_modules/dep/main.js",
      `exports.named = require("./data.json").k;\ntry { require("optional-missing"); } catch {}\n`,
    ],
    ["node_modules/dep/data.json", `{"k": 1}`],
  ]);
  const b = parsed(bundled(dir, ["esm", "dep"]));
  same(
    b.modules["node_modules/esm/index.js"]!,
    `import dep, { named } from "dep";\nimport { join } from "node:path";\nexport const v = named;\n`,
    "an ES module as written",
  );
  same(
    JSON.stringify(b.links["node_modules/esm/index.js"]!),
    `{"dep":"node_modules/dep/main.js","node:path":"node:path"}`,
    "its links",
  );
  assert(
    b.modules["node_modules/dep/main.js"]!.includes(`export { n0 as named };`),
    `the facade: ${b.modules["node_modules/dep/main.js"]!}`,
  );
  assert(
    b.modules["fish:cjs"]!.includes(
      `case "node_modules/dep/data.json": return function (exports, require, module) { module.exports = {"k": 1}; };`,
    ),
    "the JSON file",
  );
  same(
    JSON.stringify(b.links["node_modules/dep/main.js"]!),
    `{"./data.json":"node_modules/dep/data.json"}`,
    "an unresolved require left to fail when it runs",
  );
  same(
    b.modules["fish:packages"]!,
    `import "fish:globals";\nimport { load, namespace } from "fish:cjs";\nexport * as p0 from "node_modules/esm/index.js";\nexport const p1 = namespace(load("node_modules/dep/main.js"));\n`,
    "the entry",
  );
  assert(b.modules["node:path"] !== undefined, "the path shim");
  removed(dir);
});

test("a package needing a Node built-in, directly or through another, or with no JS, is refused", () => {
  const dir = project([
    ["node_modules/usesfs/package.json", `{"name":"usesfs","main":"i.js"}`],
    [
      "node_modules/usesfs/i.js",
      `module.exports = require("fs").readFileSync;\n`,
    ],
    ["node_modules/wrap/package.json", `{"name":"wrap","main":"i.js"}`],
    ["node_modules/wrap/i.js", `module.exports = require("usesfs");\n`],
    [
      "node_modules/bunny/index.mjs",
      `import { Database } from "bun:sqlite";\nexport { Database };\n`,
    ],
    [
      "node_modules/bunny/package.json",
      `{"name":"bunny","exports":"./index.mjs"}`,
    ],
    [
      "node_modules/typesonly/package.json",
      `{"name":"typesonly","types":"index.d.ts"}`,
    ],
    [
      "node_modules/broken/package.json",
      `{"name":"broken","type":"module","main":"i.js"}`,
    ],
    ["node_modules/broken/i.js", `import { x } from "./gone.js";\n`],
  ]);
  same(
    bundled(dir, ["usesfs"]),
    "refused: 'usesfs' needs Node's 'fs' module, which a package's JS can't use in Fish yet",
    "fs",
  );
  same(
    bundled(dir, ["wrap"]),
    "refused: 'wrap' needs Node's 'fs' module through 'usesfs', which a package's JS can't use in Fish yet",
    "fs through another",
  );
  same(
    bundled(dir, ["bunny"]),
    "refused: 'bunny' needs Bun's own 'bun:sqlite' module, which a package's JS can't use in Fish yet",
    "Bun's",
  );
  same(
    bundled(dir, ["typesonly"]),
    "refused: 'typesonly' has no JS Fish could bundle: its package.json gives no 'main', and it has no index.js",
    "no JS",
  );
  assert(
    bundled(dir, ["broken"]).startsWith(
      "refused: 'broken' has no JS Fish could bundle: './gone.js', imported by 'node_modules/broken/i.js', can't be found",
    ),
    "a missing import",
  );
  removed(dir);
});

// A frontend's files as the browser bundle gives them, `path:` then the source, or the refusal.
function browserFiles(dir: string): string {
  try {
    return browserBundle(join(dir, "web", "main.ts"), "web/main.ts", {
      start: 0,
      end: 0,
    })
      .files.map(([path, source]) => `${path}:\n${source}`)
      .join("");
  } catch (e) {
    return `refused: ${e.message}`;
  }
}

test("a frontend bundles as native ES modules, each import rewritten to its module's URL, under the browser conditions", () => {
  const dir = project([
    [
      "web/main.ts",
      `import { a } from "./a.ts";\nimport kit from 'kit';\nconst n: number = a + kit.v;\nexport const later = () => import("./a.ts");\n`,
    ],
    ["web/a.ts", `export const a: number = 1;\n`],
    [
      "node_modules/kit/package.json",
      `{"name":"kit","exports":{"node":"./node.js","browser":"./browser.js"}}`,
    ],
    ["node_modules/kit/browser.js", `module.exports = { v: 2 };\n`],
    ["node_modules/kit/node.js", `module.exports = { v: 3 };\n`],
  ]);
  const files = browserFiles(dir);
  assert(
    files.startsWith(
      `main.js:\nimport "./_fish/globals.js";\nimport { a } from "./_fish/1.js";\nimport kit from "./_fish/2.js";\n`,
    ),
    `the entry: ${files}`,
  );
  assert(
    files.includes(`import("./_fish/1.js")`),
    `a dynamic import: ${files}`,
  );
  assert(files.includes(`_fish/1.js:\nexport const a`), `the module: ${files}`);
  assert(
    files.includes(`_fish/2.js:\nimport { load } from "./cjs.js";`),
    `the facade: ${files}`,
  );
  assert(
    files.includes("browser.js") && !files.includes("node.js"),
    `the browser condition: ${files}`,
  );
  assert(
    files.includes(
      `_fish/globals.js:\nglobalThis.process ??= { env: { NODE_ENV: "production" } };`,
    ),
    `the globals: ${files}`,
  );
  removed(dir);
});

test("a frontend importing one of Node's own modules is refused", () => {
  const dir = project([
    [
      "web/main.ts",
      `import { readFileSync } from "node:fs";\nreadFileSync("x");\n`,
    ],
  ]);
  same(
    browserFiles(dir),
    "refused: 'main.ts' imports 'node:fs', one of Node's own modules, which a browser doesn't have; use a package written for the browser, or move that code to the server",
    "the refusal",
  );
  removed(dir);
});

// The npm packages the bundle of `specifiers` from `dir` kept, as `name@version direct -> deps`.
function kept(dir: string, specifiers: string[]): string[] {
  let packages: {
    specifier: string;
    dir: string;
    at: { start: usize; end: usize };
  }[] = [];
  for (const specifier of specifiers)
    packages.push({ specifier, dir, at: { start: AT.start, end: AT.end } });
  let used: usize[] = [];
  for (let i: usize = 0; i < packages.length; i++) used.push(i);
  try {
    return bundleKept(packages, used).npm.map(
      (p) =>
        `${p.name}@${p.version}${p.direct ? " direct" : ""} -> ${p.dependsOn.join(",")}`,
    );
  } catch (e) {
    return [`refused: ${e.message}`];
  }
}

function keptHashes(dir: string, specifier: string): string[] {
  let packages = [{ specifier, dir, at: { start: AT.start, end: AT.end } }];
  let used: usize[] = [0];
  try {
    return bundleKept(packages, used).npm.map((p) => p.sha256);
  } catch (e) {
    return [`refused: ${e.message}`];
  }
}

test("a bundle names the npm packages it kept, with what imports what, and not those it left out", () => {
  const dir = project([
    [
      "node_modules/app-lib/package.json",
      `{"name":"app-lib","version":"2.1.0","main":"index.js"}`,
    ],
    ["node_modules/app-lib/index.js", `exports.x = require("@scope/dep").y;\n`],
    ["node_modules/app-lib/unused.js", `exports.never = 1;\n`],
    [
      "node_modules/@scope/dep/package.json",
      `{"name":"@scope/dep","version":"1.0.3","main":"main.js"}`,
    ],
    ["node_modules/@scope/dep/main.js", `exports.y = 1;\n`],
    [
      "node_modules/declared-only/package.json",
      `{"name":"declared-only","version":"9.9.9"}`,
    ],
    ["node_modules/declared-only/index.js", ""],
  ]);
  same(
    kept(dir, ["app-lib"]).join("\n"),
    "@scope/dep@1.0.3 -> \napp-lib@2.1.0 direct -> @scope/dep@1.0.3",
    "the kept packages",
  );
  const before = keptHashes(dir, "app-lib");
  write(join(dir, "node_modules/app-lib/unused.js"), "exports.never = 2;\n");
  same(
    keptHashes(dir, "app-lib").join(","),
    before.join(","),
    "a file the bundle left out doesn't change the hash",
  );
  write(join(dir, "node_modules/@scope/dep/main.js"), "exports.y = 2;\n");
  assert(
    keptHashes(dir, "app-lib")[0] !== before[0],
    "a kept file's change changes its package's hash",
  );
  removed(dir);
});

test("the kept packages read back from the IR lines that carry them, each once", () => {
  const part: NpmPart = {
    name: "a",
    version: "1.0.0",
    sha256: "ff",
    direct: true,
    dependsOn: [],
  };
  const line = `${NPM_MARK}${JSON.stringify(part)}`;
  const parts = npmPartsIn([line, "; other", line, `${NPM_MARK}not json`]);
  same(
    parts.map((p) => `${p.name}@${p.version} ${p.sha256}`).join(","),
    "a@1.0.0 ff",
    "the parts",
  );
});
