// `fishc reduce`: what counts as fishc failing inside itself, how a program shrinks, and the
// command refusing a program fishc handles.
import { join } from "node:path";
import { closing, failureOf, reduce, type Ending } from "../../src/reduce.fsh";
import { fishc, ran, removed, same, scratch, write } from "./support.fsh";

test("a panic is told by its location and reason, with the program's name blanked", () => {
  const names = [".main.reduce.fsh", "main.fsh"];
  const ending: Ending = {
    status: 101,
    signal: null,
    stderr:
      "panicked at src/check.fsh:12:3:\ninternal error: no type for main.fsh\nnote: more\n",
  };
  same(
    failureOf(ending, names),
    "panicked at src/check.fsh:12:3:\ninternal error: no type for <program>",
    "panic",
  );
  const candidate: Ending = {
    status: 101,
    signal: null,
    stderr:
      "panicked at src/check.fsh:12:3:\ninternal error: no type for .main.reduce.fsh\n",
  };
  same(
    failureOf(candidate, names),
    failureOf(ending, names),
    "the candidate's panic matches",
  );
});

test("a compile error or a clean run is fishc working, not failing", () => {
  const names = ["main.fsh"];
  const clean: Ending = { status: 0, signal: null, stderr: "" };
  same(failureOf(clean, names), "", "clean");
  const refused: Ending = {
    status: 1,
    signal: null,
    stderr: "main.fsh:1:1: error[E0001]: unknown name 'x'\n",
  };
  same(failureOf(refused, names), "", "compile error");
});

test("a signal, a thrown error and clang's refusal are failures", () => {
  const names = ["main.fsh"];
  const killed: Ending = { status: null, signal: "SIGSEGV", stderr: "" };
  same(failureOf(killed, names), "killed by SIGSEGV", "signal");
  const thrown: Ending = {
    status: 1,
    signal: null,
    stderr: "\nsomething went wrong\n",
  };
  same(failureOf(thrown, names), "something went wrong", "thrown");
  const clang: Ending = {
    status: 1,
    signal: null,
    stderr:
      "clang failed:\n/tmp/x/u3.ll:41:7: error: use of undefined value '%a.1'\n",
  };
  same(
    failureOf(clang, names),
    "clang failed:\nerror: use of undefined value '%a.1'",
    "clang",
  );
});

test("closing finds the line that closes what a line opens", () => {
  const lines = [
    "function f() {",
    "  if (x) {",
    "    g(",
    "      1);",
    "  }",
    "}",
    "f();",
  ];
  same(String(closing(lines, 0)), "5", "function");
  same(String(closing(lines, 1)), "4", "if");
  same(String(closing(lines, 2)), "3", "call");
  same(String(closing(lines, 6)), "-1", "balanced");
});

test("reduce keeps only what the failure needs, down to single words", () => {
  const program =
    'import x from "./x.fsh";\nfunction keep() {\n  let a = 1;\n  boom(a);\n}\nfunction drop() {\n  print(2);\n}\nconst z = 3;\nkeep();\n';
  // The stand-in failure: a call to boom inside braces, balanced.
  const reduced = reduce(
    program,
    (t) =>
      t.includes("boom(") &&
      t.includes("{") &&
      t.split("{").length === t.split("}").length,
  );
  same(reduced, "{\n  boom(a);\n}\n", "reduced");
});

test("reduce gives the program back when nothing can go", () => {
  same(
    reduce("a\nb\n", (t) => t === "a\nb\n"),
    "a\nb\n",
    "kept",
  );
});

test("fishc reduce refuses a program fishc checks and builds", () => {
  const dir = scratch("fish-reduce-");
  write(join(dir, "main.fsh"), "console.log(1);\n");
  ran(
    fishc(dir, ["reduce", "main.fsh"]),
    1,
    "",
    "fishc reduce: 'main.fsh' doesn't make fishc fail inside itself: it checks and builds, or stops at a compile error\n",
    "refused",
  );
  removed(dir);
});
