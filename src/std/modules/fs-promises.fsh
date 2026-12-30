import {
  appendFileSync,
  chmodSync,
  copyFileSync,
  cpSync,
  FileLock,
  lockFileSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileAtomicSync,
  writeFileSync,
} from "std:fs";
import { platform } from "std:os";
import { isAbsolute, matchesGlob } from "std:path";

export async function readFile(
  path: string,
  options: ReadFileOptions | string | null = null,
): Promise<u8[]> throws IoError {
  let flag: string | undefined = undefined;
  if (typeof options === "string") {
    __fspNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.signal !== undefined && options.signal.aborted)
      throw __fspAbortError();
    if (options.encoding !== undefined)
      __fspNormalizeEncoding(options.encoding);
    flag = options.flag;
  }
  if (flag === undefined || flag === "r") return await fileRead(path);
  const useFlag = flag;
  return await spawnBlocking(() => __fspReadWithFlag(path, useFlag));
}

export async function readFileText(
  path: string,
  options: ReadFileOptions | string | null = null,
): Promise<string> throws IoError {
  let enc = "utf8";
  let flag: string | undefined = undefined;
  if (typeof options === "string") {
    enc = __fspNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.signal !== undefined && options.signal.aborted)
      throw __fspAbortError();
    if (options.encoding !== undefined)
      enc = __fspNormalizeEncoding(options.encoding);
    flag = options.flag;
  }
  let bytes: u8[] = [];
  if (flag === undefined || flag === "r") {
    bytes = await fileRead(path);
  } else {
    const useFlag = flag;
    bytes = await spawnBlocking(() => __fspReadWithFlag(path, useFlag));
  }
  return __fspDecodeBytes(bytes, enc);
}

export async function writeFile(
  path: string,
  data: string | u8[],
  options: WriteFileOptions | string | null = null,
): Promise<void> throws IoError {
  let enc = "utf8";
  let flag: string | undefined = undefined;
  let mode: i64 | undefined = undefined;
  let flush = false;
  if (typeof options === "string") {
    enc = __fspNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.signal !== undefined && options.signal.aborted)
      throw __fspAbortError();
    if (options.encoding !== undefined)
      enc = __fspNormalizeEncoding(options.encoding);
    flag = options.flag;
    mode = options.mode;
    flush = options.flush ?? false;
  }
  const bytes = __fspEncodeData(data, enc);
  if ((flag === undefined || flag === "w") && mode === undefined && !flush) {
    await fileWrite(path, bytes);
    return;
  }
  const useFlag = flag ?? "w";
  const useMode = mode ?? 0o666;
  await spawnBlocking(() =>
    __fspWriteWithOptions(path, bytes, useFlag, useMode, flush),
  );
}

// appendFileSync on the blocking pool, with Node's options argument.
export async function appendFile(
  path: string,
  data: string | u8[],
  options: AppendFileOptions | string | null = null,
): Promise<void> throws IoError {
  await __fspAppendFileSyncBacked(path, data, options);
}

// writeFileAtomicSync on the blocking pool.
export async function writeFileAtomic(
  path: string,
  data: string | u8[],
  options: { mode?: i64 } = {},
): Promise<void> throws IoError {
  await spawnBlocking(() => writeFileAtomicSync(path, data, options));
}

// lockFileSync on the blocking pool, so waiting for the lock holds no task's thread.
export async function lockFile(
  path: string,
  options: { shared?: boolean; wait?: boolean } = {},
): Promise<FileLock> throws IoError {
  return await spawnBlocking(() => lockFileSync(path, options));
}

// A call naming withFileTypes: true, as readdir(path, { withFileTypes: true }), is linked to
// readdirEntries, which gives Dirents.
export async function readdir(
  path: string,
  options: { withFileTypes?: boolean; recursive?: boolean } = {},
): Promise<string[]> throws IoError {
  const recursive = options.recursive ?? false;
  return await spawnBlocking(() => namesIn(path, recursive));
}

// cpSync on the blocking pool.
export async function cp(
  src: string,
  dest: string,
  options: {
    recursive?: boolean;
    force?: boolean;
    errorOnExist?: boolean;
    preserveTimestamps?: boolean;
  } = {},
): Promise<void> throws IoError {
  await spawnBlocking(() => cpSync(src, dest, options));
}

export async function readdirEntries(
  path: string,
  options: { withFileTypes?: boolean; recursive?: boolean } = {},
): Promise<Dirent[]> throws IoError {
  const recursive = options.recursive ?? false;
  return await spawnBlocking(() => direntsIn(path, recursive));
}

// The first directory made with recursive, as mkdirSync gives it.
export async function mkdir(
  path: string,
  options: { recursive?: boolean; mode?: i64 } | i64 = {},
): Promise<string | undefined> throws IoError {
  return await spawnBlocking(() => mkdirSync(path, options));
}

export async function rm(
  path: string,
  options: { recursive?: boolean; force?: boolean } = {},
): Promise<void> throws IoError {
  await spawnBlocking(() => rmSync(path, options));
}

export async function rename(
  oldPath: string,
  newPath: string,
): Promise<void> throws IoError {
  await spawnBlocking(() => renameSync(oldPath, newPath));
}

export async function copyFile(
  src: string,
  dest: string,
  mode: i64 = 0,
): Promise<void> throws IoError {
  await spawnBlocking(() => copyFileSync(src, dest, mode));
}
