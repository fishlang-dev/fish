// The golden runner's `// note:` directive, matched against the notes a build printed.
import { noteProblem } from "../harness.fsh";

const NOTES = [
  "a.fsh:7:21: note: 'b' is lent here\n 7 |   const r: Ref<P> = b;\n   |                     ^",
  "a.fsh:9:15: note: 'r' is still used here\n 9 |   console.log(r.n);\n   |               ^",
];

test("a note directive naming a line wants a note at that line containing its text", () => {
  assert(noteProblem("7: 'b' is lent", NOTES) === "", "the note at line 7");
  assert(noteProblem("9: still used", NOTES) === "", "the note at line 9");
  const wrongLine = noteProblem("8: 'b' is lent", NOTES);
  assert(
    wrongLine.startsWith("expected a note at line 8 containing ''b' is lent'"),
    wrongLine,
  );
  const wrongText = noteProblem("9: 'b' is lent", NOTES);
  assert(wrongText.startsWith("expected a note at line 9"), wrongText);
});

test("a note directive without a line looks for its text anywhere the notes printed", () => {
  assert(noteProblem("still used here", NOTES) === "", "the message");
  assert(
    noteProblem("console.log(r.n)", NOTES) === "",
    "the source line under it",
  );
  const missing = noteProblem("moved here", NOTES);
  assert(
    missing.startsWith("expected a note containing 'moved here'"),
    missing,
  );
  assert(
    noteProblem("x", []).startsWith("expected a note containing 'x'"),
    "no notes at all",
  );
});
