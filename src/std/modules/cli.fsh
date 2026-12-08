// Building blocks for command-line programs, imported as std:cli: prompts on the terminal.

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
  if (tty !== 1) throw new PromptError(`${what} needs a terminal to answer it, and standard input isn't one`);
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
