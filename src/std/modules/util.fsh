import type { WriteStream } from "std:process";

export function format(...args: string[]): string {
  return args.join(" ");
}

export function inspect(...args: string[]): string {
  return args.join(" ");
}

export function isDeepStrictEqual(...args: string[]): boolean {
  return args.length === 0;
}

declare function fsh_rt_argc(): i64;
declare function fsh_rt_arg(i: i64): Ptr<u8>;

// An option of the call's literal, as the checker gives it: its long name, its short one or "",
// whether it takes a string, and whether it may be given more than once.
type ParseArgsSpec = {
  name: string;
  short: string;
  text: boolean;
  multiple: boolean;
};

// What the arguments gave each option, by its place among the specs, for the checker's builder
// of the typed values to read.
class ParsedArgs {
  strings: string[][] = [];
  flags: boolean[][] = [];
  positionals: string[] = [];

  text(i: i64): string | null {
    const given: Ref<string[]> = this.strings[i as usize];
    return given.length === 0 ? null : given[given.length - 1];
  }

  texts(i: i64): string[] | null {
    return this.strings[i as usize].length === 0
      ? null
      : this.strings[i as usize].clone();
  }

  flag(i: i64): boolean | null {
    const given: Ref<boolean[]> = this.flags[i as usize];
    return given.length === 0 ? null : given[given.length - 1];
  }

  flagList(i: i64): boolean[] | null {
    return this.flags[i as usize].length === 0
      ? null
      : this.flags[i as usize].clone();
  }

  textOr(i: i64, fallback: string): string {
    return this.text(i) ?? fallback;
  }

  textsOr(i: i64, fallback: string[]): string[] {
    return this.texts(i) ?? fallback;
  }

  flagOr(i: i64, fallback: boolean): boolean {
    return this.flag(i) ?? fallback;
  }

  flagListOr(i: i64, fallback: boolean[]): boolean[] {
    return this.flagList(i) ?? fallback;
  }

  // parseArgs<T>()'s reads, which end the program with the usage on a missing or bad value.
  textGiven(i: i64, flag: string, usage: string): string {
    const given = this.text(i);
    if (given === null) __argsFailed("missing " + flag, usage);
    return given!;
  }

  // An integer option's value, in the field's type's range, written in decimal.
  integer(
    i: i64,
    flag: string,
    usage: string,
    required: boolean,
    min: i64,
    max: i64,
  ): i64 | null {
    return __argInteger(this.text(i), flag, usage, required, min, max);
  }

  integers(i: i64, flag: string, usage: string, min: i64, max: i64): i64[] {
    let out: i64[] = [];
    for (const g of this.strings[i as usize])
      out.push(__argInteger(g, flag, usage, true, min, max)!);
    return out;
  }

  float(i: i64, flag: string, usage: string, required: boolean): f64 | null {
    return __argFloat(this.text(i), flag, usage, required);
  }

  floats(i: i64, flag: string, usage: string): f64[] {
    let out: f64[] = [];
    for (const g of this.strings[i as usize])
      out.push(__argFloat(g, flag, usage, true)!);
    return out;
  }
}

function __argInteger(
  given: string | null,
  flag: string,
  usage: string,
  required: boolean,
  min: i64,
  max: i64,
): i64 | null {
  if (given === null) {
    if (required) __argsFailed("missing " + flag, usage);
    return null;
  }
  const text = given!;
  const n = /^[+-]?[0-9]+$/.test(text) ? parseInt(text) : null;
  if (n === null || n! < min || n! > max)
    __argsFailed(
      flag +
        " takes an integer from " +
        String(min) +
        " to " +
        String(max) +
        ", not '" +
        text +
        "'",
      usage,
    );
  return n;
}

function __argFloat(
  given: string | null,
  flag: string,
  usage: string,
  required: boolean,
): f64 | null {
  if (given === null) {
    if (required) __argsFailed("missing " + flag, usage);
    return null;
  }
  const text = given!;
  const n = text.trim() === "" ? null : Number(text);
  if (n === null || Number.isNaN(n!))
    __argsFailed(flag + " takes a number, not '" + text + "'", usage);
  return n;
}

function size(s: string): i64 {
  return s.length as i64;
}

function specAt(name: string, specs: Ref<ParseArgsSpec[]>): i64 {
  for (let i: usize = 0; i < specs.length; i++)
    if (specs[i].name === name) return i as i64;
  return -1;
}

function longFor(short: string, specs: Ref<ParseArgsSpec[]>): string {
  for (const s of specs) if (s.short === short) return s.name;
  return short;
}

function takesText(name: string, specs: Ref<ParseArgsSpec[]>): boolean {
  const i = specAt(name, specs);
  return i >= 0 && specs[i as usize].text;
}

// The program's arguments, process.argv after the two paths it starts with: the runtime's
// and the script's.
function programArgs(): string[] {
  let all: string[] = [];
  const n = unsafe { fsh_rt_argc() };
  for (let i: i64 = 2; i < n; i++)
    all.push(unsafe { fromCString(fsh_rt_arg(i)) });
  return all;
}

// A JSON string of text with no control characters, as a message quotes an option.
function quoted(s: string): string {
  return '"' + s.replaceAll("\\", "\\\\").replaceAll('"', '\\"') + '"';
}

// The message, which leaves its last quote open.
function unknown(raw: string, allowPositionals: boolean): ParseArgsError {
  const hint = allowPositionals
    ? ". To specify a positional argument starting with a '-', place it at the end of the command after '--', as in '-- " +
      quoted(raw)
    : "";
  return new ParseArgsError(
    "ERR_PARSE_ARGS_UNKNOWN_OPTION",
    "Unknown option '" + raw + "'" + hint,
  );
}

// One option met in the arguments, checked as strict mode checks it, then stored.
function option(
  p: Mut<ParsedArgs>,
  specs: Ref<ParseArgsSpec[]>,
  given: string,
  raw: string,
  value: string | null,
  inline: boolean,
  allowPositionals: boolean,
  allowNegative: boolean,
): void throws ParseArgsError {
  let name = given;
  let negated = false;
  if (allowNegative && name.startsWith("no-")) {
    const i = specAt(name.slice(3), specs);
    if (i >= 0 && !specs[i as usize].text) {
      name = name.slice(3);
      negated = true;
    }
  }
  const i = specAt(name, specs);
  if (i < 0) throw unknown(raw, allowPositionals);
  const spec: Ref<ParseArgsSpec> = specs[i as usize];
  const both = (spec.short === "" ? "" : "-" + spec.short + ", ") + "--" + name;
  if (spec.text && value === null)
    throw new ParseArgsError(
      "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
      "Option '" + both + " <value>' argument missing",
    );
  if (!spec.text && value !== null)
    throw new ParseArgsError(
      "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
      "Option '" + both + "' does not take an argument",
    );
  if (value !== null && !inline && size(value) > 1 && value.startsWith("-")) {
    const example = raw.startsWith("--")
      ? "'" + raw + "=-XYZ'"
      : "'--" + name + "=-XYZ' or '" + raw + "-XYZ'";
    throw new ParseArgsError(
      "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
      "Option '" +
        raw +
        "' argument is ambiguous.\nDid you forget to specify the option argument for '" +
        raw +
        "'?\nTo specify an option argument starting with a dash use " +
        example +
        ".",
    );
  }
  // A value given again replaces the last unless the option takes several.
  if (value !== null && spec.multiple) p.strings[i as usize].push(value);
  else if (value !== null) p.strings[i as usize] = [value];
  else if (spec.multiple) p.flags[i as usize].push(!negated);
  else p.flags[i as usize] = [!negated];
}

function positional(
  p: Mut<ParsedArgs>,
  arg: string,
  allowPositionals: boolean,
): void throws ParseArgsError {
  if (!allowPositionals)
    throw new ParseArgsError(
      "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
      "Unexpected argument '" +
        arg +
        "'. This command does not take positional arguments",
    );
  p.positionals.push(arg);
}

// A port of Node's parseArgs in strict mode. The checker writes each call's arguments from its
// options literal: the specs, and a builder giving the values typed from them.
export function parseArgs<V>(
  given: string[] | null,
  specs: ParseArgsSpec[],
  allowPositionals: boolean,
  allowNegative: boolean,
  build: (p: Ref<ParsedArgs>) => V,
): { values: V; positionals: string[] } throws ParseArgsError {
  let p = new ParsedArgs();
  for (const _ of specs) {
    p.strings.push([]);
    p.flags.push([]);
  }
  let rest = given ?? programArgs();
  let at: usize = 0;
  while (at < rest.length) {
    const arg = rest[at];
    at++;
    const next: string | null = at < rest.length ? rest[at] : null;
    const n = size(arg);
    if (arg === "--") {
      for (; at < rest.length; at++) positional(p, rest[at], allowPositionals);
      break;
    }
    const short = n >= 2 && arg.charAt(0) === "-" && arg.charAt(1) !== "-";
    if (short && n === 2) {
      const name = longFor(arg.charAt(1), specs);
      let value: string | null = null;
      if (takesText(name, specs) && next !== null) {
        value = next;
        at++;
      }
      option(
        p,
        specs,
        name,
        arg,
        value,
        false,
        allowPositionals,
        allowNegative,
      );
      continue;
    }
    if (short && !takesText(longFor(arg.charAt(1), specs), specs)) {
      // -abc is -a -b -c, and a string option in it takes the rest, as -abfFILE is -a -b -fFILE.
      let expanded: string[] = [];
      for (let k: i64 = 1; k < n; k++) {
        const one = arg.charAt(k);
        if (!takesText(longFor(one, specs), specs) || k === n - 1)
          expanded.push("-" + one);
        else {
          expanded.push("-" + arg.slice(k));
          break;
        }
      }
      for (; at < rest.length; at++) expanded.push(rest[at]);
      rest = expanded;
      at = 0;
      continue;
    }
    if (short) {
      const one = arg.charAt(1);
      option(
        p,
        specs,
        longFor(one, specs),
        "-" + one,
        arg.slice(2),
        true,
        allowPositionals,
        allowNegative,
      );
      continue;
    }
    if (n > 2 && arg.startsWith("--")) {
      // An "=" past the third character marks a value, which starts after the first.
      if (arg.indexOf("=", 3) < 0) {
        const name = arg.slice(2);
        let value: string | null = null;
        if (takesText(name, specs) && next !== null) {
          value = next;
          at++;
        }
        option(
          p,
          specs,
          name,
          arg,
          value,
          false,
          allowPositionals,
          allowNegative,
        );
      } else {
        const eq = arg.indexOf("=");
        const name = arg.slice(2, eq);
        option(
          p,
          specs,
          name,
          "--" + name,
          arg.slice(eq + 1),
          true,
          allowPositionals,
          allowNegative,
        );
      }
      continue;
    }
    positional(p, arg, allowPositionals);
  }
  const values = build(p);
  return { values, positionals: p.positionals };
}

declare function fsh_rt_exit(code: i64): void;

function __argsExit(code: i64): never {
  unsafe {
    fsh_rt_exit(code);
  }
  // The C call never returns.
  while (true) {}
}

// The program's name, as its path's last part.
function __argsProgram(): string {
  const n = unsafe { fsh_rt_argc() };
  const path = n > 1 ? unsafe { fromCString(fsh_rt_arg(1)) } : "program";
  return path.slice(path.lastIndexOf("/") + 1);
}

// parseArgs<T>(): the usage line and its options, as the checker wrote them, after the program's name.
function __argsUsage(usage: string): string {
  return "Usage: " + __argsProgram() + usage;
}

// parseArgs<T>()'s --completions <shell> and --man, as the program's first argument: the script
// or page the checker wrote, bash, zsh, fish and man in that order, with the program's name put
// in. Nothing when `scripts` is empty, as it is after a command's name.
function __argsScripts(
  usage: string,
  scripts: Ref<string[]>,
  args: Ref<string[]>,
): void {
  if (scripts.length === 0 || args.length === 0) return;
  const first = args[0];
  let shell = "";
  if (first === "--man") shell = "man";
  else if (first === "--completions") shell = args.length > 1 ? args[1] : "";
  else if (first.startsWith("--completions=")) shell = first.slice(14);
  else return;
  const at = ["bash", "zsh", "fish", "man"].indexOf(shell);
  if (at < 0) __argsFailed("--completions takes bash, zsh or fish", usage);
  const name = __argsProgram();
  const func = name.replace(/[^A-Za-z0-9_]/g, "_");
  console.log(
    scripts[at as usize]
      .replaceAll("@PROG@", name)
      .replaceAll("@FUNC@", func)
      .trimEnd(),
  );
  __argsExit(0);
}

function __argsFailed(message: string, usage: string): never {
  console.error("error: " + message + "\n\n" + __argsUsage(usage));
  unsafe {
    fsh_rt_exit(2);
  }
  // The C call never returns.
  while (true) {}
}

// What parseArgs<T>() is rewritten to: -h or --help before any "--" prints the usage and ends the
// program with 0, and an argument the options don't take, its message and the usage, with 2.
// `given` is null for the program's own arguments, or those after a command's name.
function __typedArgs<V>(
  usage: string,
  given: string[] | null,
  scripts: string[],
  run: (args: string[]) => V throws ParseArgsError,
): V {
  const args = given ?? programArgs();
  __argsScripts(usage, scripts, args);
  for (const a of args) {
    if (a === "--") break;
    if (a === "-h" || a === "--help") {
      console.log(__argsUsage(usage));
      __argsExit(0);
    }
  }
  let message = "";
  try {
    return run(args);
  } catch (e) {
    message = e.message;
  }
  console.error("error: " + message + "\n\n" + __argsUsage(usage));
  unsafe {
    fsh_rt_exit(2);
  }
  // The C call never returns.
  while (true) {}
}

// parseArgs<T>() over a union of commands: the first argument names the command, and `run` reads
// the rest as that command's options. -h or --help in its place prints the commands.
function __typedCommand<V>(
  usage: string,
  names: string[],
  scripts: string[],
  run: (i: i64, rest: string[]) => V,
): V {
  let rest = programArgs();
  __argsScripts(usage, scripts, rest);
  if (rest.length === 0) __argsFailed("missing command", usage);
  const first = rest[0];
  if (first === "-h" || first === "--help") {
    console.log(__argsUsage(usage));
    __argsExit(0);
  }
  const i = names.indexOf(first);
  if (i < 0) __argsFailed("unknown command '" + first + "'", usage);
  rest.shift();
  return run(i as i64, rest);
}

// Node's own pattern for CSI sequences, OSC ones ended by BEL, ESC \ or ST, and single-ESC ones.
export function stripVTControlCharacters(str: string): string {
  return str.replace(
    /[\u001B\u009B][[\]()#;?]*(?:(?:(?:(?:;[-a-zA-Z\d\/\#&.:=?%@~_]+)*|[a-zA-Z\d]+(?:;[-a-zA-Z\d\/\#&.:=?%@~_]*)*)?(?:\u0007|\u001B\\|\u009C))|(?:(?:\d{1,4}(?:;\d{0,4})*)?[\dA-PR-TZcf-ntqry=><~]))/g,
    "",
  );
}

// The style names Node's inspect.colors has, its aliases among them, and none, which adds nothing.
export type StyleFormat =
  | "reset"
  | "bold"
  | "dim"
  | "italic"
  | "underline"
  | "blink"
  | "inverse"
  | "hidden"
  | "strikethrough"
  | "doubleunderline"
  | "black"
  | "red"
  | "green"
  | "yellow"
  | "blue"
  | "magenta"
  | "cyan"
  | "white"
  | "bgBlack"
  | "bgRed"
  | "bgGreen"
  | "bgYellow"
  | "bgBlue"
  | "bgMagenta"
  | "bgCyan"
  | "bgWhite"
  | "framed"
  | "overlined"
  | "gray"
  | "redBright"
  | "greenBright"
  | "yellowBright"
  | "blueBright"
  | "magentaBright"
  | "cyanBright"
  | "whiteBright"
  | "bgGray"
  | "bgRedBright"
  | "bgGreenBright"
  | "bgYellowBright"
  | "bgBlueBright"
  | "bgMagentaBright"
  | "bgCyanBright"
  | "bgWhiteBright"
  | "grey"
  | "blackBright"
  | "bgGrey"
  | "bgBlackBright"
  | "faint"
  | "crossedout"
  | "strikeThrough"
  | "crossedOut"
  | "conceal"
  | "swapColors"
  | "swapcolors"
  | "doubleUnderline"
  | "none";

const STYLE_NAMES = [
  "reset",
  "bold",
  "dim",
  "italic",
  "underline",
  "blink",
  "inverse",
  "hidden",
  "strikethrough",
  "doubleunderline",
  "black",
  "red",
  "green",
  "yellow",
  "blue",
  "magenta",
  "cyan",
  "white",
  "bgBlack",
  "bgRed",
  "bgGreen",
  "bgYellow",
  "bgBlue",
  "bgMagenta",
  "bgCyan",
  "bgWhite",
  "framed",
  "overlined",
  "gray",
  "redBright",
  "greenBright",
  "yellowBright",
  "blueBright",
  "magentaBright",
  "cyanBright",
  "whiteBright",
  "bgGray",
  "bgRedBright",
  "bgGreenBright",
  "bgYellowBright",
  "bgBlueBright",
  "bgMagentaBright",
  "bgCyanBright",
  "bgWhiteBright",
  "grey",
  "blackBright",
  "bgGrey",
  "bgBlackBright",
  "faint",
  "crossedout",
  "strikeThrough",
  "crossedOut",
  "conceal",
  "swapColors",
  "swapcolors",
  "doubleUnderline",
];
// Each name's opening and closing SGR codes, in pairs, in the names' order.
const STYLE_CODES: i64[] = [
  0, 0, 1, 22, 2, 22, 3, 23, 4, 24, 5, 25, 7, 27, 8, 28, 9, 29, 21, 24, 30, 39,
  31, 39, 32, 39, 33, 39, 34, 39, 35, 39, 36, 39, 37, 39, 40, 49, 41, 49, 42,
  49, 43, 49, 44, 49, 45, 49, 46, 49, 47, 49, 51, 54, 53, 55, 90, 39, 91, 39,
  92, 39, 93, 39, 94, 39, 95, 39, 96, 39, 97, 39, 100, 49, 101, 49, 102, 49,
  103, 49, 104, 49, 105, 49, 106, 49, 107, 49, 90, 39, 90, 39, 100, 49, 100, 49,
  2, 22, 9, 29, 9, 29, 9, 29, 8, 28, 7, 27, 7, 27, 21, 24,
];

declare function isatty(fd: i32): i32;

function envSet(name: string): boolean {
  return process.env[name] !== null;
}

function envText(name: string): string {
  return process.env[name] ?? "";
}

// Node's getColorDepth() > 2 for a POSIX host: whether the environment says the terminal shows
// more than two colors.
function manyColors(): boolean {
  if (envSet("FORCE_COLOR")) {
    const forced = envText("FORCE_COLOR");
    return (
      forced === "" ||
      forced === "1" ||
      forced === "true" ||
      forced === "2" ||
      forced === "3"
    );
  }
  if (
    envText("NODE_DISABLE_COLORS") !== "" ||
    envText("NO_COLOR") !== "" ||
    envText("TERM") === "dumb"
  )
    return false;
  if (envText("TMUX") !== "") return true;
  if (envSet("TF_BUILD") && envSet("AGENT_NAME")) return true;
  if (envSet("CI")) {
    for (const ci of [
      "APPVEYOR",
      "BUILDKITE",
      "CIRCLECI",
      "DRONE",
      "GITEA_ACTIONS",
      "GITHUB_ACTIONS",
      "GITLAB_CI",
      "TRAVIS",
    ])
      if (envSet(ci)) return true;
    return envText("CI_NAME") === "codeship";
  }
  if (envSet("TEAMCITY_VERSION"))
    return /^(9\.(0*[1-9]\d*)\.|\d{2,}\.)/.test(envText("TEAMCITY_VERSION"));
  const program = envText("TERM_PROGRAM");
  if (
    program === "iTerm.app" ||
    program === "HyperTerm" ||
    program === "MacTerm" ||
    program === "Apple_Terminal"
  )
    return true;
  const term = envText("TERM");
  if (term.includes("truecolor")) return true;
  const lower = term.toLowerCase();
  if (
    [
      "eterm",
      "cons25",
      "console",
      "cygwin",
      "dtterm",
      "gnome",
      "hurd",
      "jfbterm",
      "konsole",
      "kterm",
      "mlterm",
      "mosh",
      "putty",
      "st",
      "rxvt-unicode-24bit",
      "terminator",
      "xterm-kitty",
    ].includes(lower)
  )
    return true;
  if (
    /ansi|color|linux|direct|^con[0-9]*x[0-9]|^rxvt|^screen|^xterm|^vt100|^vt220/.test(
      lower,
    )
  )
    return true;
  return envText("COLORTERM") !== "";
}

// Each reset of a style inside the text, short of its end, opens the style again, so an inner
// styled span doesn't end the outer one; bold and dim, which share a reset, keep the reset too.
function reopened(text: string, open: i64, close: i64): string {
  const reset = "\u001b[" + String(close) + "m";
  const again =
    (open === 1 || open === 2 ? reset : "") + "\u001b[" + String(open) + "m";
  let out = "";
  let from: i64 = 0;
  let at = text.indexOf(reset);
  while (at >= 0) {
    const end = at + size(reset);
    out += text.slice(from, at) + (end < size(text) ? again : reset);
    from = end;
    at = text.indexOf(reset, from);
  }
  return out + text.slice(from);
}

// Node's util.styleText: the text inside the format's SGR codes, or as it is when the stream
// wouldn't show color, as FORCE_COLOR, NO_COLOR, TERM and whether it's a terminal decide.
export function styleText(
  format: StyleFormat | StyleFormat[],
  text: string,
  options?: { validateStream?: boolean; stream?: WriteStream },
): string {
  if (options?.validateStream ?? true) {
    const fd = options?.stream?.fd ?? 1;
    let tty: i32 = 0;
    unsafe {
      tty = isatty(fd);
    }
    if (!(envSet("FORCE_COLOR") ? manyColors() : tty === 1 && manyColors()))
      return text;
  }
  let codes: i64[] = [];
  const names: StyleFormat[] = typeof format === "string" ? [format] : format;
  for (const name of names) {
    if (name === "none") continue;
    const at = STYLE_NAMES.indexOf(name);
    codes.push(STYLE_CODES[(at * 2) as usize]);
    codes.push(STYLE_CODES[(at * 2 + 1) as usize]);
  }
  let open = "";
  let inner = text;
  let close = "";
  for (let i: usize = 0; i < codes.length; i += 2) {
    open += "\u001b[" + String(codes[i]) + "m";
    inner = reopened(inner, codes[i], codes[i + 1]);
    close = "\u001b[" + String(codes[i + 1]) + "m" + close;
  }
  return open + inner + close;
}
