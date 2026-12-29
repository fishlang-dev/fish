// A file's part of the IR is divided once its functions' text passes a limit: each part defines
// its share, in the IR's order, and declares what it calls of the others'.
import { structCost } from "../../src/layout.fsh";
import { Functions, split as divided, syncUnwind } from "../../src/split.fsh";

type Halves = {
  std: string[];
  groups: Map<string, string>;
  program: string;
  rest: string[];
};

function split(
  ir: string[],
  std: string[],
  own: string[],
  groups: Ref<Map<string, string[]>>,
  limit: usize = 0,
  defines: Functions = new Functions(0),
  unwind = false,
): Halves {
  try {
    const {
      std: s,
      groups: g,
      program,
      rest,
    } = divided(ir, std, own, groups, limit, defines, unwind, (text) => text);
    return { std: s, groups: g, program, rest };
  } catch (e) {
    assert(false, e.message);
  }
  return { std: [], groups: new Map<string, string>(), program: "", rest: [] };
}

function ir(): string {
  const lines = [
    'define internal void @"fsh.a"() {',
    "entry:",
    '  call void @"fsh.b"()',
    "  ret void",
    "}",
    "",
    'define internal void @"fsh.b"() {',
    "entry:",
    "  ret void",
    "}",
    "",
    'define internal void @"fsh.main"() {',
    "entry:",
    '  call void @"fsh.a"()',
    "  ret void",
    "}",
    "",
  ];
  return lines.join("\n");
}

function groups(): Map<string, string[]> {
  return new Map<string, string[]>([["f.fsh", ['@"fsh.a"', '@"fsh.b"']]]);
}

const OWN = ['@"fsh.a"', '@"fsh.b"', '@"fsh.main"'];

test("a file's functions stay one part with no limit", () => {
  const halves = split([ir()], [], [...OWN], groups());
  assert([...halves.groups.keys()].join(" ") === "f.fsh", "one part");
  const part = halves.groups.get("f.fsh") ?? "";
  assert(
    part.includes('define void @"fsh.a"()') &&
      part.includes('define void @"fsh.b"()'),
    part,
  );
});

test("a file's functions over the limit are divided, each part declaring the others'", () => {
  const halves = split([ir()], [], [...OWN], groups(), 1);
  assert(
    [...halves.groups.keys()].join(" ") === "f.fsh f.fsh#2",
    [...halves.groups.keys()].join(" "),
  );
  const first = halves.groups.get("f.fsh") ?? "";
  const second = halves.groups.get("f.fsh#2") ?? "";
  assert(
    first.includes('define void @"fsh.a"()') &&
      first.includes('declare void @"fsh.b"()'),
    first,
  );
  assert(!first.includes('define void @"fsh.b"()'), first);
  assert(
    second.includes('define void @"fsh.b"()') && !second.includes("fsh.a"),
    second,
  );
  assert(
    halves.program.includes('define void @"fsh.main"()') &&
      halves.program.includes('declare void @"fsh.a"()'),
    halves.program,
  );
});

test("a limit a file's functions fit under divides nothing", () => {
  const halves = split([ir()], [], [...OWN], groups(), 100000);
  assert([...halves.groups.keys()].join(" ") === "f.fsh", "one part");
});

test("the program's own functions over the limit are divided, the first part keeping the rest", () => {
  const halves = split([ir()], [], [...OWN], new Map<string, string[]>(), 1);
  assert(halves.rest.length === 2, `${halves.rest.length} more parts`);
  assert(
    halves.program.includes('define void @"fsh.a"()') &&
      halves.program.includes('declare void @"fsh.b"()'),
    halves.program,
  );
  assert(
    halves.rest[1]!.includes('define void @"fsh.main"()') &&
      halves.rest[1]!.includes('declare void @"fsh.a"()'),
    halves.rest[1]!,
  );
  assert(
    split([ir()], [], [...OWN], new Map<string, string[]>()).rest.length === 0,
    "divided with no limit",
  );
});

test("std's functions over the limit are divided as a file's are", () => {
  const std = ['@"fsh.a"', '@"fsh.b"'];
  const whole = split(
    [ir()],
    [...std],
    ['@"fsh.main"'],
    new Map<string, string[]>(),
  );
  assert(whole.std.length === 1, `${whole.std.length} parts`);
  const halves = split(
    [ir()],
    [...std],
    ['@"fsh.main"'],
    new Map<string, string[]>(),
    1,
  );
  assert(halves.std.length === 2, `${halves.std.length} parts`);
  assert(
    halves.std[0]!.includes('define void @"fsh.a"()') &&
      halves.std[0]!.includes('declare void @"fsh.b"()'),
    halves.std[0]!,
  );
  assert(
    halves.std[1]!.includes('define void @"fsh.b"()') &&
      !halves.std[1]!.includes("fsh.a"),
    halves.std[1]!,
  );
});

// Two instances of `walk` with the same text, each called by an instance of `visit`, and `main`
// calling both `visit`s. `differs` gives the second `walk` text of its own.
function instances(differs: boolean): string {
  const lines = [
    'define internal i64 @"fsh.walk#aaaaaa"(i64 %n) {',
    "entry:",
    '  %r = call i64 @"fsh.walk#aaaaaa"(i64 %n)',
    "  ret i64 %r",
    "}",
    "",
    'define internal i64 @"fsh.walk#bbbbbb"(i64 %n) {',
    "entry:",
    '  %r = call i64 @"fsh.walk#bbbbbb"(i64 %n)',
    differs ? "  ret i64 0" : "  ret i64 %r",
    "}",
    "",
    'define internal i64 @"fsh.visit#bbbbbb"(i64 %n) {',
    "entry:",
    '  %r = call i64 @"fsh.walk#bbbbbb"(i64 %n)',
    "  ret i64 %r",
    "}",
    "",
    'define internal i64 @"fsh.visit#aaaaaa"(i64 %n) {',
    "entry:",
    '  %r = call i64 @"fsh.walk#aaaaaa"(i64 %n)',
    "  ret i64 %r",
    "}",
    "",
    'define internal i64 @"fsh.main"() {',
    "entry:",
    '  %a = call i64 @"fsh.visit#aaaaaa"(i64 1)',
    '  %b = call i64 @"fsh.visit#bbbbbb"(i64 2)',
    "  ret i64 %b",
    "}",
    "",
  ];
  return lines.join("\n");
}

const INSTANCES = [
  '@"fsh.walk#aaaaaa"',
  '@"fsh.walk#bbbbbb"',
  '@"fsh.visit#aaaaaa"',
  '@"fsh.visit#bbbbbb"',
  '@"fsh.main"',
];

function defined(text: string): string {
  let names: string[] = [];
  for (const line of text.split("\n"))
    if (line.startsWith("define "))
      names.push(
        line.slice(line.indexOf("@") as i64, line.indexOf("(") as i64),
      );
  return names.join(" ");
}

test("instances of one function with the same text become the one with the smallest symbol", () => {
  const halves = split(
    [instances(false)],
    [],
    [...INSTANCES],
    new Map<string, string[]>(),
  );
  // The two walks merge first, which makes the two visits the same, so they merge in turn.
  assert(
    defined(halves.program) ===
      '@"fsh.walk#aaaaaa" @"fsh.visit#aaaaaa" @"fsh.main"',
    defined(halves.program),
  );
  assert(!halves.program.includes("bbbbbb"), halves.program);
  assert(
    halves.program.includes('%b = call i64 @"fsh.visit#aaaaaa"(i64 2)'),
    halves.program,
  );
});

test("instances whose text differs stay apart, and so do their callers", () => {
  const halves = split(
    [instances(true)],
    [],
    [...INSTANCES],
    new Map<string, string[]>(),
  );
  assert(
    defined(halves.program) ===
      '@"fsh.walk#aaaaaa" @"fsh.walk#bbbbbb" @"fsh.visit#bbbbbb" @"fsh.visit#aaaaaa" @"fsh.main"',
    defined(halves.program),
  );
});

test("std's instances are left as they are", () => {
  const halves = split(
    [instances(false)],
    ['@"fsh.walk#aaaaaa"', '@"fsh.walk#bbbbbb"'],
    ['@"fsh.visit#aaaaaa"', '@"fsh.visit#bbbbbb"', '@"fsh.main"'],
    new Map<string, string[]>(),
  );
  const std = halves.std.join("\n");
  assert(
    defined(std) === '@"fsh.walk#aaaaaa" @"fsh.walk#bbbbbb"',
    defined(std),
  );
  assert(
    defined(halves.program) ===
      '@"fsh.visit#bbbbbb" @"fsh.visit#aaaaaa" @"fsh.main"',
    defined(halves.program),
  );
});

test("a merged function's part declares the one kept, wherever its callers are", () => {
  const groups = new Map<string, string[]>([
    ["w.fsh", ['@"fsh.walk#aaaaaa"', '@"fsh.walk#bbbbbb"']],
  ]);
  const halves = split([instances(false)], [], [...INSTANCES], groups);
  assert(
    defined(halves.groups.get("w.fsh") ?? "") === '@"fsh.walk#aaaaaa"',
    halves.groups.get("w.fsh") ?? "",
  );
  assert(
    halves.program.includes('declare i64 @"fsh.walk#aaaaaa"(i64)') &&
      !halves.program.includes("bbbbbb"),
    halves.program,
  );
});

test("a part's struct cost is the square of each struct's scalars at every use of a value", () => {
  const text = [
    '%"<a>" = type { i64, [3 x i64] }',
    '%"<b>" = type { %"<a>", ptr }',
    "define void @f(ptr %p) {",
    '  %s = alloca %"<b>"',
    '  %q = getelementptr %"<b>", ptr %p, i32 0, i32 1',
    '  %x = load %"<a>", ptr %p',
    '  %y = load %"<b>", ptr %p',
    '  store %"<b>" %y, ptr %p',
    "  ret void",
    "}",
    "",
  ].join("\n");
  assert(structCost(text) === 66, `${structCost(text)}`);
  assert(structCost("define void @f() {\n  ret void\n}\n") === 0, "no structs");
});

test("a synchronous unwind table is asked for on each define line as the regex it replaces did", () => {
  const pieces = [
    'define internal void @"fsh.a"(i64 %x.arg) #0 uwtable {\nentry:\n  ret void\n}',
    'define ptr @"fsh.b"() uwtable personality ptr @__gxx_personality_v0 {\nentry:\n  ret ptr null\n}',
    '@g = global i64 0\ndefine void @f() uwtable {\n  ret void\n}\ndeclare void @h() uwtable\ndefine void @k() nounwind {\n  ret void\n}\ndefine void @"uwtable" () uwtable uwtable {\n  ret void\n}',
    "define void @m() uwtable(sync) {\n  ret void\n}\n  define void @n() uwtable {\n  ret void\n}",
    "define void @p() uwtable personality  {\n  ret void\n}\ndefine void @q() uwtable personality {\n  ret void\n}",
    "",
  ];
  for (const p of pieces) {
    const want = p.replace(
      /^(define [^\n]*) uwtable( personality [^\n]* \{| \{)$/gm,
      "$1 uwtable(sync)$2",
    );
    assert(syncUnwind(p) === want, `for ${p}: ${syncUnwind(p)}, not ${want}`);
  }
});

// The IR as codegen gives it: a piece per function, and the rest a line at a time.
function packed(): string[] {
  return [
    '%"<s>" = type { i64, ptr }\n@g = internal global i64 0\n@.str = private unnamed_addr constant [2 x i8] c"@x"\ndeclare void @puts(ptr)\n',
    'define internal void @"fsh.a#aaaaaa"(%"<s>" %v) uwtable {\nentry:\n  call void @"fsh.b"()\n  call void @puts(ptr @.str)\n  ret void\n}',
    'define internal void @"fsh.a#bbbbbb"(%"<s>" %v) uwtable {\nentry:\n  call void @"fsh.b"()\n  call void @puts(ptr @.str)\n  ret void\n}',
    'define internal void @"fsh.b"() uwtable {\nentry:\n  %x = load i64, ptr @g\n  ret void\n}',
    'define internal void @"fsh.main"() uwtable {\nentry:\n  call void @"fsh.a#bbbbbb"(%"<s>" zeroinitializer)\n  ret void\n}',
    // Some glue comes a line at a time, after the functions codegen packs.
    'define internal void @"fsh.late"() uwtable {',
    "entry:",
    '  call void @"fsh.b"()',
    "  ret void",
    "}",
    "",
  ];
}

// `packed` as codegen gives it, its functions past the first `holds` characters put in a file.
function made(holds: usize): { pieces: string[]; functions: Functions } {
  let functions = new Functions(holds);
  let pieces: string[] = [];
  for (const p of packed())
    pieces.push(
      p.startsWith("define ") && p.endsWith("}") ? functions.add(p) : p,
    );
  return { pieces, functions };
}

function shown(halves: Ref<Halves>): string {
  let out: string[] = [...halves.std, halves.program, ...halves.rest];
  for (const [g, text] of halves.groups) out.push(`${g}:\n${text}`);
  return out.join("\n---\n");
}

test("the items codegen made give the parts reading the IR gives, unwound or not", () => {
  const groups = new Map<string, string[]>([["f.fsh", ['@"fsh.b"']]]);
  const own = ['@"fsh.a#aaaaaa"', '@"fsh.a#bbbbbb"', '@"fsh.b"', '@"fsh.main"'];
  const limits: usize[] = [0, 1];
  for (const limit of limits) {
    const read = shown(split(packed(), [], [...own], groups, limit));
    const given = shown(
      split(packed(), [], [...own], groups, limit, made(0).functions),
    );
    assert(given === read, `${given}\nnot\n${read}`);
    const unwound = shown(
      split(
        packed().map((p) => syncUnwind(p)),
        [],
        [...own],
        groups,
        limit,
      ),
    );
    const both = shown(
      split(packed(), [], [...own], groups, limit, made(0).functions, true),
    );
    assert(both === unwound, `${both}\nnot\n${unwound}`);
    assert(unwound.includes("uwtable(sync)"), unwound);
  }
});

test("functions kept in a file give the parts those held give, merged and unwound alike", () => {
  const groups = new Map<string, string[]>([["f.fsh", ['@"fsh.b"']]]);
  const own = ['@"fsh.a#aaaaaa"', '@"fsh.a#bbbbbb"', '@"fsh.b"', '@"fsh.main"'];
  const limits: usize[] = [0, 1, 200];
  const holding: usize[] = [1, 200];
  for (const holds of holding)
    for (const limit of limits)
      for (const unwind of [false, true]) {
        const held = shown(
          split(
            packed(),
            [],
            [...own],
            groups,
            limit,
            made(0).functions,
            unwind,
          ),
        );
        const { pieces, functions } = made(holds);
        assert(
          pieces.some((p) => p.startsWith("define ") && !p.includes("\n")),
          "no function was put in the file",
        );
        const read = shown(
          split(pieces, [], [...own], groups, limit, functions, unwind),
        );
        assert(read === held, `${read}\nnot\n${held}`);
        assert(read.includes('@"fsh.late"'), read);
        assert(!read.includes("bbbbbb"), read);
      }
});

test("thread_local globals, compound global types, external globals, and debug metadata split cleanly", () => {
  const ir = [
    '%"<pair>" = type { i64, ptr }',
    "@tls = internal thread_local global i64 0",
    "@pair = internal global { i64, ptr } zeroinitializer",
    "@arr = internal global [4 x i8] zeroinitializer",
    "@ext = external global i64",
    '@.str = private unnamed_addr constant [3 x i8] c"hi\\00"',
    "declare void @puts(ptr)",
    'define internal void @"fsh.a"(%"<pair>" %arg) {',
    "entry:",
    "  %t = load i64, ptr @tls",
    "  %p = load { i64, ptr }, ptr @pair",
    "  %a = load [4 x i8], ptr @arr",
    "  %e = load i64, ptr @ext",
    "  call void @puts(ptr @.str)",
    "  ret void",
    "}",
    'define internal void @"fsh.main"() {',
    "entry:",
    '  call void @"fsh.a"(%"<pair>" zeroinitializer)',
    "  call void @puts(ptr @.str)",
    "  ret void",
    "}",
    '!0 = distinct !DICompileUnit(language: DW_LANG_C, file: !1)',
    '!1 = !DIFile(filename: "main.fsh", directory: ".")',
    "",
  ].join("\n");
  const groups = new Map<string, string[]>([["f.fsh", ['@"fsh.a"']]]);
  const halves = split([ir], [], ['@"fsh.a"', '@"fsh.main"'], groups);
  const part = halves.groups.get("f.fsh") ?? "";
  assert(
    part.includes('%"<pair>" = type { i64, ptr }'),
    `missing named struct type:\n${part}`,
  );
  assert(
    part.includes('@.str = private unnamed_addr constant [3 x i8] c"hi\\00"') &&
      halves.program.includes('@.str = private unnamed_addr constant [3 x i8] c"hi\\00"'),
    `private constant should be duplicated in both parts:\npart:\n${part}\nprogram:\n${halves.program}`,
  );
  assert(
    part.includes("@tls = external thread_local global i64"),
    `missing thread_local decl:\n${part}`,
  );
  assert(
    part.includes("@pair = external global { i64, ptr }"),
    `missing compound struct global decl:\n${part}`,
  );
  assert(
    part.includes("@arr = external global [4 x i8]"),
    `missing compound array global decl:\n${part}`,
  );
  assert(
    part.includes("@ext = external global i64"),
    `missing external global decl:\n${part}`,
  );
  assert(
    halves.program.includes("!0 = distinct !DICompileUnit") &&
      !part.includes("!DICompileUnit"),
    `metadata should stay in program part:\nprogram:\n${halves.program}\npart:\n${part}`,
  );
});
