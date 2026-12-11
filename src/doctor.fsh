import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  hostTriple,
  isWasm,
  isWindows,
  resolveTarget,
  TARGETS,
} from "./target.fsh";

// `fishc doctor`: whether this machine can build Fish, each check saying how to fix what fails.
// clang and a working link are required; lld, mold and the other targets are only needed for the
// builds that ask for them.

export type Finding = {
  ok: boolean;
  required: boolean;
  what: string;
  detail: string;
};

// The major version `clang --version` names, Apple's and LLVM's alike, or undefined.
export function clangMajor(version: string): usize | undefined {
  const m = /clang version (\d+)\./.exec(version);
  if (m === null) return undefined;
  const major = parseInt(m[1]!);
  return major === null ? undefined : (major as usize);
}

// The architecture each target's code is for, as `clang -print-targets` names it; a Windows target
// builds with llvm-mingw's own clang, so this clang isn't asked.
export function clangArch(triple: string): string | undefined {
  if (isWindows(triple)) return undefined;
  if (triple === "lambda") return "x86-64";
  if (triple === "lambda-arm64") return "aarch64";
  if (isWasm(triple)) return "wasm32";
  if (triple.startsWith("thumb")) return "thumb";
  if (triple.startsWith("riscv32")) return "riscv32";
  return triple.startsWith("x86_64") ? "x86-64" : "aarch64";
}

function install(darwin: boolean, what: string): string {
  return darwin
    ? what === "clang"
      ? "'xcode-select --install', or 'brew install llvm'"
      : `'brew install ${what}'`
    : `your package manager, as in 'apt install ${what}'`;
}

function output(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

/** @throws {Error | IoError} */
function clangFinding(darwin: boolean): Finding {
  const path = Bun.which("clang");
  if (path === null)
    return {
      ok: false,
      required: true,
      what: "clang",
      detail: `not on PATH; fishc hands its LLVM IR to clang 15 or newer: install it with ${install(darwin, "clang")}`,
    };
  const ran = spawnSync("clang", ["--version"]);
  const version = output(ran.stdout).split("\n")[0]!.trim();
  const major = clangMajor(version);
  if (ran.status !== 0 || major === undefined)
    return {
      ok: false,
      required: true,
      what: "clang",
      detail: `'clang --version' at ${path} didn't name a version; fishc needs clang 15 or newer: install it with ${install(darwin, "clang")}`,
    };
  if (major < 15)
    return {
      ok: false,
      required: true,
      what: "clang",
      detail: `${version} at ${path} is older than 15, which fishc needs: install a newer one with ${install(darwin, "clang")} and put it first on PATH`,
    };
  return {
    ok: true,
    required: true,
    what: "clang",
    detail: `${version}, at ${path}`,
  };
}

// A C program compiled, linked and run, which proves the system linker and C library work.
/** @throws {Error | IoError} */
function linkFinding(host: string): Finding {
  const dir = mkdtempSync(join(tmpdir(), "fishc-doctor-"));
  try {
    writeFileSync(
      join(dir, "hello.c"),
      '#include <stdio.h>\nint main(void) { puts("linked"); return 0; }\n',
    );
    const built = spawnSync("clang", [
      join(dir, "hello.c"),
      "-o",
      join(dir, "hello"),
    ]);
    if (built.status !== 0)
      return {
        ok: false,
        required: true,
        what: "linking",
        detail: `clang couldn't link a C program for ${host}; install the C library's headers and a linker (on Linux, 'apt install build-essential'):\n${output(built.stderr).trim()}`,
      };
    const ran = spawnSync(join(dir, "hello"), []);
    if (ran.status !== 0 || output(ran.stdout) !== "linked\n")
      return {
        ok: false,
        required: true,
        what: "linking",
        detail: `a C program clang linked for ${host} didn't run`,
      };
    return {
      ok: true,
      required: true,
      what: "linking",
      detail: `clang linked and ran a C program for ${host}`,
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function toolFinding(
  darwin: boolean,
  tool: string,
  package_: string,
  use: string,
): Finding {
  const path = Bun.which(tool);
  if (path !== null)
    return {
      ok: true,
      required: false,
      what: tool,
      detail: `${path} (${use})`,
    };
  return {
    ok: false,
    required: false,
    what: tool,
    detail: `not on PATH; only ${use} needs it: install it with ${install(darwin, package_)}`,
  };
}

// Every target but `js`, which needs no clang: what resolving it for a build says, and whether
// this clang can emit code for its architecture.
function targetFindings(
  host: string,
  sysroot: string | undefined,
  archs: Ref<string>,
): Finding[] {
  let out: Finding[] = [];
  for (const triple of TARGETS) {
    if (triple === "js") continue;
    const arch = clangArch(triple);
    if (
      arch !== undefined &&
      archs !== "" &&
      !archs.split("\n").some((l) => l.trimStart().startsWith(`${arch} `))
    ) {
      out.push({
        ok: false,
        required: false,
        what: triple,
        detail: `this clang can't emit ${arch} code; install LLVM's own clang, which emits for every architecture`,
      });
      continue;
    }
    try {
      resolveTarget(triple, sysroot);
      out.push({
        ok: true,
        required: false,
        what: triple,
        detail: triple === host ? "this machine" : "",
      });
    } catch (e) {
      out.push({
        ok: false,
        required: false,
        what: triple,
        detail: (e as { message: string }).message.replace(
          /^fishc build: /,
          "",
        ),
      });
    }
  }
  return out;
}

function line(f: Ref<Finding>): string {
  return `${f.ok ? "ok  " : f.required ? "FAIL" : "--  "}  ${f.what}${f.detail !== "" ? `: ${f.detail}` : ""}`;
}

// Prints each check and gives the exit code: 1 when a required check failed.
/** @throws {Error | IoError} */
export function doctor(sysroot: string | undefined): i64 {
  const darwin = process.platform === "darwin";
  const host = hostTriple() ?? `${process.arch}-${process.platform}`;
  const clang = clangFinding(darwin);
  const usable = clang.ok;
  let findings = [clang];
  if (usable) findings.push(linkFinding(host));
  findings.push(
    toolFinding(
      darwin,
      "ld.lld",
      "lld",
      "'--linker lld' and building for Linux or for another OS",
    ),
  );
  findings.push(toolFinding(darwin, "mold", "mold", "'--linker mold'"));
  findings.push(
    toolFinding(
      darwin,
      "llvm-ar",
      "llvm",
      "a static library for another target",
    ),
  );
  for (const f of findings) console.log(line(f));
  if (usable) {
    const archs = output(spawnSync("clang", ["-print-targets"]).stdout);
    console.log("");
    console.log(
      `targets${sysroot !== undefined ? ` (sysroot ${sysroot})` : ""}`,
    );
    for (const f of targetFindings(host, sysroot, archs)) console.log(line(f));
  }
  return findings.some((f) => f.required && !f.ok) ? 1 : 0;
}
