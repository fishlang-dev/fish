import { existsSync } from "std:fs";
import { join } from "std:path";

// Per-unit runtime backend selection: chooses the C original or the Fish port for each runtime
// unit independently, so units can be migrated and differential-tested one at a time.

export type RuntimeBackend = "c" | "fish";

export type RuntimeUnitGroup = "core" | "optional";

export type RuntimeUnitSpec = {
  name: string;
  cSource: string;
  fishSource: string;
  group: RuntimeUnitGroup;
  defaultBackend: RuntimeBackend;
  fishReady: boolean;
};

export type RuntimeUnitOverride = {
  unit: string;
  backend: RuntimeBackend;
};

export type RuntimeUnitParseOptions = {
  // Explicit set of unit names that have a Fish port available. When set, overrides disk lookup.
  availableFishPorts?: Set<string>;
  // Repository or installation root used to check whether `spec.fishSource` exists on disk.
  sourceRoot?: string;
  // When true, allows selecting `fish` even when no Fish port exists yet for that unit.
  allowUnported?: boolean;
};

export type ParseRuntimeUnitsResult =
  { ok: true; overrides: RuntimeUnitOverride[] } | { ok: false; error: string };

function unitSpec(
  name: string,
  group: RuntimeUnitGroup,
  defaultBackend: RuntimeBackend = "c",
  fishReady = false,
): RuntimeUnitSpec {
  return {
    name,
    cSource: `src/runtime/${name}.c`,
    fishSource: `src/runtime/fish/${name}.fsh`,
    group,
    defaultBackend,
    fishReady,
  };
}

// All switchable runtime units in link/concatenation order. Core units are compiled into the
// primary runtime object; optional units are compiled into separate objects only when called.
export const RUNTIME_UNITS: RuntimeUnitSpec[] = [
  unitSpec("prelude", "core"),
  unitSpec("strings", "core"),
  unitSpec("profile", "core"),
  unitSpec("collections", "core"),
  unitSpec("sim_fs", "core"),
  unitSpec("values", "core"),
  unitSpec("numbers", "core"),
  unitSpec("json", "core"),
  unitSpec("process", "core"),
  unitSpec("format", "core"),
  unitSpec("casing", "core"),
  unitSpec("timeline", "core"),
  unitSpec("tasks", "core"),
  unitSpec("sync", "core"),
  unitSpec("signals", "core"),
  unitSpec("reactor", "core"),
  unitSpec("fs", "core"),
  unitSpec("child", "core"),
  unitSpec("pty", "core"),
  unitSpec("net", "core"),
  unitSpec("inspector", "core"),
  unitSpec("start", "core"),
  unitSpec("regex", "core"),
  {
    name: "math",
    cSource: "src/runtime/math.cpp",
    fishSource: "src/runtime/fish/math.fsh",
    group: "core",
    defaultBackend: "c",
    fishReady: false,
  },
  unitSpec("unicode", "optional"),
  unitSpec("zones", "optional"),
  unitSpec("tls", "optional"),
  unitSpec("zlib", "optional"),
  unitSpec("brotli", "optional"),
  unitSpec("zstd", "optional"),
  unitSpec("pixels", "optional"),
  unitSpec("image", "optional"),
  unitSpec("wasm", "optional"),
  unitSpec("sqlite", "optional"),
  {
    name: "executor",
    cSource: "src/runtime/tasks.c",
    fishSource: "src/runtime/fish/executor.fsh",
    group: "optional",
    defaultBackend: "c",
    fishReady: false,
  },
];

export function runtimeUnitNames(): string[] {
  let names: string[] = [];
  for (const spec of RUNTIME_UNITS) names.push(spec.name);
  return names;
}

export function runtimeUnitSpec(name: string): RuntimeUnitSpec | undefined {
  for (const spec of RUNTIME_UNITS) {
    if (spec.name === name) return spec.clone();
  }
  return undefined;
}

export function isKnownRuntimeUnit(name: string): boolean {
  return runtimeUnitSpec(name) !== undefined;
}

export function copyRuntimeUnitOverrides(
  overrides: Ref<RuntimeUnitOverride[]>,
): RuntimeUnitOverride[] {
  let copied: RuntimeUnitOverride[] = [];
  for (const item of overrides)
    copied.push({ unit: item.unit, backend: item.backend });
  return copied;
}

function portExists(
  spec: Ref<RuntimeUnitSpec>,
  options: Ref<RuntimeUnitParseOptions | undefined>,
): boolean {
  if (options !== undefined && options!.availableFishPorts !== undefined)
    return options!.availableFishPorts!.has(spec.name);
  if (spec.fishReady) return true;
  if (options !== undefined && options!.sourceRoot !== undefined)
    return existsSync(join(options!.sourceRoot!, spec.fishSource));
  return false;
}

// Whether a Fish port exists for `spec` according to `options` (explicit set, built-in readiness,
// or an existing file under `sourceRoot`).
export function hasFishRuntimePort(
  spec: Ref<RuntimeUnitSpec>,
  options?: RuntimeUnitParseOptions,
): boolean {
  return portExists(spec, options);
}

// Canonicalizes overrides into sorted, deduplicated non-default entries.
export function canonicalizeRuntimeUnitOverrides(
  selected: Ref<Map<string, RuntimeBackend>>,
): RuntimeUnitOverride[] {
  let overrides: RuntimeUnitOverride[] = [];
  for (const spec of RUNTIME_UNITS) {
    const chosen = selected.get(spec.name) ?? spec.defaultBackend;
    if (chosen !== spec.defaultBackend)
      overrides.push({ unit: spec.name, backend: chosen });
  }
  overrides.sort((a, b) => (a.unit < b.unit ? -1 : a.unit > b.unit ? 1 : 0));
  return overrides;
}

// Parses repeatable or comma-separated `--runtime-unit <unit>=<c|fish>` arguments (including
// `all=c` and `all=fish`), validating unit names, backends, and Fish port availability.
export function parseRuntimeUnitFlags(
  raw: Ref<string[]>,
  options?: RuntimeUnitParseOptions,
): ParseRuntimeUnitsResult {
  const allowUnported =
    options !== undefined && options!.allowUnported === true;
  let selected = new Map<string, RuntimeBackend>();
  for (const arg of raw) {
    const entries = arg.split(",");
    for (const piece of entries) {
      const entry = piece.trim();
      if (entry === "")
        return {
          ok: false,
          error:
            "--runtime-unit expects <unit>=<c|fish> (or a comma-separated list), got an empty entry",
        };
      const eq = entry.indexOf("=");
      if (eq <= 0 || eq === (entry.length as i64) - 1)
        return {
          ok: false,
          error: `--runtime-unit expects <unit>=<c|fish>, got '${entry}'`,
        };
      const unit = entry.slice(0, eq).trim();
      const rawBackend = entry.slice(eq + 1).trim();
      if (unit === "" || rawBackend === "")
        return {
          ok: false,
          error: `--runtime-unit expects <unit>=<c|fish>, got '${entry}'`,
        };
      if (rawBackend !== "c" && rawBackend !== "fish")
        return {
          ok: false,
          error: `--runtime-unit: unknown backend '${rawBackend}' for '${unit}'; expected 'c' or 'fish'`,
        };
      const backend: RuntimeBackend = rawBackend === "fish" ? "fish" : "c";
      if (unit === "all") {
        if (backend === "fish" && !allowUnported) {
          let missing: string[] = [];
          for (const spec of RUNTIME_UNITS) {
            if (!portExists(spec, options)) missing.push(spec.name);
          }
          if (missing.length > 0) {
            const preview =
              missing.length <= 5
                ? missing.join(", ")
                : `${missing.slice(0, 5).join(", ")} (and ${missing.length - 5} more)`;
            return {
              ok: false,
              error: `--runtime-unit: cannot select 'all=fish' because ${missing.length} unit(s) have no Fish port yet: ${preview}`,
            };
          }
        }
        for (const spec of RUNTIME_UNITS) selected.set(spec.name, backend);
        continue;
      }
      const spec = runtimeUnitSpec(unit);
      if (spec === undefined)
        return {
          ok: false,
          error: `--runtime-unit: unknown runtime unit '${unit}'; valid units are: all, ${runtimeUnitNames().join(", ")}`,
        };
      if (backend === "fish" && !allowUnported && !portExists(spec!, options))
        return {
          ok: false,
          error: `--runtime-unit: unit '${unit}' has no Fish port yet (expected ${spec!.fishSource})`,
        };
      selected.set(unit, backend);
    }
  }
  return {
    ok: true,
    overrides: canonicalizeRuntimeUnitOverrides(selected),
  };
}

// Resolves the active backend for `name` given `overrides`, falling back to its registry default.
export function resolveRuntimeUnitBackend(
  name: string,
  overrides: Ref<RuntimeUnitOverride[]>,
): RuntimeBackend {
  for (const item of overrides) {
    if (item.unit === name) return item.backend;
  }
  const spec = runtimeUnitSpec(name);
  return spec === undefined ? "c" : spec!.defaultBackend;
}

// Resolves the effective backend for every registered runtime unit.
export function resolveAllRuntimeUnits(
  overrides: Ref<RuntimeUnitOverride[]>,
): Map<string, RuntimeBackend> {
  let resolved = new Map<string, RuntimeBackend>();
  for (const spec of RUNTIME_UNITS)
    resolved.set(spec.name, resolveRuntimeUnitBackend(spec.name, overrides));
  return resolved;
}

// Returns the specs of all units whose active backend is "fish", in registry order.
export function fishRuntimeUnits(
  overrides: Ref<RuntimeUnitOverride[]>,
): RuntimeUnitSpec[] {
  let active: RuntimeUnitSpec[] = [];
  for (const spec of RUNTIME_UNITS) {
    if (resolveRuntimeUnitBackend(spec.name, overrides) === "fish")
      active.push(spec.clone());
  }
  return active;
}

// Stable, canonical cache key for active non-default overrides (empty string when all units use
// their default backend). Order-independent so equivalent flag sets share one cache entry.
export function runtimeUnitCacheKey(
  overrides: Ref<RuntimeUnitOverride[]>,
): string {
  let selected = new Map<string, RuntimeBackend>();
  for (const item of overrides) selected.set(item.unit, item.backend);
  const canonical = canonicalizeRuntimeUnitOverrides(selected);
  if (canonical.length === 0) return "";
  let parts: string[] = [];
  for (const item of canonical) parts.push(`${item.unit}=${item.backend}`);
  return parts.join(",");
}
