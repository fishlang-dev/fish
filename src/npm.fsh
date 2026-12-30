// `fishc build --npm`: a Fish file's exports packed as a ready-to-publish npm package with a
// prebuilt Node-API addon for the host platform, TypeScript declarations, CommonJS and ESM
// loaders, and optional per-platform sub-package scaffolds for CI release matrices.
import { copyFileSync, mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";

export type NpmPlatform = {
  os: string;
  cpu: string;
  triple: string;
};

// Standard Node-API prebuild matrix: macOS, Linux, and Windows on arm64 and x64.
export const NPM_PLATFORMS: NpmPlatform[] = [
  { os: "darwin", cpu: "arm64", triple: "aarch64-apple-darwin" },
  { os: "darwin", cpu: "x64", triple: "x86_64-apple-darwin" },
  { os: "linux", cpu: "x64", triple: "x86_64-unknown-linux-gnu" },
  { os: "linux", cpu: "arm64", triple: "aarch64-unknown-linux-gnu" },
  { os: "win32", cpu: "x64", triple: "x86_64-w64-windows-gnu" },
  { os: "win32", cpu: "arm64", triple: "aarch64-w64-windows-gnu" },
];

export type NpmPackageMeta = {
  name: string;
  version: string;
  description?: string;
  license?: string;
  repository?: string;
  platform: string;
  arch: string;
  platformPkg: boolean;
};

export type NpmPackageResult = {
  outDir: string;
  addonPath: string;
  dtsPath: string;
  packageJsonPath: string;
  cjsPath: string;
  esmPath: string;
  platformDirs: string[];
};

// Whether `name` is a valid unscoped (`foo`) or scoped (`@scope/foo`) npm package name.
export function validNpmName(name: string): boolean {
  if (name.length === 0 || name.length > 214 || name.includes(".."))
    return false;
  return /^(?:@[a-z0-9][a-z0-9._-]*\/)?[a-z0-9][a-z0-9._-]*$/.test(name);
}

// The unscoped file stem for the native `.node` binary: `@scope/foo` -> `foo`.
export function binaryNameOf(pkgName: string): string {
  const slash = pkgName.indexOf("/");
  return slash >= 0 ? pkgName.slice(slash + 1) : pkgName;
}

// The optional per-platform npm package name: `@scope/foo` -> `@scope/foo-darwin-arm64`.
export function platformPkgName(
  pkgName: string,
  os: string,
  cpu: string,
): string {
  return `${pkgName}-${os}-${cpu}`;
}

// The directory name under `platforms/` for one target: `@scope/foo` -> `foo-darwin-arm64`.
export function platformDirName(
  pkgName: string,
  os: string,
  cpu: string,
): string {
  return `${binaryNameOf(pkgName)}-${os}-${cpu}`;
}

// The relative path to the prebuilt `.node` addon inside the root npm package.
export function prebuildRelPath(
  pkgName: string,
  os: string,
  cpu: string,
): string {
  return `prebuilds/${os}-${cpu}/${binaryNameOf(pkgName)}.node`;
}

// Exported function names declared in an addon's `.d.ts`.
export function exportNamesFromDts(dts: string): string[] {
  let names: string[] = [];
  for (const line of dts.split("\n")) {
    const trimmed = line.trim();
    const prefix = "export declare function ";
    if (!trimmed.startsWith(prefix)) continue;
    const rest = trimmed.slice(prefix.length as i64);
    const open = rest.indexOf("(");
    if (open <= 0) continue;
    const name = rest.slice(0, open).trim();
    if (/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name)) names.push(name);
  }
  return names;
}

// Root `package.json` with CommonJS/ESM exports, TypeScript declarations, and optional platform packages.
export function rootPackageJson(
  meta: Ref<NpmPackageMeta>,
  platforms: Ref<NpmPlatform[]>,
): string {
  let lines: string[] = [
    "{",
    `  "name": ${JSON.stringify(meta.name)},`,
    `  "version": ${JSON.stringify(meta.version)},`,
  ];
  if (meta.description !== undefined && meta.description! !== "")
    lines.push(`  "description": ${JSON.stringify(meta.description!)},`);
  if (meta.license !== undefined && meta.license! !== "")
    lines.push(`  "license": ${JSON.stringify(meta.license!)},`);
  if (meta.repository !== undefined && meta.repository! !== "")
    lines.push(`  "repository": ${JSON.stringify(meta.repository!)},`);
  lines.push(`  "main": "./index.js",`);
  lines.push(`  "module": "./index.mjs",`);
  lines.push(`  "types": "./index.d.ts",`);
  lines.push(`  "exports": {`);
  lines.push(`    ".": {`);
  lines.push(`      "types": "./index.d.ts",`);
  lines.push(`      "import": "./index.mjs",`);
  lines.push(`      "require": "./index.js"`);
  lines.push(`    }`);
  lines.push(`  },`);
  lines.push(`  "files": [`);
  lines.push(`    "index.js",`);
  lines.push(`    "index.mjs",`);
  lines.push(`    "index.d.ts",`);
  lines.push(`    "prebuilds"`);
  lines.push(`  ],`);
  lines.push(`  "optionalDependencies": {`);
  for (let i: usize = 0; i < platforms.length; i++) {
    const p: Ref<NpmPlatform> = platforms[i]!;
    const comma = i + 1 < platforms.length ? "," : "";
    lines.push(
      `    ${JSON.stringify(platformPkgName(meta.name, p.os, p.cpu))}: ${JSON.stringify(meta.version)}${comma}`,
    );
  }
  lines.push(`  }`);
  lines.push(`}`);
  return `${lines.join("\n")}\n`;
}

// Per-platform optional package `package.json` with `os` and `cpu` constraints.
export function platformPackageJson(
  meta: Ref<NpmPackageMeta>,
  target: Ref<NpmPlatform>,
): string {
  const pkg = platformPkgName(meta.name, target.os, target.cpu);
  const bin = `${binaryNameOf(meta.name)}.node`;
  const desc = `Prebuilt native addon for ${meta.name} (${target.os}-${target.cpu})`;
  let lines: string[] = [
    "{",
    `  "name": ${JSON.stringify(pkg)},`,
    `  "version": ${JSON.stringify(meta.version)},`,
    `  "description": ${JSON.stringify(desc)},`,
  ];
  if (meta.license !== undefined && meta.license! !== "")
    lines.push(`  "license": ${JSON.stringify(meta.license!)},`);
  if (meta.repository !== undefined && meta.repository! !== "")
    lines.push(`  "repository": ${JSON.stringify(meta.repository!)},`);
  lines.push(`  "os": [${JSON.stringify(target.os)}],`);
  lines.push(`  "cpu": [${JSON.stringify(target.cpu)}],`);
  lines.push(`  "main": ${JSON.stringify(`./${bin}`)},`);
  lines.push(`  "files": [`);
  lines.push(`    ${JSON.stringify(bin)}`);
  lines.push(`  ]`);
  lines.push(`}`);
  return `${lines.join("\n")}\n`;
}

// Release matrix manifest under `platforms/manifest.json` for CI publishing workflows.
export function platformMatrixManifest(
  meta: Ref<NpmPackageMeta>,
  platforms: Ref<NpmPlatform[]>,
): string {
  const bin = `${binaryNameOf(meta.name)}.node`;
  let lines: string[] = [
    "{",
    `  "package": ${JSON.stringify(meta.name)},`,
    `  "version": ${JSON.stringify(meta.version)},`,
    `  "targets": [`,
  ];
  for (let i: usize = 0; i < platforms.length; i++) {
    const p: Ref<NpmPlatform> = platforms[i]!;
    const comma = i + 1 < platforms.length ? "," : "";
    lines.push(
      `    { "name": ${JSON.stringify(platformPkgName(meta.name, p.os, p.cpu))}, "dir": ${JSON.stringify(platformDirName(meta.name, p.os, p.cpu))}, "os": ${JSON.stringify(p.os)}, "cpu": ${JSON.stringify(p.cpu)}, "triple": ${JSON.stringify(p.triple)}, "binary": ${JSON.stringify(bin)} }${comma}`,
    );
  }
  lines.push(`  ]`);
  lines.push(`}`);
  return `${lines.join("\n")}\n`;
}

// CommonJS loader (`index.js`): resolves the local `prebuilds/<platform>-<arch>/<bin>.node`
// first, then falls back to the optional platform package `<pkg>-<platform>-<arch>`.
export function cjsLoader(
  pkgName: string,
  platforms: Ref<NpmPlatform[]>,
): string {
  const bin = `${binaryNameOf(pkgName)}.node`;
  const supported = platforms
    .map((p) => JSON.stringify(`${p.os}-${p.cpu}`))
    .join(", ");
  return `"use strict";

const { existsSync } = require("node:fs");
const { join } = require("node:path");

const PKG_NAME = ${JSON.stringify(pkgName)};
const BINARY_NAME = ${JSON.stringify(bin)};
const SUPPORTED = [${supported}];

function loadAddon(platform, arch) {
  const key = \`\${platform}-\${arch}\`;
  const localPath = join(__dirname, "prebuilds", key, BINARY_NAME);
  if (existsSync(localPath)) {
    return require(localPath);
  }
  const optionalPkg = \`\${PKG_NAME}-\${key}\`;
  try {
    return require(optionalPkg);
  } catch (err) {
    if (!SUPPORTED.includes(key)) {
      throw new Error(
        \`Unsupported platform "\${key}" for \${PKG_NAME}. Supported platforms: \${SUPPORTED.join(", ")}.\`
      );
    }
    const detail = err && err.message ? err.message : String(err);
    throw new Error(
      \`Failed to load native addon for \${PKG_NAME} on "\${key}". Checked local prebuild "\${localPath}" and optional package "\${optionalPkg}": \${detail}\`
    );
  }
}

module.exports = loadAddon(process.platform, process.arch);
`;
}

// ESM loader (`index.mjs`): loads `./index.js` via `createRequire` and re-exports every function.
export function esmLoader(exportNames: Ref<string[]>): string {
  let lines: string[] = [
    `import { createRequire as __fishCreateRequire } from "node:module";`,
    "",
    `const __fishRequire = __fishCreateRequire(import.meta.url);`,
    `const __fishAddon = __fishRequire("./index.js");`,
    "",
  ];
  for (const name of exportNames) {
    lines.push(`export const ${name} = __fishAddon.${name};`);
  }
  lines.push(`export default __fishAddon;`);
  return `${lines.join("\n")}\n`;
}

// Writes the complete npm package layout into `outDir`. When `addonSourcePath` is given and
// differs from the destination prebuild path, the built `.node` addon is copied into place.
/** @throws {Error | IoError} */
export function writeNpmPackage(
  outDir: string,
  meta: Ref<NpmPackageMeta>,
  dts: string,
  platforms: Ref<NpmPlatform[]>,
  addonSourcePath?: string,
): NpmPackageResult {
  if (!validNpmName(meta.name))
    throw new Error(`invalid npm package name '${meta.name}'`);
  if (meta.version.trim() === "")
    throw new Error("npm package version must not be empty");
  mkdirSync(outDir, { recursive: true });
  const addonPath = join(
    outDir,
    prebuildRelPath(meta.name, meta.platform, meta.arch),
  );
  mkdirSync(dirname(addonPath), { recursive: true });
  if (addonSourcePath !== undefined && addonSourcePath! !== addonPath)
    copyFileSync(addonSourcePath!, addonPath);

  const packageJsonPath = join(outDir, "package.json");
  const cjsPath = join(outDir, "index.js");
  const esmPath = join(outDir, "index.mjs");
  const dtsPath = join(outDir, "index.d.ts");

  writeFileSync(packageJsonPath, rootPackageJson(meta, platforms));
  writeFileSync(cjsPath, cjsLoader(meta.name, platforms));
  const exports = exportNamesFromDts(dts);
  writeFileSync(esmPath, esmLoader(exports));
  writeFileSync(dtsPath, dts);

  let platformDirs: string[] = [];
  if (meta.platformPkg) {
    const platformsRoot = join(outDir, "platforms");
    mkdirSync(platformsRoot, { recursive: true });
    writeFileSync(
      join(platformsRoot, "manifest.json"),
      platformMatrixManifest(meta, platforms),
    );
    const bin = `${binaryNameOf(meta.name)}.node`;
    for (const target of platforms) {
      const pdir = join(
        platformsRoot,
        platformDirName(meta.name, target.os, target.cpu),
      );
      mkdirSync(pdir, { recursive: true });
      writeFileSync(
        join(pdir, "package.json"),
        platformPackageJson(meta, target),
      );
      if (target.os === meta.platform && target.cpu === meta.arch)
        copyFileSync(addonPath, join(pdir, bin));
      platformDirs.push(pdir);
    }
  }

  return {
    outDir,
    addonPath,
    dtsPath,
    packageJsonPath,
    cjsPath,
    esmPath,
    platformDirs,
  };
}
