// `fishc compare`: a TypeScript program run under Bun beside its Fish port, given the same
// arguments, stdin and environment, and their stdout, stderr and exit codes compared.
import { spawnSync } from "std:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";

// What one run printed and how it ended: an exit code, or the signal that ended it.
export type Outcome = { stdout: string; stderr: string; exit: string };

export type Comparison = { same: boolean; report: string };

// The report's lines for one stream: `same`, or the first line the two disagree on, numbered
// from 1 and quoted so whitespace shows.
function streamReport(name: string, original: string, port: string): string {
  if (original === port) return `${name}: same\n`;
  const a = original.split("\n");
  const b = port.split("\n");
  let i: usize = 0;
  while (i < a.length && i < b.length && a[i]! === b[i]!) i++;
  const shown = (lines: Ref<string[]>): string =>
    i < lines.length ? JSON.stringify(lines[i]!) : "<nothing>";
  return `${name}: differs at line ${i + 1}\n  original: ${shown(a)}\n  port:     ${shown(b)}\n`;
}

export function comparison(
  original: Ref<Outcome>,
  port: Ref<Outcome>,
): Comparison {
  let report =
    streamReport("stdout", original.stdout, port.stdout) +
    streamReport("stderr", original.stderr, port.stderr);
  let differing: string[] = [];
  if (original.stdout !== port.stdout) differing.push("stdout");
  if (original.stderr !== port.stderr) differing.push("stderr");
  if (original.exit === port.exit)
    report += `exit code: same (${original.exit})\n`;
  else {
    report += `exit code: differs\n  original: ${original.exit}\n  port:     ${port.exit}\n`;
    differing.push("exit code");
  }
  report +=
    differing.length === 0
      ? "the port matches the original\n"
      : `the port differs from the original in ${differing.join(", ")}\n`;
  return { same: differing.length === 0, report };
}

/** @throws {IoError} */
export function outcomeOf(command: string[], input: u8[]): Outcome {
  const run = spawnSync(command[0]!, command.slice(1), { input });
  const failed = run.error;
  if (failed !== null) throw failed;
  const decoder = new TextDecoder();
  const exit =
    run.signal !== null ? `signal ${run.signal!}` : `${run.status ?? 1}`;
  return {
    stdout: decoder.decode(run.stdout),
    stderr: decoder.decode(run.stderr),
    exit,
  };
}

// Builds the port with this fishc, runs both, prints the comparison and gives fishc's exit code:
// 0 when they match, 1 when they differ, 2 when either can't be run.
/** @throws {IoError} */
export function compareRuns(
  original: string,
  port: string,
  args: string[],
): i64 {
  const bun = Bun.which("bun");
  if (bun === null) {
    console.error(
      "fishc compare: running the original needs Bun; install it so 'bun' is on PATH",
    );
    return 2;
  }
  for (const file of [original, port]) {
    if (!existsSync(file)) {
      console.error(`fishc compare: can't find '${file}'`);
      return 2;
    }
  }
  const dir = mkdtempSync(join(tmpdir(), "fishc-compare-"));
  try {
    const binary = join(dir, "port");
    const built = Bun.spawnSync(
      [process.execPath, "build", port, "-o", binary],
      { stdout: "inherit", stderr: "inherit" },
    );
    if (built.exitCode !== 0) {
      console.error(`fishc compare: the port '${port}' didn't build`);
      return 2;
    }
    // A terminal's input can't be given to both, so neither gets any.
    const terminal =
      Bun.spawnSync(["sh", "-c", "test -t 0"], { stdin: "inherit" })
        .exitCode === 0;
    const input: u8[] = terminal ? [] : readFileSync(0);
    const a = outcomeOf([bun!, "run", original, ...args], input.clone());
    const b = outcomeOf([binary, ...args], input);
    const result = comparison(a, b);
    process.stdout.write(result.report);
    return result.same ? 0 : 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
