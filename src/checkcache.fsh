// Where a finished check lives on disk, and how a later process knows the one it finds was made
// from this program by this compiler. The state itself is written after the envelope; this file is
// only the key and the wrapper, so a check that cannot be read is a miss rather than a failure.
import { createHash } from "std:crypto";
import {
  existsSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { basename, join } from "std:path";
import { partial, type Unit } from "./mathlib.fsh";
import { cacheDir } from "./target.fsh";
import { CompileError, shown, type Names } from "./diag.fsh";

// The format the envelope and the state after it are written in. A file in another format is a
// miss, never an error: the cache only ever saves work, so an older one is simply not this one.
export const CHECK_FORMAT: usize = 3;

const MAGIC = "fshcheck";

// What a cached check says about itself before its state: the format, the key of the inputs it was
// made from, and how much it holds, so a reader knows the counts before it decodes anything.
export type Envelope = {
  format: usize;
  key: string;
  instances: usize;
  bodies: usize;
  classes: usize;
  entries: usize;
};

// The key of a check: the compiler that made it, the flags that change what a check produces, the
// entry it started from, and every file it read with the text it read it with. A missing file is
// part of the key too, since one appearing changes a program as much as one edited.
export function checkKey(
  compiler: string,
  entry: string,
  editing: boolean,
  library: boolean,
  contents: Ref<Map<string, string | undefined>>,
): string {
  let hash = createHash("sha256");
  hash.update(
    `${CHECK_FORMAT}\0${compiler}\0${entry}\0${editing ? "editing" : "building"}\0${library ? "library" : "program"}\0`,
  );
  let paths = [...contents.keys()];
  paths.sort();
  for (const path of paths) {
    const text = contents.get(path);
    hash.update(path);
    hash.update("\0");
    hash.update(text !== undefined ? text! : "\0absent");
    hash.update("\0");
  }
  return hash.digest("hex");
}

// The compiler's own identity: the binary running this build, by its path, its size and when it
// was last written. A check another `fishc` made is not this one's, whatever the sources say.
// Hashing the binary read 33 MB and cost more than a small program's whole check, so the key takes
// what a stat gives instead: a compiler built again is written again, and keys differently. A
// compiler copied over another of the same size with its timestamp kept would be missed, which is
// what `--no-check-cache` is for.
export function compilerDigest(): string {
  const path = process.execPath;
  try {
    const { size, mtimeMs } = statSync(path);
    return `${path}:${size}:${mtimeMs}`;
  } catch (_e) {
    return "unknown";
  }
}

// Where the check for `key` lives. Named by the key's first 16 hex digits, as a cached object is.
export function checkPath(key: string): string {
  return join(cacheDir(), "checks", `${key.slice(0, 16)}.fshcheck`);
}

// The envelope as the line a cached file starts with; the state follows it.
export function writtenEnvelope(e: Ref<Envelope>): string {
  return `${MAGIC} ${e.format} ${e.key} ${e.instances} ${e.bodies} ${e.classes} ${e.entries}\n`;
}

// The envelope a cached file starts with, when the file is one this compiler can use for `key`:
// undefined for another format, another key, or too little text to hold a line at all.
export function readEnvelope(text: string, key: string): Envelope | undefined {
  const end = text.indexOf("\n");
  if (end < 0) return undefined;
  const parts = text.slice(0, end).split(" ");
  if (parts.length !== 7 || parts[0] !== MAGIC) return undefined;
  const format = (Number(parts[1]!) ?? 0) as usize;
  if (format !== CHECK_FORMAT || parts[2]! !== key) return undefined;
  return {
    format,
    key,
    instances: (Number(parts[3]!) ?? 0) as usize,
    bodies: (Number(parts[4]!) ?? 0) as usize,
    classes: (Number(parts[5]!) ?? 0) as usize,
    entries: (Number(parts[6]!) ?? 0) as usize,
  };
}

// Writes `state` under its envelope at `path`, through a temporary name of its own, so a build
// reading the cache never sees a half-written file and two builds writing at once leave one whole
// file rather than a mixture. Gives whether it was written: a cache that cannot be is not a build
// failure, and the caller carries on with the check it already has.
export function writeCheck(
  path: string,
  e: Ref<Envelope>,
  state: string,
): boolean {
  let temp = "";
  try {
    temp = partial(path);
    writeFileSync(temp, `${writtenEnvelope(e)}${state}`);
    renameSync(temp, path);
    return true;
  } catch (_e) {
    if (temp !== "") {
      try {
        rmSync(temp, { force: true });
      } catch (_removing) {}
    }
    return false;
  }
}

// The check cached at `path` for `key`, when there is one this compiler can read. A file that is
// missing, unreadable, in another format or another program's is a miss.
export function readCheck(
  path: string,
  key: string,
): { envelope: Envelope; state: string } | undefined {
  let text: string;
  try {
    if (!existsSync(path)) return undefined;
    text = readFileSync(path, "utf8");
  } catch (_e) {
    return undefined;
  }
  const envelope = readEnvelope(text, key);
  if (envelope === undefined) return undefined;
  const end = text.indexOf("\n");
  return { envelope: envelope!, state: text.slice((end + 1) as i64) };
}

// What linking reads from a build, kept so a later build of the same program links from it without
// checking or generating: the split's units, its program part, the IR lines the runtime's units
// are chosen from, the `.fshnames` table, and the check's warnings. The checked program itself is never kept: a key over
// every input only ever matches an unchanged program, whose output is all a build needs.
export type Output = {
  units: Unit[];
  program: string;
  marks: string;
  names: string;
  warnings: CompileError[];
};

const OUTPUT_FORMAT: usize = 4;
const OUTPUT_MAGIC = "fshout";

// The key of a build's output: its check's key and every flag that changes the IR, the split or the
// runtime units chosen from it.
export function outputKey(
  check: string,
  triple: string,
  sanitize: string | undefined,
  release: boolean,
  panic: string,
  leaks: boolean,
  debug: boolean,
  profile: string,
  overflowChecks = false,
): string {
  let hash = createHash("sha256");
  hash.update(
    `${OUTPUT_FORMAT}\0${check}\0${triple}\0${sanitize ?? ""}\0${release}\0${panic}\0${leaks}\0${debug}\0${profile}\0${overflowChecks}`,
  );
  return hash.digest("hex");
}

export function outputPath(key: string): string {
  return join(cacheDir(), "outputs", `${key.slice(0, 16)}.fshout`);
}

// Where a unit's IR text is kept: by its own hash, so a unit many programs share, as std's are, is
// on disk once.
const unitName = (text: string) =>
  `${createHash("sha256").update(text).digest("hex")}.ll`;
const unitPath = (name: string) => join(cacheDir(), "outputs", "units", name);

// Writes `text` to `path` through a temporary name of its own, so a reader never sees half of it.
function whole(path: string, text: string): boolean {
  let temp = "";
  try {
    temp = partial(path);
    writeFileSync(temp, text);
    renameSync(temp, path);
    return true;
  } catch (_e) {
    if (temp !== "") {
      try {
        rmSync(temp, { force: true });
      } catch (_removing) {}
    }
    return false;
  }
}

// Puts a unit's text in the store, giving the file it is in.
/** @throws {IoError} */
export function keptUnit(text: string): string {
  const path = unitPath(unitName(text));
  if (!existsSync(path)) {
    const temp = partial(path);
    writeFileSync(temp, text);
    renameSync(temp, path);
  }
  return path;
}

const field = (text: string) => `${text.length}\n${text}`;

// Writes `output` for `key`, each unit's text to the unit store first so an entry never names a
// unit that isn't there. A cache that cannot be written is not a build failure.
export function writeOutput(
  key: string,
  units: Ref<Unit[]>,
  program: string,
  marks: string,
  names: string,
  warnings: Ref<CompileError[]>,
): boolean {
  let fields: string[] = [
    field(writtenWarnings(warnings)),
    field(names),
    field(marks),
    field(program),
    field(`${units.length}`),
  ];
  for (const u of units) {
    let name: string;
    if (u.kept !== undefined) name = basename(u.kept!);
    else {
      const text = u.stdin ?? "";
      name = unitName(text);
      const path = unitPath(name);
      if (!existsSync(path) && !whole(path, text)) return false;
    }
    fields.push(`${field(u.name)}${field(u.args.join("\0"))}${field(name)}`);
  }
  return whole(
    outputPath(key),
    `${OUTPUT_MAGIC} ${OUTPUT_FORMAT} ${key}\n${fields.join("")}`,
  );
}

type Cursor = { text: string; at: usize };

// The next field at the cursor, or undefined when the text stops short of it.
function nextField(c: Mut<Cursor>): string | undefined {
  const end = c.text.indexOf("\n", c.at as i64);
  if (end < 0) return undefined;
  const length = parseInt(c.text.slice(c.at as i64, end));
  if (length === undefined || length! < 0) return undefined;
  const start = (end + 1) as usize;
  if (start + (length! as usize) > c.text.length) return undefined;
  c.at = start + (length! as usize);
  return c.text.slice(start as i64, c.at as i64);
}

// The output kept for `key`, when there is a whole one: a missing, truncated or foreign entry, or
// one naming a unit no longer in the store, is a miss.
export function readOutput(key: string): Output | undefined {
  let text: string;
  try {
    const path = outputPath(key);
    if (!existsSync(path)) return undefined;
    text = readFileSync(path, "utf8");
  } catch (_e) {
    return undefined;
  }
  const header = `${OUTPUT_MAGIC} ${OUTPUT_FORMAT} ${key}\n`;
  if (!text.startsWith(header)) return undefined;
  let c: Cursor = { text, at: header.length };
  const kept = nextField(c);
  const names = nextField(c);
  const marks = nextField(c);
  const program = nextField(c);
  const count = nextField(c);
  if (
    kept === undefined ||
    names === undefined ||
    marks === undefined ||
    program === undefined ||
    count === undefined
  )
    return undefined;
  const warnings = readWarnings(kept!);
  if (warnings === undefined) return undefined;
  const n = parseInt(count!);
  if (n === undefined || n! < 0) return undefined;
  let units: Unit[] = [];
  for (let i: i64 = 0; i < n!; i++) {
    const name = nextField(c);
    const args = nextField(c);
    const stored = nextField(c);
    if (name === undefined || args === undefined || stored === undefined)
      return undefined;
    const kept = unitPath(stored!);
    if (!existsSync(kept)) return undefined;
    const inputs: string[] = [];
    const list: string[] = args! === "" ? [] : args!.split("\0");
    units.push({ name: name!, args: list, kept, inputs });
  }
  if (c.at !== text.length) return undefined;
  return {
    units,
    program: program!,
    marks: marks!,
    names: names!,
    warnings: warnings!,
  };
}

// A check's warnings as kept beside its output: each one's code, message and notes, with the
// catalog's key and arguments of each raised by key, so a hit shows it in the language `FISH_LANG`
// names then. The names its compilation made up are already put back, in the message and in each
// argument, since a hit has no compilation to look them up in, and their program offsets, which
// the same sources give again.
export function writtenWarnings(warnings: Ref<CompileError[]>): string {
  let out: string[] = [field(`${warnings.length}`)];
  for (const w of warnings) {
    out.push(
      `${field(w.code)}${field(shown(w.message, w.names))}${keyed(w.key, w.args, w.names)}${field(`${w.start}`)}${field(`${w.end}`)}`,
    );
    // Each note follows a "note" field, and an empty field ends them.
    for (const n of w.notes) {
      let args: string[] = n.args !== undefined ? [...n.args!] : [];
      out.push(
        `${field("note")}${field(shown(n.message, w.names))}${keyed(n.key ?? "", args, w.names)}${field(`${n.start}`)}${field(`${n.end}`)}`,
      );
    }
    out.push(field(""));
  }
  return out.join("");
}

// A message's key, empty for one raised as text, then how many arguments it has and each of them.
function keyed(key: string, args: Ref<string[]>, names: Ref<Names>): string {
  let out = `${field(key)}${field(`${args.length}`)}`;
  for (const a of args) out += field(shown(a, names));
  return out;
}

// The key and arguments `keyed` wrote, or undefined when the text stops short of them.
function readKeyed(
  c: Mut<Cursor>,
): { key: string; args: string[] } | undefined {
  const key = nextField(c);
  const count = offset(nextField(c));
  if (key === undefined || count === undefined) return undefined;
  let args: string[] = [];
  for (let k: usize = 0; k < count!; k++) {
    const a = nextField(c);
    if (a === undefined) return undefined;
    args.push(a!);
  }
  return { key: key!, args };
}

// The warnings `writtenWarnings` wrote, or undefined when the text is not a whole list of them.
export function readWarnings(text: string): CompileError[] | undefined {
  let c: Cursor = { text, at: 0 };
  const count = nextField(c);
  if (count === undefined) return undefined;
  const n = parseInt(count!);
  if (n === undefined || n! < 0) return undefined;
  let out: CompileError[] = [];
  for (let i: i64 = 0; i < n!; i++) {
    const code = nextField(c);
    const message = nextField(c);
    const by = readKeyed(c);
    const start = offset(nextField(c));
    const end = offset(nextField(c));
    if (
      code === undefined ||
      message === undefined ||
      by === undefined ||
      start === undefined ||
      end === undefined
    )
      return undefined;
    // The code is the kept warning's own, passed on as an error's is.
    const kept = { code: code! };
    let w = new CompileError(kept.code, message!, start!, end!);
    w.key = by!.key;
    w.args = [...by!.args];
    for (let noted = nextField(c); noted !== ""; noted = nextField(c)) {
      if (noted !== "note") return undefined;
      const said = nextField(c);
      const noteBy = readKeyed(c);
      const from = offset(nextField(c));
      const to = offset(nextField(c));
      if (
        said === undefined ||
        noteBy === undefined ||
        from === undefined ||
        to === undefined
      )
        return undefined;
      w.notes.push(
        noteBy!.key === ""
          ? { message: said!, start: from!, end: to! }
          : {
              message: said!,
              start: from!,
              end: to!,
              key: noteBy!.key,
              args: [...noteBy!.args],
            },
      );
    }
    out.push(w);
  }
  return c.at === text.length ? out : undefined;
}

function offset(text: string | undefined): usize | undefined {
  if (text === undefined) return undefined;
  const n = parseInt(text!);
  return n === undefined || n! < 0 ? undefined : (n! as usize);
}
