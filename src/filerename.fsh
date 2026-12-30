// Computing workspace edits for LSP `workspace/willRenameFiles`: rewrites relative imports,
// re-exports, CommonJS require imports, and `fish.toml` entry points / workspace member paths
// referencing any renamed or moved `.fsh` file or directory.
import { lstatSync, readdirSync, readFileSync } from "std:fs";
import { basename, dirname, isAbsolute, join, relative, resolve } from "std:path";
import { fileURLToPath, pathToFileURL } from "std:url";
import { Lines } from "./diag.fsh";
import {
  findManifest,
  MANIFEST,
  parseToml,
  type SpannedValue,
  type Table,
  type TomlValue,
} from "./manifest.fsh";
import { parseRecovering, type Stmt } from "./parser.fsh";

export function willRenameCapability(): {
  filters: {
    scheme: string;
    pattern: { glob: string; matches: string };
  }[];
} {
  return {
    filters: [
      { scheme: "file", pattern: { glob: "**/*.fsh", matches: "file" } },
      { scheme: "file", pattern: { glob: "**/*", matches: "folder" } },
    ],
  };
}

export type FileRename = { oldUri: string; newUri: string };
export type FileEdit = { start: usize; end: usize; text: string };
export type FileRenameEdits = {
  edits: Map<string, FileEdit[]>;
  texts: Map<string, string>;
};

type RenameEntry = { oldPath: string; newPath: string; isDir: boolean };
type SpecStyle = "fsh" | "bare" | "dir-index" | "alt-ext";
type ResolvedSpec = { target: string; style: SpecStyle; ext: string };

const SKIP_DIRS = new Set<string>(["node_modules", ".git", "build", "target"]);

function toPosix(p: string): string {
  return p.replace(/\\/g, "/");
}

function pathFromFileUri(uri: string): string | undefined {
  if (!uri.startsWith("file:")) return undefined;
  try {
    return resolve(fileURLToPath(uri));
  } catch (_e) {
    return undefined;
  }
}

function isWithin(path: string, root: string): boolean {
  const rel = relative(root, path);
  return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
}

function isSymlink(path: string): boolean {
  try {
    return lstatSync(path).isSymbolicLink();
  } catch (_e) {
    return false;
  }
}

function isExistingFile(path: string): boolean {
  try {
    const st = lstatSync(path);
    return !st.isSymbolicLink() && st.isFile();
  } catch (_e) {
    return false;
  }
}

function isExistingDir(path: string): boolean {
  try {
    const st = lstatSync(path);
    return !st.isSymbolicLink() && st.isDirectory();
  } catch (_e) {
    return false;
  }
}

function readSourceText(path: string): string | undefined {
  if (isSymlink(path)) return undefined;
  try {
    return readFileSync(path, "utf8");
  } catch (_e) {
    return undefined;
  }
}

function walkWorkspace(
  dir: string,
  fshOut: Mut<string[]>,
  tomlOut: Mut<string[]>,
): void {
  let names: string[] = [];
  try {
    names = readdirSync(dir);
  } catch (_e) {
    return;
  }
  for (const name of names) {
    const p = join(dir, name);
    let directory = false;
    try {
      const st = lstatSync(p);
      if (st.isSymbolicLink()) continue;
      if (st.isFile()) {
        if (name.endsWith(".fsh")) fshOut.push(resolve(p));
        else if (name === MANIFEST) tomlOut.push(resolve(p));
      }
      directory = st.isDirectory();
    } catch (_e) {
      continue;
    }
    if (directory && !name.startsWith(".") && !SKIP_DIRS.has(name))
      walkWorkspace(p, fshOut, tomlOut);
  }
}

function mappedPath(p: string, renames: Ref<RenameEntry[]>): string | undefined {
  for (const r of renames) {
    if (!r.isDir && p === r.oldPath) return r.newPath;
    if (r.isDir) {
      if (p === r.oldPath) return r.newPath;
      const prefix = r.oldPath.endsWith("/") ? r.oldPath : `${r.oldPath}/`;
      if (p.startsWith(prefix))
        return `${r.newPath}/${p.slice(prefix.length as i64)}`;
    }
  }
  return undefined;
}

function statementSpecifier(s: Ref<Stmt>): string | undefined {
  if (s.kind === "import" || s.kind === "exportAll") return s.module;
  if (s.kind === "exportNamed") return s.module;
  if (s.kind === "importEquals" && s.require !== undefined) return s.require;
  return undefined;
}

function fileExistsInWorkspace(
  p: string,
  knownFsh: Ref<Set<string>>,
  renames: Ref<RenameEntry[]>,
): boolean {
  return (
    knownFsh.has(p) ||
    isExistingFile(p) ||
    mappedPath(p, renames) !== undefined
  );
}

function resolveRelative(
  fromDir: string,
  specifier: string,
  knownFsh: Ref<Set<string>>,
  renames: Ref<RenameEntry[]>,
): ResolvedSpec | undefined {
  const raw = resolve(fromDir, specifier);
  if (specifier.endsWith(".fsh")) {
    if (fileExistsInWorkspace(raw, knownFsh, renames))
      return { target: raw, style: "fsh", ext: ".fsh" };
    return undefined;
  }
  const alt = /\.(ts|js|mts|mjs)$/.exec(specifier);
  if (alt !== null) {
    const ext = alt[0]!;
    const bare = raw.slice(0, (raw.length - ext.length) as i64);
    const fsh = `${bare}.fsh`;
    if (fileExistsInWorkspace(fsh, knownFsh, renames))
      return { target: fsh, style: "alt-ext", ext };
    return undefined;
  }
  if (specifier === "." || specifier === ".." || specifier.endsWith("/")) {
    const idx = join(raw, "index.fsh");
    if (fileExistsInWorkspace(idx, knownFsh, renames))
      return { target: idx, style: "dir-index", ext: "" };
    return undefined;
  }
  const direct = `${raw}.fsh`;
  if (fileExistsInWorkspace(direct, knownFsh, renames))
    return { target: direct, style: "bare", ext: "" };
  const idx = join(raw, "index.fsh");
  if (fileExistsInWorkspace(idx, knownFsh, renames))
    return { target: idx, style: "dir-index", ext: "" };
  return undefined;
}

function formatSpecifier(
  fromDirAfter: string,
  targetAfter: string,
  style: SpecStyle,
  ext: string,
): string {
  const rel = toPosix(relative(fromDirAfter, targetAfter));
  let formatted = rel;
  if (style === "dir-index") {
    if (rel === "index.fsh") formatted = ".";
    else if (rel.endsWith("/index.fsh"))
      formatted = rel.slice(0, (rel.length - "/index.fsh".length) as i64);
    else if (rel.endsWith(".fsh"))
      formatted = rel.slice(0, (rel.length - 4) as i64);
  } else if (style === "bare") {
    if (rel.endsWith(".fsh"))
      formatted = rel.slice(0, (rel.length - 4) as i64);
  } else if (style === "alt-ext") {
    if (rel.endsWith(".fsh"))
      formatted = rel.slice(0, (rel.length - 4) as i64) + ext;
  }
  if (formatted === "") return ".";
  if (
    !formatted.startsWith("./") &&
    !formatted.startsWith("../") &&
    formatted !== "." &&
    formatted !== ".."
  )
    return `./${formatted}`;
  return formatted;
}

function specifierSpan(
  text: string,
  start: usize,
  end: usize,
  specifier: string,
): { start: usize; end: usize } | undefined {
  const slice = text.slice(start as i64, end as i64);
  const dbl = `"${specifier}"`;
  const sgl = `'${specifier}'`;
  const atDbl = slice.lastIndexOf(dbl);
  const atSgl = slice.lastIndexOf(sgl);
  const at = atDbl > atSgl ? atDbl : atSgl;
  if (at < 0) return undefined;
  const innerStart = start + (at as usize) + 1;
  return { start: innerStart, end: innerStart + specifier.length };
}

function isSimpleQuoted(text: string, start: usize, end: usize): boolean {
  if (end < start + 2 || end > text.length) return false;
  const q = text.charAt(start as i64);
  if (q !== '"' && q !== "'") return false;
  if (text.charAt((end - 1) as i64) !== q) return false;
  if (end >= start + 6 && text.slice(start as i64, (start + 3) as i64) === q.repeat(3))
    return false;
  return true;
}

function maybeRewriteTomlPath(
  v: Ref<SpannedValue>,
  renames: Ref<RenameEntry[]>,
  dirBefore: string,
  dirAfter: string,
  text: string,
  out: Mut<FileEdit[]>,
): void {
  const val: Ref<TomlValue> = v.value;
  if (typeof val !== "string") return;
  const raw: string = val;
  if (raw === "" || isAbsolute(raw) || raw.includes("*")) return;
  if (!isSimpleQuoted(text, v.start, v.end)) return;
  const resolvedBefore = resolve(dirBefore, raw);
  const resolvedAfter = mappedPath(resolvedBefore, renames) ?? resolvedBefore;
  if (resolvedAfter === resolvedBefore && dirAfter === dirBefore) return;
  let newRel = toPosix(relative(dirAfter, resolvedAfter));
  if (raw.startsWith("./") && !newRel.startsWith(".")) newRel = `./${newRel}`;
  if (newRel === raw) return;
  out.push({ start: v.start + 1, end: v.end - 1, text: newRel });
}

function rewriteTomlTablePaths(
  table: Ref<Table>,
  keys: string[],
  renames: Ref<RenameEntry[]>,
  dirBefore: string,
  dirAfter: string,
  text: string,
  out: Mut<FileEdit[]>,
): void {
  for (const key of keys) {
    const entry = table.keys.get(key);
    if (entry === undefined) continue;
    const val: Ref<TomlValue> = entry.value.value;
    if (typeof val === "string")
      maybeRewriteTomlPath(entry.value, renames, dirBefore, dirAfter, text, out);
    else if (Array.isArray(val)) {
      for (const item of val)
        maybeRewriteTomlPath(item, renames, dirBefore, dirAfter, text, out);
    } else if (val instanceof Map) {
      const pathEntry = val.get("path");
      if (pathEntry !== undefined)
        maybeRewriteTomlPath(
          pathEntry.value,
          renames,
          dirBefore,
          dirAfter,
          text,
          out,
        );
    }
  }
}

function rewriteToml(
  tomlPath: string,
  text: string,
  renames: Ref<RenameEntry[]>,
): FileEdit[] {
  let tables = new Map<string, Table | Table[]>();
  try {
    tables = parseToml(text);
  } catch (_e) {
    return [];
  }
  const dirBefore = dirname(tomlPath);
  const newTomlPath = mappedPath(tomlPath, renames) ?? tomlPath;
  const dirAfter = dirname(newTomlPath);
  let out: FileEdit[] = [];
  for (const [name, found] of tables) {
    if (Array.isArray(found)) {
      if (name === "bin") {
        for (const t of found)
          rewriteTomlTablePaths(
            t,
            ["path"],
            renames,
            dirBefore,
            dirAfter,
            text,
            out,
          );
      }
      continue;
    }
    if (name === "package") {
      rewriteTomlTablePaths(
        found,
        ["entry", "main", "lib", "bin"],
        renames,
        dirBefore,
        dirAfter,
        text,
        out,
      );
    } else if (name === "bin") {
      rewriteTomlTablePaths(
        found,
        ["path"],
        renames,
        dirBefore,
        dirAfter,
        text,
        out,
      );
    } else if (name === "frontend") {
      rewriteTomlTablePaths(
        found,
        ["entry"],
        renames,
        dirBefore,
        dirAfter,
        text,
        out,
      );
    } else if (name === "workspace") {
      rewriteTomlTablePaths(
        found,
        ["members"],
        renames,
        dirBefore,
        dirAfter,
        text,
        out,
      );
    } else if (
      name === "dependencies" ||
      name === "dev-dependencies" ||
      name === "workspace.dependencies"
    ) {
      for (const entry of found.keys.values()) {
        const val: Ref<TomlValue> = entry.value.value;
        if (val instanceof Map) {
          const pathEntry = val.get("path");
          if (pathEntry !== undefined)
            maybeRewriteTomlPath(
              pathEntry.value,
              renames,
              dirBefore,
              dirAfter,
              text,
              out,
            );
        }
      }
    } else if (
      name.startsWith("dependencies.") ||
      name.startsWith("dev-dependencies.") ||
      name.startsWith("workspace.dependencies.")
    ) {
      rewriteTomlTablePaths(
        found,
        ["path"],
        renames,
        dirBefore,
        dirAfter,
        text,
        out,
      );
    }
  }
  out.sort((a, b) => (a.start as i64) - (b.start as i64));
  return out;
}

// Computes the text edits (keyed by pre-rename file path) needed to keep every relative import,
// re-export, require, and `fish.toml` reference valid after `files` are renamed or moved.
export function willRenameEdits(
  files: Ref<FileRename[]>,
  open: Ref<Map<string, string>>,
  roots: Ref<string[]>,
): FileRenameEdits {
  let edits = new Map<string, FileEdit[]>();
  let texts = new Map<string, string>();
  let renames: RenameEntry[] = [];
  for (const f of files) {
    const oldPath = pathFromFileUri(f.oldUri);
    const newPath = pathFromFileUri(f.newUri);
    if (oldPath === undefined || newPath === undefined || oldPath! === newPath!)
      continue;
    if (isSymlink(oldPath!)) continue;
    let isDir = false;
    if (isExistingDir(oldPath!)) isDir = true;
    else if (isExistingFile(oldPath!)) isDir = false;
    else {
      const prefix = oldPath!.endsWith("/") ? oldPath! : `${oldPath!}/`;
      let hasChild = false;
      for (const k of open.keys()) {
        if (resolve(k).startsWith(prefix)) {
          hasChild = true;
          break;
        }
      }
      if (hasChild) isDir = true;
      else if (oldPath!.endsWith(".fsh")) isDir = false;
      else isDir = !basename(oldPath!).includes(".");
    }
    renames.push({ oldPath: oldPath!, newPath: newPath!, isDir });
  }
  if (renames.length === 0) return { edits, texts };

  let allowedRoots: string[] = [];
  for (const r of roots) {
    const rp = resolve(r);
    if (!allowedRoots.includes(rp)) allowedRoots.push(rp);
  }
  if (allowedRoots.length === 0) {
    for (const r of renames) {
      const probe = r.isDir ? r.oldPath : dirname(r.oldPath);
      const manifest = findManifest(probe);
      const fallback =
        manifest !== undefined ? resolve(dirname(manifest!)) : resolve(dirname(r.oldPath));
      if (!allowedRoots.includes(fallback)) allowedRoots.push(fallback);
    }
  }

  let fshFiles = new Map<string, string>();
  let tomlFiles = new Map<string, string>();
  let diskFsh: string[] = [];
  let diskToml: string[] = [];
  for (const root of allowedRoots) walkWorkspace(root, diskFsh, diskToml);
  for (const p of diskFsh) {
    if (!allowedRoots.some((r) => isWithin(p, r))) continue;
    const t = readSourceText(p);
    if (t !== undefined) fshFiles.set(p, t!);
  }
  for (const p of diskToml) {
    if (!allowedRoots.some((r) => isWithin(p, r))) continue;
    const t = readSourceText(p);
    if (t !== undefined) tomlFiles.set(p, t!);
  }
  for (const [rawPath, text] of open) {
    const p = resolve(rawPath);
    if (!allowedRoots.some((r) => isWithin(p, r)) || isSymlink(p)) continue;
    if (p.endsWith(".fsh")) fshFiles.set(p, text.clone());
    else if (basename(p) === MANIFEST) tomlFiles.set(p, text.clone());
  }

  let knownFsh = new Set<string>([...fshFiles.keys()]);
  for (const r of renames)
    if (!r.isDir && r.oldPath.endsWith(".fsh")) knownFsh.add(r.oldPath);

  for (const [filePath, text] of fshFiles) {
    const newFilePath = mappedPath(filePath, renames) ?? filePath;
    const fileMoved = newFilePath !== filePath;
    const fromDirBefore = dirname(filePath);
    const fromDirAfter = dirname(newFilePath);
    let statements: Stmt[] = [];
    try {
      statements = parseRecovering(text, { last: 0 }).program;
    } catch (_e) {
      continue;
    }
    let fileEdits: FileEdit[] = [];
    for (const s of statements) {
      const specifier = statementSpecifier(s);
      if (specifier === undefined || !/^\.\.?(\/|$)/.test(specifier!)) continue;
      const resolved = resolveRelative(
        fromDirBefore,
        specifier!,
        knownFsh,
        renames,
      );
      if (resolved === undefined) continue;
      const targetBefore = resolved!.target;
      const targetAfter = mappedPath(targetBefore, renames) ?? targetBefore;
      if (targetAfter === targetBefore && !fileMoved) continue;
      const newSpec = formatSpecifier(
        fromDirAfter,
        targetAfter,
        resolved!.style,
        resolved!.ext,
      );
      if (newSpec === specifier!) continue;
      const span = specifierSpan(text, s.start, s.end, specifier!);
      if (span !== undefined)
        fileEdits.push({ start: span!.start, end: span!.end, text: newSpec });
    }
    if (fileEdits.length > 0) {
      fileEdits.sort((a, b) => (a.start as i64) - (b.start as i64));
      edits.set(filePath, fileEdits);
      texts.set(filePath, text);
    }
  }

  for (const [tomlPath, text] of tomlFiles) {
    const tomlEdits = rewriteToml(tomlPath, text, renames);
    if (tomlEdits.length > 0) {
      edits.set(tomlPath, tomlEdits);
      texts.set(tomlPath, text);
    }
  }

  return { edits, texts };
}

// Serializes the `workspace/willRenameFiles` edits as an LSP `WorkspaceEdit` JSON string,
// or `"null"` when no edits are needed.
export function willRenameWorkspaceEdit(
  files: Ref<FileRename[]>,
  open: Ref<Map<string, string>>,
  roots: Ref<string[]>,
): string {
  if (files.length === 0) return "null";
  const made = willRenameEdits(files, open, roots);
  if (made.edits.size === 0) return "null";
  let lines = new Lines();
  let paths = [...made.edits.keys()];
  paths.sort();
  let out: string[] = [];
  for (const file of paths) {
    const src = made.texts.get(file)!;
    const edits = made.edits.get(file)!;
    let list: string[] = [];
    for (const e of edits) {
      const s = lines.locate(file, src, Math.min(e.start, src.length));
      const en = lines.locate(file, src, Math.min(e.end, src.length));
      list.push(
        JSON.stringify({
          range: {
            start: { line: s.line - 1, character: s.col - 1 },
            end: { line: en.line - 1, character: en.col - 1 },
          },
          newText: e.text,
        }),
      );
    }
    out.push(`${JSON.stringify(pathToFileURL(file).href)}:[${list.join(",")}]`);
  }
  return `{"changes":{${out.join(",")}}}`;
}
