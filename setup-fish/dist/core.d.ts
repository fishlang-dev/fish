export type ExecResult = { status: number; stderr: string; stdout: string };
export type SetupHost = { appendFile: ((arg0: string, arg1: string) => void); arch: (() => string); env: ((arg0: string) => string); error: ((arg0: string) => void); exec: ((arg0: string, arg1: string[], arg2: string) => ExecResult); isExecutable: ((arg0: string) => boolean); log: ((arg0: string) => void); mkdir: ((arg0: string) => void); pid: (() => number); platform: (() => string); readFile: ((arg0: string) => string); rmrf: ((arg0: string) => void); sha256File: ((arg0: string) => string); symlink: ((arg0: string, arg1: string) => void); which: ((arg0: string, arg1: string) => string); writeFile: ((arg0: string, arg1: string) => void) };
export declare function mapArch(raw: string): string;
export declare function mapOs(raw: string): string;
export declare function parseClangMajor(versionOutput: string): number;
export declare function runSetup(host: SetupHost): number;
