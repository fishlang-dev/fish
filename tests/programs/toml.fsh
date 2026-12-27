// case: toml_parse_runtime
// Text the program only has as it runs is read by std's reader: nested tables inline, arrays of
// tables, a Map, Options a missing key leaves null, a date-time read as its text, and an integer
// where a float goes.
// expect: app 2 80 null true [ 0.5, 1 ] 2 2 1979-05-27T07:32:00Z null o null
import { parseToml } from "std:toml";
type Tls = { on: boolean; cert?: string };
type Server = { name: string; port: u16; tls: Option<Tls>; weights: f32[] };
type Config = { title: string; servers: Server[]; limits: Map<string, i64>; ratio: f64; when: string; debug?: boolean; owner: { name: string; age: u8 | null } };
function text(): string {
  return [
    `title = "app"`,
    "ratio = 2",
    "when = 1979-05-27T07:32:00Z",
    "[owner]",
    `name = "o"`,
    "[limits]",
    "a = 1",
    "b = 2",
    "[[servers]]",
    `name = "a"`,
    "port = 80",
    "weights = []",
    "[[servers]]",
    `name = "b"`,
    "port = 0x1bb",
    "weights = [0.5, 1]",
    "tls = { on = true }",
  ].join("\n");
}
function main() {
  try {
    const c = parseToml<Config>(text());
    console.log(c.title, c.servers.length, c.servers[0]!.port, c.servers[0]!.tls, c.servers[1]!.tls!.on, c.servers[1]!.weights, c.limits.get("b"), c.ratio, c.when, c.debug, c.owner.name, c.owner.age);
  } catch (e) {
    console.log("error", e.message);
  }
}

// case: toml_parse_errors
// A value of the wrong type names where it is, a missing key says so, and a syntax error gives its
// line and column.
// expect: owner.age: expected an integer from 0 to 255, got 300
// expect: name: missing
// expect: owner: expected a table, got 5
// expect: port: expected an integer from 0 to 65535, got "x"
// expect: line 2, column 8: this string isn't closed on its line
// expect: tags[1]: expected a string, got 2
import { parseToml } from "std:toml";
type Doc = { name: string; port?: u16; tags?: string[]; owner?: { age: u8 | null } };
function read(text: string) {
  try {
    const d = parseToml<Doc>(text);
    console.log("read", d.name);
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  const lines = ["name = \"n\"\n[owner]\nage = 300\n", "port = 1\n", "name = \"n\"\nowner = 5\n", "name = \"n\"\nport = \"x\"\n", "name = \"n\"\nport = \"x\n", "name = \"n\"\ntags = [\"a\", 2]\n"];
  for (const l of lines) read(l);
}

// case: toml_parse_constant
// A literal's TOML is read while compiling into a constant, nested arrays of tables included.
// expect: 2 apple red 2 banana 1 plantain
// expect: 8080 true -inf 255
import { parseToml } from "std:toml";
type Variety = { name: string };
type Fruit = { name: string; physical?: { color: string }; variety: Variety[] };
type Doc = { fruit: Fruit[]; port: u16; on: boolean; low: f64; mask: u8 };
const DOC = parseToml<Doc>(`
port = 8_080
on = true
low = -inf
mask = 0b1111_1111

[[fruit]]
name = "apple"
[fruit.physical]
color = "red"
[[fruit.variety]]
name = "red delicious"
[[fruit.variety]]
name = "granny smith"

[[fruit]]
name = "banana"
[[fruit.variety]]
name = "plantain"
`);
function main() {
  const f = DOC.fruit;
  console.log(f.length, f[0]!.name, f[0]!.physical!.color, f[0]!.variety.length, f[1]!.name, f[1]!.variety.length, f[1]!.variety[0]!.name);
  console.log(DOC.port, DOC.on, DOC.low === -1.0 / 0.0 ? "-inf" : "?", DOC.mask);
}

// case: toml_parse_comptime
// Read in a comptime expression, the document is a constant there too, strings of every form.
// expect: a\b "q" two
// expect: lines
// expect: x
import { parseToml } from "std:toml";
type Doc = { literal: string; basic: string; multi: string; table: Map<string, string[]> };
const DOC = comptime parseToml<Doc>(`literal = 'a\\b'\nbasic = "\\"q\\" two"\nmulti = """\nlines\\\n   """\ntable = { "k.1" = ["x"] }\n`);
function main() {
  console.log(DOC.literal, DOC.basic);
  console.log(DOC.multi);
  console.log(DOC.table.get("k.1")![0]!);
}

// case: toml_constant_mismatch
// error: this TOML: port: expected an integer from 0 to 65535, got 70000
import { parseToml } from "std:toml";
type Doc = { port: u16 };
const DOC = parseToml<Doc>("port = 70000\n");
function main() {
  console.log(DOC.port);
}

// case: toml_constant_syntax
// error: this TOML: line 2, column 5: 'two' isn't a TOML value; a string goes in quotes
import { parseToml } from "std:toml";
type Doc = { a: i64; b: string };
const DOC = parseToml<Doc>("a = 1\nb = two\n");
function main() {
  console.log(DOC.a);
}

// case: toml_type_refused
// error: 'parseToml<T>(text)' reads arrays and Maps of values that are never missing, as TOML has no null
import { parseToml } from "std:toml";
type Doc = { a: (string | null)[] };
function main() {
  try {
    console.log(parseToml<Doc>("a = []").a.length);
  } catch (e) {
    console.log(e.message);
  }
}

// case: toml_type_not_object
// error: 'parseToml<T>(text)' reads an object type, an alias of one or an interface, written as its type argument
import { parseToml } from "std:toml";
function main() {
  try {
    console.log(parseToml<string[]>("a = []").length);
  } catch (e) {
    console.log(e.message);
  }
}

// case: toml_nesting_limit
// expect: line 2, column 517: this value nests over 512 levels deep
// expect: line 2, column 517: this value nests over 512 levels deep
// expect: line 2, column 1544: this value nests over 512 levels deep
// expect: line 2, column 1: this key has over 512 parts
// expect: line 2, column 2: this key has over 512 parts
// expect: read 1
// expect: read 1
// A document nesting past the limit is an error, where reading it would otherwise run out of stack.
import { parseToml } from "std:toml";
type Doc = { a: i64 };
function read(text: string) {
  try {
    console.log("read", parseToml<Doc>("a = 1\n" + text + "\n").a);
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  const n: usize = 200000;
  read("b = " + "[".repeat(n) + "]".repeat(n));
  read("b = " + "[".repeat(n));
  read("b = " + "{c=".repeat(n) + "1" + "}".repeat(n));
  read("b" + ".c".repeat(n) + " = 1");
  read("[b" + ".c".repeat(n) + "]");
  read("b = " + "[".repeat(512) + "]".repeat(512));
  let wide = "b = [";
  for (let i = 0; i < 2000; i++) wide += "[1], {c.d = 1}, ";
  read(wide + "]");
}
