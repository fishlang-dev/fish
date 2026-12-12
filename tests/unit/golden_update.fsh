// The golden runner's `--update`: expectations rewritten from what a failing program printed.
import { caseReplaced, rewritten } from "../goldenupdate.fsh";
import type { Outcome } from "../harness.fsh";

function ranWith(stdout: string): Outcome {
  return {
    failed: false,
    printed: "",
    warnings: [],
    notes: [],
    stdout,
    stderr: "",
    exitCode: 0,
    signal: "",
    timedOut: false,
  };
}

function failedWith(printed: string): Outcome {
  return { ...ranWith(""), failed: true, printed };
}

test("expect lines are rewritten in place, from the program's stdout", () => {
  const src =
    "function main(): void {\n  console.log(1); // expect: 1\n  // expect: two\n}";
  const r = rewritten(src, ranWith("1\n2\n"));
  assert(r.problem === "", r.problem);
  assert(
    r.src ===
      "function main(): void {\n  console.log(1); // expect: 1\n  // expect: 2\n}",
    r.src,
  );
  assert(
    r.changes.join("|") === "-   // expect: two|+   // expect: 2",
    r.changes.join("|"),
  );
});

test("more output adds lines after the last expect, less removes them", () => {
  const more = rewritten(
    "// expect: a\nfunction main(): void {}\n",
    ranWith("a\nb\n"),
  );
  assert(
    more.src === "// expect: a\n// expect: b\nfunction main(): void {}\n",
    more.src,
  );
  const none = rewritten("function main(): void {}\n\n", ranWith("x\n"));
  assert(none.src === "function main(): void {}\n// expect: x\n\n", none.src);
  const less = rewritten(
    "// expect: a\nf(); // expect: b\n// expect: c\n",
    ranWith("a\n"),
  );
  assert(less.src === "// expect: a\nf();\n", less.src);
});

test("stdout without a final newline can't be stated", () => {
  assert(
    rewritten("// expect: a\n", ranWith("a")).problem !== "",
    "no newline",
  );
});

test("error lines that no longer match take the printed error, in their own form", () => {
  const printed =
    "x.fsh:3:5: error[E0201]: 'a' is moved\n 3 | ...\nx.fsh:4:1: error[E0202]: 'b' is lent\n";
  const src =
    "// errors: 2\n// error: 3:5: error[E0201]: 'a' was moved\n// error: is lent";
  const r = rewritten(src, failedWith(printed));
  assert(
    r.src ===
      "// errors: 2\n// error: 3:5: error[E0201]: 'a' is moved\n// error: is lent",
    r.src,
  );
  const bare = rewritten(
    "// error: old words",
    failedWith("x.fsh:1:1: error[E0001]: new words\n"),
  );
  assert(bare.src === "// error: new words", bare.src);
});

test("what an update can't settle is refused", () => {
  assert(
    rewritten(
      "// error: x",
      failedWith("a:1:1: error[E1]: y\na:2:1: error[E2]: z\n"),
    ).problem !== "",
    "a count that differs",
  );
  assert(
    rewritten("// expect: 1", failedWith("a:1:1: error[E1]: y\n")).problem !==
      "",
    "a failed build stating no error",
  );
  assert(
    rewritten("// error: x", ranWith("")).problem !== "",
    "a build that should have failed",
  );
  assert(
    rewritten("// mode: llvm\n// ir: x", ranWith("")).problem !== "",
    "an llvm program",
  );
});

test("a case is replaced in its file, leaving the others", () => {
  const file = "// head\n// case: one\na\n\n// case: two\nb\n";
  assert(
    caseReplaced(file, "one", "A\nA2\n") ===
      "// head\n// case: one\nA\nA2\n\n// case: two\nb\n",
    "first",
  );
  assert(
    caseReplaced(file, "two", "B\n") ===
      "// head\n// case: one\na\n\n// case: two\nB\n",
    "last",
  );
});
