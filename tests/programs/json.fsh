// case: json_stringify
// expect: 1 -2.5 true "a\"b\\c\n\u0001é😀"
// expect: 0.30000000000000004 1e+21 null 1.5
// expect: {"y":2,"x":1} [{"y":2,"x":1},{"y":2,"x":1}] []
// expect: {"v":1,"kids":[{"v":2,"kids":[]},{"v":3,"kids":[]}]}
// expect: {"kind":"circle","r":2.5} {"kind":"rect","w":1,"h":2}
// expect: [1,"a",false] "red"
// expect: null "x" {"a":null,"b":"x"}
// expect: {"id":7,"name":"ann","tags":["x","y"],"age":null}
// expect: {"Move":[1,2]} {"Say":"hi"} "Stop"
// expect: ["Stop",{"Say":"x"}]
// expect: 18446744073709551615 -9007199254740993
type Point = { y: i64; x: i64 };
type Tree = { v: i64; kids: Tree[] };
type Shape = { kind: "circle"; r: f64 } | { kind: "rect"; w: i64; h: i64 };
enum Color { Red = "red", Green = "green" }
@derive(Json)
class Base { constructor(public id: i64) {} }
@derive(Json)
class User extends Base {
  #secret: string = "s";
  constructor(id: i64, public name: string, public tags: string[], public age: u8 | null) { super(id); }
}
@derive(Json)
enum Cmd { Move(i64, i64), Say(string), Stop }
function main() {
  console.log(JSON.stringify(1), JSON.stringify(-2.5), JSON.stringify(true), JSON.stringify("a\"b\\c\n\u0001é😀"));
  console.log(JSON.stringify(0.1 + 0.2), JSON.stringify(1e21), JSON.stringify(0.0 / 0.0), JSON.stringify(1.5 as f32));
  const p: Point = { x: 1, y: 2 };
  const empty: i64[] = [];
  console.log(JSON.stringify(p), JSON.stringify([p.clone(), p.clone()]), JSON.stringify(empty));
  const t: Tree = { v: 1, kids: [{ v: 2, kids: [] }, { v: 3, kids: [] }] };
  console.log(JSON.stringify(t));
  const s1: Shape = { kind: "circle", r: 2.5 };
  const s2: Shape = { kind: "rect", w: 1, h: 2 };
  console.log(JSON.stringify(s1), JSON.stringify(s2));
  const tup: [i64, string, boolean] = [1, "a", false];
  console.log(JSON.stringify(tup), JSON.stringify(Color.Red));
  const o: i64 | null = null;
  const q: string | null = "x";
  console.log(JSON.stringify(o), JSON.stringify(q), JSON.stringify({ a: o, b: q }));
  console.log(JSON.stringify(new User(7, "ann", ["x", "y"], null)));
  console.log(JSON.stringify(Cmd.Move(1, 2)), JSON.stringify(Cmd.Say("hi")), JSON.stringify(Cmd.Stop));
  const cs: Cmd[] = [Cmd.Stop, Cmd.Say("x")];
  console.log(JSON.stringify(cs));
  const big: u64 = 18446744073709551615;
  console.log(JSON.stringify(big), JSON.stringify(-9007199254740993));
}

// case: json_stringify_map
// expect: {"b":[1],"a\n":[2,3]} {} {"m":{"b":[1],"a\n":[2,3]}}
function main() {
  let m = new Map<string, i64[]>();
  m.set("b", [1]);
  m.set("a\n", [2, 3]);
  m.set("c", []);
  m.delete("c");
  const e = new Map<string, boolean>();
  console.log(JSON.stringify(m), JSON.stringify(e), JSON.stringify({ m: m }));
}

// case: json_stringify_generic_and_ref
// expect: [1,2] {"x":1}
// expect: {"Add":[{"Num":1},{"Num":2}]}
// expect: "lone \ud800" 3
@derive(Json)
enum Expr { Num(i64), Add(Expr, Expr) }
function text<T>(x: T): string { return JSON.stringify(x); }
function viaRef(p: Ref<{ x: i64 }>): string { return JSON.stringify(p); }
function main() {
  const xs = [1, 2];
  console.log(text(xs.clone()), viaRef({ x: 1 }));
  console.log(JSON.stringify(Expr.Add(Expr.Num(1), Expr.Num(2))));
  console.log(JSON.stringify("lone \ud800"), xs.length + 1);
}

// case: json_set
// error: values of type 'Set<i64>' can't be written as JSON: a Set has no JSON form; use an array of its members
function main() {
  const s = new Set<i64>();
  console.log(JSON.stringify(s));
}

// case: json_number_keys
// error: only a Map with string keys has a JSON form, an object
function main() {
  const m = new Map<i64, string>();
  console.log(JSON.stringify(m));
}

// case: json_class_without_derive
// error: values of type 'P' can't be written as JSON: a class is written as JSON when it has '@derive(Json)', which 'P' doesn't
class P { x: i64 = 1; }
function main() {
  console.log(JSON.stringify({ p: new P() }));
}

// case: json_enum_without_derive
// error: an enum holding values is written as JSON when it has '@derive(Json)', which 'E' doesn't
enum E { A(i64), B }
function main() {
  const e: E = E.B;
  console.log(JSON.stringify(e));
}

// case: json_function_value
// error: can't be written as JSON: it has no JSON form
function main() {
  const f = (x: i64) => x;
  console.log(JSON.stringify(f));
}

// case: json_stringify_indent
// expect: [
// expect:   {
// expect:     "a": "x",
// expect:     "b": []
// expect:   },
// expect:   {
// expect:     "a": "y",
// expect:     "b": [
// expect:       1
// expect:     ]
// expect:   }
// expect: ]
// expect: {
// expect: --"b": [],
// expect: --"a": "x"
// expect: }
// expect: {"a":"x"} [{"b":[]},{"b":[1]}]
// expect: {"a":"x","b":[]}
// expect: {
// expect:           "a": "x",
// expect:           "b": []
// expect: }
// expect: 1 "s"
type O = { a: string; b: i64[] };
function main() {
  const o: O = { a: "x", b: [] };
  const list: O[] = [{ a: "x", b: [] }, { a: "y", b: [1] }];
  console.log(JSON.stringify(list, null, 2));
  const keys = ["b", "a", "b"];
  console.log(JSON.stringify(o, keys, "--"));
  console.log(JSON.stringify(o, ["a"]), JSON.stringify(list, ["b"]));
  const none: i64 = 0;
  console.log(JSON.stringify(o, undefined, none));
  const wide: f64 = 12.5;
  console.log(JSON.stringify(o, null, wide));
  console.log(JSON.stringify(1, null, 4), JSON.stringify("s", null, "\t"));
}

// case: json_stringify_replacer_function
// error: 'JSON.stringify' replacer functions are not supported yet
function main() {
  console.log(JSON.stringify([1], (k: string, v: i64) => v));
}

// case: json_stringify_indent_type
// error: 'JSON.stringify' indents by a number of spaces or a string, not 'boolean'
function main() {
  console.log(JSON.stringify([1], null, true));
}

// case: json_derive_with_macro
// expect: {"x":1} true
macro function keep(input: Ast): Ast { return input; }
@keep @derive(Json, Eq)
class P { constructor(public x: i64) {} }
function main() {
  console.log(JSON.stringify(new P(1)), new P(1) === new P(1));
}

// case: json_parse
// expect: 1 -2
// expect: 3 2
// expect: error: missing field 'y' at $
// expect: error: expected i64 at $.x
// expect: error: Unexpected token } in JSON at position 16
// expect: error: Unexpected non-whitespace character after JSON at position 17
// expect: error: 1.5 doesn't fit i64 at $.x
// expect: 100 2
// expect: error: 99999999999999999999 doesn't fit i64 at $.x
// expect: error: Unexpected end of JSON input
// expect: error: expected object at $
// expect: 1 none 3 3 a
// expect: é😀 255
// expect: error: 256 doesn't fit u8 at $
type Point = { x: i64; y: i64 };
type Opt = { a: i64; b?: string };
function show(s: string) {
  try {
    const p = JSON.parse<Point>(s);
    console.log(p.x, p.y);
  } catch (e) {
    console.log("error:", e.message);
  }
}
function main() {
  show("{\"x\": 1, \"y\": -2}");
  show(" { \"y\":2,\"z\":[1,{\"q\":null}],\"x\":3 } ");
  show("{\"x\": 1}");
  show("{\"x\": \"1\", \"y\": 2}");
  show("{\"x\": 1, \"y\": 2,}");
  show("{\"x\": 1, \"y\": 2} x");
  show("{\"x\": 1.5, \"y\": 2}");
  show("{\"x\": 1e2, \"y\": 2}");
  show("{\"x\": 99999999999999999999, \"y\": 2}");
  show("");
  show("[1, 2]");
  try {
    const o = JSON.parse<Opt>("{\"a\": 1}");
    const n = JSON.parse<i64[]>("[1, 2, 3]");
    const s = JSON.parse<string>("\"a\\n\\u00e9\\ud83d\\ude00\"");
    const b = JSON.parse<u8>("255");
    console.log(o.a, o.b ?? "none", n.length, n[2], s, b);
    const bad = JSON.parse<u8>("256");
    console.log(bad);
  } catch (e) {
    console.log("error:", e.message);
  }
}

// case: json_parse_composites
// expect: {"v":1,"kids":[{"v":2,"kids":[]},{"v":3,"kids":[{"v":4,"kids":[]}]}]}
// expect: [{"kind":"rect","w":1,"h":2},{"kind":"circle","r":2.5}]
// expect: {"id":7,"name":"ann","tags":["x"],"age":null} true
// expect: ["Stop",{"Say":"hi"},{"Move":[1,2]}]
// expect: {"Add":[{"Num":1},{"Add":[{"Num":2},{"Num":3}]}]}
// expect: [1,"a",true]
// expect: {"b":[4],"a":[2,3]} 2
// expect: [1,"two",null]
// expect: 18446744073709551615 -9223372036854775808 1.5
type Tree = { v: i64; kids: Tree[] };
type Shape = { kind: "circle"; r: f64 } | { kind: "rect"; w: i64; h: i64 };
@derive(Json, Eq)
class Base { constructor(public id: i64) {} }
@derive(Json, Eq)
class User extends Base {
  constructor(id: i64, public name: string, public tags: string[], public age: u8 | null) { super(id); }
}
@derive(Json)
enum Cmd { Move(i64, i64), Say(string), Stop }
@derive(Json)
enum Expr { Num(i64), Add(Expr, Expr) }
function main() {
  try {
    const t = JSON.parse<Tree>("{\"v\":1,\"kids\":[{\"v\":2,\"kids\":[]},{\"v\":3,\"kids\":[{\"v\":4,\"kids\":[]}]}]}");
    console.log(JSON.stringify(t));
    const shapes = JSON.parse<Shape[]>("[{\"kind\":\"rect\",\"w\":1,\"h\":2},{\"r\":2.5,\"kind\":\"circle\"}]");
    console.log(JSON.stringify(shapes));
    const u = JSON.parse<User>("{\"id\":7,\"name\":\"ann\",\"tags\":[\"x\"],\"age\":null,\"extra\":{\"deep\":[1,2]}}");
    console.log(JSON.stringify(u), u === new User(7, "ann", ["x"], null));
    const cs = JSON.parse<Cmd[]>("[\"Stop\",{\"Say\":\"hi\"},{\"Move\":[1,2]}]");
    console.log(JSON.stringify(cs));
    const ex = JSON.parse<Expr>("{\"Add\":[{\"Num\":1},{\"Add\":[{\"Num\":2},{\"Num\":3}]}]}");
    console.log(JSON.stringify(ex));
    const tup = JSON.parse<[i64, string, boolean]>("[1, \"a\", true]");
    console.log(JSON.stringify(tup));
    const m = JSON.parse<Map<string, i64[]>>("{\"b\":[1],\"a\":[2,3],\"b\":[4]}");
    console.log(JSON.stringify(m), m.size);
    const mixed = JSON.parse<(i64 | string | null)[]>("[1, \"two\", null]");
    console.log(JSON.stringify(mixed));
    const big = JSON.parse<u64>("18446744073709551615");
    const neg = JSON.parse<i64>("-9223372036854775808");
    const fl = JSON.parse<f32>("1.5");
    console.log(big, neg, fl);
  } catch (e) {
    console.log("error:", e.message);
  }
}

// case: json_parse_failures
// expect: expected i64 at $.inner.n
// expect: expected string at $.tags[2]
// expect: Unexpected end of JSON input
// expect: Unexpected non-whitespace character after JSON at position 50
// expect: Unexpected token x in JSON at position 11
// expect: expected f64 at $[1].r
// expect: expected "rect" at $[0].kind
// expect: expected an array of 2 at $[2].Move
// expect: expected one of Move, Say, Stop at $[0]
// expect: expected an object of one key at $[0].Say
// expect: expected string at $.b[1]
// expect: expected an array of 2 at $
// expect: expected an array of 2 at $
// expect: expected string at $[1]
type Shape = { kind: "circle"; r: f64 } | { kind: "rect"; w: i64; h: i64 };
type P = { name: string; tags: string[]; inner: { s: string; n: i64 } };
@derive(Json)
enum Cmd { Move(i64, i64), Say(string), Stop }
function tryP(s: string) {
  try {
    const p = JSON.parse<P>(s);
    console.log("ok", p.name);
  } catch (e) {
    console.log(e.message);
  }
}
function tryShapes(s: string) {
  try {
    const p = JSON.parse<Shape[]>(s);
    console.log("ok", p.length);
  } catch (e) {
    console.log(e.message);
  }
}
function tryCmd(s: string) {
  try {
    const p = JSON.parse<Cmd[]>(s);
    console.log("ok", p.length);
  } catch (e) {
    console.log(e.message);
  }
}
function tryMap(s: string) {
  try {
    const p = JSON.parse<Map<string, string[]>>(s);
    console.log("ok", p.size);
  } catch (e) {
    console.log(e.message);
  }
}
function tryTuple(s: string) {
  try {
    const p = JSON.parse<[string, string]>(s);
    console.log("ok", p[0]);
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  tryP("{\"name\":\"a\",\"name\":\"b\",\"tags\":[\"x\",\"y\"],\"inner\":{\"s\":\"q\",\"n\":\"bad\"}}");
  tryP("{\"name\":\"a\",\"tags\":[\"x\",\"y\", 3],\"inner\":{\"s\":\"q\",\"n\":1}}");
  tryP("{\"name\":\"a\",\"tags\":[\"x\"],\"inner\":{\"s\":\"q\",\"n\":1}");
  tryP("{\"name\":\"a\",\"tags\":[\"x\"],\"inner\":{\"s\":\"q\",\"n\":1}} [");
  tryP("{\"name\":\"a\\x\"}");
  tryShapes("[{\"kind\":\"rect\",\"w\":1,\"h\":2},{\"kind\":\"circle\",\"r\":\"x\"}]");
  tryShapes("[{\"kind\":\"square\",\"w\":1}]");
  tryCmd("[\"Stop\",{\"Say\":\"hi\"},{\"Move\":[1]}]");
  tryCmd("[\"Go\"]");
  tryCmd("[{\"Say\":\"a\",\"Stop\":null}]");
  tryMap("{\"a\":[\"x\"],\"b\":[\"y\",1]}");
  tryTuple("[\"a\",\"b\",\"c\"]");
  tryTuple("[\"a\"]");
  tryTuple("[\"a\", 1]");
}

// case: json_parse_generic_and_throws
// expect: 12
// expect: 2
function f(): i64 throws JsonError { return JSON.parse<i64>("12"); }
function read<T>(s: string): T throws JsonError { return JSON.parse<T>(s); }
function main() {
  try {
    console.log(f());
    const xs: i64[] = read<i64[]>("[1,2]");
    console.log(xs.length);
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_parse_uncaught
// error: 'main' must declare 'throws JsonError' after its return type since 'JSON.parse' can throw 'JsonError', or catch it with try/catch
function main() {
  const x = JSON.parse<i64>("1");
  console.log(x);
}

// case: json_dynamic
// expect: {name='ann' tags=['x' 2 null yes] inner={n=1.5}}
// expect: {"name":"ann","tags":["x",2,null,true],"inner":{"n":1.5}}
// expect: 4 x
// expect: Unexpected token } in JSON at position 6
function walk(v: Ref<Json>, depth: i64): string {
  if (v === null) return "null";
  if (typeof v === "boolean") return v ? "yes" : "no";
  if (typeof v === "number") return String(v);
  if (typeof v === "string") return "'" + v + "'";
  if (Array.isArray(v)) {
    let parts: string[] = [];
    for (const x of v) parts.push(walk(x, depth + 1));
    return "[" + parts.join(" ") + "]";
  }
  let parts: string[] = [];
  for (const [k, x] of v) parts.push(k + "=" + walk(x, depth + 1));
  return "{" + parts.join(" ") + "}";
}
function main() {
  const text = "{\"name\": \"ann\", \"tags\": [\"x\", 2, null, true], \"inner\": {\"n\": 1.5}}";
  try {
    const v = JSON.parse(text);
    console.log(walk(v, 0));
    console.log(JSON.stringify(v));
    if (v instanceof Map) {
      const tags = v.get("tags");
      if (tags !== null && Array.isArray(tags)) {
        const first = tags.at(0);
        console.log(tags.length, first !== null && typeof first === "string" ? first : "?");
      }
    }
    JSON.parse("{\"a\": }");
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_dynamic_narrowed_places
// expect: ["x",2,"y"]
// expect: 3
// expect: ["x",2]
function main() {
  try {
    const v = JSON.parse("{\"tags\": [\"x\", 2]}");
    if (v instanceof Map) {
      let t = v.get("tags");
      if (Array.isArray(t)) t.push("y");
      console.log(JSON.stringify(t));
      if (Array.isArray(t)) {
        const arr = t;
        console.log(arr.length);
      }
      let s = v.get("tags");
      if (s !== null && typeof s !== "string") {
        const kept = s;
        console.log(JSON.stringify(kept));
      }
    }
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_own_json_type
// expect: 1
type Json = { v: i64 };
function main() {
  const j: Json = { v: 1 };
  console.log(j.v);
}

// case: json_parse_private_fields
// error: a class with '#private' fields can't be read from JSON, since JSON doesn't hold them
@derive(Json)
class P { #s: string = "a"; x: i64 = 1; }
function main() {
  try { JSON.parse<P>("{}"); } catch (e) {}
}

// case: json_parse_not_string
// error: 'JSON.parse' reads a string, not 'i64'
function main() {
  try { JSON.parse<i64>(1); } catch (e) {}
}

// case: json_parse_class_without_derive
// error: a class is read from JSON when it has '@derive(Json)', which 'P' doesn't
class P { x: i64 = 1; }
function main() {
  try { JSON.parse<P>("{}"); } catch (e) {}
}

// case: json_http
// expect: HTTP/1.1 200 OK|content-type: application/json|{"id":7,"name":"ann"}
// expect: HTTP/1.1 201 Created|content-type: application/json|{"id":8,"name":"bo"}
// expect: HTTP/1.1 400 Bad Request|content-type: text/plain;charset=UTF-8|missing field 'name' at $
@derive(Json)
class User { constructor(public id: i64, public name: string) {} }
type NewUser = { name: string };
async function ask(port: i64, raw: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}
function line(text: string): string {
  const parts = text.split("\r\n\r\n");
  const head = parts[0].split("\r\n");
  const typed = head.filter((h) => h.toLowerCase().startsWith("content-type:"));
  return head[0] + "|" + (typed.length > 0 ? typed[0] : "") + "|" + parts[1].trim();
}
async function main(): Promise<void> throws IoError {
  let app = new Router();
  app.get("/users/:id", async (req) => Response.json(new User(7, "ann")));
  app.post("/users", async (req) => {
    try {
      const made = await req.json<NewUser>();
      return Response.json({ id: 8, name: made.name }, { status: 201 });
    } catch (e) {
      return new Response(e.message, { status: 400 });
    }
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const a = await ask(port, "GET /users/7 HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log(line(a));
  const b = await ask(port, "POST /users HTTP/1.1\r\nHost: h\r\nContent-Length: 13\r\nConnection: close\r\n\r\n{\"name\":\"bo\"}");
  console.log(line(b));
  const c = await ask(port, "POST /users HTTP/1.1\r\nHost: h\r\nContent-Length: 9\r\nConnection: close\r\n\r\n{\"nom\":1}");
  console.log(line(c));
}

// case: json_parse_enum_in_union
// expect: {"Circle":2} "Dot" null
// expect: error: expected one of Circle, Dot at $
// expect: {"Circle":2} {"s":{"Circle":3}}
@derive(Json)
enum Shape { Circle(f64), Dot }
type H = { s?: Shape };
function one(s: string): string {
  try {
    const a = JSON.parse<Shape | null>(s);
    return JSON.stringify(a);
  } catch (e) {
    return "error: " + e.message;
  }
}
function main() {
  console.log(one("{\"Circle\":2}"), one("\"Dot\""), one("null"));
  console.log(one("{}"));
  try {
    const a = JSON.parse<Shape | string>("{\"Circle\":2}");
    const h = JSON.parse<H>("{\"s\":{\"Circle\":3}}");
    console.log(JSON.stringify(a), JSON.stringify(h));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_parse_statement
// expect: fine
// expect: Unexpected token x in JSON at position 0
function check(s: string): string {
  try {
    JSON.parse<string[]>(s);
    return "fine";
  } catch (e) {
    return e.message;
  }
}
function main() {
  console.log(check("[\"a\", \"b\"]"));
  console.log(check("x"));
}

// case: json_parse_union_messages
// expect: expected null | u8 at $.age
// expect: 300 doesn't fit u8 at $.age
// expect: expected i64 | string at $.n
// expect: expected N at $
type U = { age?: u8; n: i64 | string };
enum N { One = 1, Two = 2 }
function t(s: string): string {
  try {
    JSON.parse<U>(s);
    return "ok";
  } catch (e) {
    return e.message;
  }
}
function main() {
  console.log(t("{\"age\":\"x\",\"n\":1}"));
  console.log(t("{\"age\":300,\"n\":1}"));
  console.log(t("{\"n\":true}"));
  try {
    JSON.parse<N>("3");
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_parse_literal_union
// expect: expected "a" | "b" at $.f
// expect: expected "a" | "b" at $.f
type F = { f: "a" | "b" };
function t(s: string): string {
  try {
    JSON.parse<F>(s);
    return "ok";
  } catch (e) {
    return e.message;
  }
}
function main() {
  console.log(t("{\"f\":\"c\"}"));
  console.log(t("{\"f\": \"c\"}"));
}

// case: json_kind_narrowing
// expect: number 1.5
// expect: array of 2
// expect: map of 1
// expect: set of 2
// expect: null
// expect: array p,q scalar scalar
type V = f64 | string[] | Map<string, i64> | Set<i64> | null;
function describe(v: Ref<V>): string {
  if (v === null) return "null";
  if (typeof v === "number") return "number " + String(v);
  if (Array.isArray(v)) return "array of " + String(v.length);
  if (v instanceof Set) return "set of " + String(v.size);
  if (v instanceof Map) return "map of " + String(v.size);
  return "never";
}
function owned(v: V): string {
  return v instanceof Array ? "array " + v.join(",") : typeof v === "object" ? "object-ish" : "scalar";
}
function main() {
  let m = new Map<string, i64>();
  m.set("a", 1);
  let s = new Set<i64>();
  s.add(1);
  s.add(2);
  const vs: V[] = [1.5, ["x", "y"], m, s, null];
  for (const v of vs) console.log(describe(v));
  console.log(owned(["p", "q"]), owned(null), owned(2));
}

// case: json_dynamic_scalars_and_compare
// expect: 4
// expect: true false true true false false false
function main() {
  try {
    const v = JSON.parse("{\"n\": 3}");
    if (v instanceof Map) {
      const n = v.get("n");
      if (typeof n === "number") console.log(n + 1);
    }
  } catch (e) {
    console.log(e.message);
  }
  try {
    const v = JSON.parse("{\"s\": \"x\", \"t\": true, \"n\": 2, \"a\": [1]}");
    if (v instanceof Map) {
      const s = v.get("s");
      const t = v.get("t");
      const n = v.get("n");
      const a = v.get("a");
      console.log(s === "x", s === "y", t === true, n === 2, n === null, a === null, s !== "x");
    }
  } catch (e) { console.log(e.message); }
}

// case: json_dynamic_map_annotations
// expect: 1 {"a":1} 1 false
function size(m: Ref<Map<string, Json>>): usize { return m.size; }
function show(n: Ref<Json | null>): string { return JSON.stringify(n); }
function main() {
  try {
    const v = JSON.parse("{\"a\": 1}");
    if (v instanceof Map) {
      const a = v.get("a");
      const made: Json = new Map<string, Json>();
      console.log(size(v), JSON.stringify(v), show(a), made === null);
    }
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_untyped_parse_own_json
// expect: 3 null
type Json = { v: i64 };
function main() {
  try {
    const x = JSON.parse("{\"v\": 3}");
    console.log(JSON.stringify(x.v), JSON.stringify(x.w));
  } catch (e) {}
}

// case: json_instanceof_primitive
// error: 'instanceof' tests an object, and a 'i64' is never a Map
function main() {
  const n: i64 = 5;
  console.log(n instanceof Map);
}

// case: json_optional_spelling
// expect: {"b":null,"d":1} {"a":2,"b":3,"c":"s","d":4} {"b":null,"c":"only","d":0}
// expect: [{"b":1,"d":2},{"a":1,"b":null,"d":3}]
// expect: {} {"y":null} {"x":1,"y":"y"}
type U = { a?: i64; b: i64 | null; c?: string; d: i64 };
@derive(Json)
class C {
  x?: i64;
  y: string | null;
  constructor(x: i64 | null, y: string | null) { this.x = x; this.y = y; }
}
function main() {
  const u1: U = { b: null, d: 1 };
  const u2: U = { a: 2, b: 3, c: "s", d: 4 };
  const u3: U = { c: "only", b: null, d: 0 };
  console.log(JSON.stringify(u1), JSON.stringify(u2), JSON.stringify(u3));
  const list: U[] = [{ b: 1, d: 2 }, { a: 1, b: null, d: 3 }];
  console.log(JSON.stringify(list));
  const first: { a?: i64 } = {};
  console.log(JSON.stringify(first), JSON.stringify(new C(null, null)), JSON.stringify(new C(1, "y")));
}

// case: json_optional_spelling_parts
// expect: {"k":{"b":2}} [{"b":3},4] {"p":{"b":1}}
type P = { a?: i64, b: i64 };
@derive(Json)
class C { x?: string; p: P; constructor() { this.p = { b: 1 }; } }
function main() {
  let m = new Map<string, P>();
  m.set("k", { b: 2 });
  const t: [P, i64] = [{ b: 3 }, 4];
  console.log(JSON.stringify(m), JSON.stringify(t), JSON.stringify(new C()));
}

// case: json_parse_bounded
// expect: 300000 a 8000000 x
// expect: q"\ b
// expect: JSON nested more than 512 deep at position 2304
// expect: JSON nested more than 512 deep at position 512
type Tree = { kids: Tree[] };
function nested(s: string): string {
  try {
    JSON.parse<Tree>(s);
  } catch (e) {
    return e.message;
  }
  return "parsed";
}
function main() throws JsonError {
  const many = JSON.parse<string[]>("[" + Array.from({ length: 300000 }, () => "\"a\"").join(",") + "]");
  const long = JSON.parse<string>("\"" + "x".repeat(8000000) + "\"");
  console.log(many.length, many[299999], long.length, long[7999999]);
  const escaped = JSON.parse<string[]>("[\"q\\\"\\\\\",\"b\"]");
  console.log(escaped[0], escaped[1]);
  console.log(nested("{\"kids\":[".repeat(100000) + "]}".repeat(100000)));
  try {
    JSON.parse<Json>("[".repeat(100000) + "]".repeat(100000));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_wide_nesting
// expect: 20
// expect: JSON nested too deep for the stack
// expect: 20
// A type of 512 strings fills a sync main's stack before its values nest 512 deep.
@derive(Json) class A { a: string = ""; b: string = ""; c: string = ""; d: string = ""; e: string = ""; f: string = ""; g: string = ""; h: string = ""; }
@derive(Json) class B { a: A = new A(); b: A = new A(); c: A = new A(); d: A = new A(); e: A = new A(); f: A = new A(); g: A = new A(); h: A = new A(); }
@derive(Json) class C { a: B = new B(); b: B = new B(); c: B = new B(); d: B = new B(); e: B = new B(); f: B = new B(); g: B = new B(); h: B = new B(); }
@derive(Json) class Tree { c: C = new C(); kids: Tree[] = []; }
function depth(t: Ref<Tree>): i64 { return t.kids.length === 0 ? 0 : 1 + depth(t.kids[0]); }
// How deep the value read from `n` objects around one is, or the error with its position left off.
function read(n: usize): string {
  const leaf = JSON.stringify(new Tree());
  const at = leaf.indexOf('"kids":[') + 8;
  try {
    return String(depth(JSON.parse<Tree>(leaf.slice(0, at).repeat(n) + leaf + leaf.slice(at).repeat(n))));
  } catch (e) { return e.message.slice(0, e.message.indexOf(" at position")); }
}
function main() {
  console.log(read(20));
  console.log(read(400));
  console.log(read(20));
}

// case: json_wide_nesting_union
// expect: 20
// expect: lost: []
// expect: JSON nested too deep for the stack
// A union's smaller member would fit in the stack left where the wide one doesn't, and drop its
// fields without a word, so running short ends the whole read.
@derive(Json) class A { a: string = ""; b: string = ""; c: string = ""; d: string = ""; e: string = ""; f: string = ""; g: string = ""; h: string = ""; }
@derive(Json) class B { a: A = new A(); b: A = new A(); c: A = new A(); d: A = new A(); e: A = new A(); f: A = new A(); g: A = new A(); h: A = new A(); }
@derive(Json) class C { a: B = new B(); b: B = new B(); c: B = new B(); d: B = new B(); e: B = new B(); f: B = new B(); g: B = new B(); h: B = new B(); }
@derive(Json) class Tree { c: C = new C(); kids: (Tree | Wee)[] = []; }
@derive(Json) class Wee { leaf?: i64; }
function depth(t: Ref<Tree>): i64 {
  if (t.kids.length === 0) return 0;
  const kid: Ref<Tree | Wee> = t.kids[0];
  return kid instanceof Tree ? 1 + depth(kid) : 1000;
}
// How deep the value read from `n` objects around one is, or the error with its position left off.
function read(n: usize): string {
  const leaf = JSON.stringify(new Tree());
  const at = leaf.indexOf('"kids":[') + 8;
  try {
    return String(depth(JSON.parse<Tree>(leaf.slice(0, at).repeat(n) + leaf + leaf.slice(at).repeat(n))));
  } catch (e) { return e.message.slice(0, e.message.indexOf(" at position")); }
}
function main() {
  console.log(read(20));
  let lost: string[] = [];
  for (let n: usize = 70; n <= 250; n += 60) {
    const got = read(n);
    if (got !== String(n) && got !== "JSON nested too deep for the stack") lost.push(String(n) + ": " + got);
  }
  console.log("lost:", lost);
  console.log(read(400));
}

// case: json_wider_nesting_worker
// expect: 20
// expect: JSON nested too deep for the stack
// expect: 20
// A type of 2,048 strings does the same to a worker's stack.
@derive(Json) class A { a: string = ""; b: string = ""; c: string = ""; d: string = ""; e: string = ""; f: string = ""; g: string = ""; h: string = ""; }
@derive(Json) class B { a: A = new A(); b: A = new A(); c: A = new A(); d: A = new A(); e: A = new A(); f: A = new A(); g: A = new A(); h: A = new A(); }
@derive(Json) class C { a: B = new B(); b: B = new B(); c: B = new B(); d: B = new B(); e: B = new B(); f: B = new B(); g: B = new B(); h: B = new B(); }
@derive(Json) class Tree { a: C = new C(); b: C = new C(); c: C = new C(); d: C = new C(); kids: Tree[] = []; }
function depth(t: Ref<Tree>): i64 { return t.kids.length === 0 ? 0 : 1 + depth(t.kids[0]); }
// How deep the value read from `n` objects around one is, or the error with its position left off.
function read(n: usize): string {
  const leaf = JSON.stringify(new Tree());
  const at = leaf.indexOf('"kids":[') + 8;
  try {
    return String(depth(JSON.parse<Tree>(leaf.slice(0, at).repeat(n) + leaf + leaf.slice(at).repeat(n))));
  } catch (e) { return e.message.slice(0, e.message.indexOf(" at position")); }
}
async function main(): Promise<void> {
  console.log(read(20));
  console.log(read(400));
  console.log(read(20));
}

// case: json_depth_limit
// expect: parsed JSON nested more than 512 deep at position 512
// expect: parsed JSON nested more than 512 deep at position 512
// expect: parsed 7 JSON nested more than 512 deep at position 516
// expect: parsed JSON nested more than 512 deep at position 2304
// Nesting 512 deep is read and 513 is refused, untyped, as Json, in a field nothing reads, and
// in a recursive type whose every level opens an object and an array.
type A = { a: i64 };
type Tree = { kids: Tree[] };
function untyped(n: usize): string {
  try {
    JSON.parse("[".repeat(n) + "]".repeat(n));
    return "parsed";
  } catch (e) {
    return e.message;
  }
}
function dynamic(n: usize): string {
  try {
    JSON.parse<Json>("[".repeat(n) + "]".repeat(n));
    return "parsed";
  } catch (e) {
    return e.message;
  }
}
function skipped(n: usize): string {
  try {
    const a = JSON.parse<A>("{\"x\":" + "[".repeat(n - 1) + "]".repeat(n - 1) + ",\"a\":7}");
    return "parsed " + String(a.a);
  } catch (e) {
    return e.message;
  }
}
function tree(levels: usize): string {
  try {
    JSON.parse<Tree>("{\"kids\":[".repeat(levels) + "]}".repeat(levels));
    return "parsed";
  } catch (e) {
    return e.message;
  }
}
function main() {
  console.log(untyped(512), untyped(513));
  console.log(dynamic(512), dynamic(513));
  console.log(skipped(512), skipped(513));
  console.log(tree(256), tree(257));
}

// case: json_parse_string_edges
// expect: ok 1 "\ud800"
// expect: ok 2 "\udc00x"
// expect: ok 2 "😀"
// expect: "Unexpected token \t in JSON at position 2"
// expect: "Unexpected token \n in JSON at position 2"
// expect: "Unexpected token \u0001 in JSON at position 2"
// expect: "Unexpected token u in JSON at position 2"
// expect: "Unexpected token u in JSON at position 2"
// expect: "Unexpected token q in JSON at position 2"
// Lone surrogates are kept and written back escaped; raw control characters and bad escapes are refused.
function s(t: string): string {
  try {
    const v = JSON.parse<string>(t);
    return "ok " + String(v.length) + " " + JSON.stringify(v);
  } catch (e) {
    return JSON.stringify(e.message);
  }
}
function main() {
  console.log(s("\"\\ud800\""));
  console.log(s("\"\\udc00x\""));
  console.log(s("\"\\ud83d\\ude00\""));
  console.log(s("\"a\tb\""));
  console.log(s("\"a\nb\""));
  console.log(s("\"a\u0001b\""));
  console.log(s("\"\\u12\""));
  console.log(s("\"\\u12g4\""));
  console.log(s("\"\\q\""));
}

// case: json_parse_number_edges
// expect: Unexpected non-whitespace character after JSON at position 1
// expect: Unexpected end of JSON input
// expect: Unexpected end of JSON input
// expect: Unexpected end of JSON input
// expect: Unexpected token . in JSON at position 0
// expect: 1e20 doesn't fit i64 at $
// expect: ok 9223372036854775807
// expect: 9223372036854775808 doesn't fit i64 at $
// expect: ok -9223372036854775808
// expect: 1.5 doesn't fit i64 at $
// expect: ok 100
// expect: ok Infinity
function n(t: string): string {
  try {
    return "ok " + String(JSON.parse<i64>(t));
  } catch (e) {
    return e.message;
  }
}
function main() {
  console.log(n("01"));
  console.log(n("-"));
  console.log(n("1."));
  console.log(n("1e+"));
  console.log(n(".5"));
  console.log(n("1e20"));
  console.log(n("9223372036854775807"));
  console.log(n("9223372036854775808"));
  console.log(n("-9223372036854775808"));
  console.log(n("1.5"));
  console.log(n("1e2"));
  try {
    console.log("ok " + String(JSON.parse<f64>("1e400")));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_wide_integers_and_infinity
// expect: null null null [null]
// expect: 170141183460469231731687303715884105727 340282366920938463463374607431768211455
// expect: true true
// expect: -170141183460469231731687303715884105728
// expect: 340282366920938463463374607431768211456 doesn't fit u128 at $
// expect: -1 doesn't fit u128 at $
function main() {
  console.log(JSON.stringify(1.0 / 0.0), JSON.stringify(-1.0 / 0.0), JSON.stringify(0.0 / 0.0), JSON.stringify([1.0 / 0.0]));
  const big: i128 = 170141183460469231731687303715884105727;
  const ubig: u128 = 340282366920938463463374607431768211455;
  console.log(JSON.stringify(big), JSON.stringify(ubig));
  try {
    console.log(JSON.parse<i128>(JSON.stringify(big)) === big, JSON.parse<u128>(JSON.stringify(ubig)) === ubig);
    console.log(JSON.parse<i128>("-170141183460469231731687303715884105728"));
    console.log(JSON.parse<u128>("340282366920938463463374607431768211456"));
  } catch (e) {
    console.log(e.message);
  }
  try {
    console.log(JSON.parse<u128>("-1"));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_parse_reviver
// expect: "a" 1
// expect: "0" 2
// expect: "1" "x"
// expect: "0" null
// expect: "2" [null]
// expect: "b" [20,"x",[null]]
// expect: "d" true
// expect: "c" {"d":true}
// expect: "e" null
// expect: "" {"a":10,"b":[20,"x",[null]],"c":{"d":true},"e":null}
// expect: {"a":10,"b":[20,"x",[null]],"c":{"d":true},"e":null}
// expect: ""
function main() throws JsonError {
  const v = JSON.parse(
    '{"a":1,"b":[2,"x",[null]],"c":{"d":true},"e":null}',
    (k, v): Json => {
      console.log(`${JSON.stringify(k)} ${JSON.stringify(v)}`);
      if (typeof v === "number") return v * 10;
      return v;
    },
  );
  console.log(JSON.stringify(v));
  console.log(JSON.stringify(JSON.parse("7", (k, _v) => k)));
}

// case: json_parse_reviver_typed
// expect: 2 20 [2,4]
// expect: caught JsonError
type Pair = { x: i64; y: i64 };
function doubled(_key: string, value: Json): Json {
  return typeof value === "number" ? value * 2 : value;
}
function main() throws JsonError {
  const p = JSON.parse<Pair>('{"x":1,"y":10}', doubled);
  const xs = JSON.parse<i64[]>("[1,2]", (_k, v) =>
    typeof v === "number" ? v * 2 : v,
  );
  console.log(p.x, p.y, JSON.stringify(xs));
  try {
    JSON.parse<Pair>('{"x":1,"y":2}', (k, v) => (k === "y" ? "two" : v));
  } catch (_e) {
    console.log("caught JsonError");
  }
}

// case: json_parse_reviver_type
// error: is not assignable to
function main() throws JsonError {
  console.log(JSON.stringify(JSON.parse("1", (k: string, v: i64) => v)));
}

// case: json_parse_reviver_arity
// error: 'JSON.parse' takes the text to read and a reviver
function main() throws JsonError {
  console.log(JSON.stringify(JSON.parse("1", (k, v) => v, 2)));
}

// case: json_field_attributes
// expect: {"user_id":7,"name":"ann","age":30,"roles":["admin"]}
// expect: 9 bo true 18 1 guest off
@derive(Json)
class User {
  @json.rename("user_id") id: i64 = 0;
  name: string = "";
  @json.skip cache: string | null = null;
  @json.default(18) age: i64 = 0;
  @json.default(["guest"]) roles: string[] = [];
  @json.skip
  @json.default("off")
  mode: string = "on";
}
function main(): void throws JsonError {
  let u = new User();
  u.id = 7;
  u.name = "ann";
  u.cache = "x";
  u.age = 30;
  u.roles = ["admin"];
  console.log(JSON.stringify(u));
  const back = JSON.parse<User>(`{"user_id":9,"name":"bo","cache":"ignored","mode":"read"}`);
  console.log(back.id, back.name, back.cache === null, back.age, back.roles.length, back.roles[0], back.mode);
}

// case: json_rename_missing
// expect: missing field 'user_id' at $
@derive(Json)
class P { @json.rename("user_id") id: i64 = 0; }
function main() {
  try {
    const p = JSON.parse<P>(`{"id":1}`);
    console.log(p.id);
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_skip_needs_default
// error: 'n' is left out of JSON by '@json.skip', so reading one needs a value for it
@derive(Json)
class P { @json.skip n: i64 = 0; }
function main() {
  console.log(JSON.stringify(new P()));
}

// case: json_default_wrong_type
// error: '@json.default("x")' doesn't fit the field 'n: i64'
@derive(Json)
class P { @json.default("x") n: i64 = 0; }
function main() {
  console.log(JSON.stringify(new P()));
}

// case: json_default_not_constant
// error: '@json.default' takes a constant: a number, string, boolean or null, or an array of them
@derive(Json)
class P { @json.default(Date.now()) n: f64 = 0; }
function main() {
  console.log(JSON.stringify(new P()));
}

// case: json_attribute_without_derive
// error: '@json.rename' applies to a field of a class with '@derive(Json)'
class P { @json.rename("m") n: i64 = 0; }
function main() {
  console.log(new P().n);
}

// case: json_path_reads
// expect: "ann" 3 null null
// expect: "x" true null
// expect: {"name":"x"} 2
// expect: "ann" 2
function name(v: Ref<Json>): Json {
  return v.user.name;
}
function main() {
  try {
    const v = JSON.parse("{\"user\": {\"name\": \"ann\", \"age\": 3}, \"items\": [{\"name\": \"x\"}], \"a/b\": 1, \"m~n\": 2}");
    console.log(JSON.stringify(name(v)), JSON.stringify(v.user.age), JSON.stringify(v.user.missing.deeper), JSON.stringify(v.items.name));
    console.log(JSON.stringify(v.at("/items/0/name")), JSON.stringify(v.at("/a~1b") === 1), JSON.stringify(v.at("/items/1")));
    const first = v.at("/items/0");
    console.log(JSON.stringify(first), JSON.stringify(v.at("/m~0n")));
    const user = v.user;
    console.log(JSON.stringify(user.name), JSON.stringify(user.at("/age") === 3 ? 2 : 0));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_pointer_edges
// expect: null null null null null
// expect: {"xs":[10,20]}
function main() {
  try {
    const v = JSON.parse("{\"xs\": [10, 20]}");
    console.log(JSON.stringify(v.at("/xs/01")), JSON.stringify(v.at("/xs/-")), JSON.stringify(v.at("/xs/-1")), JSON.stringify(v.at("/xs/2")), JSON.stringify(v.at("/xs/0/deeper")));
    console.log(JSON.stringify(v.at("")));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_pointer_without_slash
// error: a JSON Pointer is empty or starts with '/', like '/items'
function main() {
  try {
    const v = JSON.parse("{}");
    console.log(JSON.stringify(v.at("items")));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_path_write
// error: a 'Json' value's properties are read, not written
function main() {
  try {
    let v = JSON.parse("{}");
    v.a = 1;
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_parse_shared_strings
// expect: a long escape-free name|tags: first long tag, second long tag|café is escaped "quoted"
// expect: a long escape-free name!
// expect: kept after the input is gone
// expect: inner slice of a larger text
// expect: "Unexpected token \t in JSON at position 12"
// expect: 3 13 2
// Escape-free strings share the input's bytes and escaped ones are decoded; both outlive the input.
type Rec = { name: string; tags: string[]; note: string };
function keep(): string throws JsonError {
  const text = "{\"v\":\"kept after the input is gone\"}".repeat(1);
  const o = JSON.parse<{ v: string }>(text);
  return o.v;
}
function main(): void throws JsonError {
  const text = "{\"name\":\"a long escape-free name\",\"tags\":[\"first long tag\",\"second long tag\"],\"note\":\"caf\\u00e9 is escaped \\\"quoted\\\"\"}";
  const r = JSON.parse<Rec>(text);
  console.log(r.name + "|tags: " + r.tags.join(", ") + "|" + r.note);
  let name = r.name;
  name += "!";
  console.log(name);
  console.log(keep());
  const outer = "xx\"inner slice of a larger text\"yy";
  console.log(JSON.parse<string>(outer.slice(2, (outer.length as i64) - 2)));
  try {
    console.log(JSON.parse<string>("\"long text a\tb\""));
  } catch (e) {
    console.log(JSON.stringify(e.message));
  }
  const short = JSON.parse<string[]>("[\"abc\",\"exactly 13 by\",\"ok\"]");
  console.log(short[0]!.length, short[1]!.length, short[2]!.length);
}

// case: json_parse_long_runs
// expect: "0123456789abcde\nX0123456789abcdef0123"
// expect: 36 true
// expect: "Unexpected token \t in JSON at position 21"
// expect: "Unexpected end of JSON input"
// expect: "Unexpected non-whitespace character after JSON at position 46"
// Strings and white space longer than the scanner's sixteen-byte blocks, with what ends a run
// falling on either side of a block's edge.
function main(): void throws JsonError {
  const pretty = "{\n" + " ".repeat(20) + "\"k\": \"0123456789abcde\\nX0123456789abcdef0123\"" + "\n".repeat(20) + "}";
  console.log(JSON.stringify(JSON.parse<{ k: string }>(pretty).k));
  const accented = JSON.parse<string>("\"" + "a".repeat(15) + "\\u00e9" + "b".repeat(20) + "\"");
  console.log(accented.length, accented === "a".repeat(15) + "é" + "b".repeat(20));
  for (const bad of ["\"0123456789abcdefghij\tk\"", "\"" + "x".repeat(40)]) {
    try {
      JSON.parse<string>(bad);
    } catch (e) {
      console.log(JSON.stringify(e.message));
    }
  }
  try {
    JSON.parse<i64[]>("[1]" + " ".repeat(43) + "x");
  } catch (e) {
    console.log(JSON.stringify(e.message));
  }
}

// case: json_keys_in_declared_order
// expect: {"name":"ann","id":7,"zip":null}
// expect: {"z":1,"a":{"y":2,"b":3}}
// expect: {"name":"ann","id":7} {"name":"ann","nick":"a","id":7}
// expect: {"name":"ann","id":7} [{"name":"bo","id":8,"zip":"x"}]
// expect: {"zeta":true,"alpha":"x"}
// expect: {
// expect:   "z": 1,
// expect:   "a": {
// expect:     "y": 2,
// expect:     "b": 3
// expect:   }
// expect: }
// Keys are written in the order the type declares them, whatever order a literal gives them in.
type User = { name: string; id: i64; zip: string | null };
type Nested = { z: i64; a: { y: i64; b: i64 } };
type Maybe = { name: string; nick?: string; id: i64 };
function text<T>(x: T): string { return JSON.stringify(x); }
function main() {
  const u: User = { id: 7, zip: null, name: "ann" };
  console.log(JSON.stringify(u));
  const n: Nested = { a: { b: 3, y: 2 }, z: 1 };
  console.log(text(n.clone()));
  const m1: Maybe = { id: 7, name: "ann" };
  const m2: Maybe = { id: 7, nick: "a", name: "ann" };
  console.log(JSON.stringify(m1), JSON.stringify(m2));
  const o: Omit<User, "zip"> = { id: 7, name: "ann" };
  const list: User[] = [{ zip: "x", id: 8, name: "bo" }];
  console.log(JSON.stringify(o), JSON.stringify(list));
  console.log(JSON.stringify({ zeta: true, alpha: "x" }));
  console.log(JSON.stringify(n, null, 2));
}

// case: json_parse_fixed
// expect: 1 2.5 -3
// expect: 7 a b
// expect: 3 6
// expect: [1,2.5,-3]
// A fixed array reads exactly its length, at the top level and inside other values.
type Shot = { id: i64; tags: FixedArray<string, 2> };
function main() throws JsonError {
  const v = JSON.parse<FixedArray<f64, 3>>("[1, 2.5, -3]");
  console.log(v[0], v[1], v[2]);
  const s = JSON.parse<Shot>('{"tags": ["a", "b"], "id": 7}');
  console.log(s.id, s.tags[0], s.tags[1]);
  const grid = JSON.parse<FixedArray<i64, 2>[]>("[[1, 2], [3, 4]]");
  console.log(grid[1][0], grid[0][1] + grid[1][1]);
  console.log(JSON.stringify(v));
}

// case: json_parse_fixed_failures
// expect: expected an array of 3 at $
// expect: expected an array of 3 at $
// expect: expected f64 at $[1]
// expect: expected array at $
// expect: expected an array of 2 at $.tags
// expect: expected string at $.tags[1]
// expect: ok 0
// A fixed array of any other length fails as a tuple does, dropping what it read.
type Named = { tags: FixedArray<string, 2> };
function tryV(s: string) {
  try {
    const v = JSON.parse<FixedArray<f64, 3>>(s);
    console.log("ok", v[0]);
  } catch (e) {
    console.log(e.message);
  }
}
function tryN(s: string) {
  try {
    const n = JSON.parse<Named>(s);
    console.log("ok", n.tags[0]);
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  tryV("[1, 2]");
  tryV("[1, 2, 3, 4]");
  tryV('[1, "x", 3]');
  tryV("{}");
  tryN('{"tags": ["a", "c", "d"]}');
  tryN('{"tags": ["a", 1]}');
  try {
    const e = JSON.parse<FixedArray<i64, 0>>("[]");
    console.log("ok", e.length);
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_raw
// expect: {"label":"x","big":1e1000,"exact":12345678901234567890}
// expect: [1e1000,2]
// expect: "\u00e9"
// expect: true false
// expect: true false
// expect: 1e1000
// expect: Invalid value for JSON.rawJSON
// expect: Invalid value for JSON.rawJSON
// expect: Invalid value for JSON.rawJSON
// expect: Invalid value for JSON.rawJSON
// expect: bad
type Row = { label: string; big: RawJSON; exact: RawJSON };
function tryRaw(text: string) {
  try {
    console.log(JSON.rawJSON(text).rawJSON);
  } catch (e) {
    console.log(e.message.startsWith("Invalid") ? e.message : "bad");
  }
}
function main() throws JsonError {
  const row: Row = {
    label: "x",
    big: JSON.rawJSON("1e1000"),
    exact: JSON.rawJSON("12345678901234567890"),
  };
  console.log(JSON.stringify(row));
  const many: (RawJSON | i64)[] = [JSON.rawJSON("1e1000"), 2];
  console.log(JSON.stringify(many));
  console.log(JSON.stringify(JSON.rawJSON('"\\u00e9"')));
  const r = JSON.rawJSON("null");
  console.log(JSON.isRawJSON(r), JSON.isRawJSON(5));
  const first: RawJSON | i64 = JSON.rawJSON("1e1000");
  const second: RawJSON | i64 = 2;
  console.log(JSON.isRawJSON(first), JSON.isRawJSON(second));
  if (JSON.isRawJSON(first)) console.log(first.rawJSON);
  tryRaw("");
  tryRaw("{}");
  tryRaw("[1]");
  tryRaw(" 1");
  tryRaw("nope");
}

// case: json_raw_own_class
// expect: {"rawJSON":"1"} 1
class RawJSON {
  constructor(public rawJSON: string) {}
}
function main() throws JsonError {
  const own = new RawJSON("1");
  console.log(
    JSON.stringify({ rawJSON: own.rawJSON }),
    JSON.stringify(JSON.rawJSON("1")),
  );
}

// case: json_raw_parse_refused
// error: a 'RawJSON' can't be read from JSON
function main() {
  try {
    const r = JSON.parse<RawJSON>('{"rawJSON":"1"}');
    console.log(r.rawJSON);
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_recursive_union_time
// Each level's members are told apart only after the level inside it, so trying each member in full
// would take twice as long for every level more.
// expect: tagged ok true
// expect: escaped ok true
// expect: twice ok true
// expect: untagged ok true
// expect: alike ok true
// expect: missing missing field 'kind' at $.child true
// expect: cut Unexpected end of JSON input true
// expect: bad expected "b" at $.child.kind true
type Tagged =
  { child: Tagged | null; kind: "a" } | { child: Tagged | null; kind: "b" };
type Untagged = { c: Untagged | null; x: i64 } | { c: Untagged | null; y: i64 };
type Alike = { c: Alike | null; v: i64[] } | { c: Alike | null; v: string[] };
function read<T>(name: string, open: string, close: string, last: string) {
  const text = open.repeat(200) + "null" + close.repeat(199) + last;
  const started = performance.now();
  let result = "ok";
  try {
    const _read = JSON.parse<T>(text);
  } catch (e) {
    result = e.message
      .replaceAll(".child.child", "")
      .replaceAll("$.child.child", "$");
  }
  console.log(name, result, performance.now() - started < 1500);
}
function main() {
  const kind = ',"kind":"b"}';
  read<Tagged>("tagged", '{"child":', kind, kind);
  read<Tagged>("escaped", '{"child":', ',"kin\\u0064":"\\u0062"}', kind);
  read<Tagged>("twice", '{"kind":"b","child":', kind, kind);
  read<Untagged>("untagged", '{"c":', ',"y":3}', ',"y":3}');
  read<Alike>("alike", '{"c":', ',"v":["a"]}', ',"v":["a"]}');
  read<Tagged>("missing", '{"child":', "}", kind);
  read<Tagged>("cut", '{"child":', kind, "");
  read<Tagged>("bad", '{"child":', ',"kind":"c"}', kind);
}

// case: json_union_members_ruled_out
// What decides a member is only how long it takes to find: the first that reads still wins, and
// when none does the error is still that of the one which read furthest.
// expect: {"kind":1,"v":[true]}
// expect: {"kind":2,"v":["x"]}
// expect: {"kind":true,"v":null}
// expect: {"kind":null}
// expect: {"kind":null}
// expect: {"a":1,"b":2}
// expect: {"a":"s"}
// expect: expected i64 at $.b
// expect: missing field 'b' at $
// expect: expected 1 at $.kind
// expect: expected string at $.v[1]
// expect: expected boolean at $.v[0]
// expect: Unexpected token ] in JSON at position 11
// expect: expected null at $.kind
type Keyed =
  | { kind: 1; v: boolean[] }
  | { kind: 2; v: string[] }
  | { kind: true; v: null }
  | { kind: null; v?: i64 };
type Loose = { a: i64; b: i64 } | { a: string };
function read<T>(text: string) {
  try {
    console.log(JSON.stringify(JSON.parse<T>(text)));
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  read<Keyed>('{"v":[true],"kind":1.0}');
  read<Keyed>('{"v":[ "x" ] , "\\u006bind" : 2 , "else": {"kind":1}}');
  read<Keyed>('{"v":null,"kind":true}');
  read<Keyed>('{"kind":null}');
  read<Keyed>('{"v":null,"kind":null}');
  read<Loose>('{"a":1,"b":2}');
  read<Loose>('{"b":2,"a":"s"}');
  read<Loose>('{"a":1,"b":"2"}');
  read<Loose>('{"a":1}');
  read<Keyed>('{"kind":1,"kind":3}');
  read<Keyed>('{"v":["a",1],"kind":2}');
  read<Keyed>('{"kind":1,"v":["a"]}');
  read<Keyed>('{"v":[true,],"kind":1}');
  read<Keyed>('{"v":7,"kind":"no"}');
}

// case: json_optional_spelling_beside_refinements
// expect: {"a":{"z":1},"as":[{"z":1}]} {"a":{"z":1}}
// An empty optional field is left out of a class's field that holds a refinement too.
type Age = i64 & Range<0, 150>;
type A = { z: Age; o?: i64 };
@derive(Json)
class C {
  a: A;
  as: A[];
  constructor(a: A, as: A[]) {
    this.a = a;
    this.as = as;
  }
}
@derive(Json)
class Held<T> {
  a: T;
  constructor(a: T) {
    this.a = a;
  }
}
function main() {
  const z = 1 as Age;
  console.log(
    JSON.stringify(new C({ z }, [{ z }])),
    JSON.stringify(new Held<A>({ z })),
  );
}

// case: json_own_type_named_json
// expect: [ 1234568, 7, 'a', [ 100 ] ] [ 1234568, 7, 'a', [ 100 ] ]
// expect: [1,"b",[2,null],{"k":"c"}] [1,"b",[2,null],{"k":"c"}]
// A program's own `Json` of other members than std's, beside values JSON.parse gives untyped.
type Json = null | boolean | i64 | i32 | string | Json[];
function main() {
  const mine: Json = [1234568, 7 as i32, "a", [100]];
  const copy = mine.clone();
  console.log(mine, copy);
  try {
    const theirs = JSON.parse('[1,"b",[2,null],{"k":"c"}]');
    const again = theirs.clone();
    console.log(JSON.stringify(theirs), JSON.stringify(again));
  } catch (e) {
    console.log(e.message);
  }
}

// case: json_own_type_named_json_freed
// expect: a list kept nothing
// expect: a Map kept nothing
// expect: a copy kept nothing
// A program's own `Json` frees the strings it holds, as a type of any other name does.
import process from "node:process";
type Json = string | Json[] | null;
function made(i: i64): Json {
  return ["x".repeat(2000) + i, ["y".repeat(2000) + i], null];
}
function grown(what: string, make: (i: i64) => void): void {
  let before: i64 = 0;
  for (let i: i64 = 0; i < 1100; i++) {
    if (i === 100) before = process.memoryUsage().heapUsed;
    make(i);
  }
  const grew = process.memoryUsage().heapUsed - before;
  console.log(what, grew < 1000000 ? "kept nothing" : `kept ${grew} bytes`);
}
function main() {
  grown("a list", (i) => {
    if (JSON.stringify(made(i)).length < 4000) console.log("short");
  });
  grown("a Map", (i) => {
    const m = new Map<string, Json[]>([["k", [made(i)]]]);
    if (m.size !== 1) console.log("lost");
  });
  grown("a copy", (i) => {
    const one = made(i);
    const two = [one.clone(), one];
    if (JSON.stringify(two).length < 8000) console.log("short");
  });
}

// case: json_own_type_named_json_in_a_class
// expect: [ Box { v: [ 1234568, 7, 'a' ] } ] [ Box { v: [ 1, 'b', [Array] ] } ]
// One class holding the program's own `Json`, and one holding what JSON.parse gives.
type Json = null | boolean | i64 | i32 | string | Json[];
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
}
function main() {
  const mine: Json = [1234568, 7 as i32, "a"];
  const one = [new Box<Json>(mine)];
  try {
    const two = [new Box(JSON.parse('[1,"b",[2]]'))];
    console.log(one, two);
  } catch (e) {
    console.log(e.message);
  }
}

// case: recursive_union_members_keep_every_field
// JSON.parse keeps every field, whichever member of a recursive union is written first.
// expect: {"v":1,"next":{"v":2,"next":null}} {"v":3}
// expect: {"v":1,"next":{"v":2,"next":null}} {"v":3}
// expect: {"v":1,"k":[{"v":2,"k":[]},{"v":3}]} {"v":4}
// expect: {"v":1,"k":[{"v":2,"k":[]},{"v":3}]} {"v":4}
// expect: {"v":1,"next":{"v":2,"w":"w","next":{"v":3}}} {"v":4,"w":"x","next":null}
// expect: {"v":1,"next":{"v":2,"w":"w","next":{"v":3}}} {"v":4,"w":"x","next":null}
// expect: {"v":1,"next":{"v":2,"next":null}}
// expect: [{"v":1,"next":{"v":2,"next":null}}] 2
type L = { v: i64 };
type N = { v: i64; next: T | null };
type T = L | N;
type N2 = { v: i64; next: T2 | null };
type T2 = N2 | L;
type A = { v: i64; k: Ar[] };
type Ar = L | A;
type A2 = { v: i64; k: Ar2[] };
type Ar2 = A2 | L;
type M = { v: i64; next: Th | null };
type W = { v: i64; w: string; next: Th | null };
type Th = L | M | W;
type M2 = { v: i64; next: Th2 | null };
type W2 = { v: i64; w: string; next: Th2 | null };
type Th2 = W2 | L | M2;
type Named = T;
type Boxed = { of: Named[] };
function main(): void throws JsonError {
  const chain = `{"v":1,"next":{"v":2,"next":null}}`;
  const tree = `{"v":1,"k":[{"v":2,"k":[]},{"v":3}]}`;
  const three = `{"v":1,"next":{"v":2,"w":"w","next":{"v":3}}}`;
  const last = `{"v":4,"w":"x","next":null}`;
  console.log(
    JSON.stringify(JSON.parse<T>(chain)),
    JSON.stringify(JSON.parse<T>(`{"v":3}`)),
  );
  console.log(
    JSON.stringify(JSON.parse<T2>(chain)),
    JSON.stringify(JSON.parse<T2>(`{"v":3}`)),
  );
  console.log(
    JSON.stringify(JSON.parse<Ar>(tree)),
    JSON.stringify(JSON.parse<Ar>(`{"v":4}`)),
  );
  console.log(
    JSON.stringify(JSON.parse<Ar2>(tree)),
    JSON.stringify(JSON.parse<Ar2>(`{"v":4}`)),
  );
  console.log(
    JSON.stringify(JSON.parse<Th>(three)),
    JSON.stringify(JSON.parse<Th>(last)),
  );
  console.log(
    JSON.stringify(JSON.parse<Th2>(three)),
    JSON.stringify(JSON.parse<Th2>(last)),
  );
  console.log(JSON.stringify(JSON.parse<Named>(chain)));
  const boxed = JSON.parse<Boxed>(`{"of":[${chain}]}`);
  const first = boxed.of[0]!.clone();
  console.log(
    JSON.stringify(boxed.of),
    "next" in first && first.next !== null ? first.next.v : 0,
  );
}

// case: union_member_holding_every_field_read
// JSON.parse reads the member with a field for every key, whatever the types of those the members
// share and whichever is written first, so nothing in the text is dropped.
// expect: {"v":1,"z":2} {"v":3}
// expect: {"v":1,"z":2} {"v":3}
// expect: {"v":1,"z":2} {"v":3}
type Small = { v: i64 | null };
type Large = { v: string | i64; z: i64 };
type Plain = Small | Large;
type Turned = Large | Small;
@derive(Json)
class Dot {
  constructor(public v: i64) {}
}
@derive(Json)
class Pair {
  constructor(
    public v: i64,
    public z: i64,
  ) {}
}
type Shape = Dot | Pair;
function main(): void throws JsonError {
  const both = `{"v":1,"z":2}`;
  const one = `{"v":3}`;
  console.log(
    JSON.stringify(JSON.parse<Plain>(both)),
    JSON.stringify(JSON.parse<Plain>(one)),
  );
  console.log(
    JSON.stringify(JSON.parse<Turned>(both)),
    JSON.stringify(JSON.parse<Turned>(one)),
  );
  console.log(
    JSON.stringify(JSON.parse<Shape>(both)),
    JSON.stringify(JSON.parse<Shape>(one)),
  );
}

// case: union_text_reads_back_as_written
// JSON.parse reads a union's text as the member that keeps the most of it, the one written first
// where several keep all of it: no larger member is made of text that lacks what it adds, and no
// number is rounded where a member holds it.
// expect: true {"v":1} false {"v":1,"z":2}
// expect: {"v":9007199254740993,"next":null} {"v":1.5,"next":null}
// expect: {"e":"x","b":[1.5]} {"e":"x","b":[1.5],"next":null}
// expect: {"e":"y","b":[],"next":{"e":"x","b":[1.5]}}
// expect: {"x":null} {} {"y":2}
// expect: 9007199254740993 0.5 [9007199254740993]
@derive(Json)
class A {
  constructor(public v: i64) {}
}
@derive(Json)
class B {
  v: i64 = 0;
  @json.default(7)
  z: i64 = 0;
}
type Whole = { v: i64; next: Num | null };
type Part = { v: f64; next: Num | null; z?: string };
type Num = Part | Whole;
type Tree = { e: string; b: f64[]; next: Node | null };
type Leaf = { e: string; b: f64[] };
type Node = Tree | Leaf;
type May = { x?: i64; y?: i64 };
type Must = { x: i64 | null };
type Listed = { l: f64[] } | { l: i64[] };
function main(): void throws JsonError {
  const a = JSON.parse<B | A>(JSON.stringify(new A(1)));
  const b = JSON.parse<A | B>(`{"v":1,"z":2}`);
  console.log(
    a instanceof A,
    JSON.stringify(a),
    b instanceof A,
    JSON.stringify(b),
  );
  const n: Num = { v: 9007199254740993, next: null };
  console.log(
    JSON.stringify(JSON.parse<Num>(JSON.stringify(n))),
    JSON.stringify(JSON.parse<Num>(`{"v":1.5,"next":null}`)),
  );
  const leaf = `{"e":"x","b":[1.5]}`;
  console.log(
    JSON.stringify(JSON.parse<Node>(leaf)),
    JSON.stringify(JSON.parse<Node>(`{"e":"x","b":[1.5],"next":null}`)),
  );
  console.log(
    JSON.stringify(JSON.parse<Node>(`{"e":"y","b":[],"next":${leaf}}`)),
  );
  console.log(
    JSON.stringify(JSON.parse<May | Must>(`{"x":null}`)),
    JSON.stringify(JSON.parse<May | Must>(`{}`)),
    JSON.stringify(JSON.parse<May | Must>(`{"y":2}`)),
  );
  const listed = JSON.parse<Listed>(`{"l":[9007199254740993]}`);
  console.log(
    JSON.stringify(JSON.parse<f64 | i64>("9007199254740993")),
    JSON.stringify(JSON.parse<f64 | i64>("0.5")),
    JSON.stringify(listed.l),
  );
}

// case: json_optional_in_recursive_types
// expect: {"id":1,"leaf":{"a":null},"list":[{"a":1}],"map":{"k":{"a":2,"y":"s"}},"pair":[{"a":null},{"id":2,"leaf":{"a":3},"list":[],"map":{}}],"kids":[{"a":4},{"id":3,"leaf":{"a":5},"list":[],"map":{}}]}
// expect: true
// expect: {"value":{"a":6},"next":{"value":{"a":7,"y":"t"}}}
// expect: {"tree":{"id":4,"leaf":{"a":8},"list":[],"map":{}}}
// An optional field left out isn't written, however deep in a type holding itself it is, while a
// field that may be null and is stays `null`.
type Leaf = { a: i64 | null; y?: string };
type Tree = {
  id: i64;
  note?: string;
  leaf: Leaf;
  list: Leaf[];
  map: Map<string, Leaf>;
  pair?: [Leaf, Tree];
  kids?: (Tree | Leaf)[];
};
type Chain<T> = { value: T; next?: Chain<T> };
@derive(Json)
class Holder {
  tree: Tree;
  constructor(tree: Tree) {
    this.tree = tree;
  }
}
function tree(id: i64, a: i64): Tree {
  return { id, leaf: { a }, list: [], map: new Map<string, Leaf>() };
}
function main(): void throws JsonError {
  const t: Tree = {
    id: 1,
    leaf: { a: null },
    list: [{ a: 1 }],
    map: new Map<string, Leaf>([["k", { a: 2, y: "s" }]]),
    pair: [{ a: null }, tree(2, 3)],
    kids: [{ a: 4 }, tree(3, 5)],
  };
  const text = JSON.stringify(t);
  console.log(text);
  console.log(JSON.stringify(JSON.parse<Tree>(text)) === text);
  const c: Chain<Leaf> = { value: { a: 6 }, next: { value: { a: 7, y: "t" } } };
  console.log(JSON.stringify(c));
  console.log(JSON.stringify(new Holder(tree(4, 8))));
}

// case: json_optional_through_spread_and_rest
// expect: {"a":1,"b":2}
// expect: {"b":null}
// expect: {"a":3,"b":null,"y":"s"}
// expect: {"a":1,"y":null}
// A spread and an object pattern's rest leave out an optional field that is empty, and a field
// written after a spread is the one it says.
type Leaf = { a: i64; b: i64 | null; y?: string };
function main() {
  const l: Leaf = { a: 1, b: null };
  console.log(JSON.stringify({ ...l, b: 2 }));
  const { a, ...rest } = l;
  console.log(JSON.stringify(rest));
  const full: Leaf = { a: 3, b: null, y: "s" };
  console.log(JSON.stringify({ ...l, ...full }));
  const none: string | null = null;
  const part: { a: i64; y?: string } = { a };
  console.log(JSON.stringify({ ...part, y: none }));
}

// case: json_unknown_key_at_every_level
// expect: {"v":1,"next":{"v":2,"next":{"v":3,"next":null}}}
// expect: {"v":1}
// A key no member knows, at each level of a list, doesn't make the member that ends the list the
// one that loses least: what it would drop counts with everything in it.
type Leaf = { v: i64 };
type Node = { v: i64; next: List | null };
type List = Leaf | Node;
function main(): void throws JsonError {
  const text = `{"v":1,"x":1,"next":{"v":2,"x":1,"next":{"v":3,"x":1,"next":null}}}`;
  console.log(JSON.stringify(JSON.parse<List>(text)));
  console.log(JSON.stringify(JSON.parse<List>(`{"v":1,"x":1}`)));
}

// case: json_unknown_keys_nested_deep
// timeout: 15
// expect: 100
// expect: Unexpected token x in JSON at position 1012501
// Each member would pass over what the next level holds, so a text read again at every level would
// take far longer than this may.
type Tree = { a?: i64 } | { b?: i64 } | { c?: i64 } | { d?: i64 } | { e?: i64 } | { r?: Tree };
function main(): void throws JsonError {
  const one = `{"zz":1,"r":`.repeat(500) + "{}" + "}".repeat(500);
  const text = "[" + (one + ",").repeat(99) + one + "]";
  console.log(JSON.parse<Tree[]>(text).length);
  try {
    JSON.parse<Tree>(`{"zz":1,"r":`.repeat(500) + "[" + "1,".repeat(503250) + "x");
  } catch (e) {
    console.log(e.message);
  }
}

// case: optional_null_field_left_out
// A field written `v?: null` never holds anything, so it is never written.
// expect: {"w":1}
// expect: { w: 1 }
// expect: null
type T = { q?: i64 } | { w: i64; x?: string; v?: null } | null;
function main(): void throws JsonError {
  const t = JSON.parse<T>(`{"w":1,"v":null}`);
  console.log(JSON.stringify(t));
  console.log(t);
  console.log(JSON.stringify(JSON.parse<T>("null")));
}

// case: declared_key_order_not_overridden_by_literal
// expect: {"a":1,"b":2} {"a":3,"b":4}
// expect: {"d":2,"c":1}
type Pair = { a: i64; b: i64 };
function main(): void {
  const flipped: Pair = { b: 2, a: 1 };
  const normal: Pair = { a: 3, b: 4 };
  console.log(JSON.stringify(flipped), JSON.stringify(normal));
  console.log(JSON.stringify({ d: 2, c: 1 }));
}

// case: overlapping_object_union_optional_fields
// expect: {"a":1,"b":2}
// expect: {"a":1,"c":3}
// expect: {"a":1,"d":null}
// expect: {"a":1}
type U1 = { a: i64; b?: i64; d: i64 | null };
type U2 = { a: i64; c?: i64 };
type U3 = { a: i64; b?: i64 };
type Overlap = U1 | U2 | U3;
function main(): void throws JsonError {
  console.log(JSON.stringify(JSON.parse<Overlap>(`{"a":1,"b":2}`)));
  console.log(JSON.stringify(JSON.parse<Overlap>(`{"a":1,"c":3}`)));
  console.log(JSON.stringify(JSON.parse<Overlap>(`{"a":1,"d":null}`)));
  console.log(JSON.stringify(JSON.parse<Overlap>(`{"a":1}`)));
}


// case: json_parse_optional_null_field_omitted
// expect: {"a":1}
type OptNull = { a: i64; v?: null };
function main(): void throws JsonError {
  const parsed = JSON.parse<OptNull>(`{"a":1}`);
  console.log(JSON.stringify(parsed));
}

// case: json_parse_unknown_key_malformed
// expect: Unexpected token @ in JSON at position 11
// expect: Unexpected token 2 in JSON at position 11
function check(s: string): string {
  try {
    const _v = JSON.parse<{ a: i64 }>(s);
    return "ok";
  } catch (e) {
    return e.message;
  }
}
function main(): void {
  console.log(check(`{"a":1,"b":@}`));
  console.log(check(`{"a":1,"b" 2}`));
}
