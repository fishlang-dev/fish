// Building blocks for command-line programs, imported as std:cli: prompts, and raw mode with key events.

declare function isatty(fd: i32): i32;
declare function fsh_rt_stream_write(stream: i32, bytes: Ptr<u8>, length: i64): void;
declare function fsh_rt_tty_set(mode: i64): i64;
declare function fsh_rt_tty_restore(): void;

// Why a prompt got no answer: standard input isn't a terminal, or it ended.
export class PromptError {
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

// Prompts write to stderr, as dialoguer's do, so a program's own output can be piped.
function shown(text: string): void {
  const bytes = new TextEncoder().encode(text);
  if (bytes.length > 0) unsafe { fsh_rt_stream_write(2, ptrOf(bytes[0]), bytes.length as i64) };
}

function terminal(what: string): void throws PromptError {
  let tty: i32 = 0;
  unsafe {
    tty = isatty(0);
  }
  if (tty !== 1) throw new PromptError(`${what} needs standard input to be a terminal, and it isn't one`);
}

// The next line typed, without its line ending.
function answer(what: string): string throws PromptError {
  const line = __stdinTake(0);
  if (line === null) throw new PromptError(`${what} got no answer: standard input ended`);
  let end = line.length;
  if (end > 0 && line[end - 1] === 10) end--;
  if (end > 0 && line[end - 1] === 13) end--;
  return new TextDecoder().decode(line.slice(0, end as i64));
}

// A yes or no question; Enter alone takes `initial`.
export function confirm(message: string, initial: boolean = false): boolean throws PromptError {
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
export function input(message: string, initial: string = ""): string throws PromptError {
  terminal("input");
  shown(initial === "" ? `${message} ` : `${message} (${initial}) `);
  const given = answer("input");
  return given === "" ? initial : given;
}

// A line typed with nothing echoed; the terminal's echo is back on once it is read.
export function password(message: string): string throws PromptError {
  terminal("password");
  shown(`${message} `);
  unsafe { fsh_rt_tty_set(1) };
  let given = "";
  let failed = "";
  try {
    given = answer("password");
  } catch (e) {
    failed = e.message;
  }
  unsafe { fsh_rt_tty_restore() };
  shown("\n");
  if (failed !== "") throw new PromptError(failed);
  return given;
}

// One of `choices`, by its number in the list shown.
export function select(message: string, choices: string[]): string throws PromptError {
  if (choices.length === 0) throw new PromptError("select needs at least one choice");
  terminal("select");
  let list = `${message}\n`;
  for (let i: usize = 0; i < choices.length; i++) list += `  ${i + 1}) ${choices[i]}\n`;
  shown(list);
  while (true) {
    shown(`Choose 1-${choices.length}: `);
    const given = answer("select").trim();
    const n = /^[0-9]+$/.test(given) ? parseInt(given) : null;
    if (n !== null && n! >= 1 && n! <= (choices.length as i64)) return choices[(n! - 1) as usize];
    shown(`Please answer with a number from 1 to ${choices.length}.\n`);
  }
}

// A key pressed, as Node's readline gives a keypress: the text it sent, its name, and the
// modifiers held. A printable key's name is itself, lowercased.
export type Key = { sequence: string; name: string; ctrl: boolean; meta: boolean; shift: boolean };

// The terminal in raw mode until this is dropped, as `using raw = rawMode()` scopes it. A panic or
// a signal that ends the program puts the terminal back too.
export class RawMode {
  [Symbol.dispose](this: Mut<this>): void {
    unsafe { fsh_rt_tty_restore() };
  }
}

// Raw mode on standard input's terminal: keys arrive as they are pressed, nothing is echoed, and
// ^C is a key rather than a signal.
export function rawMode(): RawMode throws PromptError {
  terminal("rawMode");
  unsafe { fsh_rt_tty_set(0) };
  return new RawMode();
}

// The keys pressed, read as standard input gives them; it ends with input. Meant for raw mode,
// where each key arrives as it is pressed.
export async function* keys(): AsyncGenerator<Key> {
  while (true) {
    const chunk = await spawnBlocking(() => __stdinTake(2));
    if (chunk === null) return;
    for (const k of parseKeys(new TextDecoder().decode(chunk))) yield k.clone();
  }
}

function keyOf(sequence: string, name: string, ctrl: boolean, meta: boolean, shift: boolean): Key {
  return { sequence, name, ctrl, meta, shift };
}

// A key that is one character.
function plain(c: string): Key {
  if (c === "\r") return keyOf(c, "return", false, false, false);
  if (c === "\n") return keyOf(c, "enter", false, false, false);
  if (c === "\t") return keyOf(c, "tab", false, false, false);
  if (c === "\x7f" || c === "\b") return keyOf(c, "backspace", false, false, false);
  if (c === "\x1b") return keyOf(c, "escape", false, false, false);
  if (c === " ") return keyOf(c, "space", false, false, false);
  const code = c.charCodeAt(0);
  if (code < 32) return keyOf(c, String.fromCharCode(code + 96), true, false, false);
  if (c >= "A" && c <= "Z") return keyOf(c, c.toLowerCase(), false, false, true);
  return keyOf(c, c, false, false, false);
}

const TILDE: [string, string][] = [["1", "home"], ["2", "insert"], ["3", "delete"], ["4", "end"], ["5", "pageup"], ["6", "pagedown"], ["7", "home"], ["8", "end"], ["15", "f5"], ["17", "f6"], ["18", "f7"], ["19", "f8"], ["20", "f9"], ["21", "f10"], ["23", "f11"], ["24", "f12"]];
const FINAL: [string, string][] = [["A", "up"], ["B", "down"], ["C", "right"], ["D", "left"], ["H", "home"], ["F", "end"], ["P", "f1"], ["Q", "f2"], ["R", "f3"], ["S", "f4"], ["Z", "tab"]];

// An escape sequence, ESC [ or ESC O then parameters and a final character, as xterm sends them:
// a modifier parameter of 1 + shift 1, alt 2, ctrl 4.
function escaped(seq: string): Key {
  const last = seq.charAt((seq.length as i64) - 1);
  const params = seq.slice(2, -1).split(";");
  let name = "";
  for (const t of last === "~" ? TILDE : FINAL) if (t[0] === (last === "~" ? params[0] : last)) name = t[1];
  const mods = params.length > 1 ? (parseInt(params[1]) ?? 1) - 1 : 0;
  return keyOf(seq, name === "" ? "undefined" : name, (mods & 4) !== 0, (mods & 2) !== 0, (mods & 1) !== 0 || last === "Z");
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
    out.push(width === 2 ? keyOf(text.slice(i, i + 2), text.slice(i, i + 2), false, false, false) : plain(c));
    i += width;
  }
  return out;
}
