import { resolve } from "std:path";
import { CompileError } from "./diag.fsh";
import { findManifest, type LicensePolicy } from "./manifest.fsh";
import { gatherDependencies, type GatheredPackage } from "./sbom.fsh";
import { loadManifest } from "./workspace.fsh";

// `fishc licenses`: lists each dependency's license across Fish packages, npm packages and Rust
// crates, and checks them against `[licenses] allow` in fish.toml.

export type LicenseStatus = "ok" | "denied" | "unknown";

export type LicenseEntry = {
  kind: "fish" | "npm" | "crate";
  name: string;
  version: string;
  license: string;
  status: LicenseStatus;
};

export type LicenseReport = {
  ok: boolean;
  allow?: string[];
  allowPackages?: string[];
  dependencies: LicenseEntry[];
};

export type SpdxEval = {
  ok: boolean;
  allowed: boolean;
  error?: string;
};

const LICENSE_ID = /^[A-Za-z0-9][A-Za-z0-9.-]*\+?$/;
const EXCEPTION_ID = /^[A-Za-z0-9][A-Za-z0-9.-]*$/;
const MAX_SPDX_LENGTH: usize = 4096;
const MAX_SPDX_DEPTH: usize = 64;

class SpdxParser {
  tokens: string[];
  pos: usize = 0;
  depth: usize = 0;
  allow: Set<string>;
  error: string | undefined = undefined;

  constructor(tokens: string[], allow: Set<string>) {
    this.tokens = tokens;
    this.allow = allow;
  }

  peek(this: Ref<this>): string | undefined {
    return this.pos < this.tokens.length ? this.tokens[this.pos] : undefined;
  }

  next(this: Mut<this>): string | undefined {
    if (this.pos >= this.tokens.length) return undefined;
    const t = this.tokens[this.pos]!;
    this.pos++;
    return t;
  }

  fail(this: Mut<this>, msg: string): boolean {
    if (this.error === undefined) this.error = msg;
    return false;
  }

  parseOr(this: Mut<this>): boolean {
    let left = this.parseAnd();
    while (this.peek() === "OR") {
      this.next();
      const right = this.parseAnd();
      left = left || right;
    }
    return left;
  }

  parseAnd(this: Mut<this>): boolean {
    let left = this.parsePrimary();
    while (this.peek() === "AND") {
      this.next();
      const right = this.parsePrimary();
      left = left && right;
    }
    return left;
  }

  parsePrimary(this: Mut<this>): boolean {
    const t = this.peek();
    if (t === undefined)
      return this.fail("unexpected end of SPDX license expression");
    if (t === "(") {
      if (this.depth >= MAX_SPDX_DEPTH)
        return this.fail("SPDX license expression nesting depth exceeded");
      this.next();
      this.depth++;
      const inner = this.parseOr();
      this.depth--;
      if (this.peek() !== ")")
        return this.fail("missing ')' in SPDX license expression");
      this.next();
      if (this.peek() === "WITH")
        return this.fail("'WITH' may only follow a single license identifier");
      return inner;
    }
    if (t === ")" || t === "AND" || t === "OR" || t === "WITH")
      return this.fail(`unexpected token '${t}' in SPDX license expression`);
    if (!LICENSE_ID.test(t!))
      return this.fail(`invalid SPDX license identifier '${t!}'`);
    this.next();
    if (this.peek() === "WITH") {
      this.next();
      const exc = this.next();
      if (
        exc === undefined ||
        exc === "(" ||
        exc === ")" ||
        exc === "AND" ||
        exc === "OR" ||
        exc === "WITH" ||
        !EXCEPTION_ID.test(exc!)
      )
        return this.fail("expected SPDX exception identifier after 'WITH'");
      return this.allow.has(`${t!} WITH ${exc!}`);
    }
    return this.allow.has(t!);
  }
}

// Normalizes an allowed SPDX entry so whitespace around WITH is a single space.
function normalizeAllowEntry(entry: string): string {
  const parts = entry.trim().split(/\s+/);
  return parts.join(" ");
}

// Evaluates an SPDX license expression (`OR`, `AND`, `WITH`, parentheses) against `allow`.
// `UNKNOWN`, empty strings, and malformed expressions return `{ ok: false, error }`.
export function evaluateSpdx(expr: string, allow: Ref<string[]>): SpdxEval {
  if (expr.length > MAX_SPDX_LENGTH)
    return {
      ok: false,
      allowed: false,
      error: "SPDX license expression exceeds maximum length",
    };
  const trimmed = expr.trim();
  if (trimmed === "" || trimmed === "UNKNOWN")
    return { ok: false, allowed: false, error: "missing or unknown license" };
  const tokens = trimmed.match(/\(|\)|[^\s()]+/g);
  if (tokens === null || tokens.length === 0)
    return {
      ok: false,
      allowed: false,
      error: "empty SPDX license expression",
    };
  let allowSet = new Set<string>();
  for (const a of allow) allowSet.add(normalizeAllowEntry(a));
  let parser = new SpdxParser(tokens, allowSet);
  const allowed = parser.parseOr();
  if (parser.error !== undefined)
    return { ok: false, allowed: false, error: parser.error! };
  if (parser.pos < parser.tokens.length)
    return {
      ok: false,
      allowed: false,
      error: `unexpected token '${parser.tokens[parser.pos]!}' in SPDX license expression`,
    };
  return { ok: true, allowed };
}

// Evaluates gathered dependencies against a `[licenses]` policy.
export function evaluateLicenses(
  packages: Ref<GatheredPackage[]>,
  policy: Ref<LicensePolicy | undefined>,
  strictCheck = false,
): LicenseReport {
  const hasAllow = policy !== undefined && policy!.allow !== undefined;
  const allowList: string[] =
    hasAllow ? policy!.allow!.clone() : [];
  const allowPackages: string[] =
    policy !== undefined && policy!.allowPackages !== undefined
      ? policy!.allowPackages!.clone()
      : [];
  let entries: LicenseEntry[] = [];
  for (const p of packages) {
    const raw = p.license !== undefined ? p.license!.trim() : "";
    const pkgAllowed = allowPackages.includes(p.name);
    if (raw === "" || raw === "UNKNOWN") {
      const status: LicenseStatus = pkgAllowed ? "ok" : "unknown";
      entries.push({
        kind: p.kind,
        name: p.name,
        version: p.version,
        license: "UNKNOWN",
        status,
      });
      continue;
    }
    const evalRes = evaluateSpdx(raw, allowList);
    if (!evalRes.ok) {
      const status: LicenseStatus = pkgAllowed ? "ok" : "unknown";
      entries.push({
        kind: p.kind,
        name: p.name,
        version: p.version,
        license: "UNKNOWN",
        status,
      });
      continue;
    }
    const status: LicenseStatus =
      !hasAllow || evalRes.allowed || pkgAllowed ? "ok" : "denied";
    entries.push({
      kind: p.kind,
      name: p.name,
      version: p.version,
      license: raw,
      status,
    });
  }
  const ok =
    hasAllow || strictCheck
      ? entries.every((e) => e.status === "ok")
      : true;
  let report: LicenseReport = { ok, dependencies: entries };
  if (hasAllow) report.allow = allowList;
  if (allowPackages.length > 0) report.allowPackages = allowPackages;
  return report;
}

// Gathers all dependencies of `dir` and checks them against `[licenses]` in its fish.toml.
/** @throws {CompileError | Error | IoError} */
export function licensesReport(
  dir: string,
  strictCheck = false,
): LicenseReport {
  const absDir = resolve(dir);
  const manifestFile = findManifest(absDir);
  let policy: LicensePolicy | undefined = undefined;
  if (manifestFile !== undefined) {
    const manifest = loadManifest(manifestFile!);
    if (manifest.licenses !== undefined) policy = manifest.licenses!.clone();
  }
  const gathered = gatherDependencies(absDir);
  return evaluateLicenses(gathered, policy, strictCheck);
}

// Formats a license report as aligned human-readable lines.
export function formatLicensesText(report: Ref<LicenseReport>): string[] {
  if (report.dependencies.length === 0) return ["no dependencies"];
  let kindWidth: usize = 0;
  let nameWidth: usize = 0;
  let licWidth: usize = 0;
  for (const d of report.dependencies) {
    const label = d.version !== "" ? `${d.name}@${d.version}` : d.name;
    if (d.kind.length > kindWidth) kindWidth = d.kind.length;
    if (label.length > nameWidth) nameWidth = label.length;
    if (d.license.length > licWidth) licWidth = d.license.length;
  }
  let lines: string[] = [];
  let violations: usize = 0;
  for (const d of report.dependencies) {
    const label = d.version !== "" ? `${d.name}@${d.version}` : d.name;
    if (d.status !== "ok") violations++;
    lines.push(
      `${d.kind.padEnd(kindWidth)}  ${label.padEnd(nameWidth)}  ${d.license.padEnd(licWidth)}  ${d.status}`,
    );
  }
  if (!report.ok && violations > 0) {
    lines.push(
      `${violations} license policy ${violations === 1 ? "violation" : "violations"}`,
    );
  }
  return lines;
}

export function formatLicensesJson(report: Ref<LicenseReport>): string {
  return JSON.stringify(report);
}
