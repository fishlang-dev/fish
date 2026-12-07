
import { dirname, isAbsolute, resolve } from "std:path";

// A descriptor is read to its end from where it is. Standard input goes through readLine's
// buffer, so what a line read took is still read here.
@blocking
export function readFileSync(path: string | i64): u8[] throws IoError {
  if (typeof path === "string") return fileReadSync(path);
  if (path === 0) {
    const taken = __stdinTake(1);
    if (taken === null) return [];
    return taken;
  }
  let all: u8[] = [];
  let chunk: u8[] = new Array(65536).fill(0 as u8);
  while (true) {
    const n = readSync(path, chunk);
    if (n === 0) return all;
    for (let i: i64 = 0; i < n; i++) all.push(chunk[i as usize]);
  }
}

@blocking
export function readFileSyncText(path: string | i64): string throws IoError {
  const bytes = readFileSync(path);
  return new TextDecoder().decode(bytes);
}

@blocking
export function writeFileSync(path: string, data: string | u8[]): void throws IoError {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  fileWriteSync(path, bytes);
}

@blocking
export function existsSync(path: string): boolean {
  return pathExists(path);
}

export function statSync(path: string, options?: { throwIfNoEntry?: true }): Stats throws IoError;
export function statSync(path: string, options: { throwIfNoEntry: false }): Stats | undefined throws IoError;
@blocking
export function statSync(path: string, options?: { throwIfNoEntry?: boolean }): Stats | undefined throws IoError {
  return pathStats(path, true, options?.throwIfNoEntry ?? true);
}

export function lstatSync(path: string, options?: { throwIfNoEntry?: true }): Stats throws IoError;
export function lstatSync(path: string, options: { throwIfNoEntry: false }): Stats | undefined throws IoError;
@blocking
export function lstatSync(path: string, options?: { throwIfNoEntry?: boolean }): Stats | undefined throws IoError {
  return pathStats(path, false, options?.throwIfNoEntry ?? true);
}

export function readdirSync(path: string): string[] throws IoError;
export function readdirSync(path: string, options: { withFileTypes?: false; recursive?: boolean }): string[] throws IoError;
export function readdirSync(path: string, options: { withFileTypes: true; recursive?: boolean }): Dirent[] throws IoError;
@blocking
export function readdirSync(path: string, options?: { withFileTypes?: boolean; recursive?: boolean }): string[] | Dirent[] throws IoError {
  const recursive = options?.recursive ?? false;
  if (options?.withFileTypes ?? false) return direntsIn(path, recursive);
  return namesIn(path, recursive);
}

@blocking
export function realpathSync(path: string): string throws IoError {
  return pathReal(path);
}

@blocking
export function mkdtempSync(prefix: string): string throws IoError {
  return dirTemp(prefix);
}

export type RmOptions = { recursive?: boolean; force?: boolean };

@blocking
export function rmSync(path: string, options: RmOptions = {}): void throws IoError {
  pathRemove(path, options.recursive ?? false, options.force ?? false);
}

export type MakeDirectoryOptions = { recursive?: boolean; mode?: i64 };

// The first directory made with recursive, as the prefix of path spells it; otherwise undefined.
@blocking
export function mkdirSync(path: string, options: MakeDirectoryOptions | i64 = {}): string | undefined throws IoError {
  if (typeof options === "number") return dirMake(path, false, options);
  return dirMake(path, options.recursive ?? false, options.mode ?? 0o777);
}

@blocking
export function renameSync(oldPath: string, newPath: string): void throws IoError {
  pathRename(oldPath, newPath);
}

export const constants = new FsConstants();

@blocking
export function copyFileSync(src: string, dest: string, mode: i64 = 0): void throws IoError {
  fileCopy(src, dest, mode);
}

@blocking
export function unlinkSync(path: string): void throws IoError {
  pathUnlink(path);
}

