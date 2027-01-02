// Unit and end-to-end tests for ThinLTO multi-unit release builds (`--lto=thin|off`).
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { basename, join } from "std:path";
import { flagsOf, usageOf } from "../../src/commands.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession, objectPath, type Unit } from "../../src/mathlib.fsh";
import {
  copyTarget,
  hostTarget,
  LTO_MODES,
  parseLtoMode,
  thinLtoCacheDir,
  thinLtoCompileFlags,
  thinLtoJobs,
  thinLtoLinkFlags,
  validateThinLto,
  type Target,
  type ThinLtoCheck,
} from "../../src/target.fsh";

function expectThrows(fn: () => void throws Error, needle: string): void {
  let caught = "";
  try {
    fn();
  } catch (e) {
    caught = (e as { message: string }).message;
  }
  assert(
    caught !== "" && caught.includes(needle),
    `expected error containing '${needle}', got '${caught === "" ? "no error" : caught}'`,
  );
}

function validCheck(): ThinLtoCheck {
  return {
    lto: "thin",
    release: true,
    size: false,
    linker: undefined,
    target: undefined,
    emitC: false,
    emitLlvm: false,
    emitAsm: false,
    emitObj: false,
    lib: undefined,
  };
}

test("parseLtoMode defaults to off and accepts thin or off", () => {
  assert(LTO_MODES.includes("off"), "LTO_MODES includes off");
  assert(LTO_MODES.includes("thin"), "LTO_MODES includes thin");
  try {
    assert(parseLtoMode(undefined) === "off", "omitted defaults to off");
    assert(parseLtoMode("off") === "off", "explicit off");
    assert(parseLtoMode("thin") === "thin", "explicit thin");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }
  expectThrows(() => {
    const _m = parseLtoMode("");
  }, "unknown LTO mode ''");
  expectThrows(() => {
    const _m = parseLtoMode("full");
  }, "unknown LTO mode 'full'");
  expectThrows(() => {
    const _m = parseLtoMode("fat");
  }, "use 'thin' or 'off'");
});

test("build command usage advertises --lto", () => {
  const flags = flagsOf("build");
  assert(flags.includes("--lto"), "build flags include --lto");
  assert(
    usageOf("build").includes("--lto[=thin|off]"),
    "build usage documents --lto[=thin|off]",
  );
});

test("copyTarget preserves lto field", () => {
  const base: Target = { ...hostTarget(), lto: "thin" };
  const copied = copyTarget(base);
  assert(copied.lto === "thin", "copyTarget keeps lto=thin");
  const plain = copyTarget(hostTarget());
  assert(plain.lto === undefined, "copyTarget keeps lto=undefined");
});

test("thinLtoCompileFlags only emits -flto=thin on release builds with lto=thin", () => {
  const thin: Target = { ...hostTarget(), lto: "thin" };
  const plain = hostTarget();
  const on = thinLtoCompileFlags(true, thin);
  assert(on.length === 1 && on[0] === "-flto=thin", "release + thin emits -flto=thin");
  assert(
    thinLtoCompileFlags(false, thin).length === 0,
    "non-release emits no thinlto compile flags",
  );
  assert(
    thinLtoCompileFlags(true, plain).length === 0,
    "release without lto=thin emits no thinlto compile flags",
  );
});

test("thinLtoJobs bounds concurrency between 1 and 4", () => {
  assert(thinLtoJobs(0) === 1, "0 cores clamps to 1");
  assert(thinLtoJobs(1) === 1, "1 core stays 1");
  assert(thinLtoJobs(2) === 2, "2 cores stays 2");
  assert(thinLtoJobs(4) === 4, "4 cores stays 4");
  assert(thinLtoJobs(16) === 4, "16 cores caps at 4");
});

test("thinLtoLinkFlags generates macOS ld64, Linux lld, macOS lld, and GNU ld flags", () => {
  const none: string[] = [];
  const cacheDir = "/tmp/fish,cache/thinlto";
  const macTarget: Target = {
    triple: "aarch64-apple-darwin",
    compile: [],
    link: [],
    ar: "ar",
    lto: "thin",
  };
  const macLd64 = thinLtoLinkFlags(
    macTarget,
    none,
    true,
    "aarch64-apple-darwin",
    cacheDir,
    4,
  );
  assert(
    macLd64.length === 5 &&
      macLd64[0] === "-flto=thin" &&
      macLd64[1] === "-Xlinker" &&
      macLd64[2] === "-cache_path_lto" &&
      macLd64[3] === "-Xlinker" &&
      macLd64[4] === cacheDir,
    `unexpected macOS ld64 flags: ${macLd64.join(" ")}`,
  );

  const linuxTarget: Target = {
    triple: "x86_64-unknown-linux-gnu",
    compile: [],
    link: [],
    ar: "ar",
    lto: "thin",
  };
  const linuxLld = thinLtoLinkFlags(
    linuxTarget,
    ["-fuse-ld=lld"],
    true,
    "x86_64-unknown-linux-gnu",
    cacheDir,
    8,
  );
  assert(
    linuxLld.length === 4 &&
      linuxLld[0] === "-flto=thin" &&
      linuxLld[1] === "-Xlinker" &&
      linuxLld[2] === `--thinlto-cache-dir=${cacheDir}` &&
      linuxLld[3] === "-Wl,--thinlto-jobs=4",
    `unexpected Linux lld flags: ${linuxLld.join(" ")}`,
  );

  const linuxGnu = thinLtoLinkFlags(
    linuxTarget,
    none,
    true,
    "x86_64-unknown-linux-gnu",
    cacheDir,
    4,
  );
  assert(
    linuxGnu.length === 1 && linuxGnu[0] === "-flto=thin",
    `unexpected Linux GNU ld flags: ${linuxGnu.join(" ")}`,
  );

  const macLld = thinLtoLinkFlags(
    macTarget,
    ["-fuse-ld=lld"],
    true,
    "aarch64-apple-darwin",
    cacheDir,
    2,
  );
  assert(
    macLld.length === 6 &&
      macLld[0] === "-flto=thin" &&
      macLld[1] === "-Xlinker" &&
      macLld[2] === "-cache_path_lto" &&
      macLld[3] === "-Xlinker" &&
      macLld[4] === cacheDir &&
      macLld[5] === "-Wl,--thinlto-jobs=2",
    `unexpected macOS lld flags: ${macLld.join(" ")}`,
  );

  assert(
    thinLtoLinkFlags(macTarget, none, false, "aarch64-apple-darwin", cacheDir, 4)
      .length === 0,
    "dev build gets no thinlto link flags",
  );
  assert(
    thinLtoLinkFlags(hostTarget(), none, true, "aarch64-apple-darwin", cacheDir, 4)
      .length === 0,
    "non-lto target gets no thinlto link flags",
  );
});

test("validateThinLto rejects incompatible combinations cleanly", () => {
  try {
    validateThinLto(validCheck());
    validateThinLto({ ...validCheck(), lto: "off", release: false, emitC: true });
  } catch (e) {
    assert(false, `valid config failed: ${(e as { message: string }).message}`);
  }

  expectThrows(() => {
    validateThinLto({ ...validCheck(), release: false });
  }, "add '--release'");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), linker: "fish" });
  }, "--linker fish");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), emitC: true });
  }, "--emit-c");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), emitLlvm: true });
  }, "--emit-llvm");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), emitAsm: true });
  }, "--emit-asm");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), emitObj: true });
  }, "--emit-obj");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), target: "js" });
  }, "--target js");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), target: "wasm32-wasip1" });
  }, "WebAssembly target 'wasm32-wasip1'");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), target: "wasm32-wasip2" });
  }, "WebAssembly target 'wasm32-wasip2'");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), target: "unikernel" });
  }, "unikernel target 'unikernel'");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), target: "thumbv7em-none-eabihf" });
  }, "bare-metal target 'thumbv7em-none-eabihf'");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), target: "riscv32imc-unknown-none-elf" });
  }, "bare-metal target 'riscv32imc-unknown-none-elf'");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), size: true });
  }, "--release=size");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), lib: "static" });
  }, "--lib");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), app: true });
  }, "--app");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), mobile: true });
  }, "--mobile");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), python: true });
  }, "--python");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), pgExtension: true });
  }, "--pg-extension");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), wasmUi: true });
  }, "--wasm-ui");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), npm: true });
  }, "--npm");
  expectThrows(() => {
    validateThinLto({ ...validCheck(), addon: true });
  }, "--addon");
});

test("ThinLTO and non-LTO units never collide in the object cache", () => {
  try {
    let session = cachedSession();
    const ir = 'define i64 @sample(i64 %x) {\n  %r = add i64 %x, 1\n  ret i64 %r\n}\n';
    const plainUnit: Unit = {
      name: "file-sample.fsh",
      args: ["-x", "ir", "-", "-O2", "-funwind-tables"],
      stdin: ir,
      inputs: [],
    };
    const thinUnit: Unit = {
      name: "file-sample.fsh",
      args: ["-x", "ir", "-", "-O2", "-flto=thin", "-funwind-tables"],
      stdin: ir,
      inputs: [],
    };
    const plainPath = objectPath(session, plainUnit);
    const thinPath = objectPath(session, thinUnit);
    assert(
      plainPath !== thinPath,
      `expected distinct object paths, both were ${plainPath}`,
    );
    assert(
      basename(thinPath).includes("-thinlto-"),
      `expected ThinLTO object path to contain '-thinlto-', got ${thinPath}`,
    );
    assert(
      !basename(plainPath).includes("-thinlto-"),
      `expected plain object path not to contain '-thinlto-', got ${plainPath}`,
    );
  } catch (e) {
    assert(false, `objectPath failed: ${(e as { message: string }).message}`);
  }
});

test("end-to-end multi-file release build with ThinLTO compiles bitcode units and runs cleanly", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-thinlto-e2e-"));
    try {
      writeFileSync(
        join(dir, "fish.toml"),
        '[package]\nname = "thinlto-e2e"\nversion = "0.1.0"\n',
      );
      writeFileSync(
        join(dir, "math_ops.fsh"),
        [
          "export function square(x: i64): i64 { return x * x; }",
          "export function mix(a: i64, b: i64): i64 { return square(a) + b * 3; }",
        ].join("\n") + "\n",
      );
      writeFileSync(
        join(dir, "format_ops.fsh"),
        [
          'import { mix } from "./math_ops.fsh";',
          "export function report(n: i64): string {",
          "  let acc: i64 = 0;",
          "  for (let i: i64 = 1; i <= n; i++) acc += mix(i, i + 1);",
          "  return `sum=${acc}`;",
          "}",
        ].join("\n") + "\n",
      );
      const entryPath = join(dir, "main.fsh");
      writeFileSync(
        entryPath,
        [
          'import { report } from "./format_ops.fsh";',
          "function main(): void {",
          "  console.log(report(5));",
          "}",
        ].join("\n") + "\n",
      );

      // Build with ThinLTO enabled on a multi-unit release build.
      const thinBin = join(dir, "app-thinlto");
      const thinTarget: Target = { ...hostTarget(), lto: "thin" };
      const thinWarnings = build(
        cachedSession(),
        entryPath,
        thinBin,
        true,
        "unwind",
        [],
        thinTarget,
      );
      assert(thinWarnings.length === 0, "no warnings from ThinLTO build");
      assert(existsSync(thinBin), "ThinLTO binary was created");
      assert(
        existsSync(thinLtoCacheDir()),
        "ThinLTO linker cache directory was created",
      );

      // Verify ThinLTO bitcode objects were written to the object cache with isolated names.
      const objDir = join(thinLtoCacheDir(), "..", "objects");
      const thinObjects = readdirSync(objDir).filter((f) =>
        f.includes("-thinlto-") && f.endsWith(".o"),
      );
      assert(
        thinObjects.length >= 2,
        `expected multiple cached ThinLTO bitcode units, found ${thinObjects.length}`,
      );

      // Execute the ThinLTO binary and check exact output.
      // For i = 1..5: mix(i, i+1) = i*i + 3*(i+1)
      // i=1: 1+6=7, i=2: 4+9=13, i=3: 9+12=21, i=4: 16+15=31, i=5: 25+18=43 => sum = 115
      const ranThin = spawnSync(thinBin, []);
      assert(
        ranThin.status === 0,
        `ThinLTO binary exited with ${ranThin.status ?? -1}`,
      );
      const thinOut = new TextDecoder().decode(ranThin.stdout).trim();
      assert(
        thinOut === "sum=115",
        `expected 'sum=115' from ThinLTO binary, got '${thinOut}'`,
      );

      // Build the same multi-file program without LTO and confirm identical output and no cache collision.
      const plainBin = join(dir, "app-plain");
      const plainWarnings = build(
        cachedSession(),
        entryPath,
        plainBin,
        true,
        "unwind",
        [],
        hostTarget(),
      );
      assert(plainWarnings.length === 0, "no warnings from plain release build");
      const ranPlain = spawnSync(plainBin, []);
      assert(
        ranPlain.status === 0,
        `plain binary exited with ${ranPlain.status ?? -1}`,
      );
      const plainOut = new TextDecoder().decode(ranPlain.stdout).trim();
      assert(
        plainOut === thinOut,
        `ThinLTO output '${thinOut}' must match plain release output '${plainOut}'`,
      );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `ThinLTO e2e failed: ${(e as { message: string }).message}`);
  }
});
