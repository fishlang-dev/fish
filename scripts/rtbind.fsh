// Generates `src/std/rt_bindings.fsh` from `src/runtime/fish_rt_abi.h` via `fishc bind c`,
// filtering out runtime units that have moved to Fish or are explicitly excluded.
//
// Usage:
//   fishc run scripts/rtbind.fsh -- [--check] [--stats] [--fishc <path>]
//     [--header <path>] [--out <path>] [--exclude-unit <unit>]... [--no-auto-exclude]
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join, relative, resolve } from "std:path";
import {
  computeUnitStats,
  filterAbiHeader,
  formatGeneratedBindings,
  formatStatsReport,
  parseAbiHeader,
  parseRtBindArgs,
  resolveExcludedUnits,
  resolveFishcCommand,
} from "./rtbind_lib.fsh";

function fail(message: string): never {
  console.error(`rtbind: ${message}`);
  return process.exit(1);
}

function main(): void throws IoError | Error {
  const parsedArgs = parseRtBindArgs(process.argv.slice(2));
  if (!parsedArgs.ok) fail(parsedArgs.error);
  const opts = parsedArgs.options;

  const repoRoot = resolve(join(import.meta.dir, ".."));
  const headerPath =
    opts.header !== undefined
      ? resolve(opts.header!)
      : join(repoRoot, "src", "runtime", "fish_rt_abi.h");
  const outPath =
    opts.out !== undefined
      ? resolve(opts.out!)
      : join(repoRoot, "src", "std", "rt_bindings.fsh");
  const fishcPath = resolveFishcCommand(
    opts.fishc,
    process.env.FISHC,
    join(repoRoot, "build", "fishc"),
    (p) => resolve(p),
  );

  if (!existsSync(headerPath)) {
    fail(`ABI header not found: ${headerPath}`);
  }

  const headerText = readFileSync(headerPath, "utf8");
  const parsedHeader = parseAbiHeader(headerText);
  if (!parsedHeader.ok) fail(parsedHeader.error);

  const excludedRes = resolveExcludedUnits(
    opts.excludeUnits,
    opts.autoExcludeFish,
    { sourceRoot: repoRoot },
  );
  if (!excludedRes.ok) fail(excludedRes.error);

  if (opts.stats) {
    const stats = computeUnitStats(parsedHeader.header, excludedRes.excluded);
    process.stdout.write(formatStatsReport(stats));
    if (!opts.check) return;
  }

  const filtered = filterAbiHeader(parsedHeader.header, excludedRes.excluded);
  if (!filtered.ok) fail(filtered.error);

  const relHeader = relative(repoRoot, headerPath).replaceAll("\\", "/");
  const headerLabel =
    relHeader !== "" && !relHeader.startsWith("..") ? relHeader : headerPath;

  const tempDir = mkdtempSync(join(tmpdir(), "fish-rtbind-"));
  let generated = "";
  let runError: string | undefined = undefined;
  try {
    const filteredHeaderPath = join(tempDir, "fish_rt_abi.h");
    const rawOutPath = join(tempDir, "rt_bindings_raw.fsh");
    const formattedOutPath = join(tempDir, "rt_bindings.fsh");

    writeFileSync(filteredHeaderPath, filtered.headerText);

    const bindRun = spawnSync(fishcPath, [
      "bind",
      "c",
      filteredHeaderPath,
      "-o",
      rawOutPath,
    ]);
    if (bindRun.status !== 0) {
      const errText = new TextDecoder().decode(bindRun.stderr).trim();
      runError = `fishc bind c failed (exit ${bindRun.status ?? -1})${errText !== "" ? `:\n${errText}` : ""}`;
    } else {
      const rawBind = readFileSync(rawOutPath, "utf8");
      const normalized = formatGeneratedBindings(
        rawBind,
        headerLabel,
        filtered.excludedUnits,
      );
      writeFileSync(formattedOutPath, normalized);

      const fmtRun = spawnSync(fishcPath, ["fmt", formattedOutPath]);
      if (fmtRun.status !== 0) {
        const errText = new TextDecoder().decode(fmtRun.stderr).trim();
        runError = `fishc fmt failed (exit ${fmtRun.status ?? -1})${errText !== "" ? `:\n${errText}` : ""}`;
      } else {
        generated = readFileSync(formattedOutPath, "utf8");
      }
    }
  } finally {
    rmSync(tempDir, { recursive: true, force: true });
  }
  if (runError !== undefined) fail(runError!);

  if (opts.check) {
    if (!existsSync(outPath)) {
      fail(
        `${outPath} does not exist; run 'fishc run scripts/rtbind.fsh' to generate it`,
      );
    }
    const existing = readFileSync(outPath, "utf8");
    if (existing !== generated) {
      fail(
        `${outPath} is out of date with ${headerLabel}; run 'fishc run scripts/rtbind.fsh' to regenerate it`,
      );
    }
    console.log(
      `rtbind: ${outPath} is up to date (${filtered.totalDecls} declarations across ${filtered.includedUnits.length} unit(s))`,
    );
    return;
  }

  writeFileSync(outPath, generated);
  console.log(
    `rtbind: wrote ${outPath} (${filtered.totalDecls} declarations across ${filtered.includedUnits.length} unit(s), ${filtered.excludedUnits.length} excluded)`,
  );
}
