// `fishc build -g`, DWARF line tables mapping the program's instructions to `.fsh` lines and
// variables describing its parameters and locals, each IR read from the native fishc's `--emit-llvm`.
import { spawnSync, which } from "std:child_process";
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { LLDB_RULES } from "../../src/debuginfo.fsh";
import {
  fishc,
  fishcPath,
  ran,
  removed,
  same,
  scratch,
  text,
  type Ran,
} from "./support.fsh";

function program(): string {
  return `function add(a: i64, b: i64): i64 {
  return a + b;
}

function main() {
  const x = add(1, 2);
  console.log(x);
}
`;
}

// Writes `files` into the directory `name` under `root`, the first being the entry, and gives its
// path.
function place(
  root: string,
  name: string,
  files: Ref<[string, string][]>,
): string {
  const dir = join(root, name);
  try {
    mkdirSync(dir);
    for (const [file, src] of files) writeFileSync(join(dir, file), src);
  } catch (e) {
    assert(false, `can't write ${dir}: ${e.message}`);
  }
  return join(dir, files[0][0]);
}

// The IR the native fishc emits for `file` with `flags`.
function emitted(file: string, flags: string[]): string {
  const dir = join(file, "..");
  const run = fishc(dir, ["build", file, "--emit-llvm", ...flags]);
  same(run.err, "", `emitting ${file}`);
  assert(run.code === 0, `emitting ${file} exited with ${run.code}`);
  return run.out;
}

// The `DILocation` line of the instruction in `ir` containing `pattern`.
function lineOf(ir: string, pattern: string): i64 {
  const lines = ir.split("\n");
  const at = lines.find((l) => l.includes(pattern) && l.includes("!dbg"));
  assert(at !== undefined, `no instruction with ${pattern} and !dbg`);
  const m = / !dbg (!\d+)$/.exec(at!);
  assert(m !== null, `no !dbg at the end of ${at!}`);
  const id = m![1];
  const head = `${id} = !DILocation(line: `;
  const loc = lines.find((l) => l.startsWith(head));
  assert(loc !== undefined, `no ${head}`);
  const rest = loc!.slice(head.length as i64);
  const n = parseInt(rest.slice(0, rest.indexOf(",")));
  assert(n !== null, `no line in ${loc!}`);
  return n!;
}

test(
  "-g gives each of the program's functions a subprogram, and each call its .fsh line",
  () => {
    const root = scratch("fish-debuginfo-");
    const file = place(root, "lines", [["main.fsh", program()]]);
    const ir = emitted(file, ["-g"]);
    assert(ir.includes("emissionKind: FullDebug"), "no FullDebug");
    assert(
      ir.includes('!DIFile(filename: "main.fsh", directory: ".")'),
      "no DIFile for main.fsh in the working directory",
    );
    assert(
      /!DISubprogram\(name: "add", [^)]*line: 1,/.test(ir),
      "no subprogram for add",
    );
    assert(
      /!DISubprogram\(name: "main", [^)]*line: 5,/.test(ir),
      "no subprogram for main",
    );
    assert(lineOf(ir, 'call i64 @"fsh.add"') === 6, "the call's line");
    assert(lineOf(ir, "@llvm.sadd.with.overflow.i64") === 2, "the add's line");
    assert(!ir.includes(";fsh."), "a ;fsh. comment");
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "-g describes each parameter and local with its name, line and type",
  () => {
    const root = scratch("fish-debuginfo-");
    const file = place(root, "variables", [
      [
        "main.fsh",
        `type Point = { x: i64; y: f64 };

function add(a: i64, b: u8): i64 {
  const p: Point = { x: a, y: 1.5 };
  return p.x + (b as i64);
}

function main() {
  const flag = true;
  console.log(add(1, 2), flag);
}
`,
      ],
    ]);
    const ir = emitted(file, ["-g"]);
    assert(
      /!DILocalVariable\(name: "a", arg: 1, scope: ![0-9]+, file: ![0-9]+, line: 3, type: !DIDerivedType\(tag: DW_TAG_typedef, name: "i64", baseType: !DIBasicType\(name: "i64", size: 64, encoding: DW_ATE_signed\)\)\)/.test(
        ir,
      ),
      "no variable for a",
    );
    assert(
      /!DILocalVariable\(name: "b", arg: 2, [^\n]*encoding: DW_ATE_unsigned\)\)/.test(
        ir,
      ),
      "no variable for b",
    );
    assert(
      /!DILocalVariable\(name: "p", scope: [^\n]*line: 4, type: !DICompositeType\(tag: DW_TAG_structure_type, [^\n]*name: "x", [^\n]*name: "y", baseType: !DIDerivedType\(tag: DW_TAG_typedef, name: "number", baseType: !DIBasicType\(name: "number", size: 64, encoding: DW_ATE_float\)/.test(
        ir,
      ),
      "no structure for p",
    );
    assert(
      /!DILocalVariable\(name: "flag", [^\n]*line: 9, type: !DIDerivedType\(tag: DW_TAG_typedef, name: "boolean", baseType: !DIBasicType\(name: "boolean", size: 8, encoding: DW_ATE_boolean\)\)\)/.test(
        ir,
      ),
      "no variable for flag",
    );
    assert(
      ir.includes("call void @llvm.dbg.declare(metadata ptr %"),
      "no llvm.dbg.declare",
    );
    assert(
      ir.includes(
        "declare void @llvm.dbg.declare(metadata, metadata, metadata)",
      ),
      "llvm.dbg.declare isn't declared",
    );
    assert(!ir.includes(";fsh."), "a ;fsh. comment");
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "without -g the IR has no debug metadata",
  () => {
    const root = scratch("fish-debuginfo-");
    const ir = emitted(place(root, "plain", [["main.fsh", program()]]), []);
    assert(!ir.includes("!dbg"), "a !dbg");
    assert(!ir.includes(";fsh."), "a ;fsh. comment");
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "a release -g build marks its subprograms optimized",
  () => {
    const root = scratch("fish-debuginfo-");
    const ir = emitted(place(root, "optimized", [["main.fsh", program()]]), [
      "--release",
      "-g",
    ]);
    assert(ir.includes("isOptimized: true"), "no isOptimized");
    assert(
      ir.includes("DISPFlagDefinition | DISPFlagOptimized"),
      "no DISPFlagOptimized",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "a function from an imported file is described in that file",
  () => {
    const root = scratch("fish-debuginfo-");
    const file = place(root, "files", [
      [
        "main.fsh",
        `import { twice } from "./util.fsh";\n\nfunction main() {\n  console.log(twice(4));\n}\n`,
      ],
      [
        "util.fsh",
        `export function twice(n: i64): i64 {\n\n  return n * 2;\n}\n`,
      ],
    ]);
    const ir = emitted(file, ["-g"]);
    const m = /^(!\d+) = !DIFile\(filename: "util\.fsh"/m.exec(ir);
    assert(m !== null, "no DIFile for util.fsh");
    const util = m![1];
    const head = `!DISubprogram(name: "twice", `;
    const at = ir.indexOf(head);
    assert(at >= 0, "no subprogram for twice");
    const fields = ir.slice(at, ir.indexOf(")", at));
    assert(
      fields.includes(`file: ${util}, line: 1,`),
      `twice's subprogram: ${fields}`,
    );
    assert(
      lineOf(ir, "@llvm.smul.with.overflow.i64") === 3,
      "the multiply's line",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

function stdProgram(): string {
  return `function main() {
  const words = ["a", "bb", "ccc"].map((w) => w.toUpperCase());
  let m = new Map<string, usize>();
  for (const w of words) m.set(w, w.length);
  console.log(words.join(","), m.get("BB"));
}
`;
}

// Runs the native fishc with `args` in `cwd` and the cache at `cache`.
function cachedFishc(cwd: string, cache: string, args: string[]): Ran {
  const run = spawnSync(
    "env",
    [`FISH_CACHE_DIR=${cache}`, fishcPath(), ...args],
    { cwd },
  );
  return {
    code: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

function stdObjects(cache: string): string[] {
  try {
    let found = readdirSync(join(cache, "objects")).filter((f) =>
      f.startsWith("std-"),
    );
    found.sort();
    return found;
  } catch (e) {
    assert(false, `can't list ${cache}: ${e.message}`);
    return [];
  }
}

test(
  "-g dev and release builds run as plain ones do, and share std's cached object",
  () => {
    const root = scratch("fish-debuginfo-");
    const file = place(root, "binaries", [["main.fsh", stdProgram()]]);
    const cache = join(root, "cache");
    const dir = join(root, "binaries");
    const built = (out: string, flags: string[]) => {
      ran(
        cachedFishc(dir, cache, ["build", file, "-o", out, ...flags]),
        0,
        "",
        "",
        `building ${out}`,
      );
      return text(spawnSync(join(dir, out), []).stdout);
    };
    same(built("plain", []), "A,BB,CCC 2\n", "the plain build");
    const std = stdObjects(cache);
    assert(std.length === 1, `std's objects: ${JSON.stringify(std)}`);
    same(built("debug", ["-g"]), "A,BB,CCC 2\n", "the -g build");
    same(
      built("release", ["-g", "--release"]),
      "A,BB,CCC 2\n",
      "the release -g build",
    );
    assert(
      stdObjects(cache) === std,
      `std's objects now: ${JSON.stringify(stdObjects(cache))}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "fishc run -g runs the program",
  () => {
    const root = scratch("fish-debuginfo-");
    const file = place(root, "run", [["main.fsh", program()]]);
    ran(
      fishc(join(root, "run"), ["run", file, "-g"]),
      0,
      "3\n",
      "",
      "fishc run -g",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "lldb stops at a breakpoint on a .fsh line",
  () => {
    if (which("lldb") === null) {
      skip("no lldb on PATH");
    }
    const root = scratch("fish-debuginfo-");
    const file = place(root, "lldb", [["main.fsh", program()]]);
    const dir = join(root, "lldb");
    assert(
      fishc(dir, ["build", file, "-g", "-o", "prog"]).code === 0,
      "the build failed",
    );
    const session = spawnSync(
      "lldb",
      [
        "-b",
        "-o",
        "b main.fsh:6",
        "-o",
        "run",
        "-o",
        "bt",
        "-o",
        "kill",
        "prog",
      ],
      { cwd: dir },
    );
    const out = text(session.stdout);
    assert(
      out.includes("Breakpoint 1: where = prog`main + "),
      `lldb said:\n${out}`,
    );
    assert(
      /frame #0: .* prog`main at main\.fsh:6:13/.test(out),
      `lldb said:\n${out}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "lldb shows a parameter's and a local's values",
  () => {
    if (which("lldb") === null) {
      console.log("skip: no lldb on PATH");
      return;
    }
    const root = scratch("fish-debuginfo-");
    const file = place(root, "values", [["main.fsh", program()]]);
    const dir = join(root, "values");
    assert(
      fishc(dir, ["build", file, "-g", "-o", "prog"]).code === 0,
      "the build failed",
    );
    const session = spawnSync(
      "lldb",
      [
        "-b",
        "-o",
        "b main.fsh:2",
        "-o",
        "run",
        "-o",
        "frame variable",
        "-o",
        "kill",
        "prog",
      ],
      { cwd: dir },
    );
    const out = text(session.stdout);
    assert(
      /\(i64\) a = 1\b/.test(out) && /\(i64\) b = 2\b/.test(out),
      `lldb said:\n${out}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// A timed build compiles and links in two clang calls, which on macOS must still leave a .dSYM.
test("lldb resolves a .fsh breakpoint in a build timed with --timings", () => {
  if (which("lldb") === null) {
    skip("no lldb on PATH");
  }
  const root = scratch("fish-debuginfo-");
  const file = place(root, "timed", [["main.fsh", program()]]);
  const dir = join(root, "timed");
  assert(
    fishc(dir, ["build", file, "-g", "--timings", "-o", "prog"]).code === 0,
    "the build failed",
  );
  if (process.platform === "darwin") {
    try {
      assert(readdirSync(dir).includes("prog.dSYM"), "no prog.dSYM");
    } catch (e) {
      assert(false, e.message);
    }
  }
  const session = spawnSync("lldb", ["-b", "-o", "b main.fsh:6", "prog"], {
    cwd: dir,
  });
  assert(
    text(session.stdout).includes("Breakpoint 1: where = prog`main + "),
    `lldb said:\n${text(session.stdout)}`,
  );
  removed(root);
});

test(
  "-g escapes a directory name holding a newline, a tab, a quote, a backslash and non-ASCII",
  () => {
    const root = scratch("fish-debuginfo-");
    const name = 'we\nird\t"q\\é';
    const file = place(root, name, [["main.fsh", program()]]);
    const dir = join(root, name);
    const emitting = fishc(root, ["build", file, "--emit-llvm", "-g"]);
    assert(
      emitting.code === 0,
      `emitting exited with ${emitting.code}: ${emitting.err}`,
    );
    assert(
      emitting.out.includes(`directory: "we\\0Aird\\09\\22q\\5C\\C3\\A9")`),
      "no escaped DIFile directory",
    );
    ran(
      fishc(dir, ["build", file, "-g", "-o", "prog"]),
      0,
      "",
      "",
      "the -g build",
    );
    same(
      text(spawnSync(join(dir, "prog"), []).stdout),
      "3\n",
      "the program's output",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// Two places, the same program: the binaries, and on macOS their .dSYMs, are byte for byte the same.
test(
  "a -g build of the same program in two directories is byte-identical",
  () => {
    const root = scratch("fish-debuginfo-");
    let binaries: string[] = [];
    for (const name of ["one", "two"]) {
      // Named from the directory it is built in: a path given whole is kept in panic locations.
      place(root, name, [["main.fsh", program()]]);
      ran(
        fishc(join(root, name), ["build", "main.fsh", "-g", "-o", "prog"]),
        0,
        "",
        "",
        `the -g build in ${name}`,
      );
      binaries.push(join(root, name, "prog"));
    }
    assert(
      spawnSync("cmp", [binaries[0]!, binaries[1]!]).status === 0,
      "the binaries differ",
    );
    if (process.platform === "darwin") {
      const dwarf = (at: string) => `${at}.dSYM/Contents/Resources/DWARF/prog`;
      assert(
        spawnSync("cmp", [dwarf(binaries[0]!), dwarf(binaries[1]!)]).status ===
          0,
        "the .dSYMs differ",
      );
    }
    removed(root);
  },
  { timeout: 120_000 },
);

// The release binary shipped carries no DWARF: it is in a .dSYM beside it on macOS, and in a .debug
// file its .gnu_debuglink names on Linux.
test(
  "a release -g build keeps its debug info in a file of its own",
  () => {
    const root = scratch("fish-debuginfo-");
    const file = place(root, "split", [["main.fsh", program()]]);
    const dir = join(root, "split");
    ran(
      fishc(dir, ["build", file, "--release", "-g", "-o", "prog"]),
      0,
      "",
      "",
      "the release -g build",
    );
    try {
      const files = readdirSync(dir);
      if (process.platform === "darwin")
        assert(
          files.includes("prog.dSYM"),
          `no prog.dSYM: ${JSON.stringify(files)}`,
        );
      else {
        assert(
          files.includes("prog.debug"),
          `no prog.debug: ${JSON.stringify(files)}`,
        );
        const binary = new TextDecoder().decode(
          readFileSync(join(dir, "prog")),
        );
        assert(
          binary.includes(".gnu_debuglink") && !binary.includes(".debug_info"),
          "the binary still holds its DWARF, or names no .debug file",
        );
      }
    } catch (e) {
      assert(false, e.message);
    }
    same(
      text(spawnSync(join(dir, "prog"), []).stdout),
      "3\n",
      "the split build's output",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

function valuesProgram(): string {
  // A string constant without a type has its literal's type, whose value is known while compiling
  // and so takes no storage; the annotation keeps each in a slot a debugger can read.
  return `function main() {
  const greeting: string = "hello, debugger";
  const short: string = "hi";
  const xs: i64[] = [1, 2, 3];
  const some: i64 | null = 5;
  const none: string | null = null;
  console.log(greeting, short, xs.length, some, none);
}
`;
}

test(
  "-g describes a string, an array and a union by the parts lldb's display rules recognize",
  () => {
    const root = scratch("fish-debuginfo-");
    const ir = emitted(place(root, "shapes", [["main.fsh", valuesProgram()]]), [
      "-g",
    ]);
    assert(
      /!DILocalVariable\(name: "greeting", [^\n]*name: "string", size: 64, [^\n]*name: "\(text\)"/.test(
        ir,
      ),
      "no (text) part for greeting",
    );
    assert(
      /!DILocalVariable\(name: "xs", [^\n]*name: "\(buffer\)", baseType: !DIDerivedType\(tag: DW_TAG_pointer_type, [^\n]*name: "\(length\)"[^\n]*name: "\(capacity\)"/.test(
        ir,
      ),
      "no array parts for xs",
    );
    assert(
      /!DILocalVariable\(name: "some", [^\n]*name: "\(tag\)"[^\n]*name: "\(payload\)", baseType: !DICompositeType\(tag: DW_TAG_union_type, /.test(
        ir,
      ),
      "no union parts for some",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "lldb shows strings, arrays and Options as values through the display rules",
  () => {
    if (which("lldb") === null) {
      skip("no lldb on PATH");
    }
    const root = scratch("fish-debuginfo-");
    const file = place(root, "rules", [["main.fsh", valuesProgram()]]);
    const dir = join(root, "rules");
    assert(
      fishc(dir, ["build", file, "-g", "-o", "prog"]).code === 0,
      "the build failed",
    );
    const rules = join(dir, "fish_lldb.py");
    try {
      writeFileSync(rules, LLDB_RULES);
    } catch (e) {
      assert(false, e.message);
    }
    const session = spawnSync(
      "lldb",
      [
        "-b",
        "-o",
        `command script import ${rules}`,
        "-o",
        "b main.fsh:7",
        "-o",
        "run",
        "-o",
        "frame variable",
        "-o",
        "kill",
        "prog",
      ],
      { cwd: dir },
    );
    const out = text(session.stdout);
    assert(
      out.includes('(string) greeting = "hello, debugger"'),
      `lldb said:\n${out}`,
    );
    assert(out.includes('(string) short = "hi"'), `lldb said:\n${out}`);
    assert(
      /\(i64\[\]\) xs = length=3 \{\s*\[0\] = 1\s*\[1\] = 2\s*\[2\] = 3\s*\}/.test(
        out,
      ),
      `lldb said:\n${out}`,
    );
    assert(/\) some = 5\b/.test(out), `lldb said:\n${out}`);
    assert(/\) none = null\b/.test(out), `lldb said:\n${out}`);
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "fishc debug opens lldb on a -g build with the display rules loaded",
  () => {
    if (which("lldb") === null) {
      skip("no lldb on PATH");
    }
    const root = scratch("fish-debuginfo-");
    const file = place(root, "debug", [["main.fsh", valuesProgram()]]);
    // Reading commands from a pipe, lldb runs the program without waiting for it to stop, and the
    // program takes the rest of the input; synchronous mode waits at the breakpoint, as a terminal does.
    const run = fishc(
      join(root, "debug"),
      ["debug", file],
      "script lldb.debugger.SetAsync(False)\nb main.fsh:7\nrun\nframe variable greeting xs\nkill\nquit\n",
    );
    assert(
      run.out.includes('(string) greeting = "hello, debugger"'),
      `lldb said:\n${run.out}${run.err}`,
    );
    assert(
      run.out.includes("xs = length=3"),
      `lldb said:\n${run.out}${run.err}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "fishc debug takes no output path",
  () => {
    const root = scratch("fish-debuginfo-");
    const file = place(root, "usage", [["main.fsh", valuesProgram()]]);
    const run = fishc(join(root, "usage"), ["debug", file, "-o", "prog"]);
    assert(
      run.code === 2 && run.err.startsWith("usage: fishc debug"),
      `fishc debug -o said: ${run.err}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);
