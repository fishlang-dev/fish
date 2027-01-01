// Unit tests for the foreign-code lint (`scripts/foreign_lint_lib.fsh` and `scripts/foreign_lint.fsh`),
// verifying classification, `declare function` extraction, allowlist parsing/formatting,
// violation detection (new foreign files, new `declare function`, stale allowlist entries),
// `--update` shrinking, and a clean live repository check.
import { spawnSync } from "std:child_process";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join, resolve } from "std:path";
import {
  evaluateForeignLint,
  extractDeclareFunctions,
  formatAllowlist,
  formatDeclareKey,
  formatLintReport,
  isForeignSourcePath,
  isScannedFishPath,
  lintPassed,
  parseAllowlist,
  parseForeignLintArgs,
} from "../../scripts/foreign_lint_lib.fsh";

const REPO_ROOT = resolve(import.meta.dir, "..", "..");
const LINT_SCRIPT = join(REPO_ROOT, "scripts", "foreign_lint.fsh");

function fishcBin(): string {
  return process.env.FISHC ?? "fishc";
}

function runForeignLint(args: Ref<string[]>): {
  status: i64;
  stdout: string;
  stderr: string;
} {
  let cmdArgs: string[] = ["run", LINT_SCRIPT, "--"];
  for (let i: usize = 0; i < args.length; i++) {
    cmdArgs.push(args[i]!);
  }
  const res = spawnSync(fishcBin(), cmdArgs, { cwd: REPO_ROOT });
  return {
    status: res.status ?? -1,
    stdout: new TextDecoder().decode(res.stdout),
    stderr: new TextDecoder().decode(res.stderr),
  };
}

test("classifies foreign source paths and scanned Fish paths", () => {
  assert(
    isForeignSourcePath("src/runtime/prelude.c"),
    "src/runtime .c is foreign",
  );
  assert(
    isForeignSourcePath("src/runtime/math.cpp"),
    "src/runtime .cpp is foreign",
  );
  assert(
    isForeignSourcePath("src/runtime/fish_rt_abi.h"),
    "src/runtime .h is foreign",
  );
  assert(
    isForeignSourcePath("src/runtime/extra.cc"),
    "src/runtime .cc is foreign",
  );
  assert(
    isForeignSourcePath("src/runtime/helper.rs"),
    "src/runtime .rs is foreign",
  );
  assert(isForeignSourcePath("vendor/zlib/deflate.c"), "vendor/ .c is foreign");
  assert(isForeignSourcePath("vendor/crate/lib.rs"), "vendor/ .rs is foreign");
  assert(
    !isForeignSourcePath("tests/fixtures/helper.c"),
    "tests/ .c is not scanned",
  );
  assert(
    !isForeignSourcePath("examples/demo.rs"),
    "examples/ .rs is not scanned",
  );
  assert(!isForeignSourcePath("src/main.fsh"), "src/ .fsh is not foreign");

  assert(isScannedFishPath("src/main.fsh"), "src/ .fsh is scanned");
  assert(
    isScannedFishPath("src/std/rt_bindings.fsh"),
    "src/std/ .fsh is scanned",
  );
  assert(!isScannedFishPath("src/std/builtins.d.ts"), ".d.ts is not scanned");
  assert(
    !isScannedFishPath("tests/unit/ffi.fsh"),
    "tests/ .fsh is not scanned",
  );
});

test("extractDeclareFunctions finds real declarations and ignores comments and strings", () => {
  const sample = [
    "// declare function commented_out(): void;",
    "/* block comment declare function also_ignored(x: i64): void; */",
    'const s = "declare function in_double_string(): void;";',
    "const t = 'declare function in_single_string(): void;';",
    "const tmpl = `declare function in_template_${1 + 2}(): void;`;",
    "const obj = { declare: 1 };",
    "declare function fsh_rt_alpha(x: i64): i64;",
    "export declare function fsh_rt_beta(): void;",
    "@weak declare function fsh_rt_gamma(p: Ptr<u8>): i32;",
    "export declare function fsh_rt_alpha(x: i64): i64;",
  ].join("\n");

  const fns = extractDeclareFunctions(sample);
  assert(fns.length === 3, `expected 3 unique functions, got ${fns.length}`);
  assert(fns[0]! === "fsh_rt_alpha", "first sorted fn is fsh_rt_alpha");
  assert(fns[1]! === "fsh_rt_beta", "second sorted fn is fsh_rt_beta");
  assert(fns[2]! === "fsh_rt_gamma", "third sorted fn is fsh_rt_gamma");
});

test("parseAllowlist and formatAllowlist round-trip and reject malformed input", () => {
  const formatted = formatAllowlist(
    ["vendor/a/foo.c", "src/runtime/bar.h"],
    [
      formatDeclareKey("src/std/b.fsh", "fsh_rt_two"),
      formatDeclareKey("src/a.fsh", "fsh_rt_one"),
    ],
  );
  const parsed = parseAllowlist(formatted);
  assert(parsed.ok, "formatted allowlist should parse");
  if (parsed.ok === false) return;
  assert(parsed.allowlist.files.length === 2, "2 files parsed");
  assert(
    parsed.allowlist.files[0]! === "src/runtime/bar.h",
    "files sorted lexicographically",
  );
  assert(parsed.allowlist.declares.length === 2, "2 declares parsed");
  assert(
    parsed.allowlist.declares[0]! === "src/a.fsh fsh_rt_one",
    "declares sorted lexicographically",
  );

  const badDirective = parseAllowlist("unknown src/foo.c\n");
  assert(!badDirective.ok, "rejects unrecognized directive");

  const dupFile = parseAllowlist("file src/a.c\nfile src/a.c\n");
  assert(!dupFile.ok, "rejects duplicate file entry");

  const badDeclare = parseAllowlist("declare src/a.fsh\n");
  assert(!badDeclare.ok, "rejects declare without function name");
});

test("parseForeignLintArgs handles flags and rejects invalid combinations", () => {
  const def = parseForeignLintArgs([]);
  assert(def.ok, "default args ok");
  if (def.ok === true) {
    assert(!def.options.update, "default is check mode");
  }

  const upd = parseForeignLintArgs(["--update", "--root", "/tmp/x"]);
  assert(upd.ok, "--update with --root ok");
  if (upd.ok === true) {
    assert(upd.options.update, "update flag set");
    assert(upd.options.root === "/tmp/x", "root captured");
  }

  const conflict = parseForeignLintArgs(["--check", "--update"]);
  assert(!conflict.ok, "rejects --check and --update together");

  const unknown = parseForeignLintArgs(["--bogus"]);
  assert(!unknown.ok, "rejects unknown flag");
});

test("evaluateForeignLint detects unexpected and stale entries", () => {
  const clean = evaluateForeignLint(
    ["src/runtime/a.c"],
    ["src/std/a.fsh fn_a"],
    ["src/runtime/a.c"],
    ["src/std/a.fsh fn_a"],
  );
  assert(lintPassed(clean), "matching sets pass");
  assert(formatLintReport(clean).includes("ok"), "clean report says ok");

  const dirty = evaluateForeignLint(
    ["src/runtime/a.c", "src/runtime/new.rs"],
    ["src/std/a.fsh fn_a", "src/std/a.fsh fn_new"],
    ["src/runtime/a.c", "src/runtime/deleted.c"],
    ["src/std/a.fsh fn_a", "src/std/a.fsh fn_removed"],
  );
  assert(!lintPassed(dirty), "mismatched sets fail");
  assert(dirty.unexpectedFiles.length === 1, "1 unexpected file");
  assert(dirty.unexpectedFiles[0]! === "src/runtime/new.rs", "unexpected file");
  assert(dirty.staleFiles.length === 1, "1 stale file");
  assert(dirty.staleFiles[0]! === "src/runtime/deleted.c", "stale file");
  assert(dirty.unexpectedDeclares.length === 1, "1 unexpected declare");
  assert(dirty.staleDeclares.length === 1, "1 stale declare");
  const report = formatLintReport(dirty);
  assert(report.includes("src/runtime/new.rs"), "report lists unexpected file");
  assert(report.includes("src/runtime/deleted.c"), "report lists stale file");
});

test("CLI passes cleanly against the real repository", () => {
  const res = runForeignLint(["--check"]);
  assert(
    res.status === 0,
    `expected exit 0 on real repo, got ${res.status}:\n${res.stderr}\n${res.stdout}`,
  );
  assert(
    res.stdout.includes("foreign-lint: ok"),
    `expected ok summary, got: ${res.stdout}`,
  );
});

test("CLI rejects new .c and .rs files, new declare functions, and stale allowlist entries in temp workspace", () => {
  let tempDir = "";
  try {
    tempDir = mkdtempSync(join(tmpdir(), "fish-foreign-lint-"));
    mkdirSync(join(tempDir, "src", "runtime"), { recursive: true });
    mkdirSync(join(tempDir, "src", "std"), { recursive: true });
    mkdirSync(join(tempDir, "vendor", "lib"), { recursive: true });
    mkdirSync(join(tempDir, "scripts"), { recursive: true });

    const existingC = join(tempDir, "src", "runtime", "keep.c");
    const existingFsh = join(tempDir, "src", "std", "bindings.fsh");
    const allowlistPath = join(tempDir, "scripts", "foreign_allowlist.txt");

    writeFileSync(existingC, "int keep(void) { return 0; }\n");
    writeFileSync(existingFsh, "export declare function fsh_rt_keep(): i64;\n");

    // Seed allowlist via --update
    const init = runForeignLint(["--root", tempDir, "--update"]);
    assert(init.status === 0, `initial --update failed: ${init.stderr}`);

    // Clean check passes
    const clean = runForeignLint(["--root", tempDir, "--check"]);
    assert(clean.status === 0, `clean --check failed: ${clean.stderr}`);

    // 1. Rejects newly added .c file
    const addedC = join(tempDir, "src", "runtime", "rogue.c");
    writeFileSync(addedC, "int rogue(void) { return 1; }\n");
    const failC = runForeignLint(["--root", tempDir, "--check"]);
    assert(failC.status !== 0, "must fail when new .c file is added");
    assert(
      failC.stderr.includes("src/runtime/rogue.c"),
      `stderr should name rogue.c: ${failC.stderr}`,
    );
    rmSync(addedC, { force: true });

    // 2. Rejects newly added .rs file under vendor/
    const addedRs = join(tempDir, "vendor", "lib", "rogue.rs");
    writeFileSync(addedRs, "pub fn rogue() -> i32 { 1 }\n");
    const failRs = runForeignLint(["--root", tempDir, "--check"]);
    assert(failRs.status !== 0, "must fail when new .rs file is added");
    assert(
      failRs.stderr.includes("vendor/lib/rogue.rs"),
      `stderr should name rogue.rs: ${failRs.stderr}`,
    );
    rmSync(addedRs, { force: true });

    // 3. Rejects newly added `declare function` in a .fsh file
    writeFileSync(
      existingFsh,
      "export declare function fsh_rt_keep(): i64;\ndeclare function fsh_rt_added(): void;\n",
    );
    const failDecl = runForeignLint(["--root", tempDir, "--check"]);
    assert(
      failDecl.status !== 0,
      "must fail when new declare function is added",
    );
    assert(
      failDecl.stderr.includes("src/std/bindings.fsh fsh_rt_added"),
      `stderr should name added declare function: ${failDecl.stderr}`,
    );
    writeFileSync(existingFsh, "export declare function fsh_rt_keep(): i64;\n");

    // 4. Rejects stale allowlist entry when a foreign file or declare is removed
    rmSync(existingC, { force: true });
    writeFileSync(existingFsh, "// all runtime bindings moved to Fish\n");
    const failStale = runForeignLint(["--root", tempDir, "--check"]);
    assert(
      failStale.status !== 0,
      "must fail when allowlist has stale entries",
    );
    assert(
      failStale.stderr.includes("src/runtime/keep.c"),
      `stderr should name stale file keep.c: ${failStale.stderr}`,
    );
    assert(
      failStale.stderr.includes("src/std/bindings.fsh fsh_rt_keep"),
      `stderr should name stale declare fsh_rt_keep: ${failStale.stderr}`,
    );

    // 5. --update shrinks the allowlist and --check passes again
    const shrunk = runForeignLint(["--root", tempDir, "--update"]);
    assert(shrunk.status === 0, `shrinking --update failed: ${shrunk.stderr}`);
    const afterText = readFileSync(allowlistPath, "utf8");
    assert(
      !afterText.includes("keep.c") && !afterText.includes("fsh_rt_keep"),
      "shrunk allowlist should no longer contain removed entries",
    );
    const finalCheck = runForeignLint(["--root", tempDir, "--check"]);
    assert(
      finalCheck.status === 0,
      `--check after shrink should pass: ${finalCheck.stderr}`,
    );
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  } finally {
    if (tempDir !== "") {
      try {
        rmSync(tempDir, { recursive: true, force: true });
      } catch (_e) {
        // best-effort cleanup
      }
    }
  }
});
