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
  extractAbiSurface,
  mangleAbiSymbol,
  mangleVersionSymbol,
  parseAbiManifest,
  resolvedAbiTriple,
  serializeAbiManifest,
  sha256File,
  validateAbiPackage,
  validatePrebuiltBuildFlags,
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
    "export type Empty = {};",
    "",
    "export type Padded = {",
    "  tag: u8;",
    "  big: i64;",
    "  tail: u8;",
    "};",
    "",
    "export type Pair = {",
    "  first: string;",
    "  second: string;",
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
    "export function roundTripEmpty(e: Empty): Empty {",
    "  return e;",
    "}",
    "",
    "export function sumPadded(p: Padded): i64 {",
    "  return (p.tag as i64) + p.big + (p.tail as i64);",
    "}",
    "",
    "export function swapPair(p: Pair): Pair {",
    "  return { first: p.second, second: p.first };",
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
    "export function formatOptional(label: string | null, pt: Point | null): string {",
    '  const l = label === null ? "none" : label;',
    '  const p = pt === null ? "no-pt" : `${pt.x},${pt.y}`;',
    "  return `${l}:${p}`;",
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
    "  formatOptional,",
    "  greet,",
    "  isPositive,",
    "  makeUser,",
    "  maybePoint,",
    "  roundTripEmpty,",
    "  safeDivide,",
    "  scale,",
    "  sumPadded,",
    "  swapPair,",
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
    '  const g3 = greet("caf\\u00e9 \\u65e5\\u672c\\u8a9e");',
    "  console.log(`strings=${g1}|${g2}|${g3}`);",
    "",
    "  const d = distanceSq({ x: 3.0, y: 4.0 });",
    '  const u = makeUser(42, "Ada", 1.5, 2.5);',
    "  const desc = describeUser(u);",
    "  const _empty = roundTripEmpty({});",
    "  const padSum = sumPadded({ tag: 5 as u8, big: 1000, tail: 7 as u8 });",
    '  const swapped = swapPair({ first: "alpha", second: "beta" });',
    "  console.log(`structs=${d}|${desc}|${padSum}|${swapped.first},${swapped.second}`);",
    "",
    "  const l1 = findLabel(1);",
    "  const l2 = findLabel(99);",
    "  const p1 = maybePoint(true);",
    "  const p2 = maybePoint(false);",
    '  const p1Text = p1 === null ? "null" : `${p1.x},${p1.y}`;',
    '  const p2Text = p2 === null ? "null" : `${p2.x},${p2.y}`;',
    '  const opt1 = formatOptional("tag", { x: 7.0, y: 8.0 });',
    "  const opt2 = formatOptional(null, null);",
    '  console.log(`nullable=${l1 ?? "null"}|${l2 ?? "null"}|${p1Text}|${p2Text}|${opt1}|${opt2}`);',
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
    "strings=hello, Fish!|hello stranger|hello, caf\u00e9 \u65e5\u672c\u8a9e!",
    "structs=25|42:Ada@(1.5,2.5)|1012|beta,alpha",
    "nullable=primary|null|3,4|null|tag:7,8|none:no-pt",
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
    assert(m.types.length === 5, "five struct layouts recorded");
    let layoutByName = new Map<string, [usize, usize]>();
    for (const st of m.types) layoutByName.set(st.name, [st.size, st.align]);
    assert(layoutByName.get("Point")![0] === 16, "Point size is 16 bytes");
    assert(layoutByName.get("Point")![1] === 8, "Point align is 8 bytes");
    assert(layoutByName.get("Empty")![0] === 1, "Empty size is 1 byte");
    assert(layoutByName.get("Empty")![1] === 1, "Empty align is 1 byte");
    assert(layoutByName.get("Padded")![0] === 24, "Padded size is 24 bytes");
    assert(layoutByName.get("Padded")![1] === 8, "Padded align is 8 bytes");
    assert(layoutByName.get("Pair")![0] === 32, "Pair size is 32 bytes");
    assert(layoutByName.get("User")![0] === 40, "User size is 40 bytes on 64-bit");
    assert(layoutByName.get("User")![1] === 8, "User align is 8 bytes");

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
    t.link.push("-Xlinker");
    t.link.push("-rpath");
    t.link.push("-Xlinker");
    t.link.push(dirname(resolve(consumed.libraryPath)));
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
        symbol: mangleAbiSymbol("tiny", "add"),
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

test("validateAbiPackage rejects path traversal, code injection, tampered struct layouts, and symbol collisions", () => {
  const root = scratch("fish-stable-abi-security-");
  try {
    const pkgDir = join(root, "pkg");
    const outDir = join(root, "dist");
    makeDir(pkgDir);
    makeDir(outDir);

    const libPath = join(pkgDir, "lib.fsh");
    writeText(
      libPath,
      [
        "export type Box = { v: i64 };",
        "export function unwrap(b: Box): i64 { return b.v; }",
      ].join("\n") + "\n",
    );

    const builtPkg = buildPrebuiltPackage(
      cachedSession(),
      libPath,
      join(outDir, "secpkg"),
      "static",
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      "secpkg",
      "0.1.0",
    );

    // Path traversal in libraryFile.
    let travLib = builtPkg.manifest.clone();
    travLib.libraryFile = "../../etc/passwd";
    const travLibPath = join(outDir, "trav_lib.fshabi.json");
    writeText(travLibPath, serializeAbiManifest(travLib));
    const r1 = validateAbiPackage(travLibPath, resolvedAbiTriple(hostTarget()));
    assert(r1.ok === false, "path traversal in libraryFile rejected");
    if (r1.ok === false) same(r1.code, "E_ABI_MANIFEST_INVALID", "libraryFile traversal code");

    // Path traversal / injection in packageName.
    let travPkg = builtPkg.manifest.clone();
    travPkg.packageName = "../evil";
    const travPkgPath = join(outDir, "trav_pkg.fshabi.json");
    writeText(travPkgPath, serializeAbiManifest(travPkg));
    const r2 = validateAbiPackage(travPkgPath, resolvedAbiTriple(hostTarget()));
    assert(r2.ok === false, "path traversal in packageName rejected");
    if (r2.ok === false) same(r2.code, "E_ABI_MANIFEST_INVALID", "packageName traversal code");

    // Code injection in symbol / function / param fields.
    let injSym = builtPkg.manifest.clone();
    injSym.versionSymbol = "foo(): void { panic(\"pwn\"); } //";
    const injSymPath = join(outDir, "inj_sym.fshabi.json");
    writeText(injSymPath, serializeAbiManifest(injSym));
    const r3 = validateAbiPackage(injSymPath, resolvedAbiTriple(hostTarget()));
    assert(r3.ok === false, "code injection in versionSymbol rejected");
    if (r3.ok === false) same(r3.code, "E_ABI_MANIFEST_INVALID", "versionSymbol injection code");

    let injFn = builtPkg.manifest.clone();
    injFn.functions[0]!.symbol = "evil_other_symbol";
    const injFnPath = join(outDir, "inj_fn.fshabi.json");
    writeText(injFnPath, serializeAbiManifest(injFn));
    const r4 = validateAbiPackage(injFnPath, resolvedAbiTriple(hostTarget()));
    assert(r4.ok === false, "mismatched mangled fn.symbol rejected");
    if (r4.ok === false) same(r4.code, "E_ABI_INTERFACE_MISMATCH", "fn.symbol mismatch code");

    // Tampered struct layout size.
    let badLayout = builtPkg.manifest.clone();
    badLayout.types[0]!.size = 64 as usize;
    const badLayoutPath = join(outDir, "bad_layout.fshabi.json");
    writeText(badLayoutPath, serializeAbiManifest(badLayout));
    const r5 = validateAbiPackage(badLayoutPath, resolvedAbiTriple(hostTarget()));
    assert(r5.ok === false, "tampered struct layout rejected");
    if (r5.ok === false) same(r5.code, "E_ABI_INTERFACE_MISMATCH", "struct layout mismatch code");

    // Injective mangling prevents collisions.
    assert(
      mangleAbiSymbol("a_b", "c") !== mangleAbiSymbol("a", "b_c"),
      "mangling separates package and item boundaries injectively",
    );
    assert(
      mangleAbiSymbol("pkg", "_version") !== mangleVersionSymbol("pkg"),
      "user function named _version cannot collide with metadata version symbol",
    );

    // Non-exported struct and class with constructor params rejected in extractAbiSurface.
    let nonExpRejected = false;
    try {
      extractAbiSurface(
        "type Hidden = { x: i64 };\nexport function f(h: Hidden): i64 { return h.x; }\n",
        "p",
        resolvedAbiTriple(hostTarget()),
      );
    } catch (e) {
      nonExpRejected = (e as { message: string }).message.includes("must be exported");
    }
    assert(nonExpRejected, "non-exported struct rejected by extractAbiSurface");

    let ctorClassRejected = false;
    try {
      extractAbiSurface(
        "export class WithCtor { x: i64; constructor(x: i64) { this.x = x; } }\nexport function f(c: WithCtor): i64 { return c.x; }\n",
        "p",
        resolvedAbiTriple(hostTarget()),
      );
    } catch (e) {
      ctorClassRejected = (e as { message: string }).message.includes("constructor parameters");
    }
    assert(ctorClassRejected, "class with constructor params rejected by extractAbiSurface");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});

test("fish.toml [prebuilt] section rejects fractional abi and invalid kind, and build flags enforce mutual exclusion", () => {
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

  let fracAbi = false;
  try {
    readManifest(
      '[package]\nname = "demo"\nversion = "0.1.0"\n\n[prebuilt]\nabi = 1.5\n',
      "/tmp",
    );
  } catch (e) {
    fracAbi = (e as { message: string }).message.includes(
      "unsupported '[prebuilt] abi' version",
    );
  }
  assert(fracAbi, "fractional [prebuilt] abi = 1.5 rejected");

  let badKind = false;
  try {
    readManifest(
      '[package]\nname = "demo"\nversion = "0.1.0"\n\n[prebuilt]\nkind = "bogus"\n',
      "/tmp",
    );
  } catch (e) {
    badKind = (e as { message: string }).message.includes("'[prebuilt] kind'");
  }
  assert(badKind, "invalid [prebuilt] kind rejected");

  // CLI mutual-exclusion checks.
  assert(
    validatePrebuiltBuildFlags(undefined, ["a.fshabi.json"], undefined, true, false, false, false, false, false) !== undefined,
    "--prebuilt with --app rejected",
  );
  assert(
    validatePrebuiltBuildFlags("static", ["a.fshabi.json"], undefined, false, false, false, false, false, false) !== undefined,
    "--prebuilt with --lib rejected",
  );
  assert(
    validatePrebuiltBuildFlags(undefined, ["a.fshabi.json"], "js", false, false, false, false, false, false) !== undefined,
    "--prebuilt with --target js rejected",
  );
  assert(
    validatePrebuiltBuildFlags(undefined, ["a.fshabi.json"], "wasm32-wasip2", false, false, false, false, false, false) !== undefined,
    "--prebuilt with --target wasm32-wasip2 rejected",
  );
  assert(
    validatePrebuiltBuildFlags("prebuilt", [], "js", false, false, false, false, false, false) !== undefined,
    "--lib=prebuilt with --target js rejected",
  );
  assert(
    validatePrebuiltBuildFlags("prebuilt", [], undefined, false, false, false, false, false, false) === undefined,
    "--lib=prebuilt on host target allowed",
  );
  assert(
    validatePrebuiltBuildFlags(undefined, ["a.fshabi.json"], undefined, false, false, false, false, false, false) === undefined,
    "--prebuilt on host target allowed",
  );

  const help = helpOf("build") ?? "";
  assert(help.includes("--prebuilt"), "build help documents --prebuilt");
  assert(
    help.includes("prebuilt-shared"),
    "build help documents --lib=prebuilt-shared",
  );
});
