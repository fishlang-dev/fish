// A group is made with `compileErrors`, since a `CompileErrors` isn't taken
// where a `CompileError` is.
import { join } from "std:path";
import {
  CompileError,
  compileErrors,
  diagnosticsJson,
  formatError,
  githubAnnotations,
  shown,
} from "../../src/diag.fsh";
import { errorsOf } from "../../src/lsp.fsh";
import { read, root, same } from "./support.fsh";

function src(): string {
  return "let a = 1\nuse(a)\n";
}

function noted(): CompileError {
  return new CompileError("E0201", "bad", 14, 15, {
    message: "moved here",
    start: 4,
    end: 5,
  });
}

function twoNotes(): CompileError {
  let e = new CompileError("E0203", "bad", 14, 15, {
    message: "lent here",
    start: 4,
    end: 5,
  });
  e.notes.push({ message: "still used here", start: 10, end: 13 });
  return e;
}

test("an error with several notes renders each under it, in order, with its own line and caret", () => {
  same(
    formatError(twoNotes(), "f.fsh", src()),
    [
      "f.fsh:2:5: error[E0203]: bad",
      " 2 | use(a)",
      "   |     ^",
      "f.fsh:1:5: note: lent here",
      " 1 | let a = 1",
      "   |     ^",
      "f.fsh:2:1: note: still used here",
      " 2 | use(a)",
      "   | ^^^",
    ].join("\n"),
    "rendered",
  );
  same(
    githubAnnotations(twoNotes(), "f.fsh", src()),
    "::error file=f.fsh,line=2,col=5,endLine=2,endColumn=6,title=error[E0203]::bad%0Anote: f.fsh:1:5: lent here%0Anote: f.fsh:2:1: still used here",
    "annotated",
  );
  same(
    twoNotes()
      .clone()
      .notes.map((n) => n.message)
      .join(","),
    "lent here,still used here",
    "cloned",
  );
});

test("--json gives each error, a group's one by one, with its file, range, offsets and note", () => {
  const errors: CompileError[] = [noted()];
  same(
    diagnosticsJson(errors, "error", "f.fsh", src()),
    `{"version":1,"diagnostics":[{"severity":"error","code":"E0201","message":"bad","file":"f.fsh","line":2,"column":5,"endLine":2,"endColumn":6,"start":14,"end":15,"note":{"message":"moved here","file":"f.fsh","line":1,"column":5,"endLine":1,"endColumn":6,"start":4,"end":5},"notes":[{"message":"moved here","file":"f.fsh","line":1,"column":5,"endLine":1,"endColumn":6,"start":4,"end":5}]}]}`,
    "one error with a note",
  );
  same(
    diagnosticsJson([twoNotes()], "error", "f.fsh", src()),
    `{"version":1,"diagnostics":[{"severity":"error","code":"E0203","message":"bad","file":"f.fsh","line":2,"column":5,"endLine":2,"endColumn":6,"start":14,"end":15,"note":{"message":"lent here","file":"f.fsh","line":1,"column":5,"endLine":1,"endColumn":6,"start":4,"end":5},"notes":[{"message":"lent here","file":"f.fsh","line":1,"column":5,"endLine":1,"endColumn":6,"start":4,"end":5},{"message":"still used here","file":"f.fsh","line":2,"column":1,"endLine":2,"endColumn":4,"start":10,"end":13}]}]}`,
    "one error with two notes",
  );
  const group: CompileError[] = [
    compileErrors([
      new CompileError("E0201", "first", 4, 5),
      new CompileError("E0301", 'say "hi"', 10, 16),
    ]),
  ];
  same(
    diagnosticsJson(group, "warning", "f.fsh", src()),
    `{"version":1,"diagnostics":[{"severity":"warning","code":"E0201","message":"first","file":"f.fsh","line":1,"column":5,"endLine":1,"endColumn":6,"start":4,"end":5},{"severity":"warning","code":"E0301","message":"say \\"hi\\"","file":"f.fsh","line":2,"column":1,"endLine":2,"endColumn":7,"start":10,"end":16}]}`,
    "a group of two",
  );
  const none: CompileError[] = [];
  same(
    diagnosticsJson(none, "warning", "f.fsh", src()),
    `{"version":1,"diagnostics":[]}`,
    "none",
  );
});

test("an error renders its line with a caret underline", () => {
  same(
    formatError(new CompileError("E0201", "bad", 14, 15), "f.fsh", src()),
    ["f.fsh:2:5: error[E0201]: bad", " 2 | use(a)", "   |     ^"].join("\n"),
    "rendered",
  );
});

test("an error's code renders after its kind, and a note's line shows none", () => {
  const e = noted();
  same(
    formatError(e, "f.fsh", src())
      .split("\n")
      .filter((l) => l.startsWith("f.fsh"))
      .join("\n"),
    "f.fsh:2:5: error[E0201]: bad\nf.fsh:1:5: note: moved here",
    "location lines",
  );
  same(
    formatError(e, "f.fsh", src(), "warning").split("\n")[0]!,
    "f.fsh:2:5: warning[E0201]: bad",
    "as a warning",
  );
  same(
    formatError(e, "f.fsh", src(), "reject var").split("\n")[0]!,
    "f.fsh:2:5: reject var: bad",
    "as a rejection",
  );
});

test("a note renders after the error at its own location", () => {
  same(
    formatError(noted(), "f.fsh", src()),
    [
      "f.fsh:2:5: error[E0201]: bad",
      " 2 | use(a)",
      "   |     ^",
      "f.fsh:1:5: note: moved here",
      " 1 | let a = 1",
      "   |     ^",
    ].join("\n"),
    "rendered",
  );
});

test("an error at the start of a file that opens with a newline points at its first line", () => {
  same(
    formatError(
      new CompileError(
        "E0405",
        "no main() function; execution starts there",
        0,
        0,
      ),
      "f.fsh",
      "\nfunction f() {}\n",
    ),
    [
      "f.fsh:1:1: error[E0405]: no main() function; execution starts there",
      " 1 | ",
      "   | ^",
    ].join("\n"),
    "rendered",
  );
});

test("several errors render a blank line apart, then a line counting them, with no code", () => {
  const group = compileErrors([
    new CompileError("E0201", "first", 4, 5),
    new CompileError("E0301", "second", 14, 15),
  ]);
  same(
    formatError(group, "f.fsh", src()),
    [
      ["f.fsh:1:5: error[E0201]: first", " 1 | let a = 1", "   |     ^"].join(
        "\n",
      ),
      ["f.fsh:2:5: error[E0301]: second", " 2 | use(a)", "   |     ^"].join(
        "\n",
      ),
      "error: could not compile due to 2 previous errors",
    ].join("\n\n"),
    "rendered",
  );
  same(
    `${group.code} ${group.message} ${group.start}`,
    "E0201 first 4",
    "the group's first error",
  );
  same(
    errorsOf(group.clone())
      .map((e) => e.message)
      .join(", "),
    "first, second",
    "its errors",
  );
  assert(
    errorsOf(new CompileError("E0201", "one", 0)).length === 1,
    "a single error is one",
  );
});

test("errors in several files end with a count per file, of the errors shown", () => {
  const other = "x\ny\n";
  let caused = new CompileError("E0603", "third", 100, 101);
  caused.causedBy = { message: "first", start: 4, end: 5 };
  let group = compileErrors([
    new CompileError("E0201", "first", 4, 5),
    new CompileError("E0201", "again", 14, 15),
    new CompileError("E0301", "second", 102, 103),
    caused,
  ]);
  group.sources = [{ base: 100, src: other, file: "g.fsh" }];
  const last = (all: boolean) => {
    const lines = formatError(group, "f.fsh", src(), "error", false, all).split(
      "\n",
    );
    return lines[lines.length - 1]!;
  };
  same(
    last(false),
    "error: could not compile due to 3 previous errors: 2 in f.fsh, 1 in g.fsh",
    "a folded error isn't counted",
  );
  same(
    last(true),
    "error: could not compile due to 4 previous errors: 2 in f.fsh, 2 in g.fsh",
    "with --all-errors it is",
  );
  const single = formatError(
    compileErrors([
      new CompileError("E0201", "first", 4, 5),
      new CompileError("E0301", "second", 14, 15),
    ]),
    "f.fsh",
    src(),
  ).split("\n");
  same(
    single[single.length - 1]!,
    "error: could not compile due to 2 previous errors",
    "one file names none",
  );
});

test("colour paints the location, the label, the message and the caret line, and nothing else", () => {
  const e = noted();
  same(
    formatError(e, "f.fsh", src(), "error", true),
    [
      "\x1b[1mf.fsh:2:5:\x1b[0m \x1b[1;31merror[E0201]\x1b[0m\x1b[1m: bad\x1b[0m",
      " 2 | use(a)",
      "   |     \x1b[1;31m^\x1b[0m",
      "\x1b[1mf.fsh:1:5:\x1b[0m \x1b[1mnote\x1b[0m\x1b[1m: moved here\x1b[0m",
      " 1 | let a = 1",
      "   |     \x1b[1m^\x1b[0m",
    ].join("\n"),
    "coloured",
  );
  assert(
    formatError(e, "f.fsh", src(), "warning", true).includes(
      "\x1b[1;33mwarning[E0201]\x1b[0m",
    ),
    "a warning is yellow",
  );
  const lines = formatError(
    compileErrors([noted(), noted()]),
    "f.fsh",
    src(),
    "error",
    true,
  ).split("\n");
  same(
    lines[lines.length - 1]!,
    "\x1b[1;31merror\x1b[0m\x1b[1m: could not compile due to 2 previous errors\x1b[0m",
    "the count line",
  );
});

test("only names the compiler made up are rewritten in messages, never text a user wrote", () => {
  const names = {
    local: new Set<string>(),
    madeUp: new Map([['test "made"', "the test 'made'"]]),
  };
  same(
    shown(`'test "made"-fsh3' throws`, names),
    "the test 'made' throws",
    "a made-up name",
  );
  same(
    shown(`can't find the package 'test "\\x"'`, names),
    `can't find the package 'test "\\x"'`,
    "a package name",
  );
  same(
    shown(`can't find 'test "other"'`, names),
    `can't find 'test "other"'`,
    "another name",
  );
  same(
    shown("'helper-fsh2' is unused", names),
    "'helper' is unused",
    "a hoisted name",
  );
});

// The message catalog is the one module diagnostics import, and it imports nothing itself.
test("diagnostics import only the message catalog, so they compile without the rest of the compiler", () => {
  const imports = (file: string): string[] =>
    read(join(root(), "src", file))
      .split("\n")
      .filter((line) => line.startsWith("import "));
  same(
    imports("diag.fsh")
      .filter((line) => !line.endsWith(` from "./messages.fsh";`))
      .join("\n"),
    "",
    "imports",
  );
  same(imports("messages.fsh").join("\n"), "", "the catalog's imports");
});

test("an error a kept check moved forward renders where its text is now", () => {
  // As `fishc watch` keeps the entry file after a line is added above it: base 0, every kept
  // position 5 later.
  const now = "// x\nlet a = 1\nuse(a)\n";
  let e = new CompileError("E0201", "bad", 14, 15, {
    message: "moved here",
    start: 4,
    end: 5,
  });
  e.sources = [{ base: 0, src: now, file: "f.fsh", moves: [[0, 17, 5]] }];
  same(
    formatError(e, "f.fsh", now),
    [
      "f.fsh:3:5: error[E0201]: bad",
      " 3 | use(a)",
      "   |     ^",
      "f.fsh:2:5: note: moved here",
      " 2 | let a = 1",
      "   |     ^",
    ].join("\n"),
    "rendered",
  );
});

test("an error as a GitHub Actions annotation names its file, line, column and end, its note escaped onto the message", () => {
  same(
    githubAnnotations(noted(), "src/f.fsh", src()),
    "::error file=src/f.fsh,line=2,col=5,endLine=2,endColumn=6,title=error[E0201]::bad%0Anote: src/f.fsh:1:5: moved here",
    "an error",
  );
  same(
    githubAnnotations(
      new CompileError("W0001", "50% unused, a: b", 4, 5),
      "a,b:c.fsh",
      src(),
      "warning",
    ),
    "::warning file=a%2Cb%3Ac.fsh,line=1,col=5,endLine=1,endColumn=6,title=warning[W0001]::50%25 unused, a: b",
    "a warning, escaped",
  );
});

test("a group of errors gives one annotation each, and no count", () => {
  const group = compileErrors([
    new CompileError("E0201", "first", 4, 5),
    new CompileError("E0301", "second", 14, 15),
  ]);
  same(
    githubAnnotations(group, "f.fsh", src()),
    [
      "::error file=f.fsh,line=1,col=5,endLine=1,endColumn=6,title=error[E0201]::first",
      "::error file=f.fsh,line=2,col=5,endLine=2,endColumn=6,title=error[E0301]::second",
    ].join("\n"),
    "the group",
  );
});
