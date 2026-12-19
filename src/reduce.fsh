// `fishc reduce`: a program that makes fishc fail inside itself, shrunk to a smaller one failing
// with the same message at the same place, written as a test program.
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";

// How a run of fishc on a program ended: its exit status, or the signal that ended it.
export type Ending = {
  status: i64 | null;
  signal: string | null;
  stderr: string;
};

// What a failure inside fishc says and where it happened, with each of `names` (the program's file
// names) blanked; "" when the run succeeded or stopped at a compile error, which is fishc working.
export function failureOf(ending: Ref<Ending>, names: Ref<string[]>): string {
  let stderr = ending.stderr;
  for (const name of names)
    if (name !== "") stderr = stderr.replaceAll(name, "<program>");
  const lines = stderr.split("\n");
  const at = lines.findIndex((l) => l.startsWith("panicked at "));
  if (at >= 0)
    return `${lines[at as usize]!}\n${at + 1 < (lines.length as i64) ? lines[(at + 1) as usize]! : ""}`.trimEnd();
  if (ending.signal !== null) return `killed by ${ending.signal!}`;
  if (
    ending.status === 0 ||
    stderr.includes("error[") ||
    stderr.includes("error: could not compile")
  )
    return "";
  const first =
    lines.find((l) => l.trim() !== "") ?? `exit ${ending.status ?? -1}`;
  // clang's complaint names the IR file and its line, which change as the program shrinks.
  if (first === "clang failed:") {
    const said = lines.find((l) => l.includes("error: "));
    if (said !== undefined)
      return `${first}\n${said!.slice(said!.indexOf("error: "))}`;
  }
  return first;
}

// The line that closes the brackets `lines[at]` leaves open, or -1 when it opens none. Brackets in
// strings and comments are counted too: a wrong guess only makes a candidate that doesn't fail.
export function closing(lines: Ref<string[]>, at: i64): i64 {
  let depth = 0;
  for (let i = at; i < (lines.length as i64); i++) {
    for (const c of lines[i as usize]!) {
      if (c === "{" || c === "(" || c === "[") depth++;
      else if (c === "}" || c === ")" || c === "]") depth--;
    }
    if (depth <= 0) return i === at ? -1 : i;
  }
  return -1;
}

// `items` without those from `from` up to `to`.
function without(items: Ref<string[]>, from: i64, to: i64): string[] {
  return items
    .slice(0, from)
    .concat(items.slice(Math.min(to, items.length as i64)));
}

function joined(lines: Ref<string[]>): string {
  return lines.length === 0 ? "" : `${lines.join("\n")}\n`;
}

// The smallest text found that `fails` still holds for, starting from `text`: blocks go whole or
// leave their braces, then runs of lines from half the program down to single lines, then single
// words, over again until a round removes nothing.
export function reduce(text: string, fails: (text: string) => boolean): string {
  let lines = text.split("\n");
  if (lines.length > 0 && lines[lines.length - 1]! === "") lines.pop();
  let changed = true;
  while (changed) {
    changed = false;
    let i: i64 = 0;
    while (i < (lines.length as i64)) {
      const end = closing(lines, i);
      if (end > i) {
        const whole = without(lines, i, end + 1);
        if (fails(joined(whole))) {
          lines = whole;
          changed = true;
          continue;
        }
        const emptied = without(lines, i + 1, end);
        if (end > i + 1 && fails(joined(emptied))) {
          lines = emptied;
          changed = true;
        }
      }
      i++;
    }
    let size = ((lines.length as i64) + 1) >> 1;
    while (size >= 1) {
      let at: i64 = 0;
      while (at < (lines.length as i64)) {
        const fewer = without(lines, at, at + size);
        if (fails(joined(fewer))) {
          lines = fewer;
          changed = true;
        } else at += size;
      }
      if (size === 1) break;
      size = (size + 1) >> 1;
    }
    for (let k: usize = 0; k < lines.length; k++) {
      // Split on single spaces, so the indentation's empty words stay.
      let words = lines[k]!.split(" ");
      let w: i64 = 0;
      while (w < (words.length as i64)) {
        if (words[w as usize]! === "" || words.length === 1) {
          w++;
          continue;
        }
        let tried = lines.clone();
        tried[k] = without(words, w, w + 1).join(" ");
        if (fails(joined(tried))) {
          words = without(words, w, w + 1);
          lines = tried;
          changed = true;
        } else w++;
      }
    }
  }
  return joined(lines);
}

// `fishc <command> <file>` run in `dir`.
function ranOn(
  command: string,
  file: string,
  dir: string,
  out: string,
): Ending {
  const args =
    command === "build" ? ["build", file, "-o", out] : ["check", file];
  // No time limit, so a candidate fishc loops on stalls the run; the best program so
  // far is already written, and a limit can come once child_process's timeout is in stage 0.
  const done = spawnSync(process.execPath, args, { cwd: dir });
  if (done.error !== null) return { status: 0, signal: null, stderr: "" };
  return {
    status: done.status,
    signal: done.signal,
    stderr: new TextDecoder().decode(done.stderr),
  };
}

function written(path: string, header: string, text: string): void {
  try {
    writeFileSync(path, `${header}${text}`);
  } catch (e) {
    console.error(`fishc reduce: can't write '${path}': ${e.message}`);
    process.exit(1);
  }
}

function cleared(path: string): void {
  try {
    rmSync(path, { recursive: true, force: true });
  } catch (_e) {}
}

// `fishc reduce <file> [-o <out>]`: the exit code. Candidates are written beside `file`, so its
// imports and fish.toml resolve as they do for it.
export function reduceProgram(file: string, out: string | undefined): i64 {
  const dir = dirname(file);
  const stem = basename(file).replace(/\.fsh$/, "");
  const target = out ?? join(dir, `${stem}.reduced.fsh`);
  const candidate = join(dir, `.${stem}.reduce.fsh`);
  // The candidate's name first: it may hold the file's.
  const names = [basename(candidate), basename(file)];
  let scratch = "";
  try {
    scratch = mkdtempSync(join(tmpdir(), "fishc-reduce-"));
  } catch (e) {
    console.error(`fishc reduce: can't make a scratch directory: ${e.message}`);
    return 1;
  }
  const binary = join(scratch, "program");
  let text = "";
  try {
    text = readFileSync(file, "utf8");
  } catch (e) {
    console.error(`fishc reduce: can't read '${file}': ${e.message}`);
    return 1;
  }
  let command = "check";
  let failure = failureOf(ranOn(command, file, dir, binary), names);
  if (failure === "") {
    command = "build";
    failure = failureOf(ranOn(command, file, dir, binary), names);
  }
  if (failure === "") {
    cleared(scratch);
    console.error(
      `fishc reduce: '${file}' doesn't make fishc fail inside itself: it checks and builds, or stops at a compile error`,
    );
    return 1;
  }
  const header = `// Reduced by fishc reduce from ${basename(file)}: 'fishc ${command}' fails inside fishc with\n${failure
    .split("\n")
    .map((l) => `// ${l}`)
    .join("\n")}\n`;
  console.error(`fishc reduce: 'fishc ${command}' fails with:\n${failure}`);
  let runs = 0;
  let best = text.split("\n").length;
  const reduced = reduce(text, (tried) => {
    runs++;
    written(candidate, "", tried);
    if (failureOf(ranOn(command, candidate, dir, binary), names) !== failure)
      return false;
    const size = tried.split("\n").length;
    if (size < best) {
      best = size;
      written(target, header, tried);
    }
    return true;
  });
  written(target, header, reduced);
  cleared(candidate);
  cleared(scratch);
  console.error(
    `fishc reduce: wrote ${target}: ${reduced.split("\n").length - 1} of ${text.split("\n").length} lines, after ${runs} runs`,
  );
  return 0;
}
