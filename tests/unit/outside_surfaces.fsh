// Unit tests for the outside-surfaces inventory, classification, host-adapter line
// ceilings, CLI argument parsing, reporting, and live repository scan.
import { spawnSync } from "std:child_process";
import { readFileSync } from "std:fs";
import { join, resolve } from "std:path";
import {
  auditFiles,
  auditPassed,
  classifyPath,
  countFileLines,
  defaultGeneratorChecks,
  evaluateEntry,
  formatJsonReport,
  formatTextReport,
  parseOutsideSurfacesArgs,
  resolveFishcPath,
  splitNulPaths,
  type GeneratorCheckResult,
  type PathWithLines,
} from "../../scripts/outside_surfaces_lib.fsh";

const REPO_ROOT = resolve(import.meta.dir, "..", "..");

test("classifyPath categorizes generated, bootstrap, host-adapter, reference, ignored, and unexpected paths", () => {
  const genFormula = classifyPath("Formula/fishc.rb");
  assert(genFormula.category === "generated", "Formula/fishc.rb is generated");
  assert(
    genFormula.detail === "scripts/formula.fsh",
    "Formula/fishc.rb generator is scripts/formula.fsh",
  );

  const genGrammar = classifyPath("editors/tree-sitter-fsh/grammar.js");
  assert(genGrammar.category === "generated", "grammar.js is generated");
  assert(
    genGrammar.detail === "scripts/grammargen.fsh",
    "grammar.js generator is scripts/grammargen.fsh",
  );

  const genLldb = classifyPath("src/runtime/fish_lldb.py");
  assert(genLldb.category === "generated", "fish_lldb.py is generated");
  assert(
    genLldb.detail === "scripts/lldbgen.fsh",
    "fish_lldb.py generator is scripts/lldbgen.fsh",
  );

  const genBun = classifyPath("bun/dist/core.js");
  assert(genBun.category === "generated", "bun/dist/core.js is generated");
  assert(
    genBun.detail === "scripts/surfaces.fsh",
    "bun/dist/core.js generator is scripts/surfaces.fsh",
  );

  const genAction = classifyPath("setup-fish/dist/core.js");
  assert(
    genAction.category === "generated",
    "setup-fish/dist/core.js is generated",
  );
  assert(
    genAction.detail === "scripts/actions.fsh",
    "setup-fish/dist/core.js generator is scripts/actions.fsh",
  );

  const bootInstall = classifyPath("install.sh");
  assert(bootInstall.category === "bootstrap", "install.sh is bootstrap");

  const bootStage0 = classifyPath("scripts/bootstrap.sh");
  assert(
    bootStage0.category === "bootstrap",
    "scripts/bootstrap.sh is bootstrap",
  );

  const hostBun = classifyPath("bun/index.ts");
  assert(hostBun.category === "host-adapter", "bun/index.ts is host-adapter");
  assert(hostBun.maxLines > 0, "bun/index.ts has a line ceiling");

  const hostVscode = classifyPath("editors/vscode/extension.js");
  assert(
    hostVscode.category === "host-adapter",
    "editors/vscode/extension.js is host-adapter",
  );

  const refDts = classifyPath("src/std/builtins.d.ts");
  assert(refDts.category === "reference", "src/std/builtins.d.ts is reference");

  assert(
    classifyPath("tests/fixtures/helper.js").category === "ignored",
    "tests/ files are ignored",
  );
  assert(
    classifyPath("vendor/lib/tool.py").category === "ignored",
    "vendor/ files are ignored",
  );
  assert(
    classifyPath("benchmarks/run.sh").category === "ignored",
    "benchmarks/ files are ignored",
  );
  assert(
    classifyPath("docs/snippet.ts").category === "ignored",
    "docs/ files are ignored",
  );
  assert(
    classifyPath("examples/demo.js").category === "ignored",
    "examples/ files are ignored",
  );
  assert(
    classifyPath("src/runtime/prelude.c").category === "ignored",
    "src/runtime C files are ignored",
  );
  assert(
    classifyPath("src/runtime/prelude.h").category === "ignored",
    "src/runtime H files are ignored",
  );
  assert(
    classifyPath("src/main.fsh").category === "ignored",
    "Fish files are ignored",
  );

  assert(
    classifyPath("scripts/stray.sh").category === "unexpected",
    "stray .sh is unexpected",
  );
  assert(
    classifyPath("scripts/stray.py").category === "unexpected",
    "stray .py is unexpected",
  );
  assert(
    classifyPath("editors/stray.js").category === "unexpected",
    "stray .js is unexpected",
  );
  assert(
    classifyPath("bun/stray.ts").category === "unexpected",
    "stray .ts is unexpected",
  );
  assert(
    classifyPath("Formula/stray.rb").category === "unexpected",
    "stray .rb is unexpected",
  );
  assert(
    classifyPath("scripts/stray.SH").category === "unexpected",
    "uppercase .SH is unexpected",
  );
  assert(
    classifyPath("editors/stray.JS").category === "unexpected",
    "uppercase .JS is unexpected",
  );
  assert(
    classifyPath("scripts/stray.Py").category === "unexpected",
    "mixed-case .Py is unexpected",
  );
  assert(
    classifyPath("bun/stray.TS").category === "unexpected",
    "uppercase .TS is unexpected",
  );
  assert(
    classifyPath("Formula/stray.RB").category === "unexpected",
    "uppercase .RB is unexpected",
  );
  assert(
    classifyPath("tests_foo/evil.js").category === "unexpected",
    "prefix-confused tests_foo/evil.js is unexpected",
  );
  assert(
    classifyPath("vendor2/tool.py").category === "unexpected",
    "prefix-confused vendor2/tool.py is unexpected",
  );
  assert(
    classifyPath("docs-extra/app.ts").category === "unexpected",
    "prefix-confused docs-extra/app.ts is unexpected",
  );
});

test("countFileLines and host-adapter line-count ceiling enforcement", () => {
  assert(countFileLines("") === 0, "empty content has 0 lines");
  assert(countFileLines("a") === 1, "single line without newline");
  assert(countFileLines("a\n") === 1, "single line with trailing newline");
  assert(countFileLines("a\nb\n") === 2, "two lines with trailing newline");
  assert(countFileLines("a\nb") === 2, "two lines without trailing newline");

  const within = evaluateEntry("bun/preload.ts", 5);
  assert(within.category === "host-adapter", "bun/preload.ts is host-adapter");
  assert(!within.ceilingExceeded, "5 lines is within bun/preload.ts ceiling");

  const exceeded = evaluateEntry("bun/preload.ts", 200);
  assert(exceeded.ceilingExceeded, "200 lines exceeds bun/preload.ts ceiling");

  const items: PathWithLines[] = [
    { path: "bun/preload.ts", lines: 200 },
    { path: "scripts/stray.py", lines: 10 },
  ];
  const summary = auditFiles(items);
  assert(summary.overCeiling.length === 1, "one over-ceiling host adapter");
  assert(summary.unexpected.length === 1, "one unexpected stray file");
  const noGens: GeneratorCheckResult[] = [];
  assert(!auditPassed(summary, noGens), "audit fails on violations");

  const text = formatTextReport(summary, noGens);
  assert(
    text.includes("FAIL unexpected: scripts/stray.py"),
    "text names stray",
  );
  assert(text.includes("FAIL ceiling: bun/preload.ts"), "text names ceiling");

  const json = formatJsonReport(summary, noGens);
  assert(json.includes('"ok":false'), "json reports ok:false");
  assert(json.includes('"scripts/stray.py"'), "json lists stray path");
});

test("parseOutsideSurfacesArgs parses flags and rejects unknown arguments", () => {
  const empty: string[] = [];
  let def = { checkGenerators: false, json: false, fishc: "" };
  try {
    def = parseOutsideSurfacesArgs(empty, "build/fishc");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
  assert(!def.checkGenerators, "checkGenerators defaults to false");
  assert(!def.json, "json defaults to false");
  assert(def.fishc === "build/fishc", "uses default fishc path");

  const fullArgs: string[] = [
    "--check-generators",
    "--json",
    "--fishc",
    "/tmp/fishc",
  ];
  let full = { checkGenerators: false, json: false, fishc: "" };
  try {
    full = parseOutsideSurfacesArgs(fullArgs, "fishc");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
  assert(full.checkGenerators, "parses --check-generators");
  assert(full.json, "parses --json");
  assert(full.fishc === "/tmp/fishc", "parses --fishc");

  let rejectedUnknown = false;
  try {
    const bad: string[] = ["--bogus"];
    parseOutsideSurfacesArgs(bad, "fishc");
  } catch (_) {
    rejectedUnknown = true;
  }
  assert(rejectedUnknown, "rejects unknown flags");

  let rejectedMissingVal = false;
  try {
    const bad: string[] = ["--fishc"];
    parseOutsideSurfacesArgs(bad, "fishc");
  } catch (_) {
    rejectedMissingVal = true;
  }
  assert(rejectedMissingVal, "rejects --fishc without value");

  let rejectedEquals = false;
  try {
    const bad: string[] = ["--fishc=/tmp/fishc"];
    parseOutsideSurfacesArgs(bad, "fishc");
  } catch (_) {
    rejectedEquals = true;
  }
  assert(rejectedEquals, "rejects --fishc= form");

  let rejectedEmpty = false;
  try {
    const bad: string[] = ["--fishc", ""];
    parseOutsideSurfacesArgs(bad, "fishc");
  } catch (_) {
    rejectedEmpty = true;
  }
  assert(rejectedEmpty, "rejects empty --fishc value");

  let rejectedFlagVal = false;
  try {
    const bad: string[] = ["--fishc", "--json"];
    parseOutsideSurfacesArgs(bad, "fishc");
  } catch (_) {
    rejectedFlagVal = true;
  }
  assert(rejectedFlagVal, "rejects --fishc followed by another flag");

  assert(
    resolveFishcPath("fishc", "/work/sub") === "fishc",
    "bare fishc name stays untouched for PATH lookup",
  );
  assert(
    resolveFishcPath("./build/fishc", "/work/sub") === "/work/sub/build/fishc",
    "relative --fishc resolves against caller cwd",
  );
  assert(
    resolveFishcPath("/abs/bin/fishc", "/work/sub") === "/abs/bin/fishc",
    "absolute --fishc stays absolute",
  );

  const checks = defaultGeneratorChecks();
  assert(checks.length === 5, "five generator checks configured");
});

test("live repository scan passes with zero unexpected files and all host adapters within ceilings", () => {
  const res = spawnSync("git", ["ls-files", "-z"], { cwd: REPO_ROOT });
  assert(res.status === 0, "git ls-files -z succeeds");
  const stdout = new TextDecoder().decode(res.stdout);

  let items: PathWithLines[] = [];
  for (const rel of splitNulPaths(stdout)) {
    const kind = classifyPath(rel);
    if (kind.category === "ignored") continue;
    let lines: usize = 0;
    if (kind.category === "host-adapter") {
      try {
        lines = countFileLines(readFileSync(join(REPO_ROOT, rel), "utf8"));
      } catch (e) {
        assert(false, `failed reading ${rel}: ${e.message}`);
      }
    }
    items.push({ path: rel, lines });
  }

  const summary = auditFiles(items);
  const noGens: GeneratorCheckResult[] = [];
  assert(
    summary.unexpected.length === 0,
    `unexpected non-Fish files found:\n${formatTextReport(summary, noGens)}`,
  );
  assert(
    summary.overCeiling.length === 0,
    `host-adapter ceiling exceeded:\n${formatTextReport(summary, noGens)}`,
  );
  assert(summary.generatedCount >= 19, "all generated surfaces accounted for");
  assert(summary.bootstrapCount === 2, "only install.sh and bootstrap.sh");
  assert(summary.hostAdapterCount === 10, "all host adapters accounted for");
  assert(auditPassed(summary, noGens), "live repository audit passes");
});
