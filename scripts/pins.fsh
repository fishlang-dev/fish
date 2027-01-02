// Prints one stage0.toml from several that pin the same release, each naming one target's digest
// and tarball, as scripts/promote.fsh writes on each target's runner: the first one's lines, with
// every file's targets under [digests] and [tarballs].
//   fishc run scripts/pins.fsh -- <stage0.toml>...
import { readFileSync } from "std:fs";

const USAGE = "usage: fishc run scripts/pins.fsh -- <stage0.toml>...";

function fail(message: string): never {
  console.error(message);
  return process.exit(1);
}

function splitLines(text: string): string[] {
  const stripped = text.endsWith("\n") ? text.slice(0, -1) : text;
  return stripped === "" ? [] : stripped.split("\n");
}

function stripCr(line: string): string {
  return line.endsWith("\r") ? line.slice(0, -1) : line;
}

function fieldOf(lines: Ref<string[]>, prefix: string): string {
  let found: string[] = [];
  for (const raw of lines) {
    const line = stripCr(raw);
    if (line.startsWith(prefix)) found.push(line.slice(prefix.length as i64));
  }
  return found.join("\n");
}

function commitOf(lines: Ref<string[]>): string {
  return fieldOf(lines, "commit = ");
}

function pgoSha256Of(lines: Ref<string[]>): string {
  return fieldOf(lines, "pgo_sha256 = ");
}

function sectionEntries(
  lines: Ref<string[]>,
  startHeader: string,
  endHeader: string,
): string[] {
  let inSection = false;
  let out: string[] = [];
  for (const raw of lines) {
    const line = stripCr(raw);
    if (!inSection) {
      if (line === startHeader) inSection = true;
      continue;
    }
    if (endHeader !== "" && line === endHeader) break;
    if (line.startsWith('"')) out.push(line);
  }
  return out;
}

export function mergePins(
  files: Ref<{ path: string; content: string }[]>,
): string throws Error {
  if (files.length === 0) throw new Error(USAGE);
  const firstPath = files[0]!.path;
  const firstLines = splitLines(files[0]!.content);
  const commit = commitOf(firstLines);
  const pgoSha = pgoSha256Of(firstLines);
  let allLines: string[][] = [firstLines];
  for (let i: usize = 1; i < files.length; i++) {
    const lines = splitLines(files[i]!.content);
    if (commitOf(lines) !== commit)
      throw new Error(
        `pins: ${files[i]!.path} pins another commit than ${firstPath}`,
      );
    if (pgoSha256Of(lines) !== pgoSha)
      throw new Error(
        `pins: ${files[i]!.path} pins another pgo_sha256 than ${firstPath}`,
      );
    allLines.push(lines);
  }
  let out: string[] = [];
  for (const raw of allLines[0]!) {
    const line = stripCr(raw);
    if (line === "[digests]") break;
    out.push(line);
  }
  out.push("[digests]");
  for (const lines of allLines) {
    for (const entry of sectionEntries(lines, "[digests]", "[tarballs]"))
      out.push(entry);
  }
  out.push("");
  out.push("[tarballs]");
  for (const lines of allLines) {
    for (const entry of sectionEntries(lines, "[tarballs]", ""))
      out.push(entry);
  }
  return out.join("\n") + "\n";
}

function main(): void {
  const args = process.argv.slice(2);
  if (args.length === 0) fail(USAGE);
  let files: { path: string; content: string }[] = [];
  for (const path of args) {
    try {
      files.push({ path, content: readFileSync(path, "utf8") });
    } catch (e) {
      fail(`pins: can't read ${path}: ${(e as { message: string }).message}`);
    }
  }
  try {
    const merged = mergePins(files);
    console.log(merged.endsWith("\n") ? merged.slice(0, -1) : merged);
  } catch (e) {
    fail((e as { message: string }).message);
  }
}
