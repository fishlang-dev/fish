// The golden runner's `--update`: a failing program's `// expect:` and `// error:` lines rewritten
// from what it printed, and the change, as `- old` and `+ new` lines.
import { directive, type Outcome } from "./harness.fsh";

// A program's text with its expectations rewritten, and the lines changed; or why it can't be.
export type Rewrite = { src: string; changes: string[]; problem: string };

const EXPECT = "// expect: ";
const ERROR = "// error: ";

// A printed error's header: `<file>:<line>:<col>: error[E0000]: <message>`.
type Printed = { at: string; code: string; message: string };

function printedErrors(text: string): Printed[] {
  let found: Printed[] = [];
  for (const line of text.split("\n")) {
    const m = /^.*:(\d+):(\d+): error\[(E\d+)\]: (.*)$/.exec(line);
    if (m !== null) found.push({ at: `${m[1]!}:${m[2]!}`, code: m[3]!, message: m[4]! });
  }
  return found;
}

// The printed error in the form a stated line uses: with its place and code, its code, or bare.
function sameForm(stated: string, e: Ref<Printed>): string {
  if (/^\d+:\d+: error\[/.test(stated)) return `${e.at}: error[${e.code}]: ${e.message}`;
  if (stated.startsWith("error[")) return `error[${e.code}]: ${e.message}`;
  return e.message;
}

function marked(lines: Ref<string[]>, marker: string): i64[] {
  let at: i64[] = [];
  for (let i = 0; i < lines.length; i++) if (lines[i]!.includes(marker)) at.push(i as i64);
  return at;
}

// The line with what follows its marker replaced.
function restated(line: string, marker: string, value: string): string {
  return line.slice(0, line.indexOf(marker) + (marker.length as i64)) + value;
}

function errorsRewritten(src: string, run: Ref<Outcome>): Rewrite {
  let lines = src.split("\n");
  const stated = marked(lines, ERROR);
  const printed = printedErrors(run.printed);
  if (printed.length !== stated.length) return { src, changes: [], problem: `it printed ${printed.length} error(s) for its ${stated.length} '// error:' line(s); update them by hand` };
  let changes: string[] = [];
  for (let k = 0; k < stated.length; k++) {
    const i = stated[k]! as usize;
    const old = lines[i]!.slice(lines[i]!.indexOf(ERROR) + (ERROR.length as i64));
    if (run.printed.includes(old)) continue;
    const line = restated(lines[i]!, ERROR, sameForm(old, printed[k]!));
    changes.push(`- ${lines[i]!}`);
    changes.push(`+ ${line}`);
    lines[i] = line;
  }
  return { src: lines.join("\n"), changes, problem: "" };
}

function expectsRewritten(src: string, stdout: string): Rewrite {
  if (stdout !== "" && !stdout.endsWith("\n")) return { src, changes: [], problem: "its stdout doesn't end in a newline, which '// expect:' lines can't state" };
  const wanted: string[] = stdout === "" ? [] : stdout.slice(0, (stdout.length as i64) - 1).split("\n");
  let lines = src.split("\n");
  const stated = marked(lines, EXPECT);
  let changes: string[] = [];
  const shared = Math.min(stated.length as i64, wanted.length as i64);
  for (let k = 0; k < shared; k++) {
    const i = stated[k as usize]! as usize;
    const line = restated(lines[i]!, EXPECT, wanted[k as usize]!);
    if (line === lines[i]!) continue;
    changes.push(`- ${lines[i]!}`);
    changes.push(`+ ${line}`);
    lines[i] = line;
  }
  // Surplus lines go from the last, so the places of those before stay put.
  for (let k = (stated.length as i64) - 1; k >= shared; k--) {
    const i = stated[k as usize]! as usize;
    const line = lines[i]!;
    changes.push(`- ${line}`);
    if (line.trim().startsWith(EXPECT)) lines.splice(i as i64, 1);
    else {
      const kept = line.slice(0, line.indexOf(EXPECT)).trimEnd();
      changes.push(`+ ${kept}`);
      lines[i] = kept;
    }
  }
  if (wanted.length > stated.length) {
    // After the last `// expect:`, in its indentation, or after the program's last line.
    let after = stated.length > 0 ? stated[stated.length - 1]! : -1;
    let indent = "";
    if (after >= 0) {
      const last = lines[after as usize]!;
      indent = last.slice(0, (last.length as i64) - (last.trimStart().length as i64));
    } else {
      after = (lines.length as i64) - 1;
      while (after >= 0 && lines[after as usize]!.trim() === "") after--;
    }
    for (let k = stated.length; k < wanted.length; k++) {
      const line = `${indent}${EXPECT}${wanted[k]!}`;
      changes.push(`+ ${line}`);
      after++;
      lines.splice(after, 0, line);
    }
  }
  return { src: lines.join("\n"), changes, problem: "" };
}

// A failing program's text with the expectations its run contradicts rewritten from the run.
export function rewritten(src: string, run: Ref<Outcome>): Rewrite {
  const errors = directive(src, "error");
  if (run.failed) {
    if (errors.length === 0) return { src, changes: [], problem: "it failed to build, and states no '// error:' to update" };
    return errorsRewritten(src, run);
  }
  if (errors.length > 0) return { src, changes: [], problem: "it built, but states an error" };
  if (src.includes("// mode: parse") || src.includes("// mode: llvm")) return { src, changes: [], problem: "only '// expect:' and '// error:' lines are updated" };
  if (run.timedOut) return { src, changes: [], problem: "it ran past its time limit" };
  return expectsRewritten(src, run.stdout);
}

// A file's text with the case `name`'s lines, those after its `// case:` line up to the next,
// replaced by `body`.
export function caseReplaced(file: string, name: string, body: string): string {
  let lines = file.split("\n");
  let start = -1;
  for (let i = 0; i < lines.length; i++) if (lines[i]!.startsWith("// case: ") && lines[i]!.slice(9).trim() === name) start = i as i64;
  if (start < 0) return file;
  let end = start + 1;
  while (end < (lines.length as i64) && !lines[end as usize]!.startsWith("// case: ")) end++;
  return [...lines.slice(0, start + 1), ...body.split("\n"), ...lines.slice(end)].join("\n");
}
