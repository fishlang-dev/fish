// The playground compiler worker core, compiled with `fishc build --target js --lib` and driven
// by `playground/public/worker.js`. Encodes compiler requests, validates compiler output, and
// classifies stack-overflow failures from JS and WebAssembly runtimes.

export type WorkerRequest = {
  source: string;
};

export type WorkerDiagnostic = {
  line: i64;
  col: i64;
  endLine: i64;
  endCol: i64;
  severity: string;
  code: string;
  message: string;
};

export type OverflowAnswer = {
  diagnostics: WorkerDiagnostic[];
  explain: string;
  ran: boolean;
  output: string[];
  note: string;
};

export type OutputCheck = {
  ok: boolean;
  text: string;
  error: string;
};

export function encodeRequest(source: string): string {
  const req: WorkerRequest = { source };
  return JSON.stringify(req);
}

export function checkCompilerOutput(
  code: i64,
  stdoutLines: string[],
  stderrLines: string[],
): OutputCheck {
  const text = stdoutLines.join("\n");
  if (text.trim() === "") {
    const errText = stderrLines.join("\n");
    const error =
      errText !== ""
        ? errText
        : `the compiler exited with ${code} and gave no answer`;
    return { ok: false, text: "", error };
  }
  return { ok: true, text, error: "" };
}

export function isStackOverflow(
  errorName: string,
  errorMessage: string,
  isRangeError: boolean,
  isWasmRuntimeError: boolean,
): boolean {
  const lower = errorMessage.toLowerCase();
  if (
    isRangeError &&
    (lower.includes("stack") || lower.includes("recursion"))
  ) {
    return true;
  }
  if (errorName === "InternalError") return true;
  if (isWasmRuntimeError && lower.includes("stack")) return true;
  return false;
}

export function stackOverflowAnswer(): OverflowAnswer {
  return {
    diagnostics: [],
    explain: "",
    ran: false,
    output: [],
    note: "the playground ran out of call stack; a native build runs it",
  };
}

export function formatFailure(
  errorText: string,
  stderrLines: string[],
): string {
  if (stderrLines.length > 0) {
    return `${errorText}\n${stderrLines.join("\n")}`;
  }
  return errorText;
}
