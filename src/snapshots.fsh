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
import { basename, dirname, join } from "std:path";
import type { Test } from "./tests.fsh";

const HEADER = "// Fish Snapshot v1\n";

// What saving a run's snapshots did: entries added, entries changed and entries dropped.
export type Saved = { written: usize; updated: usize; removed: usize };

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

// Stores what `tests` received in their files' snapshots: an entry with none stored is added, and
// with `update` every received value replaces the one stored, and a test that passed, outside
// `failing`, loses the entries it no longer makes. A file left with no entries is removed.
/** @throws {IoError} */
export function saveSnapshots(
  root: string,
  tests: Ref<Test[]>,
  failing: Ref<Set<usize>>,
  update: boolean,
): Saved {
  let saved: Saved = { written: 0, updated: 0, removed: 0 };
  let files: string[] = [];
  for (const t of tests)
    if (!files.includes(t.module.path)) files.push(t.module.path);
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
