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
import { isDoc } from "./docs.fsh";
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
import { unifiedDiff as formatUnifiedDiff } from "./std/modules/diff.fsh";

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
  return collectFiles(dir, problems, top, skip, false);
}

function isMarkdownPath(path: string): boolean {
  const lower = path.toLowerCase();
  return lower.endsWith(".md") || lower.endsWith(".markdown");
}

function collectFiles(
  dir: string,
  problems: Mut<string[]>,
  top: boolean,
  skip: Excluded,
  markdown: boolean,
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
      for (const f of collectFiles(
        path,
        problems,
        false,
        skip.clone(),
        markdown,
      ))
        found.push(f);
    } else if (
      entry.isFile() &&
      (entry.name.endsWith(".fsh") || (markdown && isMarkdownPath(entry.name)))
    )
      found.push(path);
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
      for (const f of collectFiles(path, problems, true, skip.clone(), true))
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

// The changes from `before` to `after` as a unified diff of `name`, or of its move to `to`, with
// three lines of context, its names prefixed as git prefixes them so `git apply` and `patch -p1`
// take it; empty when nothing changed.
export function unifiedDiff(
  before: string,
  after: string,
  name: string,
  to: string = name,
): string {
  return formatUnifiedDiff(before, after, {
    fromLabel: `a/${name}`,
    toLabel: `b/${to}`,
  });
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
// statements they touch are formatted. Markdown files format their runnable fenced Fish blocks.
function formatted(
  text: string,
  name: string,
  problems: Mut<string[]>,
  width: i64,
  sort: boolean,
  lines?: [i64, i64],
): string | undefined {
  try {
    if (isMarkdownPath(name)) return formatMarkdown(text, width, sort, lines);
    // A range is formatted alone: sorting would move imports outside it.
    if (lines !== undefined)
      return formatRange(text, lines[0], lines[1], width);
    const out = format(text, width);
    const sorted = sort ? sortedImports(out) : out;
    const laid = sorted === out ? out : format(sorted, width);
    return formatDocComments(laid, width, sort);
  } catch (e) {
    if (e instanceof CompileError) problems.push(formatError(e, name, text));
    else
      problems.push(
        `fishc fmt: '${name}' was left as it was, because of a bug in the formatter (${(e instanceof Error ? e.message : "an internal error").split(":")[0]}); please report it`,
      );
    return undefined;
  }
}

type LineSlice = { text: string; eol: string };
type OpenFence = { indent: string; ch: string; len: usize; info: string };
type DocLineParts = {
  star: string;
  content: string;
  isCloseOnly: boolean;
};

const SKIP_FENCE_TAGS = new Set([
  "no_run",
  "norun",
  "ignore",
  "compile_fail",
  "no_fmt",
  "nofmt",
]);

function splitLines(src: string): LineSlice[] {
  let out: LineSlice[] = [];
  let start: i64 = 0;
  const n = src.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    if (src.charAt(i) === "\n") {
      if (i > start && src.charAt(i - 1) === "\r") {
        out.push({ text: src.slice(start, i - 1), eol: "\r\n" });
      } else {
        out.push({ text: src.slice(start, i), eol: "\n" });
      }
      start = i + 1;
    }
  }
  if (start < n) {
    out.push({ text: src.slice(start), eol: "" });
  }
  return out;
}

function parseOpenFence(line: string): OpenFence | undefined {
  const m = /^([ \t]*)(`{3,}|~{3,})(.*)$/.exec(line);
  if (m === null) return undefined;
  const indent = m[1]!;
  const marks = m[2]!;
  const info = m[3]!.trim();
  const ch = marks.charAt(0);
  if (ch === "`" && info.includes("`")) return undefined;
  return { indent, ch, len: marks.length as usize, info };
}

function isCloseFence(line: string, ch: string, len: usize): boolean {
  const trimmed = line.trim();
  if (trimmed.length < len) return false;
  for (let i: usize = 0; i < trimmed.length; i++) {
    if (trimmed.charAt(i as i64) !== ch) return false;
  }
  return true;
}

function isFormattableFishFence(info: string): boolean {
  if (info === "") return false;
  const tokens = info.toLowerCase().split(/[\s,]+/);
  const lang = tokens[0]!;
  if (lang !== "fish" && lang !== "fsh") return false;
  for (let i: usize = 1; i < tokens.length; i++) {
    if (SKIP_FENCE_TAGS.has(tokens[i]!)) return false;
  }
  return true;
}

function stripIndent(line: string, indent: string): string {
  if (indent === "") return line;
  if (line.startsWith(indent)) return line.slice(indent.length as i64);
  if (line.trim() === "") return "";
  return line;
}

function formatFishSnippet(
  code: string,
  width: i64,
  sort: boolean,
): string | undefined {
  if (code.trim() === "") return undefined;
  try {
    const out = format(code, width);
    if (!sort) return out;
    const sorted = sortedImports(out);
    return sorted === out ? out : format(sorted, width);
  } catch (_e) {
    return undefined;
  }
}

// Formats runnable fenced Fish examples (`fish` or `fsh`) in Markdown `src`, leaving surrounding
// prose, non-Fish blocks, skipped blocks (`no_run`, `ignore`, `compile_fail`, `no_fmt`), and
// unparseable snippets byte-for-byte untouched.
export function formatMarkdown(
  src: string,
  width: i64 = 80,
  sort = false,
  lines?: [i64, i64],
): string {
  const rawLines = splitLines(src);
  let out: string[] = [];
  let i: usize = 0;
  while (i < rawLines.length) {
    const open = parseOpenFence(rawLines[i]!.text);
    if (open === undefined) {
      out.push(rawLines[i]!.text + rawLines[i]!.eol);
      i++;
      continue;
    }
    let closeIdx: i64 = -1;
    for (let j: usize = i + 1; j < rawLines.length; j++) {
      if (isCloseFence(rawLines[j]!.text, open!.ch, open!.len)) {
        closeIdx = j as i64;
        break;
      }
    }
    if (closeIdx < 0) {
      for (let k: usize = i; k < rawLines.length; k++) {
        out.push(rawLines[k]!.text + rawLines[k]!.eol);
      }
      break;
    }
    const inRange =
      lines === undefined ||
      (closeIdx + 1 >= lines[0] && ((i + 1) as i64) <= lines[1]);
    const shouldFormat =
      inRange &&
      isFormattableFishFence(open!.info) &&
      (closeIdx as usize) > i + 1;
    if (!shouldFormat) {
      for (let k: usize = i; k <= (closeIdx as usize); k++) {
        out.push(rawLines[k]!.text + rawLines[k]!.eol);
      }
      i = (closeIdx + 1) as usize;
      continue;
    }
    let body: string[] = [];
    for (let k: usize = i + 1; k < (closeIdx as usize); k++) {
      body.push(stripIndent(rawLines[k]!.text, open!.indent));
    }
    const formattedCode = formatFishSnippet(
      body.join("\n") + "\n",
      width,
      sort,
    );
    if (formattedCode === undefined) {
      for (let k: usize = i; k <= (closeIdx as usize); k++) {
        out.push(rawLines[k]!.text + rawLines[k]!.eol);
      }
    } else {
      out.push(rawLines[i]!.text + rawLines[i]!.eol);
      const eol = rawLines[i]!.eol === "\r\n" ? "\r\n" : "\n";
      const trimmed = formattedCode!.endsWith("\n")
        ? formattedCode!.slice(0, (formattedCode!.length as i64) - 1)
        : formattedCode!;
      for (const l of trimmed.split("\n")) {
        out.push((l === "" ? "" : open!.indent + l) + eol);
      }
      out.push(
        rawLines[closeIdx as usize]!.text + rawLines[closeIdx as usize]!.eol,
      );
    }
    i = (closeIdx + 1) as usize;
  }
  return out.join("");
}

function docLineParts(
  line: string,
  isFirst: boolean,
  isLast: boolean,
): DocLineParts {
  if (isFirst) {
    const m = /^\/\*\*[ \t]?/.exec(line);
    const prefixLen: usize = m === null ? 0 : (m[0]!.length as usize);
    let content = line.slice(prefixLen as i64);
    if (isLast) content = content.replace(/\*\/[ \t]*$/, "");
    return { star: "", content, isCloseOnly: false };
  }
  if (isLast && /^[ \t]*\*\/[ \t]*$/.test(line)) {
    return { star: "", content: "", isCloseOnly: true };
  }
  const m = /^([ \t]*\*)([ \t]?)/.exec(line);
  if (m !== null) {
    const star = m[1]!;
    const prefixLen = m[0]!.length as usize;
    let content = line.slice(prefixLen as i64);
    if (isLast) content = content.replace(/\*\/[ \t]*$/, "");
    return { star, content, isCloseOnly: false };
  }
  let content = line;
  if (isLast) content = content.replace(/\*\/[ \t]*$/, "");
  return { star: "", content, isCloseOnly: false };
}

function formatOneDocComment(
  commentText: string,
  width: i64,
  sort: boolean,
): string {
  if (!commentText.includes("\n")) return commentText;
  const rawLines = splitLines(commentText);
  let out: string[] = [];
  let i: usize = 0;
  while (i < rawLines.length) {
    const parts = docLineParts(
      rawLines[i]!.text,
      i === 0,
      i === rawLines.length - 1,
    );
    if (parts.isCloseOnly) {
      out.push(rawLines[i]!.text + rawLines[i]!.eol);
      i++;
      continue;
    }
    const open = parseOpenFence(parts.content);
    if (open === undefined) {
      out.push(rawLines[i]!.text + rawLines[i]!.eol);
      i++;
      continue;
    }
    let closeIdx: i64 = -1;
    for (let j: usize = i + 1; j < rawLines.length; j++) {
      const p = docLineParts(
        rawLines[j]!.text,
        false,
        j === rawLines.length - 1,
      );
      if (p.isCloseOnly) continue;
      if (isCloseFence(p.content, open!.ch, open!.len)) {
        closeIdx = j as i64;
        break;
      }
    }
    if (closeIdx < 0) {
      for (let k: usize = i; k < rawLines.length; k++) {
        out.push(rawLines[k]!.text + rawLines[k]!.eol);
      }
      break;
    }
    const shouldFormat =
      isFormattableFishFence(open!.info) && (closeIdx as usize) > i + 1;
    if (!shouldFormat) {
      for (let k: usize = i; k <= (closeIdx as usize); k++) {
        out.push(rawLines[k]!.text + rawLines[k]!.eol);
      }
      i = (closeIdx + 1) as usize;
      continue;
    }
    let body: string[] = [];
    let star = parts.star;
    for (let k: usize = i + 1; k < (closeIdx as usize); k++) {
      const p = docLineParts(rawLines[k]!.text, false, false);
      if (star === "" && p.star !== "") star = p.star;
      body.push(stripIndent(p.content, open!.indent));
    }
    const formattedCode = formatFishSnippet(
      body.join("\n") + "\n",
      width,
      sort,
    );
    if (formattedCode === undefined || formattedCode!.includes("*/")) {
      for (let k: usize = i; k <= (closeIdx as usize); k++) {
        out.push(rawLines[k]!.text + rawLines[k]!.eol);
      }
    } else {
      out.push(rawLines[i]!.text + rawLines[i]!.eol);
      const eol = rawLines[i]!.eol === "\r\n" ? "\r\n" : "\n";
      const trimmed = formattedCode!.endsWith("\n")
        ? formattedCode!.slice(0, (formattedCode!.length as i64) - 1)
        : formattedCode!;
      for (const l of trimmed.split("\n")) {
        if (l === "") {
          out.push(star + eol);
        } else {
          const lead = star === "" ? open!.indent : star + " " + open!.indent;
          out.push(lead + l + eol);
        }
      }
      out.push(
        rawLines[closeIdx as usize]!.text + rawLines[closeIdx as usize]!.eol,
      );
    }
    i = (closeIdx + 1) as usize;
  }
  return out.join("");
}

// Formats runnable fenced Fish examples inside `/** ... */` doc comments in Fish source `src`,
// preserving each line's leading `*` prefix and leaving prose, non-Fish blocks, skipped blocks,
// and unparseable snippets untouched.
/** @throws {CompileError} */
export function formatDocComments(
  src: string,
  width: i64 = 80,
  sort = false,
): string {
  let ids: Ids = { last: 0 };
  const parsed = parseWithComments(src, ids);
  let out = "";
  let at: usize = 0;
  let changed = false;
  for (const c of parsed.comments) {
    if (!isDoc(c)) continue;
    const next = formatOneDocComment(c.text, width, sort);
    if (next !== c.text) {
      out += src.slice(at as i64, c.start as i64) + next;
      at = c.end;
      changed = true;
    }
  }
  if (!changed) return src;
  return out + src.slice(at as i64);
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
