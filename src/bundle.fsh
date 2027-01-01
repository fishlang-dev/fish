import { createHash } from "std:crypto";
import { readFileSync, realpathSync } from "std:fs";
import { basename, dirname, join, relative } from "std:path";
import { catalogued, CompileError, locate } from "./diag.fsh";
import { eraseTypes } from "./erase.fsh";
import { scanJs, type JsScan } from "./jsimports.fsh";
import { moduleKind, resolveJs } from "./noderesolve.fsh";
import type { Span } from "./parser.fsh";

// A package the program imports, as loading the program records it.
type Package = { specifier: string; dir: string; at: Span };

// The JS a program's packages run as, bundled while compiling with Node's resolution: a JSON
// object of every module's source by its id, and each module's links from the specifiers it
// imports to the ids they resolve to, which the engine's module loader reads. ES modules are
// kept as written; CommonJS files run as functions of a registry module, `fish:cjs`, with a
// synchronous `require`; and the entry, `fish:packages`, exports the namespace of the program's
// n-th package specifier as `p<n>`. A module's id is its path from the program's directory.

// A module of the bundle: its source as it runs, how it runs, what it imports, the names ES
// modules import from it, whether a CommonJS file requires it, and the program's package whose
// import first reached it.
type Unit = {
  id: string;
  file: string;
  source: string;
  kind: "esm" | "cjs" | "json";
  scan: JsScan;
  links: [string, string][];
  requested: string[];
  required: boolean;
  owner: usize;
};
// `browser` marks a frontend's bundle, resolved under the browser's conditions, and blames its
// refusals at `at`.
type Bundler = {
  base: string;
  units: Unit[];
  queue: usize[];
  shims: string[];
  browser: boolean;
  at: Span;
};

// An npm package the bundle kept: its name and version from its package.json, a SHA-256 over the
// files of it the bundle kept, whether the program imports it itself, and the kept packages it
// imports, each as `name@version`.
export type NpmPart = {
  name: string;
  version: string;
  sha256: string;
  direct: boolean;
  dependsOn: string[];
  license?: string;
};

// The IR comment line a kept package is carried through a build as, and kept in its output cache.
export const NPM_MARK = "; fsh.npm ";

// The kept packages the IR's marks name, each once.
export function npmPartsIn(lines: Ref<string[]>): NpmPart[] {
  let parts: NpmPart[] = [];
  for (const line of lines) {
    if (!line.startsWith(NPM_MARK)) continue;
    try {
      const part = JSON.parse<NpmPart>(line.slice(NPM_MARK.length as i64));
      if (
        !parts.some((p) => p.name === part.name && p.version === part.version)
      )
        parts.push(part);
    } catch (_e) {}
  }
  return parts;
}

// Bundles the packages at `used`, the indexes of those the program's code reaches.
/** @throws {CompileError} */
export function bundle(packages: Ref<Package[]>, used: Ref<usize[]>): string {
  return bundleKept(packages, used).json;
}

// `bundle`, with the npm packages it kept.
/** @throws {CompileError} */
export function bundleKept(
  packages: Ref<Package[]>,
  used: Ref<usize[]>,
): { json: string; npm: NpmPart[] } {
  let b: Bundler = {
    base: realDir(packages[used[0]!]!.dir),
    units: [],
    queue: [],
    shims: [],
    browser: false,
    at: { start: 0, end: 0 },
  };
  let entries: [usize, usize][] = [];
  for (const index of used) {
    const p: Ref<Package> = packages[index]!;
    const r = resolveJs(
      join(p.dir, "__fish_packages__.js"),
      p.specifier,
      false,
    );
    if (r.kind === "builtin")
      throw nodeModule(packages, index, r.name, undefined);
    if (r.kind === "missing") throw noJs(packages, index, r.why);
    if (r.kind === "file") entries.push([index, unitOf(b, r.file, index)]);
  }
  while (b.queue.length > 0) {
    const u = b.queue.shift()!;
    read(b, u, packages);
    link(b, u, packages);
  }
  let direct: usize[] = [];
  for (const [_index, u] of entries) direct.push(u);
  return { json: written(b, entries), npm: keptPackages(b, direct) };
}

// The directory of the npm package below node_modules a file belongs to.
function npmRoot(file: string): string | undefined {
  const m = /^(.*\/node_modules\/(?:@[^/]+\/)?[^/]+)\//.exec(file);
  return m === null ? undefined : m[1]!;
}

type Kept = { key: string; part: NpmPart; files: string[] };

type NpmMeta = { name: string; version: string; license?: string };

// The `name@version` of the package at `root`, read once.
function keyAt(
  keys: Mut<Map<string, NpmMeta>>,
  root: string,
): NpmMeta {
  const known = keys.get(root);
  if (known !== undefined) return known!.clone();
  const meta = metaOf(root);
  keys.set(root, meta.clone());
  return meta;
}

// The npm packages the bundle's units belong to, by name and version, sorted by name. Two copies of
// one version, installed at two places, are one part whose hash covers both.
function keptPackages(b: Ref<Bundler>, direct: Ref<usize[]>): NpmPart[] {
  let kept: Kept[] = [];
  let keys = new Map<string, NpmMeta>();
  for (let u: usize = 0; u < b.units.length; u++) {
    const root = npmRoot(b.units[u]!.file);
    if (root === undefined) continue;
    const meta = keyAt(keys, root!);
    const key = `${meta.name}@${meta.version}`;
    let at = kept.findIndex((k) => k.key === key);
    if (at < 0) {
      let part: NpmPart = {
        name: meta.name,
        version: meta.version,
        sha256: "",
        direct: false,
        dependsOn: [],
      };
      if (meta.license !== undefined) part.license = meta.license;
      kept.push({
        key,
        part,
        files: [],
      });
      at = (kept.length - 1) as i64;
    }
    let k: Mut<Kept> = kept[at as usize]!;
    k.files.push(b.units[u]!.file);
    if (direct.includes(u)) k.part.direct = true;
    for (const [_from, to] of b.units[u]!.links) {
      for (const t of b.units) {
        if (t.id !== to) continue;
        const other = npmRoot(t.file);
        if (other === undefined || other === root) continue;
        const dep = keyAt(keys, other!);
        const named = `${dep.name}@${dep.version}`;
        if (named !== key && !k.part.dependsOn.includes(named))
          k.part.dependsOn.push(named);
      }
    }
  }
  let parts: NpmPart[] = [];
  for (const k of kept) {
    let files: [string, string][] = [];
    for (const f of k.files) files.push([relative(npmRoot(f)!, f), f]);
    files.sort((a, c) => (a[0] < c[0] ? -1 : a[0] > c[0] ? 1 : 0));
    let hash = createHash("sha256");
    for (const [rel, f] of files) {
      let text = "";
      try {
        text = readFileSync(f, "utf8");
      } catch (_e) {}
      hash.update(`${rel}\0${text}\0`);
    }
    let part = k.part.clone();
    part.sha256 = hash.digest("hex");
    part.dependsOn.sort();
    parts.push(part);
  }
  parts.sort((a, c) =>
    a.name < c.name ? -1 : a.name > c.name ? 1 : a.version < c.version ? -1 : 1,
  );
  return parts;
}

// The license string in a package.json's text: `"license": "MIT"`, legacy `"license": { "type": "MIT" }`,
// or legacy `"licenses": [{ "type": "MIT" }, ...]`.
export function npmLicenseIn(text: string): string | undefined {
  try {
    const s = JSON.parse<{ license?: string }>(text);
    if (s.license !== undefined && s.license!.trim() !== "")
      return s.license!.trim();
  } catch (_e) {}
  try {
    const o = JSON.parse<{ license?: { type?: string } }>(text);
    if (
      o.license !== undefined &&
      o.license!.type !== undefined &&
      o.license!.type!.trim() !== ""
    )
      return o.license!.type!.trim();
  } catch (_e) {}
  try {
    const a = JSON.parse<{ licenses?: { type?: string }[] }>(text);
    if (a.licenses !== undefined && a.licenses!.length > 0) {
      let types: string[] = [];
      for (const entry of a.licenses!) {
        if (entry.type !== undefined && entry.type!.trim() !== "")
          types.push(entry.type!.trim());
      }
      if (types.length > 0) return types.join(" OR ");
    }
  } catch (_e) {}
  return undefined;
}

// The name, version and license of the package at `root`, from its package.json, else its directory's name.
function metaOf(root: string): NpmMeta {
  let meta: { name?: string; version?: string } = {};
  let license: string | undefined = undefined;
  try {
    const text = readFileSync(join(root, "package.json"), "utf8");
    meta = JSON.parse<{ name?: string; version?: string }>(text);
    license = npmLicenseIn(text);
  } catch (_e) {}
  let out: NpmMeta = {
    name: meta.name ?? packageOf(`${root}/`) ?? basename(root),
    version: meta.version ?? "0.0.0",
  };
  if (license !== undefined) out.license = license;
  return out;
}

// A directory by its real path, as the files resolved in it are given.
function realDir(dir: string): string {
  try {
    return realpathSync(dir);
  } catch (_e) {
    return dir;
  }
}

// The unit for a file, added to be read when it is new.
function unitOf(b: Mut<Bundler>, file: string, owner: usize): usize {
  for (let i: usize = 0; i < b.units.length; i++)
    if (b.units[i]!.file === file) return i;
  b.units.push({
    id: relative(b.base, file),
    file,
    source: "",
    kind: "cjs",
    scan: { imports: [], esm: false, exported: [], reexported: [] },
    links: [],
    requested: [],
    required: false,
    owner,
  });
  b.queue.push(b.units.length - 1);
  return b.units.length - 1;
}

// A unit's source, its types erased when it is TypeScript, and what it imports.
/** @throws {CompileError} */
function read(b: Mut<Bundler>, u: usize, packages: Ref<Package[]>): void {
  const file = b.units[u]!.file;
  const id = b.units[u]!.id;
  let source: string;
  try {
    source = readFileSync(file, "utf8");
  } catch (e) {
    throw noJs(packages, b.units[u]!.owner, `can't read '${id}': ${e.message}`);
  }
  if (/\.[mc]?ts$/.test(file)) {
    try {
      source = eraseTypes(source);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      const at = locate(source, e.start);
      throw noJs(
        packages,
        b.units[u]!.owner,
        `${id}:${at.line}:${at.col}: ${e.message}`,
      );
    }
  }
  let unit: Mut<Unit> = b.units[u]!;
  const known = moduleKind(file);
  if (known === "json") {
    unit.kind = "json";
  } else {
    unit.scan = scanJs(source);
    unit.kind = known !== undefined ? known! : unit.scan.esm ? "esm" : "cjs";
  }
  unit.source = source;
}

// What a unit's imports resolve to, each new module added. An ES module's `require` is Node's
// ReferenceError when it runs, and a CommonJS file has no static imports, so each kind of file
// links only its own kind of import. A static import that leads nowhere is refused; a `require`
// or `import()` that does fails when it runs, as in Node.
/** @throws {CompileError} */
function link(b: Mut<Bundler>, u: usize, packages: Ref<Package[]>): void {
  const file = b.units[u]!.file;
  const owner = b.units[u]!.owner;
  const esm = b.units[u]!.kind === "esm";
  const imports = b.units[u]!.scan.imports.slice();
  for (const imp of imports) {
    if (
      b.units[u]!.kind === "json" ||
      (esm && imp.kind === "require") ||
      (!esm && imp.kind === "import")
    )
      continue;
    const r = resolveJs(file, imp.specifier, imp.kind === "require", b.browser);
    if (r.kind === "builtin") {
      if (b.browser) {
        if (imp.kind !== "dynamic")
          throw catalogued(
            "E1123",
            "frontend.builtin",
            [b.units[u]!.id, imp.specifier],
            b.at.start,
            b.at.end,
          );
      } else if (SHIMS.some(([name, _source]) => name === r.name)) {
        if (!b.shims.includes(r.name)) b.shims.push(r.name);
        b.units[u]!.links.push([imp.specifier, `node:${r.name}`]);
      } else if (imp.kind !== "dynamic") {
        throw nodeModule(packages, owner, r.name, packageOf(file));
      }
    } else if (r.kind === "missing") {
      if (imp.kind === "import")
        throw noJs(
          packages,
          owner,
          `'${imp.specifier}', imported by '${b.units[u]!.id}', can't be found: ${r.why}`,
        );
    } else {
      const t = unitOf(b, r.file, owner);
      const to = b.units[t]!.id;
      b.units[u]!.links.push([imp.specifier, to]);
      for (const name of imp.names)
        if (!b.units[t]!.requested.includes(name))
          b.units[t]!.requested.push(name);
      if (imp.kind === "require") b.units[t]!.required = true;
    }
  }
}

// The package a file inside node_modules belongs to, as node_modules names it.
function packageOf(file: string): string | undefined {
  const m = /.*node_modules\/((?:@[^/]+\/)?[^/]+)/.exec(file);
  return m === null ? undefined : m[1]!;
}

function noJs(
  packages: Ref<Package[]>,
  index: usize,
  why: string,
): CompileError {
  const p: Ref<Package> = packages[index]!;
  return catalogued(
    "E0901",
    "bundle.noJs",
    [p.specifier, why],
    p.at.start,
    p.at.end,
  );
}

// A built-in module the bundle would need, said of the program's import that reaches it, through
// the package that uses it when that is another.
function nodeModule(
  packages: Ref<Package[]>,
  index: usize,
  name: string,
  user: string | undefined,
): CompileError {
  const p: Ref<Package> = packages[index]!;
  const through =
    user === undefined ||
    p.specifier === user ||
    p.specifier.startsWith(`${user}/`)
      ? ""
      : ` through '${user}'`;
  const runtime =
    name === "bun" || name.startsWith("bun:") ? "Bun's own" : "Node's";
  return catalogued(
    "E1005",
    "bundle.nodeModule",
    [p.specifier, runtime, name, through],
    p.at.start,
    p.at.end,
  );
}

// The names ES modules may import from a CommonJS unit: those it exports as cjs-module-lexer
// finds them, those of the modules it re-exports, and those its importers ask for.
function facadeNames(
  b: Ref<Bundler>,
  u: usize,
  seen: Mut<usize[]>,
  out: Mut<string[]>,
): void {
  if (seen.includes(u)) return;
  seen.push(u);
  const unit: Ref<Unit> = b.units[u]!;
  for (const name of unit.scan.exported)
    if (!out.includes(name)) out.push(name);
  for (const name of unit.requested) if (!out.includes(name)) out.push(name);
  for (const spec of unit.scan.reexported) {
    for (const [from, to] of unit.links) {
      if (from !== spec) continue;
      for (let t: usize = 0; t < b.units.length; t++)
        if (b.units[t]!.id === to && b.units[t]!.kind === "cjs")
          facadeNames(b, t, seen, out);
    }
  }
}

const IDENTIFIER = /^[A-Za-z_$][\w$]*$/;

// The ES module an ES module importing a CommonJS or JSON unit reads: `default` is its
// `module.exports`, as in Node, and each name is read from that once it has run.
function facade(b: Ref<Bundler>, u: usize, registryAt: string): string {
  let names: string[] = [];
  let seen: usize[] = [];
  facadeNames(b, u, seen, names);
  let out = `import { load } from ${JSON.stringify(registryAt)};\nconst m = load(${JSON.stringify(b.units[u]!.id)});\nexport default m;\n`;
  let n: usize = 0;
  for (const name of names) {
    if (name === "default" || name === "*" || !IDENTIFIER.test(name)) continue;
    out += `const n${n} = m?.[${JSON.stringify(name)}];\nexport { n${n} as ${name} };\n`;
    n++;
  }
  return out;
}

// The registry CommonJS files run in. Everything in it is a hoisted function or `var`, so a cycle
// of imports reaching it before it has run still finds `load`.
function registry(b: Ref<Bundler>, urls: Ref<string[]>): string {
  let out = "";
  let builtins = "";
  for (let i: usize = 0; i < b.shims.length; i++) {
    const id = JSON.stringify(`node:${b.shims[i]!}`);
    out += `import * as s${i} from ${id};\n`;
    builtins += `    case ${id}: return s${i}.default;\n`;
  }
  let esm = "";
  let factories = "";
  let links = "";
  let e: usize = 0;
  for (let u: usize = 0; u < b.units.length; u++) {
    const unit: Ref<Unit> = b.units[u]!;
    const id = JSON.stringify(unit.id);
    if (unit.kind === "esm") {
      if (!unit.required) continue;
      out += `import * as e${e} from ${urls.length > 0 ? JSON.stringify(urls[u]!) : id};\n`;
      esm += `    case ${id}: return e${e};\n`;
      e++;
      continue;
    }
    if (unit.kind === "json")
      factories += `    case ${id}: return function (exports, require, module) { module.exports = ${unit.source.trim()}; };\n`;
    else
      factories += `    case ${id}: return new Function("exports", "require", "module", "__filename", "__dirname", ${JSON.stringify(unit.source)});\n`;
    links += `    case ${id}: return { ${unit.links.map(([from, to]) => `${JSON.stringify(from)}: ${JSON.stringify(to)}`).join(", ")} };\n`;
  }
  return (
    out +
    REGISTRY.replace("/*builtins*/", builtins)
      .replace("/*esm*/", esm)
      .replace("/*factories*/", factories)
      .replace("/*links*/", links)
  );
}

const REGISTRY = String.raw`
function builtin(id) {
  switch (id) {
/*builtins*/  }
}
function esm(id) {
  switch (id) {
/*esm*/  }
}
function factory(id) {
  switch (id) {
/*factories*/  }
}
function linksOf(id) {
  switch (id) {
/*links*/  }
  return {};
}
var cache;
export function load(id) {
  if (id.startsWith("node:")) return builtin(id);
  const namespace = esm(id);
  if (namespace !== undefined) return namespace;
  if (cache === undefined) cache = new Map();
  const kept = cache.get(id);
  if (kept !== undefined) return kept.exports;
  const module = { exports: {}, id, loaded: false };
  cache.set(id, module);
  const slash = id.lastIndexOf("/");
  factory(id).call(module.exports, module.exports, requireFrom(id), module, id, slash < 0 ? "." : id.slice(0, slash));
  module.loaded = true;
  return module.exports;
}
function requireFrom(id) {
  const links = linksOf(id);
  return function require(specifier) {
    if (!Object.hasOwn(links, specifier)) {
      const e = new Error("Cannot find module '" + specifier + "'");
      e.code = "MODULE_NOT_FOUND";
      throw e;
    }
    return load(links[specifier]);
  };
}
// A CommonJS package as the program imports it: its properties, and as its default export its
// exports, or what a compiled ES module marked with __esModule exports as its default.
export function namespace(mod) {
  const ns = Object.create(null);
  if (mod !== null && (typeof mod === "object" || typeof mod === "function")) {
    for (const key of Object.getOwnPropertyNames(mod)) if (key !== "default") Object.defineProperty(ns, key, { get: () => mod[key], enumerable: true });
  }
  Object.defineProperty(ns, "default", { value: mod !== null && typeof mod === "object" && mod.__esModule ? mod.default : mod, enumerable: true });
  return ns;
}
`;

function member(id: string, source: string): string {
  return `${JSON.stringify(id)}:${JSON.stringify(source)}`;
}

// The bundle as the engine reads it: every module's source by id, and each one's links.
function written(b: Ref<Bundler>, entries: Ref<[usize, usize][]>): string {
  let modules: string[] = [];
  let links: string[] = [];
  let entry = `import "fish:globals";\nimport { load, namespace } from "fish:cjs";\n`;
  for (const [index, u] of entries) {
    const unit: Ref<Unit> = b.units[u]!;
    if (unit.kind === "esm")
      entry += `export * as p${index} from ${JSON.stringify(unit.id)};\n`;
    else
      entry += `export const p${index} = namespace(load(${JSON.stringify(unit.id)}));\n`;
  }
  modules.push(member("fish:packages", entry));
  modules.push(member("fish:globals", GLOBALS));
  modules.push(member("fish:cjs", registry(b, [])));
  for (const [name, source] of SHIMS)
    if (b.shims.includes(name)) modules.push(member(`node:${name}`, source));
  for (let u: usize = 0; u < b.units.length; u++) {
    const unit: Ref<Unit> = b.units[u]!;
    modules.push(
      member(
        unit.id,
        unit.kind === "esm" ? unit.source : facade(b, u, "fish:cjs"),
      ),
    );
    if (unit.links.length > 0)
      links.push(
        `${JSON.stringify(unit.id)}:{${unit.links.map(([from, to]) => `${JSON.stringify(from)}:${JSON.stringify(to)}`).join(",")}}`,
      );
  }
  return `{"modules":{${modules.join(",")}},"links":{${links.join(",")}}}`;
}

// A frontend's browser code bundled as native ES modules: each a file to serve by its path below
// the route, the entry as `<name>.js` and every other module as `_fish/<n>.js`, with each import's
// specifier rewritten to the module it resolves to, by a URL relative to the importer. CommonJS
// runs through the registry at `_fish/cjs.js`, and `_fish/globals.js`, imported first, gives the
// `process.env.NODE_ENV` browser bundlers define. `read` is every file the bundle read.
/** @throws {CompileError} */
export function browserBundle(
  entry: string,
  written: string,
  at: Span,
): { files: [string, string][]; read: string[] } {
  const real = realDir(entry);
  let b: Bundler = {
    base: dirname(real),
    units: [],
    queue: [],
    shims: [],
    browser: true,
    at: at.clone(),
  };
  const packages: Package[] = [{ specifier: written, dir: b.base, at }];
  unitOf(b, real, 0);
  while (b.queue.length > 0) {
    const u = b.queue.shift()!;
    read(b, u, packages);
    link(b, u, packages);
  }
  let urls: string[] = [];
  for (let u: usize = 0; u < b.units.length; u++)
    urls.push(
      u === 0
        ? `${basename(real).replace(/\.[^.]*$/, "")}.js`
        : `_fish/${u}.js`,
    );
  let files: [string, string][] = [];
  let sources: string[] = [];
  let commonJs = false;
  for (let u: usize = 0; u < b.units.length; u++) {
    const unit: Ref<Unit> = b.units[u]!;
    sources.push(unit.file);
    let source: string;
    if (unit.kind === "esm") source = withUrls(b, u, urls);
    else {
      commonJs = true;
      source = facade(b, u, relativeUrl(urls[u]!, "_fish/cjs.js"));
    }
    if (u === 0)
      source = `import ${JSON.stringify(relativeUrl(urls[0]!, "_fish/globals.js"))};\n${source}`;
    files.push([urls[u]!, source]);
  }
  if (commonJs)
    files.push([
      "_fish/cjs.js",
      registry(
        b,
        urls.map((url) => relativeUrl("_fish/cjs.js", url)),
      ),
    ]);
  files.push([
    "_fish/globals.js",
    `globalThis.process ??= { env: { NODE_ENV: "production" } };\n`,
  ]);
  return { files, read: sources };
}

// The URL a module served at `from` imports the one at `to` by, both paths below the route.
function relativeUrl(from: string, to: string): string {
  const inFish = from.startsWith("_fish/");
  if (!inFish) return `./${to}`;
  return to.startsWith("_fish/") ? `./${to.slice(6)}` : `../${to}`;
}

// An ES module's source with each specifier that leads to a module of the bundle replaced by that
// module's URL. The scan gives each specifier's byte range, in source order.
function withUrls(b: Ref<Bundler>, u: usize, urls: Ref<string[]>): string {
  const unit: Ref<Unit> = b.units[u]!;
  const bytes = new TextEncoder().encode(unit.source);
  const decoder = new TextDecoder();
  let out = "";
  let from: usize = 0;
  for (const imp of unit.scan.imports) {
    if (imp.kind === "require" || imp.start < from) continue;
    let to: string | undefined = undefined;
    for (const [specifier, id] of unit.links) {
      if (specifier !== imp.specifier) continue;
      for (let t: usize = 0; t < b.units.length; t++)
        if (b.units[t]!.id === id) to = urls[t]!;
    }
    if (to === undefined) continue;
    out +=
      decoder.decode(bytes.slice(from as i64, imp.start as i64)) +
      JSON.stringify(relativeUrl(urls[u]!, to!));
    from = imp.end;
  }
  return out + decoder.decode(bytes.slice(from as i64, bytes.length as i64));
}

// The Node modules Fish's std has, as bundled JS sees them: `path` as Node's POSIX path written
// out, the rest calling Fish's runtime through the host functions on `__fish`. A member Fish's
// std doesn't have is left out, undefined where JS reads it.
const PATH = String.raw`
const sep = "/";
const delimiter = ":";
function normalizeString(path, allowAboveRoot) {
  let res = "";
  let lastSegmentLength = 0;
  let lastSlash = -1;
  let dots = 0;
  let code = 0;
  for (let i = 0; i <= path.length; ++i) {
    if (i < path.length) code = path.charCodeAt(i);
    else if (code === 47) break;
    else code = 47;
    if (code === 47) {
      if (lastSlash === i - 1 || dots === 1) {
      } else if (dots === 2) {
        if (res.length < 2 || lastSegmentLength !== 2 || res.charCodeAt(res.length - 1) !== 46 || res.charCodeAt(res.length - 2) !== 46) {
          if (res.length > 2) {
            const lastSlashIndex = res.lastIndexOf("/");
            if (lastSlashIndex === -1) {
              res = "";
              lastSegmentLength = 0;
            } else {
              res = res.slice(0, lastSlashIndex);
              lastSegmentLength = res.length - 1 - res.lastIndexOf("/");
            }
            lastSlash = i;
            dots = 0;
            continue;
          } else if (res.length !== 0) {
            res = "";
            lastSegmentLength = 0;
            lastSlash = i;
            dots = 0;
            continue;
          }
        }
        if (allowAboveRoot) {
          res += res.length > 0 ? "/.." : "..";
          lastSegmentLength = 2;
        }
      } else {
        if (res.length > 0) res += "/" + path.slice(lastSlash + 1, i);
        else res = path.slice(lastSlash + 1, i);
        lastSegmentLength = i - lastSlash - 1;
      }
      lastSlash = i;
      dots = 0;
    } else if (code === 46 && dots !== -1) {
      ++dots;
    } else {
      dots = -1;
    }
  }
  return res;
}
function resolve(...args) {
  let resolved = "";
  let absolute = false;
  for (let i = args.length - 1; i >= -1 && !absolute; i--) {
    const path = i >= 0 ? args[i] : __fish.cwd();
    if (path.length === 0) continue;
    resolved = path + "/" + resolved;
    absolute = path.charCodeAt(0) === 47;
  }
  resolved = normalizeString(resolved, !absolute);
  if (absolute) return "/" + resolved;
  return resolved.length > 0 ? resolved : ".";
}
function normalize(path) {
  if (path.length === 0) return ".";
  const absolute = path.charCodeAt(0) === 47;
  const trailing = path.charCodeAt(path.length - 1) === 47;
  path = normalizeString(path, !absolute);
  if (path.length === 0) return absolute ? "/" : trailing ? "./" : ".";
  if (trailing) path += "/";
  return absolute ? "/" + path : path;
}
function join(...args) {
  const parts = args.filter((a) => a.length > 0);
  return parts.length === 0 ? "." : normalize(parts.join("/"));
}
function relative(from, to) {
  if (from === to) return "";
  from = resolve(from);
  to = resolve(to);
  if (from === to) return "";
  const fromEnd = from.length;
  const fromLen = fromEnd - 1;
  const toLen = to.length - 1;
  const length = fromLen < toLen ? fromLen : toLen;
  let lastCommonSep = -1;
  let i = 0;
  for (; i < length; i++) {
    const code = from.charCodeAt(1 + i);
    if (code !== to.charCodeAt(1 + i)) break;
    else if (code === 47) lastCommonSep = i;
  }
  if (i === length) {
    if (toLen > length) {
      if (to.charCodeAt(1 + i) === 47) return to.slice(2 + i);
      if (i === 0) return to.slice(1 + i);
    } else if (fromLen > length) {
      if (from.charCodeAt(1 + i) === 47) lastCommonSep = i;
      else if (i === 0) lastCommonSep = 0;
    }
  }
  let out = "";
  for (i = 2 + lastCommonSep; i <= fromEnd; ++i) {
    if (i === fromEnd || from.charCodeAt(i) === 47) out += out.length === 0 ? ".." : "/..";
  }
  return out + to.slice(1 + lastCommonSep);
}
function dirname(path) {
  if (path.length === 0) return ".";
  const hasRoot = path.charCodeAt(0) === 47;
  let end = -1;
  let matchedSlash = true;
  for (let i = path.length - 1; i >= 1; --i) {
    if (path.charCodeAt(i) === 47) {
      if (!matchedSlash) {
        end = i;
        break;
      }
    } else matchedSlash = false;
  }
  if (end === -1) return hasRoot ? "/" : ".";
  if (hasRoot && end === 1) return "//";
  return path.slice(0, end);
}
function basename(path, suffix) {
  let start = 0;
  let end = -1;
  let matchedSlash = true;
  if (suffix !== undefined && suffix.length > 0 && suffix.length <= path.length) {
    if (suffix === path) return "";
    let extIdx = suffix.length - 1;
    let firstNonSlashEnd = -1;
    for (let i = path.length - 1; i >= 0; --i) {
      const code = path.charCodeAt(i);
      if (code === 47) {
        if (!matchedSlash) {
          start = i + 1;
          break;
        }
      } else {
        if (firstNonSlashEnd === -1) {
          matchedSlash = false;
          firstNonSlashEnd = i + 1;
        }
        if (extIdx >= 0) {
          if (code === suffix.charCodeAt(extIdx)) {
            if (--extIdx === -1) end = i;
          } else {
            extIdx = -1;
            end = firstNonSlashEnd;
          }
        }
      }
    }
    if (start === end) end = firstNonSlashEnd;
    else if (end === -1) end = path.length;
    return path.slice(start, end);
  }
  for (let i = path.length - 1; i >= 0; --i) {
    if (path.charCodeAt(i) === 47) {
      if (!matchedSlash) {
        start = i + 1;
        break;
      }
    } else if (end === -1) {
      matchedSlash = false;
      end = i + 1;
    }
  }
  return end === -1 ? "" : path.slice(start, end);
}
function extname(path) {
  let startDot = -1;
  let startPart = 0;
  let end = -1;
  let matchedSlash = true;
  let preDotState = 0;
  for (let i = path.length - 1; i >= 0; --i) {
    const code = path.charCodeAt(i);
    if (code === 47) {
      if (!matchedSlash) {
        startPart = i + 1;
        break;
      }
      continue;
    }
    if (end === -1) {
      matchedSlash = false;
      end = i + 1;
    }
    if (code === 46) {
      if (startDot === -1) startDot = i;
      else if (preDotState !== 1) preDotState = 1;
    } else if (startDot !== -1) preDotState = -1;
  }
  if (startDot === -1 || end === -1 || preDotState === 0 || (preDotState === 1 && startDot === end - 1 && startDot === startPart + 1)) return "";
  return path.slice(startDot, end);
}
const path = { sep, delimiter, resolve, normalize, join, relative, dirname, basename, extname };
path.posix = path;
const posix = path;
export { sep, delimiter, resolve, normalize, join, relative, dirname, basename, extname, posix };
export default path;
`;

const OS = String.raw`
export const hostname = () => __fish.hostname();
export const tmpdir = () => __fish.tmpdir();
export const homedir = () => __fish.homedir();
export const platform = () => __fish.platform();
export const availableParallelism = () => __fish.parallelism();
export const EOL = "\n";
export default { hostname, tmpdir, homedir, platform, availableParallelism, EOL };
`;

// The process global, made before any package runs, as Node makes it. Fish's environment is
// read-only, so what JS writes to process.env is kept for JS alone, as packages that default
// NODE_ENV expect to read it back.
const GLOBALS = String.raw`
const written = new Map();
const read = (name) => (written.has(name) ? written.get(name) : __fish.getenv(name));
const env = new Proxy({}, {
  get: (target, name) => (typeof name === "string" ? read(name) : undefined),
  has: (target, name) => typeof name === "string" && read(name) !== undefined,
  set: (target, name, value) => (written.set(name, String(value)), true),
  deleteProperty: (target, name) => (written.set(name, undefined), true),
});
globalThis.process ??= { argv: __fish.argv(), env, platform: __fish.platform(), exit: (code) => __fish.exit(code) };
`;

const PROCESS = String.raw`
const process = globalThis.process;
export const argv = process.argv;
export const env = process.env;
export const platform = process.platform;
export const exit = process.exit;
export default process;
`;

// Bytes read are a Uint8Array that stringifies as text, as Node's Buffer does, so
// String(await readFile(p)) and JSON.parse(await readFile(p)) read the file.
const FS_PROMISES = String.raw`
class Bytes extends Uint8Array {
  toString(encoding = "utf8") {
    if (encoding !== "utf8" && encoding !== "utf-8") throw new TypeError("Fish decodes a file's bytes only as utf8 so far, not " + encoding);
    return __fish.decode(this);
  }
}
export const readFile = (path, options) => __fish.readFile(path, options).then((read) => (typeof read === "string" ? read : new Bytes(read.buffer, read.byteOffset, read.length)));
export const writeFile = (path, data) => __fish.writeFile(path, data);
export default { readFile, writeFile };
`;

// Each shim by the name a package imports it under, `node:` taken off.
const SHIMS: [string, string][] = [
  ["path", PATH],
  ["path/posix", PATH],
  ["os", OS],
  ["process", PROCESS],
  ["fs/promises", FS_PROMISES],
];
