export type ExecResult = { status: number; stderr: string; stdout: string };
export type SurveyHost = { appendFile: ((arg0: string, arg1: string) => void); env: ((arg0: string) => string); error: ((arg0: string) => void); exec: ((arg0: string, arg1: string[], arg2: string) => ExecResult); isDir: ((arg0: string) => boolean); isExecutable: ((arg0: string) => boolean); log: ((arg0: string) => void); mkdir: ((arg0: string) => void); pid: (() => number); rmrf: ((arg0: string) => void); which: ((arg0: string) => string); writeFile: ((arg0: string, arg1: string) => void) };
export declare function parseWorseReasons(stderr: string): string[];
export declare function findCommentId(commentsJson: string, marker: string): string;
export declare function runSurvey(host: SurveyHost): number;
