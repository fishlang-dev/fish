import { createHash } from "std:crypto";
import { readFileSync } from "std:fs";
import { basename } from "std:path";
import type { NpmPart } from "./bundle.fsh";
import { VERSION } from "./commands.fsh";
import { CompileError } from "./diag.fsh";
import { checksumOf, resolvePackages, sourceOf } from "./dependencies.fsh";
import type { Locking } from "./program.fsh";
import { workspaceOf } from "./workspace.fsh";

// `fishc build --sbom`: a program's packages as a CycloneDX 1.6 bill of materials.

// One package of a program, or the lone file a program without a package is. `source` is where
// fish.lock says it came from, and `sha256` its content hash: for a fetched package the one
// fish.lock records, for a local one the same over its files less its build output.
// An npm package the build's bundle kept carries its package URL as `purl`.
export type Part = {
  ref: string;
  name: string;
  version: string | undefined;
  sha256: string;
  source: string | undefined;
  dependsOn: string[];
  purl?: string;
};

// The bill of materials of the program whose entry is `entry`, as compact JSON, built after the
// program was, so its packages are fetched and locked. `epoch` is SOURCE_DATE_EPOCH: the time the
// bill is stamped with, which is left out without it, so the same inputs give the same bill. `npm`
// is the npm packages the build's bundle kept, listed as the bundle holds them rather than as any
// package.json declares them.
/** @throws {CompileError | Error | IoError} */
export function sbomOf(
  entry: string,
  epoch: string | undefined,
  npm: Ref<NpmPart[]>,
): string {
  const locking: Locking = { locked: true, offline: true };
  const packages = resolvePackages(entry, locking, false);
  let parts: Part[] = [];
  if (packages === undefined) {
    const name = basename(entry, ".fsh");
    parts.push({
      ref: name,
      name,
      version: undefined,
      sha256: createHash("sha256").update(readFileSync(entry)).digest("hex"),
      source: undefined,
      dependsOn: [],
    });
    withNpm(parts, npm);
    return cycloneDx(parts, timestampOf(epoch));
  }
  const root = packages[0]!.dir;
  const lockDir = workspaceOf(root)?.dir ?? root;
  let refs = new Map<string, string>();
  for (const p of packages)
    refs.set(p.dir, `${p.manifest.name}@${p.manifest.version}`);
  for (const p of packages) {
    const fetched = p.git !== undefined || p.registry !== undefined;
    let dependsOn: string[] = [];
    for (const dir of p.deps.values()) dependsOn.push(refs.get(dir)!);
    dependsOn.sort();
    parts.push({
      ref: refs.get(p.dir)!,
      name: p.manifest.name,
      version: p.manifest.version,
      sha256: checksumOf(p.dir, !fetched),
      source: sourceOf(p, lockDir),
      dependsOn,
    });
  }
  withNpm(parts, npm);
  return cycloneDx(parts, timestampOf(epoch));
}

// The package URL of an npm package, its scope's `@` escaped as the purl spec has it.
export function npmPurl(name: string, version: string): string {
  return `pkg:npm/${name.replace(/^@/, "%40")}@${version}`;
}

// The kept npm packages added as libraries, those the program imports itself as the application's
// dependencies.
export function withNpm(parts: Mut<Part[]>, npm: Ref<NpmPart[]>): void {
  for (const p of npm) {
    const ref = npmPurl(p.name, p.version);
    if (p.direct) {
      parts[0]!.dependsOn.push(ref);
      parts[0]!.dependsOn.sort();
    }
    const dependsOn = p.dependsOn.map((d) => {
      const at = d.lastIndexOf("@");
      return npmPurl(d.slice(0, at), d.slice(at + 1));
    });
    parts.push({
      ref,
      name: p.name,
      version: p.version,
      sha256: p.sha256,
      source: "npm",
      dependsOn,
      purl: ref,
    });
  }
}

// SOURCE_DATE_EPOCH, seconds since 1970, as an ISO 8601 time, or nothing when it isn't set.
/** @throws {Error} */
export function timestampOf(epoch: string | undefined): string | undefined {
  if (epoch === undefined || epoch === "") return undefined;
  if (!/^[0-9]{1,12}$/.test(epoch))
    throw new Error(
      `fishc build: SOURCE_DATE_EPOCH is a count of seconds since 1970, not '${epoch}'`,
    );
  return new Date(parseInt(epoch)! * 1000).toISOString();
}

// The bill as CycloneDX 1.6 JSON: the first part is the application, the rest its libraries.
export function cycloneDx(
  parts: Ref<Part[]>,
  timestamp: string | undefined,
): string {
  const stamp = timestamp !== undefined ? `"timestamp":"${timestamp}",` : "";
  const tool = `{"type":"application","name":"fishc","version":"${VERSION}"}`;
  let libraries: string[] = [];
  for (let i: usize = 1; i < parts.length; i++)
    libraries.push(component(parts[i]!, "library"));
  const dependencies = parts.map(
    (p) =>
      `{"ref":${JSON.stringify(p.ref)},"dependsOn":[${p.dependsOn.map((d) => JSON.stringify(d)).join(",")}]}`,
  );
  return `{"bomFormat":"CycloneDX","specVersion":"1.6","version":1,"metadata":{${stamp}"tools":{"components":[${tool}]},"component":${component(parts[0]!, "application")}},"components":[${libraries.join(",")}],"dependencies":[${dependencies.join(",")}]}`;
}

function component(p: Ref<Part>, type: string): string {
  let fields = [
    `"type":"${type}"`,
    `"bom-ref":${JSON.stringify(p.ref)}`,
    `"name":${JSON.stringify(p.name)}`,
  ];
  if (p.version !== undefined)
    fields.push(`"version":${JSON.stringify(p.version!)}`);
  if (p.purl !== undefined) fields.push(`"purl":${JSON.stringify(p.purl!)}`);
  fields.push(`"hashes":[{"alg":"SHA-256","content":"${p.sha256}"}]`);
  if (p.source !== undefined)
    fields.push(
      `"properties":[{"name":"fish:source","value":${JSON.stringify(p.source!)}}]`,
    );
  return `{${fields.join(",")}}`;
}
