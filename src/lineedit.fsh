// `fishc repl`'s line editing on a terminal: the line read a key at a time in raw mode, with the
// cursor keys, Ctrl-A, Ctrl-E, Ctrl-U and Ctrl-W, and up and down walking a history kept in
// `~/.fishc_history`, or the file FISH_HISTORY names, none when it is empty, as Node's
// NODE_REPL_HISTORY does.
import { readFileSync, writeFileSync } from "std:fs";
import { homedir } from "std:os";
import { join } from "std:path";

// POSIX's, so it links on every target. A termios is opaque here: 256 bytes hold it everywhere.
declare function isatty(fd: i32): i32;
declare function tcgetattr(fd: i32, termios: MutPtr<u8>): i32;
declare function tcsetattr(fd: i32, when: i32, termios: Ptr<u8>): i32;
declare function cfmakeraw(termios: MutPtr<u8>): void;
declare function read(fd: i32, at: MutPtr<u8>, n: i64): i64;

// As many lines as Node's REPL keeps.
const KEPT: usize = 1000;

// A line being edited: its characters, the cursor before `chars[cursor]`, and the history entry
// shown, `history.length` for the line being typed, which `draft` keeps while another is shown.
export type Editing = {
  chars: string[];
  cursor: usize;
  shown: usize;
  draft: string[];
};

// The key at the start of `bytes` and how many bytes it took, or undefined until more arrive.
// Escape sequences other than the cursor, Home, End and Delete keys, and other control bytes, are
// "none".
export function keyOf(
  bytes: Ref<u8[]>,
): { key: string; used: usize } | undefined {
  if (bytes.length === 0) return undefined;
  const b = bytes[0]!;
  if (b === 27) {
    if (bytes.length < 2) return undefined;
    if (bytes[1]! !== 0x5b && bytes[1]! !== 0x4f)
      return { key: "none", used: 1 };
    let end: usize = 2;
    while (end < bytes.length && (bytes[end]! < 0x40 || bytes[end]! > 0x7e))
      end++;
    if (end === bytes.length) return undefined;
    const body = new TextDecoder().decode(bytes.slice(2, (end + 1) as i64));
    const named = new Map<string, string>([
      ["A", "up"],
      ["B", "down"],
      ["C", "right"],
      ["D", "left"],
      ["H", "home"],
      ["F", "end"],
      ["1~", "home"],
      ["7~", "home"],
      ["4~", "end"],
      ["8~", "end"],
      ["3~", "delete"],
    ]);
    return { key: named.get(body) ?? "none", used: end + 1 };
  }
  if (b < 0x80) {
    const control = new Map<u8, string>([
      [1, "home"],
      [2, "left"],
      [3, "ctrl-c"],
      [4, "ctrl-d"],
      [5, "end"],
      [6, "right"],
      [8, "backspace"],
      [10, "enter"],
      [13, "enter"],
      [14, "down"],
      [16, "up"],
      [21, "ctrl-u"],
      [23, "ctrl-w"],
      [127, "backspace"],
    ]);
    if (b < 0x20 || b === 127)
      return { key: control.get(b) ?? "none", used: 1 };
    return { key: String.fromCharCode(b as u16), used: 1 };
  }
  const length: usize = b >= 0xf0 ? 4 : b >= 0xe0 ? 3 : b >= 0xc0 ? 2 : 1;
  if (bytes.length < length) return undefined;
  return {
    key: new TextDecoder().decode(bytes.slice(0, length as i64)),
    used: length,
  };
}

// Applies `key` to the line: "done" when it ends the line, "end" when it ends input (Ctrl-D or
// Ctrl-C on an empty line), "cancel" when Ctrl-C drops the line, and "edit" otherwise.
export function press(
  e: Mut<Editing>,
  history: Ref<string[]>,
  key: string,
): "edit" | "done" | "end" | "cancel" {
  if (key === "enter") return "done";
  if (key === "ctrl-c") return e.chars.length === 0 ? "end" : "cancel";
  if (key === "ctrl-d") {
    if (e.chars.length === 0) return "end";
    if (e.cursor < e.chars.length) e.chars.splice(e.cursor as i64, 1);
  } else if (key === "left") {
    if (e.cursor > 0) e.cursor--;
  } else if (key === "right") {
    if (e.cursor < e.chars.length) e.cursor++;
  } else if (key === "home") e.cursor = 0;
  else if (key === "end") e.cursor = e.chars.length;
  else if (key === "backspace") {
    if (e.cursor > 0) {
      e.chars.splice((e.cursor - 1) as i64, 1);
      e.cursor--;
    }
  } else if (key === "delete") {
    if (e.cursor < e.chars.length) e.chars.splice(e.cursor as i64, 1);
  } else if (key === "ctrl-u") {
    e.chars.splice(0, e.cursor as i64);
    e.cursor = 0;
  } else if (key === "ctrl-w") {
    let from = e.cursor;
    while (from > 0 && e.chars[from - 1]! === " ") from--;
    while (from > 0 && e.chars[from - 1]! !== " ") from--;
    e.chars.splice(from as i64, (e.cursor - from) as i64);
    e.cursor = from;
  } else if (key === "up" || key === "down") {
    if (key === "up" && e.shown === 0) return "edit";
    if (key === "down" && e.shown >= history.length) return "edit";
    if (e.shown === history.length) e.draft = [...e.chars];
    e.shown = key === "up" ? e.shown - 1 : e.shown + 1;
    e.chars =
      e.shown === history.length ? [...e.draft] : [...history[e.shown]!];
    e.cursor = e.chars.length;
  } else if (key !== "none") {
    e.chars = [
      ...e.chars.slice(0, e.cursor as i64),
      key,
      ...e.chars.slice(e.cursor as i64),
    ];
    e.cursor++;
  }
  return "edit";
}

// The prompt and line drawn over the terminal's current line, the cursor put back where it is.
// ponytail: every character is taken as one column wide; wide and combining characters misplace the cursor.
export function rendered(prompt: string, e: Ref<Editing>): string {
  const back = e.chars.length - e.cursor;
  return `\r${prompt} ${e.chars.join("")}\x1b[K${back > 0 ? `\x1b[${back}D` : ""}`;
}

// The history file, or undefined when FISH_HISTORY is set empty.
export function historyFile(): string | undefined {
  const named = process.env.FISH_HISTORY;
  if (named !== undefined) return named === "" ? undefined : named;
  return join(homedir(), ".fishc_history");
}

// The history kept with a line just entered, the newest last: a blank line or one repeating the
// last isn't kept, and only the newest KEPT lines are.
export function remembered(history: Ref<string[]>, line: string): string[] {
  if (
    line.trim() === "" ||
    (history.length > 0 && history[history.length - 1]! === line)
  )
    return [...history];
  let out = [...history, line];
  if (out.length > KEPT) out = out.slice((out.length - KEPT) as i64);
  return out;
}

// Reads lines from standard input: edited a key at a time when it is a terminal, through `prompt`
// otherwise.
export class LineReader {
  terminal: boolean;
  history: string[];
  file: string | undefined;

  constructor() {
    const terminal = unsafe { isatty(0) } === 1 && unsafe { isatty(1) } === 1;
    this.terminal = terminal;
    this.history = [];
    this.file = terminal ? historyFile() : undefined;
    if (this.file !== undefined) {
      try {
        for (const line of readFileSync(this.file!, "utf8").split("\n"))
          this.history = remembered(this.history, line);
      } catch (_e) {}
    }
  }

  // The next line, or null once input ends.
  read(this: Mut<this>, label: string): string | null {
    if (!this.terminal) return prompt(label);
    let saved: u8[] = new Array(256).fill(0 as u8);
    if (unsafe { tcgetattr(0, mutPtrOf(saved[0])) } !== 0) return prompt(label);
    let raw = [...saved];
    unsafe {
      cfmakeraw(mutPtrOf(raw[0]));
    }
    unsafe {
      tcsetattr(0, 0, ptrOf(raw[0]));
    }
    const line = this.edited(label);
    unsafe {
      tcsetattr(0, 0, ptrOf(saved[0]));
    }
    if (line !== null) {
      const kept = remembered(this.history, line);
      if (
        kept.join("\n") !== this.history.join("\n") &&
        this.file !== undefined
      ) {
        try {
          writeFileSync(this.file!, kept.map((l) => `${l}\n`).join(""));
        } catch (_e) {}
      }
      this.history = kept;
    }
    return line;
  }

  // One line read in raw mode, each key drawn as it is pressed.
  edited(this: Ref<this>, label: string): string | null {
    let e: Editing = {
      chars: [],
      cursor: 0,
      shown: this.history.length,
      draft: [],
    };
    process.stdout.write(rendered(label, e));
    let pending: u8[] = [];
    let byte: u8[] = [0];
    while (true) {
      const n = unsafe { read(0, mutPtrOf(byte[0]), 1) };
      if (n <= 0) {
        process.stdout.write("\r\n");
        return null;
      }
      pending.push(byte[0]!);
      let found = keyOf(pending);
      while (found !== undefined) {
        pending = pending.slice(found.used as i64);
        const did = press(e, this.history, found.key);
        if (did === "done" || did === "cancel") {
          process.stdout.write(did === "cancel" ? "^C\r\n" : "\r\n");
          return did === "done" ? e.chars.join("") : "";
        }
        if (did === "end") {
          process.stdout.write("\r\n");
          return null;
        }
        found = keyOf(pending);
      }
      process.stdout.write(rendered(label, e));
    }
  }
}
