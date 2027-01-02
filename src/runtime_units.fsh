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
  {
    name: "alloc",
    cSource: "src/runtime/prelude.c",
    fishSource: "src/runtime/fish/alloc.fsh",
    group: "optional",
    defaultBackend: "c",
    fishReady: false,
  },
];

export type RuntimeUnitCoverageEntry = {
  name: string;
  group: RuntimeUnitGroup;
  cSource: string;
  fishSource: string;
  fishInputs: string[];
  symbolPrefix: string;
  hasFishPort: boolean;
};

export type RuntimeUnitCoverageReport = {
  totalUnits: i64;
  fishPortedUnits: i64;
  cOnlyUnits: i64;
  entries: RuntimeUnitCoverageEntry[];
};

// All Fish source files (relative to sourceRoot) that contribute to compiling a Fish runtime
// unit object, used for object-cache invalidation and coverage reporting.
export function fishRuntimeUnitInputs(name: string): string[] {
  const spec = runtimeUnitSpec(name);
  if (spec === undefined) return [];
  let inputs: string[] = [spec!.fishSource];
  if (name === "alloc") {
    inputs.push("src/runtime/fish/alloc_core.fsh");
  } else if (name === "casing" || name === "strings" || name === "values") {
    inputs.push("src/runtime/fish/strings_core.fsh");
  } else if (name === "collections") {
    inputs.push("src/runtime/fish/collections_core.fsh");
  } else if (name === "executor") {
    inputs.push("src/runtime/fish/executor_core.fsh");
  } else if (name === "format") {
    inputs.push("src/runtime/fish/format_core.fsh");
  } else if (name === "fs") {
    inputs.push("src/runtime/fish/fs_core.fsh");
  } else if (name === "image" || name === "pixels") {
    inputs.push("src/runtime/fish/image_core.fsh");
  } else if (name === "json") {
    inputs.push("src/runtime/fish/json_core.fsh");
  } else if (name === "math") {
    inputs.push("src/runtime/fish/math_core.fsh");
  } else if (name === "net") {
    inputs.push("src/runtime/fish/net_core.fsh");
  } else if (name === "numbers") {
    inputs.push("src/runtime/fish/numbers_core.fsh");
  } else if (name === "process") {
    inputs.push("src/runtime/fish/process_core.fsh");
  } else if (name === "reactor") {
    inputs.push("src/runtime/fish/reactor_core.fsh");
  } else if (name === "regex") {
    inputs.push("src/runtime/fish/regex_core.fsh");
  } else if (name === "timeline") {
    inputs.push("src/runtime/fish/timeline_core.fsh");
  } else if (name === "unicode") {
    inputs.push("src/runtime/fish/unicode_core.fsh");
  } else if (name === "wasm") {
    inputs.push("src/runtime/fish/wasm_core.fsh");
    inputs.push("src/runtime/fish/wasm_decode.fsh");
    inputs.push("src/runtime/fish/wasm_exec.fsh");
  } else if (name === "zones") {
    inputs.push("src/runtime/fish/zones_core.fsh");
  }
  return inputs;
}

// Exported C-ABI symbol prefix for each runtime unit.
export function runtimeUnitSymbolPrefix(name: string): string {
  if (name === "alloc") return "fsh_fish_";
  if (name === "executor") return "fsh_fish_";
  if (name === "reactor") return "fsh_fish_reactor_";
  if (name === "fs") return "fsh_fish_fs_";
  if (name === "net") return "fsh_fish_net_";
  if (name === "process") return "fsh_fish_proc_";
  if (name === "strings") return "fsh_rt_str_";
  if (name === "casing") return "fsh_rt_str_case";
  if (name === "collections") return "fsh_rt_array_";
  if (name === "json") return "fsh_rt_json_";
  if (name === "timeline") return "fsh_rt_timeline_";
  if (name === "regex") return "fsh_rt_regex_";
  if (name === "math") return "fsh_math_";
  if (name === "unicode") return "fsh_uni_";
  if (name === "zones") return "fsh_rt_zone_";
  if (name === "pixels" || name === "image") return "fsh_rt_image_";
  if (name === "wasm") return "fsh_rt_wasm_";
  return "fsh_rt_";
}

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
        if (backend === "c") {
          for (const spec of RUNTIME_UNITS) selected.set(spec.name, "c");
          continue;
        }
        if (allowUnported) {
          for (const spec of RUNTIME_UNITS) selected.set(spec.name, "fish");
          continue;
        }
        let ported: string[] = [];
        for (const spec of RUNTIME_UNITS) {
          if (portExists(spec, options)) ported.push(spec.name);
        }
        if (ported.length === 0) {
          return {
            ok: false,
            error:
              "--runtime-unit: cannot select 'all=fish' because no runtime units have a Fish port available",
          };
        }
        for (const name of ported) selected.set(name, "fish");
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

// Returns the specs of every runtime unit that has an available Fish port under `options`.
export function availableFishRuntimeUnits(
  options?: RuntimeUnitParseOptions,
): RuntimeUnitSpec[] {
  let available: RuntimeUnitSpec[] = [];
  for (const spec of RUNTIME_UNITS) {
    if (portExists(spec, options)) available.push(spec.clone());
  }
  return available;
}

// Summarizes every registered runtime unit, its Fish source entry and companion inputs,
// exported C-ABI symbol prefix, and whether a Fish port is available under `options`.
export function runtimeUnitCoverage(
  options?: RuntimeUnitParseOptions,
): RuntimeUnitCoverageReport {
  let entries: RuntimeUnitCoverageEntry[] = [];
  let fishPorted: i64 = 0;
  let cOnly: i64 = 0;
  for (const spec of RUNTIME_UNITS) {
    const hasPort = portExists(spec, options);
    if (hasPort) {
      fishPorted += 1;
    } else {
      cOnly += 1;
    }
    entries.push({
      name: spec.name,
      group: spec.group,
      cSource: spec.cSource,
      fishSource: spec.fishSource,
      fishInputs: fishRuntimeUnitInputs(spec.name),
      symbolPrefix: runtimeUnitSymbolPrefix(spec.name),
      hasFishPort: hasPort,
    });
  }
  return {
    totalUnits: RUNTIME_UNITS.length as i64,
    fishPortedUnits: fishPorted,
    cOnlyUnits: cOnly,
    entries,
  };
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
