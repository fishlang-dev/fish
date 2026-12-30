// Ownership tutor for the language server: tracks repeated ownership diagnostics in a session,
// maps each ownership error code to its matching `fishc learn` exercise, and builds an inline
// ASCII borrow diagram from the document being edited.
import { EXERCISES, type Exercise } from "./learn.fsh";

export type TutorPos = { line: usize; character: usize };
export type TutorRange = { start: TutorPos; end: TutorPos };
export type TutorLocation = { uri: string; range: TutorRange };
export type TutorRelated = { location: TutorLocation; message: string };

export type TutorDiagInput = {
  code: string;
  message: string;
  range: TutorRange;
  related: TutorRelated[];
};

export type TutorOptions = {
  enabled?: boolean;
  threshold?: i64;
};

export type TutorOffer = {
  code: string;
  occurrences: i64;
  threshold: i64;
  exercise: string;
  file: string;
  title: string;
  command: string;
  why: string;
  hint: string;
  diagram: string;
};

export const DEFAULT_TUTOR_ENABLED = true;
export const DEFAULT_TUTOR_THRESHOLD: i64 = 3;
export const LEARN_COMMAND = "fsh.learn";

// Strips the trailing `.fsh` suffix from an exercise file name to form its exercise id.
export function exerciseId(file: string): string {
  return file.endsWith(".fsh") ? file.slice(0, (file.length - 4) as i64) : file;
}

function findExerciseByFile(file: string): Exercise | undefined {
  for (const e of EXERCISES) if (e.file === file) return e.clone();
  return undefined;
}

// The `fishc learn` exercise that teaches the concept behind an ownership diagnostic code, or
// undefined when the code is not an ownership diagnostic with a matching exercise.
export function exerciseFor(
  code: string,
  message: string = "",
): Exercise | undefined {
  if (!code.startsWith("E02")) return undefined;
  if (code === "E0206") {
    if (
      message.includes("'this'") ||
      message.includes("this.") ||
      message.includes("method")
    )
      return findExerciseByFile("12_methods.fsh");
    return findExerciseByFile("03_mutable_borrows.fsh");
  }
  if (code === "E0204") return findExerciseByFile("06_lifetimes.fsh");
  if (code === "E0205") return findExerciseByFile("01_moves.fsh");
  if (code === "E0208") return findExerciseByFile("05_constants.fsh");
  if (code === "E0212") return findExerciseByFile("03_mutable_borrows.fsh");
  if (code === "E0213") return findExerciseByFile("02_clones.fsh");
  if (code === "E0214") return findExerciseByFile("02_clones.fsh");
  if (code === "E0215") return findExerciseByFile("01_moves.fsh");
  for (const e of EXERCISES) if (e.error === code) return e.clone();
  return undefined;
}

export function isTutorCode(code: string): boolean {
  return exerciseFor(code) !== undefined;
}

function firstLine(text: string): string {
  const nl = text.indexOf("\n");
  return nl < 0 ? text : text.slice(0, nl);
}

function isIdentChar(ch: usize): boolean {
  return (
    (ch >= 65 && ch <= 90) ||
    (ch >= 97 && ch <= 122) ||
    (ch >= 48 && ch <= 57) ||
    ch === 95 ||
    ch === 36
  );
}

function isIdentStart(ch: usize): boolean {
  return (
    (ch >= 65 && ch <= 90) ||
    (ch >= 97 && ch <= 122) ||
    ch === 95 ||
    ch === 36
  );
}

// Extracts the root variable name from single-quoted text in a diagnostic message, e.g.
// `'scores'` or `'point.x'` -> `point`.
function quotedName(message: string): string | undefined {
  let at: i64 = 0;
  while (at < (message.length as i64)) {
    const open = message.indexOf("'", at);
    if (open < 0) break;
    const close = message.indexOf("'", open + 1);
    if (close < 0) break;
    const inner = message.slice(open + 1, close);
    const dot = inner.indexOf(".");
    const root = dot < 0 ? inner : inner.slice(0, dot);
    if (root.length > 0 && isIdentStart(root.charCodeAt(0) as usize)) {
      let ok = true;
      for (let i: usize = 1; i < root.length; i++) {
        if (!isIdentChar(root.charCodeAt(i) as usize)) {
          ok = false;
          break;
        }
      }
      if (ok && root !== "const" && root !== "let" && root !== "Ref" && root !== "Mut")
        return root;
    }
    at = close + 1;
  }
  return undefined;
}

// Extracts the identifier starting at or covering `col` on `line`.
function identAt(line: string, col: usize): string | undefined {
  if (col >= line.length) return undefined;
  let start = col;
  while (start > 0 && isIdentChar(line.charCodeAt(start - 1) as usize))
    start -= 1;
  let end = start;
  while (end < line.length && isIdentChar(line.charCodeAt(end) as usize))
    end += 1;
  if (end <= start) return undefined;
  const word = line.slice(start as i64, end as i64);
  return isIdentStart(word.charCodeAt(0) as usize) ? word : undefined;
}

// Finds a whole-word occurrence of `name` in `line` starting from `from`, or -1.
function findWord(line: string, name: string, from: usize = 0): i64 {
  let at = from as i64;
  while (at <= ((line.length as i64) - (name.length as i64))) {
    const hit = line.indexOf(name, at);
    if (hit < 0) return -1;
    const beforeOk =
      hit === 0 || !isIdentChar(line.charCodeAt((hit - 1) as usize) as usize);
    const afterAt = (hit as usize) + name.length;
    const afterOk =
      afterAt >= line.length || !isIdentChar(line.charCodeAt(afterAt) as usize);
    if (beforeOk && afterOk) return hit;
    at = hit + 1;
  }
  return -1;
}

function originLabelFor(code: string, declLine: string): string {
  if (code === "E0206") {
    if (declLine.includes("Ref<")) return "borrowed read-only here (Ref)";
    return "shared borrow declared here";
  }
  if (code === "E0207") return "declared const here";
  if (code === "E0208") return "declared read-only here";
  if (code === "E0202") return "owner or borrow declared here";
  return "declared here";
}

// Scans upward from `errLine - 1` for a declaration or parameter binding of `name`.
function findOriginSite(
  lines: Ref<string[]>,
  errLine: usize,
  name: string,
  code: string,
): { line: usize; col: usize; width: usize; label: string } | undefined {
  const limit: usize = errLine > 40 ? errLine - 40 : 0;
  let i = errLine;
  while (i > limit) {
    i -= 1;
    const line = lines[i]!;
    const hit = findWord(line, name, 0);
    if (hit < 0) continue;
    const col = hit as usize;
    const before = line.slice(0, hit).trim();
    const after = line.slice((col + name.length) as i64).trim();
    const isDecl =
      before.endsWith("const") ||
      before.endsWith("let") ||
      before.endsWith("using") ||
      after.startsWith(":");
    if (isDecl) {
      return {
        line: i,
        col,
        width: name.length,
        label: originLabelFor(code, line),
      };
    }
  }
  return undefined;
}

type Site = {
  line: usize;
  col: usize;
  width: usize;
  label: string;
  order: usize;
};

// Renders an inline ASCII borrow diagram referencing the actual source lines and spans of `src`
// for the ownership diagnostic `diag`.
export function buildBorrowDiagram(
  src: string,
  uri: string,
  diag: Ref<TutorDiagInput>,
): string {
  let lines = src.split("\n");
  if (lines.length > 0 && lines[lines.length - 1]! === "") lines.pop();
  if (lines.length === 0) return "";

  const lastIdx = lines.length - 1;
  const errLine = Math.min(diag.range.start.line, lastIdx);
  const errCol = Math.min(diag.range.start.character, lines[errLine]!.length);
  const rawWidth: usize =
    diag.range.end.line === diag.range.start.line &&
    diag.range.end.character > diag.range.start.character
      ? diag.range.end.character - diag.range.start.character
      : 1;
  const errWidth = Math.max(
    1,
    Math.min(rawWidth, Math.max(1, lines[errLine]!.length - errCol)),
  );

  let sites: Site[] = [];
  for (const r of diag.related) {
    if (r.location.uri !== uri) continue;
    const rl = Math.min(r.location.range.start.line, lastIdx);
    const rc = Math.min(r.location.range.start.character, lines[rl]!.length);
    const rw: usize =
      r.location.range.end.line === r.location.range.start.line &&
      r.location.range.end.character > r.location.range.start.character
        ? r.location.range.end.character - r.location.range.start.character
        : 1;
    sites.push({
      line: rl,
      col: rc,
      width: Math.max(1, Math.min(rw, Math.max(1, lines[rl]!.length - rc))),
      label: firstLine(r.message),
      order: sites.length,
    });
  }

  if (sites.length === 0) {
    const varName =
      quotedName(diag.message) ?? identAt(lines[errLine]!, errCol);
    if (varName !== undefined) {
      const origin = findOriginSite(lines, errLine, varName!, diag.code);
      if (origin !== undefined) {
        sites.push({
          line: origin!.line,
          col: origin!.col,
          width: origin!.width,
          label: origin!.label,
          order: sites.length,
        });
      }
    }
  }

  sites.push({
    line: errLine,
    col: errCol,
    width: errWidth,
    label: `[${diag.code}] ${firstLine(diag.message)}`,
    order: sites.length,
  });

  sites.sort((a, b) =>
    a.line !== b.line
      ? a.line < b.line
        ? -1
        : 1
      : a.col !== b.col
        ? a.col < b.col
          ? -1
          : 1
        : a.order < b.order
          ? -1
          : 1,
  );

  const minLine = sites[0]!.line;
  const maxLine = sites[sites.length - 1]!.line;
  const gutter = String(maxLine + 1).length;
  const showAll = maxLine - minLine <= 5;

  let linesToRender: usize[] = [];
  if (showAll) {
    for (let ln = minLine; ln <= maxLine; ln++) linesToRender.push(ln);
  } else {
    for (const s of sites) {
      if (
        linesToRender.length === 0 ||
        linesToRender[linesToRender.length - 1]! !== s.line
      )
        linesToRender.push(s.line);
    }
  }

  let out: string[] = [];
  for (let idx: usize = 0; idx < linesToRender.length; idx++) {
    const ln = linesToRender[idx]!;
    if (idx > 0 && ln > linesToRender[idx - 1]! + 1) {
      out.push(` ${" ".repeat(gutter)} | |  ...`);
    }
    const numStr = String(ln + 1);
    const pad = " ".repeat(gutter - numStr.length);
    const flow =
      minLine === maxLine
        ? "  "
        : ln === minLine
          ? "+-"
          : ln === maxLine
            ? "+>"
            : "| ";
    out.push(` ${pad}${numStr} | ${flow} ${lines[ln]!}`);
    const contFlow = minLine === maxLine || ln === maxLine ? "  " : "| ";
    for (const s of sites) {
      if (s.line !== ln) continue;
      out.push(
        ` ${" ".repeat(gutter)} | ${contFlow} ${" ".repeat(s.col)}${"^".repeat(s.width)} ${s.label}`,
      );
    }
  }
  return out.join("\n");
}

// Formats the tutor offer as a markdown section for `textDocument/hover`.
export function formatTutorHover(offer: Ref<TutorOffer>): string {
  let out = `**Ownership tutor** (seen ${offer.occurrences} times): Practice \`${offer.title}\` with \`${offer.command}\`\n\n${offer.why}`;
  if (offer.diagram !== "") out += `\n\n\`\`\`text\n${offer.diagram}\n\`\`\``;
  return out;
}

// Formats the tutor offer as a concise diagnostic related-information message.
export function formatTutorNote(offer: Ref<TutorOffer>): string {
  let out = `Ownership tutor (${offer.occurrences}x ${offer.code}): practice '${offer.title}' with '${offer.command}'`;
  if (offer.diagram !== "") out += `\n${offer.diagram}`;
  return out;
}

// Session-scoped tracker for repeated ownership diagnostics in the language server.
export class OwnershipTutor {
  enabled: boolean;
  threshold: i64;
  counts: Map<string, i64>;
  lastTexts: Map<string, string>;

  constructor() {
    this.enabled = DEFAULT_TUTOR_ENABLED;
    this.threshold = DEFAULT_TUTOR_THRESHOLD;
    this.counts = new Map<string, i64>();
    this.lastTexts = new Map<string, string>();
  }

  configure(this: Mut<this>, options: Ref<TutorOptions>): void {
    if (options.enabled !== undefined) this.enabled = options.enabled!;
    if (options.threshold !== undefined && options.threshold! >= 1)
      this.threshold = options.threshold!;
  }

  // Records ownership diagnostic codes produced for `uri` at `text`. Re-checking the same
  // unchanged text does not double-count; each distinct edit or open increments each present
  // ownership code once.
  record(
    this: Mut<this>,
    uri: string,
    text: string,
    codes: Ref<string[]>,
  ): void {
    const prev = this.lastTexts.get(uri);
    if (prev !== undefined && prev! === text) return;
    this.lastTexts.set(uri, text);
    let seen = new Set<string>();
    for (const code of codes) {
      if (!isTutorCode(code) || seen.has(code)) continue;
      seen.add(code);
      const count = this.counts.get(code) ?? 0;
      this.counts.set(code, count + 1);
    }
  }

  closed(this: Mut<this>, uri: string): void {
    this.lastTexts.delete(uri);
  }

  countOf(code: string): i64 {
    return this.counts.get(code) ?? 0;
  }

  isActive(code: string): boolean {
    return (
      this.enabled && isTutorCode(code) && this.countOf(code) >= this.threshold
    );
  }

  // Builds the tutor offer for `diag` in `src` when enabled and `diag.code` has reached the
  // configured threshold, or undefined otherwise.
  offer(
    uri: string,
    src: string,
    diag: Ref<TutorDiagInput>,
  ): TutorOffer | undefined {
    if (!this.isActive(diag.code)) return undefined;
    const ex = exerciseFor(diag.code, diag.message);
    if (ex === undefined) return undefined;
    const id = exerciseId(ex!.file);
    return {
      code: diag.code,
      occurrences: this.countOf(diag.code),
      threshold: this.threshold,
      exercise: id,
      file: ex!.file,
      title: ex!.title,
      command: `fishc learn ${id}`,
      why: ex!.why,
      hint: ex!.hint,
      diagram: buildBorrowDiagram(src, uri, diag),
    };
  }
}
