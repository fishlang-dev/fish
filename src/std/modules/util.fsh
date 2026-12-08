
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
type ParseArgsSpec = { name: string; short: string; text: boolean; multiple: boolean };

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
    return this.strings[i as usize].length === 0 ? null : this.strings[i as usize].clone();
  }

  flag(i: i64): boolean | null {
    const given: Ref<boolean[]> = this.flags[i as usize];
    return given.length === 0 ? null : given[given.length - 1];
  }

  flagList(i: i64): boolean[] | null {
    return this.flags[i as usize].length === 0 ? null : this.flags[i as usize].clone();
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
  integer(i: i64, flag: string, usage: string, required: boolean, min: i64, max: i64): i64 | null {
    return __argInteger(this.text(i), flag, usage, required, min, max);
  }

  integers(i: i64, flag: string, usage: string, min: i64, max: i64): i64[] {
    let out: i64[] = [];
    for (const g of this.strings[i as usize]) out.push(__argInteger(g, flag, usage, true, min, max)!);
    return out;
  }

  float(i: i64, flag: string, usage: string, required: boolean): f64 | null {
    return __argFloat(this.text(i), flag, usage, required);
  }

  floats(i: i64, flag: string, usage: string): f64[] {
    let out: f64[] = [];
    for (const g of this.strings[i as usize]) out.push(__argFloat(g, flag, usage, true)!);
    return out;
  }
}

function __argInteger(given: string | null, flag: string, usage: string, required: boolean, min: i64, max: i64): i64 | null {
  if (given === null) {
    if (required) __argsFailed("missing " + flag, usage);
    return null;
  }
  const text = given!;
  const n = /^[+-]?[0-9]+$/.test(text) ? parseInt(text) : null;
  if (n === null || n! < min || n! > max) __argsFailed(flag + " takes an integer from " + String(min) + " to " + String(max) + ", not '" + text + "'", usage);
  return n;
}

function __argFloat(given: string | null, flag: string, usage: string, required: boolean): f64 | null {
  if (given === null) {
    if (required) __argsFailed("missing " + flag, usage);
    return null;
  }
  const text = given!;
  const n = text.trim() === "" ? null : Number(text);
  if (n === null || Number.isNaN(n!)) __argsFailed(flag + " takes a number, not '" + text + "'", usage);
  return n;
}

function size(s: string): i64 {
  return s.length as i64;
}

function specAt(name: string, specs: Ref<ParseArgsSpec[]>): i64 {
  for (let i: usize = 0; i < specs.length; i++) if (specs[i].name === name) return i as i64;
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
  for (let i: i64 = 2; i < n; i++) all.push(unsafe { fromCString(fsh_rt_arg(i)) });
  return all;
}

// A JSON string of text with no control characters, as a message quotes an option.
function quoted(s: string): string {
  return "\"" + s.replaceAll("\\", "\\\\").replaceAll("\"", "\\\"") + "\"";
}

// The message, which leaves its last quote open.
function unknown(raw: string, allowPositionals: boolean): ParseArgsError {
  const hint = allowPositionals ? ". To specify a positional argument starting with a '-', place it at the end of the command after '--', as in '-- " + quoted(raw) : "";
  return new ParseArgsError("ERR_PARSE_ARGS_UNKNOWN_OPTION", "Unknown option '" + raw + "'" + hint);
}

// One option met in the arguments, checked as strict mode checks it, then stored.
function option(p: Mut<ParsedArgs>, specs: Ref<ParseArgsSpec[]>, given: string, raw: string, value: string | null, inline: boolean, allowPositionals: boolean, allowNegative: boolean): void throws ParseArgsError {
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
  if (spec.text && value === null) throw new ParseArgsError("ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "Option '" + both + " <value>' argument missing");
  if (!spec.text && value !== null) throw new ParseArgsError("ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "Option '" + both + "' does not take an argument");
  if (value !== null && !inline && size(value) > 1 && value.startsWith("-")) {
    const example = raw.startsWith("--") ? "'" + raw + "=-XYZ'" : "'--" + name + "=-XYZ' or '" + raw + "-XYZ'";
    throw new ParseArgsError("ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "Option '" + raw + "' argument is ambiguous.\nDid you forget to specify the option argument for '" + raw + "'?\nTo specify an option argument starting with a dash use " + example + ".");
  }
  // A value given again replaces the last unless the option takes several.
  if (value !== null && spec.multiple) p.strings[i as usize].push(value);
  else if (value !== null) p.strings[i as usize] = [value];
  else if (spec.multiple) p.flags[i as usize].push(!negated);
  else p.flags[i as usize] = [!negated];
}

function positional(p: Mut<ParsedArgs>, arg: string, allowPositionals: boolean): void throws ParseArgsError {
  if (!allowPositionals) throw new ParseArgsError("ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL", "Unexpected argument '" + arg + "'. This command does not take positional arguments");
  p.positionals.push(arg);
}

// A port of Node's parseArgs in strict mode. The checker writes each call's arguments from its
// options literal: the specs, and a builder giving the values typed from them.
export function parseArgs<V>(given: string[] | null, specs: ParseArgsSpec[], allowPositionals: boolean, allowNegative: boolean, build: (p: Ref<ParsedArgs>) => V): { values: V; positionals: string[] } throws ParseArgsError {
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
      option(p, specs, name, arg, value, false, allowPositionals, allowNegative);
      continue;
    }
    if (short && !takesText(longFor(arg.charAt(1), specs), specs)) {
      // -abc is -a -b -c, and a string option in it takes the rest, as -abfFILE is -a -b -fFILE.
      let expanded: string[] = [];
      for (let k: i64 = 1; k < n; k++) {
        const one = arg.charAt(k);
        if (!takesText(longFor(one, specs), specs) || k === n - 1) expanded.push("-" + one);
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
      option(p, specs, longFor(one, specs), "-" + one, arg.slice(2), true, allowPositionals, allowNegative);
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
        option(p, specs, name, arg, value, false, allowPositionals, allowNegative);
      } else {
        const eq = arg.indexOf("=");
        const name = arg.slice(2, eq);
        option(p, specs, name, "--" + name, arg.slice(eq + 1), true, allowPositionals, allowNegative);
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
  unsafe { fsh_rt_exit(code) };
  // The C call never returns.
  while (true) {}
}

// parseArgs<T>(): the usage line and its options, as the checker wrote them, after the program's name.
function __argsUsage(usage: string): string {
  const n = unsafe { fsh_rt_argc() };
  const path = n > 1 ? unsafe { fromCString(fsh_rt_arg(1)) } : "program";
  return "Usage: " + path.slice(path.lastIndexOf("/") + 1) + usage;
}

function __argsFailed(message: string, usage: string): never {
  console.error("error: " + message + "\n\n" + __argsUsage(usage));
  unsafe { fsh_rt_exit(2) };
  // The C call never returns.
  while (true) {}
}

// What parseArgs<T>() is rewritten to: -h or --help before any "--" prints the usage and ends the
// program with 0, and an argument the options don't take, its message and the usage, with 2.
function __typedArgs<V>(usage: string, run: () => V throws ParseArgsError): V {
  for (const a of programArgs()) {
    if (a === "--") break;
    if (a === "-h" || a === "--help") {
      console.log(__argsUsage(usage));
      __argsExit(0);
    }
  }
  let message = "";
  try {
    return run();
  } catch (e) {
    message = e.message;
  }
  console.error("error: " + message + "\n\n" + __argsUsage(usage));
  unsafe { fsh_rt_exit(2) };
  // The C call never returns.
  while (true) {}
}

// Node's own pattern for CSI sequences, OSC ones ended by BEL, ESC \ or ST, and single-ESC ones.
export function stripVTControlCharacters(str: string): string {
  return str.replace(/[\u001B\u009B][[\]()#;?]*(?:(?:(?:(?:;[-a-zA-Z\d\/\#&.:=?%@~_]+)*|[a-zA-Z\d]+(?:;[-a-zA-Z\d\/\#&.:=?%@~_]*)*)?(?:\u0007|\u001B\\|\u009C))|(?:(?:\d{1,4}(?:;\d{0,4})*)?[\dA-PR-TZcf-ntqry=><~]))/g, "");
}

