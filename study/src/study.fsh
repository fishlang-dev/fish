// The study page core, compiled with `fishc build --target js --lib` and driven by
// `study/public/study.js`. Evaluates compiler answers against task expectations, extracts bounded
// error-code lists, formats diagnostics and output, and constructs study event payloads.

export type StudyDiagnostic = {
  line: i64;
  col: i64;
  severity: string;
  code: string;
  message: string;
};

export type StudyAnswer = {
  diagnostics: StudyDiagnostic[];
  ran: boolean;
  output: string[];
  note: string;
};

export type StudyEvent = {
  session: string;
  task: string;
  kind: string;
  codes: string[];
  ms: i64;
};

export type StudyHost = {
  clearProblems: () => void;
  addProblem: (severity: string, text: string) => void;
  setOutput: (text: string) => void;
  setVerdict: (text: string) => void;
  recordEvent: (kind: string, codes: string[]) => void;
};

export const WORKER_MISSING_VERDICT =
  "the compiler isn't here: build it with 'fishc run scripts/playground.fsh'";

export const GIVEUP_VERDICT =
  "Here is a translation that compiles; run it to see why.";

export function formatDiagnostic(d: Ref<StudyDiagnostic>): string {
  return `${d.line}:${d.col} ${d.severity}[${d.code}]: ${d.message}`;
}

export function formatOutput(answer: Ref<StudyAnswer>): string {
  const printed = answer.output.join("\n");
  if (answer.note !== "") {
    return printed === "" ? `(${answer.note})` : `${printed}\n(${answer.note})`;
  }
  return printed;
}

export function extractErrorCodes(
  diagnostics: Ref<StudyDiagnostic[]>,
): string[] {
  let codes: string[] = [];
  for (const d of diagnostics) {
    if (d.severity === "error") {
      codes.push(d.code);
      if (codes.length >= 20) break;
    }
  }
  return codes;
}

export function evaluateVerdict(
  errorCount: i64,
  ran: boolean,
  printed: string,
  expected: string,
): string {
  if (errorCount === 0 && ran && printed.trim() === expected) {
    return "Solved: it prints what the Rust program prints.";
  }
  if (errorCount === 0 && ran) {
    return `It runs, but the Rust program prints: ${expected}`;
  }
  return "";
}

export function isSolved(
  errorCount: i64,
  ran: boolean,
  printed: string,
  expected: string,
): boolean {
  return errorCount === 0 && ran && printed.trim() === expected;
}

export function renderStudyAnswer(
  host: StudyHost,
  answer: StudyAnswer,
  expected: string,
): void {
  host.clearProblems();
  for (const d of answer.diagnostics) {
    host.addProblem(d.severity, formatDiagnostic(d));
  }
  const printed = answer.output.join("\n");
  host.setOutput(formatOutput(answer));
  const codes = extractErrorCodes(answer.diagnostics);
  const errorCount = codes.length as i64;
  host.recordEvent("compile", codes);
  const verdict = evaluateVerdict(errorCount, answer.ran, printed, expected);
  if (verdict !== "") {
    host.setVerdict(verdict);
  }
  if (isSolved(errorCount, answer.ran, printed, expected)) {
    host.recordEvent("solved", []);
  }
}

export function encodeEvent(
  session: string,
  task: string,
  kind: string,
  codes: string[],
  ms: i64,
): string {
  const payload: StudyEvent = { session, task, kind, codes, ms };
  return JSON.stringify(payload);
}

export function isRunShortcut(
  key: string,
  ctrlKey: boolean,
  metaKey: boolean,
): boolean {
  return key === "Enter" && (ctrlKey || metaKey);
}
