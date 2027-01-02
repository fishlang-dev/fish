import { existsSync, readFileSync } from "std:fs";
import { dirname, join, relative, resolve, sep } from "std:path";
import type { TsOptions } from "./migrate.fsh";
import { parse, type Stmt } from "./parser.fsh";

// tsconfig.json as the migration lint reads it for a file in the TS-compat edition: the options
// that decide what TypeScript written under it assumed, which a native file never reads.

type CompilerOptions = {
  lib?: string[];
  strict?: boolean;
  noImplicitAny?: boolean;
  strictNullChecks?: boolean;
  noUncheckedIndexedAccess?: boolean;
  baseUrl?: string;
  paths?: { [pattern: string]: string[] };
};
type Written = {
  extends?: string | string[];
  compilerOptions?: CompilerOptions;
  include?: string[];
  exclude?: string[];
  files?: string[];
};

// The options a config and those it extends give, merged as tsc merges them: a config's own
// options over those it extends, `baseUrl` from the config writing it, and `paths` relative to
// the `baseUrl`, or else to the config that writes them.
export type TsConfig = {
  path: string;
  lib?: string[];
  strict?: boolean;
  noImplicitAny?: boolean;
  strictNullChecks?: boolean;
  noUncheckedIndexedAccess?: boolean;
  baseUrl?: string;
  paths?: { [pattern: string]: string[] };
  pathsBase: string;
  include?: string[];
  exclude?: string[];
  files?: string[];
};

// The nearest tsconfig.json from `dir` up, as tsc and editors find it.
export function findTsConfig(dir: string): string | undefined {
  let at = resolve(dir);
  while (true) {
    const candidate = join(at, "tsconfig.json");
    if (existsSync(candidate)) return candidate;
    const up = dirname(at);
    if (up === at) return undefined;
    at = up;
  }
}

// JSON with comments and trailing commas, as tsconfig.json is written, made plain JSON.
export function plainJson(text: string): string {
  let out = "";
  let from: usize = 0;
  let i: usize = 0;
  const n = text.length;
  while (i < n) {
    const c = text[i];
    if (c === '"') {
      i++;
      while (i < n && text[i] !== '"') i += text[i] === "\\" ? 2 : 1;
      i++;
      continue;
    }
    const next = i + 1 < n ? text[i + 1] : "";
    if (c === "/" && (next === "/" || next === "*")) {
      out += text.slice(from as i64, i as i64);
      const close =
        next === "/"
          ? text.indexOf("\n", i as i64)
          : text.indexOf("*/", (i + 2) as i64);
      i =
        close < 0 ? n : next === "/" ? (close as usize) : (close as usize) + 2;
      from = i;
      continue;
    }
    if (c === ",") {
      let j = i + 1;
      while (j < n && /\s/.test(text[j])) j++;
      if (j < n && (text[j] === "}" || text[j] === "]")) {
        out += text.slice(from as i64, i as i64);
        from = i + 1;
      }
    }
    i++;
  }
  return out + text.slice(from as i64);
}

// The config at `path` with those it extends.
/** @throws {Error} */
export function readTsConfig(path: string, depth: i64 = 0): TsConfig {
  if (depth > 16) throw new Error(`'${path}' extends itself`);
  let text: string;
  try {
    text = readFileSync(path, "utf8").replace(/^﻿/, "");
  } catch (_e) {
    throw new Error(`can't read '${path}'`);
  }
  let written: Written;
  try {
    written = JSON.parse<Written>(plainJson(text));
  } catch (e) {
    throw new Error(
      `'${path}' isn't a tsconfig.json: ${(e as { message: string }).message}`,
    );
  }
  const dir = dirname(path);
  let merged: TsConfig = { path, pathsBase: dir };
  const bases = written.extends;
  const extended: string[] =
    bases === undefined ? [] : typeof bases === "string" ? [bases] : [...bases];
  for (const spec of extended) {
    const base = readTsConfig(extendedPath(spec, dir, path), depth + 1);
    if (base.lib !== undefined) merged.lib = base.lib;
    if (base.strict !== undefined) merged.strict = base.strict;
    if (base.noImplicitAny !== undefined)
      merged.noImplicitAny = base.noImplicitAny;
    if (base.strictNullChecks !== undefined)
      merged.strictNullChecks = base.strictNullChecks;
    if (base.noUncheckedIndexedAccess !== undefined)
      merged.noUncheckedIndexedAccess = base.noUncheckedIndexedAccess;
    if (base.baseUrl !== undefined) merged.baseUrl = base.baseUrl;
    if (base.paths !== undefined) {
      merged.paths = base.paths;
      merged.pathsBase = base.pathsBase;
    }
    if (base.include !== undefined) merged.include = base.include;
    if (base.exclude !== undefined) merged.exclude = base.exclude;
    if (base.files !== undefined) merged.files = base.files;
  }
  if (written.include !== undefined) merged.include = written.include;
  if (written.exclude !== undefined) merged.exclude = written.exclude;
  if (written.files !== undefined) merged.files = written.files;
  const own = written.compilerOptions;
  if (own === undefined) return merged;
  if (own.lib !== undefined) merged.lib = own.lib;
  if (own.strict !== undefined) merged.strict = own.strict;
  if (own.noImplicitAny !== undefined) merged.noImplicitAny = own.noImplicitAny;
  if (own.strictNullChecks !== undefined)
    merged.strictNullChecks = own.strictNullChecks;
  if (own.noUncheckedIndexedAccess !== undefined)
    merged.noUncheckedIndexedAccess = own.noUncheckedIndexedAccess;
  if (own.baseUrl !== undefined) merged.baseUrl = resolve(dir, own.baseUrl);
  if (own.paths !== undefined) {
    merged.paths = own.paths;
    merged.pathsBase = dir;
  }
  return merged;
}

// Where an `extends` entry of the config at `from` points: a path, or a package's config found in
// the nearest node_modules holding it.
/** @throws {Error} */
function extendedPath(spec: string, dir: string, from: string): string {
  const withJson = (p: string) =>
    p.endsWith(".json") && existsSync(p)
      ? p
      : existsSync(`${p}.json`)
        ? `${p}.json`
        : undefined;
  if (spec.startsWith(".") || spec.startsWith("/")) {
    const found = withJson(resolve(dir, spec));
    if (found !== undefined) return found;
  } else {
    let at = dir;
    while (true) {
      const candidate = join(at, "node_modules", spec);
      const found =
        withJson(candidate) ?? withJson(join(candidate, "tsconfig.json"));
      if (found !== undefined) return found;
      const up = dirname(at);
      if (up === at) break;
      at = up;
    }
  }
  throw new Error(`can't find '${spec}', which '${from}' extends`);
}

// The pattern of `paths` a specifier matches, as TypeScript picks it: the same text, else the
// pattern with the longest text before its `*`; and what the `*` stands for.
export function matchPath(
  patterns: string[],
  specifier: string,
): { pattern: string; star: string } | undefined {
  if (patterns.includes(specifier)) return { pattern: specifier, star: "" };
  let best: { pattern: string; star: string } | undefined = undefined;
  let longest: i64 = -1;
  for (const p of patterns) {
    const star = p.indexOf("*");
    if (star < 0 || p.indexOf("*", star + 1) >= 0) continue;
    const before = p.slice(0, star);
    const after = p.slice(star + 1);
    if (
      specifier.length < before.length + after.length ||
      !specifier.startsWith(before) ||
      !specifier.endsWith(after)
    )
      continue;
    if ((before.length as i64) > longest) {
      longest = before.length as i64;
      best = {
        pattern: p,
        star: specifier.slice(
          before.length as i64,
          (specifier.length - after.length) as i64,
        ),
      };
    }
  }
  return best;
}

// Whether a module is at `p` as an import names it: the file, the file with an extension a port
// meets, or a directory.
function present(p: string): boolean {
  if (existsSync(p)) return true;
  for (const ext of [".ts", ".tsx", ".fsh", ".js"])
    if (existsSync(`${p}${ext}`)) return true;
  return false;
}

// The relative specifier a bare one imported from the file `from` resolves to through `paths`, or
// `baseUrl` alone, or undefined when it doesn't name a file there.
export function aliasOf(
  config: Ref<TsConfig>,
  from: string,
  specifier: string,
): string | undefined {
  if (
    specifier.startsWith(".") ||
    specifier.startsWith("/") ||
    /^[a-z]+:/.test(specifier)
  )
    return undefined;
  let candidates: string[] = [];
  const paths: Ref<{ [pattern: string]: string[] } | undefined> = config.paths;
  if (paths !== undefined) {
    const base = config.baseUrl ?? config.pathsBase;
    const matched = matchPath(Object.keys(paths), specifier);
    const targets = matched === undefined ? undefined : paths[matched.pattern];
    if (matched !== undefined && targets !== undefined)
      for (const target of targets)
        candidates.push(resolve(base, target.replace("*", matched.star)));
  }
  if (candidates.length === 0 && config.baseUrl !== undefined)
    candidates.push(resolve(config.baseUrl, specifier));
  for (const c of candidates) {
    if (!present(c)) continue;
    const rel = relative(dirname(from), c).split(sep).join("/");
    return rel.startsWith(".") ? rel : `./${rel}`;
  }
  return undefined;
}

// What the tsconfig.json governing the TS-compat file at `path`, with text `src`, decides for the
// lint, or undefined without one.
/** @throws {Error} */
export function tsOptions(path: string, src: string): TsOptions | undefined {
  const found = findTsConfig(dirname(path));
  if (found === undefined) return undefined;
  const config = readTsConfig(found);
  let aliases = new Map<string, string>();
  let program: Stmt[] = [];
  try {
    program = parse(src, { last: 0 });
  } catch (_e) {
    // The lint reports what doesn't parse itself.
  }
  for (const s of program) {
    let module: string | undefined = undefined;
    if (
      s.kind === "import" ||
      s.kind === "exportAll" ||
      s.kind === "exportNamed"
    )
      module = s.module;
    if (module === undefined || aliases.has(module)) continue;
    const to = aliasOf(config, path, module);
    if (to !== undefined) aliases.set(module, to);
  }
  const strict = config.strict === true;
  return {
    indexed: config.noUncheckedIndexedAccess ?? false,
    implicitAny: !(config.noImplicitAny ?? strict),
    aliases,
    config: found,
  };
}
