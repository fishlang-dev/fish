// A port of Node's path.win32: Windows paths as strings on any OS, either separator read, '\'
// written, drive letters and UNC roots kept. A relative path resolves against the working
// directory with its '/' turned to '\', as Node does off Windows. Read
// after path.fsh, whose cwd, ParsedPath and FormatInputPathObject it uses.

function len16(s: string): i64 {
  return s.length as i64;
}

function unit(s: string, i: i64): i64 {
  return i >= 0 && i < len16(s) ? (s.charCodeAt(i as usize) as i64) : -1;
}

function isSep(code: i64): boolean {
  return code === 47 || code === 92;
}

// A drive letter, A to Z either case.
function isDriveLetter(code: i64): boolean {
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

function hasDrive(path: string): boolean {
  return isDriveLetter(unit(path, 0)) && unit(path, 1) === 58;
}

const RESERVED = [
  "CON",
  "PRN",
  "AUX",
  "NUL",
  "COM1",
  "COM2",
  "COM3",
  "COM4",
  "COM5",
  "COM6",
  "COM7",
  "COM8",
  "COM9",
  "LPT1",
  "LPT2",
  "LPT3",
  "LPT4",
  "LPT5",
  "LPT6",
  "LPT7",
  "LPT8",
  "LPT9",
  "COM\u00b9",
  "COM\u00b2",
  "COM\u00b3",
  "LPT\u00b9",
  "LPT\u00b2",
  "LPT\u00b3",
];

// Whether the part before a colon is a device name Windows reserves, as `COM1:` or `nul:`.
function isReserved(path: string, colonIndex: i64): boolean {
  return RESERVED.includes(path.slice(0, colonIndex).toUpperCase());
}

// Node's normalizeString for '\': segments with "." dropped and ".." taken back, above the root too
// when it is relative.
function normalizeTail(path: string, allowAboveRoot: boolean): string {
  let res = "";
  let lastSegmentLength: i64 = 0;
  let lastSlash: i64 = -1;
  let dots: i64 = 0;
  let code: i64 = 0;
  for (let i: i64 = 0; i <= len16(path); ++i) {
    if (i < len16(path)) code = unit(path, i);
    else if (isSep(code)) break;
    else code = 47;
    if (isSep(code)) {
      if (lastSlash === i - 1 || dots === 1) {
      } else if (dots === 2) {
        if (
          len16(res) < 2 ||
          lastSegmentLength !== 2 ||
          unit(res, len16(res) - 1) !== 46 ||
          unit(res, len16(res) - 2) !== 46
        ) {
          if (len16(res) > 2) {
            const lastSlashIndex = len16(res) - lastSegmentLength - 1;
            if (lastSlashIndex === -1) {
              res = "";
              lastSegmentLength = 0;
            } else {
              res = res.slice(0, lastSlashIndex);
              lastSegmentLength =
                len16(res) - 1 - (res.lastIndexOf("\\") as i64);
            }
            lastSlash = i;
            dots = 0;
            continue;
          } else if (len16(res) !== 0) {
            res = "";
            lastSegmentLength = 0;
            lastSlash = i;
            dots = 0;
            continue;
          }
        }
        if (allowAboveRoot) {
          res = len16(res) > 0 ? res + "\\.." : "..";
          lastSegmentLength = 2;
        }
      } else {
        if (len16(res) > 0) res = res + "\\" + path.slice(lastSlash + 1, i);
        else res = path.slice(lastSlash + 1, i);
        lastSegmentLength = i - lastSlash - 1;
      }
      lastSlash = i;
      dots = 0;
    } else if (code === 46 && dots !== -1) {
      ++dots;
    } else {
      dots = -1;
    }
  }
  return res;
}

// A UNC root `\\server\share` read from index 2: the server's name, where the share starts and
// the index past it, `share` -1 when the path names no share.
type UncRoot = { end: i64; server: string; share: i64 };

function uncRoot(path: string): UncRoot {
  const len = len16(path);
  let j: i64 = 2;
  const last: i64 = 2;
  while (j < len && !isSep(unit(path, j))) j++;
  if (j >= len || j === last) return { end: -1, server: "", share: -1 };
  const server = path.slice(last, j);
  const afterServer = j;
  while (j < len && isSep(unit(path, j))) j++;
  if (j >= len || j === afterServer) return { end: -1, server, share: -1 };
  const share = j;
  while (j < len && !isSep(unit(path, j))) j++;
  return { end: j, server, share };
}

// relative when lowercasing changed a path's length: part by part, each compared lowercased.
function relativeByParts(fromOrig: string, toOrig: string): string {
  let fromSplit = fromOrig.split("\\");
  let toSplit = toOrig.split("\\");
  if (fromSplit[fromSplit.length - 1] === "") fromSplit.pop();
  if (toSplit[toSplit.length - 1] === "") toSplit.pop();
  const fromLen = fromSplit.length;
  const toLen = toSplit.length;
  const length = fromLen < toLen ? fromLen : toLen;
  let i: usize = 0;
  while (i < length && fromSplit[i].toLowerCase() === toSplit[i].toLowerCase())
    i++;
  if (i === 0) return toOrig;
  if (i === length) {
    if (toLen > length) return toSplit.slice(i as i64).join("\\");
    if (fromLen > length) return "..\\".repeat(fromLen - 1 - i) + "..";
    return "";
  }
  return "..\\".repeat(fromLen - i) + toSplit.slice(i as i64).join("\\");
}

// Node's path.win32, reached as `path.win32` or imported as `win32`.
class PathWin32 {
  sep: string = "\\";
  delimiter: string = ";";

  resolve(...args: string[]): string {
    let resolvedDevice = "";
    let resolvedTail = "";
    let resolvedAbsolute = false;
    for (let i: i64 = (args.length as i64) - 1; i >= -1; i--) {
      let path = "";
      if (i >= 0) {
        path = args[i as usize];
        if (len16(path) === 0) continue;
      } else if (len16(resolvedDevice) === 0) {
        path = cwd();
        if (
          args.length === 0 ||
          (args.length === 1 &&
            (args[0] === "" || args[0] === ".") &&
            isSep(unit(path, 0)))
        )
          return path.replaceAll("/", "\\");
      } else {
        // A drive's own working directory, or its root when the process's is on another drive.
        path = cwd();
        if (
          path.slice(0, 2).toLowerCase() !== resolvedDevice.toLowerCase() &&
          unit(path, 2) === 92
        )
          path = resolvedDevice + "\\";
      }
      const len = len16(path);
      let rootEnd: i64 = 0;
      let device = "";
      let isAbsolute = false;
      const code = unit(path, 0);
      if (len === 1) {
        if (isSep(code)) {
          rootEnd = 1;
          isAbsolute = true;
        }
      } else if (isSep(code)) {
        isAbsolute = true;
        if (isSep(unit(path, 1))) {
          const unc = uncRoot(path);
          if (unc.share !== -1) {
            if (unc.server !== "." && unc.server !== "?") {
              device =
                "\\\\" + unc.server + "\\" + path.slice(unc.share, unc.end);
              rootEnd = unc.end;
            } else {
              device = "\\\\" + unc.server;
              rootEnd = 4;
            }
          }
        } else {
          rootEnd = 1;
        }
      } else if (hasDrive(path)) {
        device = path.slice(0, 2);
        rootEnd = 2;
        if (len > 2 && isSep(unit(path, 2))) {
          isAbsolute = true;
          rootEnd = 3;
        }
      }
      if (len16(device) > 0) {
        if (len16(resolvedDevice) > 0) {
          if (device.toLowerCase() !== resolvedDevice.toLowerCase()) continue;
        } else {
          resolvedDevice = device;
        }
      }
      if (resolvedAbsolute) {
        if (len16(resolvedDevice) > 0) break;
      } else {
        resolvedTail = path.slice(rootEnd) + "\\" + resolvedTail;
        resolvedAbsolute = isAbsolute;
        if (isAbsolute && len16(resolvedDevice) > 0) break;
      }
    }
    resolvedTail = normalizeTail(resolvedTail, !resolvedAbsolute);
    if (resolvedAbsolute) return resolvedDevice + "\\" + resolvedTail;
    const out = resolvedDevice + resolvedTail;
    return len16(out) > 0 ? out : ".";
  }

  normalize(path: string): string {
    const len = len16(path);
    if (len === 0) return ".";
    let rootEnd: i64 = 0;
    let device: string | undefined = undefined;
    let isAbsolute = false;
    const code = unit(path, 0);
    if (len === 1) return code === 47 ? "\\" : path;
    if (isSep(code)) {
      isAbsolute = true;
      if (isSep(unit(path, 1))) {
        const unc = uncRoot(path);
        if (unc.share !== -1) {
          if (unc.server === "." || unc.server === "?") {
            device = "\\\\" + unc.server;
            rootEnd = 4;
            // `\\?\COM1:` and the like keep the reserved device as their root.
            const colonIndex = path.indexOf(":") as i64;
            const possible = path.slice(4, colonIndex + 1);
            if (isReserved(possible, len16(possible) - 1)) {
              device = "\\\\?\\" + possible;
              rootEnd = 4 + len16(possible);
            }
          } else if (unc.end === len) {
            return "\\\\" + unc.server + "\\" + path.slice(unc.share) + "\\";
          } else {
            device =
              "\\\\" + unc.server + "\\" + path.slice(unc.share, unc.end);
            rootEnd = unc.end;
          }
        }
      } else {
        rootEnd = 1;
      }
    } else {
      const colonIndex = path.indexOf(":") as i64;
      if (colonIndex > 0) {
        if (isDriveLetter(code) && colonIndex === 1) {
          device = path.slice(0, 2);
          rootEnd = 2;
          if (len > 2 && isSep(unit(path, 2))) {
            isAbsolute = true;
            rootEnd = 3;
          }
        } else if (isReserved(path, colonIndex)) {
          device = path.slice(0, colonIndex + 1);
          rootEnd = colonIndex + 1;
        }
      }
    }
    let tail =
      rootEnd < len ? normalizeTail(path.slice(rootEnd), !isAbsolute) : "";
    if (len16(tail) === 0 && !isAbsolute) tail = ".";
    if (len16(tail) > 0 && isSep(unit(path, len - 1))) tail = tail + "\\";
    // A relative path whose tail now reads as a drive or a device stays relative: CVE-2024-36139.
    if (!isAbsolute && device === undefined && path.includes(":")) {
      if (hasDrive(tail)) return ".\\" + tail;
      let index = path.indexOf(":") as i64;
      while (index !== -1) {
        if (index === len - 1 || isSep(unit(path, index + 1)))
          return ".\\" + tail;
        index = path.indexOf(":", index + 1) as i64;
      }
    }
    if (isReserved(path, path.indexOf(":") as i64))
      return ".\\" + (device ?? "") + tail;
    if (device === undefined) return isAbsolute ? "\\" + tail : tail;
    return isAbsolute ? device + "\\" + tail : device + tail;
  }

  isAbsolute(path: string): boolean {
    const len = len16(path);
    if (len === 0) return false;
    return (
      isSep(unit(path, 0)) ||
      (len > 2 && hasDrive(path) && isSep(unit(path, 2)))
    );
  }

  join(...args: string[]): string {
    let parts: string[] = [];
    for (const arg of args) if (len16(arg) > 0) parts.push(arg);
    if (parts.length === 0) return ".";
    const firstPart = parts[0];
    let joined = parts.join("\\");
    // A first part of exactly two separators and a name is a UNC path; any other run of leading
    // separators is one, so normalize doesn't read it as UNC.
    let needsReplace = true;
    let slashCount: i64 = 0;
    if (isSep(unit(firstPart, 0))) {
      ++slashCount;
      if (len16(firstPart) > 1 && isSep(unit(firstPart, 1))) {
        ++slashCount;
        if (len16(firstPart) > 2) {
          if (isSep(unit(firstPart, 2))) ++slashCount;
          else needsReplace = false;
        }
      }
    }
    if (needsReplace) {
      while (slashCount < len16(joined) && isSep(unit(joined, slashCount)))
        slashCount++;
      if (slashCount >= 2) joined = "\\" + joined.slice(slashCount);
    }
    // A part naming a reserved device skips normalizing, its '/' only turned to '\'.
    for (const part of joined.split("\\")) {
      const colonIndex = part.indexOf(":") as i64;
      if (colonIndex !== -1 && isReserved(part, colonIndex))
        return joined.replaceAll("/", "\\");
    }
    return this.normalize(joined);
  }

  relative(from: string, to: string): string {
    if (from === to) return "";
    const fromOrig = this.resolve(from);
    const toOrig = this.resolve(to);
    if (fromOrig === toOrig) return "";
    const a = fromOrig.toLowerCase();
    const b = toOrig.toLowerCase();
    if (a === b) return "";
    if (len16(fromOrig) !== len16(a) || len16(toOrig) !== len16(b))
      return relativeByParts(fromOrig, toOrig);
    let fromStart: i64 = 0;
    while (fromStart < len16(a) && unit(a, fromStart) === 92) fromStart++;
    let fromEnd = len16(a);
    while (fromEnd - 1 > fromStart && unit(a, fromEnd - 1) === 92) fromEnd--;
    const fromLen = fromEnd - fromStart;
    let toStart: i64 = 0;
    while (toStart < len16(b) && unit(b, toStart) === 92) toStart++;
    let toEnd = len16(b);
    while (toEnd - 1 > toStart && unit(b, toEnd - 1) === 92) toEnd--;
    const toLen = toEnd - toStart;
    const length = fromLen < toLen ? fromLen : toLen;
    let lastCommonSep: i64 = -1;
    let i: i64 = 0;
    for (; i < length; i++) {
      const fromCode = unit(a, fromStart + i);
      if (fromCode !== unit(b, toStart + i)) break;
      else if (fromCode === 92) lastCommonSep = i;
    }
    if (i !== length) {
      if (lastCommonSep === -1) return toOrig;
    } else {
      if (toLen > length) {
        if (unit(b, toStart + i) === 92) return toOrig.slice(toStart + i + 1);
        if (i === 2) return toOrig.slice(toStart + i);
      }
      if (fromLen > length) {
        if (unit(a, fromStart + i) === 92) lastCommonSep = i;
        else if (i === 2) lastCommonSep = 3;
      }
      if (lastCommonSep === -1) lastCommonSep = 0;
    }
    let out = "";
    for (i = fromStart + lastCommonSep + 1; i <= fromEnd; ++i) {
      if (i === fromEnd || unit(a, i) === 92)
        out = out + (len16(out) === 0 ? ".." : "\\..");
    }
    toStart += lastCommonSep;
    if (len16(out) > 0) return out + toOrig.slice(toStart, toEnd);
    if (unit(toOrig, toStart) === 92) ++toStart;
    return toOrig.slice(toStart, toEnd);
  }

  // The `\\?\` long form Windows APIs take: a drive path as `\\?\C:\...`, a UNC path as
  // `\\?\UNC\server\share\...`, anything else resolved.
  toNamespacedPath(path: string): string {
    if (len16(path) === 0) return path;
    const resolvedPath = this.resolve(path);
    if (len16(resolvedPath) <= 2) return path;
    if (unit(resolvedPath, 0) === 92) {
      if (unit(resolvedPath, 1) === 92) {
        const code = unit(resolvedPath, 2);
        if (code !== 63 && code !== 46)
          return "\\\\?\\UNC\\" + resolvedPath.slice(2);
      }
    } else if (hasDrive(resolvedPath) && unit(resolvedPath, 2) === 92) {
      return "\\\\?\\" + resolvedPath;
    }
    return resolvedPath;
  }

  dirname(path: string): string {
    const len = len16(path);
    if (len === 0) return ".";
    let rootEnd: i64 = -1;
    let offset: i64 = 0;
    const code = unit(path, 0);
    if (len === 1) return isSep(code) ? path : ".";
    if (isSep(code)) {
      rootEnd = 1;
      offset = 1;
      if (isSep(unit(path, 1))) {
        const unc = uncRoot(path);
        if (unc.share !== -1) {
          if (unc.end === len) return path;
          if (unc.end !== unc.share) {
            rootEnd = unc.end + 1;
            offset = unc.end + 1;
          }
        }
      }
    } else if (hasDrive(path)) {
      rootEnd = len > 2 && isSep(unit(path, 2)) ? 3 : 2;
      offset = rootEnd;
    }
    let end: i64 = -1;
    let matchedSlash = true;
    for (let i = len - 1; i >= offset; --i) {
      if (isSep(unit(path, i))) {
        if (!matchedSlash) {
          end = i;
          break;
        }
      } else {
        matchedSlash = false;
      }
    }
    if (end === -1) {
      if (rootEnd === -1) return ".";
      end = rootEnd;
    }
    return path.slice(0, end);
  }

  basename(path: string, suffix?: string): string {
    let start: i64 = 0;
    let end: i64 = -1;
    let matchedSlash = true;
    if (len16(path) >= 2 && hasDrive(path)) start = 2;
    if (suffix !== null && len16(suffix) > 0 && len16(suffix) <= len16(path)) {
      if (suffix === path) return "";
      let extIdx: i64 = len16(suffix) - 1;
      let firstNonSlashEnd: i64 = -1;
      for (let i: i64 = len16(path) - 1; i >= start; --i) {
        const code = unit(path, i);
        if (isSep(code)) {
          if (!matchedSlash) {
            start = i + 1;
            break;
          }
        } else {
          if (firstNonSlashEnd === -1) {
            matchedSlash = false;
            firstNonSlashEnd = i + 1;
          }
          if (extIdx >= 0) {
            if (code === unit(suffix, extIdx)) {
              if (--extIdx === -1) end = i;
            } else {
              extIdx = -1;
              end = firstNonSlashEnd;
            }
          }
        }
      }
      if (start === end) end = firstNonSlashEnd;
      else if (end === -1) end = len16(path);
      return path.slice(start, end);
    }
    for (let i: i64 = len16(path) - 1; i >= start; --i) {
      if (isSep(unit(path, i))) {
        if (!matchedSlash) {
          start = i + 1;
          break;
        }
      } else if (end === -1) {
        matchedSlash = false;
        end = i + 1;
      }
    }
    if (end === -1) return "";
    return path.slice(start, end);
  }

  extname(path: string): string {
    let start: i64 = 0;
    let startDot: i64 = -1;
    let startPart: i64 = 0;
    let end: i64 = -1;
    let matchedSlash = true;
    let preDotState: i64 = 0;
    if (len16(path) >= 2 && hasDrive(path)) {
      start = 2;
      startPart = 2;
    }
    for (let i: i64 = len16(path) - 1; i >= start; --i) {
      const code = unit(path, i);
      if (isSep(code)) {
        if (!matchedSlash) {
          startPart = i + 1;
          break;
        }
        continue;
      }
      if (end === -1) {
        matchedSlash = false;
        end = i + 1;
      }
      if (code === 46) {
        if (startDot === -1) startDot = i;
        else if (preDotState !== 1) preDotState = 1;
      } else if (startDot !== -1) {
        preDotState = -1;
      }
    }
    if (
      startDot === -1 ||
      end === -1 ||
      preDotState === 0 ||
      (preDotState === 1 && startDot === end - 1 && startDot === startPart + 1)
    )
      return "";
    return path.slice(startDot, end);
  }

  parse(path: string): ParsedPath {
    let root = "";
    let dir = "";
    let base = "";
    let ext = "";
    let name = "";
    const len = len16(path);
    if (len === 0) return { root, dir, base, ext, name };
    let rootEnd: i64 = 0;
    const first = unit(path, 0);
    if (len === 1) {
      if (isSep(first)) return { root: path, dir: path, base, ext, name };
      return { root, dir, base: path, ext, name: path };
    }
    if (isSep(first)) {
      rootEnd = 1;
      if (isSep(unit(path, 1))) {
        const unc = uncRoot(path);
        if (unc.share !== -1) {
          if (unc.end === len) rootEnd = unc.end;
          else if (unc.end !== unc.share) rootEnd = unc.end + 1;
        }
      }
    } else if (hasDrive(path)) {
      if (len <= 2) return { root: path, dir: path, base, ext, name };
      rootEnd = 2;
      if (isSep(unit(path, 2))) {
        if (len === 3) return { root: path, dir: path, base, ext, name };
        rootEnd = 3;
      }
    }
    if (rootEnd > 0) root = path.slice(0, rootEnd);
    let startDot: i64 = -1;
    let startPart = rootEnd;
    let end: i64 = -1;
    let matchedSlash = true;
    let preDotState: i64 = 0;
    for (let i = len - 1; i >= rootEnd; --i) {
      const code = unit(path, i);
      if (isSep(code)) {
        if (!matchedSlash) {
          startPart = i + 1;
          break;
        }
        continue;
      }
      if (end === -1) {
        matchedSlash = false;
        end = i + 1;
      }
      if (code === 46) {
        if (startDot === -1) startDot = i;
        else if (preDotState !== 1) preDotState = 1;
      } else if (startDot !== -1) {
        preDotState = -1;
      }
    }
    if (end !== -1) {
      base = path.slice(startPart, end);
      if (
        startDot === -1 ||
        preDotState === 0 ||
        (preDotState === 1 &&
          startDot === end - 1 &&
          startDot === startPart + 1)
      ) {
        name = base;
      } else {
        name = path.slice(startPart, startDot);
        ext = path.slice(startDot, end);
      }
    }
    dir =
      startPart > 0 && startPart !== rootEnd
        ? path.slice(0, startPart - 1)
        : root;
    return { root, dir, base, ext, name };
  }

  // The precedence: dir over root, base over name and ext, and an ext given without its dot gets one.
  format(pathObject: FormatInputPathObject): string {
    const root = pathObject.root ?? "";
    const given = pathObject.dir ?? "";
    const dir = len16(given) > 0 ? given : root;
    let base = pathObject.base ?? "";
    if (len16(base) === 0) {
      const ext = pathObject.ext ?? "";
      base =
        (pathObject.name ?? "") +
        (len16(ext) === 0 || unit(ext, 0) === 46 ? ext : "." + ext);
    }
    if (len16(dir) === 0) return base;
    return dir === root ? dir + base : dir + "\\" + base;
  }
}

export const win32 = new PathWin32();
