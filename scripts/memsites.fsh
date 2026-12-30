// What fishc holds live as a stage ends, by function and by allocation site, largest first. Runs a
// `--leaks` build of fishc with FISH_MEM_STOP naming the stage, so it ends there, and reads the
// report its runtime prints at exit. Bytes are what was asked for: a `--leaks` build adds a header
// to each block, so the process is resident at more than the total here.
//   fishc run scripts/build.fsh -- --leaks -o build/fishc-leaks
// The stages are FISH_MEM_STOP's: `moves` is when the last body has been move-checked, `split` just
// before clang starts, which needs a `build` with objects to make, as with a FISH_CACHE_DIR of its own.
// `--json <path>` also writes every row to a snapshot, and `--diff` compares two snapshots, runs no
// fishc, and prints what changed by function and by site, the largest change first.
//   fishc run scripts/memsites.fsh -- <parse|moves|check|codegen|split> [--fishc <path>] [--top <n>] [--json <path>] <fishc arguments>
//   fishc run scripts/memsites.fsh -- --diff <before.json> <after.json> [--top <n>]
// as in `fishc run scripts/memsites.fsh -- check check src/main.fsh`.
// `--copies` ranks what each place copied by the stage's end instead, beside what it left live, from
// a `--copies` build, which a fishc of this source makes, as stage 0 has no such flag. Copies are the
// blocks clones fill and the structs the program's own functions store, moves included, before
// clang drops any it can do without; a string shared by a clone isn't one.
//   build/fishc build src/main.fsh --release --copies -o build/fishc-copies
//   fishc run scripts/memsites.fsh -- --copies <stage> [--fishc <path>] [--top <n>] <fishc arguments>
import { spawn } from "std:child_process";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join, resolve } from "std:path";
import {
  changes,
  copiedByFunction,
  copies,
  readSnapshot,
  sites,
  snapshot,
  snapshotJson,
  total,
  type Change,
  type Copied,
  type Report,
  type Row,
  type Snapshot,
} from "./sites.fsh";

const ROOT = resolve(import.meta.dir, "..");
const STAGES = ["parse", "moves", "check", "codegen", "split"];
const USAGE =
  "usage: fishc run scripts/memsites.fsh -- <parse|moves|check|codegen|split> [--fishc <path>] [--top <n>] [--json <path>] <fishc arguments>\n       fishc run scripts/memsites.fsh -- --copies <stage> [--fishc <path>] [--top <n>] <fishc arguments>\n       fishc run scripts/memsites.fsh -- --diff <before.json> <after.json> [--top <n>]";

function fail(message: string): never {
  console.error(`memsites: ${message}`);
  return process.exit(1);
}

function mib(bytes: usize): string {
  return `${((bytes as f64) / 1048576).toFixed(1)} MiB`;
}

// The first `top` of `rows`, one per line under `title`.
function table(title: string, rows: Ref<Row[]>, top: usize): string {
  let out = `\n${title}\n${"bytes".padStart(14)}${"count".padStart(11)}  where\n`;
  for (let i: usize = 0; i < rows.length && i < top; i++) {
    const r: Ref<Row> = rows[i]!;
    const where = r.site === "" ? r.name : `${r.site} in ${r.name}`;
    out += `${`${r.bytes}`.padStart(14)}${`${r.count}`.padStart(11)}  ${where}\n`;
  }
  if (rows.length > top)
    out += `${"".padStart(25)}  and ${rows.length - top} more\n`;
  return out;
}

// The first `top` of `rows`, one per line under `title`: what each copied, and what it left live.
function copiesTable(title: string, rows: Ref<Copied[]>, top: usize): string {
  let out = `\n${title}\n${"copied".padStart(16)}${"of it cloned".padStart(16)}${"copies".padStart(14)}${"live".padStart(14)}  where\n`;
  for (let i: usize = 0; i < rows.length && i < top; i++) {
    const r: Ref<Copied> = rows[i]!;
    const where = r.site === "" ? r.name : `${r.site} in ${r.name}`;
    out += `${`${r.bytes}`.padStart(16)}${`${r.cloned}`.padStart(16)}${`${r.count}`.padStart(14)}${`${r.live}`.padStart(14)}  ${where}\n`;
  }
  if (rows.length > top)
    out += `${"".padStart(60)}  and ${rows.length - top} more\n`;
  return out;
}

function signed(n: i64): string {
  return n > 0 ? `+${n}` : `${n}`;
}

// The first `top` of `rows`, one per line under `title`: bytes before and after, and the change.
function diffTable(title: string, rows: Ref<Change[]>, top: usize): string {
  let out = `\n${title}\n${"before".padStart(14)}${"after".padStart(14)}${"bytes".padStart(14)}${"count".padStart(11)}  where\n`;
  for (let i: usize = 0; i < rows.length && i < top; i++) {
    const c: Ref<Change> = rows[i]!;
    const where = c.site === "" ? c.name : `${c.site} in ${c.name}`;
    out += `${`${c.before}`.padStart(14)}${`${c.after}`.padStart(14)}${signed(c.bytes).padStart(14)}${signed(c.count).padStart(11)}  ${where}\n`;
  }
  if (rows.length > top)
    out += `${"".padStart(53)}  and ${rows.length - top} more\n`;
  return out;
}

function snapshotAt(path: string): Snapshot throws IoError {
  if (!existsSync(path))
    fail(`no snapshot at ${path}; write one with --json <path>`);
  try {
    return readSnapshot(readFileSync(path, "utf8"));
  } catch (e) {
    return fail(`${path}: ${(e as { message: string }).message}`);
  }
}

function diff(before: string, after: string, top: usize): void throws IoError {
  const a = snapshotAt(before);
  const b = snapshotAt(after);
  const bytes = (b.bytes as i64) - (a.bytes as i64);
  const count = (b.count as i64) - (a.count as i64);
  console.log(
    `live after ${a.stage}: ${a.count} allocations, ${a.bytes} bytes (${mib(a.bytes)}), at ${a.sites.length} sites`,
  );
  console.log(
    `live after ${b.stage}: ${b.count} allocations, ${b.bytes} bytes (${mib(b.bytes)}), at ${b.sites.length} sites`,
  );
  console.log(
    `change: ${signed(bytes)} bytes (${bytes < 0 ? "-" : bytes > 0 ? "+" : ""}${mib((bytes < 0 ? -bytes : bytes) as usize)}), ${signed(count)} allocations`,
  );
  process.stdout.write(
    diffTable("by function", changes(a.functions, b.functions), top),
  );
  process.stdout.write(diffTable("by site", changes(a.sites, b.sites), top));
}

async function main(): Promise<void> throws IoError {
  const given = process.argv.slice(2);
  const copying = given.length > 0 && given[0]! === "--copies";
  const args = copying ? given.slice(1) : given;
  const stage = args.length > 0 ? args[0]! : "";
  const diffing = stage === "--diff";
  if (diffing ? copying : !STAGES.includes(stage)) fail(USAGE);
  const flag = copying ? "--copies" : "--leaks";
  let fishc = join(ROOT, "build", copying ? "fishc-copies" : "fishc-leaks");
  let top: usize = 30;
  let json = "";
  let at: usize = diffing ? 3 : 1;
  if (diffing && args.length < 3) fail(USAGE);
  while (
    at + 1 < args.length &&
    (args[at]! === "--fishc" || args[at]! === "--top" || args[at]! === "--json")
  ) {
    if (args[at]! === "--fishc") fishc = resolve(args[at + 1]!);
    else if (args[at]! === "--json") json = resolve(args[at + 1]!);
    else if (/^\d+$/.test(args[at + 1]!)) top = Number(args[at + 1]!)! as usize;
    else fail(`--top takes a number, not '${args[at + 1]!}'`);
    at += 2;
  }
  if (diffing) {
    if (
      at !== args.length ||
      fishc !== join(ROOT, "build", "fishc-leaks") ||
      json !== ""
    )
      fail(USAGE);
    diff(resolve(args[1]!), resolve(args[2]!), top);
    return;
  }
  const rest = args.slice(at as i64);
  if (rest.length === 0 || (copying && json !== "")) fail(USAGE);
  if (!existsSync(fishc))
    fail(
      `no ${fishc}; build it with '${copying ? "build/fishc build src/main.fsh --release --copies -o build/fishc-copies" : "fishc run scripts/build.fsh -- --leaks -o build/fishc-leaks"}'`,
    );

  // `env` adds the one variable to this process's environment, which fishc needs the rest of.
  // On macOS, `/usr/bin/time -l` also reports peak memory footprint (including compressed pages).
  const timed = process.platform === "darwin" && existsSync("/usr/bin/time");
  const cmd = timed
    ? ["/usr/bin/time", "-l", "env", `FISH_MEM_STOP=${stage}`, fishc, ...rest]
    : ["env", `FISH_MEM_STOP=${stage}`, fishc, ...rest];
  const child = spawn(cmd[0]!, cmd.slice(1), {
    stdio: ["ignore", "inherit", "pipe"],
  });
  const errors = new Response(child.stderr);
  const [_code, raw] = await Promise.all([child.exited, errors.text()]);
  let text = raw;
  let footprint: usize = 0;
  if (timed) {
    const match = /\n\s*\d+\.\d+\s+real\s+/.exec(text);
    if (match !== null) {
      const idx = text.indexOf(match[0]!);
      if (idx >= 0) {
        const tail = text.slice((idx + 1) as i64);
        text = text.slice(0, idx as i64);
        const fp = /^\s*(\d+)\s+peak memory footprint$/m.exec(tail);
        if (fp !== null) footprint = Number(fp[1]!)! as usize;
      }
    }
  }
  let report: Report | undefined = undefined;
  try {
    if (copying) {
      const copied = copies(text);
      process.stderr.write(`${sites(copied.before).before}\n`);
      console.log(
        `copied by the end of ${stage}: ${copied.bytes} bytes (${mib(copied.bytes)}), at ${copied.rows.length} sites`,
      );
      if (footprint > 0)
        console.log(
          `peak memory footprint: ${footprint} bytes (${mib(footprint)})`,
        );
      process.stdout.write(
        copiesTable("by function", copiedByFunction(copied.rows), top),
      );
      process.stdout.write(copiesTable("by site", copied.rows, top));
      return;
    }
    report = sites(text);
  } catch (e) {
    process.stderr.write(text);
    fail(
      `${(e as { message: string }).message}; is ${fishc} a '${flag}' build, and does '${rest.join(" ")}' reach the ${stage} stage?`,
    );
  }
  const read = report!;
  process.stderr.write(`${read.before}\n`);
  const summed = total(read.rows);
  if (summed !== read.bytes)
    fail(
      `the report's rows hold ${summed} bytes, and its own total is ${read.bytes}`,
    );
  console.log(
    `live after ${stage}: ${read.count} allocations, ${read.bytes} bytes (${mib(read.bytes)}), at ${read.rows.length} sites`,
  );
  if (footprint > 0)
    console.log(
      `peak memory footprint: ${footprint} bytes (${mib(footprint)})`,
    );
  const s = snapshot(stage, read);
  if (json !== "") writeFileSync(json, snapshotJson(s));
  process.stdout.write(table("by function", s.functions, top));
  process.stdout.write(table("by site", s.sites, top));
}
