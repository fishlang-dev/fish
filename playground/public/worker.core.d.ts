export type WorkerRequest = { source: string };
export type WorkerDiagnostic = { code: string; col: number; endCol: number; endLine: number; line: number; message: string; severity: string };
export type OverflowAnswer = { diagnostics: WorkerDiagnostic[]; explain: string; note: string; output: string[]; ran: boolean };
export type OutputCheck = { error: string; ok: boolean; text: string };
export declare function encodeRequest(source: string): string;
export declare function checkCompilerOutput(code: number, stdoutLines: string[], stderrLines: string[]): OutputCheck;
export declare function isStackOverflow(errorName: string, errorMessage: string, isRangeError: boolean, isWasmRuntimeError: boolean): boolean;
export declare function stackOverflowAnswer(): OverflowAnswer;
export declare function formatFailure(errorText: string, stderrLines: string[]): string;
