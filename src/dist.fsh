import { createHash } from "node:crypto";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { basename, join } from "node:path";
import { gzipSync } from "node:zlib";
import type { ZlibError } from "node:zlib";
import type { Manifest } from "./manifest.fsh";
import { tar } from "./tar.fsh";

// `fishc dist`: a package's program built as a release binary for each target its [dist] lists,
// each packed as `<name>-<version>-<triple>.tar.gz` with a `.sha256` beside it.

export type Written = { file: string; sha256: string };

// The archive's name, which is also the directory inside it holding the binary.
export const archiveName = (name: string, version: string, triple: string) =>
  `${name}-${version}-${triple}`;

// The arguments building `triple`'s binary into `out`. A musl target links musl in statically;
// macOS has no static libc, and its binaries link only the system's own libraries.
export function buildArgs(
  triple: string,
  out: string,
  passed: Ref<string[]>,
): string[] {
  let args = ["build", "--release", "--target", triple, "-o", out, ...passed];
  if (triple.endsWith("-musl")) args.push("--static");
  return args;
}

// The sysroot variable for one target, as cargo names its per-target variables: FISH_SYSROOT_ and
// the triple upper-cased with '-' as '_'.
export const sysrootVariable = (triple: string) =>
  `FISH_SYSROOT_${triple.toUpperCase().replace(/-/g, "_")}`;

// The environment a target's build runs in: `env` with FISH_SYSROOT from the target's own variable
// when that is set.
export function buildEnv(
  triple: string,
  env: Ref<{ [name: string]: string }>,
): { [name: string]: string } {
  let out: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(env)) out[k] = v;
  const own = env[sysrootVariable(triple)];
  if (own !== undefined && own !== "") out.FISH_SYSROOT = own;
  return out;
}

// A gzipped tar holding `binary` as `<archive>/<name>`, the same bytes for the same binary.
/** @throws {ZlibError} */
export function archive(
  name: string,
  version: string,
  triple: string,
  binary: Uint8Array,
): Uint8Array {
  const path = `${archiveName(name, version, triple)}/${name}`;
  return new Uint8Array(
    gzipSync(tar([{ path, data: binary, executable: true }]), { level: 9 }),
  );
}

// The line `sha256sum` writes for `file`, so `sha256sum -c` checks it.
export const checksumLine = (sha256: string, file: string) =>
  `${sha256}  ${basename(file)}\n`;

// Builds and packs each target of `manifest` into `out` by running `fishc` in the package's
// directory, `passed` going to every build. Stops at the first build that fails, giving its exit
// code; `done` is told of each archive written.
/** @throws {IoError | ZlibError} */
export function dist(
  fishc: string,
  manifest: Ref<Manifest>,
  targets: Ref<string[]>,
  out: string,
  passed: Ref<string[]>,
  done: (w: Written) => void,
): i64 {
  let env: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(process.env) as [string, string][])
    env[k] = v;
  mkdirSync(out, { recursive: true });
  const staging = mkdtempSync(join(out, ".build-"));
  try {
    for (const triple of targets) {
      const binary = join(staging, `${manifest.name}-${triple}`);
      const run = Bun.spawnSync([fishc, ...buildArgs(triple, binary, passed)], {
        cwd: manifest.dir,
        stdin: "inherit",
        stdout: "inherit",
        stderr: "inherit",
        env: buildEnv(triple, env),
      });
      if (run.exitCode !== 0) return run.exitCode ?? 1;
      const bytes = archive(
        manifest.name,
        manifest.version,
        triple,
        new Uint8Array(readFileSync(binary)),
      );
      const file = join(
        out,
        `${archiveName(manifest.name, manifest.version, triple)}.tar.gz`,
      );
      writeFileSync(file, bytes.slice());
      const sha256 = createHash("sha256").update(bytes.slice()).digest("hex");
      writeFileSync(`${file}.sha256`, checksumLine(sha256, file));
      done({ file, sha256 });
    }
  } finally {
    rmSync(staging, { recursive: true, force: true });
  }
  return 0;
}
