// Inspects the shared libraries linked into a fishc binary (otool -L on macOS, readelf -d on
// Linux) and rejects any that neither the target OS nor Formula/fishc.rb brings.
import { spawnSync } from "std:child_process";
import { readFileSync } from "std:fs";
import { basename, join } from "std:path";

// Dependencies declared in `Formula/fishc.rb` for `platform` ("darwin" or "linux") and `arch`
// ("arm64" or "x64"), respecting `on_macos`, `on_linux`, `on_arm`, and `on_intel` blocks.
export function formulaDeps(
  formulaText: string,
  platform: string,
  arch: string,
): string[] {
  let stack: string[] = [];
  let deps: string[] = [];
  let heredocEnd = "";
  for (const raw of formulaText.split("\n")) {
    const trimmed = raw.trim();
    if (heredocEnd !== "") {
      if (trimmed === heredocEnd) heredocEnd = "";
      continue;
    }
    if (trimmed === "" || trimmed.startsWith("#")) continue;
    const hd = /<<[~-]?([A-Za-z_]\w*)/.exec(trimmed);
    if (hd !== null) heredocEnd = hd[1]!;

    if (/^on_macos\s+do\b/.test(trimmed)) {
      stack.push("on_macos");
      continue;
    }
    if (/^on_linux\s+do\b/.test(trimmed)) {
      stack.push("on_linux");
      continue;
    }
    if (/^on_arm\s+do\b/.test(trimmed)) {
      stack.push("on_arm");
      continue;
    }
    if (/^on_intel\s+do\b/.test(trimmed)) {
      stack.push("on_intel");
      continue;
    }
    if (/^end(\s|$)/.test(trimmed) && stack.length > 0) {
      stack.pop();
      continue;
    }
    if (
      /\bdo(\s*\|[^|]*\|)?\s*$/.test(trimmed) ||
      /^(class|def|if|unless|case|module|begin)\b/.test(trimmed)
    ) {
      stack.push("other");
      continue;
    }

    const dep = /^depends_on\s+["']([^"']+)["'](.*)$/.exec(trimmed);
    if (dep === null) continue;
    const tail = dep[2]!;
    if (/=>\s*:(build|test)\b/.test(tail)) continue;

    let active = true;
    for (const block of stack) {
      if (block === "on_macos" && platform !== "darwin") active = false;
      else if (block === "on_linux" && platform !== "linux") active = false;
      else if (block === "on_arm" && arch !== "arm64") active = false;
      else if (block === "on_intel" && arch !== "x64") active = false;
    }
    const name = dep[1]!;
    if (active && !deps.includes(name)) deps.push(name);
  }
  return deps;
}

// Parses `otool -L <binary>` output into linked library install names, skipping header lines and
// the binary's own install name when present.
export function parseOtoolL(output: string, binaryPath: string = ""): string[] {
  const selfName = binaryPath !== "" ? basename(binaryPath) : "";
  let libs: string[] = [];
  for (const raw of output.split("\n")) {
    if (raw === "") continue;
    const isIndented = raw.startsWith("\t") || raw.startsWith(" ");
    const trimmed = raw.trim();
    if (trimmed === "") continue;
    if (!isIndented && trimmed.endsWith(":")) continue;
    const paren = trimmed.indexOf(" (");
    const lib = paren >= 0 ? trimmed.slice(0, paren).trim() : trimmed;
    if (lib === "") continue;
    if (
      binaryPath !== "" &&
      (lib === binaryPath ||
        lib === `@rpath/${selfName}` ||
        lib === `@loader_path/${selfName}` ||
        lib === `@executable_path/${selfName}`)
    ) {
      continue;
    }
    libs.push(lib);
  }
  return libs;
}

// Parses `readelf -d <binary>` output into `NEEDED` shared library sonames.
export function parseReadelfD(output: string): string[] {
  let libs: string[] = [];
  for (const raw of output.split("\n")) {
    const m = /\(NEEDED\)\s+Shared library:\s+\[([^\]]+)\]/.exec(raw);
    if (m !== null) libs.push(m[1]!);
  }
  return libs;
}

// Whether a macOS shared library install name is provided by macOS or by a Formula dependency.
export function isAllowedDarwinLib(lib: string, deps: Ref<string[]>): boolean {
  if (lib.startsWith("/usr/lib/") || lib.startsWith("/System/Library/"))
    return true;
  for (const dep of deps) {
    if (
      lib.startsWith(`/opt/homebrew/opt/${dep}/lib/`) ||
      lib.startsWith(`/opt/homebrew/Cellar/${dep}/`) ||
      lib.startsWith(`/usr/local/opt/${dep}/lib/`) ||
      lib.startsWith(`/usr/local/Cellar/${dep}/`)
    ) {
      return true;
    }
  }
  return false;
}

const LINUX_SYSTEM_LIBS = [
  "libc.so.6",
  "libm.so.6",
  "libpthread.so.0",
  "libdl.so.2",
  "librt.so.1",
  "libresolv.so.2",
  "libutil.so.1",
  "libanl.so.1",
  "libcrypt.so.1",
  "libnsl.so.1",
  "libgcc_s.so.1",
  "libstdc++.so.6",
  "libatomic.so.1",
  "libz.so.1",
  "libsqlite3.so.0",
  "linux-vdso.so.1",
  "ld.so.1",
];

// Whether a Linux `NEEDED` soname is provided by the base system or by a Formula dependency.
export function isAllowedLinuxLib(lib: string, deps: Ref<string[]>): boolean {
  if (
    lib.startsWith("ld-linux") ||
    lib.startsWith("ld-musl-") ||
    LINUX_SYSTEM_LIBS.includes(lib)
  ) {
    return true;
  }
  for (const dep of deps) {
    const at = dep.indexOf("@");
    const base = at >= 0 ? dep.slice(0, at) : dep;
    const ver = at >= 0 ? dep.slice(at + 1) : "";
    if (base === "openssl") {
      if (ver !== "") {
        if (lib === `libssl.so.${ver}` || lib === `libcrypto.so.${ver}`)
          return true;
      } else if (
        lib.startsWith("libssl.so.") ||
        lib.startsWith("libcrypto.so.")
      ) {
        return true;
      }
    } else if (base === "sqlite" || base === "sqlite3") {
      if (lib.startsWith("libsqlite3.so.")) return true;
    } else if (base === "zlib") {
      if (lib.startsWith("libz.so.")) return true;
    } else if (lib.startsWith(`lib${base}.so.`)) {
      return true;
    }
  }
  return false;
}

// Libraries in `libs` that are not allowed on `platform` given Formula dependencies `deps`.
export function unexpectedLibs(
  libs: Ref<string[]>,
  platform: string,
  deps: Ref<string[]>,
): string[] {
  let bad: string[] = [];
  for (const lib of libs) {
    const ok =
      platform === "darwin"
        ? isAllowedDarwinLib(lib, deps)
        : platform === "linux"
          ? isAllowedLinuxLib(lib, deps)
          : true;
    if (!ok) bad.push(lib.clone());
  }
  return bad;
}

// Reads `binary`'s linked libraries using `otool -L` (macOS) or `readelf -d` (Linux) and returns
// any library not provided by the OS or `Formula/fishc.rb` for `(platform, arch)`.
export function checkLinkedLibs(
  binary: string,
  root: string,
  platform: string = process.platform,
  arch: string = process.arch,
): string[] throws IoError | Error {
  const formula = readFileSync(join(root, "Formula", "fishc.rb"), "utf8");
  const deps = formulaDeps(formula, platform, arch);
  if (platform === "darwin") {
    const res = spawnSync("otool", ["-L", binary], { encoding: "utf8" });
    if (res.status !== 0)
      throw new Error(`'otool -L ${binary}' failed: ${res.stderr.trim()}`);
    const libs = parseOtoolL(res.stdout, binary);
    return unexpectedLibs(libs, platform, deps);
  }
  if (platform === "linux") {
    const res = spawnSync("readelf", ["-d", binary], { encoding: "utf8" });
    if (res.status !== 0)
      throw new Error(`'readelf -d ${binary}' failed: ${res.stderr.trim()}`);
    const libs = parseReadelfD(res.stdout);
    return unexpectedLibs(libs, platform, deps);
  }
  return [];
}
