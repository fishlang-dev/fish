// Shared cache helper for unit tests that build child programs with `FISHC`.
// Reuses the golden runner's generation directory and entry format (`tests/goldencache.fsh`)
// so an unchanged child program is built once per compiler, clang version, flags and inputs.
// Tests of build behaviour itself (the cache, flags, errors, watch) opt out with `noCache: true`
// or `FISH_NO_UNIT_CACHE=1`.
import { spawnSync } from "std:child_process";
import {
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { basename, dirname, join } from "std:path";
import {
  buildKey,
  cacheable,
  generation,
  keep,
  keptBinary,
  keptBuild,
} from "../goldencache.fsh";
import { binaryName, type Outcome, type Program } from "../harness.fsh";

// Options controlling a cached child build.
export type ChildBuildOptions = {
  // Extra arguments passed to `fishc build` (for example `["--release"]`, `["--heap-profile"]`).
  flags?: string[];
  // Logical program name used in the cache key and kept binary name.
  name?: string;
  // When true, hash every file under the program directory; auto-detected when omitted.
  directory?: boolean;
  // Bypass the golden cache and invoke `FISHC` directly.
  noCache?: boolean;
  // Explicit destination path for the built binary when a caller needs it at a fixed path.
  out?: string;
  // Override the compiler binary (defaults to `process.env.FISHC ?? "fishc"`).
  fishc?: string;
  // Working directory for `fishc build` (defaults to the program directory).
  cwd?: string;
};

// What a child build produced, including whether the golden cache served it.
export type ChildBuildResult = {
  code: i64;
  out: string;
  err: string;
  binary: string;
  hit: boolean;
  cacheable: boolean;
};

// Whether unit child-build caching is disabled by option or environment.
export function unitCacheDisabled(noCache?: boolean): boolean {
  if (noCache === true) return true;
  const env = process.env.FISH_NO_UNIT_CACHE ?? "";
  return env !== "" && env !== "0";
}

// Whether a flag set produces a single executable binary at `-o` that can be kept.
function cacheableFlags(flags: Ref<string[]>): boolean {
  for (let i: usize = 0; i < flags.length; i++) {
    const f = flags[i]!;
    if (
      f === "--emit-llvm" ||
      f === "--watch" ||
      f === "--addon" ||
      f === "--mobile" ||
      f === "--python" ||
      f === "--portable" ||
      f === "--lib" ||
      f.startsWith("--lib=") ||
      f === "--check" ||
      f === "--timings" ||
      f === "--target=js" ||
      f === "--target=browser"
    ) {
      return false;
    }
    if (f === "--target" && i + 1 < flags.length) {
      const target = flags[i + 1]!;
      if (target === "js" || target === "browser") return false;
    }
  }
  return true;
}

// Whether every file under `dir` is a regular file or directory avoiding escaping paths (`../`)
// and `import.meta`. Non-regular entries (FIFOs, sockets, symlinks, device nodes) return false
// without opening them so `readFileSync` never blocks or follows external links.
function directoryCacheable(dir: string): boolean {
  try {
    const decoder = new TextDecoder();
    const names = readdirSync(dir);
    for (const name of names) {
      const full = join(dir, name);
      const st = lstatSync(full);
      if (st.isDirectory()) {
        if (!directoryCacheable(full)) return false;
      } else if (st.isFile()) {
        const text = decoder.decode(readFileSync(full));
        if (
          text.includes('"../') ||
          text.includes("'../") ||
          text.includes("import.meta")
        ) {
          return false;
        }
      } else {
        return false;
      }
    }
    return true;
  } catch (_e) {
    return false;
  }
}

// Detects whether `entry` is a directory program or lives beside other files (such as helper
// modules or `fish.toml`) that should be included in the build key.
function isDirectoryBuild(
  entry: string,
  dir: string,
  outPath: string,
  entryIsDir: boolean,
  explicit?: boolean,
): boolean {
  if (entryIsDir) return true;
  if (explicit !== undefined) return explicit!;
  try {
    const entryBase = basename(entry);
    const ignoreOut =
      outPath !== "" && dirname(outPath) === dir ? basename(outPath) : "";
    for (const name of readdirSync(dir)) {
      if (name === entryBase) continue;
      if (ignoreOut !== "" && name === ignoreOut) continue;
      return true;
    }
  } catch (_e) {}
  return false;
}

// The clang version string as `tests/run.fsh` keys generations by, or "" if clang can't be run.
function clangVersion(): string {
  const res = spawnSync("clang", ["--version"]);
  if (res.error !== null || (res.status ?? -1) !== 0) return "";
  return new TextDecoder().decode(res.stdout);
}

// Copies `src` to `dest`, creating parent directories when needed.
function copyBinary(src: string, dest: string): void throws IoError {
  mkdirSync(dirname(dest), { recursive: true });
  copyFileSync(src, dest);
}

// Builds `entry` (a `.fsh` file or a package/program directory) via `FISHC`, reusing the golden
// cache when cacheable and not opted out. On a cache hit, `FISHC` is not invoked.
export function cachedBuild(
  entry: string,
  options?: ChildBuildOptions,
): ChildBuildResult {
  const fishcBin = options?.fishc ?? (process.env.FISHC ?? "fishc");
  const flags: string[] = options?.flags ?? [];
  const requestedOut = options?.out ?? "";
  let entryIsDir = false;
  try {
    entryIsDir = statSync(entry).isDirectory();
  } catch (_e) {
    entryIsDir = false;
  }
  const dir = entryIsDir ? entry : dirname(entry);
  const buildCwd = options?.cwd ?? dir;
  const hasManifest = existsSync(join(dir, "fish.toml"));
  const passFile = !entryIsDir || !hasManifest;
  const entryFile = entryIsDir
    ? existsSync(join(dir, "main.fsh"))
      ? join(dir, "main.fsh")
      : join(dir, "fish.toml")
    : entry;
  const entryArg = entryIsDir
    ? "main.fsh"
    : buildCwd === dir
      ? basename(entry)
      : entry;

  const isDir = isDirectoryBuild(
    entry,
    dir,
    requestedOut,
    entryIsDir,
    options?.directory,
  );

  let entrySrc = "";
  if (!isDir) {
    try {
      entrySrc = readFileSync(entryFile, "utf8");
    } catch (_e) {
      entrySrc = "";
    }
  }

  let rawName = options?.name ?? (isDir ? basename(dir) : basename(entryFile));
  if (rawName.endsWith(".fsh")) {
    rawName = rawName.slice(0, (rawName.length as i64) - 4);
  }
  if (rawName === "") rawName = "main";
  const progName = isDir ? `unit_${rawName}` : `unit_${rawName}.fsh`;

  const sourceCacheable = isDir ? directoryCacheable(dir) : cacheable(entrySrc);
  let canCache =
    !unitCacheDisabled(options?.noCache) &&
    cacheableFlags(flags) &&
    sourceCacheable;

  const program: Program = {
    name: progName,
    label: basename(entryFile),
    file: entryFile,
    src: isDir ? "" : entrySrc,
    problem: "",
  };

  let entryDir = "";
  let keptBin = "";
  if (canCache) {
    const clang = clangVersion();
    if (clang === "") {
      canCache = false;
    } else {
      try {
        const genDir = generation(fishcBin, clang);
        let keyFlags: string[] = ["build", passFile ? basename(entryFile) : "."];
        for (const f of flags) keyFlags.push(f.clone());
        entryDir = join(genDir, buildKey(keyFlags, program));
        keptBin = keptBinary(entryDir, program);
      } catch (_e) {
        canCache = false;
        entryDir = "";
        keptBin = "";
      }
    }
  }

  if (canCache && entryDir !== "") {
    const hit = keptBuild(entryDir);
    if (hit !== undefined && hit!.exitCode === 0 && existsSync(keptBin)) {
      let binary = keptBin;
      if (requestedOut !== "") {
        try {
          copyBinary(keptBin, requestedOut);
          binary = requestedOut;
        } catch (e) {
          assert(false, `can't copy cached binary to ${requestedOut}: ${e.message}`);
        }
      }
      return {
        code: hit!.exitCode,
        out: hit!.stdout,
        err: hit!.stderr,
        binary,
        hit: true,
        cacheable: true,
      };
    }
  }

  let stageTmp = "";
  let buildOut = requestedOut !== "" ? requestedOut : join(dir, binaryName(rawName));
  if (canCache && entryDir !== "") {
    try {
      stageTmp = mkdtempSync(join(tmpdir(), "fish-unit-build-"));
      buildOut = join(stageTmp, binaryName(program.name));
    } catch (_e) {
      stageTmp = "";
      canCache = false;
    }
  }

  let buildArgs: string[] = ["build"];
  if (passFile) buildArgs.push(entryArg);
  if (buildOut !== "") {
    buildArgs.push("-o");
    buildArgs.push(buildOut);
  }
  for (const f of flags) buildArgs.push(f.clone());

  const run = spawnSync(fishcBin, buildArgs, { cwd: buildCwd });
  if (run.error !== null) {
    if (stageTmp !== "") {
      try {
        rmSync(stageTmp, { recursive: true, force: true });
      } catch (_e) {}
    }
    assert(false, `can't run ${fishcBin}: ${run.error!.message}`);
  }
  const decoder = new TextDecoder();
  const code = run.status ?? -1;
  const sig = run.signal ?? "";
  const outText = decoder.decode(run.stdout);
  const errText = decoder.decode(run.stderr);

  let finalBinary = code === 0 && sig === "" && existsSync(buildOut) ? buildOut : "";

  if (canCache && entryDir !== "") {
    if (code === 0 && sig === "" && existsSync(buildOut)) {
      const builtOutcome: Outcome = {
        failed: false,
        printed: "",
        warnings: [],
        notes: [],
        stdout: outText.clone(),
        stderr: errText.clone(),
        exitCode: code,
        signal: sig,
        timedOut: false,
      };
      keep(entryDir, builtOutcome, buildOut, program);
      if (existsSync(keptBin)) {
        if (requestedOut !== "") {
          try {
            copyBinary(keptBin, requestedOut);
            finalBinary = requestedOut;
          } catch (e) {
            assert(false, `can't copy cached binary to ${requestedOut}: ${e.message}`);
          }
        } else {
          finalBinary = keptBin;
        }
        if (stageTmp !== "") {
          try {
            rmSync(stageTmp, { recursive: true, force: true });
          } catch (_e) {}
        }
      } else if (requestedOut !== "") {
        try {
          copyBinary(buildOut, requestedOut);
          finalBinary = requestedOut;
        } catch (e) {
          assert(false, `can't copy built binary to ${requestedOut}: ${e.message}`);
        }
        if (stageTmp !== "") {
          try {
            rmSync(stageTmp, { recursive: true, force: true });
          } catch (_e) {}
        }
      }
    } else if (stageTmp !== "") {
      try {
        rmSync(stageTmp, { recursive: true, force: true });
      } catch (_e) {}
    }
  }

  return {
    code,
    out: outText,
    err: errText,
    binary: finalBinary,
    hit: false,
    cacheable: canCache,
  };
}

// Writes `source` to `<dir>/<name>.fsh` and builds it through `cachedBuild`.
export function cachedBuildSource(
  dir: string,
  name: string,
  source: string,
  options?: ChildBuildOptions,
): ChildBuildResult {
  const program = join(dir, `${name}.fsh`);
  try {
    writeFileSync(program, source);
  } catch (e) {
    assert(false, `can't write ${program}: ${e.message}`);
  }
  const opts: ChildBuildOptions = {
    flags: options?.flags,
    name: options?.name ?? name,
    directory: options?.directory,
    noCache: options?.noCache,
    out: options?.out,
    fishc: options?.fishc,
    cwd: options?.cwd,
  };
  return cachedBuild(program, opts);
}
