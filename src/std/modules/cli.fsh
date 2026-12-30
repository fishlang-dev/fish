// Building blocks for command-line programs, imported as std:cli: prompts, raw mode with key events,
// progress bars and spinners, aligned tables, where a program keeps its files, and opening URLs
// and files.

import { spawnSync } from "std:child_process";
import { homedir } from "std:os";
import { stripVTControlCharacters } from "std:util";

declare function isatty(fd: i32): i32;
declare function fsh_rt_stream_write(
  stream: i32,
  bytes: Ptr<u8>,
  length: i64,
): void;
declare function fsh_rt_tty_set(mode: i64): i64;
declare function fsh_rt_tty_restore(): void;
declare function fsh_rt_tty_size(
  fd: i64,
  cols: MutPtr<i64>,
  rows: MutPtr<i64>,
): i64;
declare function fsh_rt_status_set(bytes: Ptr<u8>, length: i64): void;

export type TerminalSize = {
  columns: i64;
  rows: i64;
};

// The terminal's width and height in cells for `fd` (standard output by default), or null when
// `fd` isn't a terminal or its size isn't known.
export function terminalSize(fd: i64 = 1): TerminalSize | null {
  if (fd < 0 || fd > 2147483647) return null;
  let cols: i64[] = [0];
  let rows: i64[] = [0];
  const ok = unsafe {
    fsh_rt_tty_size(fd, mutPtrOf(cols[0]), mutPtrOf(rows[0]))
  };
  if (ok !== 0) return null;
  return { columns: cols[0], rows: rows[0] };
}

// Why a prompt got no answer: standard input isn't a terminal, or it ended.
export class PromptError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "PromptError";
  }
}

// Prompts write to stderr, as dialoguer's do, so a program's own output can be piped.
function shown(text: string): void {
  const bytes = new TextEncoder().encode(text);
  if (bytes.length > 0)
    unsafe {
      fsh_rt_stream_write(2, ptrOf(bytes[0]), bytes.length as i64);
    }
}

function terminal(what: string): void throws PromptError {
  let tty: i32 = 0;
  unsafe {
    tty = isatty(0);
  }
  if (tty !== 1)
    throw new PromptError(
      `${what} needs standard input to be a terminal, and it isn't one`,
    );
}

// The next line typed, without its line ending.
function answer(what: string): string throws PromptError {
  const line = __stdinTake(0);
  if (line === null)
    throw new PromptError(`${what} got no answer: standard input ended`);
  let end = line.length;
  if (end > 0 && line[end - 1] === 10) end--;
  if (end > 0 && line[end - 1] === 13) end--;
  return new TextDecoder().decode(line.slice(0, end as i64));
}

// A yes or no question; Enter alone takes `initial`.
export function confirm(
  message: string,
  initial: boolean = false,
): boolean throws PromptError {
  terminal("confirm");
  while (true) {
    shown(`${message} ${initial ? "(Y/n)" : "(y/N)"} `);
    const given = answer("confirm").trim().toLowerCase();
    if (given === "") return initial;
    if (given === "y" || given === "yes") return true;
    if (given === "n" || given === "no") return false;
    shown("Please answer y or n.\n");
  }
}

// A line of text; Enter alone takes `initial`.
export function input(
  message: string,
  initial: string = "",
): string throws PromptError {
  terminal("input");
  shown(initial === "" ? `${message} ` : `${message} (${initial}) `);
  const given = answer("input");
  return given === "" ? initial : given;
}

// A line typed with nothing echoed; the terminal's echo is back on once it is read.
export function password(message: string): string throws PromptError {
  terminal("password");
  shown(`${message} `);
  unsafe {
    fsh_rt_tty_set(1);
  }
  let given = "";
  let failed = "";
  try {
    given = answer("password");
  } catch (e) {
    failed = e.message;
  }
  unsafe {
    fsh_rt_tty_restore();
  }
  shown("\n");
  if (failed !== "") throw new PromptError(failed);
  return given;
}

// One of `choices`, by its number in the list shown.
export function select(
  message: string,
  choices: string[],
): string throws PromptError {
  if (choices.length === 0)
    throw new PromptError("select needs at least one choice");
  terminal("select");
  let list = `${message}\n`;
  for (let i: usize = 0; i < choices.length; i++)
    list += `  ${i + 1}) ${choices[i]}\n`;
  shown(list);
  while (true) {
    shown(`Choose 1-${choices.length}: `);
    const given = answer("select").trim();
    const n = /^[0-9]+$/.test(given) ? parseInt(given) : null;
    if (n !== null && n! >= 1 && n! <= (choices.length as i64))
      return choices[(n! - 1) as usize];
    shown(`Please answer with a number from 1 to ${choices.length}.\n`);
  }
}

// A key pressed, as Node's readline gives a keypress: the text it sent, its name, and the
// modifiers held. A printable key's name is itself, lowercased.
export type Key = {
  sequence: string;
  name: string;
  ctrl: boolean;
  meta: boolean;
  shift: boolean;
};

// The terminal in raw mode until this is dropped, as `using raw = rawMode()` scopes it. A panic or
// a signal that ends the program puts the terminal back too.
export class RawMode {
  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_tty_restore();
    }
  }
}

// Raw mode on standard input's terminal: keys arrive as they are pressed, nothing is echoed, and
// ^C is a key rather than a signal.
export function rawMode(): RawMode throws PromptError {
  terminal("rawMode");
  unsafe {
    fsh_rt_tty_set(0);
  }
  return new RawMode();
}

// The keys pressed, read as standard input gives them; it ends with input. Meant for raw mode,
// where each key arrives as it is pressed. A loop left early leaves the keys after its last to the
// next reader of standard input.
export async function* keys(): AsyncGenerator<Key> {
  while (true) {
    let taken = unsafe { fsh_rt_stdin_skip(0, -1) };
    const chunk = await __stdinNext(3);
    if (chunk === null) return;
    const text = new TextDecoder().decode(chunk);
    // Bytes that aren't UTF-8 don't decode to keys of their own lengths, so they are taken at once.
    const exact = new TextEncoder().encode(text).length === chunk.length;
    if (!exact)
      taken = unsafe { fsh_rt_stdin_skip(chunk.length as i64, taken) };
    for (const k of parseKeys(text)) {
      if (exact) {
        const n = new TextEncoder().encode(k.sequence).length as i64;
        taken = unsafe { fsh_rt_stdin_skip(n, taken) };
      }
      if (taken < 0) break;
      yield k.clone();
    }
  }
}

function keyOf(
  sequence: string,
  name: string,
  ctrl: boolean,
  meta: boolean,
  shift: boolean,
): Key {
  return { sequence, name, ctrl, meta, shift };
}

// A key that is one character.
function plain(c: string): Key {
  if (c === "\r") return keyOf(c, "return", false, false, false);
  if (c === "\n") return keyOf(c, "enter", false, false, false);
  if (c === "\t") return keyOf(c, "tab", false, false, false);
  if (c === "\x7f" || c === "\b")
    return keyOf(c, "backspace", false, false, false);
  if (c === "\x1b") return keyOf(c, "escape", false, false, false);
  if (c === " ") return keyOf(c, "space", false, false, false);
  const code = c.charCodeAt(0);
  if (code < 32)
    return keyOf(c, String.fromCharCode(code + 96), true, false, false);
  if (c >= "A" && c <= "Z")
    return keyOf(c, c.toLowerCase(), false, false, true);
  return keyOf(c, c, false, false, false);
}

const TILDE: [string, string][] = [
  ["1", "home"],
  ["2", "insert"],
  ["3", "delete"],
  ["4", "end"],
  ["5", "pageup"],
  ["6", "pagedown"],
  ["7", "home"],
  ["8", "end"],
  ["15", "f5"],
  ["17", "f6"],
  ["18", "f7"],
  ["19", "f8"],
  ["20", "f9"],
  ["21", "f10"],
  ["23", "f11"],
  ["24", "f12"],
];
const FINAL: [string, string][] = [
  ["A", "up"],
  ["B", "down"],
  ["C", "right"],
  ["D", "left"],
  ["H", "home"],
  ["F", "end"],
  ["P", "f1"],
  ["Q", "f2"],
  ["R", "f3"],
  ["S", "f4"],
  ["Z", "tab"],
];

// An escape sequence, ESC [ or ESC O then parameters and a final character, as xterm sends them:
// a modifier parameter of 1 + shift 1, alt 2, ctrl 4.
function escaped(seq: string): Key {
  const last = seq.charAt((seq.length as i64) - 1);
  const params = seq.slice(2, -1).split(";");
  let name = "";
  for (const t of last === "~" ? TILDE : FINAL)
    if (t[0] === (last === "~" ? params[0] : last)) name = t[1];
  const mods = params.length > 1 ? (parseInt(params[1]) ?? 1) - 1 : 0;
  return keyOf(
    seq,
    name === "" ? "undefined" : name,
    (mods & 4) !== 0,
    (mods & 2) !== 0,
    (mods & 1) !== 0 || last === "Z",
  );
}

// The keys in what a terminal sent: escape sequences, Alt held as ESC before a key, and
// characters, a character outside the BMP as one key.
export function parseKeys(text: string): Key[] {
  let out: Key[] = [];
  const n = text.length as i64;
  let i: i64 = 0;
  while (i < n) {
    const c = text.charAt(i);
    if (c === "\x1b" && i + 1 < n) {
      const next = text.charAt(i + 1);
      if (next === "[" || next === "O") {
        let j = i + 2;
        while (j < n && !/[A-Za-z~]/.test(text.charAt(j))) j++;
        const end = j < n ? j + 1 : n;
        out.push(escaped(text.slice(i, end)));
        i = end;
        continue;
      }
      let k = plain(next);
      out.push(keyOf(text.slice(i, i + 2), k.name, k.ctrl, true, k.shift));
      i += 2;
      continue;
    }
    const width: i64 = (text.codePointAt(i as usize) ?? 0) > 0xffff ? 2 : 1;
    out.push(
      width === 2
        ? keyOf(text.slice(i, i + 2), text.slice(i, i + 2), false, false, false)
        : plain(c),
    );
    i += width;
  }
  return out;
}

// The line drawn last on stderr, when it is a terminal: console.log and the rest take it away
// while they print and draw it again after, so their lines scroll above it. "" takes it away.
function statusLine(text: string): void {
  const bytes = text === "" ? [0 as u8] : new TextEncoder().encode(text);
  unsafe {
    fsh_rt_status_set(ptrOf(bytes[0]), text === "" ? 0 : (bytes.length as i64));
  }
}

function stderrIsTerminal(): boolean {
  let tty: i32 = 0;
  unsafe {
    tty = isatty(2);
  }
  return tty === 1;
}

const BAR_WIDTH: i64 = 30;

// A bar for work of a known size, on stderr. On a terminal it is redrawn in place as it moves;
// otherwise it prints a plain line each tenth of the way, so a log still shows progress.
export class ProgressBar {
  total: i64;
  done: i64 = 0;
  label: string;
  tty: boolean;
  tenth: i64 = -1;
  finished: boolean = false;

  constructor(total: i64, label: string = "") {
    this.total = total < 0 ? 0 : total;
    this.label = label;
    this.tty = stderrIsTerminal();
    this.draw();
  }

  inc(this: Mut<this>, n: i64 = 1): void {
    this.set(this.done + n);
  }

  set(this: Mut<this>, n: i64): void {
    if (this.finished) return;
    this.done = n < 0 ? 0 : n > this.total ? this.total : n;
    this.draw();
  }

  // Draws it full and leaves it as a line of its own.
  finish(this: Mut<this>): void {
    if (this.finished) return;
    this.done = this.total;
    this.end();
  }

  // The bar's text: the label, the bar, the count and the percentage.
  line(): string {
    const whole = this.total < 1 ? 1 : this.total;
    const filled = (this.done * BAR_WIDTH) / whole;
    const bar =
      filled >= BAR_WIDTH
        ? "=".repeat(BAR_WIDTH as usize)
        : `${"=".repeat(filled as usize)}>${" ".repeat((BAR_WIDTH - filled - 1) as usize)}`;
    return `${this.label === "" ? "" : `${this.label} `}[${bar}] ${this.done}/${this.total} ${(this.done * 100) / whole}%`;
  }

  draw(this: Mut<this>): void {
    if (this.tty) {
      statusLine(this.line());
      return;
    }
    const tenth = (this.done * 10) / (this.total < 1 ? 1 : this.total);
    if (tenth === this.tenth) return;
    this.tenth = tenth;
    shown(`${this.line()}\n`);
  }

  end(this: Mut<this>): void {
    this.finished = true;
    if (this.tty) {
      statusLine("");
      shown(`${this.line()}\n`);
    } else this.draw();
  }

  // A bar dropped before it finished stays as it was, as a line of its own.
  [Symbol.dispose](this: Mut<this>): void {
    if (!this.finished) this.end();
  }
}

const FRAMES = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];

// A spinner for work of unknown size, on stderr, moved a frame by each tick(). On a terminal it is
// redrawn in place; otherwise its message prints as a line when it is set.
export class Spinner {
  message: string;
  frame: usize = 0;
  tty: boolean;
  finished: boolean = false;

  constructor(message: string) {
    this.message = message;
    this.tty = stderrIsTerminal();
    if (this.tty) this.draw();
    else shown(`${message}\n`);
  }

  tick(this: Mut<this>): void {
    if (this.finished) return;
    this.frame = (this.frame + 1) % FRAMES.length;
    if (this.tty) this.draw();
  }

  setMessage(this: Mut<this>, message: string): void {
    if (this.finished) return;
    this.message = message;
    if (this.tty) this.draw();
    else shown(`${message}\n`);
  }

  // Takes the spinner away and prints `message`, or its own message, as a line.
  finish(this: Mut<this>, message?: string): void {
    if (this.finished) return;
    this.finished = true;
    if (this.tty) statusLine("");
    const last = message ?? this.message;
    if (this.tty || message !== undefined) shown(`${last}\n`);
  }

  draw(this: Mut<this>): void {
    statusLine(`${FRAMES[this.frame]} ${this.message}`);
  }

  [Symbol.dispose](this: Mut<this>): void {
    if (!this.finished && this.tty) {
      this.finished = true;
      statusLine("");
    }
  }
}

// Columns a code point takes on a terminal: 0 for combining marks, joiners and variation
// selectors, 2 for East Asian wide and fullwidth characters and emoji, 1 for the rest.
// ponytail: a range table, not the UCD's East_Asian_Width; regenerate from the UCD if a script's
// width comes out wrong.
const ZERO: [i64, i64][] = [
  [0x0300, 0x036f],
  [0x0483, 0x0489],
  [0x0591, 0x05bd],
  [0x0610, 0x061a],
  [0x064b, 0x065f],
  [0x0e31, 0x0e31],
  [0x0e34, 0x0e3a],
  [0x0e47, 0x0e4e],
  [0x1ab0, 0x1aff],
  [0x1dc0, 0x1dff],
  [0x200b, 0x200f],
  [0x20d0, 0x20ff],
  [0xfe00, 0xfe0f],
  [0xfe20, 0xfe2f],
  [0x1f3fb, 0x1f3ff],
  [0xe0000, 0xe007f],
  [0xe0100, 0xe01ef],
];
const WIDE: [i64, i64][] = [
  [0x1100, 0x115f],
  [0x231a, 0x231b],
  [0x2329, 0x232a],
  [0x23e9, 0x23ec],
  [0x23f0, 0x23f0],
  [0x23f3, 0x23f3],
  [0x25fd, 0x25fe],
  [0x2614, 0x2615],
  [0x2648, 0x2653],
  [0x267f, 0x267f],
  [0x2693, 0x2693],
  [0x26a1, 0x26a1],
  [0x26aa, 0x26ab],
  [0x26bd, 0x26be],
  [0x26c4, 0x26c5],
  [0x26ce, 0x26ce],
  [0x26d4, 0x26d4],
  [0x26ea, 0x26ea],
  [0x26f2, 0x26f3],
  [0x26f5, 0x26f5],
  [0x26fa, 0x26fa],
  [0x26fd, 0x26fd],
  [0x2705, 0x2705],
  [0x270a, 0x270b],
  [0x2728, 0x2728],
  [0x274c, 0x274c],
  [0x274e, 0x274e],
  [0x2753, 0x2755],
  [0x2757, 0x2757],
  [0x2795, 0x2797],
  [0x27b0, 0x27b0],
  [0x27bf, 0x27bf],
  [0x2b1b, 0x2b1c],
  [0x2b50, 0x2b50],
  [0x2b55, 0x2b55],
  [0x2e80, 0x303e],
  [0x3041, 0x33ff],
  [0x3400, 0x4dbf],
  [0x4e00, 0x9fff],
  [0xa000, 0xa4cf],
  [0xa960, 0xa97f],
  [0xac00, 0xd7a3],
  [0xf900, 0xfaff],
  [0xfe10, 0xfe19],
  [0xfe30, 0xfe6f],
  [0xff00, 0xff60],
  [0xffe0, 0xffe6],
  [0x16fe0, 0x18cff],
  [0x1b000, 0x1b2ff],
  [0x1f004, 0x1f004],
  [0x1f0cf, 0x1f0cf],
  [0x1f18e, 0x1f18e],
  [0x1f191, 0x1f19a],
  [0x1f200, 0x1f251],
  [0x1f300, 0x1f64f],
  [0x1f680, 0x1f6ff],
  [0x1f7e0, 0x1f7eb],
  [0x1f90c, 0x1f9ff],
  [0x1fa70, 0x1faff],
  [0x20000, 0x3fffd],
];

function within(ranges: Ref<[i64, i64][]>, cp: i64): boolean {
  for (const r of ranges) if (cp >= r[0] && cp <= r[1]) return true;
  return false;
}

// The columns `text` takes on a terminal, its escape sequences taking none and a character joined
// to the one before by a zero width joiner taking none either.
export function displayWidth(text: string): i64 {
  let width: i64 = 0;
  let joined = false;
  for (const ch of stripVTControlCharacters(text)) {
    const cp = (ch.codePointAt(0) ?? 0) as i64;
    if (joined) {
      joined = false;
      continue;
    }
    if (cp === 0x200d) joined = true;
    else if (cp < 32 || (cp >= 0x7f && cp < 0xa0) || within(ZERO, cp)) continue;
    else width += within(WIDE, cp) ? 2 : 1;
  }
  return width;
}

// `rows` as lines whose columns line up by display width, two spaces apart, with no space after
// the last column; a short row leaves its missing cells empty.
export function formatTable(rows: Ref<string[][]>): string {
  let widths: i64[] = [];
  for (const row of rows) {
    for (let i: usize = 0; i < row.length; i++) {
      const w = displayWidth(row[i]);
      if (i >= widths.length) widths.push(w);
      else if (w > widths[i]) widths[i] = w;
    }
  }
  let lines: string[] = [];
  for (const row of rows) {
    let line = "";
    for (let i: usize = 0; i < row.length; i++) {
      line += row[i];
      if (i + 1 < row.length)
        line += " ".repeat((widths[i] - displayWidth(row[i]) + 2) as usize);
    }
    lines.push(line);
  }
  return lines.join("\n");
}

// Prints `rows` aligned, as formatTable lays them out.
export function printTable(rows: Ref<string[][]>): void {
  if (rows.length > 0) console.log(formatTable(rows));
}

// Where a program keeps its files, per platform, as Rust's directories crate lays them out.
export type AppDirs = {
  config: string;
  data: string;
  cache: string;
  state: string;
};

// The directories for the program `name`: XDG's on Linux and the other Unixes, its variables
// honoured when they hold absolute paths; Library's on macOS; AppData's on Windows. They aren't
// created.
export function appDirs(name: string): AppDirs {
  return appDirsFor(name, process.platform, homedir());
}

function given(variable: string, fallback: string): string {
  const v = process.env[variable] ?? "";
  return v === "" ? fallback : v;
}

// XDG's variables count only when they hold absolute paths, as the spec says.
function under(variable: string, fallback: string): string {
  const v = process.env[variable] ?? "";
  return v.startsWith("/") ? v : fallback;
}

// appDirs for a platform and home directory, read from the environment, as a test can call it.
export function appDirsFor(
  name: string,
  platform: string,
  home: string,
): AppDirs {
  if (platform === "darwin") {
    const support = `${home}/Library/Application Support/${name}`;
    return {
      config: support,
      data: support,
      cache: `${home}/Library/Caches/${name}`,
      state: support,
    };
  }
  if (platform === "win32") {
    const roaming = given("APPDATA", `${home}\\AppData\\Roaming`);
    const local = given("LOCALAPPDATA", `${home}\\AppData\\Local`);
    return {
      config: `${roaming}\\${name}\\config`,
      data: `${roaming}\\${name}\\data`,
      cache: `${local}\\${name}\\cache`,
      state: `${local}\\${name}\\state`,
    };
  }
  return {
    config: `${under("XDG_CONFIG_HOME", `${home}/.config`)}/${name}`,
    data: `${under("XDG_DATA_HOME", `${home}/.local/share`)}/${name}`,
    cache: `${under("XDG_CACHE_HOME", `${home}/.cache`)}/${name}`,
    state: `${under("XDG_STATE_HOME", `${home}/.local/state`)}/${name}`,
  };
}

// Why openExternal didn't open what it was given.
export class OpenError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "OpenError";
  }
}

// Opens a URL or a file with the system's handler for it: `open` on macOS, `xdg-open` elsewhere on
// Unix, `explorer` on Windows. The target is passed as one argument, never through a shell, and
// one starting with "-" is refused, so it can't be read as an option. The opener shares the
// program's terminal, so what it reports goes where the program's own output does.
export function openExternal(target: string): void throws OpenError {
  if (target === "" || target.startsWith("-"))
    throw new OpenError(
      `openExternal won't open '${target}': it must not be empty or start with '-'`,
    );
  const opener =
    process.platform === "darwin"
      ? "open"
      : process.platform === "win32"
        ? "explorer"
        : "xdg-open";
  const r = spawnSync(opener, [target], { stdio: "inherit" });
  const failed = r.error;
  if (failed !== null)
    throw new OpenError(
      `openExternal couldn't run ${opener}: ${failed.message}`,
    );
  // explorer exits 1 even when it opened what it was given.
  if (r.status !== 0 && process.platform !== "win32")
    throw new OpenError(
      `${opener} couldn't open '${target}' (exit ${r.status ?? -1})`,
    );
}
