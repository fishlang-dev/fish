// Unit tests for LSP `workspace/willRenameFiles` import, re-export, require, and manifest rewrites.
import { mkdirSync, symlinkSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { pathToFileURL } from "std:url";
import {
  willRenameCapability,
  willRenameWorkspaceEdit,
  type FileRename,
} from "../../src/filerename.fsh";
import { removed, same, scratch } from "./support.fsh";

type Position = { line: usize; character: usize };
type Range = { start: Position; end: Position };
type TextEdit = { range: Range; newText: string };
type WorkspaceEdit = { changes?: Map<string, TextEdit[]> };

function write(dir: string, rel: string, content: string): string {
  const path = join(dir, rel);
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, content);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
  return path;
}

function uri(path: string): string {
  return pathToFileURL(path).href;
}

function offsetAt(src: string, pos: Ref<Position>): usize {
  let start: usize = 0;
  for (let line: usize = 0; line < pos.line; line++) {
    const nl = src.indexOf("\n", start as i64);
    if (nl < 0) return src.length;
    start = (nl as usize) + 1;
  }
  const nl = src.indexOf("\n", start as i64);
  const end: usize = nl < 0 ? src.length : (nl as usize);
  return Math.min(start + pos.character, end);
}

function applyEdits(src: string, edits: Ref<TextEdit[]>): string {
  let sorted = edits.map((e) => ({
    start: offsetAt(src, e.range.start),
    end: offsetAt(src, e.range.end),
    text: e.newText,
  }));
  sorted.sort((a, b) => (b.start as i64) - (a.start as i64));
  let out = src;
  for (const e of sorted)
    out = out.slice(0, e.start as i64) + e.text + out.slice(e.end as i64);
  return out;
}

function editsFor(resultJson: string, targetUri: string): TextEdit[] | undefined {
  let parsed: WorkspaceEdit | null = null;
  try {
    parsed = JSON.parse<WorkspaceEdit | null>(resultJson);
  } catch (e) {
    assert(false, `invalid WorkspaceEdit JSON: ${e.message}`);
  }
  if (parsed === null || parsed!.changes === undefined) return undefined;
  return parsed!.changes!.get(targetUri);
}

test("willRename capability advertises .fsh file and folder filters", () => {
  const json = JSON.stringify({
    workspace: { fileOperations: { willRename: willRenameCapability() } },
  });
  assert(
    json.includes('"fileOperations":{"willRename":{"filters":'),
    `expected workspace.fileOperations.willRename in capabilities: ${json}`,
  );
  assert(
    json.includes('"glob":"**/*.fsh","matches":"file"'),
    `expected .fsh file filter in capabilities: ${json}`,
  );
  assert(
    json.includes('"glob":"**/*","matches":"folder"'),
    `expected folder filter in capabilities: ${json}`,
  );
});

test("renaming a .fsh file updates import, export from, export *, and require while preserving extension and quote style", () => {
  const dir = scratch("fishc-will-rename-file-");
  const oldPath = write(dir, "src/util.fsh", "export const x: i64 = 1;\n");
  const newPath = join(dir, "src/helpers.fsh");
  const mainSrc =
    'import { x } from "./util.fsh";\nexport { x as y } from \'./util\';\nexport * from "./util.fsh";\nimport u = require(\'./util\');\n';
  const mainPath = write(dir, "src/main.fsh", mainSrc);
  const nestedSrc = 'import { x } from "../util.fsh";\nexport * from \'../util\';\n';
  const nestedPath = write(dir, "src/sub/nested.fsh", nestedSrc);

  const files: FileRename[] = [{ oldUri: uri(oldPath), newUri: uri(newPath) }];
  const res = willRenameWorkspaceEdit(files, new Map<string, string>(), [dir]);
  assert(res !== "null", "expected edits when renaming util.fsh");

  const mainEdits = editsFor(res, uri(mainPath));
  assert(mainEdits !== undefined, "expected edits for src/main.fsh");
  same(
    applyEdits(mainSrc, mainEdits!),
    'import { x } from "./helpers.fsh";\nexport { x as y } from \'./helpers\';\nexport * from "./helpers.fsh";\nimport u = require(\'./helpers\');\n',
    "rewritten src/main.fsh",
  );

  const nestedEdits = editsFor(res, uri(nestedPath));
  assert(nestedEdits !== undefined, "expected edits for src/sub/nested.fsh");
  same(
    applyEdits(nestedSrc, nestedEdits!),
    'import { x } from "../helpers.fsh";\nexport * from \'../helpers\';\n',
    "rewritten src/sub/nested.fsh",
  );
  removed(dir);
});

test("moving a .fsh file updates both incoming imports and the moved file's own outgoing relative imports at oldUri", () => {
  const dir = scratch("fishc-will-rename-move-");
  write(dir, "src/shared.fsh", "export const k: i64 = 42;\n");
  const movedSrc =
    'import { k } from "./shared.fsh";\nimport { k as k2 } from \'./shared\';\nexport const v = k + k2;\n';
  const oldPath = write(dir, "src/feature.fsh", movedSrc);
  const newPath = join(dir, "src/deep/nested/feature.fsh");
  const callerSrc = 'import { v } from "./feature.fsh";\nexport const out = v;\n';
  const callerPath = write(dir, "src/index.fsh", callerSrc);

  const files: FileRename[] = [{ oldUri: uri(oldPath), newUri: uri(newPath) }];
  const res = willRenameWorkspaceEdit(files, new Map<string, string>(), [dir]);
  assert(res !== "null", "expected edits when moving feature.fsh");

  const callerEdits = editsFor(res, uri(callerPath));
  assert(callerEdits !== undefined, "expected edits for src/index.fsh");
  same(
    applyEdits(callerSrc, callerEdits!),
    'import { v } from "./deep/nested/feature.fsh";\nexport const out = v;\n',
    "incoming import updated",
  );

  // Per LSP workspace/willRenameFiles, edits to the moved file itself target oldUri.
  const movedEdits = editsFor(res, uri(oldPath));
  assert(movedEdits !== undefined, "expected edits targeted at oldUri");
  assert(
    editsFor(res, uri(newPath)) === undefined,
    "edits must not target newUri before the rename",
  );
  same(
    applyEdits(movedSrc, movedEdits!),
    'import { k } from "../../shared.fsh";\nimport { k as k2 } from \'../../shared\';\nexport const v = k + k2;\n',
    "outgoing imports inside moved file updated",
  );
  removed(dir);
});

test("renaming a directory updates imports referencing files inside it and preserves intra-directory imports", () => {
  const dir = scratch("fishc-will-rename-dir-");
  const oldDir = join(dir, "src/oldmod");
  const newDir = join(dir, "src/newmod");
  write(dir, "src/oldmod/index.fsh", 'export { a } from "./a.fsh";\n');
  write(dir, "src/oldmod/a.fsh", "export const a: i64 = 1;\n");
  const appSrc =
    'import { a } from "./oldmod/a.fsh";\nimport { a as b } from "./oldmod";\n';
  const appPath = write(dir, "src/app.fsh", appSrc);

  const files: FileRename[] = [{ oldUri: uri(oldDir), newUri: uri(newDir) }];
  const res = willRenameWorkspaceEdit(files, new Map<string, string>(), [dir]);
  assert(res !== "null", "expected edits when renaming directory");

  const appEdits = editsFor(res, uri(appPath));
  assert(appEdits !== undefined, "expected edits for src/app.fsh");
  same(
    applyEdits(appSrc, appEdits!),
    'import { a } from "./newmod/a.fsh";\nimport { a as b } from "./newmod";\n',
    "imports pointing into renamed directory updated",
  );
  assert(
    editsFor(res, uri(join(dir, "src/oldmod/index.fsh"))) === undefined,
    "sibling import inside renamed directory should remain unchanged",
  );
  removed(dir);
});

test("renaming entry files or workspace member directories updates fish.toml", () => {
  const dir = scratch("fishc-will-rename-toml-");
  const mainOld = write(dir, "src/main.fsh", "function main() {}\n");
  const mainNew = join(dir, "src/app.fsh");
  const libOld = write(dir, "src/lib.fsh", "export const n: i64 = 1;\n");
  const libNew = join(dir, "src/core.fsh");
  const pkgOld = join(dir, "crates/oldpkg");
  const pkgNew = join(dir, "crates/newpkg");
  write(dir, "crates/oldpkg/src/lib.fsh", "export const m: i64 = 2;\n");
  const tomlSrc =
    '[package]\nname = "demo"\nversion = "0.1.0"\nmain = "src/main.fsh"\nlib = "src/lib.fsh"\n\n[workspace]\nmembers = ["crates/oldpkg"]\n';
  const tomlPath = write(dir, "fish.toml", tomlSrc);

  const files: FileRename[] = [
    { oldUri: uri(mainOld), newUri: uri(mainNew) },
    { oldUri: uri(libOld), newUri: uri(libNew) },
    { oldUri: uri(pkgOld), newUri: uri(pkgNew) },
  ];
  const res = willRenameWorkspaceEdit(files, new Map<string, string>(), [dir]);
  assert(res !== "null", "expected fish.toml edits");

  const tomlEdits = editsFor(res, uri(tomlPath));
  assert(tomlEdits !== undefined, "expected edits for fish.toml");
  same(
    applyEdits(tomlSrc, tomlEdits!),
    '[package]\nname = "demo"\nversion = "0.1.0"\nmain = "src/app.fsh"\nlib = "src/core.fsh"\n\n[workspace]\nmembers = ["crates/newpkg"]\n',
    "fish.toml main, lib, and workspace.members updated",
  );
  removed(dir);
});

test("non-matching files, stdlib imports, ignored dirs, and symlinks are untouched and return null", () => {
  const dir = scratch("fishc-will-rename-noop-");
  const oldPath = write(dir, "src/unused.fsh", "export const u: i64 = 0;\n");
  const newPath = join(dir, "src/still_unused.fsh");
  write(
    dir,
    "src/main.fsh",
    'import { readFileSync } from "std:fs";\nimport { join } from "node:path";\n',
  );
  write(dir, "node_modules/pkg/a.fsh", 'import { u } from "../../src/unused.fsh";\n');
  write(dir, "build/gen.fsh", 'import { u } from "../src/unused.fsh";\n');
  write(dir, "target/gen.fsh", 'import { u } from "../src/unused.fsh";\n');
  const outside = scratch("fishc-will-rename-out-");
  const outsideFile = write(outside, "ext.fsh", `import { u } from "${oldPath}";\n`);
  try {
    symlinkSync(outsideFile, join(dir, "src/link.fsh"));
  } catch (_e) {
    // Skip symlink creation if unsupported.
  }

  const files: FileRename[] = [{ oldUri: uri(oldPath), newUri: uri(newPath) }];
  const res = willRenameWorkspaceEdit(files, new Map<string, string>(), [dir]);
  same(res, "null", "no edits needed when nothing in workspace references renamed file");
  removed(dir);
  removed(outside);
});

test("open unsaved buffer edits are rewritten in preference to disk", () => {
  const dir = scratch("fishc-will-rename-open-");
  const oldPath = write(dir, "src/a.fsh", "export const a: i64 = 1;\n");
  const newPath = join(dir, "src/b.fsh");
  const mainPath = write(dir, "src/main.fsh", "function main() {}\n");
  const openSrc = 'import { a } from "./a.fsh";\nfunction main() { print(a); }\n';

  let open = new Map<string, string>();
  open.set(mainPath, openSrc);
  const files: FileRename[] = [{ oldUri: uri(oldPath), newUri: uri(newPath) }];
  const res = willRenameWorkspaceEdit(files, open, [dir]);
  assert(res !== "null", "expected edits for open buffer");
  const mainEdits = editsFor(res, uri(mainPath));
  assert(mainEdits !== undefined, "expected edits for open src/main.fsh");
  same(
    applyEdits(openSrc, mainEdits!),
    'import { a } from "./b.fsh";\nfunction main() { print(a); }\n',
    "open buffer import updated",
  );
  removed(dir);
});
