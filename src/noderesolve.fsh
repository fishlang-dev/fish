import { existsSync, readFileSync, realpathSync, statSync } from "std:fs";
import { dirname, join, resolve } from "std:path";
import { bestPattern } from "./typings.fsh";
import { vendoredNpmDir } from "./vendor.fsh";

// Where a JS import leads, as Node resolves it: a file by its real path, one of Node's or Bun's
// own modules, or why it leads nowhere, said in the words of a message.
export type Resolved =
  | { kind: "file"; file: string }
  | { kind: "builtin"; name: string }
  | { kind: "missing"; why: string };

// An `exports` or `imports` target: a path, a list tried in order, conditions in their own key
// order, or null, which excludes it.
type Target = string | null | Target[] | { [key: string]: Target };
type Manifest = {
  name?: string;
  main?: string;
  type?: string;
  exports?: Target;
  imports?: { [key: string]: Target };
};

// The conditions Node matches an `import` and a `require` under.
const IMPORT = ["import", "node", "default"];
const REQUIRE = ["require", "node", "default"];
// The conditions a browser bundler matches them under, as esbuild's and Vite's do.
const BROWSER_IMPORT = ["browser", "import", "default"];
const BROWSER_REQUIRE = ["browser", "require", "default"];

// Node's own modules, fixed so the answer doesn't depend on the runtime compiling or surveying.
export const NODE_MODULES = new Set([
  "assert",
  "async_hooks",
  "buffer",
  "child_process",
  "cluster",
  "console",
  "constants",
  "crypto",
  "dgram",
  "diagnostics_channel",
  "dns",
  "domain",
  "events",
  "fs",
  "http",
  "http2",
  "https",
  "inspector",
  "module",
  "net",
  "os",
  "path",
  "perf_hooks",
  "process",
  "punycode",
  "querystring",
  "readline",
  "repl",
  "stream",
  "string_decoder",
  "sys",
  "timers",
  "tls",
  "trace_events",
  "tty",
  "url",
  "util",
  "v8",
  "vm",
  "wasi",
  "worker_threads",
  "zlib",
]);

// What a path without its extension is tried with: Node's, then TypeScript's, as Bun tries them.
const EXTENSIONS = [".js", ".mjs", ".cjs", ".ts", ".mts", ".cts", ".json"];

function isFile(path: string): boolean {
  if (!existsSync(path)) return false;
  try {
    return statSync(path).isFile();
  } catch (_e) {
    return false;
  }
}

function isDirectory(path: string): boolean {
  if (!existsSync(path)) return false;
  try {
    return statSync(path).isDirectory();
  } catch (_e) {
    return false;
  }
}

function real(path: string): string {
  try {
    return realpathSync(path);
  } catch (_e) {
    return path;
  }
}

// A package.json's fields that say where its JS is; one that can't be read, isn't JSON or holds
// fields of other types says nothing.
function manifestAt(dir: string): Manifest | undefined {
  const path = join(dir, "package.json");
  if (!isFile(path)) return undefined;
  try {
    const text = readFileSync(path, "utf8");
    if (!text.trimStart().startsWith("{")) return {};
    return JSON.parse<Manifest>(text);
  } catch (_e) {
    return {};
  }
}

// The nearest package.json at or above `dir`, with the directory holding it.
export function nearestManifest(
  dir: string,
): { dir: string; manifest: Manifest } | undefined {
  for (let d = dir; ; d = dirname(d)) {
    const m = manifestAt(d);
    if (m !== undefined) return { dir: d, manifest: m };
    if (dirname(d) === d) return undefined;
  }
}

// Whether a file is an ES module by where it is: its extension, else its package's `type`;
// undefined when only its syntax can tell, as Node then detects it.
export function moduleKind(file: string): "esm" | "cjs" | "json" | undefined {
  if (file.endsWith(".json")) return "json";
  if (file.endsWith(".mjs") || file.endsWith(".mts")) return "esm";
  if (file.endsWith(".cjs") || file.endsWith(".cts")) return "cjs";
  const near = nearestManifest(dirname(file));
  const type = near === undefined ? undefined : near.manifest.type;
  if (type === "module") return "esm";
  if (type === "commonjs") return "cjs";
  return undefined;
}

// The built-in module a specifier names: Node's, by `node:` or a bare built-in name, which
// Node prefers to a package of the same name, or Bun's.
export function builtinName(specifier: string): string | undefined {
  if (specifier === "bun" || specifier.startsWith("bun:")) return specifier;
  if (specifier.startsWith("node:")) return specifier.slice(5);
  return NODE_MODULES.has(specifier.split("/")[0]!) ? specifier : undefined;
}

const isPath = (s: string): boolean =>
  s === "." ||
  s === ".." ||
  s.startsWith("./") ||
  s.startsWith("../") ||
  s.startsWith("/");

// Where `specifier`, imported by the file `from`, leads: `required` for a `require` call, whose
// conditions differ from an `import`'s, and `browser` for code bundled to run in a browser.
export function resolveJs(
  from: string,
  specifier: string,
  required: boolean,
  browser = false,
): Resolved {
  const builtin = builtinName(specifier);
  if (builtin !== undefined) return { kind: "builtin", name: builtin };
  const conditions = browser
    ? required
      ? BROWSER_REQUIRE
      : BROWSER_IMPORT
    : required
      ? REQUIRE
      : IMPORT;
  const dir = dirname(from);
  if (specifier.startsWith("#"))
    return privateImport(dir, specifier, conditions);
  if (isPath(specifier)) {
    const path = resolve(dir, specifier);
    const file = asFile(path) ?? asDirectory(path);
    return file !== undefined
      ? found(file)
      : { kind: "missing", why: `there is no '${specifier}' from '${dir}'` };
  }
  return bare(dir, specifier, conditions);
}

function found(file: string): Resolved {
  return { kind: "file", file: real(file) };
}

// A path as a file: itself, then with each extension, then a `.js` path's TypeScript source.
function asFile(path: string): string | undefined {
  if (isFile(path)) return path;
  for (const ext of EXTENSIONS)
    if (isFile(`${path}${ext}`)) return `${path}${ext}`;
  const js = /\.([mc]?)js$/.exec(path);
  if (js !== null) {
    const ts = `${path.slice(0, (path.length - js[0]!.length) as i64)}.${js[1]!}ts`;
    if (isFile(ts)) return ts;
  }
  return undefined;
}

// A directory as its package.json's `main` names it, else its index.
function asDirectory(path: string): string | undefined {
  if (!isDirectory(path)) return undefined;
  const m = manifestAt(path);
  const main = m === undefined ? undefined : m.main;
  if (main !== undefined) {
    const named = asFile(join(path, main)) ?? asFile(join(path, main, "index"));
    if (named !== undefined) return named;
  }
  return asFile(join(path, "index"));
}

// A bare specifier: the importing package's own name through its `exports`, else the package in
// the nearest node_modules holding it.
function bare(
  dir: string,
  specifier: string,
  conditions: Ref<string[]>,
): Resolved {
  const parts = specifier.split("/");
  const scoped = specifier.startsWith("@");
  const name = parts.slice(0, scoped ? 2 : 1).join("/");
  const sub = parts.slice(scoped ? 2 : 1).join("/");
  if (name === "" || (scoped && parts.length < 2))
    return { kind: "missing", why: `'${specifier}' isn't a package name` };
  const near = nearestManifest(dir);
  if (
    near !== undefined &&
    near.manifest.name === name &&
    near.manifest.exports !== undefined
  ) {
    return fromPackage(near.dir, specifier, sub, conditions);
  }
  const vendored = vendoredNpmDir(dir, name);
  if (vendored !== undefined) {
    if ("error" in vendored) return { kind: "missing", why: vendored.error };
    return fromPackage(vendored.dir, specifier, sub, conditions);
  }
  for (let d = dir; ; d = dirname(d)) {
    const root = join(d, "node_modules", name);
    if (isDirectory(root)) return fromPackage(root, specifier, sub, conditions);
    if (dirname(d) === d) break;
  }
  return {
    kind: "missing",
    why: `can't find the package '${name}': no 'node_modules/${name}' in '${dir}' or any directory above it`,
  };
}

// A subpath of the package at `root`, '' for the package itself: through its `exports` when it
// has them, else as a file or directory inside it.
function fromPackage(
  root: string,
  specifier: string,
  sub: string,
  conditions: Ref<string[]>,
): Resolved {
  const m = manifestAt(root) ?? {};
  const exports = m.exports;
  if (exports !== undefined) {
    const key = sub === "" ? "." : `./${sub}`;
    const file = exportsTarget(exports, key, root, conditions);
    if (file !== undefined) return found(file);
    return {
      kind: "missing",
      why: `the package.json 'exports' of '${specifier}' gives no file for '${key}' under the conditions ${conditions.map((c) => `'${c}'`).join(", ")}`,
    };
  }
  const file =
    sub === ""
      ? asDirectory(root)
      : (asFile(join(root, sub)) ?? asDirectory(join(root, sub)));
  if (file !== undefined) return found(file);
  if (sub !== "")
    return { kind: "missing", why: `the package has no '${sub}'` };
  return {
    kind: "missing",
    why: "its package.json gives no 'main', and it has no index.js",
  };
}

// The file `exports` maps a subpath to, `.` for the package itself. A string, a list or
// conditions stand for the package alone; a map's exact subpath comes first, then its `*` pattern
// with the longest prefix.
function exportsTarget(
  exports: Ref<Target>,
  key: string,
  root: string,
  conditions: Ref<string[]>,
): string | undefined {
  if (
    exports === null ||
    typeof exports === "string" ||
    Array.isArray(exports) ||
    !Object.keys(exports).some((k) => k.startsWith("."))
  ) {
    return key === "."
      ? conditioned(exports, root, undefined, conditions)
      : undefined;
  }
  return mapped(exports, key, root, conditions);
}

// A subpath map's target for `key`: its exact entry, else its best `*` pattern.
function mapped(
  map: Ref<{ [key: string]: Target }>,
  key: string,
  root: string,
  conditions: Ref<string[]>,
): string | undefined {
  for (const [k, value] of Object.entries(map))
    if (k === key) return conditioned(value, root, undefined, conditions);
  const best = bestPattern(Object.keys(map), key);
  if (best === undefined) return undefined;
  for (const [k, value] of Object.entries(map))
    if (k === best.pattern)
      return conditioned(value, root, best.match, conditions);
  return undefined;
}

// A target through its conditions, in their own key order, each that matches tried until one
// gives a file; a list's entries likewise. A path names a file inside the package exactly, its
// `*` replaced by `match`; one that is a bare specifier, as `imports` may give, resolves as one.
function conditioned(
  t: Ref<Target>,
  root: string,
  match: string | undefined,
  conditions: Ref<string[]>,
): string | undefined {
  if (t === null) return undefined;
  if (typeof t === "string") {
    const path = match === undefined ? t : t.replaceAll("*", match);
    if (!path.startsWith("./")) {
      const r = bare(root, path, conditions);
      return r.kind === "file" ? r.file : undefined;
    }
    if (
      path.split("/").some((part) => part === ".." || part === "node_modules")
    )
      return undefined;
    const file = join(root, path);
    return isFile(file) ? file : undefined;
  }
  if (Array.isArray(t)) {
    for (const entry of t) {
      const file = conditioned(entry, root, match, conditions);
      if (file !== undefined) return file;
    }
    return undefined;
  }
  for (const [condition, value] of Object.entries(t)) {
    if (!conditions.includes(condition)) continue;
    const file = conditioned(value, root, match, conditions);
    if (file !== undefined) return file;
  }
  return undefined;
}

// A `#name` specifier, through the `imports` of the importing file's package.
function privateImport(
  dir: string,
  specifier: string,
  conditions: Ref<string[]>,
): Resolved {
  const near = nearestManifest(dir);
  if (near === undefined || near.manifest.imports === undefined)
    return {
      kind: "missing",
      why: `'${specifier}' is a private import, and the importing package's package.json has no 'imports'`,
    };
  const file = mapped(near.manifest.imports!, specifier, near.dir, conditions);
  if (file !== undefined) return found(file);
  return {
    kind: "missing",
    why: `the package.json 'imports' of the importing package gives no file for '${specifier}'`,
  };
}
