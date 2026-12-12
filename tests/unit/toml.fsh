// std:toml and the TOML 1.0 parser it shares with fish.toml: the parser's values in process, and
// parseToml<T>(readText(path)) read while compiling in a package whose fish.toml lists the file.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  tomlDocument,
  TomlDatetime,
  TomlFloat,
  type TomlValue,
} from "../../src/toml.fsh";
import { built, fishc, removed, same, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// A value written out: strings as JSON, floats and date-times tagged, tables as { k = v } in order.
function shown(v: Ref<TomlValue>): string {
  if (typeof v === "string") return JSON.stringify(v);
  if (typeof v === "boolean") return `${v}`;
  if (v instanceof TomlFloat) return `float ${v.value}`;
  if (v instanceof TomlDatetime) return `${v.kind} ${v.text}`;
  if (v instanceof Map) {
    let parts: string[] = [];
    for (const [k, e] of v.entries())
      parts.push(`${k} = ${shown(e.value.value)}`);
    return `{${parts.join(", ")}}`;
  }
  if (Array.isArray(v)) {
    let parts: string[] = [];
    for (const e of v) parts.push(shown(e.value));
    return `[${parts.join(", ")}]`;
  }
  return `${v}`;
}

// The document `src` gives, or the error it is refused with.
function doc(src: string): string {
  try {
    const d: TomlValue = tomlDocument(src);
    return shown(d);
  } catch (e) {
    return `error: ${e.message}`;
  }
}

test("TOML 1.0's numbers, date-times and strings are read", () => {
  same(
    doc(`a = 0xff\nb = 0o17\nc = 0b101\nd = 1_000\ne = -0\n`),
    "{a = 255, b = 15, c = 5, d = 1000, e = 0}",
    "integers",
  );
  same(
    doc(`a = 1e3\nb = -inf\nc = 6.626e-34\nd = 1.5_0\n`),
    "{a = float 1000, b = float -Infinity, c = float 6.626e-34, d = float 1.5}",
    "floats",
  );
  same(
    doc(
      `a = 1979-05-27T07:32:00Z\nb = 1979-05-27 07:32:00-08:00\nc = 1979-05-27T07:32:00.999\nd = 1979-05-27\ne = 07:32:00\n`,
    ),
    "{a = offset date-time 1979-05-27T07:32:00Z, b = offset date-time 1979-05-27 07:32:00-08:00, c = local date-time 1979-05-27T07:32:00.999, d = local date 1979-05-27, e = local time 07:32:00}",
    "date-times",
  );
  same(
    doc(`a = """\nx\\\n  y"""\nb = '''q''r'''\nc = """a""""\nd = 'C:\\x'\n`),
    `{a = "xy", b = "q''r", c = "a\\"", d = "C:\\\\x"}`,
    "strings",
  );
  same(
    doc(`a = 01\n`),
    "error: '01' isn't a TOML value; a string goes in quotes",
    "a leading zero",
  );
  same(
    doc(`a = 2021-02-29\n`),
    "error: '2021-02-29' isn't a date or time that exists",
    "a day February hasn't",
  );
  same(
    doc(`a = 0x_1\n`),
    "error: '0x_1' isn't a TOML value; a string goes in quotes",
    "an underscore after the prefix",
  );
  same(
    doc(`a = """x""""""\n`),
    "error: three quotes in a row end a multi-line string; escape one of them",
    "six quotes",
  );
  same(
    doc(`a = "\u0001"\n`),
    "error: a string holds this control character as an escape, such as \\u0000",
    "a control character",
  );
});

test("tables nest as TOML has them, arrays of tables each with their own sub-tables", () => {
  same(
    doc(
      `[[fruit]]\nname = "apple"\n[fruit.physical]\ncolor = "red"\n[[fruit.variety]]\nname = "rd"\n[[fruit]]\nname = "banana"\n[fruit.physical]\ncolor = "yellow"\n`,
    ),
    `{fruit = [{name = "apple", physical = {color = "red"}, variety = [{name = "rd"}]}, {name = "banana", physical = {color = "yellow"}}]}`,
    "arrays of tables",
  );
  same(
    doc(`[a.b]\nc = 1\n[a]\nd = 2\n`),
    "{a = {d = 2, b = {c = 1}}}",
    "a super-table after its sub-table",
  );
  same(
    doc(`[fruit]\napple.color = "red"\n[fruit.apple.texture]\nsmooth = true\n`),
    `{fruit = {apple = {color = "red", texture = {smooth = true}}}}`,
    "a sub-table below a dotted key's table",
  );
  same(
    doc(`a = { b.c = 1, b.d = 2, e = "f" }\n[[p]]\nq.r = 1\n`),
    `{a = {b = {c = 1, d = 2}, e = "f"}, p = [{q = {r = 1}}]}`,
    "dotted keys in an inline table and in an array of tables",
  );
  same(
    doc(`a = { b = { c = 1 }, b.d = 2 }\n`),
    "error: 'b' has a value already, so it can't hold keys",
    "an inline table extended",
  );
  same(
    doc(`[[a]]\n[a]\n`),
    "error: the table [a] is given twice",
    "an array of tables then a table",
  );
});

test(
  "parseToml<T>(readText(path)) reads the file while compiling, and a bad one fails the build",
  () => {
    const dir = scratch("fish-toml-");
    write(
      join(dir, "fish.toml"),
      '[package]\nname = "t"\nversion = "0.1.0"\n\n[comptime]\nreads = ["*.toml"]\n',
    );
    write(join(dir, "app.toml"), '[server]\nhost = "localhost"\nport = 8080\n');
    const source = `import { readText } from "std:comptime";
import { parseToml } from "std:toml";

type Config = { server: { host: string; port: u16 } };
const CONFIG = parseToml<Config>(readText("app.toml"));

function main() {
  console.log(CONFIG.server.host, CONFIG.server.port);
}
`;
    const binary = built(dir, "main", source);
    // The file is gone once the binary is built: the binary holds what was read.
    write(join(dir, "app.toml"), "");
    const ran = spawnSync(binary, []);
    same(
      text(ran.stdout) + text(ran.stderr),
      "localhost 8080\n",
      "the binary's output",
    );
    write(
      join(dir, "app.toml"),
      '[server]\nhost = "localhost"\nport = "8080"\n',
    );
    const failed = fishc(dir, [
      "build",
      join(dir, "main.fsh"),
      "-o",
      join(dir, "main"),
    ]);
    assert(
      failed.err.includes(
        `'app.toml': server.port: expected an integer from 0 to 65535, got "8080"`,
      ),
      `the failed build:\n${failed.err}`,
    );
    removed(dir);
  },
  { timeout: 60_000 },
);
