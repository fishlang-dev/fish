// Native TypeScript npm package probing and lockfile orchestration.
// Probes whether an installed npm package's shipped TypeScript source passes Fish's checker
// cleanly, records `mode = "native"` or `mode = "js"` in `fish.lock`, and keeps the JS engine
// as the fallback when checking fails.
import { readFileSync, realpathSync } from "std:fs";
import { relative, resolve } from "std:path";
import { expanded, sourced } from "./analysis.fsh";
import { check } from "./check.fsh";
import {
  newCompilation,
  newSession,
  type NpmNativeProbeOutcome,
} from "./compilation.fsh";
import { CompileError, copyNames, formatError } from "./diag.fsh";
import { load, type Loaded } from "./modules.fsh";
import {
  discoverNpmTsForSpecifier,
  lookupNpmNativeLock,
  npmSourceDigest,
  writeNpmNativeLock,
  type NpmCompileMode,
  type NpmNativeRecord,
  type NpmTsEntry,
} from "./npm_native_lock.fsh";
import type { Stmt } from "./parser.fsh";

export {
  discoverNpmTsEntry,
  discoverNpmTsForSpecifier,
  findNpmPackageRoot,
  insideTsFile,
  isTsSourceFile,
  lookupNpmNativeLock,
  npmLockRootFor,
  npmSourceDigest,
  readNpmNativeLocks,
  splitNpmSpecifier,
  writeNpmNativeLock,
  type NpmCompileMode,
  type NpmNativeLookup,
  type NpmNativeRecord,
  type NpmTsEntry,
} from "./npm_native_lock.fsh";

// Result of probing an npm package's TypeScript source entry with Fish's checker.
export type NpmNativeProbeResult = {
  ok: boolean;
  mode: NpmCompileMode;
  entryFile: string;
  sourceEntry: string;
  sourceDigest: string;
  error?: string;
};

function realOr(path: string): string {
  try {
    return realpathSync(path);
  } catch (_e) {
    return resolve(path);
  }
}

// Probes whether the TypeScript source at `entryFile` inside `packageDir` loads, expands, and
// passes Fish's checker cleanly in module mode (no `main` required).
export function probeNpmTsNative(
  entryFile: string,
  packageDir: string,
  sourceEntry?: string,
): NpmNativeProbeResult {
  const realDir = realOr(packageDir);
  const realEntry = realOr(entryFile);
  const relEntry =
    sourceEntry ?? relative(realDir, realEntry).replaceAll("\\", "/");
  const digest = npmSourceDigest(realDir);

  let text: string;
  try {
    text = readFileSync(realEntry, "utf8");
  } catch (e) {
    return {
      ok: false,
      mode: "js",
      entryFile: realEntry,
      sourceEntry: relEntry,
      sourceDigest: digest,
      error: e.message,
    };
  }

  let session = newSession();
  session.locking = { locked: true, offline: true };
  session.moveWorkers = 1;
  session.checkCache = false;
  session.comptimeCache = false;
  session.nativeNpmRoots = [realDir];
  let compilation = newCompilation(session);

  let loaded: Loaded;
  try {
    loaded = load(compilation, realEntry, text, undefined, []);
  } catch (e) {
    const msg =
      e instanceof CompileError
        ? formatError(e, realEntry, text)
        : e.message;
    return {
      ok: false,
      mode: "js",
      entryFile: realEntry,
      sourceEntry: relEntry,
      sourceDigest: digest,
      error: msg,
    };
  }

  // If loading the TS package pulled in any JS-engine npm fallback, treat it as needing the engine.
  if (loaded.packages.length > 0) {
    return {
      ok: false,
      mode: "js",
      entryFile: realEntry,
      sourceEntry: relEntry,
      sourceDigest: digest,
      error: `package '${relEntry}' imports JS-engine dependency '${loaded.packages[0]!.specifier}'`,
    };
  }

  let program: Stmt[];
  try {
    program = expanded(compilation, loaded, false);
  } catch (e) {
    const msg =
      e instanceof CompileError
        ? formatError(
            sourced(e, copyNames(compilation.names), loaded.sources),
            realEntry,
            text,
          )
        : e.message;
    return {
      ok: false,
      mode: "js",
      entryFile: realEntry,
      sourceEntry: relEntry,
      sourceDigest: digest,
      error: msg,
    };
  }

  try {
    check(compilation, program, false, false, true);
  } catch (e) {
    const msg =
      e instanceof CompileError
        ? formatError(
            sourced(e, undefined, loaded.sources),
            realEntry,
            text,
          )
        : e.message;
    return {
      ok: false,
      mode: "js",
      entryFile: realEntry,
      sourceEntry: relEntry,
      sourceDigest: digest,
      error: msg,
    };
  }

  return {
    ok: true,
    mode: "native",
    entryFile: realEntry,
    sourceEntry: relEntry,
    sourceDigest: digest,
  };
}

// Session hook callback installed on compiler sessions so module loading can probe uncached
// TS-source npm packages without a module cycle between `modules.fsh` and `check.fsh`.
export function runNpmNativeProbe(
  entryFile: string,
  packageDir: string,
): NpmNativeProbeOutcome {
  const res = probeNpmTsNative(entryFile, packageDir);
  if (res.ok) return { ok: true };
  return { ok: false, error: res.error };
}

// Discovers an npm package's TS source for `specifier`, consults `fish.lock` in `rootDir`,
// probes with Fish's checker if missing or stale, and records the decision in `fish.lock`.
// Under `locked = true`, never probes or writes `fish.lock` when the entry is missing or stale.
/** @throws {Error | IoError} */
export function resolveAndRecordNpmNative(
  rootDir: string,
  fromFile: string,
  specifier: string,
  locked = false,
): { entry: NpmTsEntry; record: NpmNativeRecord; probed: boolean } | undefined {
  const entry = discoverNpmTsForSpecifier(fromFile, specifier);
  if (entry === undefined) return undefined;
  const digest = npmSourceDigest(entry.packageDir);
  const looked = lookupNpmNativeLock(rootDir, entry.packageName, digest);
  if (looked.status === "valid")
    return { entry, record: looked.record, probed: false };
  if (locked) return undefined;
  const probe = probeNpmTsNative(
    entry.entryFile,
    entry.packageDir,
    entry.sourceEntry,
  );
  const record: NpmNativeRecord = {
    name: entry.packageName,
    version: entry.version,
    mode: probe.mode,
    sourceEntry: entry.sourceEntry,
    sourceDigest: digest,
  };
  if (entry.subpath === "") writeNpmNativeLock(rootDir, record);
  return { entry, record, probed: true };
}
