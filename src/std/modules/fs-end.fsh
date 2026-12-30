@blocking
export function accessSync(path: string, mode: i64 = 0): void throws IoError {
  pathAccess(path, mode);
}

// A time as utimes takes it: a Date's seconds, and a
// negative finite number now; NaN and the infinities pass on to be refused.
function seconds(time: f64 | Date): f64 {
  if (time instanceof Date) return (time.getTime() as f64) / 1000;
  return time < 0 && time - time === 0 ? (Date.now() as f64) / 1000 : time;
}

@blocking
export function utimesSync(
  path: string,
  atime: f64 | Date,
  mtime: f64 | Date,
): void throws IoError {
  pathUtimes(path, seconds(atime), seconds(mtime), true);
}

// A link's own times, not its target's.
@blocking
export function lutimesSync(
  path: string,
  atime: f64 | Date,
  mtime: f64 | Date,
): void throws IoError {
  pathUtimes(path, seconds(atime), seconds(mtime), false);
}

// A string as an argument error quotes it, cut at 128 characters: in single
// quotes, unless it holds one and another quote kind is free; with all taken, its ' escaped.
function quoted(text: string): string {
  const backtick = !text.includes("`") && !text.includes("$" + "{");
  const quote = !text.includes("'")
    ? "'"
    : !text.includes('"')
      ? '"'
      : backtick
        ? "`"
        : "'";
  const shown =
    quote + (quote === "'" ? text.replaceAll("'", "\\'") : text) + quote;
  return shown.length > 128 ? shown.slice(0, 128) + "..." : shown;
}

// A number as a range error prints it: grouped by threes with _ above 2 ** 32.
function grouped(n: f64): string {
  const text = String(n);
  if (n <= 4294967296 && n >= -4294967296) return text;
  const start = text.startsWith("-") ? 1 : 0;
  let rest = "";
  let i = text.length as i64;
  for (; i >= start + 4; i -= 3) rest = "_" + text.slice(i - 3, i) + rest;
  return text.slice(0, i) + rest;
}

// The mode as chmod reads it: a number as given, a string as octal digits, then
// checked as a 32-bit unsigned integer.
function fileMode(mode: i64 | string): i64 throws IoError {
  let n: f64 = 0;
  if (typeof mode === "string") {
    let octal = mode.length > 0;
    for (const d of mode) {
      octal = octal && d >= "0" && d <= "7";
      n = n * 8 + ((d.charCodeAt(0) as f64) - 48);
    }
    if (!octal) {
      let e = new IoError(
        "The argument 'mode' must be a 32-bit unsigned integer or an octal string. Received " +
          quoted(mode),
      );
      e.code = "ERR_INVALID_ARG_VALUE";
      throw e;
    }
  } else n = mode as f64;
  if (n < 0 || n > 4294967295) {
    let e = new IoError(
      'The value of "mode" is out of range. It must be >= 0 && <= 4294967295. Received ' +
        grouped(n),
    );
    e.code = "ERR_OUT_OF_RANGE";
    throw e;
  }
  return n as i64;
}

@blocking
export function chmodSync(
  path: string,
  mode: i64 | string,
): void throws IoError {
  pathChmod(path, fileMode(mode));
}

// The link type matters only on Windows, so it is checked and then unused.
@blocking
export function symlinkSync(
  target: string,
  path: string,
  _type: "dir" | "file" | "junction" | null = null,
): void throws IoError {
  pathLink(target, path, true);
}

@blocking
export function linkSync(
  existingPath: string,
  newPath: string,
): void throws IoError {
  pathLink(existingPath, newPath, false);
}

@blocking
export function readlinkSync(path: string): string throws IoError {
  return pathReadLink(path);
}

export type CopySyncOptions = {
  recursive?: boolean;
  force?: boolean;
  errorOnExist?: boolean;
  preserveTimestamps?: boolean;
  dereference?: boolean;
};

// An error cp gives, worded as Node words it: what went wrong, the system's code and why.
function cpError(
  code: string,
  what: string,
  errno: string,
  why: string,
  path: string,
): IoError {
  let e = new IoError(
    what + ": cp returned " + errno + " (" + why + ") " + path,
  );
  e.code = code;
  e.syscall = "cp";
  return e;
}

@blocking
function cpResolveReal(path: string): string {
  const abs = resolve(path);
  try {
    return realpathSync(abs);
  } catch (_e) {}
  let cur = abs;
  let tail: string[] = [];
  while (true) {
    const parent = dirname(cur);
    if (parent === cur) return abs;
    tail.push(basename(cur));
    cur = parent;
    try {
      let real = realpathSync(cur);
      for (let i: i64 = (tail.length as i64) - 1; i >= 0; i--) {
        const part = tail[i as usize]!;
        real = real.endsWith("/") ? real + part : real + "/" + part;
      }
      return real;
    } catch (_e) {}
  }
}

// Copies src to dest as Node's cpSync does: a directory only with recursive, merging into one
// already there; over an existing file only with force, the default, errorOnExist throwing where
// it is off; a link as a link, a relative target resolved against src's directory. A directory
// is never copied into itself, compared by resolved path.
@blocking
export function cpSync(
  src: string,
  dest: string,
  options: CopySyncOptions = {},
): void throws IoError {
  const from = cpResolveReal(src);
  const to = cpResolveReal(dest);
  if (from === to)
    throw cpError(
      "ERR_FS_CP_EINVAL",
      "Invalid src or dest",
      "EINVAL",
      "src and dest cannot be the same",
      dest,
    );
  const dereference = options.dereference ?? false;
  const stat = dereference ? statSync(src) : lstatSync(src);
  if (stat.isDirectory()) {
    if (!(options.recursive ?? false))
      throw cpError(
        "ERR_FS_EISDIR",
        "Recursive option is required to copy a directory",
        "EISDIR",
        src + " is a directory (not copied)",
        src,
      );
    if (to.startsWith(from.endsWith("/") ? from : from + "/"))
      throw cpError(
        "ERR_FS_CP_EINVAL",
        "Invalid src or dest",
        "EINVAL",
        "cannot copy " + src + " to a subdirectory of self " + dest,
        dest,
      );
  }
  let visited = new Set<string>();
  const destExisting = lstatSync(dest, { throwIfNoEntry: false });
  if (destExisting !== undefined && destExisting.isDirectory())
    visited.add(String(destExisting.dev) + ":" + String(destExisting.ino));
  copyEntry(
    src,
    dest,
    options.force ?? true,
    options.errorOnExist ?? false,
    options.preserveTimestamps ?? false,
    dereference,
    visited,
  );
}

// One entry of a copy, a directory's own entries after it. A directory made here takes src's
// mode once it is filled, as Node's does.
@blocking
function copyEntry(
  src: string,
  dest: string,
  force: boolean,
  errorOnExist: boolean,
  preserve: boolean,
  dereference: boolean,
  visited: Mut<Set<string>>,
): void throws IoError {
  const s = dereference ? statSync(src) : lstatSync(src);
  const d = lstatSync(dest, { throwIfNoEntry: false });
  if (s.isDirectory()) {
    const key = String(s.dev) + ":" + String(s.ino);
    if (visited.has(key))
      throw cpError(
        "ERR_FS_CP_EINVAL",
        "Invalid src or dest",
        "ELOOP",
        "cannot copy cyclic symlink directory " + src,
        src,
      );
    if (d !== undefined && !d.isDirectory())
      throw cpError(
        "ERR_FS_CP_DIR_TO_NON_DIR",
        "Cannot overwrite non-directory with directory",
        "ENOTDIR",
        "cannot overwrite non-directory " + dest + " with directory " + src,
        dest,
      );
    visited.add(key);
    try {
      if (d === undefined) {
        mkdirSync(dest);
        const created = lstatSync(dest);
        visited.add(String(created.dev) + ":" + String(created.ino));
      } else {
        visited.add(String(d.dev) + ":" + String(d.ino));
      }
      for (const name of readdirSync(src))
        copyEntry(
          src + "/" + name,
          dest + "/" + name,
          force,
          errorOnExist,
          preserve,
          dereference,
          visited,
        );
      if (d === undefined) chmodSync(dest, s.mode & 0o7777);
    } finally {
      visited.delete(key);
    }
    return;
  }
  if (d !== undefined) {
    if (d.isDirectory())
      throw cpError(
        "ERR_FS_CP_NON_DIR_TO_DIR",
        "Cannot overwrite directory with non-directory",
        "EISDIR",
        "cannot overwrite directory " + dest + " with non-directory " + src,
        dest,
      );
    if (!force) {
      if (errorOnExist)
        throw cpError(
          "ERR_FS_CP_EEXIST",
          "Target already exists",
          "EEXIST",
          dest + " already exists",
          dest,
        );
      return;
    }
    if (s.isSymbolicLink() || d.isSymbolicLink()) unlinkSync(dest);
  }
  if (s.isSymbolicLink()) {
    const target = readlinkSync(src);
    symlinkSync(
      isAbsolute(target) ? target : resolve(dirname(src), target),
      dest,
    );
    return;
  }
  if (!s.isFile())
    throw cpError(
      "ERR_FS_CP_UNKNOWN",
      "Cannot copy an unknown file type",
      "EINVAL",
      "cannot copy an unknown file type " + dest,
      dest,
    );
  copyFileSync(src, dest);
  if (preserve) utimesSync(dest, s.atimeMs / 1000, s.mtimeMs / 1000);
}
