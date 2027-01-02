import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { buildTests, built, compile } from "../../src/main.fsh";
import { cachedSession, scriptedSession } from "../../src/mathlib.fsh";
import { canonicalModuleKey, moduleTag } from "../../src/modules.fsh";
import { Functions, split as divided } from "../../src/split.fsh";
import { hostTarget } from "../../src/target.fsh";
import {
  linkableExternalSymbols,
  loadUnitManifest,
  type UnitManifest,
  type UnitManifestFlags,
} from "../../src/unitmanifest.fsh";

function defaultFlags(release: boolean): UnitManifestFlags {
  const t = hostTarget();
  return {
    target: t.triple.clone(),
    release,
    debug: false,
    leaks: false,
    sanitize: "",
    panic: "unwind",
    cc: "clang",
    compileFlags: t.compile.join(" "),
    layoutSeed: "",
    runtimeUnits: "",
  };
}

function extractDefines(ir: string, prefix: string): string[] {
  let out: string[] = [];
  for (const line of ir.split("\n")) {
    if (!line.startsWith("define ")) continue;
    const at = line.indexOf(prefix);
    if (at < 0) continue;
    const end = line.indexOf('"', at);
    if (end > at) out.push(line.slice(at, end));
  }
  out.sort();
  return out;
}

test("deterministic path-hash suffixes stay identical across different import orders", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-1308-hash-"));
    try {
    writeFileSync(
      join(dir, "fish.toml"),
      '[package]\nname = "hash-test"\nversion = "0.1.0"\n',
    );
    const helperPath = join(dir, "helper.fsh");
    writeFileSync(
      helperPath,
      [
        "export type Boxed = { value: i64 };",
        "function localCalc(x: i64): i64 { return x * 3 + 1; }",
        "export function runHelper(b: Boxed): i64 { return localCalc(b.value); }",
      ].join("\n") + "\n",
    );
    const extraPath = join(dir, "extra.fsh");
    writeFileSync(
      extraPath,
      [
        "export type Boxed = { other: i64 };",
        "function localCalc(x: i64): i64 { return x + 99; }",
        "export function runExtra(x: i64): i64 { return localCalc(x); }",
      ].join("\n") + "\n",
    );
    const aPath = join(dir, "a.fsh");
    const aSrc = [
      'import { runHelper } from "./helper.fsh";',
      "function localCalc(x: i64): i64 { return x - 1; }",
      "function main(): void {",
      "  console.log(runHelper({ value: localCalc(10) }));",
      "}",
    ].join("\n") + "\n";
    writeFileSync(aPath, aSrc);

    const bPath = join(dir, "b.fsh");
    const bSrc = [
      'import { runExtra } from "./extra.fsh";',
      'import { runHelper } from "./helper.fsh";',
      "function localCalc(x: i64): i64 { return x - 1; }",
      "function main(): void {",
      "  console.log(runExtra(2) + runHelper({ value: localCalc(10) }));",
      "}",
    ].join("\n") + "\n";
    writeFileSync(bPath, bSrc);

    const tag = moduleTag(helperPath);
    assert(canonicalModuleKey(helperPath) === "helper.fsh", "package-relative key");
    assert(/^\d{8}$/.test(tag), `expected 8-digit tag, got ${tag}`);

    const irA = compile(scriptedSession(), aSrc, aPath);
    const irB = compile(scriptedSession(), bSrc, bPath);

    const expectedSymbol = `fsh.localCalc-fsh${tag}`;
    const symsA = extractDefines(irA, "fsh.localCalc-fsh");
    const symsB = extractDefines(irB, "fsh.localCalc-fsh");
    assert(
      symsA.includes(expectedSymbol),
      `a.fsh missing ${expectedSymbol}: ${symsA.join(", ")}`,
    );
    assert(
      symsB.includes(expectedSymbol),
      `b.fsh missing ${expectedSymbol}: ${symsB.join(", ")}`,
    );
    assert(
      extractDefines(irA, "fsh.runHelper").join(",") ===
        extractDefines(irB, "fsh.runHelper").join(","),
      "runHelper symbol must be identical across import orders",
    );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
}, { timeout: 60_000 });

test("split() emits declare stubs in place of external manifest symbols", () => {
  try {
  const ir = [
    'define internal i64 @"fsh.prebuilt"(i64 %x) {',
    "entry:",
    "  %r = add i64 %x, 1",
    "  ret i64 %r",
    "}",
    "",
    'define internal i64 @"fsh.novel"(i64 %x) {',
    "entry:",
    '  %r = call i64 @"fsh.prebuilt"(i64 %x)',
    "  ret i64 %r",
    "}",
    "",
    'define internal void @"fsh.main"() {',
    "entry:",
    '  %r = call i64 @"fsh.novel"(i64 41)',
    "  ret void",
    "}",
    "",
  ].join("\n");
  const groups = new Map<string, string[]>([
    ["lib.fsh", ['@"fsh.prebuilt"']],
    ["test.fsh", ['@"fsh.novel"']],
  ]);
  const external = new Set<string>(["fsh.prebuilt"]);
  const halves = divided(
    [ir],
    [],
    ['@"fsh.prebuilt"', '@"fsh.novel"', '@"fsh.main"'],
    groups,
    0,
    new Functions(0),
    false,
    (text) => text,
    external,
  );
  assert(!halves.groups.has("lib.fsh"), "fully-external group should be omitted");
  const testPart = halves.groups.get("test.fsh") ?? "";
  assert(
    testPart.includes('define i64 @"fsh.novel"'),
    `novel function should be defined:\n${testPart}`,
  );
  assert(
    testPart.includes('declare i64 @"fsh.prebuilt"'),
    `prebuilt symbol should be declared:\n${testPart}`,
  );
  assert(
    !testPart.includes('define i64 @"fsh.prebuilt"'),
    `prebuilt symbol must not be re-defined:\n${testPart}`,
  );
    assert(
      !halves.program.includes('define i64 @"fsh.prebuilt"'),
      "program part must not re-define prebuilt symbol",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("emit-unit-manifest and link-units link prebuilt .o units and run with identical output", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-1308-link-"));
    try {
    writeFileSync(
      join(dir, "fish.toml"),
      '[package]\nname = "link-test"\nversion = "0.1.0"\n',
    );
    const libPath = join(dir, "math_lib.fsh");
    writeFileSync(
      libPath,
      [
        "export const FACTOR: i64 = 7;",
        "export function addScaled(a: i64, b: i64): i64 { return a + b * FACTOR; }",
        "export function mulPair(a: i64, b: i64): i64 { return a * b; }",
        "export function wrapId<T>(x: T): T { return x; }",
      ].join("\n") + "\n",
    );
    const appPath = join(dir, "app.fsh");
    writeFileSync(
      appPath,
      [
        'import { addScaled, mulPair, wrapId } from "./math_lib.fsh";',
        "function main(): void {",
        "  console.log(addScaled(2, 3) + mulPair(4, 5) + wrapId<i64>(1));",
        "}",
      ].join("\n") + "\n",
    );
    const testPath = join(dir, "math_lib.test.fsh");
    writeFileSync(
      testPath,
      [
        'import { addScaled, mulPair, wrapId } from "./math_lib.fsh";',
        'test("linked prebuilt functions and novel generic instance", () => {',
        "  assert(addScaled(2, 3) === 23, 'addScaled');",
        "  assert(mulPair(6, 7) === 42, 'mulPair');",
        '  assert(wrapId<string>("ok") === "ok", \'novel generic\');',
        "  console.log('LINKED_OK:' + String(addScaled(10, 4)));",
        "});",
      ].join("\n") + "\n",
    );

    const appBin = join(dir, "app");
    const manifestPath = join(dir, "units.manifest.json");
    let looked: string[] = [];
    built(
      cachedSession(),
      appPath,
      appBin,
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      false,
      looked,
      false,
      false,
      manifestPath,
    );

    assert(existsSync(manifestPath), "unit manifest must be written");
    const manifest = loadUnitManifest(manifestPath, defaultFlags(false));
    assert(manifest !== undefined, "fresh manifest must load cleanly");
    const rawManifest = JSON.parse<UnitManifest>(
      readFileSync(manifestPath, "utf8"),
    );
    let allDefines = new Set<string>();
    for (const u of rawManifest.units) {
      assert(existsSync(u.object), `manifest object must exist: ${u.object}`);
      for (const d of u.defines) allDefines.add(d);
    }
    assert(allDefines.has("fsh.addScaled"), "manifest must export fsh.addScaled");
    assert(allDefines.has("fsh.mulPair"), "manifest must export fsh.mulPair");
    assert(!allDefines.has("main"), "manifest must not export main");
    assert(!allDefines.has("fsh.main"), "manifest must not export fsh.main");

    // Verify linkableExternalSymbols picks up math_lib symbols against a caller IR.
    const probePath = join(dir, "probe.fsh");
    const probeSrc = [
      'import { addScaled, mulPair, wrapId } from "./math_lib.fsh";',
      "function main(): void {",
      '  console.log(String(addScaled(2, 3) + mulPair(6, 7)) + wrapId<string>("ok"));',
      "}",
    ].join("\n") + "\n";
    writeFileSync(probePath, probeSrc);
    const probeIr = compile(scriptedSession(), probeSrc, probePath);
    const linkable = linkableExternalSymbols(manifest!, [probeIr]);
    assert(
      linkable.external.has("fsh.addScaled"),
      "fsh.addScaled must be link-safe external symbol",
    );
    assert(
      linkable.external.has("fsh.mulPair"),
      "fsh.mulPair must be link-safe external symbol",
    );

    // Build test normally and with --link-units, and verify identical output.
    const plainBin = join(dir, "test_plain");
    buildTests(
      cachedSession(),
      dir,
      [testPath],
      plainBin,
      false,
      false,
      undefined,
      false,
      false,
      false,
      hostTarget(),
    );
    const linkedBin = join(dir, "test_linked");
    buildTests(
      cachedSession(),
      dir,
      [testPath],
      linkedBin,
      false,
      false,
      undefined,
      false,
      false,
      false,
      hostTarget(),
      undefined,
      false,
      manifestPath,
    );

    const plainRun = spawnSync(plainBin, ["0"]);
    const linkedRun = spawnSync(linkedBin, ["0"]);
    assert(plainRun.status === 0, "plain test binary must exit 0");
    assert(linkedRun.status === 0, "linked test binary must exit 0");
    const plainOut = new TextDecoder().decode(plainRun.stdout);
    const linkedOut = new TextDecoder().decode(linkedRun.stdout);
    assert(
      linkedOut === plainOut && linkedOut.includes("LINKED_OK:38"),
      `linked output mismatch: '${linkedOut}' vs '${plainOut}'`,
    );

    // Mismatched release flag must reject manifest and fall back cleanly.
    assert(
      loadUnitManifest(manifestPath, defaultFlags(true)) === undefined,
      "release mismatch must invalidate manifest",
    );
    const releaseFallbackBin = join(dir, "test_release_fallback");
    buildTests(
      cachedSession(),
      dir,
      [testPath],
      releaseFallbackBin,
      true,
      false,
      undefined,
      false,
      false,
      false,
      hostTarget(),
      undefined,
      false,
      manifestPath,
    );
    const relRun = spawnSync(releaseFallbackBin, ["0"]);
    assert(relRun.status === 0, "release fallback build must succeed and pass");

    // Absent manifest path must fall back cleanly.
    const missingBin = join(dir, "test_missing");
    buildTests(
      cachedSession(),
      dir,
      [testPath],
      missingBin,
      false,
      false,
      undefined,
      false,
      false,
      false,
      hostTarget(),
      undefined,
      false,
      join(dir, "does-not-exist.json"),
    );
    assert(
      spawnSync(missingBin, ["0"]).status === 0,
      "missing manifest fallback must succeed and pass",
    );

    // Stale manifest (source edited after manifest was written) must fall back cleanly and pick up
    // the updated source behavior.
    writeFileSync(
      libPath,
      [
        "export const FACTOR: i64 = 10;",
        "export function addScaled(a: i64, b: i64): i64 { return a + b * FACTOR; }",
        "export function mulPair(a: i64, b: i64): i64 { return a * b; }",
        "export function wrapId<T>(x: T): T { return x; }",
      ].join("\n") + "\n",
    );
    assert(
      loadUnitManifest(manifestPath, defaultFlags(false)) === undefined,
      "stale source must invalidate manifest",
    );
    writeFileSync(
      testPath,
      [
        'import { addScaled } from "./math_lib.fsh";',
        'test("stale manifest falls back to updated source", () => {',
        "  assert(addScaled(2, 3) === 32, 'updated FACTOR=10');",
        "});",
      ].join("\n") + "\n",
    );
    const staleBin = join(dir, "test_stale");
    buildTests(
      cachedSession(),
      dir,
      [testPath],
      staleBin,
      false,
      false,
      undefined,
      false,
      false,
      false,
      hostTarget(),
      undefined,
      false,
      manifestPath,
    );
    assert(
      spawnSync(staleBin, ["0"]).status === 0,
      "stale manifest fallback must recompile updated source and pass",
    );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
}, { timeout: 120_000 });
