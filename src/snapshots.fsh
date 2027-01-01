// The snapshots `fishc test` keeps for `expect(value).toMatchSnapshot()`, in a file beside each test
// file as Jest keeps them, `__snapshots__/<file>.snap`: each entry `exports[`<test> <n>`] = `<value>`;`,
// the test's n-th snapshot. Only the runner reads and writes these files; a test reads its stored
// values from a directory of its own and leaves what it received there, so tests running at once
// never race on a file.
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { basename, dirname, join, relative } from "std:path";
import { formatDocComments, rewrite } from "./fmt.fsh";
import { inlineSourceHash } from "./matchers.fsh";
import { format } from "./printer.fsh";
import type { Test } from "./tests.fsh";

const HEADER = "// Fish Snapshot v1\n";

// What saving a run's snapshots did: entries added, entries changed and entries dropped.
export type Saved = { written: usize; updated: usize; removed: usize };

// One inline snapshot edit recorded by a test process for a `toMatchInlineSnapshot(...)` call.
export type InlineEdit = {
  file: string;
  start: usize;
  end: usize;
  hash: string;
  received: string;
  update: boolean;
};

export function snapshotPath(testFile: string): string {
  return join(dirname(testFile), "__snapshots__", `${basename(testFile)}.snap`);
}

// A template literal's text for `text`, with what would end it or start a substitution escaped.
function quoted(text: string): string {
  let out = "`";
  for (let i: i64 = 0; i < (text.length as i64); i++) {
    const c = text.charAt(i);
    if (c === "`" || c === "\\" || (c === "$" && text.charAt(i + 1) === "{"))
      out += "\\";
    out += c;
  }
  return out + "`";
}

// The text of the template literal starting at `at`, and where it ends, past its closing backtick;
// undefined when none starts there or it isn't closed.
function unquoted(text: string, at: i64): [string, i64] | undefined {
  if (text.charAt(at) !== "`") return undefined;
  let out = "";
  let i = at + 1;
  while (i < (text.length as i64)) {
    const c = text.charAt(i);
    if (c === "`") return [out, i + 1];
    if (c === "\\" && i + 1 < (text.length as i64)) {
      out += text.charAt(i + 1);
      i += 2;
    } else {
      out += c;
      i++;
    }
  }
  return undefined;
}

// A value of several lines starts and ends on a line of its own, as Jest writes it.
function framed(value: string): string {
  return value.includes("\n") ? `\n${value}\n` : value;
}

function unframed(value: string): string {
  return value.length > 2 && value.startsWith("\n") && value.endsWith("\n")
    ? value.slice(1, -1)
    : value;
}

// A snapshot file's entries by key. Text that isn't an entry is passed over.
export function parseSnapshots(text: string): Map<string, string> {
  let out = new Map<string, string>();
  let at: i64 = 0;
  while (true) {
    const start = text.indexOf("exports[`", at);
    if (start < 0) return out;
    const key = unquoted(text, start + 8);
    if (key === undefined) return out;
    const eq = "] = ";
    if (text.slice(key[1], key[1] + (eq.length as i64)) !== eq) {
      at = key[1];
      continue;
    }
    const value = unquoted(text, key[1] + (eq.length as i64));
    if (value === undefined) return out;
    out.set(key[0], unframed(value[0]));
    at = value[1];
  }
}

// The key's test name and number: `<name> <n>`.
function keyParts(key: string): [string, i64] {
  const space = key.lastIndexOf(" ");
  const n =
    space < 0 || !/^[0-9]+$/.test(key.slice(space + 1))
      ? null
      : parseInt(key.slice(space + 1));
  return n === null ? [key, 0] : [key.slice(0, space), n];
}

// Entries in order of their test's name, then their number.
function byKey(a: string, b: string): i64 {
  const [an, ai] = keyParts(a);
  const [bn, bi] = keyParts(b);
  if (an !== bn) return an < bn ? -1 : 1;
  return ai - bi;
}

export function printSnapshots(entries: Ref<Map<string, string>>): string {
  let keys = [...entries.keys()];
  keys.sort(byKey);
  return (
    HEADER +
    keys
      .map(
        (k) =>
          `\nexports[${quoted(k)}] = ${quoted(framed(entries.get(k)!))};\n`,
      )
      .join("")
  );
}

// The number of `test`'s snapshot `key` is, or undefined when the key is another test's.
function numberIn(key: string, test: string): i64 | undefined {
  const [name, n] = keyParts(key);
  return name === test && n > 0 ? n : undefined;
}

/** @throws {IoError} */
function stored(testFile: string): Map<string, string> {
  const path = snapshotPath(testFile);
  return existsSync(path)
    ? parseSnapshots(readFileSync(path, "utf8"))
    : new Map<string, string>();
}

// Gives each of `tests` an empty directory under `root`, named by its index, holding `<n>.snap` for
// each value its file stores for it.
// ponytail: each test reads its file's snapshots again; group tests by file if a file holds many.
/** @throws {IoError} */
export function stageSnapshots(root: string, tests: Ref<Test[]>): void {
  for (const t of tests) {
    const dir = join(root, String(t.index));
    rmSync(dir, { recursive: true, force: true });
    mkdirSync(dir, { recursive: true });
    for (const [key, value] of stored(t.module.path)) {
      const n = numberIn(key, t.name);
      if (n !== undefined) writeFileSync(join(dir, `${n}.snap`), value);
    }
  }
}

// The values a test left in its directory, by number.
/** @throws {IoError} */
function received(dir: string): Map<i64, string> {
  let out = new Map<i64, string>();
  for (const name of readdirSync(dir)) {
    const m = /^([0-9]+)\.received$/.exec(name);
    if (m !== null)
      out.set(parseInt(m[1]!) ?? 0, readFileSync(join(dir, name), "utf8"));
  }
  return out;
}

// The inline snapshot edits a test left in its directory.
/** @throws {IoError} */
function receivedInline(dir: string): InlineEdit[] {
  let out: InlineEdit[] = [];
  for (const name of readdirSync(dir)) {
    if (!/^[0-9]+\.inline$/.test(name)) continue;
    try {
      const raw = readFileSync(join(dir, name), "utf8");
      out.push(JSON.parse<InlineEdit>(raw));
    } catch (_e) {
      continue;
    }
  }
  return out;
}

function escapeInlineTemplate(text: string): string {
  let out = "";
  for (let i: i64 = 0; i < (text.length as i64); i++) {
    const c = text.charAt(i);
    if (c === "\r") {
      out += "\\r";
      continue;
    }
    if (c === "`" || c === "\\" || (c === "$" && text.charAt(i + 1) === "{"))
      out += "\\";
    out += c;
  }
  return out;
}

function inlineIndentAt(src: string, offset: usize): string {
  const from =
    offset === 0 ? 0 : src.lastIndexOf("\n", (offset - 1) as i64) + 1;
  return /^[ \t]*/.exec(src.slice(from, offset as i64))![0]!;
}

// Formats an inline snapshot value as a Fish string or indented multi-line template literal.
export function formatInlineLiteral(
  received: string,
  lineIndent: string,
): string {
  if (!received.includes("\n")) return JSON.stringify(received);
  const bodyIndent = lineIndent + "  ";
  const escaped = escapeInlineTemplate(received);
  const lines = escaped.split("\n");
  let body = "";
  for (const line of lines) {
    body += line === "" ? "\n" : `\n${bodyIndent}${line}`;
  }
  return `\`${body}\n${lineIndent}\``;
}

// Applies recorded inline snapshot edits to their test files, formatting each changed file as
// `fishc fmt` would and writing atomically. Any file whose content no longer matches the digest
// from when the run began is left untouched and appended to `skipped`.
/** @throws {IoError} */
export function applyInlineEdits(
  edits: Ref<InlineEdit[]>,
  skipped: Mut<string[]>,
): Saved {
  let saved: Saved = { written: 0, updated: 0, removed: 0 };
  if (edits.length === 0) return saved;
  let files: string[] = [];
  for (const e of edits) if (!files.includes(e.file)) files.push(e.file);
  for (const file of files) {
    let raw: Buffer = Buffer.alloc(0);
    let current = "";
    try {
      raw = readFileSync(file);
      current = new TextDecoder("utf-8", { fatal: true }).decode(raw);
    } catch (_e) {
      skipped.push(file);
      continue;
    }
    const currentHash = inlineSourceHash(current);
    let fileEdits: InlineEdit[] = [];
    let stale = false;
    for (const e of edits) {
      if (e.file !== file) continue;
      if (e.hash !== currentHash) {
        stale = true;
        break;
      }
      fileEdits.push(e.clone());
    }
    if (stale) {
      skipped.push(file);
      continue;
    }
    // Deduplicate identical spans; drop spans that received conflicting values in one run.
    let unique: InlineEdit[] = [];
    let conflicted = new Set<string>();
    for (const e of fileEdits) {
      const key = `${e.start}:${e.end}`;
      if (conflicted.has(key)) continue;
      const existing = unique.findIndex(
        (u) => u.start === e.start && u.end === e.end,
      );
      if (existing < 0) {
        unique.push(e.clone());
      } else if (unique[existing as usize]!.received !== e.received) {
        conflicted.add(key);
        unique.splice(existing, 1);
      } else if (e.update) {
        unique[existing as usize]!.update = true;
      }
    }
    // Validate bounds and non-overlap before editing.
    unique.sort((a, b) =>
      a.start !== b.start
        ? a.start < b.start
          ? -1
          : 1
        : a.end < b.end
          ? -1
          : a.end > b.end
            ? 1
            : 0,
    );
    let valid: InlineEdit[] = [];
    let lastEnd: usize = 0;
    for (const e of unique) {
      if (e.start > e.end || e.end > current.length) continue;
      if (valid.length > 0 && e.start < lastEnd) continue;
      valid.push(e.clone());
      lastEnd = e.end;
    }
    if (valid.length === 0) continue;
    // Apply edits in reverse offset order so earlier offsets stay valid.
    valid.reverse();
    let updatedText = current;
    let fileWritten: usize = 0;
    let fileUpdated: usize = 0;
    for (const e of valid) {
      const indent = inlineIndentAt(current, e.start);
      const literal = formatInlineLiteral(e.received, indent);
      updatedText =
        updatedText.slice(0, e.start as i64) +
        `(${literal})` +
        updatedText.slice(e.end as i64);
      if (e.update) fileUpdated++;
      else fileWritten++;
    }
    let formattedText = updatedText;
    try {
      formattedText = formatDocComments(format(updatedText, 80), 80, false);
    } catch (_e) {
      formattedText = updatedText;
    }
    const err = rewrite(file, formattedText, raw);
    if (err === undefined) {
      saved.written += fileWritten;
      saved.updated += fileUpdated;
    } else {
      skipped.push(file);
    }
  }
  return saved;
}

// Stores what `tests` received in their files' snapshots: an entry with none stored is added, and
// with `update` every received value replaces the one stored, and a test that passed, outside
// `failing`, loses the entries it no longer makes. A file left with no entries is removed.
// Also applies any inline snapshot edits recorded by `toMatchInlineSnapshot(...)`.
/** @throws {IoError} */
export function saveSnapshots(
  root: string,
  tests: Ref<Test[]>,
  failing: Ref<Set<usize>>,
  update: boolean,
  skipped: Mut<string[]>,
): Saved {
  let saved: Saved = { written: 0, updated: 0, removed: 0 };
  let files: string[] = [];
  for (const t of tests)
    if (!files.includes(t.module.path)) files.push(t.module.path);
  let inlineEdits: InlineEdit[] = [];
  for (const t of tests) {
    for (const e of receivedInline(join(root, String(t.index))))
      inlineEdits.push(e.clone());
  }
  for (const file of files) {
    let entries = stored(file);
    let changed = false;
    for (const t of tests) {
      if (t.module.path !== file) continue;
      const got = received(join(root, String(t.index)));
      if (update && !failing.has(t.index)) {
        for (const key of [...entries.keys()]) {
          const n = numberIn(key, t.name);
          if (n === undefined || got.has(n)) continue;
          entries.delete(key);
          saved.removed++;
          changed = true;
        }
      }
      for (const [n, value] of got) {
        const key = `${t.name} ${n}`;
        const old = entries.get(key);
        if (old === undefined) saved.written++;
        else if (update && old !== value) saved.updated++;
        else continue;
        entries.set(key, value);
        changed = true;
      }
    }
    if (!changed) continue;
    const path = snapshotPath(file);
    if (entries.size === 0) {
      rmSync(path, { force: true });
      continue;
    }
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, printSnapshots(entries));
  }
  const inlineSaved = applyInlineEdits(inlineEdits, skipped);
  saved.written += inlineSaved.written;
  saved.updated += inlineSaved.updated;
  return saved;
}

// The line `fishc test` ends with when it stored any snapshot, as `snapshots: 2 written, 1 updated`.
export function savedLine(saved: Ref<Saved>): string | undefined {
  let parts: string[] = [];
  if (saved.written > 0) parts.push(`${saved.written} written`);
  if (saved.updated > 0) parts.push(`${saved.updated} updated`);
  if (saved.removed > 0) parts.push(`${saved.removed} removed`);
  return parts.length === 0 ? undefined : `snapshots: ${parts.join(", ")}`;
}

// Lines reporting any test files left untouched because they were edited since the test run began.
export function skippedInlineLines(
  skipped: Ref<string[]>,
  cwd: string = process.cwd(),
): string[] {
  let out: string[] = [];
  for (const file of skipped) {
    const near = relative(cwd, file);
    const shown = near !== "" && !near.startsWith("..") ? near : file;
    out.push(
      `inline snapshots: left '${shown}' alone (edited since the run began)`,
    );
  }
  return out;
}
