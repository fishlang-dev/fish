export type BunExecResult = { exitCode: number; stderr: string; stdout: string };
export type BunHost = { env: ((arg0: string) => string); spawnSync: ((arg0: string[]) => BunExecResult); which: ((arg0: string) => string); writeStderr: ((arg0: string) => void) };
export type CompileAddonResult = { addonPath: string; error: string; ok: boolean };
export declare function resolveFishc(optionFishc: string, envFishc: string): string;
export declare function buildAddonArgs(fishcPath: string, filePath: string, release: boolean): string[];
export declare function compileAddon(host: BunHost, filePath: string, optionFishc: string, release: boolean): CompileAddonResult;
