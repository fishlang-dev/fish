// Renaming a name everywhere it is used. What each use means is read from the checker's own answer,
// the edited program is checked again, and the edit is given only when every use of the old name and
// the new one still means what it did. What can't be told is refused rather than guessed.
import { existsSync, realpathSync } from "std:fs";
import { dirname, join, relative, resolve } from "std:path";
import { CompileError, locate, placeOf } from "./diag.fsh";
import { textIn, textOf, type Kept } from "./incremental.fsh";
import type { Comment, Token } from "./lexer.fsh";
import { MANIFEST } from "./manifest.fsh";
import { cachedSession } from "./mathlib.fsh";
import type { Module } from "./modules.fsh";
import { Index, loweredNames, topLevel } from "./navigate.fsh";
import { isReserved, parseWithComments } from "./parser.fsh";
import { Queries } from "./queries.fsh";
import { STD_BASE } from "./std.fsh";
import { workspaceAbove } from "./workspace.fsh";

export type Edit = { start: usize; end: usize; text: string };
type Refused = { refused: string };
// A program checked as its files read now.
export type Checks = { entry: string; kept: Ref<Kept> };

// How many characters of the user's files one rename checks. A rename that needs more is refused,
// or in one program too large to check again, held to a new name nothing in it writes.
const CHECKED: usize = 600_000;

// A place in a file, by its path and offset, as every program reading the file agrees on it.
type Place = { path: string; at: usize };

// A name where a file writes it, with the declarations it may mean; `key` and `value` are the two a
// shorthand property has, and any other name has its one in `value`.
type Use = {
  path: string;
  at: usize;
  name: string;
  key: string[];
  value: string[];
  shorthand: boolean;
};

// `path` is its real one, whichever way the program came to it, and `written` the editor's.
type OwnFile = { path: string; written: string; base: usize; src: string };

// A program read for the rename: its files, and what each use of the names means.
type Reading = {
  entry: string;
  files: OwnFile[];
  std: boolean;
  uses: Use[];
  // Two declarations with one name, as an override and what it overrides have.
  together: [string, string][];
  // Members an interface and a class may share by shape alone, which nothing here shows used so.
  alike: [string, string][];
  members: Set<string>;
  gathered: Set<string>;
  spelled: Set<string>;
  // The declarations another file can name.
  shared: Set<string>;
  interfaces: Set<string>;
  // Each file's own function `main`.
  starts: Set<string>;
};

function keyOf(p: Place): string {
  return `${p.at} ${p.path}`;
}

// What a name means when no declaration here is it, and when nothing says.
const OTHER = "other";
const UNKNOWN = "unknown";

// Whether `src` has `name` as a word.
function hasWord(src: string, name: string): boolean {
  for (let i = src.indexOf(name); i >= 0; i = src.indexOf(name, i + 1))
    if (
      !/[\w$#]/.test(src.charAt(i - 1)) &&
      !/[\w$]/.test(src.charAt(i + (name.length as i64)))
    )
      return true;
  return false;
}

// Words that are a keyword only by what follows them, as in `type T = ...` and `get size()`.
const JOINS = new Set([
  "as",
  "of",
  "is",
  "in",
  "from",
  "throws",
  "extends",
  "implements",
  "instanceof",
  "satisfies",
]);

// Whether the name at `i` is a keyword where it is: one a name or a string follows, or `*` or `{` in
// an import or an export.
function contextual(tokens: Ref<Token[]>, i: usize): boolean {
  if (i + 1 >= tokens.length) return false;
  const next: Ref<Token> = tokens[i + 1]!;
  if (next.newlineBefore) return false;
  if (next.kind === "string") return tokens[i]!.text === "from";
  if (next.kind === "ident" || next.kind === "private")
    return !JOINS.has(next.text);
  return (
    (next.text === "{" || next.text === "*") &&
    i > 0 &&
    ["import", "export"].includes(tokens[i - 1]!.text)
  );
}

// Whether a `quote` or `quoteType` template of `src` writes `name`.
/** @throws {CompileError} */
function quotes(src: string, name: string): boolean {
  if (!hasWord(src, "quote") && !hasWord(src, "quoteType")) return false;
  const { tokens } = parseWithComments(src, { last: 0 }, true);
  // Whether each template open here is a quote's.
  let within: boolean[] = [];
  for (let i: usize = 0; i < tokens.length; i++) {
    const t: Ref<Token> = tokens[i]!;
    if (!t.kind.startsWith("template")) continue;
    if (t.kind === "template" || t.kind === "templateHead")
      within.push(
        i > 0 &&
          tokens[i - 1]!.kind === "ident" &&
          ["quote", "quoteType"].includes(tokens[i - 1]!.text),
      );
    const quoted = within.at(-1) === true;
    if (t.kind === "template" || t.kind === "templateTail") within.pop();
    if (quoted && hasWord(src.slice(t.start as i64, t.end as i64), name))
      return true;
  }
  return false;
}

// What the program `kept` holds says of each use of `names`.
/** @throws {CompileError} */
function readingOf(
  kept: Ref<Kept>,
  entry: string,
  names: Ref<string[]>,
  within?: string,
): Reading {
  const only = new Set<string>([...names]);
  const modules: Ref<Module[]> = kept.loaded.modules;
  const sources = kept.loaded.sources.clone();
  let lowered = new Map<string, usize>();
  if (kept.parts !== undefined)
    lowered = loweredNames(modules, sources, kept.parts!.program);
  const index = new Index(
    kept.checked,
    modules,
    sources,
    only.clone(),
    lowered,
    within === undefined
      ? undefined
      : modules.find((m) => m.base < STD_BASE && realOf(m.path) === within)
          ?.base,
  );
  let files: OwnFile[] = [];
  let std = false;
  for (const m of modules) {
    if (m.path.startsWith("std:") || !m.path.endsWith(".fsh")) {
      if (names.length > 1 && hasWord(m.src, names[1]!)) std = true;
      continue;
    }
    let src = m.src.clone();
    for (const s of sources) if (s.base === m.base) src = s.src.clone();
    files.push({
      path: realOf(m.path),
      written: writtenPath(entry, m),
      base: m.base,
      src,
    });
  }
  const placed = (at: usize): string => {
    if (at >= STD_BASE) return OTHER;
    const start = placeOf(sources, at);
    for (const f of files)
      if (start >= f.base && start <= f.base + f.src.length)
        return keyOf({ path: f.path.clone(), at: start - f.base });
    return OTHER;
  };
  // A use may lead on to what it is an alias of, or a class's name to its constructor, whose names
  // are their own.
  const reads = (at: usize, name: string): boolean => {
    const start = placeOf(sources, at);
    for (const f of files)
      if (start >= f.base && start <= f.base + f.src.length)
        return (
          f.src.startsWith(name, (start - f.base) as i64) &&
          !/[\w$]/.test(f.src.charAt((start - f.base + name.length) as i64))
        );
    return true;
  };
  let means = new Map<usize, usize[]>();
  for (const u of index.uses) {
    let had = means.get(u.start) ?? [];
    if (!had.includes(u.decl.start)) had.push(u.decl.start);
    means.set(u.start, had);
  }
  let uses: Use[] = [];
  let together: [string, string][] = [];
  for (const f of files) {
    if (within !== undefined && f.path !== within) continue;
    if (!names.some((n) => hasWord(f.src, n))) continue;
    const { tokens } = parseWithComments(f.src, { last: 0 }, true);
    for (let i: usize = 0; i < tokens.length; i++) {
      const t: Ref<Token> = tokens[i]!;
      if (t.kind !== "ident" && t.kind !== "private") continue;
      if (!only.has(t.text)) continue;
      const start = f.base + t.start;
      let decls = (means.get(start) ?? []).filter((d) => reads(d, t.text));
      if (index.decls.has(start) && !decls.includes(start)) decls.push(start);
      if (decls.some((d) => index.aliases.has(d)))
        decls = decls.filter((d) => index.aliases.has(d));
      // A function given where std adapts it, as a route's handler, also runs std's adapter.
      if (decls.some((d) => d < STD_BASE && !index.members.has(d)))
        decls = decls.filter((d) => d < STD_BASE);
      const other = index.others.has(start) || index.keys.has(start);
      if (decls.length === 0 && !other && contextual(tokens, i)) continue;
      const shorthand = index.shorthands.has(start);
      let use: Use = {
        path: f.path.clone(),
        at: t.start,
        name: t.text.clone(),
        key: [],
        value: [],
        shorthand,
      };
      for (const d of decls) {
        const key = placed(d);
        if (shorthand && index.members.has(d)) use.key.push(key);
        else use.value.push(key);
      }
      // A read through a union names a member of each class in it.
      const read = decls.filter((d) => index.members.has(d));
      for (const d of read) together.push([placed(read[0]!), placed(d)]);
      if (shorthand && other && use.key.length === 0) use.key.push(OTHER);
      if (!shorthand && other) use.value.push(OTHER);
      if (use.value.length === 0) use.value.push(UNKNOWN);
      use.value.sort();
      use.key.sort();
      uses.push(use);
    }
  }
  for (const [a, b] of index.together)
    if (a !== b) together.push([placed(a), placed(b)]);
  let alike: [string, string][] = [];
  for (const l of index.links) {
    if (!index.members.has(l.from.start) || !index.members.has(l.to.start))
      continue;
    const pair: [string, string] = [placed(l.from.start), placed(l.to.start)];
    if (l.used) together.push(pair);
    else alike.push(pair);
  }
  const all = (of: Ref<Set<usize>>): Set<string> => {
    let out = new Set<string>();
    for (const at of of) out.add(placed(at));
    return out;
  };
  const members = all(index.members);
  const gathered = all(index.gathered);
  const interfaces = all(index.wanted);
  const shared = all(index.shared);
  let starts = new Set<string>();
  if (only.has("main"))
    for (const m of modules) {
      const at =
        m.base < STD_BASE ? topLevel(modules, sources, m, "main") : undefined;
      if (at !== undefined) starts.add(placed(at!.start));
    }
  return {
    entry,
    files,
    std,
    uses,
    together,
    alike,
    members,
    gathered,
    spelled: index.spelled.clone(),
    shared,
    interfaces,
    starts,
  };
}

// Where the editor has a module of the program at `entry`: the checker knows an imported file by its
// real path, whatever links the editor's own goes through.
function writtenPath(entry: string, m: Ref<Module>): string {
  return resolve(dirname(entry), m.file);
}

// The files `src` names in an import, an export or a worker, read as text so a file that doesn't
// parse still says what it reads; ANY for a package or an alias, which may lead to any file.
function namedIn(path: string, src: string): string[] {
  let out: string[] = [];
  const named = /(?:from|import|spawnWorker|workerPool)\s*\(?\s*["']([^"'\n]+)["']/g;
  for (const m of src.matchAll(named)) {
    const to = m[1]!;
    if (/^\.\.?(\/|$)/.test(to)) {
      const at = resolve(dirname(path), to);
      out.push(`${at.replace(/\.(fsh|ts|tsx|js)$/, "")}.fsh`);
      out.push(join(at, "index.fsh"));
    } else if (!/^(std|node|bun|build):/.test(to)) out.push(ANY);
  }
  return out;
}

const ANY = "*";

// What each file of `files` names, a package or an alias only where its manifest has one that may be
// a folder here.
/** @throws {IoError} */
function readsOf(files: Ref<Map<string, string>>): Map<string, string[]> {
  let names = new Map<string, string[]>();
  let local = new Map<string, boolean>();
  for (const [path, src] of files) {
    let named = namedIn(path, src);
    if (named.includes(ANY)) {
      const dir = dirname(path);
      if (!local.has(dir)) {
        const at = packageOf(dir);
        const manifest =
          at === undefined ? undefined : textOf(join(at!, MANIFEST));
        local.set(
          dir,
          /\[paths\]|\bpath\s*=|\bworkspace\b/.test(manifest ?? ""),
        );
      }
      if (!local.get(dir)!) named = named.filter((n) => n !== ANY);
    }
    names.set(path, named);
  }
  return names;
}

// How much source the program at `path` has, as far as its files' imports say.
function programSize(
  path: string,
  files: Ref<Map<string, string>>,
  names: Ref<Map<string, string[]>>,
): usize {
  let size: usize = 0;
  let next: string[] = [path.clone()];
  let had = new Set<string>([path.clone()]);
  for (let i: usize = 0; i < next.length; i++) {
    const at = next[i]!.clone();
    size += files.get(at)?.length ?? 0;
    for (const to of names.get(at) ?? [])
      if (files.has(to) && !had.has(to)) {
        had.add(to.clone());
        next.push(to.clone());
      }
  }
  return size;
}

// Every file that may read `target`, by what each names.
function readersOf(
  target: string,
  names: Ref<Map<string, string[]>>,
): string[] {
  let out: string[] = [target];
  let had = new Set<string>([target.clone()]);
  for (let i: usize = 0; i < out.length; i++) {
    const to = out[i]!.clone();
    for (const [path, reads] of names)
      if (!had.has(path) && (reads.includes(to) || reads.includes(ANY))) {
        had.add(path.clone());
        out.push(path.clone());
      }
  }
  return out;
}

// The folder whose files may read the one at `path`: its workspace's, its package's or its own.
function around(path: string): string {
  try {
    const w = workspaceAbove(dirname(path));
    if (w !== undefined) return w!.dir.clone();
  } catch (_e) {
    // A manifest that doesn't read is reported where it is checked; its folder still holds files.
  }
  return packageOf(dirname(path)) ?? dirname(path);
}

// The nearest folder with a manifest, from `from` up.
function packageOf(from: string): string | undefined {
  for (let dir = from.clone(); ; dir = dirname(dir)) {
    if (existsSync(join(dir, MANIFEST))) return dir;
    if (dirname(dir) === dir) return undefined;
  }
}

function shownAt(from: string, path: string, src: string, at: usize): string {
  const { line } = locate(src, at);
  return `${relative(dirname(from), path)}:${line}`;
}

function badName(old: string, to: string): string | undefined {
  const valid = old.startsWith("#")
    ? /^#[A-Za-z_$][\w$]*$/.test(to)
    : /^[A-Za-z_$][\w$]*$/.test(to) && !isReserved(to);
  if (valid) return undefined;
  return old.startsWith("#")
    ? `'${to}' isn't a private name like '${old}'; start it with '#'`
    : `'${to}' isn't a name '${old}' can be renamed to`;
}

// The first error of a check, with where it is.
function why(e: Ref<CompileError>, entry: string, src: string): string {
  const x: Ref<CompileError> = e.errors.length > 0 ? e.errors[0]! : e;
  for (const s of x.sources.length > 0 ? x.sources : e.sources)
    if (x.start >= s.base && x.start <= s.base + s.src.length)
      return `${s.file}:${locate(s.src, x.start - s.base).line}: ${x.message}`;
  return `${shownAt(entry, entry, src, Math.min(x.start, src.length))}: ${x.message}`;
}

/** @throws {CompileError | Error | IoError} */
function checkedAt(entry: string, open: Ref<Map<string, string>>): Kept {
  let looked: string[] = [];
  return new Queries(entry, undefined, open.clone(), true).checked(
    cachedSession(),
    looked,
    undefined,
  );
}

function sizeOf(r: Ref<Reading>): usize {
  let size: usize = 0;
  for (const f of r.files) size += f.src.length;
  return size;
}

// Each use of a reading's names by where it is once `edits` are made, with what it means there.
function meanings(r: Ref<Reading>, edits: Ref<Map<string, Edit[]>>): string[] {
  const moved = (key: string, value: boolean): string => {
    const space = key.indexOf(" ");
    if (space < 0) return key;
    const at = (parseInt(key.slice(0, space)) ?? 0) as usize;
    const path = key.slice(space + 1);
    let shift: i64 = 0;
    for (const e of edits.get(path) ?? []) {
      if (e.start < at)
        shift += (e.text.length as i64) - ((e.end - e.start) as i64);
      // A shorthand's edit writes the property's name, then the variable's.
      else if (e.start === at && value && e.text.includes(":"))
        shift += e.text.indexOf(":") + 2;
    }
    return `${(at as i64) + shift} ${path}`;
  };
  let shorthands = new Set<string>();
  for (const u of r.uses)
    if (u.shorthand) shorthands.add(keyOf({ path: u.path, at: u.at }));
  const at = (d: string): string =>
    moved(d, shorthands.has(d) && !r.members.has(d));
  let out: string[] = [];
  for (const u of r.uses) {
    const here = keyOf({ path: u.path, at: u.at });
    let split = false;
    for (const e of edits.get(u.path) ?? [])
      if (e.start === u.at && e.text.includes(":")) split = true;
    let value = [...new Set(u.value.map((d) => at(d)))];
    let key = [...new Set(u.key.map((d) => at(d)))];
    value.sort();
    key.sort();
    if (split) {
      out.push(`${moved(here, false)}: ${key.length > 0 ? key.join() : OTHER}`);
      out.push(`${moved(here, true)}: ${value.join()}`);
    } else out.push(`${moved(here, false)}: ${[...key, ...value].join()}`);
  }
  out.sort();
  return out;
}

// The edits renaming what is at `offset` of the file at `path` to `to`, by file, or why it can't be
// renamed. `held` are programs already checked as their files read now, that at `path` first; other
// files that read the name are found under the workspace and `roots`, and checked.
/** @throws {CompileError | Error | IoError} */
export function renameEdits(
  held: Ref<Checks[]>,
  file: string,
  offset: usize,
  to: string,
  open: Ref<Map<string, string>>,
  sourceFiles: (root: string) => string[],
): { edits: Map<string, Edit[]>; texts: Map<string, string> } | Refused {
  const path = realOf(file);
  const text = textIn(open, file) ?? "";
  let from = offset;
  while (from > 0 && /[\w$#]/.test(text.charAt((from - 1) as i64))) from--;
  let end = from;
  while (/[\w$#]/.test(text.charAt(end as i64))) end++;
  const old = text.slice(from as i64, end as i64);
  if (!/^#?[A-Za-z_$][\w$]*$/.test(old) || isReserved(old))
    return { refused: "there's no name here to rename" };
  const bad = badName(old, to);
  if (bad !== undefined) return { refused: bad! };
  if (to === "main")
    return { refused: "'main' is the function a program starts at" };
  if (old === to) return { refused: `it is already named '${to}'` };
  const names = [old.clone(), to.clone()];
  // A name only its own file can write needs none of the others read.
  let readings: Reading[] = [
    readingOf(held[0]!.kept, held[0]!.entry, names, path),
  ];
  let targets = targetsAt(readings[0]!, path, from);
  const local =
    targets.size > 0 &&
    old !== "main" &&
    isLocal(readings[0]!, targets, path, old);
  let files = new Map<string, string>();
  let reads = new Map<string, string[]>();
  if (!local) {
    // What is too large to check is refused before the whole program is read.
    const known: Ref<Reading> = readings[0]!;
    if (
      old !== "main" &&
      !targets.has(UNKNOWN) &&
      !targets.has(OTHER) &&
      [...targets].some(
        (t) =>
          !t.endsWith(` ${path}`) ||
          known.shared.has(t) ||
          (known.members.has(t) && !old.startsWith("#")),
      )
    ) {
      files = filesAround(sourceFiles(around(path)), open);
      reads = readsOf(files);
      let loaded = new Set<string>();
      for (const h of held)
        for (const m of h.kept.loaded.modules) loaded.add(realOf(m.path));
      let order = [...needing(targets, names, files, reads)];
      order.reverse();
      for (const f of order)
        if (!loaded.has(f) && programSize(f, files, reads) > CHECKED)
          return { refused: tooLarge(old, relative(dirname(path), f)) };
    }
    readings = [readingOf(held[0]!.kept, held[0]!.entry, names)];
    targets = targetsAt(readings[0]!, path, from);
  }
  if (targets.has(UNKNOWN) || targets.size === 0)
    return {
      refused: `what '${old}' is here isn't known, so it can't be renamed`,
    };
  if (targets.has(OTHER))
    return {
      refused: `'${old}' is a property of an object type, or declared in std or another language, so it can't be renamed`,
    };
  const first: Ref<Reading> = readings[0]!;
  if (old === "main" && [...targets].some((t) => first.starts.has(t)))
    return {
      refused: "a program starts at 'main', so it can't be renamed",
    };
  let isMember = false;
  let isShared = false;
  for (const t of targets) {
    if (first.members.has(t) && !old.startsWith("#")) isMember = true;
    if (first.shared.has(t)) isShared = true;
  }
  let spent: usize = 0;
  if (isMember || isShared) {
    if (files.size === 0) {
      files = filesAround(sourceFiles(around(path)), open);
      reads = readsOf(files);
    }
    const needed = needing(targets, names, files, reads);
    let covered = new Set<string>();
    for (const x of readings[0]!.files) covered.add(x.path.clone());
    for (let i: usize = 1; i < held.length; i++) {
      const h: Ref<Checks> = held[i]!;
      let adds = false;
      for (const m of h.kept.loaded.modules) {
        const real = realOf(m.path);
        if (needed.has(real) && !covered.has(real)) adds = true;
      }
      if (!adds) continue;
      const r = readingOf(h.kept, h.entry, names);
      for (const x of r.files) covered.add(x.path.clone());
      readings.push(r);
    }
    // The files reading most first, since one's program holds the others'.
    let order = [...needed];
    order.reverse();
    for (const f of order) {
      if (covered.has(f)) continue;
      const shown = relative(dirname(path), f);
      const src = files.get(f) ?? "";
      if (spent + programSize(f, files, reads) > CHECKED)
        return {
          refused: tooLarge(old, shown),
        };
      try {
        const r = readingOf(checkedAt(f, open), f, names);
        for (const x of r.files) covered.add(x.path.clone());
        spent += sizeOf(r);
        readings.push(r);
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        return {
          refused: `${shown} may use '${old}' and doesn't check, so its uses aren't known: ${why(e, f, src)}`,
        };
      }
    }
  }
  // An override, an implementation and a setter are renamed with what they share a name with.
  for (let grew = true; grew;) {
    grew = false;
    for (const r of readings)
      for (const [a, b] of r.together)
        if (targets.has(a) !== targets.has(b)) {
          targets.add(a);
          targets.add(b);
          grew = true;
        }
  }
  if (targets.has(OTHER))
    return {
      refused: `'${old}' has to match a member declared in std or an object type, so it can't be renamed`,
    };
  const refused = membersRefused(readings, targets, old, to);
  if (refused !== undefined) return { refused: refused! };

  let edits = new Map<string, Edit[]>();
  let texts = new Map<string, string>();
  let done = new Set<string>();
  for (const r of readings) {
    for (const u of r.uses) {
      if (u.name !== old) continue;
      const src = r.files.find((f) => f.path === u.path)!.src;
      const at = shownAt(path, u.path, src, u.at);
      if (u.value.includes(UNKNOWN))
        return {
          refused: `what '${old}' means at ${at} isn't known, so it can't be renamed`,
        };
      const named = (of: Ref<string[]>): boolean | undefined =>
        of.every((d) => targets.has(d))
          ? of.length > 0
          : of.some((d) => targets.has(d))
            ? undefined
            : false;
      const value = named(u.value);
      const key = named(u.key);
      if (value === undefined || key === undefined)
        return {
          refused: `'${old}' at ${at} names this and something else as well`,
        };
      const place = keyOf({ path: u.path, at: u.at });
      if ((!value && !key) || done.has(place)) continue;
      done.add(place);
      let list = edits.get(u.path) ?? [];
      list.push({
        start: u.at,
        end: u.at + old.length,
        text:
          !u.shorthand || (value && key)
            ? to.clone()
            : value
              ? `${old}: ${to}`
              : `${to}: ${old}`,
      });
      edits.set(u.path.clone(), list);
      texts.set(u.path.clone(), src.clone());
    }
    // An error named in a comment beside its clause: `/** @throws {Bad} */`.
    for (const f of r.files) {
      if (!f.src.includes("@throws") || !hasWord(f.src, old)) continue;
      let means = false;
      for (const u of r.uses)
        if (
          u.path === f.path &&
          u.name === old &&
          u.value.some((d) => targets.has(d) && !r.members.has(d))
        )
          means = true;
      if (!means) continue;
      for (const at of thrownIn(f.src, old)) {
        const place = keyOf({ path: f.path, at });
        if (done.has(place)) continue;
        done.add(place);
        let list = edits.get(f.path) ?? [];
        list.push({ start: at, end: at + old.length, text: to.clone() });
        edits.set(f.path.clone(), list);
        texts.set(f.path.clone(), f.src.clone());
      }
    }
  }
  // The files' new texts for the check, and their edits under the paths the editor has.
  let edited = open.clone();
  let written = new Map<string, Edit[]>();
  let before = new Map<string, string>();
  for (const real of [...edits.keys()]) {
    let list = edits.get(real)!.clone();
    list.sort((a, b) => (a.start as i64) - (b.start as i64));
    edits.set(real.clone(), list.clone());
    let out = "";
    let last: usize = 0;
    const src = texts.get(real)!;
    for (const e of list) {
      out += src.slice(last as i64, e.start as i64) + e.text;
      last = e.end;
    }
    out += src.slice(last as i64);
    let shown: string | undefined = undefined;
    for (const r of readings)
      for (const f of r.files)
        if (f.path === real) {
          edited.set(f.written.clone(), out.clone());
          if (shown === undefined) shown = f.written.clone();
        }
    edited.set(real.clone(), out);
    written.set(shown ?? real.clone(), list);
    before.set(shown ?? real.clone(), src.clone());
  }
  for (const r of readings) {
    if (!r.files.some((f) => edits.has(f.path))) continue;
    const size = sizeOf(r);
    if (spent + size > CHECKED) {
      const large = `the program at ${relative(dirname(path), realOf(r.entry))} is too large to check again`;
      // What reads these writes no name the check knows.
      if (isMember && (old === "toString" || to === "toString"))
        return {
          refused: `${large}, and a template may call 'toString', so it can't be renamed`,
        };
      const quoting = r.files.find((f) => quotes(f.src, old));
      if (quoting !== undefined)
        return {
          refused: `${large}, and a macro's quote in ${relative(dirname(path), quoting!.path)} names '${old}', so it can't be renamed`,
        };
      // A name nothing in the program writes can't take another's place or have its own taken.
      if (
        !r.std &&
        !r.files.some((f) => hasWord(f.src, to)) &&
        !r.alike.some(([a, b]) => targets.has(a) !== targets.has(b))
      )
        continue;
      return {
        refused: `the program at ${relative(dirname(path), realOf(r.entry))} is too large to check with '${to}', which it already uses; choose a name it doesn't`,
      };
    }
    spent += size;
    let after: Reading;
    try {
      after = local
        ? readingOf(checkedAt(r.entry, edited), r.entry, names, path)
        : readingOf(checkedAt(r.entry, edited), r.entry, names);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      return {
        refused: `the program wouldn't check with '${old}' named '${to}': ${why(e, r.entry, edited.get(file) ?? text)}`,
      };
    }
    const was = meanings(r, edits);
    const now = meanings(after, new Map<string, Edit[]>());
    if (was !== now)
      return {
        refused: `'${to}' already names something else where '${old}' is used, so the program would change what it does`,
      };
  }
  return { edits: written, texts: before };
}

function tooLarge(old: string, shown: string): string {
  return `renaming '${old}' means checking more of the files that read it than a rename does, ${shown} among them`;
}

// The text of each file `found`, as the editor has it, and of what it has open.
/** @throws {IoError} */
function filesAround(
  found: Ref<string[]>,
  open: Ref<Map<string, string>>,
): Map<string, string> {
  let files = new Map<string, string>();
  for (const f of found) files.set(realOf(f), textIn(open, f) ?? "");
  for (const [f, src] of open)
    if (f.endsWith(".fsh")) files.set(realOf(f), src.clone());
  return files;
}

// The files that may read one of `targets` and write one of `names`.
function needing(
  targets: Ref<Set<string>>,
  names: Ref<string[]>,
  files: Ref<Map<string, string>>,
  reads: Ref<Map<string, string[]>>,
): Set<string> {
  let needed = new Set<string>();
  for (const t of targets)
    for (const f of readersOf(realOf(t.slice(t.indexOf(" ") + 1)), reads)) {
      const src = files.get(f) ?? "";
      if (names.some((n) => hasWord(src, n))) needed.add(f);
    }
  return needed;
}

// What the cursor is on: a shorthand's variable rather than the property it also names.
function targetsAt(r: Ref<Reading>, path: string, at: usize): Set<string> {
  let out = new Set<string>();
  for (const u of r.uses)
    if (u.path === path && u.at === at) for (const d of u.value) out.add(d);
  return out;
}

// Whether `targets` are declared in the file at `path`, neither members nor exported, and `r` knows
// what each use of `old` there is.
function isLocal(
  r: Ref<Reading>,
  targets: Ref<Set<string>>,
  path: string,
  old: string,
): boolean {
  for (const t of targets)
    if (!t.endsWith(` ${path}`) || r.members.has(t) || r.shared.has(t))
      return false;
  return !r.uses.some((u) => u.name === old && u.value.includes(UNKNOWN));
}

// Why a member can't be renamed though each place naming it is known: something takes a value's
// members by their names without writing them.
function membersRefused(
  readings: Ref<Reading[]>,
  targets: Ref<Set<string>>,
  old: string,
  to: string,
): string | undefined {
  for (const r of readings) {
    if (![...r.members].some((m) => targets.has(m))) continue;
    if ([...r.gathered].some((m) => targets.has(m)))
      return `a spread or a rest pattern takes '${old}' by its name, so renaming it could change what the program does`;
    for (const name of [old, to])
      if (r.spelled.has(name))
        return `an optional member, a string or an 'in' names '${name}', so renaming '${old}' could change what the program does`;
    // The check of the edited program finds an object an interface no longer fits.
    if (
      sizeOf(r) > CHECKED &&
      [...r.interfaces].some((m) => targets.has(m)) &&
      r.uses.some(
        (u) =>
          u.name === old && (u.key.includes(OTHER) || u.value.includes(OTHER)),
      )
    )
      return `an object may have '${old}' for an interface, so it can't be renamed`;
  }
  return undefined;
}

// Where a comment's `@throws {...}` names `name`.
function thrownIn(src: string, name: string): usize[] {
  let out: usize[] = [];
  let comments: Comment[] = [];
  try {
    comments = parseWithComments(src, { last: 0 }, true).comments;
  } catch (_e) {
    return out;
  }
  for (const c of comments)
    for (const m of src
      .slice(c.start as i64, c.end as i64)
      .matchAll(/@throws\s*\{[^}]*\}/g))
      for (const w of m[0]!.matchAll(/[\w$.]+/g))
        if (w[0]! === name)
          out.push(c.start + (m.index as usize) + (w.index as usize));
  return out;
}

function realOf(path: string): string {
  try {
    return realpathSync(path);
  } catch (_e) {
    return resolve(path);
  }
}
