import { Dirent, readdirSync, statSync } from "std:fs";
import { isAbsolute, matchesGlob, resolve } from "std:path";

export type GlobScanOptions = {
  cwd?: string;
  dot?: boolean;
  absolute?: boolean;
  followSymlinks?: boolean;
  throwErrorOnBrokenSymlink?: boolean;
  onlyFiles?: boolean;
};

type ResolvedGlobScan = {
  cwd: string;
  dot: boolean;
  absolute: boolean;
  followSymlinks: boolean;
  throwErrorOnBrokenSymlink: boolean;
  onlyFiles: boolean;
};

function resolveGlobScanOptions(
  options: Ref<string | GlobScanOptions | null>,
): ResolvedGlobScan {
  if (options === null) {
    return {
      cwd: ".",
      dot: false,
      absolute: false,
      followSymlinks: false,
      throwErrorOnBrokenSymlink: false,
      onlyFiles: true,
    };
  }
  if (typeof options === "string") {
    return {
      cwd: options.clone(),
      dot: false,
      absolute: false,
      followSymlinks: false,
      throwErrorOnBrokenSymlink: false,
      onlyFiles: true,
    };
  }
  return {
    cwd: options.cwd ?? ".",
    dot: options.dot ?? false,
    absolute: options.absolute ?? false,
    followSymlinks: options.followSymlinks ?? false,
    throwErrorOnBrokenSymlink: options.throwErrorOnBrokenSymlink ?? false,
    onlyFiles: options.onlyFiles ?? true,
  };
}

function globHasMagic(segment: string): boolean {
  return (
    segment.includes("*") ||
    segment.includes("?") ||
    segment.includes("[") ||
    segment.includes("{")
  );
}

function globUnder(dir: string, name: string): string {
  if (dir === "") return name;
  return dir.endsWith("/") ? dir + name : dir + "/" + name;
}

function globCode(s: string, i: i64): i64 {
  return i >= 0 && i < (s.length as i64)
    ? (s.charCodeAt(i as usize) as i64)
    : -1;
}

// Brace expansion for dot-permissive matching: 'a{b,c}' -> ['ab', 'ac'].
function globExpandBraces(pattern: string): string[] {
  const len = pattern.length as i64;
  let depth: i64 = 0;
  let open: i64 = -1;
  let commas: i64[] = [];
  for (let i: i64 = 0; i < len; i++) {
    const c = globCode(pattern, i);
    if (c === 123) {
      if (depth === 0) {
        open = i;
        commas = [];
      }
      depth++;
    } else if (c === 44 && depth === 1) {
      commas.push(i);
    } else if (c === 125 && depth > 0) {
      depth--;
      if (depth === 0 && commas.length > 0) {
        const head = pattern.slice(0, open);
        const tail = pattern.slice(i + 1);
        let out: string[] = [];
        let from = open + 1;
        commas.push(i);
        for (const comma of commas) {
          for (const rest of globExpandBraces(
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

function globClassEnd(glob: string, g: i64): i64 {
  const len = glob.length as i64;
  let i = g + 1;
  if (globCode(glob, i) === 33 || globCode(glob, i) === 94) i++;
  if (globCode(glob, i) === 93) i++;
  while (i < len && globCode(glob, i) !== 93) i++;
  return i < len ? i : -1;
}

function globClassHas(glob: string, from: i64, end: i64, c: i64): boolean {
  let i = from;
  const negated = globCode(glob, i) === 33 || globCode(glob, i) === 94;
  if (negated) i++;
  let found = false;
  let first = true;
  while (i < end) {
    const low = globCode(glob, i);
    if (globCode(glob, i + 1) === 45 && i + 2 < end) {
      if (c >= low && c <= globCode(glob, i + 2)) found = true;
      i += 3;
    } else {
      if (c === low && (low !== 93 || first)) found = true;
      i++;
    }
    first = false;
  }
  return found !== negated;
}

function globDotFrom(glob: string, g: i64, name: string, n: i64): boolean {
  const glen = glob.length as i64;
  const nlen = name.length as i64;
  if (g === glen) return n === nlen;
  const c = globCode(glob, g);
  if (c === 42) {
    let next = g;
    while (globCode(glob, next) === 42) next++;
    for (let k = n; k <= nlen; k++)
      if (globDotFrom(glob, next, name, k)) return true;
    return false;
  }
  if (n === nlen) return false;
  if (c === 63) return globDotFrom(glob, g + 1, name, n + 1);
  if (c === 91) {
    const end = globClassEnd(glob, g);
    if (end > 0)
      return (
        globClassHas(glob, g + 1, end, globCode(name, n)) &&
        globDotFrom(glob, end + 1, name, n + 1)
      );
  }
  return c === globCode(name, n) && globDotFrom(glob, g + 1, name, n + 1);
}

function globDotSegments(
  globs: Ref<string[]>,
  g: usize,
  names: Ref<string[]>,
  n: usize,
): boolean {
  if (g === globs.length) return n === names.length;
  if (globs[g] === "**") {
    if (g + 1 === globs.length && n === names.length) return false;
    for (let k = n; k <= names.length; k++) {
      if (globDotSegments(globs, g + 1, names, k)) return true;
    }
    return false;
  }
  return (
    n < names.length &&
    globDotFrom(globs[g], 0, names[n], 0) &&
    globDotSegments(globs, g + 1, names, n + 1)
  );
}

function globMatchDot(path: string, pattern: string): boolean {
  const names = path.split("/");
  for (const one of globExpandBraces(pattern.replaceAll("\\", "/"))) {
    if (globDotSegments(one.split("/"), 0, names, 0)) return true;
  }
  return false;
}

function globMatch(path: string, pattern: string, dot: boolean): boolean {
  if (!dot) return matchesGlob(path, pattern);
  return globMatchDot(path, pattern);
}

@blocking
function globDirKey(path: string): string {
  try {
    const st = statSync(path);
    return st.dev + ":" + st.ino;
  } catch (_e) {
    return "";
  }
}

type GlobQueueItem = {
  dir: string;
  level: i64;
  ancestors: Set<string>;
};

function globCloneAncestors(
  ancestors: Ref<Set<string>>,
  extra: string,
): Set<string> {
  let next = new Set<string>();
  for (const k of ancestors) next.add(k.clone());
  if (extra !== "") next.add(extra);
  return next;
}

// Asynchronous directory walk for Bun.Glob.scan.
async function* globScanAsync(
  written: string,
  opts: ResolvedGlobScan,
): AsyncGenerator<string> throws IoError {
  let pattern = written.replaceAll("\\", "/");
  while (pattern.startsWith("./")) pattern = pattern.slice(2);
  const segments = pattern.split("/");
  let fixed: i64 = 0;
  while (
    fixed + 1 < (segments.length as i64) &&
    !globHasMagic(segments[fixed as usize])
  )
    fixed++;
  const root =
    fixed === 1 && segments[0] === ""
      ? "/"
      : segments.slice(0, fixed).join("/");
  const rest = segments.slice(fixed);
  const depth = rest.includes("**") ? -1 : (rest.length as i64);
  let dotted = opts.dot;
  if (!dotted) {
    for (const s of rest)
      if (s.startsWith(".") || s.includes("{.") || s.includes(",."))
        dotted = true;
  }

  let initialAncestors = new Set<string>();
  if (opts.followSymlinks) {
    const startDisk =
      root === "" ? opts.cwd : isAbsolute(root) ? root : globUnder(opts.cwd, root);
    const rootKey = await spawnBlocking(() => globDirKey(startDisk));
    if (rootKey !== "") initialAncestors.add(rootKey);
  }

  let seen = new Set<string>();
  let queue: GlobQueueItem[] = [
    { dir: root, level: 1, ancestors: initialAncestors },
  ];
  let nextIdx: usize = 0;
  while (nextIdx < queue.length) {
    const dir = queue[nextIdx].dir.clone();
    const level = queue[nextIdx].level;
    const ancestors = globCloneAncestors(queue[nextIdx].ancestors, "");
    nextIdx++;
    const onDisk =
      dir === "" ? opts.cwd : isAbsolute(dir) ? dir : globUnder(opts.cwd, dir);
    let entries: Dirent[] = [];
    try {
      entries = await spawnBlocking(() =>
        readdirSync(onDisk, { withFileTypes: true, recursive: false }),
      );
    } catch (_e) {
      continue;
    }
    if (
      level === 1 &&
      dir !== "" &&
      !opts.onlyFiles &&
      rest.every((s) => s === "**") &&
      !seen.has(dir)
    ) {
      seen.add(dir.clone());
      yield opts.absolute ? resolve(opts.cwd, dir) : dir;
    }
    for (const e of entries) {
      const rel = globUnder(dir, e.name);
      let isFile = e.isFile();
      let isDir = e.isDirectory();
      let dirKey = "";
      if (e.isSymbolicLink() && opts.followSymlinks) {
        const full = globUnder(onDisk, e.name);
        let broken = false;
        let brokenErr: IoError | null = null;
        try {
          const st = await spawnBlocking(() => statSync(full));
          isFile = st.isFile();
          isDir = st.isDirectory();
          if (isDir) dirKey = st.dev + ":" + st.ino;
        } catch (err) {
          broken = true;
          brokenErr = err;
        }
        if (broken) {
          if (opts.throwErrorOnBrokenSymlink && brokenErr !== null)
            throw brokenErr;
          continue;
        }
      } else if (isDir && opts.followSymlinks) {
        const full = globUnder(onDisk, e.name);
        dirKey = await spawnBlocking(() => globDirKey(full));
      }

      if (
        (!opts.onlyFiles || isFile) &&
        !seen.has(rel) &&
        globMatch(rel, pattern, opts.dot)
      ) {
        seen.add(rel.clone());
        yield opts.absolute ? resolve(opts.cwd, rel) : rel.clone();
      }
      if (
        isDir &&
        (depth < 0 || level < depth) &&
        (dotted || !e.name.startsWith("."))
      ) {
        if (opts.followSymlinks && dirKey !== "" && ancestors.has(dirKey))
          continue;
        queue.push({
          dir: rel,
          level: level + 1,
          ancestors: opts.followSymlinks
            ? globCloneAncestors(ancestors, dirKey)
            : new Set<string>(),
        });
      }
    }
  }
}

// Synchronous directory walk for Bun.Glob.scanSync.
function* globScanSync(
  written: string,
  opts: ResolvedGlobScan,
): Generator<string> throws IoError {
  let pattern = written.replaceAll("\\", "/");
  while (pattern.startsWith("./")) pattern = pattern.slice(2);
  const segments = pattern.split("/");
  let fixed: i64 = 0;
  while (
    fixed + 1 < (segments.length as i64) &&
    !globHasMagic(segments[fixed as usize])
  )
    fixed++;
  const root =
    fixed === 1 && segments[0] === ""
      ? "/"
      : segments.slice(0, fixed).join("/");
  const rest = segments.slice(fixed);
  const depth = rest.includes("**") ? -1 : (rest.length as i64);
  let dotted = opts.dot;
  if (!dotted) {
    for (const s of rest)
      if (s.startsWith(".") || s.includes("{.") || s.includes(",."))
        dotted = true;
  }

  let initialAncestors = new Set<string>();
  if (opts.followSymlinks) {
    const startDisk =
      root === "" ? opts.cwd : isAbsolute(root) ? root : globUnder(opts.cwd, root);
    const rootKey = globDirKey(startDisk);
    if (rootKey !== "") initialAncestors.add(rootKey);
  }

  let seen = new Set<string>();
  let queue: GlobQueueItem[] = [
    { dir: root, level: 1, ancestors: initialAncestors },
  ];
  let nextIdx: usize = 0;
  while (nextIdx < queue.length) {
    const dir = queue[nextIdx].dir.clone();
    const level = queue[nextIdx].level;
    const ancestors = globCloneAncestors(queue[nextIdx].ancestors, "");
    nextIdx++;
    const onDisk =
      dir === "" ? opts.cwd : isAbsolute(dir) ? dir : globUnder(opts.cwd, dir);
    let entries: Dirent[] = [];
    try {
      entries = readdirSync(onDisk, { withFileTypes: true, recursive: false });
    } catch (_e) {
      continue;
    }
    if (
      level === 1 &&
      dir !== "" &&
      !opts.onlyFiles &&
      rest.every((s) => s === "**") &&
      !seen.has(dir)
    ) {
      seen.add(dir.clone());
      yield opts.absolute ? resolve(opts.cwd, dir) : dir;
    }
    for (const e of entries) {
      const rel = globUnder(dir, e.name);
      let isFile = e.isFile();
      let isDir = e.isDirectory();
      let dirKey = "";
      if (e.isSymbolicLink() && opts.followSymlinks) {
        const full = globUnder(onDisk, e.name);
        let broken = false;
        let brokenErr: IoError | null = null;
        try {
          const st = statSync(full);
          isFile = st.isFile();
          isDir = st.isDirectory();
          if (isDir) dirKey = st.dev + ":" + st.ino;
        } catch (err) {
          broken = true;
          brokenErr = err;
        }
        if (broken) {
          if (opts.throwErrorOnBrokenSymlink && brokenErr !== null)
            throw brokenErr;
          continue;
        }
      } else if (isDir && opts.followSymlinks) {
        const full = globUnder(onDisk, e.name);
        dirKey = globDirKey(full);
      }

      if (
        (!opts.onlyFiles || isFile) &&
        !seen.has(rel) &&
        globMatch(rel, pattern, opts.dot)
      ) {
        seen.add(rel.clone());
        yield opts.absolute ? resolve(opts.cwd, rel) : rel.clone();
      }
      if (
        isDir &&
        (depth < 0 || level < depth) &&
        (dotted || !e.name.startsWith("."))
      ) {
        if (opts.followSymlinks && dirKey !== "" && ancestors.has(dirKey))
          continue;
        queue.push({
          dir: rel,
          level: level + 1,
          ancestors: opts.followSymlinks
            ? globCloneAncestors(ancestors, dirKey)
            : new Set<string>(),
        });
      }
    }
  }
}

// Bun.Glob: compiles a glob pattern for path matching and filesystem scanning.
class Glob {
  #pattern: string;

  constructor(pattern: string) {
    this.#pattern = pattern;
  }

  match(input: string): boolean {
    return globMatch(input, this.#pattern, true);
  }

  async *scan(
    options?: string | GlobScanOptions,
  ): AsyncGenerator<string> throws IoError {
    for await (const p of globScanAsync(
      this.#pattern.clone(),
      resolveGlobScanOptions(options),
    ))
      yield p;
  }

  *scanSync(
    options?: string | GlobScanOptions,
  ): Generator<string> throws IoError {
    for (const p of globScanSync(
      this.#pattern.clone(),
      resolveGlobScanOptions(options),
    ))
      yield p;
  }
}

export { Glob };
