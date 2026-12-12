// Generates src/unicode.fsh: the C runtime's normalization and grapheme cluster tables, read
// from the Unicode Character Database at the version src/casemap.fsh's case tables record, so
// the runtime's tables agree on one Unicode. The database's files are downloaded with curl.
//   fishc run scripts/unicode.fsh
import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CASEMAP_UNICODE } from "../src/casemap.fsh";

const DIGITS = "0123456789abcdef";

function hex(n: i64): string {
  let out = "";
  let v = n;
  while (true) {
    out = DIGITS[(v % 16) as usize]! + out;
    v = v / 16;
    if (v === 0) return out;
  }
}

function parseHex(text: string): i64 {
  let v: i64 = 0;
  for (const c of text.trim().toLowerCase()) v = v * 16 + DIGITS.indexOf(c);
  return v;
}

// A database file's text, fetched into dir, after checking its first line names the version.
function fetched(
  dir: string,
  version: string,
  path: string,
): string throws Error | IoError {
  const file = join(dir, path.replaceAll("/", "-"));
  const got = spawnSync("curl", [
    "-fsSL",
    "-o",
    file,
    `https://www.unicode.org/Public/${version}/ucd/${path}`,
  ]);
  if (got.status !== 0)
    throw new Error(`curl couldn't fetch ${path} for Unicode ${version}`);
  return readFileSync(file, "utf8");
}

// Each data line's fields, comments and blank lines left out.
function rows(text: string): string[][] {
  let out: string[][] = [];
  for (const line of text.split("\n")) {
    const data = line.split("#")[0]!.trim();
    if (data.length === 0) continue;
    out.push(data.split(";").map((f) => f.trim()));
  }
  return out;
}

// The code points a property's ranges list, each "XXXX" or "XXXX..YYYY", for the rows naming it.
function property(text: string, name: string): Set<i64> {
  let out = new Set<i64>();
  for (const r of rows(text)) {
    if (r.length < 2 || r[1]! !== name) continue;
    const ends = r[0]!.split("..");
    const first = parseHex(ends[0]!);
    const last = ends.length > 1 ? parseHex(ends[1]!) : first;
    for (let cp = first; cp <= last; cp++) out.add(cp);
  }
  return out;
}

// Each code point's value of a property with values, as "XXXX..YYYY ; InCB; Linker" gives it.
function valued(
  text: string,
  name: string,
  values: Ref<Record<string, i64>>,
  into: Mut<i64[]>,
  shift: i64,
): void {
  for (const r of rows(text)) {
    if (r.length < 3 || r[1]! !== name) continue;
    const v = values[r[2]!];
    if (v === undefined) continue;
    const ends = r[0]!.split("..");
    const first = parseHex(ends[0]!);
    const last = ends.length > 1 ? parseHex(ends[1]!) : first;
    for (let cp = first; cp <= last; cp++)
      into[cp as usize] = into[cp as usize]! | (v << shift);
  }
}

// The grapheme break table: each run of code points with one value, the value its
// Grapheme_Cluster_Break in the low four bits, Extended_Pictographic in bit 4 and
// Indic_Conjunct_Break in bits 5 and 6, as the runtime reads them.
function breaks(gcb: string, emoji: string, core: string): i64[][] {
  let value: i64[] = new Array(0x110000).fill(0);
  const names: Record<string, i64> = {
    CR: 1,
    LF: 2,
    Control: 3,
    Extend: 4,
    ZWJ: 5,
    Regional_Indicator: 6,
    Prepend: 7,
    SpacingMark: 8,
    L: 9,
    V: 10,
    T: 11,
    LV: 12,
    LVT: 13,
  };
  for (const [name, v] of Object.entries(names))
    for (const cp of property(gcb, name))
      value[cp as usize] = value[cp as usize]! | v;
  for (const cp of property(emoji, "Extended_Pictographic"))
    value[cp as usize] = value[cp as usize]! | 16;
  valued(core, "InCB", { Consonant: 1, Extend: 2, Linker: 3 }, value, 5);
  let out: i64[][] = [];
  for (let cp: i64 = 0; cp < 0x110000; cp++) {
    const v = value[cp as usize]!;
    if (v === 0) continue;
    const n = out.length;
    if (n > 0 && out[n - 1]![1]! === cp - 1 && out[n - 1]![2]! === v)
      out[n - 1]![1] = cp;
    else out.push([cp, cp, v]);
  }
  return out;
}

type Decomposition = { compat: boolean; to: i64[] };

// A code point's full decomposition, canonical only unless compat.
function full(
  map: Ref<Map<i64, Decomposition>>,
  cp: i64,
  compat: boolean,
): i64[] {
  const d = map.get(cp);
  if (d === undefined || (d.compat && !compat)) return [cp];
  let out: i64[] = [];
  for (const c of d.to) for (const x of full(map, c, compat)) out.push(x);
  return out;
}

function table(name: string, width: i64, rows: Ref<i64[][]>): string {
  const body = rows
    .map((r) => `{${r.map((v) => `0x${hex(v)}`).join(",")}}`)
    .join(",")
    .replace(/(.{100}[^,]*,)/g, "$1\n");
  return `static const uint32_t ${name}[][${width}] = {\n${body}\n};\n`;
}

function main(): void throws Error | IoError {
  const version = `${CASEMAP_UNICODE}.0`;
  const dir = mkdtempSync(join(tmpdir(), "fish-ucd-"));
  const data = fetched(dir, version, "UnicodeData.txt");
  const derived = fetched(dir, version, "DerivedNormalizationProps.txt");
  const gcb = fetched(dir, version, "auxiliary/GraphemeBreakProperty.txt");
  const emoji = fetched(dir, version, "emoji/emoji-data.txt");
  const core = fetched(dir, version, "DerivedCoreProperties.txt");
  const headed: [string, string][] = [
    ["DerivedNormalizationProps", derived],
    ["GraphemeBreakProperty", gcb],
    ["DerivedCoreProperties", core],
  ];
  for (const [name, text] of headed) {
    if (!text.startsWith(`# ${name}-${version}.txt`))
      throw new Error(`${name}.txt isn't version ${version}`);
  }
  if (!emoji.includes(`# Version: ${CASEMAP_UNICODE}`))
    throw new Error(`emoji-data.txt isn't version ${CASEMAP_UNICODE}`);
  rmSync(dir, { recursive: true, force: true });

  let ccc: i64[][] = [];
  let map = new Map<i64, Decomposition>();
  for (const r of rows(data)) {
    const cp = parseHex(r[0]!);
    const klass = Number.parseInt(r[3]!) as i64;
    if (klass !== 0) {
      const n = ccc.length;
      if (n > 0 && ccc[n - 1]![1]! === cp - 1 && ccc[n - 1]![2]! === klass)
        ccc[n - 1]![1] = cp;
      else ccc.push([cp, cp, klass]);
    }
    const field = r[5]!;
    if (field.length === 0) continue;
    const compat = field.startsWith("<");
    const points = (compat ? field.slice(field.indexOf(">") + 1) : field)
      .trim()
      .split(" ");
    map.set(cp, { compat, to: points.map((p) => parseHex(p)) });
  }
  const excluded = property(derived, "Full_Composition_Exclusion");

  let pool: i64[] = [];
  let canonical: i64[][] = [];
  let compatible: i64[][] = [];
  let compose: i64[][] = [];
  for (const [cp, d] of map) {
    for (const compat of [false, true]) {
      if (d.compat && !compat) continue;
      const to = full(map, cp, compat);
      const entry = [cp, ((to.length as i64) << 24) | (pool.length as i64)];
      if (compat) compatible.push(entry);
      else canonical.push(entry);
      for (const x of to) pool.push(x);
    }
    if (!d.compat && d.to.length === 2 && !excluded.has(cp))
      compose.push([d.to[0]!, d.to[1]!, cp]);
  }
  compose.sort((a, b) => (a[0]! !== b[0]! ? a[0]! - b[0]! : a[1]! - b[1]!));
  const clusters = breaks(gcb, emoji, core);

  const c = [
    table("fsh_uni_ccc", 3, ccc),
    table("fsh_uni_nfd", 2, canonical),
    table("fsh_uni_nfkd", 2, compatible),
    table("fsh_uni_compose", 3, compose),
    table("fsh_uni_breaks", 3, clusters),
    `static const uint32_t fsh_uni_pool[] = {\n${pool
      .map((v) => `0x${hex(v)}`)
      .join(",")
      .replace(/(.{100}[^,]*,)/g, "$1\n")}\n};\n`,
  ].join("\n");
  writeFileSync(
    join(import.meta.dir, "..", "src", "unicode.fsh"),
    `// Generated by scripts/unicode.fsh from the Unicode Character Database; do not edit.\n// Each table is sorted by its first column, for binary search.\nexport const UNICODE_TABLES = String.raw\`\n${c}\`;\n\n// The Unicode version the tables were made from.\nexport const UNICODE_VERSION = ${JSON.stringify(version)};\n`,
  );
  console.log(
    `Unicode ${version}: ccc ${ccc.length}, nfd ${canonical.length}, nfkd ${compatible.length}, compose ${compose.length}, pool ${pool.length}, breaks ${clusters.length}`,
  );
}
