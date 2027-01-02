import { createHash } from "std:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { dirname } from "std:path";
import { firstNameIn } from "./layout.fsh";
import { unitText, type Unit } from "./mathlib.fsh";

// Prebuilt split-unit manifest for linking unit test binaries directly against an earlier build's
// compiled `.o` units (such as `build/fishc`), emitting `declare` stubs in place of re-emitting
// and recompiling matching functions.

export const UNIT_MANIFEST_VERSION: i64 = 1;

export type UnitManifestFlags = {
  target: string;
  release: boolean;
  debug: boolean;
  leaks: boolean;
  sanitize: string;
  panic: string;
  cc: string;
  compileFlags: string;
  layoutSeed: string;
  runtimeUnits: string;
};

export type UnitManifestSource = {
  path: string;
  sha256: string;
};

export type UnitManifestEntry = {
  name: string;
  object: string;
  defines: string[];
  unitDeps: string[];
  programDeps: string[];
};

export type UnitManifest = {
  version: i64;
  flags: UnitManifestFlags;
  sources: UnitManifestSource[];
  units: UnitManifestEntry[];
};

export type PreparedUnitInfo = {
  name: string;
  defines: string[];
  declares: string[];
};

// Strips surrounding quotes from an LLVM symbol name (`@"foo"` -> `foo`).
function symbolKey(name: string): string {
  return name.startsWith('"') && name.endsWith('"')
    ? name.slice(1, -1)
    : name;
}

// Whether a symbol is the executable's entry point, which reusable units never export.
function isEntrySymbol(k: string): boolean {
  return k === "main" || k === "fsh.main" || k === "fsh.main:ptr";
}

// Non-`main` external `define` function and external global keys in a split IR unit.
export function unitDefinedFunctions(ir: string): string[] {
  let seen = new Set<string>();
  let out: string[] = [];
  for (const line of ir.split("\n")) {
    if (
      line.startsWith("define ") &&
      !line.startsWith("define internal ") &&
      !line.startsWith("define private ")
    ) {
      const raw = firstNameIn(line);
      if (raw === undefined) continue;
      const k = symbolKey(raw!);
      if (k === "" || isEntrySymbol(k) || seen.has(k)) continue;
      seen.add(k);
      out.push(k);
      continue;
    }
    if (
      line.startsWith("@") &&
      line.includes(" = ") &&
      !line.includes(" = external ") &&
      !line.includes(" = private ") &&
      !line.includes(" = internal ")
    ) {
      const raw = firstNameIn(line);
      if (raw === undefined) continue;
      const k = symbolKey(raw!);
      if (k === "" || isEntrySymbol(k) || seen.has(k)) continue;
      seen.add(k);
      out.push(k);
    }
  }
  return out;
}

// External `declare` functions and `external` globals referenced by a split IR unit.
export function unitDeclaredSymbols(ir: string): string[] {
  let seen = new Set<string>();
  let out: string[] = [];
  for (const line of ir.split("\n")) {
    if (line.startsWith("declare ")) {
      const raw = firstNameIn(line);
      if (raw === undefined) continue;
      const k = symbolKey(raw!);
      if (k === "" || seen.has(k)) continue;
      seen.add(k);
      out.push(k);
      continue;
    }
    if (line.startsWith("@") && line.includes(" = external ")) {
      const raw = firstNameIn(line);
      if (raw === undefined) continue;
      const k = symbolKey(raw!);
      if (k === "" || seen.has(k)) continue;
      seen.add(k);
      out.push(k);
    }
  }
  return out;
}

// All defined function and non-external global keys present in an IR string.
export function irDefinedSymbols(ir: string): Set<string> {
  let out = new Set<string>();
  for (const line of ir.split("\n")) {
    if (line.startsWith("define ")) {
      const raw = firstNameIn(line);
      if (raw !== undefined) {
        const k = symbolKey(raw!);
        if (k !== "") out.add(k);
      }
      continue;
    }
    if (
      line.startsWith("@") &&
      line.includes(" = ") &&
      !line.includes(" = external ")
    ) {
      const raw = firstNameIn(line);
      if (raw !== undefined) {
        const k = symbolKey(raw!);
        if (k !== "") out.add(k);
      }
    }
  }
  return out;
}

// All defined function and non-external global keys across IR pieces (including spilled first lines).
export function irPiecesDefinedSymbols(pieces: Ref<string[]>): Set<string> {
  let out = new Set<string>();
  for (const piece of pieces) {
    for (const line of piece.split("\n")) {
      if (line.startsWith("define ")) {
        const raw = firstNameIn(line);
        if (raw !== undefined) {
          const k = symbolKey(raw!);
          if (k !== "") out.add(k);
        }
        continue;
      }
      if (
        line.startsWith("@") &&
        line.includes(" = ") &&
        !line.includes(" = external ")
      ) {
        const raw = firstNameIn(line);
        if (raw !== undefined) {
          const k = symbolKey(raw!);
          if (k !== "") out.add(k);
        }
      }
    }
  }
  return out;
}

// Pre-extracts per-unit defines and declares before `linked()` consumes the split units.
/** @throws {IoError} */
export function prepareManifestUnits(
  cached: Ref<Unit[]>,
): PreparedUnitInfo[] {
  let out: PreparedUnitInfo[] = [];
  for (const u of cached) {
    const text = unitText(u);
    out.push({
      name: u.name.clone(),
      defines: unitDefinedFunctions(text),
      declares: unitDeclaredSymbols(text),
    });
  }
  return out;
}

// Builds a `UnitManifest` from the pre-extracted unit metadata, compiled `.o` paths, source files,
// and the entry `program` unit's defined symbols.
/** @throws {IoError} */
export function finalizeUnitManifest(
  flags: UnitManifestFlags,
  sourcePaths: Ref<string[]>,
  prepared: Ref<PreparedUnitInfo[]>,
  objectByName: Ref<Map<string, string>>,
  programDefs: Ref<Set<string>>,
): UnitManifest {
  let sources: UnitManifestSource[] = [];
  let seenSources = new Set<string>();
  for (const p of sourcePaths) {
    if (p.startsWith("std:") || seenSources.has(p) || !existsSync(p)) continue;
    seenSources.add(p);
    const sha256 = createHash("sha256")
      .update(readFileSync(p))
      .digest("hex");
    sources.push({ path: p.clone(), sha256 });
  }
  let allUnitDefs = new Set<string>();
  for (const info of prepared) {
    if (info.defines.length === 0) continue;
    if (!objectByName.has(info.name)) continue;
    for (const d of info.defines) allUnitDefs.add(d);
  }
  let units: UnitManifestEntry[] = [];
  for (const info of prepared) {
    if (info.defines.length === 0) continue;
    const object = objectByName.get(info.name);
    if (object === undefined) continue;
    let ownDefs = new Set<string>();
    for (const d of info.defines) ownDefs.add(d);
    let unitDeps: string[] = [];
    let programDeps: string[] = [];
    for (const dec of info.declares) {
      if (ownDefs.has(dec)) continue;
      if (allUnitDefs.has(dec)) unitDeps.push(dec.clone());
      else if (programDefs.has(dec)) programDeps.push(dec.clone());
    }
    units.push({
      name: info.name.clone(),
      object: object!.clone(),
      defines: info.defines.clone(),
      unitDeps,
      programDeps,
    });
  }
  return {
    version: UNIT_MANIFEST_VERSION,
    flags,
    sources,
    units,
  };
}

// Writes `manifest` as JSON to `path`, creating parent directories if needed.
/** @throws {IoError} */
export function writeUnitManifest(
  path: string,
  manifest: Ref<UnitManifest>,
): void {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, `${JSON.stringify(manifest)}\n`);
}

function flagsMatch(
  a: Ref<UnitManifestFlags>,
  b: Ref<UnitManifestFlags>,
): boolean {
  return (
    a.target === b.target &&
    a.release === b.release &&
    a.debug === b.debug &&
    a.leaks === b.leaks &&
    a.sanitize === b.sanitize &&
    a.panic === b.panic &&
    a.cc === b.cc &&
    a.compileFlags === b.compileFlags &&
    a.layoutSeed === b.layoutSeed &&
    a.runtimeUnits === b.runtimeUnits
  );
}

// Loads and validates a unit manifest against `expected` flags, `.o` existence, and source file
// hashes. Returns `undefined` whenever the manifest is absent, malformed, mismatched, or stale so
// callers fall back cleanly to normal compilation.
export function loadUnitManifest(
  path: string,
  expected: Ref<UnitManifestFlags>,
): UnitManifest | undefined {
  try {
    if (!existsSync(path)) return undefined;
    const raw = readFileSync(path, "utf8");
    const parsed = JSON.parse<UnitManifest>(raw);
    if (parsed.version !== UNIT_MANIFEST_VERSION) return undefined;
    if (!flagsMatch(parsed.flags, expected)) return undefined;
    for (const s of parsed.sources) {
      if (!existsSync(s.path)) return undefined;
      const digest = createHash("sha256")
        .update(readFileSync(s.path))
        .digest("hex");
      if (digest !== s.sha256) return undefined;
    }
    for (const u of parsed.units) {
      if (!existsSync(u.object)) return undefined;
    }
    return parsed;
  } catch (_e) {
    return undefined;
  }
}

// Computes the set of manifest-defined function symbols that are link-safe for a test build whose
// IR is `testIr`: every `programDep` of a selected manifest unit must exist in `testIr`, and every
// `unitDep` must also resolve to a link-safe manifest unit.
export function linkableExternalSymbols(
  manifest: Ref<UnitManifest>,
  testIr: Ref<string[]>,
): { external: Set<string>; safeUnits: Set<usize> } {
  const testDefs = irPiecesDefinedSymbols(testIr);
  let ownerOf = new Map<string, usize>();
  for (let ui: usize = 0; ui < manifest.units.length; ui++) {
    for (const d of manifest.units[ui]!.defines) ownerOf.set(d, ui);
  }
  let safe = new Set<usize>();
  for (let ui: usize = 0; ui < manifest.units.length; ui++) {
    const u: Ref<UnitManifestEntry> = manifest.units[ui]!;
    let ok = true;
    for (const dep of u.programDeps) {
      if (!testDefs.has(dep)) {
        ok = false;
        break;
      }
    }
    if (ok) safe.add(ui);
  }
  let changed = true;
  while (changed) {
    changed = false;
    let toDrop: usize[] = [];
    for (const ui of safe) {
      const u: Ref<UnitManifestEntry> = manifest.units[ui]!;
      for (const dep of u.unitDeps) {
        const owner = ownerOf.get(dep);
        if (owner === undefined || !safe.has(owner!)) {
          toDrop.push(ui);
          break;
        }
      }
    }
    for (const ui of toDrop) {
      safe.delete(ui);
      changed = true;
    }
  }
  let external = new Set<string>();
  for (const ui of safe) {
    for (const d of manifest.units[ui]!.defines) external.add(d);
  }
  return { external, safeUnits: safe };
}

// Selects the exact manifest `.o` paths needed by the test build's remaining IR parts, closed
// transitively over `unitDeps`.
/** @throws {IoError} */
export function selectManifestObjects(
  manifest: Ref<UnitManifest>,
  safeUnits: Ref<Set<usize>>,
  testProgramIr: string,
  testCachedUnits: Ref<Unit[]>,
): string[] {
  let ownerOf = new Map<string, usize>();
  for (const ui of safeUnits) {
    for (const d of manifest.units[ui]!.defines) ownerOf.set(d, ui);
  }
  let needed = new Set<usize>();
  let work: usize[] = [];
  const consider = (ir: string): void => {
    for (const sym of unitDeclaredSymbols(ir)) {
      const owner = ownerOf.get(sym);
      if (owner !== undefined && !needed.has(owner!)) {
        needed.add(owner!);
        work.push(owner!);
      }
    }
  };
  consider(testProgramIr);
  for (const u of testCachedUnits) consider(unitText(u));
  while (work.length > 0) {
    const ui = work.pop()!;
    for (const dep of manifest.units[ui]!.unitDeps) {
      const owner = ownerOf.get(dep);
      if (owner !== undefined && !needed.has(owner!)) {
        needed.add(owner!);
        work.push(owner!);
      }
    }
  }
  let objects: string[] = [];
  for (let ui: usize = 0; ui < manifest.units.length; ui++) {
    if (needed.has(ui)) objects.push(manifest.units[ui]!.object.clone());
  }
  return objects;
}
