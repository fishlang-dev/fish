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
import { type Ids } from "./ids.fsh";
import { type Comment } from "./lexer.fsh";
import { MANIFEST } from "./manifest.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import {
  parseWithComments,
  type Span,
  type Specifier,
  type Stmt,
} from "./parser.fsh";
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
// change, at `width` columns; with `check`, writes nothing and lists them instead, and with `diff`
// prints the changes as a unified diff. Gives the exit code: 1 when a file isn't formatted under
// `check` or `diff` or couldn't be formatted, else 0. A file `skip` excludes is left as it is,
// named or found. Given `lines`, only the statements those lines touch are formatted.
/** @throws {IoError} */
export function formatPaths(
  paths: string[],
  check: boolean,
  skip: Excluded = { dir: "", globs: [] },
  width: i64 = 80,
  diff: boolean = false,
  sort = false,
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
        : formatted(text, shown(file), problems, width, sort, lines);
    code = reported(problems, code);
    if (out === undefined || out === text) continue;
    if (diff) {
      printed(unifiedDiff(text!, out!, shown(file)));
      code = 1;
      continue;
    }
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

// Formats standard input to standard output at `width` columns; with `check`, writes nothing and gives 1 when the
// input isn't formatted, and with `diff` also prints the changes as a unified diff.
/** @throws {IoError} */
export function formatStdin(
  check: boolean,
  width: i64 = 80,
  diff: boolean = false,
  sort = false,
  lines?: [i64, i64],
): i64 {
  let problems: string[] = [];
  const text = decoded(readFileSync(0), "<stdin>", problems);
  const out =
    text === undefined
      ? undefined
      : formatted(text, "<stdin>", problems, width, sort, lines);
  const code = reported(problems, 0);
  if (out === undefined) return code;
  if (diff) {
    if (out === text) return 0;
    printed(unifiedDiff(text!, out!, "<stdin>"));
    return 1;
  }
  if (check) return out === text ? 0 : 1;
  return printed(out!) ? 0 : 1;
}

// Writes `text` to standard output, false when the reader went away, as `| head` does; nothing
// more can be said to it.
/** @throws {IoError} */
export function printed(text: string): boolean {
  try {
    writeAll(1, Buffer.from(text));
  } catch (e) {
    if ((e as IoError).code === "EPIPE") return false;
    throw e;
  }
  return true;
}

// The lines of `text`, each with its "\n" but a last line that has none, so a newline missing at
// the end differs from one that is there.
function linesOf(text: string): string[] {
  let out: string[] = [];
  let at: usize = 0;
  while (at < text.length) {
    const end = text.indexOf("\n", at as i64);
    const next = end < 0 ? text.length : (end as usize) + 1;
    out.push(text.slice(at as i64, next as i64));
    at = next;
  }
  return out;
}

type Edit = { kind: string; text: string };

// The shortest edit from `a` to `b`, line by line, by Myers' algorithm: kind " " keeps a line,
// "-" removes one and "+" adds one.
// Each round's frontier is kept to walk the path back, so memory grows with the square of the
// changed lines; past `ROUNDS` rounds the lines between the common start and end are replaced
// whole instead, a longer diff but as good a patch.
// ponytail: Myers' linear-space variant if minimal diffs of thousands of changed lines matter.
function edits(a: Ref<string[]>, b: Ref<string[]>): Edit[] {
  const n = a.length as i64;
  const m = b.length as i64;
  const off = n + m + 1;
  let v: i64[] = [];
  for (let i: i64 = 0; i < 2 * off + 1; i++) v.push(0);
  let trace: i64[][] = [];
  let done = false;
  for (let d: i64 = 0; d <= n + m && !done; d++) {
    if (d > ROUNDS) return replaced(a, b);
    trace.push(v.slice(off - d, off + d + 1));
    for (let k = -d; k <= d; k += 2) {
      const down =
        k === -d ||
        (k !== d && v[(off + k - 1) as usize]! < v[(off + k + 1) as usize]!);
      let x = down
        ? v[(off + k + 1) as usize]!
        : v[(off + k - 1) as usize]! + 1;
      let y = x - k;
      while (x < n && y < m && a[x as usize]! === b[y as usize]!) {
        x++;
        y++;
      }
      v[(off + k) as usize] = x;
      if (x >= n && y >= m) {
        done = true;
        break;
      }
    }
  }
  let out: Edit[] = [];
  let x = n;
  let y = m;
  for (let d = (trace.length as i64) - 1; d > 0; d--) {
    const before = trace.pop()!;
    const k = x - y;
    const from =
      k === -d ||
      (k !== d && before[(k - 1 + d) as usize]! < before[(k + 1 + d) as usize]!)
        ? k + 1
        : k - 1;
    const fromX = before[(from + d) as usize]!;
    while (x > fromX && x - k > fromX - from) {
      x--;
      y--;
      out.push({ kind: " ", text: a[x as usize]! });
    }
    if (x === fromX) {
      y--;
      out.push({ kind: "+", text: b[y as usize]! });
    } else {
      x--;
      out.push({ kind: "-", text: a[x as usize]! });
    }
  }
  while (x > 0) {
    x--;
    out.push({ kind: " ", text: a[x as usize]! });
  }
  out.reverse();
  return out;
}

const ROUNDS: i64 = 2000;

// The lines `a` and `b` share at their start and end kept, and those between removed and added.
function replaced(a: Ref<string[]>, b: Ref<string[]>): Edit[] {
  let head: usize = 0;
  while (head < a.length && head < b.length && a[head]! === b[head]!) head++;
  let tail: usize = 0;
  while (
    tail < a.length - head &&
    tail < b.length - head &&
    a[a.length - 1 - tail]! === b[b.length - 1 - tail]!
  )
    tail++;
  let out: Edit[] = [];
  for (let i: usize = 0; i < head; i++) out.push({ kind: " ", text: a[i]! });
  for (let i = head; i < a.length - tail; i++)
    out.push({ kind: "-", text: a[i]! });
  for (let i = head; i < b.length - tail; i++)
    out.push({ kind: "+", text: b[i]! });
  for (let i = a.length - tail; i < a.length; i++)
    out.push({ kind: " ", text: a[i]! });
  return out;
}

// A hunk header's range of `count` lines from line `first`; an empty range names the line before.
function range(first: usize, count: usize): string {
  const start = count === 0 ? first - 1 : first;
  return count === 1 ? `${start}` : `${start},${count}`;
}

// The changes from `before` to `after` as a unified diff of `name`, or of its move to `to`, with
// three lines of context, its names prefixed as git prefixes them so `git apply` and `patch -p1`
// take it; empty when nothing changed.
export function unifiedDiff(
  before: string,
  after: string,
  name: string,
  to: string = name,
): string {
  const all = edits(linesOf(before), linesOf(after));
  // Each edit's line in `before` and in `after`, counted from 1.
  let atA: usize[] = [];
  let atB: usize[] = [];
  let lineA: usize = 1;
  let lineB: usize = 1;
  for (const e of all) {
    atA.push(lineA);
    atB.push(lineB);
    if (e.kind !== "+") lineA++;
    if (e.kind !== "-") lineB++;
  }
  let out = "";
  let i: usize = 0;
  while (i < all.length) {
    if (all[i]!.kind === " ") {
      i++;
      continue;
    }
    // A hunk runs on while the next change is within six unchanged lines, so contexts would meet.
    const start = i > 3 ? i - 3 : 0;
    let last = i;
    let j = i;
    while (j < all.length && j - last <= 7) {
      if (all[j]!.kind !== " ") last = j;
      j++;
    }
    const end = last + 4 < all.length ? last + 4 : all.length;
    let countA: usize = 0;
    let countB: usize = 0;
    let body = "";
    for (let h = start; h < end; h++) {
      const e = all[h]!.clone();
      if (e.kind !== "+") countA++;
      if (e.kind !== "-") countB++;
      body += e.kind + e.text;
      if (!e.text.endsWith("\n")) body += "\n\\ No newline at end of file\n";
    }
    if (out === "") out = `--- a/${name}\n+++ b/${to}\n`;
    out += `@@ -${range(atA[start]!, countA)} +${range(atB[start]!, countB)} @@\n${body}`;
    i = end;
  }
  return out;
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

// `text` formatted at `width` columns, with its imports sorted when `sort` says so, which formats it
// again because a sorted import list can need a different layout. Given `lines`, only the
// statements they touch are formatted.
function formatted(
  text: string,
  name: string,
  problems: Mut<string[]>,
  width: i64,
  sort: boolean,
  lines?: [i64, i64],
): string | undefined {
  try {
    // A range is formatted alone: sorting would move imports outside it.
    if (lines !== undefined)
      return formatRange(text, lines[0], lines[1], width);
    const out = format(text, width);
    if (!sort) return out;
    const sorted = sortedImports(out);
    return sorted === out ? out : format(sorted, width);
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
export function formatRange(
  src: string,
  first: i64,
  last: i64,
  width: i64 = 80,
): string {
  const whole = format(src, width);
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
      const cut = cutBetween(
        src,
        run[run.length - 1]!.end,
        next!.start,
        parsed.comments,
      );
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
      moved.push({
        module: imp.module,
        text: src.slice(from, imp.start) + imp.text + src.slice(imp.end, to),
      });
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
function sortable(
  s: Ref<Stmt>,
  src: string,
  comments: Ref<Comment[]>,
): Import | undefined {
  if (s.kind !== "import") return undefined;
  if (
    s.default === undefined &&
    s.namespace === undefined &&
    s.named === undefined
  )
    return undefined;
  const start = s.start as i64;
  const end = s.end as i64;
  let text = src.slice(start, end);
  const named: Ref<Specifier[] | undefined> = s.named;
  if (named !== undefined && named.length > 1) {
    const from = named[0]!.start as i64;
    const to = named[named.length - 1]!.end as i64;
    let commented = false;
    for (const c of comments)
      if ((c.end as i64) > from && (c.start as i64) < to) commented = true;
    if (!commented) {
      let names: Named[] = [];
      for (const n of named)
        names.push({
          name: n.name,
          alias: n.alias === undefined ? "" : n.alias!,
          text: src.slice(n.start as i64, n.end as i64),
        });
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
function cutBetween(
  src: string,
  end: i64,
  start: i64,
  comments: Ref<Comment[]>,
): i64 {
  const gap = src.slice(end, start);
  const newline = gap.indexOf("\n");
  if (newline < 0 || /\n[ \t]*\n/.test(gap)) return -1;
  const cut = end + newline;
  return straddles(cut, comments) ? -1 : cut;
}

function straddles(at: i64, comments: Ref<Comment[]>): boolean {
  for (const c of comments)
    if ((c.start as i64) < at && at < (c.end as i64)) return true;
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
