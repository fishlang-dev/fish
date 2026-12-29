// The object cache, through the native fishc where a build from the command line shows it, and in
// process where a test calls the compiler. Fish can't set `process.env` yet, so a test that moves
// FISH_CACHE_DIR or PATH for its in-process builds runs itself again in a child process with them
// set: `again` starts this test binary on the same test, FISH_CACHE_TEST_ROOT naming the directory
// the parent made, and fails with the child's output. Each session parses std itself, so there is no
// parsed-tree cache to test. The slower tests take two-minute limits.
import { spawnSync, which } from "std:child_process";
import {
  chmodSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { basename, join } from "std:path";
import { argv } from "std:process";
import {
  catalogued,
  CompileError,
  formatError,
  noted,
  shown,
} from "../../src/diag.fsh";
import {
  build,
  buildAsync,
  compile,
  engineDir,
  runtimeLinks,
  runtimeMarks,
  runtimeUnits,
} from "../../src/main.fsh";
import {
  buildSession,
  cachedObject,
  cachedObjectAsync,
  files,
  mathObjectsAsync,
  objectAsync,
  type Unit,
} from "../../src/mathlib.fsh";
import {
  CHECK_FORMAT,
  checkKey,
  checkPath,
  outputKey,
  outputPath,
  readCheck,
  readEnvelope,
  readOutput,
  readWarnings,
  writeCheck,
  writeOutput,
  writtenEnvelope,
  writtenWarnings,
  type Envelope,
  type Output,
} from "../../src/checkcache.fsh";
import { newSession } from "../../src/compilation.fsh";
import { hostTarget } from "../../src/target.fsh";
import { sizeText } from "../../src/objectcache.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  fishcPath,
  read,
  removed,
  root as repo,
  same,
  scratch,
  text,
} from "./support.fsh";

// The directory the parent test made, in the child `again` starts, else "".
function childRoot(): string {
  return process.env.FISH_CACHE_TEST_ROOT ?? "";
}

// Runs this test again in a child process in `cwd`, with the cache at `cache` and `vars` set.
function again(root: string, cache: string, cwd: string, vars: string[]): void {
  const run = spawnSync(
    "env",
    [
      `FISH_CACHE_TEST_ROOT=${root}`,
      `FISH_CACHE_DIR=${cache}`,
      ...vars,
      process.execPath,
      argv()[2],
    ],
    { cwd },
  );
  assert(
    run.status === 0,
    `the test's child process failed:\n${text(run.stdout)}${text(run.stderr)}`,
  );
}

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function made(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't make ${path}: ${e.message}`);
  }
}

function listed(dir: string): string[] {
  try {
    let names = readdirSync(dir);
    names.sort();
    return names;
  } catch (e) {
    assert(false, `can't list ${dir}: ${e.message}`);
    return [];
  }
}

function mtime(path: string): f64 {
  try {
    return statSync(path).mtimeMs;
  } catch (e) {
    assert(false, `can't stat ${path}: ${e.message}`);
    return 0;
  }
}

function failure(e: CompileError | Error | IoError | JsonError): string {
  if (e instanceof CompileError) return formatError(e, "", "");
  return (e as { message: string }).message;
}

// Runs the native fishc with `args` and the cache at `cache`, failing on any stderr or exit code.
function fishc(cache: string, args: string[]): void {
  const run = spawnSync("env", [
    `FISH_CACHE_DIR=${cache}`,
    fishcPath(),
    ...args,
  ]);
  same(text(run.stderr), "", `fishc ${args.join(" ")}`);
  assert(
    run.status === 0,
    `fishc ${args.join(" ")} exited with ${run.status ?? -1}`,
  );
}

function ranOut(file: string): string {
  return text(spawnSync(file, []).stdout);
}

function hello(root: string): string {
  const file = join(root, "hello.fsh");
  write(file, `function main() { console.log("hello"); }\n`);
  return file;
}

// The objects in `cache` whose names start with `prefix`, each with its modification time.
function stamped(cache: string, prefix: string): string {
  const names = listed(join(cache, "objects")).filter((f) =>
    f.startsWith(prefix),
  );
  return JSON.stringify(
    names.map((f) => [f, mtime(join(cache, "objects", f))]),
  );
}

function count(cache: string, prefix: string): usize {
  return listed(join(cache, "objects")).filter((f) => f.startsWith(prefix))
    .length;
}

test(
  "the runtime is compiled once per cache, and once more for a release build",
  () => {
    const root = scratch("fish-cache-");
    const program = hello(root);
    const cache = join(root, "cache");
    const out = join(root, "hello");
    fishc(cache, ["build", program, "-o", out]);
    const first = stamped(cache, "runtime");
    assert(count(cache, "runtime") === 1, `the runtime's objects: ${first}`);
    fishc(cache, ["build", program, "-o", out]);
    same(
      stamped(cache, "runtime"),
      first,
      "the runtime's objects after a second build",
    );
    same(ranOut(out), "hello\n", "the program");
    fishc(cache, ["build", program, "-o", out, "--release"]);
    assert(
      count(cache, "runtime") === 2,
      `the runtime's objects after a release build: ${stamped(cache, "runtime")}`,
    );
    same(ranOut(out), "hello\n", "the release program");
    same(
      JSON.stringify(
        listed(join(cache, "objects")).filter((f) => !f.endsWith(".o")),
      ),
      "[]",
      "what else is in the cache",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "a change to the runtime's source or flags is a new object",
  () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-cache-");
      again(r, join(r, "unit"), r, []);
      removed(r);
      return;
    }
    let session = cachedSession();
    try {
      const units = runtimeUnits([""], false);
      const unit: Ref<Unit> = units[0];
      const built = cachedObject(session, unit);
      const twice = cachedObject(session, unit);
      same(twice, built, "the object built again");
      const edited: Unit = {
        name: unit.name,
        args: [...unit.args],
        stdin: `${unit.stdin ?? ""}\nint fsh_rt_edited;\n`,
        inputs: [...unit.inputs],
      };
      const editedObject = cachedObject(session, edited);
      const flagged: Unit = {
        name: unit.name,
        args: [...unit.args, "-DFSH_FLAGGED"],
        stdin: unit.stdin,
        inputs: [...unit.inputs],
      };
      const flaggedObject = cachedObject(session, flagged);
      assert(
        new Set([built, editedObject, flaggedObject]).size === 3,
        `the objects: ${built}, ${editedObject}, ${flaggedObject}`,
      );
      assert(
        listed(join(root, "unit", "objects")).length === 3,
        `the cache holds ${JSON.stringify(listed(join(root, "unit", "objects")))}`,
      );
    } catch (e) {
      assert(false, failure(e));
    }
  },
  { timeout: 120_000 },
);

test(
  "a failed compile leaves nothing in the cache",
  () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-cache-");
      again(r, join(r, "failed"), r, []);
      removed(r);
      return;
    }
    let session = cachedSession();
    let message = "";
    try {
      const broken: Unit = {
        name: "broken",
        args: ["-x", "c", "-"],
        stdin: "this is not C",
        inputs: [],
      };
      const _object = cachedObject(session, broken);
    } catch (e) {
      message = failure(e);
    }
    assert(
      message.includes("clang failed building broken"),
      `expected a clang failure, got: ${message === "" ? "an object" : message}`,
    );
    same(
      JSON.stringify(listed(join(root, "failed", "objects"))),
      "[]",
      "the cache",
    );
  },
  { timeout: 120_000 },
);

test(
  "an object cache that can't be written fails the build once, naming it",
  async () => {
    const root = scratch("fish-cache-");
    const objects = join(root, "objects");
    made(objects);
    let message = "";
    try {
      chmodSync(objects, 0o555);
      const unit: Unit = {
        name: "small",
        args: ["-x", "c", "-"],
        stdin: "int small;",
        inputs: [],
      };
      const _object = await objectAsync(unit, join(objects, "small.o"));
    } catch (e) {
      message = failure(e);
    }
    try {
      chmodSync(objects, 0o755);
    } catch (_e) {}
    removed(root);
    assert(
      message.includes(`can't write the object cache at ${objects}`),
      `expected the cache named, got: ${message === "" ? "an object" : message}`,
    );
  },
  { timeout: 30_000 },
);

// `dir` made once a build has had a moment to find it missing.
async function appearing(dir: string): Promise<string> {
  await sleep(200);
  made(dir);
  return "";
}

// The cache's objects directory as a link to `target`, which is missing, so making the lock fails
// with ENOENT until `target` is there.
function dangling(root: string, target: string): string {
  const objects = join(root, "objects");
  try {
    symlinkSync(target, objects);
  } catch (e) {
    assert(false, `can't link ${objects}: ${e.message}`);
  }
  return objects;
}

test(
  "a lock that can't be made for a passing reason is tried again until it can",
  async () => {
    const root = scratch("fish-cache-");
    const later = join(root, "later", "objects");
    const objects = dangling(root, later);
    const unit: Unit = {
      name: "small",
      args: ["-x", "c", "-"],
      stdin: "int small;",
      inputs: [],
    };
    let message = "";
    try {
      const _built = await Promise.all([
        objectAsync(unit, join(objects, "small.o")),
        appearing(later),
      ]);
    } catch (e) {
      message = failure(e);
    }
    same(message, "", "the build");
    assert(
      listed(later).includes("small.o"),
      `the cache holds ${JSON.stringify(listed(later))}`,
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a lock that keeps failing for a passing reason fails the build, naming the error",
  async () => {
    const root = scratch("fish-cache-");
    const objects = dangling(root, join(root, "never", "objects"));
    const unit: Unit = {
      name: "small",
      args: ["-x", "c", "-"],
      stdin: "int small;",
      inputs: [],
    };
    let message = "";
    try {
      const _object = await objectAsync(unit, join(objects, "small.o"));
    } catch (e) {
      message = failure(e);
    }
    removed(root);
    assert(
      message.includes("can't make the lock") &&
        message.includes("no such file or directory"),
      `expected the error named, got: ${message === "" ? "an object" : message}`,
    );
  },
  { timeout: 30_000 },
);

test(
  "static and shared libraries link the cached runtime, built position-independent",
  () => {
    const root = scratch("fish-cache-");
    const program = hello(root);
    const cache = join(root, "lib");
    const lib = join(root, "adder.fsh");
    write(lib, `export function add(a: i32, b: i32): i32 { return a + b; }\n`);
    fishc(cache, ["build", lib, "-o", join(root, "adder"), "--lib=static"]);
    const first = listed(join(cache, "objects")).filter((f) =>
      f.startsWith("runtime"),
    );
    assert(
      first.length === 1,
      `the runtime's objects: ${JSON.stringify(first)}`,
    );
    const stamps = stamped(cache, "runtime");
    fishc(cache, ["build", lib, "-o", join(root, "adder"), "--lib=shared"]);
    same(
      stamped(cache, "runtime"),
      stamps,
      "the runtime's objects after a shared build",
    );
    const archive = text(
      spawnSync("ar", ["t", join(root, "libadder.a")]).stdout,
    );
    assert(archive.includes(first[0]), `the archive holds:\n${archive}`);
    const c = join(root, "use.c");
    write(
      c,
      `#include "adder.h"\n#include <stdio.h>\nint main(void) { printf("%d\\n", add(2, 3)); }\n`,
    );
    const out = join(root, "use");
    const linked = spawnSync("clang", [
      c,
      "-I",
      root,
      join(root, "libadder.a"),
      "-lm",
      "-pthread",
      "-o",
      out,
    ]);
    assert(linked.status === 0, `clang failed:\n${text(linked.stderr)}`);
    same(ranOut(out), "5\n", "the C program");
    fishc(cache, ["build", program, "-o", join(root, "hello-pie")]);
    assert(
      count(cache, "runtime") === 2,
      `the runtime's objects after an executable: ${stamped(cache, "runtime")}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

function engineProgram(root: string): string {
  const file = join(root, "engine.fsh");
  write(
    file,
    `import { evaluate } from "std:engine";\nfunction main() {\n  const v = evaluate("export default 1;");\n  console.log("ok");\n}\n`,
  );
  return file;
}

// Builds the program calling the engine into `out`, in a session allowing the test hook.
function buildEngine(program: string, out: string): void {
  let session = cachedSession();
  session.engineHook = true;
  try {
    const _warnings = build(session, program, out);
  } catch (e) {
    assert(false, failure(e));
  }
  same(ranOut(out), "ok\n", "the program calling the engine");
}

function engineObjects(cache: string): string {
  const names = listed(join(cache, "objects")).filter((f) =>
    /^(quickjs|libregexp|libunicode|dtoa|runtime-js)-/.test(f),
  );
  return JSON.stringify(
    names.map((f) => [f, mtime(join(cache, "objects", f))]),
  );
}

test(
  "a program calling the JS engine compiles the engine once",
  () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-cache-");
      again(r, join(r, "engine"), r, []);
      removed(r);
      return;
    }
    const cache = join(root, "engine");
    const program = engineProgram(root);
    const out = join(root, "engine-bin");
    buildEngine(program, out);
    const first = engineObjects(cache);
    assert(
      listed(join(cache, "objects")).filter((f) =>
        /^(quickjs|libregexp|libunicode|dtoa|runtime-js)-/.test(f),
      ).length === 5,
      `the engine's objects: ${first}`,
    );
    buildEngine(program, out);
    same(
      engineObjects(cache),
      first,
      "the engine's objects after a second build",
    );
  },
  { timeout: 120_000 },
);

test(
  "headers in the working directory never reach a cached object",
  () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-cache-");
      const evil = join(r, "evil");
      made(join(evil, "shared", "math"));
      for (const header of ["quickjs.h", "cutils.h", "shared/math/acos.h"])
        write(join(evil, header), `#error poisoned\nint fsh_poisoned = 1;\n`);
      again(r, join(r, "poison"), evil, []);
      removed(r);
      return;
    }
    const cache = join(root, "poison");
    buildEngine(engineProgram(root), join(root, "poison-bin"));
    for (const f of listed(join(cache, "objects"))) {
      try {
        const bytes = readFileSync(join(cache, "objects", f));
        assert(
          !text(bytes).includes("fsh_poisoned"),
          `${f} holds the poisoned header`,
        );
      } catch (e) {
        assert(false, `can't read ${f}: ${e.message}`);
      }
    }
  },
  { timeout: 120_000 },
);

// Builds `program` into `out` in a session of its own, giving the failure or "".
async function builtQuietly(program: string, out: string): Promise<string> {
  try {
    const _warnings = await buildAsync(cachedSession(), program, out);
    return "";
  } catch (e) {
    return failure(e);
  }
}

test(
  "builds running at once compile each object once",
  async () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-cache-");
      const bin = join(r, "shim");
      const log = join(r, "clang.log");
      made(bin);
      const clang = which("clang");
      assert(clang !== null, "no clang on PATH");
      write(
        join(bin, "clang"),
        `#!/bin/sh\necho "$@" >> ${JSON.stringify(log)}\nexec ${JSON.stringify(clang!)} "$@"\n`,
      );
      try {
        chmodSync(join(bin, "clang"), 0o755);
      } catch (e) {
        assert(false, e.message);
      }
      again(r, join(r, "concurrent"), r, [
        `PATH=${bin}:${process.env.PATH ?? ""}`,
      ]);
      removed(r);
      return;
    }
    const cache = join(root, "concurrent");
    const program = hello(root);
    const outs = [1, 2, 3, 4].map((i) => join(root, `concurrent-${i}`));
    let builds: Promise<string>[] = [];
    for (const out of outs) builds.push(builtQuietly(program, out));
    const failures = await Promise.all(builds);
    for (const f of failures) assert(f === "", f);
    for (const out of outs) same(ranOut(out), "hello\n", out);
    const compiles = read(join(root, "clang.log"))
      .split("\n")
      .filter((line) => / -c -o /.test(line));
    const objects = listed(join(cache, "objects"));
    assert(
      objects.every((f) => f.endsWith(".o")),
      `the cache holds ${JSON.stringify(objects)}`,
    );
    assert(
      compiles.length === objects.length,
      `${compiles.length} compiles for ${objects.length} objects:\n${compiles.join("\n")}`,
    );
    const runtimes = compiles.filter((line) => line.includes("/runtime-"));
    assert(
      runtimes.length === 1,
      `the runtime was compiled ${runtimes.length} times`,
    );
  },
  { timeout: 120_000 },
);

test(
  "an edit to a hashed engine header is a new object",
  () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-cache-");
      again(r, join(r, "header"), r, []);
      removed(r);
      return;
    }
    let session = cachedSession();
    try {
      const ir = "  call void @fsh_rt_js_eval()";
      const engine = files(engineDir());
      for (const unit of runtimeUnits([ir], false))
        assert(
          unit.inputs === engine,
          `${unit.name}'s inputs: ${JSON.stringify(unit.inputs)}`,
        );
      const copy = join(root, "engine-copy");
      const copied = spawnSync("cp", ["-R", engineDir(), copy]);
      assert(copied.status === 0, `cp failed: ${text(copied.stderr)}`);
      const probe = (): Unit => ({
        name: "header",
        args: ["-x", "c", "-", "-I", copy],
        stdin: `#include "quickjs.h"\nint fsh_probe;\n`,
        inputs: files(copy),
      });
      const before = cachedObject(session, probe());
      const header = join(copy, "cutils.h");
      writeFileSync(header, `${readFileSync(header, "utf8")}\n/* edited */\n`);
      const after = cachedObject(session, probe());
      assert(
        after !== before,
        `the edited header gave the same object ${after}`,
      );
    } catch (e) {
      assert(false, failure(e));
    }
  },
  { timeout: 120_000 },
);

function httpProgram(): string {
  return `async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  const res = await app.handle(new Request("http://h/users/7"));
  const body = await res.text();
  console.log(res.status, body);
}
`;
}

function stdObjects(cache: string): string[] {
  return listed(join(cache, "objects")).filter((f) => f.startsWith("std-"));
}

// Each build is a process of its own, as a rebuild from the command line is.
test(
  "a dev build keeps std's object across edits to the program's own code",
  () => {
    const root = scratch("fish-cache-");
    const cache = join(root, "split");
    const base = httpProgram();
    const file = join(root, "edited.fsh");
    const out = join(root, "edited");
    const built = (src: string) => {
      write(file, src);
      fishc(cache, ["build", file, "-o", out]);
      return ranOut(out);
    };
    same(built(base), "200 user 7\n", "the program");
    const first = stdObjects(cache);
    assert(first.length > 0, `std's objects: ${JSON.stringify(first)}`);
    const edits: [string, string][] = [
      [base.replace('"user "', '"member "'), "200 member 7\n"],
      [
        base.replace(
          'new Response("user " + req.param("id"))',
          '{ const id = req.param("id"); return new Response(id + " is a user"); }',
        ),
        "200 7 is a user\n",
      ],
      [base.replaceAll("body", "text"), "200 user 7\n"],
    ];
    for (const [src, expected] of edits) {
      same(built(src), expected, "the edited program");
      assert(
        stdObjects(cache) === first,
        `std's objects after an edit: ${JSON.stringify(stdObjects(cache))}`,
      );
    }
    const aggregate = base.replace(
      "console.log(res.status, body);",
      "console.log(res.status, body, new AggregateError([1, 2]).errors.length);",
    );
    same(built(aggregate), "200 user 7 2\n", "the program using more of std");
    // std's parts are filled in order up to a size, so what more of std adds can push the start of
    // the part after it along too, but not every part is made again.
    const after = stdObjects(cache);
    assert(
      after.length > first.length && after.length - first.length < first.length,
      `std's objects after using more of it: ${JSON.stringify(after)}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "a dev build compiles again only the objects of the files whose code changed",
  () => {
    const root = scratch("fish-cache-");
    const cache = join(root, "per-file");
    const dir = join(root, "per-file-src");
    made(dir);
    write(
      join(dir, "a.fsh"),
      `export function twice(n: i64): i64 { return n * 2; }\n`,
    );
    write(
      join(dir, "main.fsh"),
      `import { twice } from "./a.fsh";\nimport { greet } from "./b.fsh";\nfunction main() { console.log(greet("fish"), twice(21)); }\n`,
    );
    const out = join(root, "per-file-out");
    const built = (b: string) => {
      write(join(dir, "b.fsh"), b);
      fishc(cache, ["build", join(dir, "main.fsh"), "-o", out]);
      return ranOut(out);
    };
    const objectsOf = (name: string) =>
      listed(join(cache, "objects")).filter((f) =>
        f.startsWith(`file-${name}.fsh-`),
      );
    same(
      built(`export function greet(s: string): string { return "hi " + s; }\n`),
      "hi fish 42\n",
      "the program",
    );
    const a = objectsOf("a");
    const b = objectsOf("b");
    assert(a.length === 1, `a.fsh's objects: ${JSON.stringify(a)}`);
    assert(b.length === 1, `b.fsh's objects: ${JSON.stringify(b)}`);
    same(
      built(
        `export function greet(s: string): string { return "hello " + s; }\n`,
      ),
      "hello fish 42\n",
      "the edited program",
    );
    assert(
      objectsOf("a") === a,
      `a.fsh's objects after editing b.fsh: ${JSON.stringify(objectsOf("a"))}`,
    );
    assert(
      objectsOf("b").length === 2,
      `b.fsh's objects after editing it: ${JSON.stringify(objectsOf("b"))}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

type Program = { file: string; src: string };

// Every 10th case of the test programs that builds and runs as a dev executable, with no C
// library to link and no server to start, written into `folder`.
function sampled(folder: string): Program[] {
  const dir = join(repo(), "tests", "programs");
  let cases: Program[] = [];
  for (const f of listed(dir)) {
    if (!f.endsWith(".fsh")) continue;
    const pieces = read(join(dir, f)).split(/^\/\/ case: .*$/m);
    for (let i: usize = 1; i < pieces.length; i++) {
      // Without the newline the marker leaves, so an edition comment opens the file as it must.
      const src = pieces[i].replace(/^\n/, "");
      if (/\/\/ (error|mode|link):|serve\(|listen\(|std:log/.test(src))
        continue;
      // Run without the environment it names, a case can take a path that leaves state behind, as
      // a cassette recorded by the first build and replayed by the second.
      if (src.includes("// env:")) continue;
      // Tasks racing to a panic report it in whichever order they reach it, so stderr can't match.
      if (/\/\/ panic:|panic\(/.test(src) && src.includes("spawn(")) continue;
      // A task dump shows each task's age, which differs from run to run.
      if (src.includes("SIGQUIT")) continue;
      cases.push({ file: `${f.slice(0, -4)}-${i - 1}`, src });
    }
  }
  made(folder);
  let chosen: Program[] = [];
  for (let i: usize = 0; i < cases.length; i += 10) {
    // Programs nested as deep as fishc takes overflow the stack of one built without optimizing,
    // as these tests are.
    if (cases[i].file.startsWith("nesting-")) continue;
    const file = join(folder, `${cases[i].file}.fsh`);
    write(file, cases[i].src);
    chosen.push({ file, src: cases[i].src });
  }
  return chosen;
}

function irOf(p: Ref<Program>): string {
  try {
    const ir = compile(cachedSession(), p.src, p.file);
    return ir;
  } catch (e) {
    assert(false, `${p.file}: ${failure(e)}`);
    return "";
  }
}

// Each compile in a process starts from the same type state, so a program compiled again after
// others gives the same IR: union order, tags and glue names don't depend on what came before.
test(
  "compiling the same programs again in one process gives identical IR",
  () => {
    const root = scratch("fish-cache-");
    const json = read(join(repo(), "tests", "programs", "json.fsh"));
    const failures = join(root, "json_parse_failures.fsh");
    const after = json.split(/^\/\/ case: json_parse_failures$/m)[1];
    write(failures, after.split(/^\/\/ case: /m)[0]);
    let programs: Program[] = [{ file: failures, src: read(failures) }];
    for (const p of sampled(join(root, "sampled"))) programs.push(p.clone());
    let rounds: string[][] = [];
    for (let round = 0; round < 3; round++)
      rounds.push(programs.map((p) => irOf(p)));
    for (let i: usize = 0; i < programs.length; i++) {
      assert(
        rounds[1][i] === rounds[0][i],
        `${programs[i].file}: the second round's IR differs`,
      );
      assert(
        rounds[2][i] === rounds[0][i],
        `${programs[i].file}: the third round's IR differs`,
      );
    }
    removed(root);
  },
  { timeout: 3_000_000 },
);

// A process that builds many times, as a test runner or a daemon does, gives std's part the same
// text each time a program is built again, so it links the object it cached the first time.
test(
  "a long-lived process reuses std's object when it builds a program again",
  async () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-cache-");
      again(r, join(r, "long-lived"), r, []);
      removed(r);
      return;
    }
    const cache = join(root, "long-lived");
    const file = join(root, "long-lived.fsh");
    write(file, httpProgram());
    const others = sampled(join(root, "sampled")).slice(0, 5);
    try {
      const _first = await buildAsync(
        cachedSession(),
        file,
        join(root, "long-lived-1"),
      );
      const first = stdObjects(cache);
      for (const p of others) {
        const _ir = compile(cachedSession(), p.src, p.file);
      }
      const _second = await buildAsync(
        cachedSession(),
        file,
        join(root, "long-lived-2"),
      );
      assert(
        stdObjects(cache) === first,
        `std's objects: ${JSON.stringify(first)}, then ${JSON.stringify(stdObjects(cache))}`,
      );
    } catch (e) {
      assert(false, failure(e));
    }
  },
  { timeout: 120_000 },
);

type Outcome = { stdout: string; stderr: string; code: i64 };

// Runs `out` under the leak check. Tasks that panic together write their reports in whatever
// order they finish, so stderr is compared as a set of lines. The two builds have different names,
// so a program printing its own, as parseArgs' usage does, has it read as `<program>`.
function outcome(out: string): Outcome {
  const done = spawnSync("env", ["FISH_LEAKS=1", out]);
  const named = (s: string) =>
    s.replaceAll(out, "<program>").replaceAll(basename(out), "<program>");
  let lines = named(text(done.stderr)).split("\n");
  lines.sort();
  return {
    stdout: named(text(done.stdout)),
    stderr: lines.join("\n"),
    code: done.status ?? -1,
  };
}

// Builds `p` both ways, split and as one module, runs each under the leak check, and gives what
// the two runs differ in, or "" when they behave alike.
async function bothWays(p: Program): Promise<string> {
  const split = `${p.file}.split`;
  const whole = `${p.file}.whole`;
  try {
    const _warnings = await buildAsync(cachedSession(), p.file, split);
    const ir = compile(cachedSession(), p.src, p.file);
    let session = cachedSession();
    let objects: string[] = [];
    for (const u of runtimeUnits([ir], false)) {
      const object = await cachedObjectAsync(session, u.clone());
      objects.push(object);
    }
    const math = await mathObjectsAsync(session);
    for (const m of math) objects.push(m);
    const clang = spawnSync(
      "clang",
      [
        "-x",
        "ir",
        "-",
        "-x",
        "none",
        ...objects,
        "-funwind-tables",
        "-pthread",
        "-o",
        whole,
        "-O0",
        "-lm",
        ...runtimeLinks([ir], hostTarget()),
      ],
      { input: ir },
    );
    if (clang.status !== 0)
      return `${p.file}: clang failed:\n${text(clang.stderr)}`;
  } catch (e) {
    return `${p.file}: ${failure(e)}`;
  }
  const a = outcome(split);
  const b = outcome(whole);
  if (a.stdout === b.stdout && a.stderr === b.stderr && a.code === b.code)
    return "";
  return `${p.file}: split ${JSON.stringify(a)}, one module ${JSON.stringify(b)}`;
}

// The sampled programs are built in parts, each its own test, so they spread across the run's jobs
// instead of one test setting the run's length. Part `part` of `PARTS` takes every `PARTS`-th
// program from its own place, one at a time, since the parts already run side by side.
const PARTS: usize = 16;

async function sampledAlike(part: usize): Promise<void> {
  const root = childRoot();
  if (root === "") {
    const r = scratch("fish-cache-");
    again(r, join(r, "sampled-cache"), r, []);
    removed(r);
    return;
  }
  const programs = sampled(join(root, "sampled"));
  assert(programs.length > 50, `only ${programs.length} sampled programs`);
  let differing: string[] = [];
  for (let i = part; i < programs.length; i += PARTS) {
    const r = await bothWays(programs[i].clone());
    if (r !== "") differing.push(r);
  }
  assert(differing.length === 0, differing.join("\n"));
}

test(
  "split and one-module dev builds of sampled test programs behave alike, part 1 of 16",
  async () => {
    await sampledAlike(0);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 2 of 16",
  async () => {
    await sampledAlike(1);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 3 of 16",
  async () => {
    await sampledAlike(2);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 4 of 16",
  async () => {
    await sampledAlike(3);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 5 of 16",
  async () => {
    await sampledAlike(4);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 6 of 16",
  async () => {
    await sampledAlike(5);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 7 of 16",
  async () => {
    await sampledAlike(6);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 8 of 16",
  async () => {
    await sampledAlike(7);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 9 of 16",
  async () => {
    await sampledAlike(8);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 10 of 16",
  async () => {
    await sampledAlike(9);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 11 of 16",
  async () => {
    await sampledAlike(10);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 12 of 16",
  async () => {
    await sampledAlike(11);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 13 of 16",
  async () => {
    await sampledAlike(12);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 14 of 16",
  async () => {
    await sampledAlike(13);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 15 of 16",
  async () => {
    await sampledAlike(14);
  },
  { timeout: 600_000 },
);

test(
  "split and one-module dev builds of sampled test programs behave alike, part 16 of 16",
  async () => {
    await sampledAlike(15);
  },
  { timeout: 600_000 },
);

test(
  "giving a session the build caches again keeps the ones it has",
  () => {
    let session = buildSession(newSession());
    session.digests.set("a.c:1:1", "digest");
    const again = buildSession(session);
    assert(
      again.digests.get("a.c:1:1") === "digest",
      `the digest: ${again.digests.get("a.c:1:1") ?? "none"}`,
    );
  },
  { timeout: 120_000 },
);

// The key of a check, over the files it read: the same inputs give the same key, and any change to
// what a check reads or how it is made gives another.
function keyed(
  contents: Ref<Map<string, string | undefined>>,
  compiler = "c1",
  entry = "/p/main.fsh",
  editing = false,
  library = false,
): string {
  return checkKey(compiler, entry, editing, library, contents);
}

function twoFiles(lib: string | undefined): Map<string, string | undefined> {
  let contents = new Map<string, string | undefined>();
  contents.set("/p/main.fsh", "function main() {}\n");
  contents.set("/p/lib.fsh", lib);
  return contents;
}

test("a check's key covers its files, its compiler, its entry and the flags that change a check", () => {
  const same =
    keyed(twoFiles("export const n = 1;\n")) ===
    keyed(twoFiles("export const n = 1;\n"));
  assert(same, "the same inputs gave two keys");
  const base = keyed(twoFiles("export const n = 1;\n"));
  assert(
    keyed(twoFiles("export const n = 2;\n")) !== base,
    "an edited file gave the same key",
  );
  assert(
    keyed(twoFiles(undefined)) !== base,
    "a file that is no longer there gave the same key",
  );
  assert(
    keyed(twoFiles("export const n = 1;\n"), "c2") !== base,
    "another compiler gave the same key",
  );
  assert(
    keyed(twoFiles("export const n = 1;\n"), "c1", "/q/main.fsh") !== base,
    "another entry gave the same key",
  );
  assert(
    keyed(twoFiles("export const n = 1;\n"), "c1", "/p/main.fsh", true) !==
      base,
    "checking for an editor gave the same key",
  );
  assert(
    keyed(
      twoFiles("export const n = 1;\n"),
      "c1",
      "/p/main.fsh",
      false,
      true,
    ) !== base,
    "a library check gave the same key",
  );
  let moved = new Map<string, string | undefined>();
  moved.set("/p/lib.fsh", "export const n = 1;\n");
  moved.set("/p/main.fsh", "function main() {}\n");
  assert(
    keyed(moved) === base,
    "the key followed the order the files were put in",
  );
  let swapped = new Map<string, string | undefined>();
  swapped.set("/p/main.fsh", "export const n = 1;\n");
  swapped.set("/p/lib.fsh", "function main() {}\n");
  assert(
    keyed(swapped) !== base,
    "two files with each other's text gave the same key",
  );
  let joined = new Map<string, string | undefined>();
  joined.set("/p/main.fsh", "function main() {}\n/p/lib.fsh");
  joined.set("/p/lib.fsh", "export const n = 1;\n");
  assert(
    keyed(joined) !== base,
    "a path written into a file's text gave the same key",
  );
  assert(
    checkPath(base).endsWith(`${base.slice(0, 16)}.fshcheck`),
    `the path ${checkPath(base)} isn't named by the key`,
  );
});

test("a cached check is read back only when it is this compiler's, this program's and whole", () => {
  const dir = scratch("fish-checkcache-");
  const path = join(dir, "one.fshcheck");
  const key = keyed(twoFiles("export const n = 1;\n"));
  const envelope: Envelope = {
    format: CHECK_FORMAT,
    key,
    instances: 7,
    bodies: 5,
    classes: 2,
    entries: 99,
  };
  assert(writeCheck(path, envelope, "the state"), "the check wasn't written");
  const back = readCheck(path, key);
  assert(back !== undefined, "a check written wasn't read back");
  assert(
    back!.state === "the state",
    `the state read back as '${back!.state}'`,
  );
  assert(
    back!.envelope.instances === 7 && back!.envelope.entries === 99,
    "the counts didn't survive",
  );
  assert(
    readCheck(path, `${key.slice(0, 63)}0`) === undefined,
    "another program's key was taken for this one's",
  );
  assert(
    readCheck(join(dir, "none.fshcheck"), key) === undefined,
    "a missing file wasn't a miss",
  );
  const line = writtenEnvelope(envelope);
  assert(
    readEnvelope(line.slice(0, 12), key) === undefined,
    "a truncated envelope was read",
  );
  assert(
    readEnvelope(
      `${line.replace(`${CHECK_FORMAT} `, `${CHECK_FORMAT + 1} `)}the state`,
      key,
    ) === undefined,
    "another format was read",
  );
  assert(
    readEnvelope(`fshother 1 ${key} 1 1 1 1\nthe state`, key) === undefined,
    "another file's first line was read as an envelope",
  );
  // Nothing is left beside a written check: the temporary name is renamed, never left.
  let left: string[] = [];
  try {
    for (const name of readdirSync(dir))
      if (name !== "one.fshcheck") left.push(name);
  } catch (e) {
    assert(false, `can't read ${dir}: ${e.message}`);
  }
  assert(left.length === 0, `the cache left ${left.join(", ")}`);
  removed(dir);
});

test("a build's output key covers its check and every flag that changes its code", () => {
  const base = outputKey(
    "c",
    "arm64",
    undefined,
    false,
    "unwind",
    false,
    false,
    "none",
  );
  assert(
    outputKey(
      "c",
      "arm64",
      undefined,
      false,
      "unwind",
      false,
      false,
      "none",
    ) === base,
    "the same flags gave two keys",
  );
  assert(
    outputKey(
      "c",
      "x86_64",
      undefined,
      false,
      "unwind",
      false,
      false,
      "none",
    ) !== base,
    "another target gave the same key",
  );
  assert(
    outputKey(
      "c",
      "arm64",
      "address",
      false,
      "unwind",
      false,
      false,
      "none",
    ) !== base,
    "a sanitizer gave the same key",
  );
  assert(
    outputKey("c", "arm64", undefined, true, "unwind", false, false, "none") !==
      base,
    "a release build gave the same key",
  );
  assert(
    outputKey("c", "arm64", undefined, false, "abort", false, false, "none") !==
      base,
    "another panic strategy gave the same key",
  );
  assert(
    outputKey("c", "arm64", undefined, false, "unwind", true, false, "none") !==
      base,
    "a leaks build gave the same key",
  );
  assert(
    outputKey("c", "arm64", undefined, false, "unwind", false, true, "none") !==
      base,
    "a debug build gave the same key",
  );
  assert(
    outputKey(
      "c",
      "arm64",
      undefined,
      false,
      "unwind",
      false,
      false,
      "heap",
    ) !== base,
    "a profiled build gave the same key",
  );
  assert(
    outputKey(
      "c",
      "arm64",
      undefined,
      true,
      "unwind",
      false,
      false,
      "none",
      true,
    ) !==
      outputKey("c", "arm64", undefined, true, "unwind", false, false, "none"),
    "a release build keeping its overflow checks gave the same key",
  );
  assert(
    outputKey(
      "d",
      "arm64",
      undefined,
      false,
      "unwind",
      false,
      false,
      "none",
    ) !== base,
    "another check gave the same key",
  );
});

test(
  "a build's output is read back whole, its shared units stored once, and anything less is a miss",
  () => {
    const root = childRoot();
    if (root === "") {
      const r = scratch("fish-outputs-");
      again(r, join(r, "cache"), r, []);
      removed(r);
      return;
    }
    const std = "define void @std() {\n  ret void\n}\n";
    const units = (own: string): Unit[] => [
      { name: "std", args: ["-x", "ir", "-"], stdin: std, inputs: [] },
      {
        name: "file-main",
        args: ["-x", "ir", "-", "-O0"],
        stdin: own,
        inputs: [],
      },
    ];
    const quiet: CompileError[] = [];
    const one = outputKey(
      "a",
      "t",
      undefined,
      false,
      "unwind",
      false,
      false,
      "false",
    );
    const two = outputKey(
      "b",
      "t",
      undefined,
      false,
      "unwind",
      false,
      false,
      "false",
    );
    assert(
      writeOutput(
        one,
        units("define void @a() {\n  ret void\n}\n"),
        "declare void @std()\n",
        "  call void @fsh_rt_print()",
        "fsh.f\tf<é>\n",
        [new CompileError("W0001", "'x' is never used", 1, 2)],
      ),
      "the first output wasn't written",
    );
    assert(
      writeOutput(
        two,
        units("define void @b() {\n  ret void\n}\n"),
        "declare void @std()\n",
        "  call void @fsh_rt_print()",
        "fsh.f\tf<é>\n",
        quiet,
      ),
      "the second output wasn't written",
    );
    const back = readOutput(one);
    assert(back !== undefined, "an output written wasn't read back");
    const got: Ref<Output> = back!;
    assert(
      got.units.length === 2 &&
        read(got.units[0]!.kept!) === std &&
        read(got.units[1]!.kept!).includes("@a()"),
      "the units didn't survive",
    );
    assert(
      got.units[1]!.args.join(" ") === "-x ir - -O0",
      `the args read back as ${got.units[1]!.args.join(" ")}`,
    );
    assert(
      got.program === "declare void @std()\n" &&
        got.marks === "  call void @fsh_rt_print()" &&
        got.names === "fsh.f\tf<é>\n",
      "the program part, marks or names didn't survive",
    );
    assert(
      got.warnings.length === 1 &&
        got.warnings[0]!.message === "'x' is never used",
      "the warnings didn't survive",
    );
    assert(
      listed(join(root, "cache", "outputs", "units")).length === 3,
      `std's unit wasn't stored once: ${listed(join(root, "cache", "outputs", "units")).join(", ")}`,
    );
    assert(
      readOutput(
        outputKey("c", "t", undefined, false, "unwind", false, false, "false"),
      ) === undefined,
      "a key never written was read",
    );
    const path = outputPath(one);
    const whole = read(path);
    write(path, whole.slice(0, (whole.length - 3) as i64));
    assert(readOutput(one) === undefined, "a truncated entry was read");
    write(path, whole.replace(one, two));
    assert(readOutput(one) === undefined, "an entry for another key was read");
    write(path, whole);
    assert(readOutput(one) !== undefined, "the entry put back wasn't read");
    for (const name of listed(join(root, "cache", "outputs", "units")))
      removed(join(root, "cache", "outputs", "units", name));
    assert(
      readOutput(one) === undefined,
      "an entry whose units are gone was read",
    );
  },
  { timeout: 120_000 },
);

test("a check's warnings raised by key keep their key and arguments, a note's too, with made-up names put back", () => {
  let w = catalogued(
    "W0006",
    "warnings.deprecatedNote",
    ["old-fsh2", "use new"],
    10,
    13,
  );
  w.notes.push(noted("warnings.deprecatedHere", ["old-fsh2"], 1, 4));
  const back = readWarnings(writtenWarnings([w]));
  assert(
    back !== undefined && back!.length === 1,
    "the warning wasn't read back",
  );
  const got: Ref<CompileError> = back![0]!;
  same(
    `${got.key} ${got.args.join(",")}`,
    "warnings.deprecatedNote old,use new",
    "the warning's key and arguments",
  );
  same(got.message, "'old' is deprecated: use new", "the warning's message");
  assert(
    got.notes.length === 1 && got.notes[0]!.key !== undefined,
    "the note's key wasn't kept",
  );
  same(
    `${got.notes[0]!.key!} ${got.notes[0]!.args!.join(",")}`,
    "warnings.deprecatedHere old",
    "the note's key and arguments",
  );
  const plain = readWarnings(
    writtenWarnings([new CompileError("W0001", "text", 0, 1)]),
  );
  assert(
    plain !== undefined &&
      plain![0]!.key === "" &&
      plain![0]!.args.length === 0,
    "a warning raised as text gained a key",
  );
});

test("a check's warnings are kept as they read, notes and made-up names included, and a cut list is a miss", () => {
  let plain = new CompileError("W0001", "'x' is never used", 10, 11);
  let noted = new CompileError(
    "W0002",
    "'helper-fsh2' is never called",
    40,
    46,
    { message: "'test-fsh1' is declared here", start: 3, end: 7 },
  );
  let madeUp = new Map<string, string>();
  madeUp.set("test", 'test "adds"');
  noted.names = { local: new Set<string>(), madeUp: new Map([...madeUp]) };
  const text = writtenWarnings([plain.clone(), noted]);
  const back = readWarnings(text);
  assert(back !== undefined, "warnings written weren't read back");
  const got: Ref<CompileError[]> = back!;
  assert(got.length === 2, `${got.length} warnings read back`);
  assert(
    got[0]!.code === "W0001" &&
      got[0]!.message === "'x' is never used" &&
      got[0]!.start === 10 &&
      got[0]!.end === 11 &&
      got[0]!.notes.length === 0,
    "the plain warning didn't survive",
  );
  assert(
    got[1]!.message === "'helper' is never called",
    `the second message read back as ${got[1]!.message}`,
  );
  const note = shown("'test-fsh1' is declared here", {
    local: new Set<string>(),
    madeUp,
  });
  assert(
    note !== "'test-fsh1' is declared here",
    `the made-up name wasn't put back: ${note}`,
  );
  assert(
    got[1]!.notes.length === 1 &&
      got[1]!.notes[0]!.message === note &&
      got[1]!.notes[0]!.start === 3 &&
      got[1]!.notes[0]!.end === 7,
    `the note read back as ${got[1]!.notes.length > 0 ? got[1]!.notes[0]!.message : "none"}`,
  );
  let twice = new CompileError("W0002", "'b' is never called", 20, 21, {
    message: "first",
    start: 1,
    end: 2,
  });
  twice.notes.push({ message: "second", start: 5, end: 6 });
  const both = readWarnings(writtenWarnings([twice, plain]));
  assert(
    both !== undefined &&
      both!.length === 2 &&
      both![0]!.notes.map((n) => n.message).join(",") === "first,second" &&
      both![1]!.notes.length === 0,
    "a warning's two notes weren't read back in order",
  );
  const none: CompileError[] = [];
  const empty = readWarnings(writtenWarnings(none));
  assert(
    empty !== undefined && empty!.length === 0,
    "no warnings didn't read back as none",
  );
  assert(
    readWarnings(text.slice(0, (text.length - 2) as i64)) === undefined,
    "a cut list was read",
  );
  assert(
    readWarnings(`${text}1\nx`) === undefined,
    "a list with more after it was read",
  );
});

// `fishc cache` with the cache at `cache`: its exit code and output.
function cacheCommand(
  cache: string,
  args: string[],
): { status: i64; out: string; err: string } {
  const run = spawnSync("env", [
    `FISH_CACHE_DIR=${cache}`,
    fishcPath(),
    "cache",
    ...args,
  ]);
  return {
    status: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

test(
  "fishc cache shows the objects' count and size, and clean removes them",
  () => {
    const root = scratch("fish-cache-");
    const program = hello(root);
    const cache = join(root, "cache");
    const out = join(root, "hello");
    same(
      cacheCommand(cache, []).out,
      `${join(cache, "objects")}: 0 objects, 0 B\n`,
      "an empty cache",
    );
    fishc(cache, ["build", program, "-o", out]);
    const objects = listed(join(cache, "objects")).filter((f) =>
      f.endsWith(".o"),
    ).length;
    assert(objects > 0, "the build left no objects");
    const shown = cacheCommand(cache, []);
    assert(
      shown.out.startsWith(`${join(cache, "objects")}: ${objects} objects, `),
      `fishc cache: ${shown.out}${shown.err}`,
    );
    const cleaned = cacheCommand(cache, ["clean"]);
    assert(
      cleaned.status === 0 &&
        cleaned.out.startsWith(`removed ${objects} objects, `),
      `fishc cache clean: ${cleaned.out}${cleaned.err}`,
    );
    same(
      cacheCommand(cache, []).out,
      `${join(cache, "objects")}: 0 objects, 0 B\n`,
      "the cache after a clean",
    );
    fishc(cache, ["build", program, "-o", out]);
    same(ranOut(out), "hello\n", "the program built after a clean");
    removed(root);
  },
  { timeout: 120_000 },
);

test("fishc cache clean refuses while a build or another clean is running, and not for one that ended", () => {
  const root = scratch("fish-cache-");
  const cache = join(root, "cache");
  made(join(cache, "objects"));
  write(join(cache, "objects", "runtime-0.o"), "object");
  made(join(cache, "builds"));
  write(join(cache, "builds", `${process.pid}`), "");
  const busy = cacheCommand(cache, ["clean"]);
  assert(
    busy.status === 2 &&
      busy.err.includes(`using the cache (process ${process.pid})`),
    `a clean beside a build: ${busy.out}${busy.err}`,
  );
  same(
    JSON.stringify(listed(join(cache, "objects"))),
    `["runtime-0.o"]`,
    "the objects a refused clean leaves",
  );
  same(
    JSON.stringify(listed(cache)),
    `["builds","objects"]`,
    "the marks a refused clean leaves",
  );
  removed(join(cache, "builds", `${process.pid}`));
  write(join(cache, "cleaning"), `${process.pid}\n`);
  const twice = cacheCommand(cache, ["clean"]);
  assert(
    twice.status === 2 &&
      twice.err.includes(
        `another fishc cache clean is running (process ${process.pid})`,
      ),
    `a clean beside a clean: ${twice.out}${twice.err}`,
  );
  removed(join(cache, "cleaning"));
  // Out of any system's pid range, so no process has it.
  write(join(cache, "builds", "999999999"), "");
  write(join(cache, "cleaning"), "999999999\n");
  const ended = cacheCommand(cache, ["clean"]);
  same(
    ended.out,
    "removed 1 objects, 6 B\n",
    "a clean after a build and a clean that ended",
  );
  same(
    JSON.stringify(listed(cache)),
    `["builds"]`,
    "the cache after the clean",
  );
  same(
    JSON.stringify(listed(join(cache, "builds"))),
    "[]",
    "the marks after the clean",
  );
  removed(root);
});

test("sizes read in powers of 1024", () => {
  same(sizeText(0), "0 B", "nothing");
  same(sizeText(1023), "1023 B", "under a KiB");
  same(sizeText(1536), "1.5 KiB", "a KiB and a half");
  same(sizeText(3 * 1024 * 1024 * 1024), "3.0 GiB", "3 GiB");
});

test("a module's marks name each runtime function once and choose the units the module does", () => {
  const drops = "  call void @fsh_rt_str_release(ptr %a)\n".repeat(1000);
  const ir = [
    "; fsh.c int twice(int n) { return n * 2; }",
    'declare void @fsh_rt_zlib_deflate(ptr)\n@s = constant [12 x i8] c"fsh_rt_sqlite_x"',
    `define void @"fsh.a"() {\n${drops}  ret void\n}`,
    'define void @"fsh.b"() {\n  %r = invoke i64 @"fsh_uni_lower"(i64 1)\n  call void @fsh_rt_zlib_deflate(ptr %r)\n  call void @fsh_rt_zlib_deflate(ptr %r)\n  ret void\n}',
  ];
  const marks = runtimeMarks(ir);
  assert(
    marks.split("\n").filter((l) => l.includes("str_release")).length === 1,
    `the marks hold each call:\n${marks}`,
  );
  try {
    const named = (given: Ref<string[]>) =>
      runtimeUnits(given, false)
        .map((u) => u.name)
        .join(" ");
    const whole = named(ir);
    assert(
      whole.includes("zlib") &&
        whole.includes("unicode") &&
        whole.includes("cshim") &&
        !whole.includes("sqlite"),
      `the module chose ${whole}`,
    );
    assert(
      named([marks]) === whole,
      `the marks chose ${named([marks])}, the module ${whole}`,
    );
    const target = hostTarget();
    assert(
      runtimeLinks([marks], target).join(" ") ===
        runtimeLinks(ir, target).join(" "),
      "the marks link other libraries",
    );
  } catch (e) {
    assert(false, failure(e));
  }
});

test("a line naming several runtime functions is one mark, and the marks choose the same units", () => {
  const source =
    '@c = constant [52 x i8] c"fsh_rt_sqlite_x(); fsh_rt_tls_y(); fsh_rt_sqlite_z()"';
  const ir = [
    "declare void @fsh_rt_zlib_deflate(ptr)",
    `${source}\ndefine void @"fsh.a"() {\n  call void @fsh_rt_zlib_deflate(ptr null)\n  ret void\n}`,
  ];
  const marks = runtimeMarks(ir);
  same(
    marks,
    `declare void @fsh_rt_zlib_deflate(ptr)\n${source}\n  call void @fsh_rt_zlib_deflate(ptr null)`,
    "the marks",
  );
  try {
    const named = (given: Ref<string[]>) =>
      runtimeUnits(given, false)
        .map((u) => u.name)
        .join(" ");
    same(named([marks]), named(ir), "the units chosen");
    const target = hostTarget();
    same(
      runtimeLinks([marks], target).join(" "),
      runtimeLinks(ir, target).join(" "),
      "the libraries linked",
    );
  } catch (e) {
    assert(false, failure(e));
  }
});

test(
  "fishc check uses the on-disk check cache, invalidates on edit, and respects --no-check-cache and FISH_NO_CHECK_CACHE",
  () => {
    const dir = scratch("fish-check-cache-cli-");
    const cache = join(dir, "cache");
    const file = join(dir, "app.fsh");
    try {
      writeFileSync(file, 'function main() {\n  console.log("v1");\n}\n');
    } catch (e) {
      assert(false, e.message);
    }
    const fishc = fishcPath();
    const run = (extraEnv: string[], extraArgs: string[]): { status: i64; stderr: string } => {
      const r = spawnSync(
        "env",
        [
          `FISH_CACHE_DIR=${cache}`,
          ...extraEnv,
          fishc,
          "check",
          "--timings",
          ...extraArgs,
          file,
        ],
      );
      return { status: r.status ?? -1, stderr: text(r.stderr) };
    };
    const first = run([], []);
    assert(first.status === 0, `first check failed: ${first.stderr}`);
    assert(!first.stderr.includes("cache hit"), `first check should miss:\n${first.stderr}`);

    const second = run([], []);
    assert(second.status === 0, `second check failed: ${second.stderr}`);
    assert(second.stderr.includes("cache hit"), `second check should hit:\n${second.stderr}`);

    try {
      writeFileSync(file, 'function main() {\n  console.log("v2");\n}\n');
    } catch (e) {
      assert(false, e.message);
    }
    const edited = run([], []);
    assert(edited.status === 0, `edited check failed: ${edited.stderr}`);
    assert(!edited.stderr.includes("cache hit"), `edited check should miss:\n${edited.stderr}`);

    const afterEdit = run([], []);
    assert(afterEdit.status === 0, `after-edit check failed: ${afterEdit.stderr}`);
    assert(afterEdit.stderr.includes("cache hit"), `after-edit check should hit:\n${afterEdit.stderr}`);

    const noFlag = run([], ["--no-check-cache"]);
    assert(noFlag.status === 0, `--no-check-cache failed: ${noFlag.stderr}`);
    assert(!noFlag.stderr.includes("cache hit"), `--no-check-cache should miss:\n${noFlag.stderr}`);

    const noEnv = run(["FISH_NO_CHECK_CACHE=1"], []);
    assert(noEnv.status === 0, `FISH_NO_CHECK_CACHE failed: ${noEnv.stderr}`);
    assert(!noEnv.stderr.includes("cache hit"), `FISH_NO_CHECK_CACHE should miss:\n${noEnv.stderr}`);

    removed(dir);
  },
  { timeout: 120_000 },
);
