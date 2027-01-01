// The playground page core, compiled with `fishc build --target js --lib` and driven by
// `playground/public/playground.js`. Formats compiler output, diagnostics, status text, editor
// selection offsets, keyboard shortcuts, and share link validation.

export type Diagnostic = {
  line: i64;
  col: i64;
  endLine: i64;
  endCol: i64;
  severity: string;
  code: string;
  message: string;
};

export type CompilerAnswer = {
  diagnostics: Diagnostic[];
  explain: string;
  ran: boolean;
  output: string[];
  note: string;
};

export type SelectionRange = {
  start: i64;
  end: i64;
};

export type PlaygroundHost = {
  clearProblems: () => void;
  addProblem: (
    severity: string,
    placeLabel: string,
    detail: string,
    start: i64,
    end: i64,
  ) => void;
  getSource: () => string;
  setExplain: (text: string) => void;
  setOutput: (text: string) => void;
  setStatus: (text: string) => void;
};

export const WORKER_MISSING_STATUS =
  "the compiler isn't here: build it with 'fishc run scripts/playground.fsh'";

export function sampleProgram(): string {
  return [
    "function longest(a: string, b: string): string {",
    "  return a.length >= b.length ? a : b;",
    "}",
    "",
    "function main() {",
    '  const words = ["fish", "ownership", "native"];',
    '  let best = "";',
    "  for (const w of words) best = longest(best, w);",
    '  console.log("the longest word is", best);',
    "}",
    "",
  ].join("\n");
}

// The offset in `source` of a 1-based line and column.
export function textOffset(source: string, line: i64, col: i64): i64 {
  const lines = source.split("\n");
  let at: i64 = 0;
  let i: usize = 0;
  const limit = line > 1 ? ((line - 1) as usize) : 0;
  while (i < limit && i < lines.length) {
    at += (lines[i]!.length as i64) + 1;
    i += 1;
  }
  return at + col - 1;
}

export function diagnosticSelection(
  source: string,
  line: i64,
  col: i64,
  endLine: i64,
  endCol: i64,
): SelectionRange {
  const start = textOffset(source, line, col);
  const rawEnd = textOffset(source, endLine, endCol);
  const end = rawEnd > start + 1 ? rawEnd : start + 1;
  return { start, end };
}

export function formatDiagnosticDetail(d: Ref<Diagnostic>): string {
  return ` ${d.severity}[${d.code}]: ${d.message}`;
}

export function countErrors(diagnostics: Ref<Diagnostic[]>): i64 {
  let errors: i64 = 0;
  for (const d of diagnostics) {
    if (d.severity === "error") errors += 1;
  }
  return errors;
}

export function formatStatus(answer: Ref<CompilerAnswer>): string {
  const errors = countErrors(answer.diagnostics);
  if (errors > 0) {
    return errors === 1 ? "1 error" : `${errors} errors`;
  }
  if (answer.ran) return "ran";
  return answer.note;
}

export function formatOutput(answer: Ref<CompilerAnswer>): string {
  const printed = answer.output.join("\n");
  const errors = countErrors(answer.diagnostics);
  if (answer.note !== "" && errors === 0 && !answer.ran) {
    return printed === "" ? `(${answer.note})` : `${printed}\n(${answer.note})`;
  }
  return printed;
}

export function renderAnswer(
  host: PlaygroundHost,
  answer: CompilerAnswer,
): void {
  host.clearProblems();
  const source = host.getSource();
  for (const d of answer.diagnostics) {
    const sel = diagnosticSelection(source, d.line, d.col, d.endLine, d.endCol);
    host.addProblem(
      d.severity,
      `${d.line}:${d.col}`,
      formatDiagnosticDetail(d),
      sel.start,
      sel.end,
    );
  }
  host.setExplain(answer.explain);
  host.setOutput(formatOutput(answer));
  host.setStatus(formatStatus(answer));
}

export function isValidShareId(id: string): boolean {
  if (id.length !== 12) return false;
  for (let i: usize = 0; i < id.length; i++) {
    const c = id.charCodeAt(i);
    const hex = (c >= 48 && c <= 57) || (c >= 97 && c <= 102);
    if (!hex) return false;
  }
  return true;
}

export function formatMissingShare(text: string): string {
  return `// ${text}`;
}

export function keyAction(
  key: string,
  ctrlKey: boolean,
  metaKey: boolean,
): string {
  if (key === "Enter" && (ctrlKey || metaKey)) return "run";
  if (key === "Tab") return "indent";
  return "";
}
