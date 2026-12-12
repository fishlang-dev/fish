// The bootstrap fixpoint: a native fishc given with `--from` builds the compiler's own
// source into a second fishc, that one builds a third, and each prints the source's IR. The second
// and third generations' IR must be identical. Each builds src in place; `--out <dir>` keeps the
// binaries and IR there. Run by hand: the two builds take about an hour and a half. Where two
// generations differ, it names the first function whose define differs and diffs that function
// alone; `--compare <a.ll> <b.ll>` does only that, for two IR files already printed.
//   fishc run scripts/fixpoint.fsh -- --from <fishc> [--out <dir>]
//   fishc run scripts/fixpoint.fsh -- --compare <a.ll> <b.ll>
import { spawnSync } from "std:child_process";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { definesIn } from "../src/emit.fsh";

// The value after `flag` in the arguments, or undefined.
function option(args: Ref<string[]>, flag: string): string | undefined {
  for (let i: usize = 0; i + 1 < args.length; i++)
    if (args[i]! === flag) return args[i + 1]!.clone();
  return undefined;
}

// Runs `fishc build main.fsh --release` in `src` with `args`, sending its stdout to `into`, and
// says how long it took; the IR runs to hundreds of megabytes, so it goes to a file, not a string.
function build(
  fishc: string,
  src: string,
  args: string[],
  into: string,
  label: string,
): boolean {
  const started = performance.now();
  const r = spawnSync(
    "sh",
    [
      "-c",
      'out=$1; shift; exec "$0" build main.fsh --release "$@" > "$out"',
      fishc,
      into,
      ...args,
    ],
    { cwd: src },
  );
  console.log(
    `${label} in ${Math.round((performance.now() - started) / 1000)}s`,
  );
  if (r.status === 0) return true;
  console.error(
    `${fishc} build ${args.join(" ")} exited with ${r.status ?? -1}:\n${new TextDecoder().decode(r.stderr).slice(0, 4000)}`,
  );
  return false;
}

// How two IR files differ, or undefined when they are the same: the first define of `a`, in its
// order, that `b` leaves out or writes otherwise, with `diff -u` of that function alone; else the
// first function only `b` defines; else, when every define matches, where cmp says they part.
function difference(
  a: string,
  b: string,
  out: string,
): string | undefined throws IoError {
  const r = spawnSync("cmp", [a, b]);
  if (r.status === 0) return undefined;
  const at = new TextDecoder().decode(r.stdout).trim();
  const left = definesIn(readFileSync(a, "utf8").split("\n"));
  const right = definesIn(readFileSync(b, "utf8").split("\n"));
  for (const [name, body] of left) {
    const other = right.get(name);
    if (other === undefined) return `function ${name} is defined only in ${a}`;
    if (other !== body) {
      const x = join(out, "differs.a.ll");
      const y = join(out, "differs.b.ll");
      writeFileSync(x, `${body}\n`);
      writeFileSync(y, `${other!}\n`);
      const d = spawnSync("diff", ["-u", "--label", a, "--label", b, x, y]);
      return `first in function ${name}:\n${new TextDecoder().decode(d.stdout).trimEnd()}`;
    }
  }
  for (const name of right.keys())
    if (!left.has(name)) return `function ${name} is defined only in ${b}`;
  return `every function matches; outside them, ${at}`;
}

function main(): void throws IoError {
  const args = process.argv.slice(2);
  const compare = args.indexOf("--compare");
  if (compare >= 0 && compare + 2 < (args.length as i64)) {
    const a = args[(compare + 1) as usize]!;
    const b = args[(compare + 2) as usize]!;
    const scratch = mkdtempSync(join(tmpdir(), "fish-fixpoint-"));
    const d = difference(a, b, scratch);
    rmSync(scratch, { recursive: true, force: true });
    console.log(
      d === undefined ? "identical IR" : `${a} and ${b} differ: ${d}`,
    );
    process.exit(d === undefined ? 0 : 1);
  }
  const from = option(args, "--from");
  if (from === undefined) {
    console.error(
      "usage: fishc run scripts/fixpoint.fsh -- --from <fishc> [--out <dir>] | --compare <a.ll> <b.ll>",
    );
    process.exit(2);
  }
  const root = join(import.meta.dir, "..");
  const out =
    option(args, "--out") ?? mkdtempSync(join(tmpdir(), "fish-fixpoint-"));
  const src = join(root, "src");
  mkdirSync(out, { recursive: true });
  let fishc: string = from!;
  for (let gen = 1; gen <= 3; gen++) {
    if (
      !build(
        fishc,
        src,
        ["--emit-llvm"],
        join(out, `gen${gen}.ll`),
        `generation ${gen} printed the IR`,
      )
    )
      process.exit(1);
    if (gen === 3) break;
    const next = join(out, `gen${gen + 1}`);
    if (
      !build(
        fishc,
        src,
        ["-o", next],
        join(out, `gen${gen + 1}.out`),
        `generation ${gen + 1} built by generation ${gen}`,
      )
    )
      process.exit(1);
    fishc = next;
  }
  const native = difference(join(out, "gen1.ll"), join(out, "gen2.ll"), out);
  console.log(
    native === undefined
      ? "generations 1 and 2 emit identical IR"
      : `generations 1 and 2 differ: ${native}`,
  );
  const fixpoint = difference(join(out, "gen2.ll"), join(out, "gen3.ll"), out);
  console.log(
    fixpoint === undefined
      ? `fixpoint: generations 2 and 3 emit identical IR (${statSync(join(out, "gen3.ll")).size} bytes)`
      : `no fixpoint: generations 2 and 3 differ: ${fixpoint}`,
  );
  console.log(`kept in ${out}`);
  process.exit(fixpoint === undefined ? 0 : 1);
}
