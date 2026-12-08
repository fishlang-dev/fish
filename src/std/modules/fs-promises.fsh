
import { chmodSync, copyFileSync, cpSync, mkdirSync, renameSync, rmSync } from "std:fs";

export async function readFile(path: string): Promise<u8[]> throws IoError {
  return await fileRead(path);
}

export async function readFileText(path: string): Promise<string> throws IoError {
  const bytes = await fileRead(path);
  return new TextDecoder().decode(bytes);
}

export async function writeFile(path: string, data: string | u8[]): Promise<void> throws IoError {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  await fileWrite(path, bytes);
}

// A call naming withFileTypes: true, as readdir(path, { withFileTypes: true }), is linked to
// readdirEntries, which gives Dirents.
export async function readdir(path: string, options: { withFileTypes?: boolean; recursive?: boolean } = {}): Promise<string[]> throws IoError {
  const recursive = options.recursive ?? false;
  return await spawnBlocking(() => namesIn(path, recursive));
}

// cpSync on the blocking pool.
export async function cp(src: string, dest: string, options: { recursive?: boolean; force?: boolean; errorOnExist?: boolean; preserveTimestamps?: boolean } = {}): Promise<void> throws IoError {
  await spawnBlocking(() => cpSync(src, dest, options));
}

export async function readdirEntries(path: string, options: { withFileTypes?: boolean; recursive?: boolean } = {}): Promise<Dirent[]> throws IoError {
  const recursive = options.recursive ?? false;
  return await spawnBlocking(() => direntsIn(path, recursive));
}

// The first directory made with recursive, as mkdirSync gives it.
export async function mkdir(path: string, options: { recursive?: boolean; mode?: i64 } | i64 = {}): Promise<string | undefined> throws IoError {
  return await spawnBlocking(() => mkdirSync(path, options));
}

export async function rm(path: string, options: { recursive?: boolean; force?: boolean } = {}): Promise<void> throws IoError {
  await spawnBlocking(() => rmSync(path, options));
}

export async function rename(oldPath: string, newPath: string): Promise<void> throws IoError {
  await spawnBlocking(() => renameSync(oldPath, newPath));
}

export async function copyFile(src: string, dest: string, mode: i64 = 0): Promise<void> throws IoError {
  await spawnBlocking(() => copyFileSync(src, dest, mode));
}
