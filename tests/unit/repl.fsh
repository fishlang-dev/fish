// `fishc repl`: how a line is sorted and assembled, in process through the compiler's repl module,
// and whole sessions through the fishc binary with the lines on its standard input.
import { readdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  command,
  complete,
  entries,
  evalProgram,
  isMain,
  program,
  thrownBy,
  without,
  type ReplState,
} from "../../src/repl.fsh";
import {
  keyOf,
  press,
  remembered,
  rendered,
  type Editing,
} from "../../src/lineedit.fsh";
import { fishc, ran, removed, same, scratch } from "./support.fsh";

// What a session printed, with each prompt taken out so the answers stand alone.
function answers(lines: string[]): {
  out: string;
  err: string;
  code: i64;
  left: string[];
} {
  const dir = scratch("repl");
  const got = fishc(dir, ["repl"], lines.join("\n") + "\n");
  let left: string[] = [];
  try {
    left = readdirSync(dir);
  } catch (_e) {}
  removed(dir);
  return {
    out: got.out.replaceAll("fish> ", "").replaceAll("....> ", ""),
    err: got.err,
    code: got.code,
    left,
  };
}

test("the repl takes input as complete once every bracket, string, template and comment is closed", () => {
  for (const whole of [
    "a + 1",
    "f(1, [2])",
    "'it'",
    "`a ${b} c`",
    "x /* y */",
    "// {\n1",
    "'a\\'b'",
  ])
    assert(complete(whole), `'${whole}' is complete`);
  for (const open of [
    "function f() {",
    "f(1,",
    "[1, 2",
    "`a ${",
    "`a ${b",
    "x /* y",
    "{ a: `}`",
  ])
    assert(!complete(open), `'${open}' is still open`);
});

test("the repl sorts a line's statements into what is kept, printed or run", () => {
  let shown: string[] = [];
  try {
    for (const e of entries(
      "const a = 1; function f(x: i64): i64 { return x; }\nf(a) + 1;\na = 2; type P = { x: i64 }\nawait g(); let b = await h(); const [c, d] = pair; (1)",
    ))
      shown.push(
        `${e.kind} ${e.constant} ${e.awaits} [${e.names.join(",")}] ${e.text}`,
      );
  } catch (e) {
    assert(false, `the line doesn't parse: ${e.message}`);
  }
  same(
    shown.join("\n"),
    [
      "binding true false [a] const a = 1;",
      "declaration false false [f] function f(x: i64): i64 { return x; }",
      "expression false false [] f(a) + 1",
      "statement false false [] a = 2;",
      "declaration false false [P] type P = { x: i64 }",
      "expression false true [] await g()",
      "binding false true [b] let b = await h();",
      "binding true false [] const [c, d] = pair;",
      "expression false false [] (1)",
    ].join("\n"),
    "the entries",
  );
});

test("the repl's program for a line holds the kept declarations, then main with the kept bindings and the line", () => {
  const kept: ReplState = {
    top: ["function f(): i64 { return 1; }"],
    bindings: ["const a = 1;"],
    awaits: false,
    throws: ["IoError"],
  };
  const run = program(kept, "", "console.log(f() + a);", true, false);
  same(
    run.source,
    "function f(): i64 { return 1; }\nfunction main(): void throws IoError {\nconst a = 1;\nconsole.log(f() + a);\n}\n",
    "a line run in main",
  );
  same(
    run.source.slice(run.at as i64, (run.at as i64) + 11),
    "console.log",
    "where the line starts",
  );
  const top = program(kept, "const b = 2;", "", false, true);
  same(
    top.source,
    "function f(): i64 { return 1; }\nconst b = 2;\nasync function main(): Promise<void> throws IoError {\n\n}\n",
    "a line at the top level",
  );
  same(
    top.source.slice(top.at as i64, (top.at as i64) + 7),
    "const b",
    "where the top-level line starts",
  );
});

test("the repl leaves out the kept lines a redeclaration replaces, and nothing else", () => {
  const kept: ReplState = {
    top: [
      "function f(): i64 { return 1; }",
      "function f(x: i64): i64;",
      "const a = 1;",
      "class C {}",
    ],
    bindings: ["let b = 2;", "let c = 3, d = 4;", "const [e] = [5];"],
    awaits: false,
    throws: [],
  };
  const shown = (names: string[]): string => {
    const left = without(kept, names);
    return `${left.top.join(" ")} | ${left.bindings.join(" ")}`;
  };
  same(
    shown([]),
    "function f(): i64 { return 1; } function f(x: i64): i64; const a = 1; class C {} | let b = 2; let c = 3, d = 4; const [e] = [5];",
    "nothing redeclared",
  );
  same(
    shown(["f"]),
    "function f(x: i64): i64; const a = 1; class C {} | let b = 2; let c = 3, d = 4; const [e] = [5];",
    "a function, its overload signature kept",
  );
  same(
    shown(["a", "b"]),
    "function f(): i64 { return 1; } function f(x: i64): i64; class C {} | let c = 3, d = 4; const [e] = [5];",
    "a const and a let",
  );
  same(
    shown(["c"]),
    "function f(): i64 { return 1; } function f(x: i64): i64; const a = 1; class C {} | let b = 2; let c = 3, d = 4; const [e] = [5];",
    "one of a line's two names",
  );
  same(
    shown(["C", "e"]),
    "function f(): i64 { return 1; } function f(x: i64): i64; const a = 1; | let b = 2; let c = 3, d = 4; const [e] = [5];",
    "a class, and a pattern's name",
  );
});

test("the repl tells its own commands from Fish, and a file's main from its other declarations", () => {
  const shown = (text: string): string => {
    const c = command(text);
    return c === undefined ? "fish" : `${c.name}|${c.argument}`;
  };
  same(
    shown(".type  [1, 2].map((x) => x) "),
    "type|[1, 2].map((x) => x)",
    "a command and its argument",
  );
  same(shown(".state"), "state|", "a command alone");
  same(shown(".type(1)"), "type|(1)", "an argument with no space");
  same(shown(".5 + 1"), "fish", "a number");
  same(shown("a.b"), "fish", "a member read");
  let mains: string[] = [];
  try {
    for (const e of entries(
      "function main(): void {}\nasync function main() {}\nfunction mainly() {}\nconst main = 1;",
    ))
      mains.push(String(isMain(e)));
  } catch (e) {
    assert(false, `the file doesn't parse: ${e.message}`);
  }
  same(mains.join(","), "true,true,false,false", "which statements are main");
});

test("the repl reads the errors main must declare from the check's message", () => {
  same(
    thrownBy(
      "'main' must declare 'throws IoError | JsonError' after its return type since 'f' can throw 'IoError', or catch it with try/catch",
    ).join(","),
    "IoError,JsonError",
    "two errors",
  );
  same(
    thrownBy(
      "'work' must declare 'throws IoError' after its return type since 'f' can throw 'IoError'",
    ).join(","),
    "",
    "another function's",
  );
});

test("the repl keeps declarations and bindings, and answers pure expressions without a build", () => {
  const got = answers([
    "1 + 2",
    '"a" + "b"',
    "[1, 2, 3].map((x) => x * 2)",
    '({ b: "x", a: 1.5 })',
    "function double(x: i64): i64 { return x * 2; }",
    "double(21)",
    "const rate = 0.5",
    "function price(x: f64): f64 { return x * (1.0 + rate); }",
    "price(10.0)",
  ]);
  same(got.err, "", "stderr");
  same(
    got.out,
    "3\nab\n[ 2, 4, 6 ]\n{ a: 1.5, b: 'x' }\n42\n15\n",
    "the answers",
  );
  same(String(got.code), "0", "the exit code");
  same(got.left.join(","), "", "what the session left in its directory");
});

test("the repl builds and runs a line that isn't pure once, and doesn't keep a let's assignment", () => {
  const got = answers([
    "let n = 1",
    "n += 5",
    "n",
    'console.log("hi", n)',
    "Date.now() > 0",
    "function f(): i64 {",
    "  return 7;",
    "}",
    "f() + n",
    "await sleep(1)",
    "await (async (): Promise<i64> => 40 + n)()",
    "[1, 2, 3, 4, 5, 6, 7, 8]",
    ".exit",
    "never read",
  ]);
  same(got.err, "", "stderr");
  same(
    got.out,
    "1\nhi 1\ntrue\n8\n41\n[\n  1, 2, 3, 4,\n  5, 6, 7, 8\n]\n",
    "the answers",
  );
});

test("the repl lets a line declare a binding or function again, keeping the old one when the new one fails", () => {
  const got = answers([
    "let x = 1",
    "x",
    "let x = 5",
    "x",
    "function f(): i64 { return 1; }",
    "function f(): i64 { return 2; }",
    "f()",
    "let x: string = nope",
    "x",
    'function f(): i64 { return "no"; }',
    "f()",
  ]);
  same(got.out, "1\n5\n2\n5\n2\n", "the answers");
  assert(
    got.err.includes("nope"),
    `the failed binding is reported:\n${got.err}`,
  );
});

test("the repl places an error in its line and loses nothing kept", () => {
  const got = answers(["const a = 2", "1 +", "nope(a)", "a * 2"]);
  same(got.out, "4\n", "the answer after the errors");
  assert(got.err.includes("repl:1:"), `the errors name the line:\n${got.err}`);
  assert(got.err.includes("nope"), `the unknown name is reported:\n${got.err}`);
});

test("the repl declares the error a line throws, and reports it when it escapes", () => {
  const got = answers([
    'import { readFileSync } from "node:fs"',
    'readFileSync("/no/such/file", "utf8")',
    "2",
  ]);
  same(got.out, "2\n", "the answer after the throw");
  assert(
    got.err.includes("/no/such/file"),
    `the escaped error is printed:\n${got.err}`,
  );
});

test(
  "the repl's commands print a type, show, save, reset and load the session, and list themselves",
  () => {
    const files = scratch("repl-files");
    const saved = join(files, "saved.fsh");
    const lib = join(files, "lib.fsh");
    try {
      writeFileSync(
        lib,
        "function triple(x: i64): i64 {\n  return x * 3;\n}\nfunction main(): void {\n  console.log(triple(2));\n}\n",
      );
    } catch (e) {
      assert(false, `can't write the file to load: ${e.message}`);
    }
    const got = answers([
      'function shout(): i64 { console.log("ran"); return 1; }',
      "const a = 2",
      "let n = 1.5",
      "let loud = shout()",
      ".type a + 1",
      ".type n * 2.0",
      ".type `${a}`",
      ".type console.log(1)",
      ".type missing",
      ".state",
      `.save ${saved}`,
      ".reset",
      ".state",
      `.load ${lib}`,
      "triple(4)",
      ".nope",
      ".help",
    ]);
    const state =
      'function shout(): i64 { console.log("ran"); return 1; }\nconst a = 2;\nlet n = 1.5;\nlet loud = shout();\n';
    assert(
      got.out.startsWith(`i64\nnumber\nstring\nvoid\n${state}12\n`),
      `the answers:\n${got.out}`,
    );
    assert(
      got.out.includes(".type <expr>") && got.out.includes(".save <file>"),
      `the help lists the commands:\n${got.out}`,
    );
    assert(
      got.err.includes("missing"),
      `the unknown name is reported:\n${got.err}`,
    );
    assert(
      got.err.includes("'.nope' is not a repl command"),
      `the unknown command is reported:\n${got.err}`,
    );
    const run = fishc(files, ["run", saved]);
    removed(files);
    assert(
      run.code === 0 && run.out === "ran\n",
      `the saved session runs:\n${run.out}\n${run.err}`,
    );
  },
  { timeout: 120_000 },
);

// The line `keys` leave, with a `|` at the cursor, and what the last key did.
function typed(history: string[], keys: string[]): string {
  let e: Editing = { chars: [], cursor: 0, shown: history.length, draft: [] };
  let did = "";
  for (const k of keys) did = press(e, history, k);
  return `${e.chars.slice(0, e.cursor as i64).join("")}|${e.chars.slice(e.cursor as i64).join("")} ${did}`;
}

test("the repl's line editor reads keys from a terminal's bytes", () => {
  const shown = (bytes: u8[]): string => {
    const k = keyOf(bytes);
    return k === undefined ? "more" : `${k.key}:${k.used}`;
  };
  same(
    [
      shown([97]),
      shown([27, 91, 65]),
      shown([27, 91, 68]),
      shown([27, 91, 51, 126]),
      shown([27, 79, 72]),
      shown([27, 91]),
      shown([27]),
      shown([27, 120]),
      shown([1]),
      shown([5]),
      shown([21]),
      shown([23]),
      shown([127]),
      shown([13]),
      shown([0xc3, 0xa9]),
      shown([0xe2, 0x82]),
      shown([27, 91, 50, 48, 48, 126]),
    ].join(" "),
    "a:1 up:3 left:3 delete:4 home:3 more more none:1 home:1 end:1 ctrl-u:1 ctrl-w:1 backspace:1 enter:1 é:2 more none:6",
    "keys",
  );
});

test("the repl's line editor moves, deletes and walks the history as a shell's does", () => {
  same(
    typed([], ["a", "b", "c", "left", "left", "x"]),
    "ax|bc edit",
    "inserting before the cursor",
  );
  same(
    typed([], ["a", "b", "c", "home", "delete", "end", "backspace"]),
    "b| edit",
    "home, delete, end and backspace",
  );
  same(
    typed([], ["l", "e", "t", " ", "x", " ", " ", "ctrl-w"]),
    "let | edit",
    "Ctrl-W deleting the word before the cursor",
  );
  same(
    typed([], ["a", "b", "c", "left", "ctrl-u"]),
    "|c edit",
    "Ctrl-U deleting to the line's start",
  );
  same(
    typed(["one", "two"], ["n", "e", "w", "up"]),
    "two| edit",
    "up showing the newest entry",
  );
  same(
    typed(["one", "two"], ["n", "e", "w", "up", "up", "up", "down", "down"]),
    "new| edit",
    "down coming back to the draft",
  );
  same(
    typed(["one"], ["up", "!", "enter"]),
    "one!| done",
    "an entry edited and entered",
  );
  same(typed([], ["ctrl-d"]), "| end", "Ctrl-D on an empty line ending input");
  same(typed([], ["a", "ctrl-c"]), "a| cancel", "Ctrl-C dropping a line");
  same(
    rendered("fish>", {
      chars: ["a", "b", "c"],
      cursor: 1,
      shown: 0,
      draft: [],
    }),
    "\rfish> abc\x1b[K\x1b[2D",
    "the line drawn",
  );
});

test("the repl keeps each new line in its history once, and the newest thousand", () => {
  same(remembered(["a"], "a").join(","), "a", "a repeated line");
  same(remembered(["a"], "  ").join(","), "a", "a blank line");
  same(remembered(["a"], "b").join(","), "a,b", "a new line");
  let many: string[] = [];
  for (let i = 0; i < 1000; i++) many.push(`${i}`);
  const kept = remembered(many, "new");
  same(
    `${kept.length} ${kept[0]} ${kept[999]}`,
    "1000 1 new",
    "the oldest dropped",
  );
});

test("fishc run -e puts a snippet's declarations at the top level and its statements in main", () => {
  try {
    same(
      evalProgram(
        "function f(x: i64): i64 { return x * 2; }\nconsole.log(f(21))",
      ),
      "function f(x: i64): i64 { return x * 2; }\nfunction main(): void {\nconsole.log(f(21));\n}\n",
      "a declaration and a statement",
    );
    same(
      evalProgram("const r = await fetch(url); console.log(r.status)"),
      "async function main(): Promise<void> {\nconst r = await fetch(url);\nconsole.log(r.status);\n}\n",
      "an await making main async",
    );
    same(
      evalProgram("function main() { console.log(1); }"),
      "function main() { console.log(1); }",
      "a snippet with its own main",
    );
  } catch (e) {
    assert(false, `a snippet doesn't parse: ${e.message}`);
  }
});

test(
  "fishc run -e runs a snippet with the prelude in scope, its arguments after --, and runs it again from the cache",
  () => {
    const dir = scratch("run-eval");
    const code =
      "let xs = [3, 1, 2]; xs.sort(); console.log(xs.join(','), process.argv.length)";
    ran(
      fishc(dir, ["run", "-e", code, "--", "a", "b"]),
      0,
      "1,2,3 4\n",
      "",
      "the first run, which builds",
    );
    ran(
      fishc(dir, ["run", "-e", code, "--", "a", "b"]),
      0,
      "1,2,3 4\n",
      "",
      "the second run, from the cache",
    );
    same(
      `${fishc(dir, ["run", "-e", "let x: i64 = 'no'"]).code}`,
      "1",
      "a snippet that doesn't check",
    );
    same(
      `${fishc(dir, ["run", "-e", "1", "--release"]).code}`,
      "2",
      "a build flag the snippet's script build doesn't take",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);
