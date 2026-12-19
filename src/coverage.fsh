// `fishc test --coverage`: clang's source-based coverage on `.fsh` source. A coverage build's IR
// carries the marks of a `-g` build (see `src/debuginfo.fsh`), each with the end of its span, and
// `;fsh.br <start> <end>` before each branch on a condition the program wrote. Each mark becomes a
// counter, `llvm.instrprof.increment` where it sits, and a region of the coverage mapping clang's
// front end would have written for C: `__llvm_covmap` naming the files, `__llvm_covfun` holding
// each function's regions. A code region runs from its mark's start to the end of that line only:
// llvm-cov gives a line the count of the region around it, so a statement's region spanning the
// statements inside it would show them run whenever it ran. A line with no mark, a brace or a
// comment, is no line of code. A span marked again, in a later block of the same site, counts
// nothing more: its first mark comes before the rest of its code. Clang's profile runtime writes the counts, and llvm-profdata and
// llvm-cov read them back as lcov, which the table is read from.

import { spawnSync } from "std:child_process";
import { readdirSync, mkdirSync, writeFileSync, existsSync } from "std:fs";
import { resolve, join, relative } from "std:path";
import { placing, placed } from "./debuginfo.fsh";
import type { Source } from "./diag.fsh";
import { llvmTool } from "./target.fsh";
import { escaped } from "./emit.fsh";

const FN = /^ {2};fsh\.fn (\d+) (\d+)$/;
const AT = /^ {2};fsh\.at (\d+) (\d+)$/;
const BRANCH = /^ {2};fsh\.br (\d+) (\d+)$/;
const BRANCHING = /^ {2}br i1 ([^,]+), label /;
// Instructions that must open their block, so a count is made after them.
const OPENING = /^ {2}(%[^ ]+ = )?(phi|landingpad) /;

// The coverage mapping format's version 6, the newest clang 15 reads, as its header numbers it.
const MAPPING_VERSION = 5;

const MD5_SHIFTS: u64[] = [
  7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21,
];
const MD5_K: u64[] = [
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a,
  0xa8304613, 0xfd469501, 0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
  0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821, 0xf61e2562, 0xc040b340,
  0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8,
  0x676f02d9, 0x8d2a4c8a, 0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
  0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70, 0x289b7ec6, 0xeaa127fa,
  0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92,
  0xffeff47d, 0x85845dd1, 0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
  0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
];
const WORD: u64 = 0xffffffff;

// The low 64 bits of the MD5 of `bytes`, its first eight bytes read little-endian: what LLVM keys
// a function's name and a mapping's files by.
export function md5Low(bytes: Ref<u8[]>): u64 {
  let message: u8[] = [...bytes];
  message.push(0x80);
  while (message.length % 64 !== 56) message.push(0);
  const bits = (bytes.length as u64) * 8;
  for (let i: u64 = 0; i < 8; i++)
    message.push(((bits >> (i * 8)) & 0xff) as u8);
  let state: u64[] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476];
  for (let chunk: usize = 0; chunk < message.length; chunk += 64) {
    let m: u64[] = [];
    for (let i: usize = 0; i < 16; i++) {
      const at = chunk + i * 4;
      m.push(
        (message[at]! as u64) |
          ((message[at + 1]! as u64) << 8) |
          ((message[at + 2]! as u64) << 16) |
          ((message[at + 3]! as u64) << 24),
      );
    }
    let [a, b, c, d] = [state[0]!, state[1]!, state[2]!, state[3]!];
    for (let i: usize = 0; i < 64; i++) {
      const round = i / 16;
      let f: u64 = 0;
      let g: usize = 0;
      if (round === 0) {
        f = (b & c) | (~b & WORD & d);
        g = i;
      } else if (round === 1) {
        f = (d & b) | (~d & WORD & c);
        g = (5 * i + 1) % 16;
      } else if (round === 2) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | (~d & WORD));
        g = (7 * i) % 16;
      }
      const sum = (a + f + MD5_K[i]! + m[g]!) & WORD;
      const shift = MD5_SHIFTS[round * 4 + (i % 4)]!;
      a = d;
      d = c;
      c = b;
      b = (b + (((sum << shift) | (sum >> (32 - shift))) & WORD)) & WORD;
    }
    state = [
      (state[0]! + a) & WORD,
      (state[1]! + b) & WORD,
      (state[2]! + c) & WORD,
      (state[3]! + d) & WORD,
    ];
  }
  return state[0]! | (state[1]! << 32);
}

function leb(out: Mut<u8[]>, value: u64) {
  let n = value;
  while (n >= 0x80) {
    out.push(((n & 0x7f) | 0x80) as u8);
    n = n >> 7;
  }
  out.push(n as u8);
}

const hex = (n: u64): string => `u0x${n.toString(16)}`;

// A region of a function's mapping: code counted by `counter`, or a branch whose true and false
// counts are `counter` and `otherwise`. Lines and columns are 1-based, the end's column past it.
type Region = {
  counter: usize;
  otherwise?: usize;
  line: usize;
  col: usize;
  endLine: usize;
  endCol: usize;
};

type Place = { file: string; line: usize; col: usize; width: usize };

// The region of code from `start`, to `end` when that is on the same line, else to the line's end.
const lineRegion = (
  counter: usize,
  start: Ref<Place>,
  end: Ref<Place>,
): Region => ({
  counter,
  line: start.line,
  col: start.col,
  endLine: start.line,
  endCol: end.line === start.line ? end.col : start.width + 1,
});

const before = (a: Ref<Region>, b: Ref<Region>): boolean =>
  a.line < b.line || (a.line === b.line && a.col < b.col);

// A function's regions as the mapping encodes them: one file, no expressions, then each region with
// its start's line as the distance from the one before. The first region, the function's entry, is
// the one whose count llvm-cov takes for the function's, so it moves to the earliest code region
// when one comes before it, such as a field's initializer above a constructor.
function mapping(file: usize, regions: Ref<Region[]>): u8[] {
  let whole: Region = { ...regions[0]! };
  for (const r of regions) {
    if (r.otherwise === undefined && before(r, whole))
      whole = {
        counter: 0,
        line: r.line,
        col: r.col,
        endLine: r.endLine,
        endCol: r.endCol,
      };
  }
  let rest: Region[] = [];
  for (let i: usize = 1; i < regions.length; i++) rest.push({ ...regions[i]! });
  rest.sort((a, b) =>
    a.line !== b.line
      ? (a.line as i64) - (b.line as i64)
      : (a.col as i64) - (b.col as i64),
  );
  let out: u8[] = [];
  leb(out, 1);
  leb(out, file as u64);
  leb(out, 0);
  leb(out, (rest.length + 1) as u64);
  let line: usize = 0;
  for (const r of [whole, ...rest]) {
    // A counter is its index shifted past the two tag bits, tagged 1; a branch region's header is
    // its kind, 4, past those and the expansion bit, then its two counters.
    if (r.otherwise !== undefined) {
      leb(out, 4 << 3);
      leb(out, ((r.counter << 2) | 1) as u64);
      leb(out, ((r.otherwise! << 2) | 1) as u64);
    } else leb(out, ((r.counter << 2) | 1) as u64);
    leb(out, (r.line - line) as u64);
    leb(out, r.col as u64);
    leb(out, (r.endLine - r.line) as u64);
    leb(out, r.endCol as u64);
    line = r.line;
  }
  return out;
}

// A function being instrumented: its IR name, its file's index among the mapping's files, its
// regions, its lines as they will be written, and the counts waiting for the next instruction.
type Counting = {
  name: string;
  file: string;
  index: usize;
  regions: Region[];
  lines: string[];
  waiting: string[];
  branch: Region | undefined;
  temps: usize;
  marked: Set<string>;
};

const COUNTERS = "@@counters@@";
const FILES = "@@files@@";

// `ir` with counters and the coverage mapping its marks call for, the marks gone. The functions of
// `file`, the entry, aren't counted: a test build's entry is its generated harness. `darwin` picks
// Mach-O's section names over ELF's.
export function withCoverage(
  ir: string,
  src: string,
  file: string,
  sources: Ref<Source[]>,
  darwin: boolean,
): string {
  const regions = placing(src, file, sources);
  let files: string[] = [process.cwd()];
  let result: string[] = [];
  let records: string[] = [];
  let names: string[] = [];
  let header = "";
  let label = "";
  let fn: Counting | undefined = undefined;
  for (const line of ir.split("\n")) {
    // A variable a `-g` build describes says nothing to coverage.
    if (line.startsWith("  ;fsh.var ")) continue;
    if (line.startsWith("define ")) {
      header = line;
      continue;
    }
    if (header !== "" && label === "") {
      label = line;
      continue;
    }
    if (header !== "") {
      const marked = FN.exec(line);
      const start =
        marked === null
          ? undefined
          : placed(regions, Number(marked[1])! as usize);
      const end =
        marked === null
          ? undefined
          : placed(regions, Number(marked[2])! as usize);
      const defined = header;
      result.push(header);
      result.push(label);
      [header, label] = ["", ""];
      if (start === undefined || end === undefined || start!.file === file) {
        if (marked === null) result.push(line);
        continue;
      }
      const where = resolve(start!.file);
      let index = files.indexOf(where);
      if (index < 0) {
        files.push(where);
        index = (files.length - 1) as i64;
      }
      // Codegen escapes a quote in a symbol, so the first `"(` ends its name.
      const name = defined.slice(
        defined.indexOf('@"fsh.') + 2,
        defined.indexOf('"('),
      );
      fn = {
        name,
        file: start!.file,
        index: index as usize,
        regions: [lineRegion(0, start!, end!)],
        lines: [],
        waiting: [counted(name, 0)],
        branch: undefined,
        temps: 0,
        marked: new Set<string>(),
      };
      continue;
    }
    if (fn === undefined) {
      result.push(line);
      continue;
    }
    let f: Counting = fn!;
    if (line === "}") {
      const counters = `${counterCount(f.regions)}`;
      for (const l of f.lines) result.push(l.replaceAll(COUNTERS, counters));
      result.push(line);
      const bytes = mapping(f.index, f.regions);
      const nameBytes = new TextEncoder().encode(f.name);
      names.push(
        `@"__profn_${f.name}" = private constant [${nameBytes.length} x i8] c"${escaped(nameBytes)}"`,
      );
      const section = darwin ? "__LLVM_COV,__llvm_covfun" : "__llvm_covfun";
      records.push(
        `@"__covrec_${md5Low(nameBytes).toString(16)}u" = linkonce_odr hidden constant <{ i64, i32, i64, i64, [${bytes.length} x i8] }> <{ i64 ${hex(md5Low(nameBytes))}, i32 ${bytes.length}, i64 ${counters}, i64 ${FILES}, [${bytes.length} x i8] c"${escaped(bytes)}" }>, section "${section}", align 8`,
      );
      fn = undefined;
      continue;
    }
    const at = AT.exec(line);
    const branch = BRANCH.exec(line);
    if (at !== null || branch !== null) {
      const found = at !== null ? at! : branch!;
      const start = placed(regions, Number(found[1])! as usize);
      const end = placed(regions, Number(found[2])! as usize);
      // A mark in another file, such as a default value written at its declaration, counts nothing.
      if (start.file === f.file && branch !== null)
        f.branch = {
          counter: 0,
          line: start.line,
          col: start.col,
          endLine: end.line,
          endCol: end.col,
        };
      else if (
        start.file === f.file &&
        !f.marked.has(`${found[1]!} ${found[2]!}`)
      ) {
        f.marked.add(`${found[1]!} ${found[2]!}`);
        const region = lineRegion(counterCount(f.regions), start, end);
        f.waiting.push(counted(f.name, region.counter));
        f.regions.push(region);
      }
      fn = f;
      continue;
    }
    if (OPENING.test(line) || !line.startsWith("  ")) {
      f.lines.push(line);
      fn = f;
      continue;
    }
    while (f.waiting.length > 0) f.lines.push(f.waiting.shift()!);
    const branching = BRANCHING.exec(line);
    if (branching !== null && f.branch !== undefined) {
      // The true count grows by the condition, the false count by its opposite.
      let region: Region = f.branch!;
      region.counter = counterCount(f.regions);
      region.otherwise = region.counter + 1;
      const [yes, no] = [`%fsh.cov.yes${f.temps}`, `%fsh.cov.no${f.temps}`];
      f.temps++;
      f.lines.push(`  ${yes} = zext i1 ${branching[1]!} to i64`);
      f.lines.push(`  ${no} = xor i64 ${yes}, 1`);
      f.lines.push(stepped(f.name, region.counter, yes));
      f.lines.push(stepped(f.name, region.otherwise!, no));
      f.regions.push(region);
      f.branch = undefined;
    }
    f.lines.push(line);
    fn = f;
  }
  if (records.length === 0) return ir;
  let blob: u8[] = [];
  leb(blob, files.length as u64);
  let encoded: u8[] = [];
  for (const path of files) {
    const bytes = new TextEncoder().encode(path);
    leb(encoded, bytes.length as u64);
    for (const b of bytes) encoded.push(b);
  }
  leb(blob, encoded.length as u64);
  leb(blob, 0);
  for (const b of encoded) blob.push(b);
  const filesRef = hex(md5Low(blob));
  const section = darwin ? "__LLVM_COV,__llvm_covmap" : "__llvm_covmap";
  result.push(
    `@__llvm_coverage_mapping = private constant { { i32, i32, i32, i32 }, [${blob.length} x i8] } { { i32, i32, i32, i32 } { i32 0, i32 ${blob.length}, i32 0, i32 ${MAPPING_VERSION} }, [${blob.length} x i8] c"${escaped(blob)}" }, section "${section}", align 8`,
  );
  let used: string[] = ["ptr @__llvm_coverage_mapping"];
  for (const r of records) {
    result.push(r.replace(FILES, filesRef));
    used.push(`ptr ${r.slice(0, r.indexOf(" = "))}`);
  }
  for (const n of names) result.push(n);
  result.push(
    `@llvm.used = appending global [${used.length} x ptr] [${used.join(", ")}], section "llvm.metadata"`,
  );
  result.push("declare void @llvm.instrprof.increment(ptr, i64, i32, i32)");
  result.push(
    "declare void @llvm.instrprof.increment.step(ptr, i64, i32, i32, i64)",
  );
  return result.join("\n");
}

// How many counters `regions` use: one for each code region, two for each branch.
function counterCount(regions: Ref<Region[]>): usize {
  let n: usize = 0;
  for (const r of regions) n += r.otherwise !== undefined ? 2 : 1;
  return n;
}

const counted = (name: string, counter: usize): string =>
  `  call void @llvm.instrprof.increment(ptr @"__profn_${name}", i64 ${COUNTERS}, i32 ${COUNTERS}, i32 ${counter})`;

const stepped = (name: string, counter: usize, step: string): string =>
  `  call void @llvm.instrprof.increment.step(ptr @"__profn_${name}", i64 ${COUNTERS}, i32 ${COUNTERS}, i32 ${counter}, i64 ${step})`;

// How a coverage run reports: the text table, or lcov written to `coverage/lcov.info`.
export type Reporter = "text" | "lcov";

// The coverage of the tests that ran the build `binary`, from the profiles they left in `profiles`:
// the table for the files under `dir` with `text`, or lcov written under `dir` with `lcov`, giving
// what to print.
/** @throws {Error | IoError} */
export function coverageReport(
  binary: string,
  profiles: string,
  dir: string,
  reporter: Reporter,
): string {
  const profdata = llvmTool("llvm-profdata");
  const cov = llvmTool("llvm-cov");
  if (profdata === undefined || cov === undefined)
    throw new Error(
      "fishc test: --coverage reads its counts with llvm-profdata and llvm-cov, which weren't found beside clang or on PATH; install LLVM (apt install llvm on Debian and Ubuntu, or Xcode's command line tools on macOS) and put its bin directory on PATH",
    );
  let raw: string[] = [];
  if (existsSync(profiles))
    for (const f of readdirSync(profiles))
      if (f.endsWith(".profraw")) raw.push(join(profiles, f));
  if (raw.length === 0)
    throw new Error(
      "fishc test: no test left coverage counts; a test that is killed or aborts writes none",
    );
  const merged = join(profiles, "merged.profdata");
  const merging = spawnSync(profdata!, [
    "merge",
    "-sparse",
    "-o",
    merged,
    ...raw,
  ]);
  if (merging.status !== 0)
    throw new Error(
      `fishc test: llvm-profdata couldn't merge the coverage counts:\n${new TextDecoder().decode(merging.stderr).trim()}`,
    );
  const exported = spawnSync(cov!, [
    "export",
    "-format=lcov",
    `-instr-profile=${merged}`,
    binary,
  ]);
  if (exported.status !== 0)
    throw new Error(
      `fishc test: llvm-cov couldn't read the coverage:\n${new TextDecoder().decode(exported.stderr).trim()}`,
    );
  const lcov = new TextDecoder().decode(exported.stdout);
  if (reporter === "text") return coverageTable(lcov, dir);
  const out = join(dir, "coverage");
  mkdirSync(out, { recursive: true });
  writeFileSync(join(out, "lcov.info"), lcov);
  return `wrote ${relative(process.cwd(), join(out, "lcov.info"))}\n`;
}

type FileCoverage = {
  file: string;
  fnFound: usize;
  fnHit: usize;
  lineFound: usize;
  lineHit: usize;
  brFound: usize;
  brHit: usize;
  missed: usize[];
};

const percent = (hit: usize, found: usize): string =>
  (found === 0 ? 100 : ((hit as f64) * 100) / (found as f64)).toFixed(2);

// Line numbers as runs, `3-5,9`.
export function lineRuns(lines: Ref<usize[]>): string {
  let runs: string[] = [];
  let i: usize = 0;
  while (i < lines.length) {
    let j = i;
    while (j + 1 < lines.length && lines[j + 1]! === lines[j]! + 1) j++;
    runs.push(j === i ? `${lines[i]!}` : `${lines[i]!}-${lines[j]!}`);
    i = j + 1;
  }
  return runs.join(",");
}

// The table of `lcov`'s files under `dir`, as Bun's `--coverage` prints one: each file's share of
// functions, lines and branches run, and the lines not run, then every file's together.
export function coverageTable(lcov: string, dir: string): string {
  let files: FileCoverage[] = [];
  let current: FileCoverage | undefined = undefined;
  const count = (line: string): usize =>
    (Number(line.slice((line.indexOf(":") + 1) as i64)) ?? 0) as usize;
  for (const line of lcov.split("\n")) {
    if (line.startsWith("SF:")) {
      current = {
        file: line.slice(3),
        fnFound: 0,
        fnHit: 0,
        lineFound: 0,
        lineHit: 0,
        brFound: 0,
        brHit: 0,
        missed: [],
      };
      continue;
    }
    if (current === undefined) continue;
    let c: FileCoverage = current!;
    if (line.startsWith("FNF:")) c.fnFound = count(line);
    else if (line.startsWith("FNH:")) c.fnHit = count(line);
    else if (line.startsWith("LF:")) c.lineFound = count(line);
    else if (line.startsWith("LH:")) c.lineHit = count(line);
    else if (line.startsWith("BRF:")) c.brFound = count(line);
    else if (line.startsWith("BRH:")) c.brHit = count(line);
    else if (line.startsWith("DA:")) {
      const parts = line.slice(3).split(",");
      if (parts.length > 1 && parts[1]!.trim() === "0")
        c.missed.push((Number(parts[0]!) ?? 0) as usize);
    } else if (line === "end_of_record") {
      const within = relative(dir, c.file);
      if (!within.startsWith("..") && !within.startsWith("/")) {
        c.file = within;
        c.missed.sort((a, b) => (a as i64) - (b as i64));
        files.push(c);
      }
      current = undefined;
      continue;
    }
    current = c;
  }
  files.sort((a, b) => (a.file < b.file ? -1 : a.file > b.file ? 1 : 0));
  let all: FileCoverage = {
    file: "All files",
    fnFound: 0,
    fnHit: 0,
    lineFound: 0,
    lineHit: 0,
    brFound: 0,
    brHit: 0,
    missed: [],
  };
  for (const f of files) {
    all.fnFound += f.fnFound;
    all.fnHit += f.fnHit;
    all.lineFound += f.lineFound;
    all.lineHit += f.lineHit;
    all.brFound += f.brFound;
    all.brHit += f.brHit;
  }
  let width: usize = all.file.length;
  for (const f of files)
    width = Math.max(width as i64, (f.file.length + 1) as i64) as usize;
  const rule = `${"-".repeat(width + 1)}|---------|---------|------------|-------------------`;
  const row = (name: string, f: Ref<FileCoverage>): string =>
    `${name.padEnd(width)} | ${percent(f.fnHit, f.fnFound).padStart(7)} | ${percent(f.lineHit, f.lineFound).padStart(7)} | ${percent(f.brHit, f.brFound).padStart(10)} | ${lineRuns(f.missed)}`.trimEnd();
  let out: string[] = [
    rule,
    `${"File".padEnd(width)} | % Funcs | % Lines | % Branches | Uncovered Line #s`,
    rule,
    row(all.file, all),
  ];
  for (const f of files) out.push(row(` ${f.file}`, f));
  out.push(rule);
  return `${out.join("\n")}\n`;
}
