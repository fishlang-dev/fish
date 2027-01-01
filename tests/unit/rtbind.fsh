// Standalone unit tests for runtime C ABI binding generation (`scripts/rtbind_lib.fsh`),
// unit-section filtering, shrinkage tracking, CLI flag parsing, and the generated bindings module.
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  computeUnitStats,
  countPrototypeDecls,
  filterAbiHeader,
  formatGeneratedBindings,
  formatStatsReport,
  parseAbiHeader,
  parseRtBindArgs,
  parseUnitMarker,
  resolveExcludedUnits,
  resolveFishcCommand,
} from "../../scripts/rtbind_lib.fsh";
import { isKnownRuntimeUnit } from "../../src/runtime_units.fsh";
import { fsh_rt_worker_count } from "../../src/std/rt_bindings.fsh";

const SAMPLE_HEADER = [
  "/* Sample consolidated header */",
  "#ifndef SAMPLE_H",
  "#define SAMPLE_H",
  "#include <stdint.h>",
  "",
  "/* unit: prelude */",
  "void fsh_rt_black_box(void *at);",
  "",
  "/* unit: numbers */",
  "double fsh_rt_strtod(",
  "  const char *s,",
  "  int64_t len",
  ");",
  "",
  "/* unit: fs */",
  "int64_t fsh_rt_fs_exists(const char *path);",
  "int64_t fsh_rt_fs_unlink(const char *path);",
  "",
  "#endif /* SAMPLE_H */",
  "",
].join("\n");

test("parses unit markers and counts single-line and multi-line prototypes", () => {
  assert(parseUnitMarker("/* unit: fs */") === "fs", "basic marker");
  assert(
    parseUnitMarker("  /*   unit:  sim_fs   */  ") === "sim_fs",
    "padded marker",
  );
  assert(
    parseUnitMarker("/* not a marker */") === undefined,
    "ordinary comment",
  );
  assert(parseUnitMarker("/* unit: */") === undefined, "empty unit name");
  assert(parseUnitMarker("// unit: fs") === undefined, "line comment ignored");

  const lines = [
    "// comment with fsh_rt_ignored();",
    "void fsh_rt_one(void);",
    "int64_t fsh_rt_two(",
    "  int64_t a,",
    "  int64_t b",
    ");",
  ];
  assert(countPrototypeDecls(lines) === 2, "counts 2 prototypes");
});

test("parses valid ABI header sections and preserves preamble and epilogue", () => {
  const parsed = parseAbiHeader(SAMPLE_HEADER);
  assert(parsed.ok, "sample header should parse");
  if (!parsed.ok) return;

  assert(parsed.header.sections.length === 3, "expected 3 sections");
  assert(parsed.header.sections[0]!.unit === "prelude", "first unit prelude");
  assert(parsed.header.sections[0]!.declCount === 1, "prelude has 1 decl");
  assert(parsed.header.sections[1]!.unit === "numbers", "second unit numbers");
  assert(parsed.header.sections[1]!.declCount === 1, "numbers has 1 decl");
  assert(parsed.header.sections[2]!.unit === "fs", "third unit fs");
  assert(parsed.header.sections[2]!.declCount === 2, "fs has 2 decls");
  assert(
    parsed.header.epilogue.some((l) => l.includes("#endif")),
    "epilogue preserves #endif guard",
  );
});

test("rejects unknown units, duplicate units, and headers without unit markers", () => {
  const unknown = parseAbiHeader(
    "#include <stdint.h>\n/* unit: bogus_unit */\nvoid fsh_rt_x(void);\n",
  );
  assert(!unknown.ok, "unknown unit should fail");
  if (!unknown.ok) {
    assert(unknown.error.includes("bogus_unit"), "error mentions unknown unit");
  }

  const dup = parseAbiHeader(
    "/* unit: fs */\nvoid fsh_rt_a(void);\n/* unit: fs */\nvoid fsh_rt_b(void);\n",
  );
  assert(!dup.ok, "duplicate unit should fail");
  if (!dup.ok) {
    assert(dup.error.includes("duplicate"), "error mentions duplicate");
  }

  const noMarkers = parseAbiHeader(
    "#include <stdint.h>\nvoid fsh_rt_a(void);\n",
  );
  assert(!noMarkers.ok, "header without unit markers should fail");
});

test("filters excluded units and shrinks declaration count monotonically", () => {
  const parsed = parseAbiHeader(SAMPLE_HEADER);
  assert(parsed.ok, "sample header parses");
  if (!parsed.ok) return;

  const noneExcluded = new Set<string>();
  const full = filterAbiHeader(parsed.header, noneExcluded);
  assert(full.ok, "full filter succeeds");
  if (!full.ok) return;
  assert(full.totalDecls === 4, "4 total decls when nothing excluded");
  assert(full.includedUnits.length === 3, "3 units included");
  assert(full.excludedUnits.length === 0, "0 units excluded");

  const exclFs = new Set<string>(["fs"]);
  const shrunk1 = filterAbiHeader(parsed.header, exclFs);
  assert(shrunk1.ok, "excluding fs succeeds");
  if (!shrunk1.ok) return;
  assert(shrunk1.totalDecls === 2, "shrunk to 2 decls without fs");
  assert(!shrunk1.headerText.includes("fsh_rt_fs_exists"), "fs decl removed");
  assert(shrunk1.headerText.includes("fsh_rt_black_box"), "prelude decl kept");
  assert(
    shrunk1.headerText.includes("#endif"),
    "#endif kept when last unit excluded",
  );

  const exclTwo = new Set<string>(["fs", "numbers"]);
  const shrunk2 = filterAbiHeader(parsed.header, exclTwo);
  assert(shrunk2.ok, "excluding fs and numbers succeeds");
  if (!shrunk2.ok) return;
  assert(shrunk2.totalDecls === 1, "shrunk further to 1 decl");
  assert(shrunk2.excludedUnits.length === 2, "2 units excluded");
  assert(!shrunk2.headerText.includes("fsh_rt_strtod"), "numbers decl removed");
});

test("resolves excluded units from explicit flags and active Fish ports", () => {
  const ports = new Set<string>(["numbers", "json"]);
  const autoRes = resolveExcludedUnits(["fs"], true, {
    availableFishPorts: ports,
  });
  assert(autoRes.ok, "resolveExcludedUnits with autoExcludeFish succeeds");
  if (!autoRes.ok) return;
  assert(autoRes.excluded.has("fs"), "explicit unit excluded");
  assert(autoRes.excluded.has("numbers"), "active Fish port numbers excluded");
  assert(autoRes.excluded.has("json"), "active Fish port json excluded");
  assert(!autoRes.excluded.has("prelude"), "non-migrated unit kept");

  const manualRes = resolveExcludedUnits(["fs"], false, {
    availableFishPorts: new Set<string>(["numbers"]),
  });
  assert(manualRes.ok, "manual-only exclusion succeeds");
  if (!manualRes.ok) return;
  assert(manualRes.excluded.has("fs"), "explicit unit excluded");
  assert(!manualRes.excluded.has("numbers"), "Fish port not auto-excluded");

  const badRes = resolveExcludedUnits(["not_a_unit"], false);
  assert(!badRes.ok, "unknown explicit unit rejected");
});

test("normalizes generated bindings deterministically and formats stats report", () => {
  const raw = [
    "// Generated by 'fishc bind c' from /tmp/fish-rtbind-xyz/fish_rt_abi.h; generate it again rather than editing it.",
    "",
    "export declare function fsh_rt_black_box(at: MutPtr<u8>): void;",
    "",
  ].join("\n");

  const clean = formatGeneratedBindings(raw, "src/runtime/fish_rt_abi.h", []);
  assert(
    clean.startsWith(
      "// Generated by 'fishc bind c' from src/runtime/fish_rt_abi.h via scripts/rtbind.fsh;",
    ),
    "temp path replaced with canonical header path",
  );
  assert(!clean.includes("/tmp/fish-rtbind-xyz"), "no temp path leaks");
  assert(!clean.includes("Excluded units:"), "no excluded line when empty");

  const withExcluded = formatGeneratedBindings(
    raw,
    "src/runtime/fish_rt_abi.h",
    ["fs", "sqlite"],
  );
  assert(
    withExcluded.includes("// Excluded units: fs, sqlite"),
    "excluded units noted in header",
  );

  const parsed = parseAbiHeader(SAMPLE_HEADER);
  assert(parsed.ok, "sample parses");
  if (!parsed.ok) return;
  const stats = computeUnitStats(parsed.header, new Set<string>(["fs"]));
  const report = formatStatsReport(stats);
  assert(report.includes("2/4 remaining"), "report shows 2/4 remaining");
  assert(report.includes("fs: 2 (excluded)"), "report marks excluded unit");
  assert(report.includes("prelude: 1"), "report lists active unit");
});

test("parses CLI flags and rejects invalid flags or unknown units", () => {
  const ok = parseRtBindArgs([
    "--check",
    "--stats",
    "--fishc",
    "/opt/bin/fishc",
    "--header",
    "custom.h",
    "--out",
    "out.fsh",
    "--exclude-unit",
    "fs,net",
    "--exclude-unit",
    "sqlite",
    "--no-auto-exclude",
  ]);
  assert(ok.ok, "valid flags parse");
  if (!ok.ok) return;
  assert(ok.options.check, "check enabled");
  assert(ok.options.stats, "stats enabled");
  assert(ok.options.fishc === "/opt/bin/fishc", "fishc parsed");
  assert(ok.options.header === "custom.h", "header parsed");
  assert(ok.options.out === "out.fsh", "out parsed");
  assert(!ok.options.autoExcludeFish, "no-auto-exclude parsed");
  assert(ok.options.excludeUnits.length === 3, "3 excluded units parsed");
  assert(ok.options.excludeUnits[0] === "fs", "first excluded unit");
  assert(ok.options.excludeUnits[1] === "net", "second excluded unit");
  assert(ok.options.excludeUnits[2] === "sqlite", "third excluded unit");

  assert(!parseRtBindArgs(["--unknown"]).ok, "unknown flag fails");
  assert(!parseRtBindArgs(["--fishc"]).ok, "missing --fishc value fails");
  assert(!parseRtBindArgs(["--header"]).ok, "missing --header value fails");
  assert(!parseRtBindArgs(["--out"]).ok, "missing --out value fails");
  assert(
    !parseRtBindArgs(["--exclude-unit"]).ok,
    "missing --exclude-unit value fails",
  );
  assert(
    !parseRtBindArgs(["--exclude-unit", "no_such_unit"]).ok,
    "unknown unit in --exclude-unit fails",
  );
  assert(
    !parseRtBindArgs(["--exclude-unit", "fs,,net"]).ok,
    "empty unit entry fails",
  );
});

test("real fish_rt_abi.h validates against runtime_units registry and shrinks per unit", () => {
  const headerPath = join(
    import.meta.dir,
    "..",
    "..",
    "src",
    "runtime",
    "fish_rt_abi.h",
  );
  let text = "";
  try {
    text = readFileSync(headerPath, "utf8");
  } catch (e) {
    assert(false, `failed to read fish_rt_abi.h: ${e.message}`);
    return;
  }
  const parsed = parseAbiHeader(text);
  assert(parsed.ok, "real fish_rt_abi.h must parse cleanly");
  if (!parsed.ok) return;

  for (let i: usize = 0; i < parsed.header.sections.length; i++) {
    const u = parsed.header.sections[i]!.unit;
    assert(isKnownRuntimeUnit(u), `section unit '${u}' is registered`);
  }

  const full = filterAbiHeader(parsed.header, new Set<string>());
  assert(full.ok, "full filter on real header succeeds");
  if (!full.ok) return;
  assert(full.totalDecls > 200, "real header has > 200 ABI declarations");

  const withoutSqlite = filterAbiHeader(
    parsed.header,
    new Set<string>(["sqlite"]),
  );
  assert(withoutSqlite.ok, "excluding sqlite succeeds");
  if (!withoutSqlite.ok) return;
  assert(
    withoutSqlite.totalDecls < full.totalDecls,
    "excluding sqlite shrinks declaration count",
  );
  assert(
    !withoutSqlite.headerText.includes("fsh_rt_sqlite_"),
    "sqlite prototypes removed from filtered header",
  );

  // Verify the generated bindings module links and executes against the runtime.
  assert(
    unsafe { fsh_rt_worker_count() } >= 1,
    "generated fsh_rt_worker_count binding works",
  );
});

test("handles nested #ifdef/#endif inside a unit section without premature epilogue", () => {
  const nested = [
    "#ifndef NESTED_H",
    "#define NESTED_H",
    "/* unit: prelude */",
    "#ifdef __APPLE__",
    "void fsh_rt_black_box(void *at);",
    "#endif",
    "/* unit: fs */",
    "int64_t fsh_rt_fs_exists(const char *path);",
    "#endif /* NESTED_H */",
  ].join("\n");

  const parsed = parseAbiHeader(nested);
  assert(parsed.ok, "nested conditional header should parse");
  if (!parsed.ok) return;
  assert(parsed.header.sections.length === 2, "both sections parsed");
  assert(parsed.header.sections[0]!.unit === "prelude", "first unit prelude");
  assert(parsed.header.sections[0]!.declCount === 1, "prelude decl counted");
  assert(parsed.header.sections[1]!.unit === "fs", "second unit fs");
  assert(parsed.header.sections[1]!.declCount === 1, "fs decl counted");
  assert(
    parsed.header.epilogue.length === 1 &&
      parsed.header.epilogue[0]!.includes("NESTED_H"),
    "only outer #endif is in epilogue",
  );
});

test("does not auto-exclude opt-in Fish port files on disk while defaultBackend is c", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-rtbind-test-"));
    mkdirSync(join(root, "src", "runtime", "fish"), { recursive: true });
    writeFileSync(
      join(root, "src", "runtime", "fish", "zones.fsh"),
      "// opt-in port\n",
    );

    const res = resolveExcludedUnits([], true, { sourceRoot: root });
    assert(res.ok, "resolveExcludedUnits with sourceRoot succeeds");
    if (!res.ok) return;
    assert(
      !res.excluded.has("zones"),
      "opt-in zones.fsh must not be auto-excluded while defaultBackend is c",
    );
  } catch (e) {
    assert(false, `unexpected io error: ${e.message}`);
  } finally {
    if (root !== "") {
      try {
        rmSync(root, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("resolves fishc command preserving bare PATH names and ignoring empty FISHC env", () => {
  const fakeResolve = (p: string): string => `/abs/${p}`;
  assert(
    resolveFishcCommand(
      "fishc",
      undefined,
      "/repo/build/fishc",
      fakeResolve,
    ) === "fishc",
    "bare --fishc command stays untouched for PATH",
  );
  assert(
    resolveFishcCommand(
      "./build/fishc",
      undefined,
      "/repo/build/fishc",
      fakeResolve,
    ) === "/abs/./build/fishc",
    "relative path --fishc is resolved",
  );
  assert(
    resolveFishcCommand(undefined, "", "/repo/build/fishc", fakeResolve) ===
      "/abs//repo/build/fishc",
    "empty FISHC env falls back to defaultPath",
  );
  assert(
    resolveFishcCommand(
      undefined,
      "fishc",
      "/repo/build/fishc",
      fakeResolve,
    ) === "fishc",
    "bare FISHC env stays untouched for PATH",
  );
});
