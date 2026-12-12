import { existsSync } from "std:fs";
import { dirname, join, relative, resolve } from "std:path";
import { readPackage, type Versions } from "./deps.fsh";
import { findTsConfig, readTsConfig } from "./tsconfig.fsh";

// What part of a project a file is, as `fishc survey` sorts it. A port targets the code that runs
// on a server or a command line, with its tests; browser code stays TypeScript, bundled and served
// as it is, so the survey lists it apart rather than grading it.

export type Role = "backend" | "frontend" | "tests" | "scripts";
// `rule` says what decided the role, in words.
export type Placed = { role: Role; rule: string };

export const ROLES: Role[] = ["backend", "frontend", "tests", "scripts"];

export function targeted(role: Role): boolean {
  return role !== "frontend";
}

const TEST_FOLDERS = new Set([
  "test",
  "tests",
  "__tests__",
  "__mocks__",
  "e2e",
  "spec",
]);
const SCRIPT_FOLDERS = new Set(["scripts", "script", "bin", "tools"]);
const FRONTEND_FOLDERS = new Set([
  "client",
  "frontend",
  "browser",
  "components",
  "ui",
  "www",
  "public",
]);
const BACKEND_FOLDERS = new Set(["server", "backend", "api"]);
// A dependency on one of these makes a package a server's, or else a browser's.
const SERVER_PACKAGES = [
  "express",
  "hono",
  "fastify",
  "koa",
  "@nestjs/core",
  "polka",
  "restify",
  "@hono/node-server",
  "@trpc/server",
  "elysia",
];
const BROWSER_PACKAGES = [
  "react",
  "react-dom",
  "preact",
  "vue",
  "svelte",
  "solid-js",
  "@angular/core",
  "lit",
  "next",
  "nuxt",
  "@sveltejs/kit",
  "astro",
  "@remix-run/react",
];

// What a directory's package and tsconfig.json decide; `browser` names the browser framework its
// package depends on, or is empty.
type Context = { role: Role; rule: string; browser: string };

// The surveyed directory, and each directory's context found once.
export type Roles = { dir: string; contexts: Map<string, Context> };

export function roles(dir: string): Roles {
  return { dir: resolve(dir), contexts: new Map<string, Context>() };
}

// The role of `file`, a path relative to the surveyed directory: the first rule that applies of
// a test's name or folder, a scripts folder or a tool's config, the nearest frontend or backend
// folder, then the package's dependencies and tsconfig.json's `lib`. Anything else is backend.
export function roleOf(r: Mut<Roles>, file: string): Placed {
  const parts = file.split(/[\/\\]/);
  const name = parts[parts.length - 1]!;
  const folders = parts.slice(0, (parts.length - 1) as i64);
  if (/\.(test|spec)\.(ts|tsx|mts)$/.test(name))
    return { role: "tests", rule: `the name '${name}'` };
  for (const f of folders)
    if (TEST_FOLDERS.has(f))
      return { role: "tests", rule: `the folder '${f}/'` };
  for (const f of folders)
    if (SCRIPT_FOLDERS.has(f))
      return { role: "scripts", rule: `the folder '${f}/'` };
  if (/\.config\.(ts|mts)$/.test(name))
    return {
      role: "scripts",
      rule: `the name '${name}', a tool's configuration`,
    };
  for (let i = folders.length; i > 0; i--) {
    const f = folders[i - 1]!;
    if (FRONTEND_FOLDERS.has(f))
      return { role: "frontend", rule: `the folder '${f}/'` };
    if (BACKEND_FOLDERS.has(f))
      return { role: "backend", rule: `the folder '${f}/'` };
  }
  const at = dirname(join(r.dir, file));
  const c = contextOf(r, at);
  if (c.role !== "frontend" && c.browser !== "" && name.endsWith(".tsx"))
    return {
      role: "frontend",
      rule: `a .tsx file in a package depending on '${c.browser}'`,
    };
  return { role: c.role, rule: c.rule };
}

function contextOf(r: Mut<Roles>, at: string): Context {
  const had = r.contexts.get(at);
  if (had !== undefined)
    return { role: had.role, rule: had.rule, browser: had.browser };
  const c = decide(r.dir, at);
  r.contexts.set(at, { role: c.role, rule: c.rule, browser: c.browser });
  return c;
}

function decide(root: string, at: string): Context {
  const pkg = nearestPackage(at);
  let names: string[] = [];
  if (pkg !== undefined) {
    try {
      const read = readPackage(pkg);
      if (typeof read !== "string") {
        for (const n of keys(read.dependencies)) names.push(n);
        for (const n of keys(read.devDependencies)) names.push(n);
      }
    } catch (_e) {}
  }
  const where = pkg !== undefined ? shown(root, pkg) : "";
  const server = SERVER_PACKAGES.find((p) => names.includes(p));
  const browser = BROWSER_PACKAGES.find((p) => names.includes(p));
  const b = browser !== undefined ? browser : "";
  if (server !== undefined)
    return {
      role: "backend",
      rule: `${where} depends on '${server}'`,
      browser: b,
    };
  if (browser !== undefined)
    return {
      role: "frontend",
      rule: `${where} depends on '${browser}'`,
      browser: b,
    };
  const config = findTsConfig(at);
  if (config !== undefined) {
    let lib: string[] | undefined = undefined;
    try {
      lib = readTsConfig(config).lib;
    } catch (_e) {}
    if (lib !== undefined) {
      const dom = lib.some((l) => l.toLowerCase().startsWith("dom"));
      const file = shown(root, config);
      return dom
        ? { role: "frontend", rule: `${file} gives lib 'dom'`, browser: "" }
        : {
            role: "backend",
            rule: `${file} gives a lib without 'dom'`,
            browser: "",
          };
    }
  }
  return { role: "backend", rule: "no rule placed it elsewhere", browser: "" };
}

function keys(deps: Ref<Versions | undefined>): string[] {
  if (deps === undefined) return [];
  return Object.keys(deps);
}

// The nearest package.json from `at` up.
function nearestPackage(at: string): string | undefined {
  let dir = at;
  while (true) {
    const candidate = join(dir, "package.json");
    if (existsSync(candidate)) return candidate;
    const up = dirname(dir);
    if (up === dir) return undefined;
    dir = up;
  }
}

// A config's path as the report shows it: relative to the surveyed directory when inside it.
function shown(root: string, path: string): string {
  const rel = relative(root, path);
  return rel.startsWith("..") ? path : rel;
}
