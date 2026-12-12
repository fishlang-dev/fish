// The calls scripts/stdfuzz.fsh generates and how it compares their outputs, in process,
// importing only the logic: neither fishc nor Bun runs here.
import {
  agree,
  allowed,
  declaredMembers,
  fishProgram,
  generate,
  globbed,
  outputs,
  refusedCase,
  Rng,
  rules,
  stringTable,
  templates,
  type Case,
  type Template,
} from "../../scripts/fuzzcases.fsh";

const CLASS = [
  "class Thing {",
  "  #x: i64;",
  "  constructor(x: i64) { this.#x = x; }",
  "  static make(text: string, base?: string | Thing): i64 {",
  "  get size(): i64 { return this.#x; }",
  "  private hidden(): i64 { return 1; }",
  "  bump(this: Mut<this>, by: i64, times?: i64): i64 {",
  "  set size(value: i64) {",
  "  clone(): Thing {",
  "}",
  "function after(): i64 { return 0; }",
].join("\n");

test("a class's public members are read with their parameters, the receiver's mutability apart", () => {
  const got = declaredMembers(CLASS, "Thing");
  assert(
    got.map((m) => `${m.kind} ${m.name}`).join(",") ===
      "static make,get size,method bump,method clone",
    got.map((m) => m.name).join(","),
  );
  assert(
    got[2]!.mutates &&
      got[2]!.params.length === 2 &&
      got[2]!.params[0]!.type === "i64" &&
      !got[2]!.params[0]!.optional &&
      got[2]!.params[1]!.optional,
  );
  assert(got[0]!.params[1]!.type === "string | Thing");
  assert(declaredMembers(CLASS, "Other").length === 0);
});

test("the checker's string table gives each method's parameters, how many are needed, and its result", () => {
  const src =
    'export function stringMethods(typing: Mut<Typing>) {\n  return {\n    at: [["i64"], text, 1],\n    padStart: [["usize", "string"], "string", 1],\n    trim: [[], "string", 0],\n  };\n}\n';
  const got = stringTable(src);
  assert(got.length === 3);
  assert(
    got[0]!.returns === "string | null" &&
      got[1]!.params.length === 2 &&
      !got[1]!.params[0]!.optional &&
      got[1]!.params[1]!.optional,
  );
  assert(got[2]!.params.length === 0);
});

test("templates call each declared member with each count of optional arguments, catching a throwing receiver", () => {
  let sources = new Map<string, string>();
  sources.set(
    "src/std/url-lib.fsh",
    'class URL {\n  static canParse(url: string, base?: string | URL): boolean {\n  get href(): string { return ""; }\n}\n',
  );
  sources.set(
    "src/std/date.fsh",
    "class Date {\n  setUTCHours(this: Mut<this>, hours: i64, minutes?: i64): i64 {\n}\n",
  );
  const all = templates(sources);
  const of = (call: string) =>
    all.filter((t) => t.call === call).map((t) => t.body);
  assert(of("url.canParse").join("|") === "console.log(URL.canParse({url}));");
  assert(
    of("url.href")[0]!.startsWith(
      "try {\n  const r = new URL({url});\n  console.log(r.href);",
    ),
  );
  assert(
    of("date.setUTCHours").length === 2 &&
      of("date.setUTCHours")[1]!.includes("r.setUTCHours({dint}, {dint})"),
  );
  assert(of("array.at").length === 1 && of("json.parse").length === 1);
});

test("one seed gives the same calls, and an area keeps only its own", () => {
  const all: Template[] = [
    { call: "a.x", body: "console.log({size});" },
    { call: "b.y", body: "{ console.log({int}); }" },
  ];
  let r1 = new Rng(42);
  let r2 = new Rng(42);
  const one = generate(r1, all, [], 20);
  const two = generate(r2, all, [], 20);
  assert(
    one.map((c) => c.body).join("\n") === two.map((c) => c.body).join("\n"),
  );
  let r3 = new Rng(7);
  const only = generate(r3, all, ["b"], 10);
  assert(
    only.length === 10 &&
      only.every(
        (c) =>
          c.call === "b.y" &&
          c.body.startsWith("{ console.log(") &&
          !c.body.includes("{int}"),
      ),
  );
});

test("the generator's products stay in range for any seed", () => {
  let r = new Rng(-9007199254740991);
  for (let i = 0; i < 1000; i++) {
    const n = r.below(7);
    assert(n >= 0 && n < 7);
  }
});

test("a case's output is read by its marker, and a fishc error is traced to its case", () => {
  const cases: Case[] = [
    { call: "a.x", body: "console.log(1);" },
    { call: "a.y", body: "const v = 2;\nconsole.log(v);" },
  ];
  const p = fishProgram(cases);
  const lines = p.text.split("\n");
  assert(
    lines[(p.lines[1]! - 1) as usize]!.trim() === "const v = 2;",
    lines.join("\n"),
  );
  const got = outputs("@@stdfuzz 0\n1\n@@stdfuzz 1\na\n\nb\n");
  assert(
    got.get(0) === "1" && got.get(1) === "a\n\nb" && got.get(2) === undefined,
  );
  const refused = refusedCase(
    `/tmp/main.fsh:${p.lines[1]! + 1}:3: error[E0101]: no such thing\n`,
    p.lines,
  );
  assert(refused.at === 1 && refused.message === "no such thing");
  assert(refusedCase("error: clang failed\n", p.lines).at === -1);
});

test("a throw under Bun agrees with a panic in Fish after the same output", () => {
  assert(agree("1\n<throws>", "1\n<panics>"));
  assert(!agree("2\n<throws>", "1\n<panics>"));
  assert(!agree("<panics>", "<throws>"));
});

test("allow-list patterns match a call and both outputs, with any run of characters for a star", () => {
  assert(
    globbed("*", "") &&
      globbed("a*c", "abbc") &&
      globbed("a*b*c", "abc") &&
      !globbed("a*c", "ab") &&
      !globbed("ab*b", "ab"),
  );
  const list = rules(
    "# comment\n## why one\nstring.* : undefined\\n* -> null\\n*\n## why two\nnumber.parse* : NaN -> null\nnot a rule\n",
  );
  assert(
    list.length === 2 &&
      list[0]!.why === "why one" &&
      list[0]!.bun === "undefined\n*",
  );
  assert(allowed(list, "string.at", "undefined\nx", "null\nx") === "why one");
  assert(allowed(list, "number.parseInt", "NaN", "null") === "why two");
  assert(allowed(list, "number.parseInt", "NaN", "0") === "");
});
