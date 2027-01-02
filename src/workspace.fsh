import {
  existsSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
} from "std:fs";
import {
  dirname,
  isAbsolute,
  join,
  normalize,
  relative,
  resolve,
  sep,
} from "std:path";
import { catalogued, CompileError } from "./diag.fsh";
import {
  dependenciesIn,
  inManifest,
  MANIFEST,
  parseToml,
  readManifest,
  type Dependency,
  type Manifest,
  type SpannedValue,
  packageTable,
  spanOf,
} from "./manifest.fsh";

// A package of a workspace, by its name and real directory.
export type Member = { name: string; dir: string };

// A Fish member a TypeScript member imports, and the directory its client and types are written to.
export type TsImport = { member: string; out: string };

// A TypeScript package of a workspace: a directory with a package.json and no fish.toml, and the
// Fish members its package.json's `fish.imports` names.
export type TsMember = { name: string; dir: string; imports: TsImport[] };

// A workspace: its root's real directory and manifest, its Fish members in the order `members`
// lists them, the root's own package first when it has one, its TypeScript members, and its
// [workspace.dependencies].
export type Workspace = {
  dir: string;
  file: string;
  members: Member[];
  typescript: TsMember[];
  dependencies: Dependency[];
  overrides: Dependency[];
};

const PACKAGE_JSON = "package.json";

// Reads the workspace whose root manifest is `file`, or `given` as its text, finding and checking
// every member. Errors render against the manifest they are about.
/** @throws {CompileError | IoError} */
export function readWorkspace(file: string, given?: string): Workspace {
  const src = given ?? readFileSync(file, "utf8");
  const root = realpathSync(dirname(file));
  try {
    const tables = parseToml(src);
    const table = tables.get("workspace");
    if (table === undefined || Array.isArray(table))
      throw catalogued("E0905", "workspace.noTable", [MANIFEST], 0, 1);
    for (const { key } of table.keys.values()) {
      if (key.value !== "members")
        throw catalogued(
          "E0905",
          "workspace.noKey",
          [key.value],
          key.start,
          key.end,
        );
    }
    const pkg = tables.get("package");
    if (pkg === undefined) {
      // With no package of its own, the root manifest is only the workspace.
      for (const [name, found] of tables) {
        if (
          name === "" ||
          name === "workspace" ||
          name === "registry" ||
          name === "workspace.dependencies" ||
          name.startsWith("workspace.dependencies.") ||
          name === "overrides" ||
          name.startsWith("overrides.")
        )
          continue;
        const start = Array.isArray(found) ? found[0]!.start : found.start;
        const end = Array.isArray(found) ? found[0]!.end : found.end;
        throw catalogued("E0905", "workspace.packageTable", [name], start, end);
      }
    }
    let members: Member[] = [];
    let typescript: TsMember[] = [];
    let spans: [usize, usize][] = [];
    if (pkg !== undefined)
      members.push({ name: readManifest(src, root).name, dir: root });
    const listed = table.keys.get("members");
    if (listed === undefined)
      throw catalogued(
        "E0905",
        "workspace.needsMembers",
        [],
        table.start,
        table.end,
      );
    const list: Ref<SpannedValue> = listed.value;
    if (!Array.isArray(list.value))
      throw catalogued(
        "E0905",
        "workspace.memberForm",
        [],
        list.start,
        list.end,
      );
    for (const v of list.value) {
      if (typeof v.value !== "string")
        throw catalogued("E0905", "workspace.memberForm", [], v.start, v.end);
      for (const dir of memberDirs(root, v.value, v.start, v.end)) {
        if (
          members.some((m) => m.dir === dir) ||
          typescript.some((t) => t.dir === dir)
        )
          continue;
        const ts = existsSync(join(dir, MANIFEST))
          ? undefined
          : tsMember(root, dir, v.start, v.end);
        const name = ts !== undefined ? ts.name : memberName(dir);
        const other =
          members.find((m) => m.name === name)?.dir ??
          typescript.find((t) => t.name === name)?.dir;
        if (other !== undefined)
          throw catalogued(
            "E0905",
            "workspace.sameName",
            [name, shown(root, other), shown(root, dir)],
            v.start,
            v.end,
          );
        if (ts !== undefined) {
          typescript.push(ts);
          spans.push([v.start, v.end]);
        } else members.push({ name, dir });
      }
    }
    for (let i: usize = 0; i < typescript.length; i++) {
      const t: Ref<TsMember> = typescript[i]!;
      for (const imported of t.imports) {
        if (!members.some((m) => m.name === imported.member))
          throw catalogued(
            "E0905",
            "workspace.tsImportMember",
            [
              shown(root, t.dir),
              imported.member,
              members.map((m) => m.name).join(", "),
            ],
            spans[i]![0],
            spans[i]![1],
          );
      }
    }
    let dependencies: Dependency[] = dependenciesIn(
      tables,
      "workspace.dependencies",
    );
    for (const d of dependencies) {
      if ("workspace" in d)
        throw catalogued(
          "E0905",
          "workspace.ownDeclaration",
          [d.name],
          d.start,
          d.end,
        );
    }
    let overrides: Dependency[] = dependenciesIn(tables, "overrides");
    for (const o of overrides) {
      if ("workspace" in o)
        throw new CompileError(
          "E0905",
          `an [overrides] entry for '${o.name}' gives a version, path, or git source, not workspace = true`,
          o.start,
          o.end,
        );
    }
    return {
      dir: root,
      file: join(root, MANIFEST),
      members,
      typescript,
      dependencies,
      overrides,
    };
  } catch (e) {
    if (e instanceof CompileError) throw inManifest(e, file, src);
    throw e;
  }
}

// The real directories one `members` string names: a path, or every package directory matching
// a `*` in its last part.
/** @throws {CompileError | IoError} */
function memberDirs(
  root: string,
  written: string,
  start: usize,
  end: usize,
): string[] {
  if (
    written === "" ||
    isAbsolute(written) ||
    normalize(written).split(sep)[0] === ".."
  )
    throw catalogued("E0905", "workspace.memberForm", [], start, end);
  let dirs: string[] = [];
  if (!written.includes("*")) {
    const dir = resolve(root, written);
    if (!existsSync(dir) || !statSync(dir).isDirectory())
      throw catalogued(
        "E0905",
        "workspace.memberMissing",
        [written],
        start,
        end,
      );
    if (
      !existsSync(join(dir, MANIFEST)) &&
      !existsSync(join(dir, PACKAGE_JSON))
    )
      throw catalogued(
        "E0905",
        "workspace.memberNoManifest",
        [written, MANIFEST],
        start,
        end,
      );
    dirs.push(inside(root, realpathSync(dir), start, end));
    return dirs;
  }
  const parent = dirname(written);
  const pattern = written.slice(
    (parent === "." && !written.startsWith("./")
      ? 0
      : parent.length + 1) as i64,
  );
  if (parent.includes("*") || pattern.split("*").length > 2)
    throw catalogued("E0905", "workspace.memberForm", [], start, end);
  const under = resolve(root, parent);
  if (!existsSync(under) || !statSync(under).isDirectory())
    throw catalogued(
      "E0905",
      "workspace.membersParentMissing",
      [written, parent],
      start,
      end,
    );
  const parts = pattern.split("*");
  const before = parts[0]!;
  const after = parts[1]!;
  let names = readdirSync(under).filter(
    (n) =>
      !n.startsWith(".") &&
      n.startsWith(before) &&
      n.endsWith(after) &&
      n.length >= before.length + after.length,
  );
  names.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  // A pattern takes the directories that are packages, Fish or TypeScript, and passes over anything
  // else there.
  for (const n of names) {
    const dir = join(under, n);
    if (
      statSync(dir).isDirectory() &&
      (existsSync(join(dir, MANIFEST)) || existsSync(join(dir, PACKAGE_JSON)))
    )
      dirs.push(inside(root, realpathSync(dir), start, end));
  }
  return dirs;
}

// `dir`, once it is known to be inside the workspace's root, links followed.
/** @throws {CompileError} */
function inside(root: string, dir: string, start: usize, end: usize): string {
  if (dir !== root && !dir.startsWith(root + sep))
    throw catalogued("E0905", "workspace.memberOutside", [dir], start, end);
  return dir;
}

// A member's package name, read as written, with nothing inherited: reading what it inherits would
// read this workspace again.
/** @throws {CompileError | IoError} */
function memberName(dir: string): string {
  const file = join(dir, MANIFEST);
  const src = readFileSync(file, "utf8");
  try {
    const found = parseToml(src).get("workspace");
    if (found !== undefined) {
      const start = Array.isArray(found) ? found[0]!.start : found.start;
      const end = Array.isArray(found) ? found[0]!.end : found.end;
      throw catalogued("E0905", "workspace.nested", [], start, end);
    }
    return readManifest(src, dir).name;
  } catch (e) {
    if (e instanceof CompileError) throw inManifest(e, file, src);
    throw e;
  }
}

// What a TypeScript member's package.json says about it.
type PackageJson = {
  name?: string;
  fish?: { imports?: { [member: string]: string } };
};

// The TypeScript member in `dir`: its package.json's name and the Fish members its `fish.imports`
// names, each with the directory inside it their code is written to. Errors point at the member's
// string in the root manifest, since the package.json isn't Fish's to render.
/** @throws {CompileError | IoError} */
function tsMember(
  root: string,
  dir: string,
  start: usize,
  end: usize,
): TsMember {
  const at = join(shown(root, dir), PACKAGE_JSON);
  let read: PackageJson = {};
  try {
    read = JSON.parse<PackageJson>(
      readFileSync(join(dir, PACKAGE_JSON), "utf8").replace(/^\uFEFF/, ""),
    );
  } catch (e) {
    throw catalogued(
      "E0905",
      "workspace.tsPackage",
      [at, e instanceof Error ? e.message : "it isn't JSON"],
      start,
      end,
    );
  }
  const name = read.name ?? "";
  if (name === "")
    throw catalogued("E0905", "workspace.tsName", [at], start, end);
  let imports: TsImport[] = [];
  const listed = read.fish?.imports;
  if (listed !== undefined) {
    for (const [member, out] of Object.entries(listed!)) {
      if (
        out === "" ||
        isAbsolute(out) ||
        normalize(out).split(sep)[0] === ".."
      )
        throw catalogued(
          "E0905",
          "workspace.tsImportOut",
          [out, at],
          start,
          end,
        );
      imports.push({ member, out: resolve(dir, out) });
    }
  }
  return { name, dir, imports };
}

// The TypeScript members' imports of the Fish member `name`, each with the member importing it.
export function tsImportsOf(
  ws: Ref<Workspace>,
  name: string,
): { by: string; out: string }[] {
  let found: { by: string; out: string }[] = [];
  for (const t of ws.typescript) {
    for (const i of t.imports)
      if (i.member === name) found.push({ by: t.name, out: i.out });
  }
  return found;
}

function shown(root: string, dir: string): string {
  const near = relative(root, dir);
  return near !== "" ? near : ".";
}

// Whether the manifest at `file` has a [workspace] table, read only when it might.
/** @throws {IoError} */
function hasWorkspace(file: string): boolean {
  const src = readFileSync(file, "utf8");
  if (!src.includes("workspace")) return false;
  try {
    return parseToml(src).has("workspace");
  } catch (_e) {
    // A manifest that doesn't read is reported by whatever reads it as a package.
    return false;
  }
}

// The nearest workspace root at or above `from`, whether or not it lists `from`.
/** @throws {CompileError | IoError} */
export function workspaceAbove(from: string): Workspace | undefined {
  for (let dir = resolve(from); ; dir = dirname(dir)) {
    const file = join(dir, MANIFEST);
    if (existsSync(file) && hasWorkspace(file)) return readWorkspace(file);
    if (dirname(dir) === dir) return undefined;
  }
}

// The workspace the package in `dir` is a member of: the nearest one at or above it, when that one
// lists it. A package a workspace doesn't list is a package on its own.
/** @throws {CompileError | IoError} */
export function workspaceOf(dir: string): Workspace | undefined {
  const real = realpathSync(dir);
  const found = workspaceAbove(real);
  return found !== undefined && found.members.some((m) => m.dir === real)
    ? found
    : undefined;
}

// `manifest` with each `{ workspace = true }` dependency, dev-dependencies included, replaced by
// its workspace's entry, a path rewritten to lead from the member, and the member's capabilities
// kept when it gives them.
/** @throws {CompileError | IoError} */
export function inherited(manifest: Manifest): Manifest {
  const dev: Dependency[] | undefined = manifest.devDependencies.clone();
  if (
    !manifest.dependencies.some((d) => "workspace" in d) &&
    (dev === undefined || !dev.some((d) => "workspace" in d))
  )
    return manifest;
  const ws = workspaceOf(manifest.dir);
  const deps = fromWorkspace(manifest.dir, ws, [...manifest.dependencies]);
  const devDeps =
    dev !== undefined ? fromWorkspace(manifest.dir, ws, dev) : undefined;
  let out = manifest;
  out.dependencies = deps;
  if (devDeps !== undefined) out.devDependencies = devDeps;
  return out;
}

/** @throws {CompileError | IoError} */
function fromWorkspace(
  dir: string,
  ws: Ref<Workspace | undefined>,
  listed: Dependency[],
): Dependency[] {
  let deps: Dependency[] = [];
  for (const d of listed) {
    if (!("workspace" in d)) {
      deps.push(d.clone());
      continue;
    }
    if (ws === undefined)
      throw catalogued(
        "E0905",
        "workspace.notMember",
        [d.name],
        d.start,
        d.end,
      );
    const shared = ws.dependencies.find((w) => w.name === d.name);
    if (shared === undefined)
      throw catalogued(
        "E0905",
        "workspace.noDependency",
        [d.name],
        d.start,
        d.end,
      );
    const own = d.capabilities.clone();
    const given = shared.capabilities.clone();
    const capabilities =
      own !== undefined
        ? [...own]
        : given !== undefined
          ? [...given]
          : undefined;
    const isolated = d.isolated ?? shared.isolated;
    if ("version" in shared)
      deps.push({
        name: d.name,
        start: d.start,
        end: d.end,
        capabilities,
        isolated,
        version: shared.version,
      });
    else if ("path" in shared) {
      const near = relative(realpathSync(dir), resolve(ws.dir, shared.path));
      deps.push({
        name: d.name,
        start: d.start,
        end: d.end,
        capabilities,
        isolated,
        path: near !== "" ? near : ".",
      });
    } else if ("git" in shared)
      deps.push({
        name: d.name,
        start: d.start,
        end: d.end,
        capabilities,
        isolated,
        git: shared.git,
        rev: shared.rev,
      });
  }
  return deps;
}

// Checks `text` as the manifest at `file`, as a build would read it: its workspace, its package
// and the workspace dependencies it inherits. Errors render against the manifest they are about.
/** @throws {CompileError | IoError} */
export function checkManifest(file: string, text: string) {
  try {
    const tables = parseToml(text);
    if (tables.has("workspace")) readWorkspace(file, text);
    if (tables.has("package") || !tables.has("workspace"))
      inherited(readManifest(text, dirname(file)));
  } catch (e) {
    if (e instanceof CompileError) throw inManifest(e, file, text);
    throw e;
  }
}

// Reads and checks the manifest at `file`, whose entry, or lib, must exist when `needs` says so.
// An error in it renders against it, wherever it was reached from.
/** @throws {CompileError | IoError} */
export function loadManifest(file: string, needs?: "entry" | "lib"): Manifest {
  const src = readFileSync(file, "utf8");
  try {
    const manifest = inherited(readManifest(src, dirname(file)));
    const pkg = packageTable(src);
    for (const field of ["entry", "lib"]) {
      const at = spanOf(pkg, field);
      const named = field === "entry" ? manifest.entry : manifest.lib;
      const path = join(manifest.dir, named);
      if (!existsSync(path)) {
        if (field === needs)
          throw catalogued(
            "E0905",
            "workspace.fieldMissing",
            [field, named],
            at.start,
            at.end,
          );
        continue;
      }
      // A dependency's link can't carry the file out of the package either; the program's own may.
      if (
        needs === "lib" &&
        !realpathSync(path).startsWith(realpathSync(manifest.dir) + sep)
      )
        throw catalogued(
          "E0905",
          "workspace.fieldOutside",
          [field, named],
          at.start,
          at.end,
        );
    }
    return manifest;
  } catch (e) {
    if (e instanceof CompileError) throw inManifest(e, file, src);
    throw e;
  }
}
