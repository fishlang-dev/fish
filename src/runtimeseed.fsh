import { createHash, randomUUID } from "std:crypto";
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { basename, dirname, join } from "std:path";

// Relative path from a release prefix to its prebuilt C runtime objects, beside `bin/fishc`.
export const BUNDLED_RUNTIME_REL = join("lib", "fish", "runtime");

// Where prebuilt C runtime objects live beside `execPath`, as unpacked from a release tarball
// (`<prefix>/bin/fishc` -> `<prefix>/lib/fish/runtime`).
export function bundledRuntimeDir(execPath: string = process.execPath): string {
  return join(dirname(execPath), "..", BUNDLED_RUNTIME_REL);
}

// Copies a prebuilt runtime object matching `basename(out)` from `bundledDir` into `out`
// atomically via a temporary file and rename. When a `<name>.sha256` sidecar exists beside the
// bundled object, the copied bytes must match its digest or seeding is declined so the caller
// falls back to compiling with clang. Returns true when `out` was seeded, false on miss or error.
export function seedFromBundled(
  out: string,
  bundledDir: string = bundledRuntimeDir(),
): boolean {
  const name = basename(out);
  if (name === "" || !name.endsWith(".o")) return false;
  const from = join(bundledDir, name);
  if (!existsSync(from)) return false;
  let temp = "";
  try {
    const st = statSync(from);
    if (!st.isFile() || st.size === 0) return false;
    mkdirSync(dirname(out), { recursive: true });
    temp = `${out}.${randomUUID()}`;
    copyFileSync(from, temp);
    const shaPath = `${from}.sha256`;
    if (existsSync(shaPath)) {
      const want = readFileSync(shaPath, "utf8").trim().split(/\s+/)[0]!;
      const got = createHash("sha256").update(readFileSync(temp)).digest("hex");
      if (want === "" || got !== want) {
        rmSync(temp, { force: true });
        return false;
      }
    }
    renameSync(temp, out);
    return true;
  } catch (_e) {
    if (temp !== "") {
      try {
        rmSync(temp, { force: true });
      } catch (_ignore) {}
    }
    return false;
  }
}

// Writes a compiled runtime object from `srcPath` into `destDir` alongside its `<name>.sha256`
// sidecar so release tarballs ship verifiable prebuilt objects. Returns the destination object path.
/** @throws {IoError} */
export function writeBundledObject(srcPath: string, destDir: string): string {
  const name = basename(srcPath);
  mkdirSync(destDir, { recursive: true });
  const dest = join(destDir, name);
  const digest = createHash("sha256")
    .update(readFileSync(srcPath))
    .digest("hex");
  const tempObj = `${dest}.${randomUUID()}`;
  const tempSha = `${dest}.sha256.${randomUUID()}`;
  try {
    copyFileSync(srcPath, tempObj);
    writeFileSync(tempSha, `${digest}  ${name}\n`);
    renameSync(tempObj, dest);
    renameSync(tempSha, `${dest}.sha256`);
  } catch (e) {
    rmSync(tempObj, { force: true });
    rmSync(tempSha, { force: true });
    throw e;
  }
  return dest;
}
