// `fishc fmt`: Fish files formatted in place, checked for CI, or piped through.

import { randomBytes } from "std:crypto";
import {
  accessSync,
  closeSync,
  constants,
  type Dirent,
  fchmodSync,
  fstatSync,
  ftruncateSync,
  linkSync,
  lstatSync,
  openSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeSync,
} from "std:fs";
import { basename, dirname, join, relative, resolve, sep } from "std:path";
import { CompileError, formatError } from "./diag.fsh";
import { MANIFEST } from "./manifest.fsh";
import { forEachChild, type AnyNode, type Ids } from "./nodes.fsh";
import { parseWithComments, type Span } from "./parser.fsh";
import { assertSameProgram, format, programShape } from "./printer.fsh";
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
export function fishFiles(
  dir: string,
  problems: Mut<string[]>,
  top = true,
  skip: Excluded = { dir: "", globs: [] },
): string[] {
  let entries: Dirent[] = [];
  try {
    if (
      !top &&
      lstatSync(join(dir, MANIFEST), { throwIfNoEntry: false }) !== undefined
    )
      return [];
    entries = readdirSync(dir, { withFileTypes: true });
  } catch (e) {
    problems.push(
      `fishc fmt: can't read '${shown(dir)}': ${reason(e as IoError)}`,
    );
    return [];
  }
  entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  let found: string[] = [];
  for (const entry of entries) {
    const path = join(dir, entry.name);
    if (excluded(skip, path)) continue;
    if (
      entry.isDirectory() &&
      !SKIPPED.has(entry.name) &&
      !entry.name.startsWith(".")
    ) {
      for (const f of fishFiles(path, problems, false, skip.clone()))
        found.push(f);
    } else if (entry.isFile() && entry.name.endsWith(".fsh")) found.push(path);
  }
  return found;
}

// Formats the files `paths` name, a directory standing for its `.fsh` files, rewriting those that
// change; with `check`, writes nothing and lists them instead. Gives the exit code: 1 when a file
// isn't formatted under `check` or couldn't be formatted, else 0. A file `skip` excludes is left as
// it is, named or found.
/** @throws {IoError} */
export function formatPaths(
  paths: string[],
  check: boolean,
  skip: Excluded = { dir: "", globs: [] },
  lines?: [i64, i64],
): i64 {
  let code = 0;
  let problems: string[] = [];
  let files: string[] = [];
  for (const path of paths) {
    if (lstatSync(path, { throwIfNoEntry: false }) === undefined)
      problems.push(`fishc fmt: can't find '${path}'`);
    else if (excluded(skip, path)) continue;
    else if (
      statSync(path, { throwIfNoEntry: false })?.isDirectory() === true
    ) {
      for (const f of fishFiles(path, problems, true, skip.clone()))
        files.push(f);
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
      code = reported(
        [`fishc fmt: can't read '${shown(file)}': ${reason(e as IoError)}`],
        code,
      );
      continue;
    }
    if (seen.has(real)) continue;
    seen.add(real);
    const text = decoded(bytes, shown(file), problems);
    const out =
      text === undefined
        ? undefined
        : formatted(text, shown(file), problems, lines);
    code = reported(problems, code);
    if (out === undefined || out === text) continue;
    if (check) {
      console.log(shown(file));
      code = 1;
      continue;
    }
    const error = rewrite(real, out, bytes);
    if (error !== undefined)
      code = reported(
        [`fishc fmt: can't write '${shown(file)}': ${error}`],
        code,
      );
  }
  return code;
}

// Formats standard input to standard output; with `check`, writes nothing and gives 1 when the
// input isn't formatted.
/** @throws {IoError} */
export function formatStdin(check: boolean, lines?: [i64, i64]): i64 {
  let problems: string[] = [];
  const text = decoded(readFileSync(0), "<stdin>", problems);
  const out =
    text === undefined
      ? undefined
      : formatted(text, "<stdin>", problems, lines);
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
function decoded(
  bytes: Ref<Uint8Array>,
  name: string,
  problems: Mut<string[]>,
): string | undefined {
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch (_e) {
    problems.push(
      `fishc fmt: '${name}' isn't valid UTF-8, so it's left as it was`,
    );
    return undefined;
  }
}

function formatted(
  text: string,
  name: string,
  problems: Mut<string[]>,
  lines?: [i64, i64],
): string | undefined {
  try {
    return lines === undefined
      ? format(text)
      : formatRange(text, lines[0], lines[1]);
  } catch (e) {
    if (e instanceof CompileError) problems.push(formatError(e, name, text));
    else
      problems.push(
        `fishc fmt: '${name}' was left as it was, because of a bug in the formatter (${(e instanceof Error ? e.message : "an internal error").split(":")[0]}); please report it`,
      );
    return undefined;
  }
}

// A statement met walking a program, with the lists of statements below it. Statements are
// numbered in the order they are met, which formatting keeps, as it keeps the tree; empty
// statements, which it drops from lists, aren't counted.
type Placed = { start: usize; end: usize; order: usize; inner: Placed[][] };

// Adds the lists of statements `n` holds, outermost first, to `into`, and each statement's span to
// `spans` at its number.
function gather(n: AnyNode, into: Mut<Placed[][]>, spans: Mut<Span[]>): void {
  if (n.of !== "stmts") {
    forEachChild(n, (c) => gather(c, into, spans));
    return;
  }
  let list: Placed[] = [];
  for (const s of n.node) {
    if (s.kind === "empty") continue;
    let entry: Placed = {
      start: s.start,
      end: s.end,
      order: spans.length,
      inner: [],
    };
    spans.push({ start: s.start, end: s.end });
    gather({ of: "stmt", node: s }, entry.inner, spans);
    list.push(entry);
  }
  into.push(list);
}

// The line, from 1, holding `offset`, given where each line starts.
function lineOf(starts: Ref<usize[]>, offset: usize): i64 {
  let low: usize = 0;
  let high = starts.length;
  while (high - low > 1) {
    const mid = low + (high - low) / 2;
    if (starts[mid]! <= offset) low = mid;
    else high = mid;
  }
  return (low + 1) as i64;
}

// The numbers of the first and last statements to format: those of one list that lines `first` to
// `last` touch. When they touch one statement without covering it, the statements below it they
// touch are taken instead, if those lie in one list, so a selection inside a function formats just
// what it selects.
function chosen(
  lists: Ref<Placed[][]>,
  starts: Ref<usize[]>,
  first: i64,
  last: i64,
): [usize, usize] | undefined {
  let at: i64 = -1;
  let from: usize = 0;
  let to: usize = 0;
  for (let l: usize = 0; l < lists.length; l++) {
    const list: Ref<Placed[]> = lists[l]!;
    for (let i: usize = 0; i < list.length; i++) {
      const p: Ref<Placed> = list[i]!;
      if (lineOf(starts, p.end - 1) < first || lineOf(starts, p.start) > last)
        continue;
      if (at !== -1 && at !== (l as i64)) return undefined;
      if (at === -1) {
        at = l as i64;
        from = i;
      }
      to = i;
    }
  }
  if (at === -1) return undefined;
  const list: Ref<Placed[]> = lists[at as usize]!;
  const one: Ref<Placed> = list[from]!;
  if (
    from === to &&
    (lineOf(starts, one.start) < first || lineOf(starts, one.end - 1) > last)
  ) {
    const inner = chosen(one.inner, starts, first, last);
    if (inner !== undefined) return inner;
  }
  return [one.order, list[to]!.order];
}

// Where the line holding `offset` starts.
function lineStart(text: string, offset: usize): usize {
  if (offset === 0) return 0;
  return (text.lastIndexOf("\n", (offset - 1) as i64) + 1) as usize;
}

// Where a statement ending at `end` ends with its `;`, which its span leaves out.
function past(text: string, end: usize): usize {
  let at = end as i64;
  while (text.charAt(at) === " " || text.charAt(at) === "\t") at++;
  return text.charAt(at) === ";" ? ((at + 1) as usize) : end;
}

// `src` with the statements lines `first` to `last` (from 1) touch formatted, as formatting the
// whole file would format them, and every other byte left as it was. Lines touching no statement
// leave `src` as it is.
/** @throws {CompileError | Error} */
export function formatRange(src: string, first: i64, last: i64): string {
  const whole = format(src);
  let ids: Ids = { last: 0 };
  const before = parseWithComments(src, ids);
  const after = parseWithComments(whole, ids);
  let lists: Placed[][] = [];
  let spans: Span[] = [];
  gather({ of: "stmts", node: before.program }, lists, spans);
  let unused: Placed[][] = [];
  let laid: Span[] = [];
  gather({ of: "stmts", node: after.program }, unused, laid);
  if (spans.length !== laid.length)
    throw new Error(
      "the formatter's output holds a different number of statements",
    );
  let starts: usize[] = [0];
  for (let i = src.indexOf("\n"); i >= 0; i = src.indexOf("\n", i + 1))
    starts.push((i + 1) as usize);
  const pick = chosen(lists, starts, first, last);
  if (pick === undefined) return src;
  let a = spans[pick[0]]!.start;
  let fa = laid[pick[0]]!.start;
  const b = past(src, spans[pick[1]]!.end);
  const fb = past(whole, laid[pick[1]]!.end);
  // A statement starting its line is replaced from the line's start, so its indentation is the
  // formatter's too.
  const own = lineStart(src, a);
  const laidOwn = lineStart(whole, fa);
  if (
    src.slice(own as i64, a as i64).trim() === "" &&
    whole.slice(laidOwn as i64, fa as i64).trim() === ""
  ) {
    a = own;
    fa = laidOwn;
  }
  let text = whole.slice(fa as i64, fb as i64);
  if (src.includes("\r\n")) text = text.replace(/\n/g, "\r\n");
  const out = src.slice(0, a as i64) + text + src.slice(b as i64);
  // What was formatted must still mean what it did, with every comment kept once.
  const again = parseWithComments(out, ids);
  assertSameProgram(programShape(before.program), again.program);
  let had: string[] = [];
  for (const c of before.comments) had.push(c.text);
  let has: string[] = [];
  for (const c of again.comments) has.push(c.text);
  if (had.join("\n") !== has.join("\n"))
    throw new Error("formatting the range moved a comment across its edge");
  return out;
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
export function rewrite(
  file: string,
  text: string,
  original: Ref<Buffer>,
  to?: string,
): string | undefined {
  let temporary: string | undefined = undefined;
  try {
    accessSync(file, constants.W_OK);
    const stat = statSync(file);
    if (stat.nlink > 1 && to === undefined)
      return inPlace(file, Buffer.from(text), original, {
        dev: stat.dev,
        ino: stat.ino,
      });
    // The name is cut short so a long one still leaves room for the suffix.
    const path = join(
      dirname(file),
      `.${basename(file).slice(0, 100)}.fmt-${randomBytes(6).toString("hex")}`,
    );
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
function inPlace(
  file: string,
  bytes: Ref<Buffer>,
  original: Ref<Buffer>,
  seen: { dev: u64; ino: u64 },
): string | undefined {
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
        for (let at: i64 = 0; at < length;)
          at += writeSync(fd, original, at, length - at, at);
        return `${reason(e as IoError)}; the original was written back`;
      } catch (_e) {
        return `${reason(e as IoError)}; the original couldn't be written back`;
      }
    }
  } finally {
    closeSync(fd);
  }
}
