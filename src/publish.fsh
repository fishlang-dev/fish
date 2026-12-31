import { spawnSync, which } from "std:child_process";
import { createHash } from "std:crypto";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join, normalize, relative, resolve, sep } from "std:path";
import { gunzipSync, gzipSync } from "std:zlib";
import type { ZlibError } from "std:zlib";
import { MAX_DOWNLOAD, MAX_UNPACKED, unpacked } from "./dependencies.fsh";
import { breakingChanges, publicApi, type ApiEntry } from "./compat.fsh";
import { firstLine, git, gitWith, isLocalGit } from "./git.fsh";
import {
  MANIFEST,
  readManifest,
  withoutDependency,
  type Capability,
  type Dependency,
  type Manifest,
} from "./manifest.fsh";
import { workspaceOf, type Member, loadManifest } from "./workspace.fsh";
import { MAX_ENTRIES, tar, untar, type TarFile } from "./tar.fsh";
import { CompileError, locate } from "./diag.fsh";
import { resolveSpecifier, specifierOf } from "./modules.fsh";
import { parse, type Span, type Stmt } from "./parser.fsh";
import { walkWhile, type Ids } from "./nodes.fsh";
import { covers } from "./reads.fsh";
import {
  compare,
  parseRange,
  parseVersion,
  satisfies,
  type Version,
} from "./semver.fsh";
import {
  INDEX_SCHEMA_VERSION,
  openIndex,
  registryUrl,
  resolveVersions,
  sparseBase,
  versions,
  type IndexEntry,
  type Request,
  type Unresolved,
} from "./registry_index.fsh";
import { cacheDir } from "./target.fsh";

// A package packed for the registry: its manifest, the archive's bytes and sha256, where it was
// written, the files it holds, the public API its lib exports, and where a registry can fetch the
// commit it was packed from to pack it again, as `<remote url>#<commit>`.
export type Packed = {
  manifest: Manifest;
  bytes: Uint8Array;
  sha256: string;
  file: string;
  files: string[];
  unsafe: UnsafeUse[];
  api: ApiEntry[];
  source: string | undefined;
};

// Packs the package whose manifest is `file`: the files git tracks in its directory that its
// include and exclude keep, checked as a build would check them once they come back from the
// registry. Refused while those files have changes, unless `dirty` allows it.
/** @throws {CompileError | Error | IoError | ZlibError} */
export function pack(file: string, dirty = false): Packed {
  let manifest = loadManifest(file, "lib");
  const dir = manifest.dir;
  if (manifest.overrides !== undefined && manifest.overrides!.length > 0)
    throw new Error(
      `a published package can't have [overrides] in ${MANIFEST}; remove [overrides] before publishing`,
    );
  const ws = workspaceOf(dir);
  if (ws !== undefined && ws!.overrides.length > 0)
    throw new Error(
      `can't publish while the workspace's ${MANIFEST} has [overrides]; remove [overrides] before publishing`,
    );
  const missing = [
    manifest.description === undefined
      ? `description = "what the package does"`
      : "",
    manifest.license === undefined
      ? `license = "MIT", or another SPDX expression`
      : "",
  ].filter((m) => m !== "");
  if (missing.length > 0)
    throw new Error(
      `a published package says what it is and how it is licensed; add ${missing.join(" and ")} under [package] in ${MANIFEST}`,
    );
  const shipped = publishedManifest(file, manifest);
  const outside = readManifest(shipped, dir).dependencies.find(
    (d) => !("version" in d),
  );
  if (outside !== undefined)
    throw new Error(
      `'${outside.name}' is a path or git dependency, and a published package depends only on the registry; give it a version range`,
    );
  if (git(dir, "rev-parse", "--show-toplevel").status !== 0)
    throw new Error(
      `the package at ${dir} isn't in a git repository; publishing packs the files git tracks`,
    );
  const changed = text(
    git(
      dir,
      "status",
      "--porcelain=v1",
      "-z",
      "--untracked-files=no",
      "--",
      ".",
    ).stdout,
  );
  const names = changed
    .split("\0")
    .filter((l) => l !== "")
    .map((l) => l.slice(3))
    .filter((n) => kept(manifest, n));
  if (names.length > 0 && !dirty) {
    throw new Error(
      `these tracked files have changes not yet committed: ${names.join(", ")}; commit them, or publish with --allow-dirty`,
    );
  }
  const listed = git(dir, "ls-files", "-s", "-z", "--", ".");
  if (listed.status !== 0)
    throw new Error(
      `git can't list the package's files: ${firstLine(text(listed.stderr))}`,
    );
  let files: { path: string; data: Uint8Array; executable: boolean }[] = [];
  for (const line of text(listed.stdout).split("\0")) {
    if (line === "") continue;
    const parts = line.split("\t");
    const meta = parts[0]!;
    const path = parts[1]!;
    const mode = meta.split(" ")[0]!;
    if (!kept(manifest, path)) continue;
    if (mode === "120000")
      throw new Error(
        `'${path}' is a symbolic link, which a package can't hold`,
      );
    if (mode === "160000")
      throw new Error(
        `'${path}' is a git submodule, which a package can't hold`,
      );
    // With --allow-dirty the bytes come from the working tree, which may no longer match the index.
    const stat = lstatSync(join(dir, path), { throwIfNoEntry: false });
    if (stat === undefined)
      throw new Error(
        `git tracks '${path}' but it has been deleted; commit the deletion or restore it`,
      );
    if (
      !stat.isFile() ||
      !realpathSync(join(dir, path)).startsWith(realpathSync(dir) + sep)
    )
      throw new Error(
        `'${path}' is a symbolic link, leads through one, or isn't a plain file, which a package can't hold`,
      );
    // The manifest goes out as published, its workspace's members named by version.
    const data =
      path === MANIFEST
        ? new Uint8Array(new TextEncoder().encode(shipped))
        : new Uint8Array(readFileSync(join(dir, path)));
    files.push({ path, data, executable: mode === "100755" });
  }
  if (!files.some((f) => f.path === MANIFEST))
    throw new Error(`git doesn't track ${MANIFEST}; add and commit it`);
  if (files.length > (MAX_ENTRIES as usize))
    throw new Error(
      `the package has ${files.length} files, more than the ${MAX_ENTRIES} a build accepts`,
    );
  let size: usize = 0;
  for (const f of files) size += f.data.length;
  if (size > (MAX_UNPACKED as usize))
    throw new Error(
      `the package's files come to more than the ${MAX_UNPACKED / 1024 / 1024} MiB a build accepts`,
    );
  // No name and no time in the gzip header, so the same files always make the same archive. The
  // archive is made of a copy, as the files are compared with what it unpacks into.
  const bytes = new Uint8Array(
    gzipSync(
      tar(
        files.map((f) => ({
          path: f.path,
          data: f.data.slice(),
          executable: f.executable,
        })),
      ),
      { level: 9 },
    ),
  );
  if (bytes.length > (MAX_DOWNLOAD as usize))
    throw new Error(
      `the archive is larger than the ${MAX_DOWNLOAD / 1024 / 1024} MiB a build downloads`,
    );
  // What a build will unpack must be exactly these files, with this manifest.
  const back = untar(
    new Uint8Array(gunzipSync(bytes.slice())),
    MAX_UNPACKED as usize,
  );
  const same =
    back.length === files.length &&
    back.every((f) => {
      const original = files.find((o) => o.path === f.path);
      return original !== undefined && sameBytes(original.data, f.data);
    });
  const inside = back.find((f) => f.path === MANIFEST);
  if (!same || inside === undefined)
    throw new Error("the archive didn't unpack back into the same files");
  const unpacked = readManifest(
    new TextDecoder().decode(inside.data.slice()),
    dir,
  );
  if (unpacked.name !== manifest.name || unpacked.version !== manifest.version)
    throw new Error("the archive's fish.toml doesn't match the package's");
  // The index line and the unsafe check read the dependencies as the archive declares them.
  manifest.dependencies = [...unpacked.dependencies];
  const api = readsBack(
    back,
    normalize(manifest.lib),
    manifest.include !== undefined || manifest.exclude !== undefined,
  );
  const out = join(dir, "target", "publish");
  mkdirSync(out, { recursive: true });
  const archive = join(out, `${manifest.name}-${manifest.version}.tar.gz`);
  writeFileSync(archive, bytes.slice());
  let sources: { path: string; text: string }[] = [];
  for (const f of back)
    sources.push({
      path: f.path,
      text: new TextDecoder().decode(f.data.slice()),
    });
  const uses = unsafeUses(sources);
  const sha256 = createHash("sha256").update(bytes.slice()).digest("hex");
  let paths = files.map((f) => f.path);
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  // Files allowed to differ from the commit can't be packed again from it.
  const source = dirty ? undefined : sourceOf(dir);
  return {
    manifest,
    bytes,
    sha256,
    file: archive,
    files: paths,
    unsafe: uses,
    api,
    source,
  };
}

// HEAD's commit and the URL of the remote it can be fetched from, origin when there is one, with
// any credentials an http URL holds left out; none when the repository has no remote.
function sourceOf(dir: string): string | undefined {
  const head = text(git(dir, "rev-parse", "HEAD").stdout).trim();
  const remotes = text(git(dir, "remote").stdout)
    .split("\n")
    .filter((r) => r !== "");
  if (head === "" || remotes.length === 0) return undefined;
  const url = text(
    git(
      dir,
      "remote",
      "get-url",
      remotes.includes("origin") ? "origin" : remotes[0]!,
    ).stdout,
  ).trim();
  if (url === "" || /[\s#]/.test(url)) return undefined;
  return `${url.replace(/^(https?:\/\/)[^/@]*@/i, "$1")}#${head}`;
}

// The fish.toml a package publishes: a path dependency on a member of its workspace written as
// `^<that member's version>`, once the registry has that version, and an entry taken from the
// workspace written as the workspace gives it. Its dev-dependencies are left out, as nothing
// depending on it resolves them. Every other byte is as the file stands.
/** @throws {CompileError | Error | IoError} */
function publishedManifest(file: string, manifest: Ref<Manifest>): string {
  const src = readFileSync(file, "utf8");
  const ws = workspaceOf(manifest.dir);
  let listed: string[] | undefined = undefined;
  let edits: { start: usize; end: usize; text: string }[] = [];
  const parsed = readManifest(src, manifest.dir);
  for (const raw of parsed.dependencies) {
    const d = manifest.dependencies.find((x) => x.name === raw.name)!;
    let range: string | undefined = undefined;
    if ("path" in d && ws !== undefined) {
      const at = resolve(manifest.dir, d.path);
      const real = existsSync(at) ? realpathSync(at) : at;
      const sibling = ws.members.find((m) => m.dir === real);
      if (sibling !== undefined)
        range = `^${publishedVersion(sibling, manifest, ws.dir)}`;
    } else if ("version" in d && "workspace" in raw) range = d.version;
    if (range === undefined) continue;
    edits.push(entryEdit(src, raw, range!, d.capabilities));
  }
  edits.sort((a, b) => (a.start > b.start ? -1 : a.start < b.start ? 1 : 0));
  let out = src;
  for (const e of edits)
    out = `${out.slice(0, e.start as i64)}${e.text}${out.slice(e.end as i64)}`;
  const dev = readManifest(out, manifest.dir).devDependencies;
  if (dev === undefined) return out;
  let gone = [...dev!];
  gone.sort((a, b) => (a.start > b.start ? -1 : a.start < b.start ? 1 : 0));
  for (const d of gone) out = withoutDependency(out, d);
  return out;
}

// The version of the workspace member `sibling` a published package depends on, refused until the
// registry has it.
/** @throws {CompileError | Error | IoError} */
function publishedVersion(
  sibling: Ref<Member>,
  manifest: Ref<Manifest>,
  root: string,
): string {
  const own = readManifest(
    readFileSync(join(sibling.dir, MANIFEST), "utf8"),
    sibling.dir,
  );
  const released = openIndex(registryUrl(manifest), true).listed(own.name);
  if (!released.some((e) => e.text === own.version && !e.yanked)) {
    const near = relative(root, sibling.dir);
    throw new Error(
      `'${own.name}' is the workspace's member at '${near !== "" ? near : "."}', and the registry doesn't have its version ${own.version} yet; publish it first, with 'fishc publish -p ${own.name}'`,
    );
  }
  return own.version;
}

// The text replacing a [dependencies] entry with one naming `range` from the registry: the inline
// entry from its key to its value's end, or a `[dependencies.<name>]` table to the next table.
function entryEdit(
  src: string,
  raw: Ref<Dependency>,
  range: string,
  capabilities: Ref<Capability[] | undefined>,
): { start: usize; end: usize; text: string } {
  const granted =
    capabilities !== undefined
      ? `capabilities = [${capabilities.map((c) => `"${c}"`).join(", ")}]`
      : "";
  if (src.charAt(raw.start as i64) !== "[")
    return {
      start: raw.start,
      end: raw.end,
      text: `${raw.name} = { version = "${range}"${granted !== "" ? `, ${granted}` : ""} }`,
    };
  let end = src.length;
  for (
    let at = src.indexOf("\n", raw.end as i64);
    at >= 0;
    at = src.indexOf("\n", at + 1)
  ) {
    if (
      src
        .slice(at + 1)
        .trimStart()
        .startsWith("[")
    ) {
      end = (at + 1) as usize;
      break;
    }
  }
  return {
    start: raw.start,
    end,
    text: `[dependencies.${raw.name}]\nversion = "${range}"\n${granted !== "" ? `${granted}\n` : ""}${end < src.length ? "\n" : ""}`,
  };
}

// Whether the manifest's include and exclude keep a package-relative path: fish.toml always, and
// otherwise a path an include glob lists, when there are any, that no exclude glob lists. A glob
// naming a directory keeps or drops everything under it.
function kept(manifest: Ref<Manifest>, path: string): boolean {
  if (path === MANIFEST) return true;
  if (manifest.include !== undefined && !covers(manifest.include!, path))
    return false;
  return manifest.exclude === undefined || !covers(manifest.exclude!, path);
}

// What a process wrote, as text.
function text(bytes: Uint8Array): string {
  return new TextDecoder().decode(bytes);
}

function sameBytes(a: Ref<Uint8Array>, b: Ref<Uint8Array>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

// Refuses an archive missing its lib, or a file the lib reaches through relative imports, as
// happens when git doesn't track one or the manifest's include or exclude leaves it out: unpacked
// by itself, it wouldn't build. `filtered` says the manifest has include or exclude globs. Gives
// the public API the unpacked lib exports.
/** @throws {CompileError | Error | IoError} */
function readsBack(
  files: Ref<TarFile[]>,
  lib: string,
  filtered: boolean,
): ApiEntry[] {
  const fix = filtered
    ? "if the manifest's include or exclude leaves it out, change them; if git doesn't track it, add and commit it"
    : "if git doesn't track it, add and commit it";
  if (!files.some((f) => f.path === lib))
    throw new Error(
      filtered
        ? `the archive would leave out the lib '${lib}'; ${fix}`
        : `git doesn't track the lib '${lib}', so the archive would leave it out; add and commit it`,
    );
  const at = mkdtempSync(join(tmpdir(), "fish-publish-"));
  try {
    for (const f of files) {
      mkdirSync(dirname(join(at, f.path)), { recursive: true });
      writeFileSync(join(at, f.path), f.data.slice());
    }
    let seen = new Set<string>();
    visitUnpacked(at, join(at, lib), seen, fix);
    return publicApi(at, lib);
  } finally {
    rmSync(at, { recursive: true, force: true });
  }
}

// Refuses `file`, unpacked under `at`, when it doesn't parse or imports through a relative path a
// file the archive doesn't hold, then looks at each file it imports that way.
/** @throws {CompileError | Error | IoError} */
function visitUnpacked(
  at: string,
  file: string,
  seen: Mut<Set<string>>,
  fix: string,
): void {
  if (seen.has(file)) return;
  seen.add(file);
  let program: Stmt[] = [];
  let ids: Ids = { last: 0 };
  try {
    program = parse(readFileSync(file, "utf8"), ids);
  } catch (e) {
    throw new Error(`${relative(at, file)} doesn't parse: ${e.message}`);
  }
  // Each statement is taken out of the program, since reading its specifier takes it.
  while (program.length > 0) {
    const s = program.shift()!;
    const span: Span = { start: s.start, end: s.end };
    const specifier = specifierOf(s);
    if (specifier === undefined || !/^\.\.?(\/|$)/.test(specifier)) continue;
    let found: string | undefined = undefined;
    try {
      let looked: string[] = [];
      found = resolveSpecifier(file, specifier, span, looked);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
    }
    if (found === undefined || !found.startsWith(at + sep))
      throw new Error(
        `'${relative(at, file)}' imports '${specifier}', which the archive doesn't hold; ${fix}`,
      );
    visitUnpacked(at, found, seen, fix);
  }
}

// One use of unsafe: where it is, and what it is.
export type UnsafeUse = { file: string; line: usize; col: usize; what: string };

// Every `unsafe` block or expression, and every C declaration, in a package's .fsh files, as the
// design doc asks the package manager to flag them.
/** @throws {Error} */
export function unsafeUses(
  files: Ref<{ path: string; text: string }[]>,
): UnsafeUse[] {
  let uses: UnsafeUse[] = [];
  for (const f of files) {
    if (!f.path.endsWith(".fsh")) continue;
    const path = f.path;
    const text = f.text;
    let program: Stmt[] = [];
    let ids: Ids = { last: 0 };
    try {
      program = parse(text, ids);
    } catch (e) {
      throw new Error(`${path} doesn't parse: ${(e as CompileError).message}`);
    }
    walkWhile({ of: "stmts", node: program }, (n) => {
      if (n.of === "stmt" && n.node.kind === "unsafe")
        uses.push(useAt(path, text, n.node.start, "unsafe block"));
      if (n.of === "expr" && n.node.kind === "unsafe")
        uses.push(useAt(path, text, n.node.start, "unsafe expression"));
      if (n.of === "stmt" && n.node.kind === "declare") {
        uses.push(
          useAt(
            path,
            text,
            n.node.start,
            n.node.body.kind === "function"
              ? `C declaration of '${n.node.body.name}'`
              : "C declaration",
          ),
        );
        return false;
      }
      return true;
    });
  }
  uses.sort((a, b) => {
    if (a.file !== b.file) return a.file < b.file ? -1 : 1;
    if (a.line !== b.line) return a.line < b.line ? -1 : 1;
    return a.col < b.col ? -1 : a.col > b.col ? 1 : 0;
  });
  return uses;
}

function useAt(
  file: string,
  text: string,
  start: usize,
  what: string,
): UnsafeUse {
  const { line, col } = locate(text, start);
  return { file, line, col, what };
}

// The registry dependencies a build of this package would use that the index marks as using
// unsafe, at the versions resolution picks.
/** @throws {Error | IoError | Unresolved} */
export function unsafeDependencies(manifest: Ref<Manifest>): IndexEntry[] {
  let roots = new Map<string, Request[]>();
  for (const d of manifest.dependencies)
    if ("version" in d)
      roots.set(d.name, [{ range: d.version, by: manifest.name }]);
  if (roots.size === 0) return [];
  const index = openIndex(registryUrl(manifest), true);
  const picked = resolveVersions(index, roots);
  let found: IndexEntry[] = [];
  for (const name of [...picked.keys()]) {
    const e = picked.get(name)!;
    if (e.unsafe) found.push(e);
  }
  return found;
}

// Refuses a release that breaks the public API of the version before it in the registry, the
// greatest one below it not yanked, when a caret range on that version would still pick it up:
// such a release needs the next major version, or the next minor below 1.0.0, as Cargo reads them.
/** @throws {Error | IoError} */
export function checkCompatible(packed: Ref<Packed>): void {
  const { name, version } = packed.manifest;
  const own = parseVersion(version);
  if (own === undefined) return;
  const index = openIndex(registryUrl(packed.manifest), true);
  let previous: IndexEntry | undefined = undefined;
  for (const e of index.listed(name)) {
    if (e.yanked || compare(e.version, own!) >= 0) continue;
    if (previous === undefined || compare(e.version, previous!.version) > 0)
      previous = e.clone();
  }
  if (previous === undefined) return;
  const range = parseRange(`^${previous!.text}`);
  if (range === undefined || !satisfies(own!, range!)) return;
  let dir = "";
  try {
    dir = unpacked(index, previous!);
  } catch (e) {
    throw new Error(
      `can't read ${name} ${previous!.text} from the registry to compare its public API: ${(e as Error).message}`,
    );
  }
  let lib = "";
  try {
    lib = normalize(
      readManifest(readFileSync(join(dir, MANIFEST), "utf8"), dir).lib,
    );
  } catch (e) {
    throw new Error(
      `the registry's ${name} ${previous!.text} has a ${MANIFEST} this fishc can't read: ${(e as CompileError).message}`,
    );
  }
  const changes = breakingChanges(publicApi(dir, lib), packed.api);
  if (changes.length === 0) return;
  throw new Error(
    `${name} ${version} breaks the public API of ${previous!.text}, which a caret range on ${previous!.text} would still pick up:\n${changes.map((c) => `  ${c}\n`).join("")}raise the version in ${MANIFEST} to ${breakingVersion(previous!.version)} or later to publish it`,
  );
}

// The first version a caret range on `v` leaves out.
function breakingVersion(v: Ref<Version>): string {
  if (v.major > 0) return `${v.major + 1}.0.0`;
  if (v.minor > 0) return `0.${v.minor + 1}.0`;
  return `0.0.${v.patch + 1}`;
}

// A release prepared in a working clone of the index: its branch, and where the clone is.
export type Prepared = {
  branch: string;
  clone: string;
  archive: string;
  line: string;
};

/** @throws {Error | IoError} */
function inClone(
  clone: string,
  args: string[],
  allowFile: boolean = false,
): string {
  const done = gitWith(clone, allowFile, ...args);
  if (done.status !== 0)
    throw new Error(
      `git ${args[0]} in the index's clone failed: ${firstLine(text(done.stderr))}`,
    );
  return text(done.stdout).trim();
}

// The full clone of the index at `url` that changes to `name` are prepared in, fetched, with
// `branch` checked out fresh from the index's default branch; gives the clone and the commit
// `branch` was at before, if it was.
/** @throws {Error | IoError} */
function freshBranch(
  url: string,
  name: string,
  branch: string,
): { clone: string; earlier: string } {
  if (which("git") === null)
    throw new Error(
      "publishing needs the git command, which isn't on PATH; install git",
    );
  const clone = join(
    cacheDir(),
    "publish",
    `${name}-${createHash("sha256").update(url).digest("hex").slice(0, 12)}`,
  );
  const local = isLocalGit(url);
  if (!existsSync(join(clone, ".git"))) {
    mkdirSync(clone, { recursive: true });
    inClone(clone, ["clone", "--quiet", "--", url, "."], local);
  } else {
    inClone(clone, ["fetch", "--quiet", "origin"], local);
    inClone(clone, ["remote", "set-head", "origin", "--auto"], local);
  }
  const earlier = text(
    git(
      clone,
      "rev-parse",
      "--verify",
      "--quiet",
      `refs/heads/${branch}^{commit}`,
    ).stdout,
  ).trim();
  inClone(clone, [
    "checkout",
    "--quiet",
    "--force",
    "-B",
    branch,
    "origin/HEAD",
  ]);
  inClone(clone, ["clean", "--quiet", "-fdx"]);
  return { clone, earlier };
}

/** @throws {Error | IoError} */
function commitIn(clone: string, message: string): void {
  const committed = git(clone, "commit", "--quiet", "-m", message);
  if (committed.status !== 0)
    throw new Error(
      `can't commit in the index's clone: ${firstLine(text(committed.stderr))}; set git's user.name and user.email`,
    );
}

// The archive and its index line committed on a branch of a full clone of the index, brought up
// to the index's default branch first, so a version already published there is refused.
/** @throws {Error | IoError} */
export function prepare(
  packed: Ref<Packed>,
  provenancePath?: string,
): Prepared {
  const { name, version } = packed.manifest;
  const url = registryUrl(packed.manifest);
  const branch = `publish/${name}-${version}`;
  const { clone, earlier } = freshBranch(url, name, branch);
  if (
    existsSync(join(clone, name.slice(0, 2), name)) &&
    versions(url, clone, name).some((e) => e.text === version)
  ) {
    throw new Error(
      `'${name}' ${version} is already in the registry; raise the version in ${MANIFEST} to publish again`,
    );
  }
  const archive = join("archives", name, `${version}.tar.gz`);
  mkdirSync(join(clone, "archives", name), { recursive: true });
  writeFileSync(join(clone, archive), packed.bytes.slice());
  let staged: string[] = [archive];
  let provenanceSha256: string | undefined = undefined;
  if (provenancePath !== undefined && existsSync(provenancePath!)) {
    const provBytes = readFileSync(provenancePath!);
    provenanceSha256 = createHash("sha256")
      .update(provBytes.clone())
      .digest("hex");
    const provRel = join("archives", name, `${version}.provenance.json`);
    writeFileSync(join(clone, provRel), provBytes);
    staged.push(provRel);
  }
  let dependencies: { [name: string]: string } = {};
  for (const d of packed.manifest.dependencies)
    if ("version" in d) dependencies[d.name] = d.version;
  const line =
    provenanceSha256 !== undefined
      ? JSON.stringify({
          schemaVersion: INDEX_SCHEMA_VERSION,
          name,
          version,
          dependencies,
          sha256: packed.sha256,
          yanked: false,
          unsafe: packed.unsafe.length > 0,
          description: packed.manifest.description,
          provenance: provenanceSha256!,
        })
      : JSON.stringify({
          schemaVersion: INDEX_SCHEMA_VERSION,
          name,
          version,
          dependencies,
          sha256: packed.sha256,
          yanked: false,
          unsafe: packed.unsafe.length > 0,
          description: packed.manifest.description,
        });
  const file = join(name.slice(0, 2), name);
  mkdirSync(join(clone, name.slice(0, 2)), { recursive: true });
  const before = existsSync(join(clone, file))
    ? readFileSync(join(clone, file), "utf8")
    : "";
  writeFileSync(
    join(clone, file),
    `${before}${before === "" || before.endsWith("\n") ? "" : "\n"}${line}\n`,
  );
  staged.push(file);
  inClone(clone, ["add", "--", ...staged]);
  commitIn(clone, `${name} ${version}`);
  // The same release prepared again keeps its earlier commit, even on an older base, so a branch
  // already pushed to the fork can be pushed again after a failed submit.
  // An earlier commit that never got the release, as when its commit failed, holds no archive.
  function blob(rev: string): string {
    return text(
      git(clone, "rev-parse", "--verify", "--quiet", `${rev}:${archive}`)
        .stdout,
    ).trim();
  }
  if (
    earlier !== "" &&
    blob(earlier) !== "" &&
    blob(earlier) === blob("HEAD") &&
    text(git(clone, "show", `${earlier}:${file}`).stdout).endsWith(`${line}\n`)
  ) {
    inClone(clone, ["reset", "--quiet", "--hard", earlier]);
  }
  return { branch, clone, archive, line };
}

// `version` of `name` marked yanked in its index line, committed on a branch of the same clone
// publishing prepares in. The line is edited in place, so its other fields keep their text.
/** @throws {Error | IoError} */
export function prepareYank(
  url: string,
  name: string,
  version: string,
): Prepared {
  const branch = `yank/${name}-${version}`;
  const { clone, earlier } = freshBranch(url, name, branch);
  const listed = versions(url, clone, name).find((e) => e.text === version);
  if (listed === undefined)
    throw new Error(`the registry has no version ${version} of '${name}'`);
  if (listed.yanked) throw new Error(`'${name}' ${version} is already yanked`);
  const file = join(name.slice(0, 2), name);
  let lines = readFileSync(join(clone, file), "utf8").split("\n");
  let line = "";
  for (let i: usize = 0; i < lines.length; i++) {
    const found = /"version"\s*:\s*"([^"]*)"/.exec(lines[i]!);
    if (found === null || found[1] !== version) continue;
    const was = lines[i]!;
    line = /"yanked"\s*:/.test(was)
      ? was.replace(/"yanked"\s*:\s*(false|null)/, `"yanked":true`)
      : was.replace(/\}\s*$/, `,"yanked":true}`);
    lines[i] = line;
  }
  writeFileSync(join(clone, file), lines.join("\n"));
  if (
    versions(url, clone, name).find((e) => e.text === version)?.yanked !== true
  )
    throw new Error(
      `can't mark ${version} yanked in the index's line for '${name}': ${line}`,
    );
  inClone(clone, ["add", "--", file]);
  commitIn(clone, `yank ${name} ${version}`);
  // As for a release, the same yank prepared again keeps its earlier commit, so it pushes again.
  if (
    earlier !== "" &&
    text(git(clone, "show", `${earlier}:${file}`).stdout) ===
      text(git(clone, "show", `HEAD:${file}`).stdout)
  ) {
    inClone(clone, ["reset", "--quiet", "--hard", earlier]);
  }
  return { branch, clone, archive: "", line };
}

// Sends `method` to a registry server's `path` below its base, authorized by FISH_REGISTRY_TOKEN,
// with `headers` and the body in `body`, if any. The token goes to curl in a file in a directory
// only this user can read, so no other process sees it in curl's arguments.
/** @throws {Error | IoError} */
function toServer(
  url: string,
  method: string,
  path: string,
  headers: string,
  body: string | undefined,
  refused: string,
): string {
  const base = sparseBase(url)!.replace(/\/index$/, "");
  const token = process.env.FISH_REGISTRY_TOKEN ?? "";
  if (token === "")
    throw new Error(
      `publishing to '${url}' needs FISH_REGISTRY_TOKEN set to a token the registry gave you`,
    );
  if (/[\r\n]/.test(token))
    throw new Error("FISH_REGISTRY_TOKEN holds a line break");
  if (which("curl") === null)
    throw new Error(
      "publishing needs the curl command, which isn't on PATH; install curl",
    );
  const dir = mkdtempSync(join(tmpdir(), "fish-publish-"));
  const file = join(dir, "headers");
  try {
    writeFileSync(file, `authorization: Bearer ${token}\n${headers}`);
    let data: string[] = [];
    if (body !== undefined) data = ["--data-binary", `@${body}`];
    const sent = spawnSync("curl", [
      "-q",
      "--silent",
      "--show-error",
      "--fail-with-body",
      "--proto",
      "=https,http",
      "--max-time",
      "600",
      "-X",
      method,
      "-H",
      `@${file}`,
      ...data,
      "--",
      `${base}${path}`,
    ]);
    if (sent.status !== 0) {
      const said = text(sent.stdout).trim();
      throw new Error(
        `the registry refused ${refused}: ${
          said !== ""
            ? said
            : text(sent.stderr)
                .trim()
                .replace(/^curl: \(\d+\) /, "")
        }`,
      );
    }
    return base;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// Sends a release to a registry server, its index line's fields as headers beside the archive;
// gives the package's URL there.
/** @throws {Error | IoError} */
export function upload(
  packed: Ref<Packed>,
  provenanceSha256?: string,
): string {
  const { name, version } = packed.manifest;
  let dependencies: { [name: string]: string } = {};
  for (const d of packed.manifest.dependencies)
    if ("version" in d) dependencies[d.name] = d.version;
  const provHeader =
    provenanceSha256 !== undefined
      ? `fish-provenance-sha256: ${provenanceSha256!}\n`
      : "";
  const headers = `fish-dependencies: ${JSON.stringify(dependencies)}\nfish-unsafe: ${packed.unsafe.length > 0 ? "true" : "false"}\n${packed.source !== undefined ? `fish-source: ${packed.source}\n` : ""}${provHeader}content-type: application/gzip\n`;
  const base = toServer(
    registryUrl(packed.manifest),
    "PUT",
    `/api/v1/packages/${name}/${version}`,
    headers,
    packed.file,
    `${name} ${version}`,
  );
  return `${base}/api/v1/packages/${name}`;
}

// Marks a version yanked on a registry server; gives the package's URL there.
/** @throws {Error | IoError} */
export function yankOnServer(
  url: string,
  name: string,
  version: string,
): string {
  const base = toServer(
    url,
    "POST",
    `/api/v1/packages/${name}/${version}/yank`,
    "",
    undefined,
    `yanking ${name} ${version}`,
  );
  return `${base}/api/v1/packages/${name}`;
}

// A GitHub repository's owner/name, from an https or ssh URL, when it is one.
function githubSlug(url: string): string | undefined {
  const found =
    /^(?:https?:\/\/github\.com\/|ssh:\/\/git@github\.com\/|git@github\.com:)([A-Za-z0-9][A-Za-z0-9._-]*\/[A-Za-z0-9._-]+?)(?:\.git)?\/?$/.exec(
      url,
    );
  if (found === null) return undefined;
  const slug = found[1]!;
  const parts = slug.split("/");
  if (
    parts[0] === "." ||
    parts[0] === ".." ||
    parts[1] === "." ||
    parts[1] === ".."
  )
    return undefined;
  return slug;
}

// Pushes a prepared change to the index at `index` to the author's fork and opens a pull request
// against the index with gh, titled `title`, after `confirm` agrees; the prepared branch stays
// either way, so a failed submit can be tried again.
/** @throws {Error | IoError} */
export function submit(
  prepared: Ref<Prepared>,
  index: string,
  title: string,
  body: string,
  fork: string | undefined,
  confirm: (question: string) => boolean,
): string {
  if (which("gh") === null)
    throw new Error(
      "submitting needs GitHub's gh command, which isn't on PATH; install it, or push the prepared branch and open the pull request yourself",
    );
  const slug = githubSlug(index);
  /** @throws {Error | IoError} */
  function gh(args: string[]): string {
    const done = spawnSync("gh", args.clone(), { cwd: prepared.clone });
    if (done.status !== 0)
      throw new Error(
        `gh ${args.slice(0, 2).join(" ")} failed: ${firstLine(text(done.stderr))}; the change is still prepared on ${prepared.branch}`,
      );
    return text(done.stdout).trim();
  }
  // An empty --fork names no fork to make, though the push still goes to it.
  const forked = fork !== undefined && fork !== "";
  if (!forked && slug === undefined)
    throw new Error(
      `the registry '${index}' isn't on GitHub, so name where to push with --fork <url>`,
    );
  let target = fork ?? "";
  if (fork === undefined && slug !== undefined)
    target = `https://github.com/${gh(["api", "user", "--jq", ".login"])}/${slug.split("/")[1]}.git`;
  const head = text(
    git(prepared.clone, "rev-parse", "--abbrev-ref", "origin/HEAD").stdout,
  )
    .trim()
    .replace(/^origin\//, "");
  const base = head !== "" ? head : "main";
  const forking =
    !forked && slug !== undefined ? `fork ${slug} to your account, ` : "";
  if (
    !confirm(
      `${forking}push ${prepared.branch} to ${target} and open a pull request against ${index} (${base})? [y/N] `,
    )
  )
    throw new Error(
      `nothing was pushed; the change is still prepared on ${prepared.branch}`,
    );
  if (!forked && slug !== undefined)
    gh(["repo", "fork", slug, "--clone=false", "--remote=false"]);
  // gh's credentials, since builds' git leaves out the system config where a keychain helper lives.
  const credentials = ["-c", "credential.helper=!gh auth git-credential"];
  const pushed = gitWith(
    prepared.clone,
    isLocalGit(target),
    ...credentials,
    "push",
    "--quiet",
    "--",
    target,
    `${prepared.branch}:${prepared.branch}`,
  );
  if (pushed.status !== 0)
    throw new Error(
      `can't push to ${target}: ${firstLine(text(pushed.stderr))}; the change is still prepared on ${prepared.branch}`,
    );
  const pushedTo = githubSlug(target);
  const owner = pushedTo === undefined ? undefined : pushedTo.split("/")[0];
  const branch =
    owner !== undefined ? `${owner}:${prepared.branch}` : prepared.branch;
  if (slug !== undefined)
    return gh([
      "pr",
      "create",
      "--repo",
      slug,
      "--base",
      base,
      "--head",
      branch,
      "--title",
      title,
      "--body",
      body,
    ]);
  return gh([
    "pr",
    "create",
    "--base",
    base,
    "--head",
    branch,
    "--title",
    title,
    "--body",
    body,
  ]);
}
