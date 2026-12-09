// `fishc fmt`: Fish files formatted in place, checked for CI, or piped through.

import { randomBytes } from "node:crypto";
import { accessSync, closeSync, constants, type Dirent, fchmodSync, fstatSync, ftruncateSync, linkSync, lstatSync, openSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, unlinkSync, writeSync } from "node:fs";
import { basename, dirname, join, relative, resolve, sep } from "node:path";
import { CompileError, formatError } from "./diag.fsh";
import { type Ids } from "./ids.fsh";
import { type Comment } from "./lexer.fsh";
import { MANIFEST } from "./manifest.fsh";
import { parseWithComments, type Specifier, type Stmt } from "./parser.fsh";
import { format } from "./printer.fsh";
import { covers } from "./reads.fsh";

const SKIPPED = new Set(["target", "node_modules"]);

// Globs a format leaves out, `[fmt] exclude` and each `--exclude`, relative to `dir`: the package's
// directory, or the working one outside a package.
export type Excluded = { dir: string; globs: string[] };

// Whether `path` is one the globs leave out, or lies in a directory they do.
function excluded(skip: Ref<Excluded>, path: string): boolean {
  if (skip.globs.length === 0) return false;
  const inside = relative(skip.dir, resolve(path));
  if (inside === "" || inside.startsWith("..")) return false;
  return covers(skip.globs, inside.split(sep).join("/"));
}

// What went wrong with a file system call, as its message says.
function reason(e: Ref<IoError>): string {
  return e.message;
}

function shown(path: string): string {
  const near = relative(process.cwd(), path);
  return near !== "" ? near : path;
}

// Reports each problem found so far and empties the list, giving 1 when there was one, else `code`.
function reported(problems: Mut<string[]>, code: i64): i64 {
  if (problems.length === 0) return code;
  while (problems.length > 0) console.error(problems.shift()!);
  return 1;
}

// Every `.fsh` file under `dir`, in name order. Build output, dependencies, hidden directories and
// packages nested below are left out; links to directories aren't followed, so a search stays
// inside the tree and can't loop. A directory that can't be read is added to `problems` and skipped,
// and a file or directory `skip` excludes is skipped without a word.
export function fishFiles(dir: string, problems: Mut<string[]>, top = true, skip: Excluded = { dir: "", globs: [] }): string[] {
  let entries: Dirent[] = [];
  try {
    if (!top && lstatSync(join(dir, MANIFEST), { throwIfNoEntry: false }) !== undefined) return [];
    entries = readdirSync(dir, { withFileTypes: true });
  } catch (e) {
    problems.push(`fishc fmt: can't read '${shown(dir)}': ${reason(e as IoError)}`);
    return [];
  }
  entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  let found: string[] = [];
  for (const entry of entries) {
    const path = join(dir, entry.name);
    if (excluded(skip, path)) continue;
    if (entry.isDirectory() && !SKIPPED.has(entry.name) && !entry.name.startsWith(".")) {
      for (const f of fishFiles(path, problems, false, skip.clone())) found.push(f);
    } else if (entry.isFile() && entry.name.endsWith(".fsh")) found.push(path);
  }
  return found;
}

// Formats the files `paths` name, a directory standing for its `.fsh` files, rewriting those that
// change; with `check`, writes nothing and lists them instead. Gives the exit code: 1 when a file
// isn't formatted under `check` or couldn't be formatted, else 0. A file `skip` excludes is left as
// it is, named or found.
/** @throws {IoError} */
export function formatPaths(paths: string[], check: boolean, skip: Excluded = { dir: "", globs: [] }, sort = false): i64 {
  let code = 0;
  let problems: string[] = [];
  let files: string[] = [];
  for (const path of paths) {
    if (lstatSync(path, { throwIfNoEntry: false }) === undefined) problems.push(`fishc fmt: can't find '${path}'`);
    else if (excluded(skip, path)) continue;
    else if (statSync(path, { throwIfNoEntry: false })?.isDirectory() === true) {
      for (const f of fishFiles(path, problems, true, skip.clone())) files.push(f);
    } else files.push(path);
    code = reported(problems, code);
  }
  let seen = new Set<string>();
  for (const file of files) {
    let real = "";
    let bytes: Buffer = Buffer.alloc(0);
    try {
      real = realpathSync(file);
      bytes = readFileSync(real);
    } catch (e) {
      code = reported([`fishc fmt: can't read '${shown(file)}': ${reason(e as IoError)}`], code);
      continue;
    }
    if (seen.has(real)) continue;
    seen.add(real);
    const text = decoded(bytes, shown(file), problems);
    const out = text === undefined ? undefined : formatted(text, shown(file), problems, sort);
    code = reported(problems, code);
    if (out === undefined || out === text) continue;
    if (check) {
      console.log(shown(file));
      code = 1;
      continue;
    }
    const error = rewrite(real, out, bytes);
    if (error !== undefined) code = reported([`fishc fmt: can't write '${shown(file)}': ${error}`], code);
  }
  return code;
}

// Formats standard input to standard output; with `check`, writes nothing and gives 1 when the
// input isn't formatted.
/** @throws {IoError} */
export function formatStdin(check: boolean, sort = false): i64 {
  let problems: string[] = [];
  const text = decoded(readFileSync(0), "<stdin>", problems);
  const out = text === undefined ? undefined : formatted(text, "<stdin>", problems, sort);
  const code = reported(problems, 0);
  if (out === undefined) return code;
  if (check) return out === text ? 0 : 1;
  try {
    writeAll(1, Buffer.from(out));
  } catch (e) {
    // The reader went away, as `| head` does; nothing more can be said to it.
    if ((e as IoError).code === "EPIPE") return 1;
    throw e;
  }
  return 0;
}

// The text of `bytes`, refused rather than read with replacement characters, which would then be
// written back over the bytes they stand for.
function decoded(bytes: Ref<Uint8Array>, name: string, problems: Mut<string[]>): string | undefined {
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch (_e) {
    problems.push(`fishc fmt: '${name}' isn't valid UTF-8, so it's left as it was`);
    return undefined;
  }
}

// `text` formatted, with its imports sorted when `sort` says so, which formats it again because a
// sorted import list can need a different layout.
function formatted(text: string, name: string, problems: Mut<string[]>, sort: boolean): string | undefined {
  try {
    const out = format(text);
    if (!sort) return out;
    const sorted = sortedImports(out);
    return sorted === out ? out : format(sorted);
  } catch (e) {
    if (e instanceof CompileError) problems.push(formatError(e, name, text));
    else problems.push(`fishc fmt: '${name}' was left as it was, because of a bug in the formatter (${(e instanceof Error ? e.message : "an internal error").split(":")[0]}); please report it`);
    return undefined;
  }
}

// Writes all of `bytes` to `fd` before returning, as the process may exit straight after and a
// pipe takes only part of a large write at once.
/** @throws {IoError} */
function writeAll(fd: i64, bytes: Ref<Buffer>) {
  const length = bytes.length as i64;
  let at: i64 = 0;
  while (at < length) {
    try {
      at += writeSync(fd, bytes, at, length - at);
    } catch (e) {
      if ((e as IoError).code !== "EAGAIN") throw e;
      Bun.sleepSync(1);
    }
  }
}

// Replaces `file` with `text`, keeping its permissions; a file the user can't write is left alone,
// as a plain write would refuse it. The new text goes to a temporary file created fresh under a
// random name, so it can't be a link planted to redirect the write, then renamed over the file, so
// a crash never leaves it half written. A file with several hard links is written in place
// instead, as a rename would cut it off from the others. Gives what went wrong, if anything.
// Given `to`, the new text goes there instead and `file` is removed: the temporary file is linked
// to `to`, which fails rather than replace a file already there, so `to` appears whole or not at
// all, and only then is `file` removed.
/** @throws {IoError} */
export function rewrite(file: string, text: string, original: Ref<Buffer>, to?: string): string | undefined {
  let temporary: string | undefined = undefined;
  try {
    accessSync(file, constants.W_OK);
    const stat = statSync(file);
    if (stat.nlink > 1 && to === undefined) return inPlace(file, Buffer.from(text), original, { dev: stat.dev, ino: stat.ino });
    // The name is cut short so a long one still leaves room for the suffix.
    const path = join(dirname(file), `.${basename(file).slice(0, 100)}.fmt-${randomBytes(6).toString("hex")}`);
    const fd = openSync(path, "wx", 0o600);
    temporary = path;
    try {
      writeAll(fd, Buffer.from(text));
      fchmodSync(fd, stat.mode & 0o7777);
    } finally {
      closeSync(fd);
    }
    if (to === undefined) {
      renameSync(path, file);
      temporary = undefined;
      return undefined;
    }
    linkSync(path, to);
    rmSync(path);
    temporary = undefined;
    try {
      unlinkSync(file);
    } catch (e) {
      return `'${shown(to)}' was written, but '${shown(file)}' couldn't be removed: ${reason(e as IoError)}`;
    }
    return undefined;
  } catch (e) {
    if (temporary !== undefined) rmSync(temporary, { force: true });
    return reason(e as IoError);
  }
}

// Writes `bytes` over `file` in place, never through a link swapped in since it was looked at;
// if the write fails partway, as when the disk is full, the original bytes are put back.
/** @throws {IoError} */
function inPlace(file: string, bytes: Ref<Buffer>, original: Ref<Buffer>, seen: { dev: u64; ino: u64 }): string | undefined {
  const changed = "it changed while it was being formatted";
  let fd: i64 = -1;
  try {
    fd = openSync(file, constants.O_WRONLY | constants.O_NOFOLLOW);
  } catch (e) {
    // A link put where the file was is refused rather than written through.
    if ((e as IoError).code === "ELOOP") return changed;
    throw e;
  }
  try {
    const now = fstatSync(fd);
    if (now.dev !== seen.dev || now.ino !== seen.ino) return changed;
    try {
      ftruncateSync(fd, 0);
      writeAll(fd, bytes);
      return undefined;
    } catch (e) {
      try {
        ftruncateSync(fd, 0);
        const length = original.length as i64;
        for (let at: i64 = 0; at < length; ) at += writeSync(fd, original, at, length - at, at);
        return `${reason(e as IoError)}; the original was written back`;
      } catch (_e) {
        return `${reason(e as IoError)}; the original couldn't be written back`;
      }
    }
  } finally {
    closeSync(fd);
  }
}

type Import = { start: i64; end: i64; module: string; text: string };
type Named = { name: string; alias: string; text: string };
type Moved = { module: string; text: string };

// `src`, formatted output with one statement to a line, with each run of imports ordered by module
// and the names in each import's braces by name, as TypeScript's organize imports orders them. A
// side-effect import, a blank line or any other statement ends a run, so it keeps its place. The
// comments on the lines directly above an import, and one after it on its line, move with it;
// those above a run's first import stay at the top. Where a comment straddles a place a run or a
// list of names would be cut, that run or list is left in its order.
/** @throws {CompileError} */
export function sortedImports(src: string): string {
  let ids: Ids = { last: 0 };
  const parsed = parseWithComments(src, ids);
  let items: (Import | undefined)[] = [];
  for (const s of parsed.program) items.push(sortable(s, src, parsed.comments));
  let out = "";
  let at: i64 = 0;
  let i: usize = 0;
  while (i < items.length) {
    const first: Ref<Import | undefined> = items[i];
    i++;
    if (first === undefined) continue;
    let run: Import[] = [first!.clone()];
    let cuts: i64[] = [];
    while (i < items.length) {
      const next: Ref<Import | undefined> = items[i];
      if (next === undefined) break;
      const cut = cutBetween(src, run[run.length - 1]!.end, next!.start, parsed.comments);
      if (cut < 0) break;
      cuts.push(cut);
      run.push(next!.clone());
      i++;
    }
    const last = run[run.length - 1]!.end;
    let ending = src.indexOf("\n", last);
    if (ending < 0) ending = src.length as i64;
    if (straddles(ending, parsed.comments)) continue;
    let moved: Moved[] = [];
    for (let k: usize = 0; k < run.length; k++) {
      const imp: Ref<Import> = run[k]!;
      const from = k === 0 ? imp.start : cuts[k - 1]! + 1;
      const to = k === run.length - 1 ? ending : cuts[k]!;
      moved.push({ module: imp.module, text: src.slice(from, imp.start) + imp.text + src.slice(imp.end, to) });
    }
    moved.sort((a, b) => moduleOrder(a.module, b.module));
    let texts: string[] = [];
    for (const m of moved) texts.push(m.text);
    out += src.slice(at, run[0]!.start) + texts.join("\n");
    at = ending;
  }
  return out + src.slice(at);
}

// The import `s` with the names in its braces sorted, or undefined when it isn't an import or is
// one only for its side effects.
function sortable(s: Ref<Stmt>, src: string, comments: Ref<Comment[]>): Import | undefined {
  if (s.kind !== "import") return undefined;
  if (s.default === undefined && s.namespace === undefined && s.named === undefined) return undefined;
  const start = s.start as i64;
  const end = s.end as i64;
  let text = src.slice(start, end);
  const named: Ref<Specifier[] | undefined> = s.named;
  if (named !== undefined && named.length > 1) {
    const from = named[0]!.start as i64;
    const to = named[named.length - 1]!.end as i64;
    let commented = false;
    for (const c of comments) if ((c.end as i64) > from && (c.start as i64) < to) commented = true;
    if (!commented) {
      let names: Named[] = [];
      for (const n of named) names.push({ name: n.name, alias: n.alias === undefined ? "" : n.alias!, text: src.slice(n.start as i64, n.end as i64) });
      names.sort((a, b) => nameOrder(a, b));
      let parts: string[] = [];
      for (const n of names) parts.push(n.text);
      text = src.slice(start, from) + parts.join(", ") + src.slice(to, end);
    }
  }
  return { start, end, module: s.module, text };
}

// Where the run may be cut between an import ending at `end` and the next starting at `start`:
// the end of the first's line, or -1 when they share a line, a blank line parts them, or a comment
// straddles that place.
function cutBetween(src: string, end: i64, start: i64, comments: Ref<Comment[]>): i64 {
  const gap = src.slice(end, start);
  const newline = gap.indexOf("\n");
  if (newline < 0 || /\n[ \t]*\n/.test(gap)) return -1;
  const cut = end + newline;
  return straddles(cut, comments) ? -1 : cut;
}

function straddles(at: i64, comments: Ref<Comment[]>): boolean {
  for (const c of comments) if ((c.start as i64) < at && at < (c.end as i64)) return true;
  return false;
}

// Packages and protocol names before relative paths, then by text.
function moduleOrder(a: string, b: string): i64 {
  const relativeA = a.startsWith(".");
  if (relativeA !== b.startsWith(".")) return relativeA ? 1 : -1;
  return textOrder(a, b);
}

function nameOrder(a: Ref<Named>, b: Ref<Named>): i64 {
  const order = textOrder(a.name, b.name);
  return order !== 0 ? order : textOrder(a.alias, b.alias);
}

// Ignoring case, then by code unit on a tie, so the order is total.
function textOrder(a: string, b: string): i64 {
  const lowerA = a.toLowerCase();
  const lowerB = b.toLowerCase();
  if (lowerA !== lowerB) return lowerA < lowerB ? -1 : 1;
  return a < b ? -1 : a > b ? 1 : 0;
}
