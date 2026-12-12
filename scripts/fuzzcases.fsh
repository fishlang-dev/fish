// The calls scripts/stdfuzz.fsh makes of std, and how it compares what fishc and Bun print for
// them. A call is a template, a few statements printing one result with `{pool}` holes, each hole
// filled from that pool's values at random. Where std declares an API in Fish (Date and URL in
// src/std, the string methods in the checker's table) the templates are read from those
// declarations; arrays, JSON and numbers are checker built-ins with no typed declaration, so
// theirs are written out here.

// Park and Miller's minimal standard generator: its products stay below 2^47, so no step
// overflows, and one seed gives one sequence on every machine.
export class Rng {
  state: i64;

  constructor(seed: i64) {
    const s = seed % 2147483646;
    this.state = (s < 0 ? -s : s) + 1;
  }

  below(this: Mut<this>, n: i64): i64 {
    this.state = (this.state * 48271) % 2147483647;
    return this.state % n;
  }
}

// One kind of call: its name, as `<area>.<member>`, and the statements making it.
export type Template = { call: string; body: string };

// A template with its holes filled.
export type Case = { call: string; body: string };

// The values each hole takes, as source text that is both Fish and TypeScript.
export function pools(): Map<string, string[]> {
  let m = new Map<string, string[]>();
  m.set("text", [
    '""',
    '"abc"',
    '"Hello, World"',
    '"  padded  "',
    '"a,b,,c"',
    '"aaa"',
    '"ÄÖÜß"',
    '"İstanbul"',
    '"ﬃ"',
    '"e\\u0301"',
    '"😀x😀"',
    '"\\t\\n x"',
    '"123"',
    '"-1.5e3"',
    '"0x1F"',
    '"NFC"',
    '"NFD"',
    '"NFKC"',
    '"b"',
    '","',
    '" "',
    '"$&"',
    '"a"',
  ]);
  m.set("int", [
    "0",
    "1",
    "2",
    "3",
    "5",
    "10",
    "100",
    "-1",
    "-2",
    "-100",
    "2147483648",
    "-9007199254740991",
  ]);
  m.set("size", ["0", "1", "2", "3", "5", "10"]);
  m.set("float", [
    "0.0",
    "-0.0",
    "1.5",
    "-2.5",
    "0.5",
    "2.5",
    "0.1",
    "1.005",
    "4.35",
    "123.456",
    "1e21",
    "1e-7",
    "-1e-7",
    "5e-324",
    "1.7976931348623157e308",
    "1000000.0",
    "Number.NaN",
    "Number.POSITIVE_INFINITY",
  ]);
  m.set("digits", ["0", "1", "2", "5", "20"]);
  m.set("precision", ["1", "2", "5", "21"]);
  m.set("radix", ["2", "8", "10", "16", "36"]);
  m.set("bool", ["true", "false"]);
  m.set("arr", [
    "[]",
    "[3, 1, 2]",
    "[1, 2, 3, 4, 5]",
    "[10, 9, 1, 100]",
    "[-1, 0, -1]",
    "[2, 2, 2]",
  ]);
  m.set("number", [
    '"42"',
    '" 42 "',
    '"4.2e1"',
    '"0x2A"',
    '"-0"',
    '"1_000"',
    '"12px"',
    '""',
    '"Infinity"',
    '".5"',
    '"abc"',
    '"0b101"',
  ]);
  m.set("url", [
    '"https://user:pw@example.com:8080/a/../b?x=1&y=2#frag"',
    '"HTTP://EXAMPLE.com:80/"',
    '"https://a.com:443/%7Efoo/./bar"',
    '"file:///tmp/x y"',
    '"mailto:a@b.c"',
    '"https://例え.jp/パス"',
    '"relative/path"',
    '" https://x.com/?q=a+b&q=c "',
    '"http://[::1]:3000/p"',
    '"https://a.com/?=&a=1&a=2&b"',
    '"blob:https://a.com/uuid"',
    '"http://1.2.3.4.5/"',
    '"https://xn--nxasmq6b.com/"',
    '"javascript:alert(1)"',
    '"https://a.com/a%2fb?%zz"',
  ]);
  m.set("name", ['"a"', '"q"', '"x"', '""', '"b"']);
  m.set("ms", [
    "0",
    "-1",
    "1000000000000",
    "951782400000",
    "-62198755200000",
    "1733700000123",
    "253402300799999",
    "8640000000000000",
    "-8640000000000000",
  ]);
  m.set("dint", [
    "0",
    "1",
    "11",
    "12",
    "-1",
    "29",
    "31",
    "59",
    "60",
    "99",
    "100",
    "999",
    "1000",
    "2000",
    "-271821",
  ]);
  m.set("dtext", [
    '"2000-02-29"',
    '"2000-02-29T12:00:00Z"',
    '"2000-02-29T12:00:00.123+01:00"',
    '"Tue, 29 Feb 2000 12:00:00 GMT"',
    '"2000-13-01"',
    '"not a date"',
    '"+275760-09-13T00:00:00.000Z"',
    '"2024-01-01T24:00:00Z"',
    '"2024-06"',
    '"-000001-01-01T00:00:00Z"',
  ]);
  m.set("locale", ['"en-US"']);
  m.set("parse", [
    'JSON.parse<i64[]>("[1, 2, 3]")',
    'JSON.parse<i64[]>(" [ ] ")',
    'JSON.parse<i64[]>("[1,]")',
    'JSON.parse<i64[]>("[1e2]")',
    'JSON.parse<string>("\\"a\\\\u00e9\\\\n\\"")',
    'JSON.parse<string>("\\"\\\\ud83d\\\\ude00\\"")',
    "JSON.parse<string>(\"'x'\")",
    'JSON.parse<f64>("-0")',
    'JSON.parse<f64>("1e400")',
    'JSON.parse<f64>("01")',
    'JSON.parse<f64>("1.5")',
    'JSON.parse<boolean>("true")',
    'JSON.parse<boolean>("True")',
    'JSON.parse<string[]>("[\\"x\\", \\"y\\"]")',
    'JSON.parse<string[]>("[]")',
    'JSON.parse<i64>("9007199254740991")',
  ]);
  return m;
}

// The templates written out here, for the APIs the checker builds in.
export function builtinTemplates(): Template[] {
  let out: Template[] = [];
  const reads: [string, string][] = [
    ["at", "at({int})"],
    ["indexOf", "indexOf({int})"],
    ["lastIndexOf", "lastIndexOf({int})"],
    ["includes", "includes({int})"],
    ["join", "join()"],
    ["join", "join({text})"],
    ["slice", "slice({int})"],
    ["slice", "slice({int}, {int})"],
    ["concat", "concat({arr})"],
    ["toReversed", "toReversed()"],
    ["toSorted", "toSorted()"],
    ["toSorted", "toSorted((x, y) => y - x)"],
    ["with", "with({int}, {int})"],
    ["toSpliced", "toSpliced({int}, {size})"],
    ["map", "map((x) => x * 2)"],
    ["filter", "filter((x) => x > 1)"],
    ["some", "some((x) => x < 0)"],
    ["every", "every((x) => x > 0)"],
    ["find", "find((x) => x > 2)"],
    ["findIndex", "findIndex((x) => x > 2)"],
    ["findLast", "findLast((x) => x < 3)"],
    ["findLastIndex", "findLastIndex((x) => x < 3)"],
    ["reduce", "reduce((s, x) => s + x, 0)"],
    ["flatMap", "flatMap((x) => [x, x])"],
  ];
  for (const [name, call] of reads)
    out.push({
      call: `array.${name}`,
      body: `const a: i64[] = {arr};\nconsole.log(a.${call});`,
    });
  // In place: what the call gives, then the array it changed.
  const gives: [string, string][] = [
    ["pop", "pop()"],
    ["shift", "shift()"],
    ["splice", "splice({int}, {size})"],
  ];
  for (const [name, call] of gives)
    out.push({
      call: `array.${name}`,
      body: `let a: i64[] = {arr};\nconsole.log(a.${call});\nconsole.log(a);`,
    });
  // push and unshift give nothing in Fish, where JavaScript gives the new length.
  const changes: [string, string][] = [
    ["push", "push({int})"],
    ["unshift", "unshift({int})"],
    ["fill", "fill({int})"],
    ["fill", "fill({int}, {int})"],
    ["reverse", "reverse()"],
    ["sort", "sort()"],
    ["sort", "sort((x, y) => x - y)"],
    ["copyWithin", "copyWithin({int}, {int})"],
  ];
  for (const [name, call] of changes)
    out.push({
      call: `array.${name}`,
      body: `let a: i64[] = {arr};\na.${call};\nconsole.log(a);`,
    });
  const written: [string, string][] = [
    [
      "number.toFixed",
      "const x: f64 = {float};\nconsole.log(x.toFixed({digits}));",
    ],
    [
      "number.toPrecision",
      "const x: f64 = {float};\nconsole.log(x.toPrecision({precision}));",
    ],
    [
      "number.toExponential",
      "const x: f64 = {float};\nconsole.log(x.toExponential({digits}));",
    ],
    ["number.toString", "const x: f64 = {float};\nconsole.log(x.toString());"],
    [
      "number.toString",
      "const x: f64 = {float};\nconsole.log(x.toString({radix}));",
    ],
    [
      "number.toString",
      "const n: i64 = {int};\nconsole.log(n.toString({radix}));",
    ],
    ["number.String", "const x: f64 = {float};\nconsole.log(String(x));"],
    [
      "number.isInteger",
      "const x: f64 = {float};\nconsole.log(Number.isInteger(x));",
    ],
    [
      "number.isSafeInteger",
      "const x: f64 = {float};\nconsole.log(Number.isSafeInteger(x));",
    ],
    ["number.round", "const x: f64 = {float};\nconsole.log(Math.round(x));"],
    ["number.trunc", "const x: f64 = {float};\nconsole.log(Math.trunc(x));"],
    ["number.sign", "const x: f64 = {float};\nconsole.log(Math.sign(x));"],
    ["number.parseFloat", "console.log(parseFloat({number}));"],
    ["number.parseInt", "console.log(parseInt({number}));"],
    ["number.parseInt", "console.log(parseInt({number}, {radix}));"],
    ["json.stringify", "console.log(JSON.stringify({text}));"],
    [
      "json.stringify",
      "const x: f64 = {float};\nconsole.log(JSON.stringify(x));",
    ],
    [
      "json.stringify",
      "const a: i64[] = {arr};\nconsole.log(JSON.stringify(a));",
    ],
    [
      "json.stringify",
      "const a: i64[] = {arr};\nconsole.log(JSON.stringify(a, null, {size}));",
    ],
    [
      "json.stringify",
      "const a: string[] = [{text}, {text}];\nconsole.log(JSON.stringify(a));",
    ],
    [
      "json.parse",
      'try {\n  console.log(JSON.stringify({parse}));\n} catch (_e) {\n  console.log("<throws>");\n}',
    ],
  ];
  for (const [call, body] of written) out.push({ call, body });
  return out;
}

// A member a std class declares: `static`, `get` or a method; its parameters; what it returns;
// and whether it changes its receiver.
export type Member = {
  name: string;
  kind: string;
  params: Param[];
  returns: string;
  mutates: boolean;
};
export type Param = { name: string; type: string; optional: boolean };

// Splits a parameter list at its top-level commas.
function splitParams(text: string): string[] {
  let out: string[] = [];
  let depth = 0;
  let start: i64 = 0;
  for (let i: i64 = 0; i < (text.length as i64); i++) {
    const c = text.charAt(i);
    if (c === "<" || c === "(" || c === "[" || c === "{") depth++;
    else if (c === ">" || c === ")" || c === "]" || c === "}") depth--;
    else if (c === "," && depth === 0) {
      out.push(text.slice(start, i).trim());
      start = i + 1;
    }
  }
  const last = text.slice(start).trim();
  if (last !== "") out.push(last);
  return out;
}

// The public members `class <name> {` declares in std source, read from its lines up to the
// class's closing brace at the start of a line. Constructors, setters and private members are
// left out, as are members whose declaration doesn't fit on its first line.
export function declaredMembers(src: string, name: string): Member[] {
  let out: Member[] = [];
  let inside = false;
  for (const line of src.split("\n")) {
    if (!inside) {
      inside =
        line.startsWith(`class ${name} `) ||
        line.startsWith(`export class ${name} `);
      continue;
    }
    if (line.startsWith("}")) break;
    const m =
      /^  (static |get )?([A-Za-z]\w*)\((.*)\): (.+?)( throws \w+)? \{/.exec(
        line,
      );
    if (m === null) continue;
    let params: Param[] = [];
    let mutates = false;
    let readable = true;
    for (const p of splitParams(m![3]!)) {
      const q = /^(\w+)(\?)?: (.+)$/.exec(p);
      if (q === null) {
        readable = false;
        break;
      }
      if (q![1]! === "this") mutates = q![3]!.startsWith("Mut<");
      else
        params.push({
          name: q![1]!,
          type: q![3]!,
          optional: q![2] !== undefined && q![2] !== "",
        });
    }
    if (readable)
      out.push({
        name: m![2]!,
        kind: (m![1] ?? "").trim() === "" ? "method" : (m![1] ?? "").trim(),
        params,
        returns: m![4]!,
        mutates,
      });
  }
  return out;
}

// The string methods the checker's `stringMethods` table declares, from its lines
// `    <name>: [[<parameter types>], <returns>, <arguments needed>],`.
export function stringTable(src: string): Member[] {
  let out: Member[] = [];
  let inside = false;
  for (const line of src.split("\n")) {
    if (!inside) {
      inside = line.startsWith("export function stringMethods(");
      continue;
    }
    if (line.startsWith("}")) break;
    const m = /^    (\w+): \[\[(.*)\], (.+), (\d+)\],$/.exec(line);
    if (m === null) continue;
    const needed = parseInt(m![4]!) ?? 0;
    let params: Param[] = [];
    let i: i64 = 0;
    for (const t of splitParams(m![2]!)) {
      params.push({
        name: "",
        type: t.replaceAll('"', ""),
        optional: i >= needed,
      });
      i++;
    }
    // The table names its unions and arrays by the locals `stringMethods` makes them in.
    const named = m![3]!.replaceAll('"', "");
    const returns =
      named === "strings"
        ? "string[]"
        : named === "text"
          ? "string | null"
          : named === "point"
            ? "u32 | null"
            : named;
    out.push({ name: m![1]!, kind: "method", params, returns, mutates: false });
  }
  return out;
}

// What a declared call prints is compared as text, so only primitives and arrays of them, or
// either or none, are called.
function printable(type: string): boolean {
  return /^(string|boolean|i64|u16|u32|usize|f64)(\[\])?( \| (null|undefined))?$/.test(
    type,
  );
}

// The pool a parameter's values come from, by its type and name, or "" for one no pool fits.
function holeFor(area: string, p: Ref<Param>): string {
  if (p.type === "string") {
    if (p.name === "url" || p.name === "base") return "url";
    if (p.name === "name" || p.name === "value") return "name";
    if (p.name === "text") return "dtext";
    if (p.name === "_locales") return "locale";
    return "text";
  }
  if (p.type === "i64") return area === "date" ? "dint" : "int";
  if (p.type === "usize") return "size";
  if (p.type === "f64") return "float";
  if (p.type === "boolean") return "bool";
  return "";
}

function indent(body: string, by: string): string {
  return body
    .split("\n")
    .map((l) => by + l)
    .join("\n");
}

// A template per member and per count of its optional arguments given. `receiver` is the
// statements making the receiver `r`, `mutable` the same with a `let`, and `wrap` puts the
// statements in what catches a throwing constructor, as `{}` marks.
export function memberTemplates(
  out: Mut<Template[]>,
  area: string,
  owner: string,
  members: Ref<Member[]>,
  receiver: string,
  mutable: string,
  wrap: string,
): void {
  for (const m of members) {
    if (!printable(m.returns)) continue;
    let args: string[] = [];
    let needed: i64 = 0;
    let usable = true;
    for (const p of m.params) {
      const hole = holeFor(area, p);
      if (hole === "") {
        if (!p.optional) usable = false;
        break;
      }
      args.push(`{${hole}}`);
      if (!p.optional) needed = args.length as i64;
    }
    if (!usable) continue;
    for (let n = needed; n <= (args.length as i64); n++) {
      const given = args.slice(0, n).join(", ");
      const read = `${m.kind === "static" ? owner : "r"}.${m.kind === "get" ? m.name : `${m.name}(${given})`}`;
      // An array is spread into a new one, since JavaScript may give an iterator where std gives one.
      const shown = m.returns.endsWith("[]") ? `[...${read}]` : read;
      let body = `console.log(${shown});`;
      if (m.mutates) body = `${mutable}\n${body}\nconsole.log(r.getTime());`;
      else if (m.kind !== "static") body = `${receiver}\n${body}`;
      // A static call doesn't make the receiver, so nothing in it throws to be caught.
      out.push({
        call: `${area}.${m.name}`,
        body:
          wrap === "" || m.kind === "static"
            ? body
            : wrap.replace("{}", indent(body, "  ")),
      });
      if (m.kind === "get") break;
    }
  }
}

// Every template, by area, from std's declarations as `sources` reads them (keyed by path from
// the repository's root) and from the built-ins written out above.
export function templates(sources: Map<string, string>): Template[] {
  const caught = 'try {\n{}\n} catch (_e) {\n  console.log("<throws>");\n}';
  let out = builtinTemplates();
  const strings = stringTable(sources.get("src/context.fsh") ?? "");
  memberTemplates(
    out,
    "string",
    "",
    strings,
    "const r: string = {text};",
    "",
    "",
  );
  const dates = declaredMembers(sources.get("src/std/date.fsh") ?? "", "Date");
  memberTemplates(
    out,
    "date",
    "Date",
    dates,
    "const r = new Date({ms});",
    "let r = new Date({ms});",
    "",
  );
  const urls = declaredMembers(sources.get("src/std/url-lib.fsh") ?? "", "URL");
  memberTemplates(
    out,
    "url",
    "URL",
    urls,
    "const r = new URL({url});",
    "",
    caught,
  );
  const params = declaredMembers(
    sources.get("src/std/url-core.fsh") ?? "",
    "URLSearchParams",
  );
  memberTemplates(
    out,
    "searchParams",
    "URLSearchParams",
    params,
    "const u = new URL({url});\nconst r = u.searchParams;",
    "",
    caught,
  );
  return out;
}

// The files `templates` reads.
export const SOURCES = [
  "src/context.fsh",
  "src/std/date.fsh",
  "src/std/url-lib.fsh",
  "src/std/url-core.fsh",
];

// A template's holes filled at random, each on its own.
export function fill(
  r: Mut<Rng>,
  t: Ref<Template>,
  values: Ref<Map<string, string[]>>,
): Case {
  let body = "";
  let rest = t.body;
  while (true) {
    const open = rest.indexOf("{");
    if (open < 0) break;
    const close = rest.indexOf("}", open);
    const pool =
      close < 0 ? undefined : values.get(rest.slice(open + 1, close));
    if (pool === undefined) {
      body += rest.slice(0, open + 1);
      rest = rest.slice(open + 1);
      continue;
    }
    body += rest.slice(0, open) + pool![r.below(pool!.length as i64) as usize]!;
    rest = rest.slice(close + 1);
  }
  return { call: t.call, body: body + rest };
}

// `n` cases from the templates whose area is one of `areas`, or any when it is empty.
export function generate(
  r: Mut<Rng>,
  all: Ref<Template[]>,
  areas: Ref<string[]>,
  n: i64,
): Case[] {
  const values = pools();
  let kept: Template[] = [];
  for (const t of all)
    if (
      areas.length === 0 ||
      areas.includes(t.call.slice(0, t.call.indexOf(".")))
    )
      kept.push({ call: t.call, body: t.body });
  let out: Case[] = [];
  if (kept.length === 0) return out;
  for (let i: i64 = 0; i < n; i++) {
    const at = r.below(kept.length as i64) as usize;
    out.push(fill(r, kept[at]!, values));
  }
  return out;
}

// The line `console.log` prints before each case's output.
export function marker(i: i64): string {
  return `@@stdfuzz ${i}`;
}

// The program fishc builds from the cases, and the first line of each case's body in it.
export function fishProgram(cases: Ref<Case[]>): {
  text: string;
  lines: i64[];
} {
  let text = "function main(): void {\n";
  let line: i64 = 2;
  let lines: i64[] = [];
  for (let i: i64 = 0; i < (cases.length as i64); i++) {
    const body = cases[i as usize]!.body;
    text += `  console.log("${marker(i)}");\n  {\n${indent(body, "    ")}\n  }\n`;
    lines.push(line + 2);
    line += 3 + (body.split("\n").length as i64);
  }
  return { text: text + "}\n", lines };
}

// Node's console.log, which fishc's printing follows, in place of Bun's.
const PREAMBLE =
  'import { formatWithOptions as __format } from "node:util";\nconsole.log = (...values: unknown[]) => { process.stdout.write(__format({}, ...values) + "\\n"); };\n';

// The same cases as TypeScript for Bun, each in a `try` so a throw ends only its own case.
export function bunProgram(cases: Ref<Case[]>): string {
  let text = PREAMBLE + "function main(): void {\n";
  for (let i: i64 = 0; i < (cases.length as i64); i++) {
    text += `  console.log("${marker(i)}");\n  try {\n${indent(cases[i as usize]!.body, "    ")}\n  } catch (_e) {\n    console.log("<throws>");\n  }\n`;
  }
  return text + "}\nmain();\n";
}

// What each case printed, by the markers in `stdout`, trailing newline dropped; a case whose
// marker never printed is missing from the map.
export function outputs(stdout: string): Map<i64, string> {
  let out = new Map<i64, string>();
  let at: i64 = -1;
  let text: string[] = [];
  for (const line of stdout.split("\n")) {
    const m = /^@@stdfuzz (\d+)$/.exec(line);
    if (m !== null) {
      if (at >= 0) out.set(at, text.join("\n"));
      at = parseInt(m![1]!) ?? -1;
      text = [];
    } else if (at >= 0) text.push(line);
  }
  if (at >= 0) {
    if (text.length > 0 && text[text.length - 1]! === "") text.pop();
    out.set(at, text.join("\n"));
  }
  return out;
}

// The case a fishc error names by its line, from `<path>:<line>:<col>: error...`, or -1.
export function refusedCase(
  output: string,
  lines: Ref<i64[]>,
): { at: i64; message: string } {
  for (const line of output.split("\n")) {
    const m = /:(\d+):\d+: error(?:\[E\d+\])?: (.*)$/.exec(line);
    if (m === null) continue;
    const n = parseInt(m![1]!) ?? 0;
    let at: i64 = -1;
    for (let i: i64 = 0; i < (lines.length as i64); i++)
      if (lines[i as usize]! <= n) at = i;
    return { at, message: m![2]! };
  }
  return { at: -1, message: "" };
}

// Whether two outputs agree: the same text, or a throw in JavaScript where Fish panics.
export function agree(bun: string, fish: string): boolean {
  return (
    bun === fish ||
    (bun.endsWith("<throws>") &&
      fish.endsWith("<panics>") &&
      bun.slice(0, (bun.length as i64) - 8) ===
        fish.slice(0, (fish.length as i64) - 8))
  );
}

// An allowed difference: a call, what Bun prints and what Fish prints, each a pattern where `*`
// is any run of characters and `\n` a line break, and why it is allowed.
export type Rule = { call: string; bun: string; fish: string; why: string };

// The rules in an allow-list: `<call> : <bun> -> <fish>` lines under `## <why>` headings, `#`
// lines comments.
export function rules(text: string): Rule[] {
  let out: Rule[] = [];
  let why = "";
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (line.startsWith("## ")) why = line.slice(3);
    if (line === "" || line.startsWith("#")) continue;
    const colon = line.indexOf(" : ");
    const arrow = line.indexOf(" -> ", colon);
    if (colon < 0 || arrow < 0) continue;
    const unescape = (s: string) => s.trim().replaceAll("\\n", "\n");
    out.push({
      call: unescape(line.slice(0, colon)),
      bun: unescape(line.slice(colon + 3, arrow)),
      fish: unescape(line.slice(arrow + 4)),
      why,
    });
  }
  return out;
}

// Whether `text` matches a pattern where `*` is any run of characters.
export function globbed(pattern: string, text: string): boolean {
  const parts = pattern.split("*");
  if (parts.length === 1) return pattern === text;
  if (!text.startsWith(parts[0]!)) return false;
  let at = parts[0]!.length as i64;
  for (let i: usize = 1; i + 1 < parts.length; i++) {
    const j = text.indexOf(parts[i]!, at);
    if (j < 0) return false;
    at = j + (parts[i]!.length as i64);
  }
  const last = parts[parts.length - 1]!;
  return (
    (text.length as i64) - at >= (last.length as i64) && text.endsWith(last)
  );
}

// Why a difference is allowed, or "" when no rule allows it.
export function allowed(
  list: Ref<Rule[]>,
  call: string,
  bun: string,
  fish: string,
): string {
  for (const r of list)
    if (globbed(r.call, call) && globbed(r.bun, bun) && globbed(r.fish, fish))
      return r.why === "" ? "allowed" : r.why;
  return "";
}
