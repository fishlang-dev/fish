// Pure helpers for generating and checking Fish runtime bindings from `src/runtime/fish_rt_abi.h`
// using `fishc bind c`. Keeps header parsing, unit filtering, CLI flag parsing, and statistics
// deterministic and testable without invoking the compiler binary.
import {
  isKnownRuntimeUnit,
  RUNTIME_UNITS,
  runtimeUnitNames,
  type RuntimeUnitParseOptions,
} from "../src/runtime_units.fsh";

export type UnitSection = {
  unit: string;
  lines: string[];
  declCount: i64;
};

export type ParsedAbiHeader = {
  preamble: string[];
  epilogue: string[];
  sections: UnitSection[];
};

export type ParseHeaderResult =
  { ok: true; header: ParsedAbiHeader } | { ok: false; error: string };

export type ResolveExcludedResult =
  { ok: true; excluded: Set<string> } | { ok: false; error: string };

export type FilterHeaderResult =
  | {
      ok: true;
      headerText: string;
      includedUnits: string[];
      excludedUnits: string[];
      totalDecls: i64;
    }
  | { ok: false; error: string };

export type UnitStat = {
  unit: string;
  declCount: i64;
  excluded: boolean;
};

export type RtBindOptions = {
  check: boolean;
  stats: boolean;
  fishc: string | undefined;
  header: string | undefined;
  out: string | undefined;
  excludeUnits: string[];
  autoExcludeFish: boolean;
};

export type ParseCliResult =
  { ok: true; options: RtBindOptions } | { ok: false; error: string };

// Parses a runtime unit section marker comment of the form `/* unit: <name> */`.
export function parseUnitMarker(line: string): string | undefined {
  const trimmed = line.trim();
  if (!trimmed.startsWith("/*") || !trimmed.endsWith("*/")) return undefined;
  const inner = trimmed.slice(2, (trimmed.length as i64) - 2).trim();
  if (!inner.startsWith("unit:")) return undefined;
  const name = inner.slice(5).trim();
  if (name === "") return undefined;
  return name;
}

// Counts C function prototype declarations (`fsh_rt_*`) in a section, handling both single-line
// and multi-line prototypes terminated by `;`.
export function countPrototypeDecls(lines: Ref<string[]>): i64 {
  let count: i64 = 0;
  let stmt = "";
  for (let i: usize = 0; i < lines.length; i++) {
    const trimmed = lines[i]!.trim();
    if (
      trimmed === "" ||
      trimmed.startsWith("//") ||
      trimmed.startsWith("/*") ||
      trimmed.startsWith("*") ||
      trimmed.startsWith("#")
    ) {
      continue;
    }
    stmt = stmt === "" ? trimmed : `${stmt} ${trimmed}`;
    if (stmt.includes(";")) {
      const parts = stmt.split(";");
      for (let j: usize = 0; j + 1 < parts.length; j++) {
        const piece = parts[j]!.trim();
        if (piece.includes("fsh_rt_") && piece.includes("(")) count++;
      }
      stmt = parts[parts.length - 1]!.trim();
    }
  }
  return count;
}

// Returns true when `trimmed` opens a C preprocessor conditional (`#if`, `#ifdef`, `#ifndef`).
function isPreprocessorIf(trimmed: string): boolean {
  if (!trimmed.startsWith("#")) return false;
  const rest = trimmed.slice(1).trim();
  return (
    rest === "if" ||
    rest.startsWith("if ") ||
    rest.startsWith("if(") ||
    rest.startsWith("ifdef ") ||
    rest.startsWith("ifndef ")
  );
}

// Returns true when `trimmed` closes a C preprocessor conditional (`#endif`).
function isPreprocessorEndif(trimmed: string): boolean {
  if (!trimmed.startsWith("#")) return false;
  const rest = trimmed.slice(1).trim();
  return (
    rest === "endif" || rest.startsWith("endif ") || rest.startsWith("endif/")
  );
}

// Parses a consolidated runtime ABI header into preamble, unit sections, and `#endif` epilogue.
// Tracks `#if`/`#ifdef`/`#ifndef` nesting so nested conditionals inside a unit section do not
// end the section early. Rejects unknown runtime unit names and duplicate unit sections.
export function parseAbiHeader(text: string): ParseHeaderResult {
  const rawLines = text.replaceAll("\r\n", "\n").split("\n");
  let preamble: string[] = [];
  let epilogue: string[] = [];
  let sections: UnitSection[] = [];
  let seenUnits = new Set<string>();

  let currentUnit: string | undefined = undefined;
  let currentLines: string[] = [];
  let inEpilogue = false;
  let ppDepth: i64 = 0;

  for (let i: usize = 0; i < rawLines.length; i++) {
    const line = rawLines[i]!;
    if (inEpilogue) {
      epilogue.push(line);
      continue;
    }

    const trimmed = line.trim();
    const marker = parseUnitMarker(line);
    if (marker !== undefined) {
      const unitName = marker!;
      if (!isKnownRuntimeUnit(unitName)) {
        return {
          ok: false,
          error: `unknown runtime unit '${unitName}' in header marker; valid units are: ${runtimeUnitNames().join(", ")}`,
        };
      }
      if (seenUnits.has(unitName)) {
        return {
          ok: false,
          error: `duplicate runtime unit section '${unitName}' in header`,
        };
      }
      if (currentUnit !== undefined) {
        const declCount = countPrototypeDecls(currentLines);
        sections.push({
          unit: currentUnit!,
          lines: currentLines,
          declCount,
        });
        currentLines = [];
      }
      seenUnits.add(unitName);
      currentUnit = unitName;
      continue;
    }

    if (isPreprocessorIf(trimmed)) {
      ppDepth++;
    } else if (isPreprocessorEndif(trimmed)) {
      if (ppDepth > 0) ppDepth--;
      if (currentUnit !== undefined && ppDepth === 0) {
        const declCount = countPrototypeDecls(currentLines);
        sections.push({
          unit: currentUnit!,
          lines: currentLines,
          declCount,
        });
        currentUnit = undefined;
        currentLines = [];
        inEpilogue = true;
        epilogue.push(line);
        continue;
      }
    }

    if (currentUnit === undefined) preamble.push(line);
    else currentLines.push(line);
  }

  if (currentUnit !== undefined) {
    const declCount = countPrototypeDecls(currentLines);
    sections.push({
      unit: currentUnit!,
      lines: currentLines,
      declCount,
    });
  }

  if (sections.length === 0) {
    return {
      ok: false,
      error: "header contains no '/* unit: <name> */' runtime unit sections",
    };
  }

  return {
    ok: true,
    header: { preamble, epilogue, sections },
  };
}

// Resolves the complete set of excluded runtime units from explicit `--exclude-unit` flags and
// (when `autoExcludeFish` is true) units whose default backend has switched to Fish, or units
// explicitly listed in `options.availableFishPorts`. Opt-in Fish port files on disk whose
// `defaultBackend` is still `"c"` are not auto-excluded.
export function resolveExcludedUnits(
  explicitExcluded: Ref<string[]>,
  autoExcludeFish: boolean,
  options?: RuntimeUnitParseOptions,
): ResolveExcludedResult {
  let excluded = new Set<string>();
  for (let i: usize = 0; i < explicitExcluded.length; i++) {
    const unit = explicitExcluded[i]!;
    if (!isKnownRuntimeUnit(unit)) {
      return {
        ok: false,
        error: `unknown runtime unit '${unit}'; valid units are: ${runtimeUnitNames().join(", ")}`,
      };
    }
    excluded.add(unit);
  }
  if (autoExcludeFish) {
    const explicitPorts =
      options !== undefined ? options!.availableFishPorts : undefined;
    for (const spec of RUNTIME_UNITS) {
      if (
        spec.defaultBackend === "fish" ||
        (explicitPorts !== undefined && explicitPorts!.has(spec.name))
      ) {
        excluded.add(spec.name);
      }
    }
  }
  return { ok: true, excluded };
}

// Resolves which `fishc` executable to invoke: ignores empty `FISHC` env values, and keeps bare
// command names (without path separators) untouched so `PATH` lookup works.
export function resolveFishcCommand(
  flag: string | undefined,
  envFishc: string | undefined,
  defaultPath: string,
  resolvePath: (p: string) => string,
): string {
  const chosen =
    flag !== undefined && flag!.trim() !== ""
      ? flag!.trim()
      : envFishc !== undefined && envFishc!.trim() !== ""
        ? envFishc!.trim()
        : defaultPath;
  if (chosen.includes("/") || chosen.includes("\\")) {
    return resolvePath(chosen);
  }
  return chosen;
}

// Builds a filtered C header containing only non-excluded runtime unit sections.
export function filterAbiHeader(
  parsed: Ref<ParsedAbiHeader>,
  excluded: Ref<Set<string>>,
): FilterHeaderResult {
  let out: string[] = [];
  for (let i: usize = 0; i < parsed.preamble.length; i++) {
    out.push(parsed.preamble[i]!);
  }

  let includedUnits: string[] = [];
  let excludedUnits: string[] = [];
  let totalDecls: i64 = 0;

  for (let i: usize = 0; i < parsed.sections.length; i++) {
    const section: Ref<UnitSection> = parsed.sections[i]!;
    if (excluded.has(section.unit)) {
      excludedUnits.push(section.unit);
      continue;
    }
    includedUnits.push(section.unit);
    totalDecls += section.declCount;
    out.push(`/* unit: ${section.unit} */`);
    for (let j: usize = 0; j < section.lines.length; j++) {
      out.push(section.lines[j]!);
    }
  }

  for (let i: usize = 0; i < parsed.epilogue.length; i++) {
    out.push(parsed.epilogue[i]!);
  }

  let headerText = out.join("\n");
  if (!headerText.endsWith("\n")) headerText = `${headerText}\n`;

  return {
    ok: true,
    headerText,
    includedUnits,
    excludedUnits,
    totalDecls,
  };
}

// Computes per-unit declaration counts and exclusion status for shrinkage reporting.
export function computeUnitStats(
  parsed: Ref<ParsedAbiHeader>,
  excluded: Ref<Set<string>>,
): UnitStat[] {
  let stats: UnitStat[] = [];
  for (let i: usize = 0; i < parsed.sections.length; i++) {
    const section: Ref<UnitSection> = parsed.sections[i]!;
    stats.push({
      unit: section.unit,
      declCount: section.declCount,
      excluded: excluded.has(section.unit),
    });
  }
  return stats;
}

// Formats a human-readable summary of remaining C runtime declarations per unit.
export function formatStatsReport(stats: Ref<UnitStat[]>): string {
  let lines: string[] = [];
  let remainingDecls: i64 = 0;
  let totalDecls: i64 = 0;
  let remainingUnits: i64 = 0;
  let excludedUnits: i64 = 0;

  for (let i: usize = 0; i < stats.length; i++) {
    const s: Ref<UnitStat> = stats[i]!;
    totalDecls += s.declCount;
    if (s.excluded) {
      excludedUnits++;
      lines.push(`  ${s.unit}: ${s.declCount} (excluded)`);
    } else {
      remainingUnits++;
      remainingDecls += s.declCount;
      lines.push(`  ${s.unit}: ${s.declCount}`);
    }
  }

  const header = `C runtime ABI declarations: ${remainingDecls}/${totalDecls} remaining across ${remainingUnits} unit(s) (${excludedUnits} excluded)`;
  return [header, ...lines].join("\n") + "\n";
}

// Replaces the temporary header path emitted by `fishc bind c` with a deterministic comment header
// referencing `headerRelPath` and any excluded units.
export function formatGeneratedBindings(
  rawBindOutput: string,
  headerRelPath: string,
  excludedUnits: Ref<string[]>,
): string {
  const rawLines = rawBindOutput.replaceAll("\r\n", "\n").split("\n");
  let bodyStart: usize = 0;
  if (
    rawLines.length > 0 &&
    rawLines[0]!.startsWith("// Generated by 'fishc bind c' from ")
  ) {
    bodyStart = 1;
    while (bodyStart < rawLines.length && rawLines[bodyStart]!.trim() === "") {
      bodyStart++;
    }
  }

  let headerLines: string[] = [
    `// Generated by 'fishc bind c' from ${headerRelPath} via scripts/rtbind.fsh; regenerate rather than editing.`,
  ];
  if (excludedUnits.length > 0) {
    headerLines.push(`// Excluded units: ${excludedUnits.join(", ")}`);
  }
  headerLines.push("");

  let bodyLines: string[] = [];
  for (let i: usize = bodyStart; i < rawLines.length; i++) {
    bodyLines.push(rawLines[i]!);
  }
  while (
    bodyLines.length > 0 &&
    bodyLines[bodyLines.length - 1]!.trim() === ""
  ) {
    bodyLines.pop();
  }

  if (bodyLines.length === 0) {
    return `${headerLines.join("\n")}\n`;
  }
  return `${headerLines.join("\n")}\n${bodyLines.join("\n")}\n`;
}

// Parses CLI arguments for `scripts/rtbind.fsh`.
export function parseRtBindArgs(args: Ref<string[]>): ParseCliResult {
  let check = false;
  let stats = false;
  let fishc: string | undefined = undefined;
  let header: string | undefined = undefined;
  let out: string | undefined = undefined;
  let excludeUnits: string[] = [];
  let autoExcludeFish = true;

  let i: usize = 0;
  while (i < args.length) {
    const arg = args[i]!;
    if (arg === "--check") {
      check = true;
      i++;
      continue;
    }
    if (arg === "--stats") {
      stats = true;
      i++;
      continue;
    }
    if (arg === "--no-auto-exclude") {
      autoExcludeFish = false;
      i++;
      continue;
    }
    if (arg === "--fishc") {
      if (i + 1 >= args.length) {
        return { ok: false, error: "--fishc requires a path argument" };
      }
      const val = args[i + 1]!.trim();
      if (val === "") {
        return { ok: false, error: "--fishc requires a non-empty path" };
      }
      fishc = val;
      i += 2;
      continue;
    }
    if (arg === "--header") {
      if (i + 1 >= args.length) {
        return { ok: false, error: "--header requires a path argument" };
      }
      const val = args[i + 1]!.trim();
      if (val === "") {
        return { ok: false, error: "--header requires a non-empty path" };
      }
      header = val;
      i += 2;
      continue;
    }
    if (arg === "--out") {
      if (i + 1 >= args.length) {
        return { ok: false, error: "--out requires a path argument" };
      }
      const val = args[i + 1]!.trim();
      if (val === "") {
        return { ok: false, error: "--out requires a non-empty path" };
      }
      out = val;
      i += 2;
      continue;
    }
    if (arg === "--exclude-unit") {
      if (i + 1 >= args.length) {
        return {
          ok: false,
          error: "--exclude-unit requires a runtime unit name",
        };
      }
      const rawList = args[i + 1]!.split(",");
      for (let j: usize = 0; j < rawList.length; j++) {
        const unit = rawList[j]!.trim();
        if (unit === "") {
          return {
            ok: false,
            error: "--exclude-unit received an empty unit name",
          };
        }
        if (!isKnownRuntimeUnit(unit)) {
          return {
            ok: false,
            error: `--exclude-unit: unknown runtime unit '${unit}'; valid units are: ${runtimeUnitNames().join(", ")}`,
          };
        }
        excludeUnits.push(unit);
      }
      i += 2;
      continue;
    }
    return { ok: false, error: `unknown argument '${arg}'` };
  }

  return {
    ok: true,
    options: {
      check,
      stats,
      fishc,
      header,
      out,
      excludeUnits,
      autoExcludeFish,
    },
  };
}
