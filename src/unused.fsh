import { readFileSync, realpathSync } from "std:fs";
import { relative } from "std:path";
import { locate } from "./diag.fsh";
import { fishFiles } from "./fmt.fsh";
import { resolveSpecifier } from "./modules.fsh";
import { parse, type Specifier, type Stmt } from "./parser.fsh";
import { testOf } from "./tests.fsh";

// `fishc unused`: what a package holds that none of its entry points reach. An entry point is a
// file the manifest names, or one a command runs on its own: a program with a top-level `main`, or
// a file of tests. Whatever might be used is left out, so what is listed can go.

export type UnusedExport = {
  file: string;
  name: string;
  line: usize;
  col: usize;
};
// Paths are relative to the package's directory; `unread` lists the files that couldn't be read or
// parsed, whose imports aren't known, so what they import may be listed wrongly.
export type Unused = {
  files: string[];
  exports: UnusedExport[];
  dependencies: string[];
  unread: string[];
};

// An import of another file of the package: the names it takes, or `all` when it takes the module
// whole, through a namespace import, `export *` or `require`.
type Edge = { file: string; names: string[]; all: boolean };
type Exported = { name: string; at: usize };
type Read = {
  path: string;
  src: string;
  read: boolean;
  entry: boolean;
  edges: Edge[];
  exports: Exported[];
  packages: string[];
};

/** @throws {IoError} */
export function unused(
  dir: string,
  entries: Ref<string[]>,
  dependencies: Ref<string[]>,
): Unused {
  const root = realpathSync(dir);
  let problems: string[] = [];
  let files: Read[] = [];
  let index = new Map<string, usize>();
  for (const path of fishFiles(root, problems)) {
    const real = realOf(path);
    if (real === undefined || index.has(real)) continue;
    index.set(real, files.length as usize);
    files.push(readFile(real));
  }
  let named = new Set<string>();
  for (const e of entries) {
    const real = realOf(e);
    if (real !== undefined) named.add(real);
  }
  let pending: usize[] = [];
  for (let i: usize = 0; i < files.length; i++)
    if (files[i]!.entry || named.has(files[i]!.path)) pending.push(i);
  let reached = new Set<usize>();
  let used = new Map<string, Set<string>>();
  let whole = new Set<string>();
  let packages: string[] = [];
  while (pending.length > 0) {
    const i = pending.pop()!;
    if (reached.has(i)) continue;
    reached.add(i);
    const f: Ref<Read> = files[i]!;
    for (const p of f.packages) packages.push(p);
    for (const e of f.edges) {
      if (e.all) whole.add(e.file);
      const had = used.get(e.file);
      let names = had !== undefined ? had : new Set<string>();
      for (const n of e.names) names.add(n);
      used.set(e.file, names);
      const j = index.get(e.file);
      if (j !== undefined && !reached.has(j)) pending.push(j);
    }
  }
  let out: Unused = { files: [], exports: [], dependencies: [], unread: [] };
  for (let i: usize = 0; i < files.length; i++) {
    const f: Ref<Read> = files[i]!;
    const shown = relative(root, f.path);
    if (!f.read) out.unread.push(shown);
    if (!reached.has(i)) {
      out.files.push(shown);
      continue;
    }
    // An entry point's exports are what it offers, and a module taken whole may use any of them.
    if (f.entry || named.has(f.path) || whole.has(f.path)) continue;
    const names = used.get(f.path);
    for (const x of f.exports) {
      if (names !== undefined && names.has(x.name)) continue;
      const { line, col } = locate(f.src, x.at);
      out.exports.push({ file: shown, name: x.name, line, col });
    }
  }
  for (const d of dependencies)
    if (!packages.some((p) => p === d || p.startsWith(`${d}/`)))
      out.dependencies.push(d);
  return out;
}

function realOf(path: string): string | undefined {
  try {
    return realpathSync(path);
  } catch (_e) {
    return undefined;
  }
}

function readFile(path: string): Read {
  let f: Read = {
    path,
    src: "",
    read: false,
    entry: false,
    edges: [],
    exports: [],
    packages: [],
  };
  let statements: Stmt[] = [];
  try {
    f.src = readFileSync(path, "utf8");
    let ids: { last: usize } = { last: 0 };
    statements = parse(f.src, ids);
    f.read = true;
  } catch (_e) {
    return f;
  }
  for (const s of statements) take(f, s);
  return f;
}

// What one top-level statement makes the file: an entry point, an importer or an exporter.
function take(f: Mut<Read>, s: Ref<Stmt>) {
  f.entry = f.entry || isTest(s);
  switch (s.kind) {
    case "function":
      if (s.name === "main") f.entry = true;
      break;
    case "export":
      for (const name of declared(s.body)) {
        if (name === "main") f.entry = true;
        f.exports.push({ name, at: s.start });
      }
      break;
    case "exportDefault":
      f.exports.push({ name: "default", at: s.start });
      break;
    case "exportNamed":
      for (const sp of s.specifiers)
        f.exports.push({
          name: sp.alias !== undefined ? sp.alias : sp.name,
          at: sp.start,
        });
      if (s.module !== undefined)
        edge(
          f,
          s.module,
          s.specifiers.map((sp) => sp.name),
          false,
        );
      break;
    case "exportAll":
      if (s.alias !== undefined) f.exports.push({ name: s.alias, at: s.start });
      edge(f, s.module, [], true);
      break;
    case "import":
      edge(f, s.module, importedNames(s), s.namespace !== undefined);
      break;
    case "importEquals":
      if (s.require !== undefined) edge(f, s.require, [], true);
      break;
    default:
      break;
  }
}

// A malformed test is still a test, which `fishc test` reports when it runs the file.
function isTest(s: Ref<Stmt>): boolean {
  try {
    return testOf(s) !== undefined;
  } catch (_e) {
    return true;
  }
}

function importedNames(s: Ref<Extract<Stmt, { kind: "import" }>>): string[] {
  let names: string[] = [];
  if (s.default !== undefined) names.push("default");
  const list: Ref<Specifier[] | undefined> = s.named;
  if (list !== undefined) for (const sp of list) names.push(sp.name);
  return names;
}

// The names an exported declaration gives.
function declared(body: Ref<Stmt>): string[] {
  switch (body.kind) {
    case "function":
    case "enum":
    case "typeAlias":
    case "interface":
      return [body.name];
    case "class": {
      const name = body.name;
      return name !== undefined ? [name] : [];
    }
    case "let": {
      let names: string[] = [];
      for (const d of body.declarations)
        if (d.target.kind === "ident") names.push(d.target.name);
      return names;
    }
    case "declare":
      return declared(body.body);
    default:
      return [];
  }
}

// An import of another file is followed when it names one; any other names a package, or one of
// std's or Rust's modules, which the dependency check matches by name.
function edge(f: Mut<Read>, specifier: string, names: string[], all: boolean) {
  if (!/^\.\.?(\/|$)/.test(specifier)) {
    f.packages.push(specifier);
    return;
  }
  const from = f.path;
  let looked: string[] = [];
  try {
    const file = realpathSync(
      resolveSpecifier(from, specifier, { start: 0, end: 0 }, looked),
    );
    f.edges.push({ file, names, all });
  } catch (_e) {}
}

export function formatUnused(u: Ref<Unused>): string {
  let sections: string[] = [];
  if (u.files.length > 0)
    sections.push(
      [
        `files no entry point reaches (${u.files.length})`,
        ...u.files.map((f) => `  ${f}`),
      ].join("\n"),
    );
  if (u.exports.length > 0)
    sections.push(
      [
        `exports nothing imports (${u.exports.length})`,
        ...u.exports.map((x) => `  ${x.file}:${x.line}:${x.col}  ${x.name}`),
      ].join("\n"),
    );
  if (u.dependencies.length > 0)
    sections.push(
      [
        `dependencies nothing imports (${u.dependencies.length})`,
        ...u.dependencies.map((d) => `  ${d}`),
      ].join("\n"),
    );
  if (u.unread.length > 0)
    sections.push(
      [
        `files that couldn't be read, so what they import isn't known (${u.unread.length})`,
        ...u.unread.map((f) => `  ${f}`),
      ].join("\n"),
    );
  if (sections.length === 0)
    return "nothing unused: every file, export and dependency is reached from an entry point";
  return sections.join("\n\n");
}
