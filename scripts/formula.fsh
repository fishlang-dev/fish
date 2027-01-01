// Points Formula/fishc.rb at release <version>: each url names that version's tarball, and the
// sha256 after it is the sum in that tarball's .sha256 file in <dir>, as the release publishes
// them.
//   fishc run scripts/formula.fsh -- <version> <dir> [--formula <path>]
import {
  existsSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { join, resolve } from "std:path";

const USAGE = "usage: fishc run scripts/formula.fsh -- <version> <dir>";
const DEFAULT_FORMULA = resolve(import.meta.dir, "..", "Formula", "fishc.rb");

function fail(message: string): never {
  console.error(message);
  return process.exit(1);
}

function readSha256(sumsPath: string): string throws Error {
  if (!existsSync(sumsPath)) throw new Error(`formula: no ${sumsPath}`);
  let content: string;
  try {
    content = readFileSync(sumsPath, "utf8");
  } catch (_) {
    throw new Error(`formula: no ${sumsPath}`);
  }
  if (content === "") throw new Error(`formula: no ${sumsPath}`);
  const firstLine = content.split("\n")[0]!.trim();
  const hash = firstLine === "" ? "" : firstLine.split(/\s+/)[0]!;
  if (!/^[0-9a-f]{64}$/.test(hash))
    throw new Error(`formula: ${sumsPath} holds no sha256`);
  return hash;
}

export function updateFormula(
  content: string,
  version: string,
  dir: string,
): string throws Error {
  if (!/^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(version))
    throw new Error(`formula: '${version}' is not a release version`);
  const trailingNewline = content.endsWith("\n");
  const body = trailingNewline ? content.slice(0, -1) : content;
  const lines = body === "" ? [] : body.split("\n");
  let out: string[] = [];
  let file = "";
  for (const line of lines) {
    let updated = line;
    if (/^ *url "/.test(updated)) {
      updated = updated.replace(
        /download\/v[^\/]*\/fishc-[^-]*-/,
        `download/v${version}/fishc-${version}-`,
      );
      const m = /fishc-[^"\/]*\.tar\.gz/.exec(updated);
      file = m === null ? "" : m[0]!;
    }
    if (/^ *sha256 "/.test(updated)) {
      const sums = join(dir, `${file}.sha256`);
      if (file === "") throw new Error(`formula: no ${sums}`);
      const hash = readSha256(sums);
      updated = updated.replace(/"[0-9a-f]*"/, `"${hash}"`);
      file = "";
    }
    out.push(updated);
  }
  return out.join("\n") + (trailingNewline ? "\n" : "");
}

function main(): void {
  const args = process.argv.slice(2);
  let formulaPath = DEFAULT_FORMULA;
  let pos: string[] = [];
  for (let i: usize = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--formula") {
      if (i + 1 >= args.length) fail(USAGE);
      formulaPath = args[i + 1]!;
      i++;
      continue;
    }
    if (arg.startsWith("--")) fail(USAGE);
    pos.push(arg);
  }
  if (pos.length !== 2) fail(USAGE);
  const version = pos[0]!;
  const dir = pos[1]!;

  let content = "";
  try {
    content = readFileSync(formulaPath, "utf8");
  } catch (e) {
    fail(
      `formula: can't read ${formulaPath}: ${(e as { message: string }).message}`,
    );
  }

  let updated = "";
  try {
    updated = updateFormula(content, version, dir);
  } catch (e) {
    fail((e as { message: string }).message);
  }

  const tmp = `${formulaPath}.new.${process.pid}`;
  try {
    writeFileSync(tmp, updated);
    renameSync(tmp, formulaPath);
  } catch (e) {
    try {
      rmSync(tmp, { force: true });
    } catch (_) {}
    fail(
      `formula: can't write ${formulaPath}: ${(e as { message: string }).message}`,
    );
  }
}
