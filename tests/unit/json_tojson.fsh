// Class toJSON() methods in JSON.stringify: alone, nested, with @derive(Json), generics,
// inheritance, zero leaks, E0509 refusals, and JS backend.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-json-tojson-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(
      ran.status === 0,
      `${name} exited with status ${ran.status ?? -1}`,
    );
    same(text(ran.stdout), expected, `${name} stdout`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

function refuses(name: string, src: string, code: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-json-tojson-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    let gotCode = "";
    try {
      analyze(cachedSession(), src, program);
    } catch (e) {
      if (e instanceof CompileError) gotCode = e.code;
      else gotCode = e.message;
    }
    same(gotCode, code, `${name} error code`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

test(
  "JSON.stringify calls toJSON() on classes without @derive(Json) alone and nested with zero leaks",
  () => {
    runs(
      "basic",
      `class Label {
  prefix: string;
  name: string;
  constructor(prefix: string, name: string) {
    this.prefix = prefix;
    this.name = name;
  }
  toJSON(): string {
    return \`\${this.prefix}:\${this.name}\`;
  }
}

class Metric {
  value: number;
  constructor(value: number) {
    this.value = value;
  }
  toJSON(): number {
    return this.value * 2;
  }
}

class Pair {
  a: string;
  b?: string;
  constructor(a: string, b?: string) {
    this.a = a;
    this.b = b;
  }
  toJSON(): { first: string; second?: string } {
    return { first: this.a.clone(), second: this.b?.clone() };
  }
}

class Tags {
  items: string[];
  constructor(items: string[]) {
    this.items = items;
  }
  toJSON(): string[] {
    let out: string[] = [];
    for (const s of this.items) out.push(\`#\${s}\`);
    return out;
  }
}

class Outer {
  label: Label;
  constructor(label: Label) {
    this.label = label;
  }
  toJSON(): Label {
    return new Label(this.label.prefix.clone(), this.label.name.clone());
  }
}

class Borrowed {
  text: string;
  constructor(text: string) {
    this.text = text;
  }
  toJSON(this: Ref<this>): Ref<string> {
    return this.text;
  }
}

class OptParam {
  n: number;
  constructor(n: number) {
    this.n = n;
  }
  toJSON(key?: string, tag: string = "v"): string {
    return \`\${tag}:\${key ?? "root"}:\${this.n}\`;
  }
}

@derive(Json)
class Envelope {
  label: Label = new Label("a", "b");
  metric: Metric = new Metric(5);
}

function main(): void {
  const lbl = new Label("env", "prod");
  console.log(JSON.stringify(lbl));
  console.log(JSON.stringify(new Metric(21)));
  console.log(JSON.stringify(new Pair("hello")));
  console.log(JSON.stringify(new Pair("hello", "world")));
  console.log(JSON.stringify(new Tags(["a", "b"])));
  console.log(JSON.stringify(new Outer(new Label("k", "v"))));
  console.log(JSON.stringify(new Borrowed("direct")));
  console.log(JSON.stringify(new OptParam(7)));

  const obj = { lbl: new Label("x", "y"), count: new Metric(3) };
  console.log(JSON.stringify(obj));

  const arr: Label[] = [new Label("a", "1"), new Label("b", "2")];
  console.log(JSON.stringify(arr));

  const tup: [Label, Metric] = [new Label("t", "1"), new Metric(4)];
  console.log(JSON.stringify(tup));

  let m = new Map<string, Label>();
  m.set("k", new Label("m", "v"));
  console.log(JSON.stringify(m));

  const u1: Label | null = new Label("u", "yes");
  const u2: Label | null = null;
  console.log(JSON.stringify(u1), JSON.stringify(u2));

  const env = new Envelope();
  console.log(JSON.stringify(env));

  const unk: unknown = new Label("unk", "ok");
  console.log(JSON.stringify(unk));

  console.log(JSON.stringify(new Pair("hi", "there"), ["first"]));
}
`,
      `"env:prod"
42
{"first":"hello"}
{"first":"hello","second":"world"}
["#a","#b"]
"k:v"
"direct"
"v:root:7"
{"lbl":"x:y","count":6}
["a:1","b:2"]
["t:1",8]
{"k":"m:v"}
"u:yes" null
{"label":"a:b","metric":10}
"unk:ok"
{"first":"hi"}
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "toJSON() overrides @derive(Json) for JSON.stringify while JSON.parse<T> still uses @derive(Json)",
  () => {
    runs(
      "both",
      `@derive(Json)
class User {
  name: string = "";
  secret: string = "";
  toJSON() {
    return { name: this.name.clone(), redacted: true };
  }
}

@derive(Json)
class Team {
  lead: User = new User();
}

function main(): void throws JsonError {
  let u = new User();
  u.name = "ada";
  u.secret = "hunter2";
  console.log(JSON.stringify(u));

  let t = new Team();
  t.lead = u;
  console.log(JSON.stringify(t));

  const parsed = JSON.parse<User>(\`{"name":"grace","secret":"s3cr3t"}\`);
  console.log(parsed.name, parsed.secret);
  console.log(JSON.stringify(parsed));
}
`,
      `{"name":"ada","redacted":true}
{"lead":{"name":"ada","redacted":true}}
grace s3cr3t
{"name":"grace","redacted":true}
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "generic classes and inherited or overridden toJSON() methods work in JSON.stringify",
  () => {
    runs(
      "generic-inherit",
      `class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
  toJSON(): { boxed: T } {
    return { boxed: this.value.clone() };
  }
}

class Base {
  id: number;
  constructor(id: number) {
    this.id = id;
  }
  toJSON(): string {
    return \`base:\${this.id}\`;
  }
}

class Child extends Base {
  extra: string;
  constructor(id: number, extra: string) {
    super(id);
    this.extra = extra;
  }
}

class CustomChild extends Base {
  extra: string;
  constructor(id: number, extra: string) {
    super(id);
    this.extra = extra;
  }
  override toJSON(): string {
    return \`custom:\${this.id}:\${this.extra}\`;
  }
}

function main(): void {
  console.log(JSON.stringify(new Box<number>(99)));
  console.log(JSON.stringify(new Box<string>("hi")));
  console.log(JSON.stringify(new Child(1, "ignored")));
  console.log(JSON.stringify(new CustomChild(2, "kept")));
}
`,
      `{"boxed":99}
{"boxed":"hi"}
"base:1"
"custom:2:kept"
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "JSON.parse<T> still refuses classes with only toJSON(), and JSON.stringify refuses invalid or cyclic toJSON()",
  () => {
    refuses(
      "parse-only-tojson",
      `class Token {
  raw: string = "";
  toJSON(): string {
    return this.raw.clone();
  }
}
function main(): void throws JsonError {
  const _t = JSON.parse<Token>(\`"abc"\`);
}
`,
      "E0509",
    );

    refuses(
      "parse-nested-tojson",
      `class Token {
  raw: string = "";
  toJSON(): string {
    return this.raw.clone();
  }
}
@derive(Json)
class Holder {
  token: Token = new Token();
}
function main(): void throws JsonError {
  const _h = JSON.parse<Holder>(\`{"token":"abc"}\`);
}
`,
      "E0509",
    );

    refuses(
      "non-json-return",
      `class Bad {
  toJSON(): bigint {
    return 1n;
  }
}
function main(): void {
  console.log(JSON.stringify(new Bad()));
}
`,
      "E0509",
    );

    refuses(
      "required-param",
      `class Bad {
  toJSON(key: string): string {
    return key;
  }
}
function main(): void {
  console.log(JSON.stringify(new Bad()));
}
`,
      "E0509",
    );

    refuses(
      "throwing-tojson",
      `class Bad {
  toJSON(): string throws Error {
    throw new Error("nope");
  }
}
function main(): void {
  console.log(JSON.stringify(new Bad()));
}
`,
      "E0509",
    );

    refuses(
      "private-tojson",
      `class Bad {
  private toJSON(): string {
    return "x";
  }
}
function main(): void {
  console.log(JSON.stringify(new Bad()));
}
`,
      "E0509",
    );

    refuses(
      "mut-this-tojson",
      `class Bad {
  x: number = 0;
  toJSON(this: Mut<this>): number {
    this.x += 1;
    return this.x;
  }
}
function main(): void {
  console.log(JSON.stringify(new Bad()));
}
`,
      "E0509",
    );

    refuses(
      "cyclic-self",
      `class Self {
  x: number = 1;
  toJSON(): Self {
    return new Self();
  }
}
function main(): void {
  console.log(JSON.stringify(new Self()));
}
`,
      "E0509",
    );

    refuses(
      "cyclic-mutual",
      `class A {
  toJSON(): B {
    return new B();
  }
}
class B {
  toJSON(): A {
    return new A();
  }
}
function main(): void {
  console.log(JSON.stringify(new A()));
}
`,
      "E0509",
    );

    refuses(
      "cyclic-nested",
      `class Wrap {
  toJSON(): { self: Wrap } {
    return { self: new Wrap() };
  }
}
function main(): void {
  console.log(JSON.stringify(new Wrap()));
}
`,
      "E0509",
    );

    refuses(
      "cyclic-array-container-first",
      `class A {
  toJSON(): A[] {
    return [new A()];
  }
}
function main(): void {
  console.log(JSON.stringify([new A()]));
}
`,
      "E0509",
    );

    refuses(
      "cyclic-object-container-first",
      `class Wrap {
  toJSON(): { self: Wrap } {
    return { self: new Wrap() };
  }
}
function main(): void {
  console.log(JSON.stringify({ self: new Wrap() }));
}
`,
      "E0509",
    );

    refuses(
      "cyclic-derived-wrapper-first",
      `class Wrap {
  toJSON(): Box {
    return new Box();
  }
}
@derive(Json)
class Box {
  w: Wrap = new Wrap();
}
function main(): void {
  console.log(JSON.stringify(new Box()));
}
`,
      "E0509",
    );
  },
  { timeout: 60_000 },
);

test(
  "unknown-only toJSON() using closures and generic helpers compiles and runs with zero leaks",
  () => {
    runs(
      "unknown-closure-generic",
      `function wrapItem<T>(x: T): { v: T } {
  return { v: x };
}

class ListHolder<T> {
  items: T[];
  constructor(items: T[]) {
    this.items = items;
  }
  toJSON(): { v: T }[] {
    return this.items.map((x) => wrapItem<T>(x.clone()));
  }
}

function main(): void {
  const u: unknown = new ListHolder<string>(["a", "b"]);
  console.log(JSON.stringify(u));
}
`,
      `[{"v":"a"},{"v":"b"}]
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "JS backend invokes toJSON() in JSON.stringify and preserves @derive(Json) in JSON.parse",
  () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-json-tojson-js-"));
      const src = `class Tag {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  toJSON(): string {
    return \`tag:\${this.name}\`;
  }
}

@derive(Json)
class Account {
  id: number = 0;
  secret: string = "";
  toJSON(): { id: number } {
    return { id: this.id };
  }
}

class Base {
  n: number;
  constructor(n: number) {
    this.n = n;
  }
  toJSON(): number {
    return this.n + 1;
  }
}

class Sub extends Base {
  constructor(n: number) {
    super(n);
  }
}

function main(): void throws JsonError {
  console.log(JSON.stringify(new Tag("alpha")));
  console.log(JSON.stringify({ t: new Tag("beta") }));
  const acc = JSON.parse<Account>(\`{"id":7,"secret":"pw"}\`);
  console.log(acc.id, acc.secret);
  console.log(JSON.stringify(acc));
  console.log(JSON.stringify(new Sub(41)));
}
`;
      const file = join(dir, "main.fsh");
      writeFileSync(file, src);
      const made = analyze(cachedSession(), src, file);
      const js = jsModule(made.checked, {
        src,
        file,
        sources: [],
        release: false,
        library: false,
      }).js;
      const out = join(dir, "main.mjs");
      writeFileSync(out, js);
      const ran = spawnSync("node", [out]);
      same(text(ran.stderr), "", "JS stderr");
      assert(
        ran.status === 0,
        `node exited with status ${ran.status ?? -1}`,
      );
      same(
        text(ran.stdout),
        `"tag:alpha"
{"t":"tag:beta"}
7 pw
{"id":7}
42
`,
        "JS stdout",
      );
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 60_000 },
);
