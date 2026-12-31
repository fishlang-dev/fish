// Signed SLSA v1 provenance statements in DSSE envelopes for `fishc build --attest`,
// `fishc publish`, and `fishc audit --provenance`.
import {
  createPublicKey,
  hash,
  sign,
  verify,
  type JsonWebKey,
  KeyError,
  KeyObject,
} from "std:crypto";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { basename, dirname, join, relative, resolve } from "std:path";
import type { NpmPart } from "./bundle.fsh";
import { capabilityReport, type Reached } from "./capabilities.fsh";
import { VERSION } from "./commands.fsh";
import { LOCKFILE } from "./dependencies.fsh";
import { CompileError } from "./diag.fsh";
import { git } from "./git.fsh";
import { findManifest } from "./manifest.fsh";
import type { Loaded } from "./modules.fsh";
import type { Packed } from "./publish.fsh";
import { cycloneDx, sbomOf, type Part } from "./sbom.fsh";
import { auditLoaded } from "./unsafeaudit.fsh";
import { workspaceOf } from "./workspace.fsh";

export const STATEMENT_TYPE = "https://in-toto.io/Statement/v1";
export const SLSA_PREDICATE_TYPE = "https://slsa.dev/provenance/v1";
export const DSSE_PAYLOAD_TYPE = "application/vnd.in-toto+json";

// ASN.1 SubjectPublicKeyInfo DER prefix for a 32-byte raw Ed25519 public key (RFC 8410).
const ED25519_SPKI_PREFIX: u8[] = [
  0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00,
];

export type ProvenanceSubject = {
  name: string;
  digest: { sha256: string };
};

export type ProvenanceSourceCommit = {
  commit: string;
  dirty: boolean;
};

export type ProvenanceLock = {
  present: boolean;
  path?: string;
  sha256?: string;
};

export type ProvenanceSbom = {
  bomFormat: string;
  specVersion: string;
  sha256: string;
  components: i64;
};

export type ProvenancePackageCapabilities = {
  name: string;
  version: string;
  capabilities: string[];
};

export type ProvenanceUnsafeSite = {
  file: string;
  line: i64;
  col: i64;
  what: string;
};

export type ProvenanceUnsafe = {
  count: i64;
  sites: ProvenanceUnsafeSite[];
};

export type ProvenancePredicate = {
  sourceCommit: ProvenanceSourceCommit;
  fishcVersion: string;
  lock: ProvenanceLock;
  sbom: ProvenanceSbom;
  capabilities: ProvenancePackageCapabilities[];
  unsafeBlocks: ProvenanceUnsafe;
};

export type ProvenanceStatement = {
  _type: string;
  predicateType: string;
  subject: ProvenanceSubject[];
  predicate: ProvenancePredicate;
};

export type DsseSignature = {
  keyid: string;
  sig: string;
};

export type DsseEnvelope = {
  payloadType: string;
  payload: string;
  signatures: DsseSignature[];
};

export type ProvenanceVerification = {
  ok: boolean;
  errors: string[];
  statement?: ProvenanceStatement;
  artifactSha256?: string;
  verifiedKeyId?: string;
};

function wrapEd25519PublicPem(rawPub: Ref<u8[]>): string {
  let der: u8[] = [...ED25519_SPKI_PREFIX];
  for (const b of rawPub) der.push(b);
  return `-----BEGIN PUBLIC KEY-----\n${der.toBase64()}\n-----END PUBLIC KEY-----\n`;
}

// Decodes a 32-byte raw Ed25519 key from 64 hex chars or base64/base64url, or null.
function decodeRaw32(text: string): u8[] | null {
  if (/^[0-9a-fA-F]{64}$/.test(text)) {
    try {
      const b = u8.fromHex(text);
      return b.length === 32 ? b : null;
    } catch (_e) {
      return null;
    }
  }
  if (/^[A-Za-z0-9+/_-]{43,44}={0,2}$/.test(text)) {
    try {
      const url = text.includes("-") || text.includes("_");
      const b = url
        ? u8.fromBase64(text, { alphabet: "base64url" })
        : u8.fromBase64(text);
      return b.length === 32 ? b : null;
    } catch (_e) {
      return null;
    }
  }
  return null;
}

// Parses an Ed25519 verification key from PEM (public or private), JWK JSON, or raw 32-byte
// hex/base64 public key bytes.
export function parseVerifyKey(raw: string): KeyObject throws Error {
  const text = raw.trim();
  if (text === "")
    throw new Error(
      "provenance verification key is empty; expected an Ed25519 public key",
    );
  let key: KeyObject;
  try {
    if (text.startsWith("-----BEGIN")) {
      key = createPublicKey(text);
    } else if (text.startsWith("{")) {
      const jwk = JSON.parse<JsonWebKey>(text);
      key = createPublicKey({ key: jwk, format: "jwk" });
    } else {
      const rawPub = decodeRaw32(text);
      if (rawPub === null)
        throw new KeyError(
          "expected a PEM public/private key, an Ed25519 JWK, or a 32-byte hex/base64 public key",
        );
      key = createPublicKey(wrapEd25519PublicPem(rawPub));
    }
  } catch (e) {
    throw new Error(
      `invalid provenance verification key: ${(e as { message: string }).message}`,
    );
  }
  if (key.asymmetricKeyType !== "ed25519")
    throw new Error(
      `provenance verification requires an Ed25519 key, not '${key.asymmetricKeyType}'`,
    );
  return key;
}

// Loads an Ed25519 verification key from `keyPath`.
export function loadVerifyKey(keyPath: string): KeyObject throws Error {
  let raw: string;
  try {
    raw = readFileSync(keyPath, "utf8");
  } catch (e) {
    throw new Error(
      `couldn't read verification key '${keyPath}': ${(e as { message: string }).message}`,
    );
  }
  return parseVerifyKey(raw);
}

// Canonical 16-hex-char fingerprint of an Ed25519 key's public PEM, matching for both the
// private key and its corresponding public key.
export function keyIdOf(key: Ref<KeyObject>): string {
  let pem = key.export({ format: "pem" });
  if (key.type === "private") {
    try {
      pem = createPublicKey(pem).export({ format: "pem" });
    } catch (_e) {
      // Fall back to the key PEM itself if derivation unexpectedly fails.
    }
  }
  return hash("sha256", new TextEncoder().encode(pem), "hex").slice(0, 16);
}

// DSSE v1 Pre-Authentication Encoding:
// PAE(type, body) = "DSSEv1 " + len(type) + " " + type + " " + len(body) + " " + body
export function dssePae(payloadType: string, payloadBytes: Ref<u8[]>): u8[] {
  const typeBytes = new TextEncoder().encode(payloadType);
  const prefix = new TextEncoder().encode(
    `DSSEv1 ${typeBytes.length} ${payloadType} ${payloadBytes.length} `,
  );
  let out: u8[] = [];
  for (const b of prefix) out.push(b);
  for (const b of payloadBytes) out.push(b);
  return out;
}

// Signs a SLSA provenance statement into a DSSE envelope using Ed25519.
export function signStatement(
  statement: Ref<ProvenanceStatement>,
  privateKey: Ref<KeyObject>,
): DsseEnvelope {
  assert(
    privateKey.asymmetricKeyType === "ed25519",
    "signStatement requires an Ed25519 private key",
  );
  const payloadJson = JSON.stringify(statement);
  const payloadBytes = new TextEncoder().encode(payloadJson);
  const pae = dssePae(DSSE_PAYLOAD_TYPE, payloadBytes);
  const sigBytes = sign(null, pae, privateKey);
  return {
    payloadType: DSSE_PAYLOAD_TYPE,
    payload: payloadBytes.toBase64(),
    signatures: [
      {
        keyid: keyIdOf(privateKey),
        sig: sigBytes.toBase64(),
      },
    ],
  };
}

// Reads HEAD commit SHA and tracked-file dirty state from git in `dir`, if in a git repo.
export function gitSourceCommit(dir: string): ProvenanceSourceCommit {
  const head = git(dir, "rev-parse", "HEAD");
  if (head.status !== 0) return { commit: "", dirty: false };
  const commit = new TextDecoder().decode(head.stdout).trim();
  const status = git(dir, "status", "--porcelain=v1", "--untracked-files=no");
  const dirty =
    status.status === 0 &&
    new TextDecoder().decode(status.stdout).trim() !== "";
  return { commit, dirty };
}

// Computes lockfile presence and SHA-256 digest for the package containing `dir`.
export function lockInfoOf(dir: string): ProvenanceLock {
  try {
    const manifest = findManifest(dir);
    const base =
      manifest !== undefined
        ? (workspaceOf(dirname(manifest!))?.dir ?? dirname(manifest!))
        : dir;
    const lockPath = join(base, LOCKFILE);
    if (!existsSync(lockPath)) return { present: false };
    const bytes = readFileSync(lockPath);
    return {
      present: true,
      path: LOCKFILE,
      sha256: hash("sha256", bytes, "hex"),
    };
  } catch (_e) {
    return { present: false };
  }
}

// Summarizes a CycloneDX JSON document into its SHA-256 digest and component count.
export function sbomSummaryOf(sbomJson: string): ProvenanceSbom {
  const digest = hash("sha256", new TextEncoder().encode(sbomJson), "hex");
  let bomFormat = "CycloneDX";
  let specVersion = "1.6";
  let components: i64 = 1;
  try {
    const parsed = JSON.parse<{
      bomFormat?: string;
      specVersion?: string;
      components?: Json[];
    }>(sbomJson);
    if (parsed.bomFormat !== undefined) bomFormat = parsed.bomFormat!;
    if (parsed.specVersion !== undefined) specVersion = parsed.specVersion!;
    if (parsed.components !== undefined)
      components = 1 + (parsed.components!.length as i64);
  } catch (_e) {
    // Keep defaults if the SBOM JSON isn't standard CycloneDX.
  }
  return { bomFormat, specVersion, sha256: digest, components };
}

function capabilitiesFromReport(
  report: Ref<Reached[]>,
): ProvenancePackageCapabilities[] {
  let out: ProvenancePackageCapabilities[] = [];
  for (const r of report) {
    let caps: string[] = [];
    for (const c of r.capabilities) {
      if (!caps.includes(c.capability)) caps.push(c.capability);
    }
    caps.sort();
    out.push({
      name: r.name.clone(),
      version: r.version.clone(),
      capabilities: caps,
    });
  }
  return out;
}

// Builds a SLSA v1 provenance statement for a compiled Fish binary/library.
/** @throws {CompileError | Error | IoError} */
export function buildProvenanceStatement(
  artifactPath: string,
  entry: string,
  loaded: Ref<Loaded>,
  epoch: string | undefined,
  npm: Ref<NpmPart[]>,
): ProvenanceStatement {
  const artifactBytes = readFileSync(artifactPath);
  const artifactSha256 = hash("sha256", artifactBytes, "hex");
  const entryDir = dirname(resolve(entry));
  const sourceCommit = gitSourceCommit(entryDir);
  const lock = lockInfoOf(entryDir);
  const sbomJson = sbomOf(entry, epoch, npm);
  const sbom = sbomSummaryOf(sbomJson);
  const shownEntry = relative(process.cwd(), entry);
  const capReport = capabilityReport(loaded, shownEntry);
  const capabilities = capabilitiesFromReport(capReport);
  const audits = auditLoaded(loaded, shownEntry);
  let sites: ProvenanceUnsafeSite[] = [];
  for (const a of audits) {
    for (const s of a.unsafe) {
      sites.push({
        file: s.file.clone(),
        line: s.line as i64,
        col: s.col as i64,
        what: s.what.clone(),
      });
    }
    for (const s of a.calls) {
      sites.push({
        file: s.file.clone(),
        line: s.line as i64,
        col: s.col as i64,
        what: s.what.clone(),
      });
    }
  }
  return {
    _type: STATEMENT_TYPE,
    predicateType: SLSA_PREDICATE_TYPE,
    subject: [
      {
        name: basename(artifactPath),
        digest: { sha256: artifactSha256 },
      },
    ],
    predicate: {
      sourceCommit,
      fishcVersion: VERSION,
      lock,
      sbom,
      capabilities,
      unsafeBlocks: {
        count: sites.length as i64,
        sites,
      },
    },
  };
}

// Builds a SLSA v1 provenance statement for a packed package archive (`fishc publish`).
export function packageProvenanceStatement(
  packed: Ref<Packed>,
  dirty: boolean,
): ProvenanceStatement {
  const dir = packed.manifest.dir;
  const gitCommit = gitSourceCommit(dir);
  const sourceCommit: ProvenanceSourceCommit = {
    commit: gitCommit.commit,
    dirty: dirty || gitCommit.dirty,
  };
  const lock = lockInfoOf(dir);
  let depRefs: string[] = [];
  for (const d of packed.manifest.dependencies) {
    if ("version" in d) depRefs.push(`${d.name}@${d.version}`);
  }
  depRefs.sort();
  const parts: Part[] = [
    {
      ref: `${packed.manifest.name}@${packed.manifest.version}`,
      name: packed.manifest.name.clone(),
      version: packed.manifest.version.clone(),
      sha256: packed.sha256.clone(),
      source: packed.source !== undefined ? packed.source!.clone() : undefined,
      dependsOn: depRefs,
    },
  ];
  const sbomJson = cycloneDx(parts, undefined);
  const sbom = sbomSummaryOf(sbomJson);
  let caps: string[] = [];
  for (const c of packed.manifest.capabilities) caps.push(c);
  caps.sort();
  const capabilities: ProvenancePackageCapabilities[] = [
    {
      name: packed.manifest.name.clone(),
      version: packed.manifest.version.clone(),
      capabilities: caps,
    },
  ];
  let sites: ProvenanceUnsafeSite[] = [];
  for (const u of packed.unsafe) {
    sites.push({
      file: u.file.clone(),
      line: u.line as i64,
      col: u.col as i64,
      what: u.what.clone(),
    });
  }
  return {
    _type: STATEMENT_TYPE,
    predicateType: SLSA_PREDICATE_TYPE,
    subject: [
      {
        name: basename(packed.file),
        digest: { sha256: packed.sha256.clone() },
      },
    ],
    predicate: {
      sourceCommit,
      fishcVersion: VERSION,
      lock,
      sbom,
      capabilities,
      unsafeBlocks: {
        count: sites.length as i64,
        sites,
      },
    },
  };
}

// Writes a DSSE envelope as JSON to `outPath` and returns its SHA-256 hex digest.
/** @throws {IoError} */
export function writeProvenance(
  envelope: Ref<DsseEnvelope>,
  outPath: string,
): string {
  const text = `${JSON.stringify(envelope)}\n`;
  writeFileSync(outPath, text);
  return hash("sha256", new TextEncoder().encode(text), "hex");
}

// Verifies a DSSE-signed SLSA provenance statement against `verifyKey` and optionally against
// the actual artifact bytes (to detect binary/archive tampering).
export function verifyProvenance(
  envelopeText: string,
  artifactBytes: Ref<u8[] | undefined>,
  verifyKey: Ref<KeyObject>,
): ProvenanceVerification {
  let errors: string[] = [];
  let envelope: DsseEnvelope;
  try {
    envelope = JSON.parse<DsseEnvelope>(envelopeText);
  } catch (e) {
    return {
      ok: false,
      errors: [
        `invalid DSSE envelope JSON: ${(e as { message: string }).message}`,
      ],
    };
  }
  if (envelope.payloadType !== DSSE_PAYLOAD_TYPE)
    errors.push(
      `unexpected DSSE payloadType '${envelope.payloadType}'; expected '${DSSE_PAYLOAD_TYPE}'`,
    );
  if (envelope.payload.trim() === "")
    errors.push("DSSE envelope has an empty payload");
  if (envelope.signatures.length === 0)
    errors.push("DSSE envelope has no signatures");
  let payloadBytes: u8[] = [];
  if (envelope.payload.trim() !== "") {
    try {
      payloadBytes = u8.fromBase64(envelope.payload);
      if (payloadBytes.length === 0)
        errors.push("DSSE envelope decoded to an empty payload");
    } catch (_e) {
      errors.push("DSSE envelope payload is not valid base64");
    }
  }
  let verifiedKeyId: string | undefined = undefined;
  if (payloadBytes.length > 0 && envelope.signatures.length > 0) {
    const pae = dssePae(envelope.payloadType, payloadBytes);
    for (const s of envelope.signatures) {
      try {
        const sigBytes = u8.fromBase64(s.sig);
        if (verify(null, pae.clone(), verifyKey, sigBytes)) {
          verifiedKeyId = s.keyid.clone();
          break;
        }
      } catch (_e) {
        // Malformed signature base64 counts as non-matching.
      }
    }
    if (verifiedKeyId === undefined)
      errors.push(
        "Ed25519 signature verification failed: signature does not match the payload or verification key",
      );
  }
  let statement: ProvenanceStatement | undefined = undefined;
  if (payloadBytes.length > 0) {
    try {
      const parsed = JSON.parse<ProvenanceStatement>(
        new TextDecoder().decode(payloadBytes),
      );
      if (parsed._type !== STATEMENT_TYPE)
        errors.push(
          `unexpected statement _type '${parsed._type}'; expected '${STATEMENT_TYPE}'`,
        );
      if (parsed.predicateType !== SLSA_PREDICATE_TYPE)
        errors.push(
          `unexpected predicateType '${parsed.predicateType}'; expected '${SLSA_PREDICATE_TYPE}'`,
        );
      if (parsed.subject.length === 0)
        errors.push("provenance statement has no subject");
      else if (!/^[0-9a-f]{64}$/.test(parsed.subject[0]!.digest.sha256))
        errors.push(
          `provenance subject sha256 '${parsed.subject[0]!.digest.sha256}' is not 64 hex digits`,
        );
      if (parsed.predicate.fishcVersion === "")
        errors.push("provenance statement is missing fishcVersion");
      statement = parsed;
    } catch (e) {
      errors.push(
        `invalid SLSA provenance statement payload: ${(e as { message: string }).message}`,
      );
    }
  }
  let artifactSha256: string | undefined = undefined;
  if (artifactBytes !== undefined) {
    artifactSha256 = hash("sha256", artifactBytes!.clone(), "hex");
    if (statement !== undefined && statement!.subject.length > 0) {
      const expected = statement!.subject[0]!.digest.sha256;
      if (artifactSha256 !== expected)
        errors.push(
          `artifact SHA-256 digest mismatch: statement expects ${expected}, artifact has ${artifactSha256}`,
        );
    }
  }
  const artifactOk =
    artifactBytes === undefined ||
    (artifactSha256 !== undefined &&
      statement !== undefined &&
      statement!.subject.length > 0 &&
      artifactSha256 === statement!.subject[0]!.digest.sha256);
  return {
    ok:
      errors.length === 0 &&
      verifiedKeyId !== undefined &&
      statement !== undefined &&
      artifactOk,
    errors,
    statement,
    artifactSha256,
    verifiedKeyId,
  };
}

// Verifies a `.provenance.json` file on disk against `verifyKey` and an optional artifact path.
/** @throws {Error | IoError} */
export function verifyProvenanceFile(
  provenancePath: string,
  artifactPath: string | undefined,
  verifyKey: Ref<KeyObject>,
): ProvenanceVerification {
  if (!existsSync(provenancePath))
    throw new Error(`provenance file '${provenancePath}' does not exist`);
  const envelopeText = readFileSync(provenancePath, "utf8");
  let artifactBytes: u8[] | undefined = undefined;
  if (artifactPath !== undefined) {
    if (!existsSync(artifactPath))
      throw new Error(`artifact file '${artifactPath}' does not exist`);
    artifactBytes = readFileSync(artifactPath);
  }
  return verifyProvenance(envelopeText, artifactBytes, verifyKey);
}

// Formats a provenance verification result into human-readable lines for `fishc audit`.
export function formatProvenanceReport(
  result: Ref<ProvenanceVerification>,
  provenancePath: string,
  artifactPath?: string,
): string[] {
  let out: string[] = [];
  if (result.ok) {
    out.push(`provenance verified: ${provenancePath}`);
  } else {
    out.push(`provenance verification failed: ${provenancePath}`);
    for (const err of result.errors) out.push(`  error: ${err}`);
  }
  if (result.verifiedKeyId !== undefined)
    out.push(`  signer keyid: ${result.verifiedKeyId!}`);
  if (result.statement !== undefined) {
    const stmt: Ref<ProvenanceStatement> = result.statement!;
    if (stmt.subject.length > 0) {
      const sub: Ref<ProvenanceSubject> = stmt.subject[0]!;
      out.push(`  subject: ${sub.name} (sha256:${sub.digest.sha256})`);
    }
    if (artifactPath !== undefined && result.artifactSha256 !== undefined)
      out.push(`  artifact: ${artifactPath} (sha256:${result.artifactSha256!})`);
    const p: Ref<ProvenancePredicate> = stmt.predicate;
    out.push(`  fishc version: ${p.fishcVersion}`);
    if (p.sourceCommit.commit !== "")
      out.push(
        `  source commit: ${p.sourceCommit.commit}${p.sourceCommit.dirty ? " (dirty)" : ""}`,
      );
    else out.push("  source commit: none");
    if (p.lock.present && p.lock.sha256 !== undefined)
      out.push(`  lockfile: ${p.lock.path ?? LOCKFILE} (sha256:${p.lock.sha256!})`);
    else out.push("  lockfile: none");
    out.push(
      `  sbom: ${p.sbom.bomFormat} ${p.sbom.specVersion} (${p.sbom.components} components, sha256:${p.sbom.sha256})`,
    );
    let capParts: string[] = [];
    for (const c of p.capabilities) {
      if (c.capabilities.length > 0)
        capParts.push(`${c.name}: ${c.capabilities.join(", ")}`);
    }
    out.push(
      `  capabilities: ${capParts.length > 0 ? capParts.join("; ") : "none"}`,
    );
    out.push(`  unsafe blocks: ${p.unsafeBlocks.count}`);
    for (const s of p.unsafeBlocks.sites)
      out.push(`    ${s.file}:${s.line}:${s.col} ${s.what}`);
  }
  return out;
}
