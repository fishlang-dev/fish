declare function fsh_rt_cwd(): Ptr<u8>;

// A string's length and the UTF-16 unit at an index, in i64.
function size(s: string): i64 {
  return s.length as i64;
}

// Past the end there is no unit, as a working directory the system couldn't give is empty.
function at(s: string, i: i64): i64 {
  return i >= 0 && i < size(s) ? (s.charCodeAt(i as usize) as i64) : -1;
}

function lastSlashOf(s: string): i64 {
  for (let i = size(s) - 1; i >= 0; i--) if (at(s, i) === 47) return i;
  return -1;
}

export const sep = "/";
export const delimiter = ":";

// Node's normalizeString: a path's segments with "." dropped and ".." taken back, above the root
// too when it is relative.
function normalizeString(path: string, allowAboveRoot: boolean): string {
  let res = "";
  let lastSegmentLength: i64 = 0;
  let lastSlash: i64 = -1;
  let dots: i64 = 0;
  let code: i64 = 0;
  for (let i: i64 = 0; i <= size(path); ++i) {
    if (i < size(path)) code = at(path, i);
    else if (code === 47) break;
    else code = 47;
    if (code === 47) {
      if (lastSlash === i - 1 || dots === 1) {
      } else if (dots === 2) {
        if (
          size(res) < 2 ||
          lastSegmentLength !== 2 ||
          at(res, size(res) - 1) !== 46 ||
          at(res, size(res) - 2) !== 46
        ) {
          if (size(res) > 2) {
            const lastSlashIndex = size(res) - lastSegmentLength - 1;
            if (lastSlashIndex === -1) {
              res = "";
              lastSegmentLength = 0;
            } else {
              res = res.slice(0, lastSlashIndex);
              lastSegmentLength = size(res) - 1 - lastSlashOf(res);
            }
            lastSlash = i;
            dots = 0;
            continue;
          } else if (size(res) !== 0) {
            res = "";
            lastSegmentLength = 0;
            lastSlash = i;
            dots = 0;
            continue;
          }
        }
        if (allowAboveRoot) {
          res = size(res) > 0 ? res + "/.." : "..";
          lastSegmentLength = 2;
        }
      } else {
        if (size(res) > 0) res = res + "/" + path.slice(lastSlash + 1, i);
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

function cwd(): string {
  return unsafe { fromCString(fsh_rt_cwd()) };
}

export function resolve(...args: string[]): string {
  if (
    args.length === 0 ||
    (args.length === 1 && (args[0] === "" || args[0] === "."))
  ) {
    const here = cwd();
    if (at(here, 0) === 47) return here;
  }
  let resolvedPath = "";
  let resolvedAbsolute = false;
  for (
    let i: i64 = (args.length as i64) - 1;
    i >= 0 && !resolvedAbsolute;
    i--
  ) {
    const path = args[i as usize];
    if (size(path) === 0) continue;
    resolvedPath = path + "/" + resolvedPath;
    resolvedAbsolute = at(path, 0) === 47;
  }
  if (!resolvedAbsolute) {
    const here = cwd();
    resolvedPath = here + "/" + resolvedPath;
    resolvedAbsolute = at(here, 0) === 47;
  }
  resolvedPath = normalizeString(resolvedPath, !resolvedAbsolute);
  if (resolvedAbsolute) return "/" + resolvedPath;
  return resolvedPath.length > 0 ? resolvedPath : ".";
}

export function normalize(path: string): string {
  if (size(path) === 0) return ".";
  const isAbsolute = at(path, 0) === 47;
  const trailingSeparator = at(path, size(path) - 1) === 47;
  let out = normalizeString(path, !isAbsolute);
  if (size(out) === 0) {
    if (isAbsolute) return "/";
    return trailingSeparator ? "./" : ".";
  }
  if (trailingSeparator) out = out + "/";
  return isAbsolute ? "/" + out : out;
}

export function join(...args: string[]): string {
  let parts: string[] = [];
  for (const arg of args) if (size(arg) > 0) parts.push(arg);
  if (parts.length === 0) return ".";
  return normalize(parts.join("/"));
}

export function relative(from: string, to: string): string {
  if (from === to) return "";
  const a = resolve(from);
  const b = resolve(to);
  if (a === b) return "";
  const fromStart: i64 = 1;
  const fromEnd = size(a);
  const fromLen = fromEnd - fromStart;
  const toStart: i64 = 1;
  const toLen = size(b) - toStart;
  const length = fromLen < toLen ? fromLen : toLen;
  let lastCommonSep: i64 = -1;
  let i: i64 = 0;
  for (; i < length; i++) {
    const fromCode = at(a, fromStart + i);
    if (fromCode !== at(b, toStart + i)) break;
    else if (fromCode === 47) lastCommonSep = i;
  }
  if (i === length) {
    if (toLen > length) {
      if (at(b, toStart + i) === 47) return b.slice(toStart + i + 1);
      if (i === 0) return b.slice(toStart + i);
    } else if (fromLen > length) {
      if (at(a, fromStart + i) === 47) lastCommonSep = i;
      else if (i === 0) lastCommonSep = 0;
    }
  }
  let out = "";
  for (i = fromStart + lastCommonSep + 1; i <= fromEnd; ++i) {
    if (i === fromEnd || at(a, i) === 47)
      out = out + (size(out) === 0 ? ".." : "/..");
  }
  return out + b.slice(toStart + lastCommonSep);
}

export function dirname(path: string): string {
  if (size(path) === 0) return ".";
  const hasRoot = at(path, 0) === 47;
  let end: i64 = -1;
  let matchedSlash = true;
  for (let i: i64 = size(path) - 1; i >= 1; --i) {
    if (at(path, i) === 47) {
      if (!matchedSlash) {
        end = i;
        break;
      }
    } else {
      matchedSlash = false;
    }
  }
  if (end === -1) return hasRoot ? "/" : ".";
  if (hasRoot && end === 1) return "//";
  return path.slice(0, end);
}

export function basename(path: string, suffix?: string): string {
  let start: i64 = 0;
  let end: i64 = -1;
  let matchedSlash = true;
  if (suffix !== null && size(suffix) > 0 && size(suffix) <= size(path)) {
    if (suffix === path) return "";
    let extIdx: i64 = size(suffix) - 1;
    let firstNonSlashEnd: i64 = -1;
    for (let i: i64 = size(path) - 1; i >= 0; --i) {
      const code = at(path, i);
      if (code === 47) {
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
          if (code === at(suffix, extIdx)) {
            if (--extIdx === -1) end = i;
          } else {
            extIdx = -1;
            end = firstNonSlashEnd;
          }
        }
      }
    }
    if (start === end) end = firstNonSlashEnd;
    else if (end === -1) end = size(path);
    return path.slice(start, end);
  }
  for (let i: i64 = size(path) - 1; i >= 0; --i) {
    if (at(path, i) === 47) {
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

export function extname(path: string): string {
  let startDot: i64 = -1;
  let startPart: i64 = 0;
  let end: i64 = -1;
  let matchedSlash = true;
  let preDotState: i64 = 0;
  for (let i: i64 = size(path) - 1; i >= 0; --i) {
    const code = at(path, i);
    if (code === 47) {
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

export function isAbsolute(path: string): boolean {
  return at(path, 0) === 47;
}

export type ParsedPath = {
  root: string;
  dir: string;
  base: string;
  ext: string;
  name: string;
};

export function parse(path: string): ParsedPath {
  let root = "";
  let dir = "";
  let base = "";
  let ext = "";
  let name = "";
  if (size(path) === 0) return { root, dir, base, ext, name };
  const absolute = at(path, 0) === 47;
  if (absolute) root = "/";
  let startDot: i64 = -1;
  let startPart: i64 = 0;
  let end: i64 = -1;
  let matchedSlash = true;
  let preDotState: i64 = 0;
  for (let i: i64 = size(path) - 1; i >= (absolute ? 1 : 0); --i) {
    const code = at(path, i);
    if (code === 47) {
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
    const start = startPart === 0 && absolute ? 1 : startPart;
    base = path.slice(start, end);
    if (
      startDot === -1 ||
      preDotState === 0 ||
      (preDotState === 1 && startDot === end - 1 && startDot === startPart + 1)
    ) {
      name = base;
    } else {
      name = path.slice(start, startDot);
      ext = path.slice(startDot, end);
    }
  }
  if (startPart > 0) dir = path.slice(0, startPart - 1);
  else if (absolute) dir = "/";
  return { root, dir, base, ext, name };
}

export type FormatInputPathObject = {
  root?: string;
  dir?: string;
  base?: string;
  ext?: string;
  name?: string;
};

// The precedence: dir over root, base over name and ext, and an ext given without its dot gets one.
export function format(pathObject: FormatInputPathObject): string {
  const root = pathObject.root ?? "";
  const given = pathObject.dir ?? "";
  const dir = size(given) > 0 ? given : root;
  let base = pathObject.base ?? "";
  if (size(base) === 0) {
    const ext = pathObject.ext ?? "";
    base =
      (pathObject.name ?? "") +
      (size(ext) === 0 || at(ext, 0) === 46 ? ext : "." + ext);
  }
  if (size(dir) === 0) return base;
  return dir === root ? dir + base : dir + "/" + base;
}

// Node's path.matchesGlob: whether a path matches a glob, read as minimatch reads it for Node,
// with no filesystem access. '*' and '?' stay inside a segment, '**' as a whole segment stands
// for any run of segments, '[...]' is a class ('!' or '^' negating it), '{a,b}' alternatives,
// and '\' is a separator, not an escape. A wildcard matches no name starting with '.', nor '.'
// or '..', unless the pattern writes the dot. Names compare case-sensitively on every platform.
export function matchesGlob(path: string, pattern: string): boolean {
  const names = path.split("/");
  for (const one of expandBraces(pattern.replaceAll("\\", "/"))) {
    if (globSegments(one.split("/"), 0, names, 0)) return true;
  }
  return false;
}

// A pattern's brace alternatives, each written out: 'a{b,c{d,e}}' is 'ab', 'acd' and 'ace'. A
// brace with no comma at its level, or never closed, is kept as written.
function expandBraces(pattern: string): string[] {
  let depth: i64 = 0;
  let open: i64 = -1;
  let commas: i64[] = [];
  for (let i: i64 = 0; i < size(pattern); i++) {
    const c = at(pattern, i);
    if (c === 123) {
      if (depth === 0) {
        open = i;
        commas = [];
      }
      depth++;
    } else if (c === 44 && depth === 1) commas.push(i);
    else if (c === 125 && depth > 0) {
      depth--;
      if (depth === 0 && commas.length > 0) {
        const head = pattern.slice(0, open);
        const tail = pattern.slice(i + 1);
        let out: string[] = [];
        let from = open + 1;
        commas.push(i);
        for (const comma of commas) {
          for (const rest of expandBraces(
            head + pattern.slice(from, comma) + tail,
          ))
            out.push(rest);
          from = comma + 1;
        }
        return out;
      }
    }
  }
  return [pattern];
}

// Whether names from n match the pattern's segments from g, a '**' taking any run of names that
// don't start with a dot.
function globSegments(
  globs: Ref<string[]>,
  g: usize,
  names: Ref<string[]>,
  n: usize,
): boolean {
  if (g === globs.length) return n === names.length;
  if (globs[g] === "**") {
    // A last '**' takes the rest, but only when there is some.
    if (g + 1 === globs.length && n === names.length) return false;
    for (let k = n; k <= names.length; k++) {
      if (globSegments(globs, g + 1, names, k)) return true;
      if (k < names.length && names[k].startsWith(".")) return false;
    }
    return false;
  }
  return (
    n < names.length &&
    globName(globs[g], names[n]) &&
    globSegments(globs, g + 1, names, n + 1)
  );
}

// Whether one name matches one segment's pattern.
function globName(glob: string, name: string): boolean {
  if (at(name, 0) === 46 && at(glob, 0) !== 46) return glob === name;
  if ((name === "." || name === "..") && glob !== name) return false;
  return globFrom(glob, 0, name, 0);
}

function globFrom(glob: string, g: i64, name: string, n: i64): boolean {
  if (g === size(glob)) return n === size(name);
  const c = at(glob, g);
  if (c === 42) {
    let next = g;
    while (at(glob, next) === 42) next++;
    for (let k = n; k <= size(name); k++)
      if (globFrom(glob, next, name, k)) return true;
    return false;
  }
  if (n === size(name)) return false;
  if (c === 63) return globFrom(glob, g + 1, name, n + 1);
  if (c === 91) {
    const end = classEnd(glob, g);
    if (end > 0)
      return (
        classHas(glob, g + 1, end, at(name, n)) &&
        globFrom(glob, end + 1, name, n + 1)
      );
  }
  return c === at(name, n) && globFrom(glob, g + 1, name, n + 1);
}

// Where the class opened at g closes, or -1 when it doesn't and its '[' is literal. A ']' first in
// the class, after any '!' or '^', is a member.
function classEnd(glob: string, g: i64): i64 {
  let i = g + 1;
  if (at(glob, i) === 33 || at(glob, i) === 94) i++;
  if (at(glob, i) === 93) i++;
  while (i < size(glob) && at(glob, i) !== 93) i++;
  return i < size(glob) ? i : -1;
}

// Whether the class between from and end holds the unit c, its ranges included.
function classHas(glob: string, from: i64, end: i64, c: i64): boolean {
  let i = from;
  const negated = at(glob, i) === 33 || at(glob, i) === 94;
  if (negated) i++;
  let found = false;
  let first = true;
  while (i < end) {
    const low = at(glob, i);
    if (at(glob, i + 1) === 45 && i + 2 < end) {
      if (c >= low && c <= at(glob, i + 2)) found = true;
      i += 3;
    } else {
      if (c === low && (low !== 93 || first)) found = true;
      i++;
    }
    first = false;
  }
  return found !== negated;
}
