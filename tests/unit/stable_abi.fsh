// End-to-end tests for versioned stable-ABI prebuilt Fish libraries:
// building runtime-free .a/.dylib/.so artifacts with .fshabi.json manifests,
// consuming and calling scalars, strings, structs, nullable and throwing functions
// across the ABI boundary with FISH_LEAKS=1 zero-leak verification,
// and strict rejection of ABI version, target, signature, and checksum mismatches.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { dirname, join, resolve } from "std:path";
import {
  ABI_FORMAT,
  ABI_VERSION,
  parseAbiManifest,
  resolvedAbiTriple,
  serializeAbiManifest,
  sha256File,
  validateAbiPackage,
  type AbiFunctionSpec,
  type AbiManifest,
} from "../../src/abi.fsh";
import { helpOf } from "../../src/commands.fsh";
import {
  build,
  buildPrebuiltPackage,
  consumePrebuiltPackage,
} from "../../src/main.fsh";
import { readManifest } from "../../src/manifest.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { copyTarget, hostTarget } from "../../src/target.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function makeDir(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't mkdir ${path}: ${(e as { message: string }).message}`);
  }
}

function writeText(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${(e as { message: string }).message}`);
  }
}

function readText(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${(e as { message: string }).message}`);
    return "";
  }
}

function sampleLibrarySource(): string {
  return [
    "export type Point = {",
    "  x: f64;",
    "  y: f64;",
    "};",
    "",
    "export type User = {",
    "  id: i64;",
    "  name: string;",
    "  origin: Point;",
    "};",
    "",
    "export function add(a: i64, b: i64): i64 {",
    "  return a + b;",
    "}",
    "",
    "export function scale(x: f64, factor: f32): f64 {",
    "  return x * (factor as f64);",
    "}",
    "",
    "export function isPositive(n: i32): boolean {",
    "  return n > 0;",
    "}",
    "",
    "export function greet(name: string): string {",
    '  if (name === "") return "hello stranger";',
    "  return `hello, ${name}!`;",
    "}",
    "",
    "export function distanceSq(p: Point): f64 {",
    "  return p.x * p.x + p.y * p.y;",
    "}",
    "",
    "export function makeUser(id: i64, name: string, x: f64, y: f64): User {",
    "  return { id, name, origin: { x, y } };",
    "}",
    "",
    "export function describeUser(u: User): string {",
    "  return `${u.id}:${u.name}@(${u.origin.x},${u.origin.y})`;",
    "}",
    "",
    "export function findLabel(id: i64): string | null {",
    '  if (id === 1) return "primary";',
    "  return null;",
    "}",
    "",
    "export function maybePoint(ok: boolean): Point | null {",
    "  if (!ok) return null;",
    "  return { x: 3.0, y: 4.0 };",
    "}",
    "",
    "export function safeDivide(a: i64, b: i64): i64 throws Error {",
    '  if (b === 0) throw new Error("division by zero");',
    "  return a / b;",
    "}",
    "",
  ].join("\n");
}

function consumerProgramSource(): string {
  return [
    "import {",
    "  add,",
    "  describeUser,",
    "  distanceSq,",
    "  findLabel,",
    "  greet,",
    "  isPositive,",
    "  makeUser,",
    "  maybePoint,",
    "  safeDivide,",
    "  scale,",
    "  verifyAbiRuntime,",
    '} from "./mathpkg_abi.fsh";',
    "",
    "function main(): void throws Error {",
    "  verifyAbiRuntime();",
    "  const sum = add(19, 23);",
    "  const scaled = scale(2.5, 4.0 as f32);",
    "  const pos = isPositive(7);",
    "  const neg = isPositive(-2);",
    '  console.log(`scalars=${sum},${scaled},${pos},${neg}`);',
    "",
    '  const g1 = greet("Fish");',
    '  const g2 = greet("");',
    '  const g3 = greet("cafe");',
    "  console.log(`strings=${g1}|${g2}|${g3}`);",
    "",
    "  const d = distanceSq({ x: 3.0, y: 4.0 });",
    '  const u = makeUser(42, "Ada", 1.5, 2.5);',
    "  const desc = describeUser(u);",
    "  console.log(`structs=${d}|${desc}`);",
    "",
    "  const l1 = findLabel(1);",
    "  const l2 = findLabel(99);",
    "  const p1 = maybePoint(true);",
    "  const p2 = maybePoint(false);",
    '  const p1Text = p1 === null ? "null" : `${p1.x},${p1.y}`;',
    '  const p2Text = p2 === null ? "null" : `${p2.x},${p2.y}`;',
    '  console.log(`nullable=${l1 ?? "null"}|${l2 ?? "null"}|${p1Text}|${p2Text}`);',
    "",
    "  const q = safeDivide(84, 2);",
    '  let errMsg = "none";',
    "  try {",
    "    safeDivide(10, 0);",
    "  } catch (e) {",
    "    errMsg = e.message;",
    "  }",
    "  console.log(`errors=${q}|${errMsg}`);",
    "}",
    "",
    "main();",
    "",
  ].join("\n");
}

function expectedConsumerOutput(): string {
  return [
    "scalars=42,10,true,false",
    "strings=hello, Fish!|hello stranger|hello, cafe!",
    "structs=25|42:Ada@(1.5,2.5)",
    "nullable=primary|null|3,4|null",
    "errors=42|division by zero",
    "",
  ].join("\n");
}

test("static prebuilt package builds runtime-free archive + .fshabi.json, links cleanly, and runs with zero leaks", () => {
  const root = scratch("fish-stable-abi-static-");
  try {
    const pkgDir = join(root, "pkg");
    const outDir = join(root, "dist");
    const appDir = join(root, "app");
    makeDir(pkgDir);
    makeDir(outDir);
    makeDir(appDir);

    const libPath = join(pkgDir, "lib.fsh");
    writeText(libPath, sampleLibrarySource());

    const builtPkg = buildPrebuiltPackage(
      cachedSession(),
      libPath,
      join(outDir, "mathpkg"),
      "static",
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      "mathpkg",
      "1.2.3",
    );

    assert(existsSync(builtPkg.libraryPath), "static archive exists");
    assert(existsSync(builtPkg.manifestPath), ".fshabi.json manifest exists");
    assert(existsSync(builtPkg.bindingPath), "consumer binding exists");

    // Verify manifest metadata and canonical C/ABI struct layouts.
    const parsed = parseAbiManifest(readText(builtPkg.manifestPath));
    assert(parsed.ok === true, "manifest JSON parses cleanly");
    if (parsed.ok === false) return;
    const m: AbiManifest = parsed.manifest;
    same(m.format, ABI_FORMAT, "manifest format");
    assert(m.abiVersion === ABI_VERSION, "manifest ABI version");
    same(m.packageName, "mathpkg", "package name");
    same(m.packageVersion, "1.2.3", "package version");
    same(m.linkKind, "static", "link kind");
    same(m.libraryFile, "libmathpkg.a", "library file name");
    same(m.target, resolvedAbiTriple(hostTarget()), "target triple");
    same(m.checksums.algorithm, "sha256", "checksum algorithm");
    same(
      m.checksums.library,
      sha256File(builtPkg.libraryPath),
      "library sha256 matches archive bytes",
    );
    assert(m.types.length === 2, "two struct layouts recorded");
    same(m.types[0]!.name, "Point", "Point layout recorded first");
    assert(m.types[0]!.size === 16, "Point size is 16 bytes");
    assert(m.types[0]!.align === 8, "Point align is 8 bytes");
    same(m.types[1]!.name, "User", "User layout recorded second");
    assert(m.types[1]!.size === 40, "User size is 40 bytes on 64-bit");
    assert(m.types[1]!.align === 8, "User align is 8 bytes");

    // Verify archive does not embed runtime-*.o so host and packages share one runtime.
    const arList = spawnSync("ar", ["-t", builtPkg.libraryPath]);
    assert(arList.status === 0, "ar -t succeeded");
    const members = text(arList.stdout);
    assert(
      !members.includes("runtime-"),
      `prebuilt archive must not embed runtime objects, got:\n${members}`,
    );

    // Consume and validate prebuilt package into separate downstream app.
    const consumed = consumePrebuiltPackage(
      builtPkg.manifestPath,
      hostTarget(),
      join(appDir, "mathpkg_abi.fsh"),
    );
    const appFile = join(appDir, "main.fsh");
    const appBin = join(appDir, "app");
    writeText(appFile, consumerProgramSource());

    build(
      cachedSession(),
      appFile,
      appBin,
      false,
      "unwind",
      [],
      hostTarget(),
      true,
      false,
      false,
      false,
      [consumed.libraryPath],
    );

    const ran = spawnSync(appBin, [], {
      env: {
        PATH: process.env.PATH ?? "",
        FISH_LEAKS: "1",
      },
    });
    assert(ran.error === null, "consumer binary launched");
    same(text(ran.stderr), "", "FISH_LEAKS=1 reported zero leaks");
    assert(ran.status === 0, `consumer exited with ${ran.status ?? -1}`);
    same(text(ran.stdout), expectedConsumerOutput(), "consumer stdout matches");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});

test("shared prebuilt package (.dylib/.so) links and runs across stable ABI with zero leaks", () => {
  const root = scratch("fish-stable-abi-shared-");
  try {
    const pkgDir = join(root, "pkg");
    const outDir = join(root, "dist");
    const appDir = join(root, "app");
    makeDir(pkgDir);
    makeDir(outDir);
    makeDir(appDir);

    const libPath = join(pkgDir, "lib.fsh");
    writeText(libPath, sampleLibrarySource());

    const builtPkg = buildPrebuiltPackage(
      cachedSession(),
      libPath,
      join(outDir, "mathpkg"),
      "shared",
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      "mathpkg",
      "1.2.3",
    );

    const expectedExt = process.platform === "darwin" ? ".dylib" : ".so";
    assert(
      builtPkg.libraryPath.endsWith(expectedExt),
      `shared library ends with ${expectedExt}: ${builtPkg.libraryPath}`,
    );

    const consumed = consumePrebuiltPackage(
      builtPkg.manifestPath,
      hostTarget(),
      join(appDir, "mathpkg_abi.fsh"),
    );
    const appFile = join(appDir, "main.fsh");
    const appBin = join(appDir, "app");
    writeText(appFile, consumerProgramSource());

    let t = copyTarget(hostTarget());
    t.link.push(`-Wl,-rpath,${dirname(resolve(consumed.libraryPath))}`);
    build(
      cachedSession(),
      appFile,
      appBin,
      false,
      "unwind",
      [],
      t,
      true,
      false,
      false,
      false,
      [consumed.libraryPath],
    );

    const ran = spawnSync(appBin, [], {
      env: {
        PATH: process.env.PATH ?? "",
        FISH_LEAKS: "1",
        DYLD_LIBRARY_PATH: outDir,
        LD_LIBRARY_PATH: outDir,
      },
    });
    assert(ran.error === null, "shared consumer binary launched");
    same(text(ran.stderr), "", "FISH_LEAKS=1 reported zero leaks on shared");
    assert(ran.status === 0, `shared consumer exited with ${ran.status ?? -1}`);
    same(
      text(ran.stdout),
      expectedConsumerOutput(),
      "shared consumer stdout matches",
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});

test("validateAbiPackage rejects ABI version, target, signature, checksum, and missing-object mismatches", () => {
  const root = scratch("fish-stable-abi-reject-");
  try {
    const pkgDir = join(root, "pkg");
    const outDir = join(root, "dist");
    makeDir(pkgDir);
    makeDir(outDir);

    const libPath = join(pkgDir, "lib.fsh");
    writeText(
      libPath,
      "export function add(a: i64, b: i64): i64 { return a + b; }\n",
    );

    const builtPkg = buildPrebuiltPackage(
      cachedSession(),
      libPath,
      join(outDir, "tiny"),
      "static",
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      "tiny",
      "0.1.0",
    );

    const baseOk = validateAbiPackage(
      builtPkg.manifestPath,
      resolvedAbiTriple(hostTarget()),
    );
    assert(baseOk.ok === true, "untampered package validates cleanly");

    // 1. Target mismatch.
    const badTarget = validateAbiPackage(
      builtPkg.manifestPath,
      "x86_64-unknown-linux-musl-fake",
    );
    assert(badTarget.ok === false, "target mismatch rejected");
    if (badTarget.ok === false) {
      same(badTarget.code, "E_ABI_TARGET_MISMATCH", "target mismatch code");
    }

    // 2. Expected function signature mismatch.
    const wrongExpected: AbiFunctionSpec[] = [
      {
        name: "add",
        symbol: "fishabi1_tiny_add",
        params: [
          { name: "a", type: "i32" },
          { name: "b", type: "i32" },
        ],
        returns: "i32",
        throws: false,
        errorType: "",
        signatureHash: "",
      },
    ];
    const badSig = validateAbiPackage(
      builtPkg.manifestPath,
      resolvedAbiTriple(hostTarget()),
      wrongExpected,
    );
    assert(badSig.ok === false, "signature mismatch rejected");
    if (badSig.ok === false) {
      same(badSig.code, "E_ABI_SYMBOL_MISMATCH", "symbol mismatch code");
    }

    // 3. ABI version mismatch in manifest.
    let badVerManifest = builtPkg.manifest.clone();
    badVerManifest.abiVersion = 99 as u32;
    const badVerPath = join(outDir, "bad_ver.fshabi.json");
    writeText(badVerPath, serializeAbiManifest(badVerManifest));
    const badVer = validateAbiPackage(
      badVerPath,
      resolvedAbiTriple(hostTarget()),
    );
    assert(badVer.ok === false, "ABI version mismatch rejected");
    if (badVer.ok === false) {
      same(badVer.code, "E_ABI_VERSION_MISMATCH", "ABI version mismatch code");
    }

    // 4. Tampered interface signature in manifest.
    let tamperedSigManifest = builtPkg.manifest.clone();
    tamperedSigManifest.functions[0]!.returns = "f64";
    const tamperedSigPath = join(outDir, "bad_sig.fshabi.json");
    writeText(tamperedSigPath, serializeAbiManifest(tamperedSigManifest));
    const tamperedSig = validateAbiPackage(
      tamperedSigPath,
      resolvedAbiTriple(hostTarget()),
    );
    assert(tamperedSig.ok === false, "tampered interface signature rejected");
    if (tamperedSig.ok === false) {
      same(
        tamperedSig.code,
        "E_ABI_INTERFACE_MISMATCH",
        "interface mismatch code",
      );
    }

    // 5. Tampered archive bytes (SHA-256 checksum mismatch).
    const origBytes = readFileSync(builtPkg.libraryPath);
    let modified = new Uint8Array(origBytes.length + 1);
    for (let i: usize = 0; i < origBytes.length; i++) {
      modified[i] = origBytes[i]!;
    }
    modified[origBytes.length] = 0x55 as u8;
    writeFileSync(builtPkg.libraryPath, modified);

    const badChecksum = validateAbiPackage(
      builtPkg.manifestPath,
      resolvedAbiTriple(hostTarget()),
    );
    assert(badChecksum.ok === false, "tampered archive rejected");
    if (badChecksum.ok === false) {
      same(
        badChecksum.code,
        "E_ABI_CHECKSUM_MISMATCH",
        "checksum mismatch code",
      );
    }

    let consumeThrew = false;
    try {
      consumePrebuiltPackage(builtPkg.manifestPath, hostTarget());
    } catch (e) {
      consumeThrew = (e as { message: string }).message.includes(
        "E_ABI_CHECKSUM_MISMATCH",
      );
    }
    assert(consumeThrew, "consumePrebuiltPackage throws on checksum mismatch");

    // 6. Missing library file.
    rmSync(builtPkg.libraryPath, { force: true });
    const missingLib = validateAbiPackage(
      builtPkg.manifestPath,
      resolvedAbiTriple(hostTarget()),
    );
    assert(missingLib.ok === false, "missing library rejected");
    if (missingLib.ok === false) {
      same(missingLib.code, "E_ABI_LIBRARY_MISSING", "missing library code");
    }
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});

test("fish.toml [prebuilt] section validates ABI version/kind and build help lists prebuilt flags", () => {
  try {
    const m = readManifest(
      [
        "[package]",
        'name = "demo"',
        'version = "0.1.0"',
        "",
        "[prebuilt]",
        "abi = 1",
        'kind = "shared"',
        "",
      ].join("\n"),
      "/tmp",
    );
    assert(m.prebuilt !== undefined, "[prebuilt] parsed");
    assert(m.prebuilt!.abi === 1, "prebuilt abi = 1");
    same(m.prebuilt!.kind ?? "", "shared", "prebuilt kind = shared");
  } catch (e) {
    assert(false, `valid [prebuilt] failed: ${(e as { message: string }).message}`);
  }

  let badAbi = false;
  try {
    readManifest(
      '[package]\nname = "demo"\nversion = "0.1.0"\n\n[prebuilt]\nabi = 2\n',
      "/tmp",
    );
  } catch (e) {
    badAbi = (e as { message: string }).message.includes(
      "unsupported '[prebuilt] abi' version 2",
    );
  }
  assert(badAbi, "unsupported [prebuilt] abi version rejected");

  const help = helpOf("build") ?? "";
  assert(help.includes("--prebuilt"), "build help documents --prebuilt");
  assert(
    help.includes("prebuilt-shared"),
    "build help documents --lib=prebuilt-shared",
  );
});
