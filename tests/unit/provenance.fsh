// Signed SLSA v1 provenance statements, DSSE Ed25519 signing/verification,
// versioned registry index entries, and CLI help documentation.
import { spawnSync } from "std:child_process";
import { createHash, generateKeyPairSync } from "std:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { helpOf, VERSION } from "../../src/commands.fsh";
import { newCompilation, newSession } from "../../src/compilation.fsh";
import { load } from "../../src/modules.fsh";
import { pack, prepare } from "../../src/publish.fsh";
import {
  buildProvenanceStatement,
  DSSE_PAYLOAD_TYPE,
  formatProvenanceReport,
  keyIdOf,
  packageProvenanceStatement,
  parseVerifyKey,
  signStatement,
  SLSA_PREDICATE_TYPE,
  STATEMENT_TYPE,
  verifyProvenance,
  verifyProvenanceFile,
  writeProvenance,
  type DsseEnvelope,
  type ProvenanceStatement,
} from "../../src/provenance.fsh";
import {
  INDEX_SCHEMA_VERSION,
  versions,
} from "../../src/registry_index.fsh";
import { cacheDir } from "../../src/target.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${(e as { message: string }).message}`);
  }
}

function readText(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${(e as { message: string }).message}`);
    return "";
  }
}

function gitIn(cwd: string, args: string[]): string {
  return text(
    spawnSync(
      "git",
      [
        "-c",
        "user.name=Test",
        "-c",
        "user.email=test@example.com",
        "-c",
        "maintenance.auto=false",
        ...args,
      ],
      { cwd },
    ).stdout,
  ).trim();
}

test("SLSA provenance statement captures commit, fishc version, lock, SBOM, capabilities and unsafe blocks, and verifies with Ed25519", () => {
  const root = scratch("fish-provenance-");
  try {
    const helperDir = join(root, "helper");
    write(
      join(helperDir, "fish.toml"),
      `[package]\nname = "helper"\nversion = "0.1.0"\n`,
    );
    write(
      join(helperDir, "src", "lib.fsh"),
      `export function inc(n: i64): i64 { return n + 1; }\n`,
    );
    const dir = join(root, "app");
    write(
      join(dir, "fish.toml"),
      `[package]\nname = "demo"\nversion = "0.2.0"\nentry = "src/main.fsh"\n\n[dependencies]\nhelper = { path = "../helper" }\n`,
    );
    const entry = join(dir, "src", "main.fsh");
    write(
      entry,
      `import { existsSync } from "std:fs";\nimport { inc } from "helper";\nfunction main(): void {\n  const ok = existsSync("fish.toml");\n  let x: i64 = inc(1);\n  unsafe {\n    x = x + 1;\n  }\n  if (ok) console.log(x);\n}\nmain();\n`,
    );

    let compilation = newCompilation(newSession());
    const loaded = load(compilation, entry);

    gitIn(dir, ["init", "-q"]);
    gitIn(dir, ["add", "."]);
    gitIn(dir, ["commit", "-q", "-m", "initial"]);
    const expectedCommit = gitIn(dir, ["rev-parse", "HEAD"]);
    assert(
      /^[0-9a-f]{40}$/.test(expectedCommit),
      `expected 40-char commit SHA, got '${expectedCommit}'`,
    );
    const lockBytes = readFileSync(join(dir, "fish.lock"));

    const artifact = join(root, "demo-bin");
    write(artifact, "compiled-binary-bytes-v1");

    const stmt = buildProvenanceStatement(
      artifact,
      entry,
      loaded,
      "1700000000",
      [],
    );

    same(stmt._type, STATEMENT_TYPE, "in-toto statement type");
    same(stmt.predicateType, SLSA_PREDICATE_TYPE, "SLSA v1 predicate type");
    assert(stmt.subject.length === 1, "one subject");
    same(stmt.subject[0]!.name, "demo-bin", "subject name");
    same(
      stmt.subject[0]!.digest.sha256,
      createHash("sha256").update("compiled-binary-bytes-v1").digest("hex"),
      "subject sha256",
    );
    same(stmt.predicate.sourceCommit.commit, expectedCommit, "source commit");
    assert(!stmt.predicate.sourceCommit.dirty, "clean git working tree");
    same(stmt.predicate.fishcVersion, VERSION, "fishc version");
    assert(stmt.predicate.lock.present, "lockfile present");
    same(
      stmt.predicate.lock.sha256 ?? "",
      createHash("sha256").update(lockBytes).digest("hex"),
      "lockfile sha256",
    );
    same(stmt.predicate.sbom.bomFormat, "CycloneDX", "SBOM format");
    same(stmt.predicate.sbom.specVersion, "1.6", "SBOM specVersion");
    assert(
      /^[0-9a-f]{64}$/.test(stmt.predicate.sbom.sha256),
      "SBOM sha256 is 64 hex chars",
    );
    assert(
      stmt.predicate.sbom.components >= 1,
      "SBOM has at least one component",
    );
    assert(
      stmt.predicate.capabilities.some((c) => c.capabilities.includes("fs")),
      `capabilities should include 'fs': ${JSON.stringify(stmt.predicate.capabilities)}`,
    );
    assert(
      stmt.predicate.unsafeBlocks.count >= 1,
      "at least one unsafe block recorded",
    );
    assert(
      stmt.predicate.unsafeBlocks.sites.some((s) =>
        s.what.includes("unsafe block"),
      ),
      "unsafe block site recorded",
    );

    // Sign with Ed25519 keypair and write provenance file.
    const pair = generateKeyPairSync("ed25519");
    const envelope = signStatement(stmt, pair.privateKey);
    same(envelope.payloadType, DSSE_PAYLOAD_TYPE, "DSSE payloadType");
    assert(envelope.signatures.length === 1, "one signature");
    same(
      envelope.signatures[0]!.keyid,
      keyIdOf(pair.publicKey),
      "keyid matches public key fingerprint",
    );

    const provPath = `${artifact}.provenance.json`;
    const provSha = writeProvenance(envelope, provPath);
    assert(/^[0-9a-f]{64}$/.test(provSha), "provenance file sha256");

    // 1. Intact artifact + valid public key -> PASS
    const okRes = verifyProvenanceFile(provPath, artifact, pair.publicKey);
    assert(
      okRes.ok && okRes.errors.length === 0,
      `expected verification to pass, got: ${okRes.errors.join("; ")}`,
    );
    same(okRes.verifiedKeyId ?? "", keyIdOf(pair.publicKey), "verified keyid");

    // Also verify parseVerifyKey works with PEM and JWK formats.
    const pubPemKey = parseVerifyKey(pair.publicKey.export({ format: "pem" }));
    assert(
      verifyProvenanceFile(provPath, artifact, pubPemKey).ok,
      "PEM public key verifies",
    );
    const pubJwkKey = parseVerifyKey(
      JSON.stringify(pair.publicKey.export({ format: "jwk" })),
    );
    assert(
      verifyProvenanceFile(provPath, artifact, pubJwkKey).ok,
      "JWK public key verifies",
    );

    const report = formatProvenanceReport(okRes, provPath, artifact).join("\n");
    assert(
      report.includes("provenance verified:") &&
        report.includes(`fishc version: ${VERSION}`) &&
        report.includes(`source commit: ${expectedCommit}`) &&
        report.includes("unsafe blocks:"),
      `unexpected report:\n${report}`,
    );

    // 2. Tampered binary -> FAIL (digest mismatch)
    write(artifact, "tampered-binary-bytes-v2");
    const tamperedBin = verifyProvenanceFile(provPath, artifact, pair.publicKey);
    assert(!tamperedBin.ok, "tampered binary must fail verification");
    assert(
      tamperedBin.errors.some((e) => e.includes("SHA-256 digest mismatch")),
      `expected digest mismatch error, got: ${tamperedBin.errors.join("; ")}`,
    );

    // Restore original binary bytes.
    write(artifact, "compiled-binary-bytes-v1");

    // 3. Tampered statement payload -> FAIL (signature mismatch)
    const envObj = JSON.parse<DsseEnvelope>(readText(provPath));
    const origPayload = new TextDecoder().decode(u8.fromBase64(envObj.payload));
    const tamperedPayload = origPayload.replace("demo-bin", "evil-bin");
    const tamperedEnv: DsseEnvelope = {
      payloadType: envObj.payloadType,
      payload: new TextEncoder().encode(tamperedPayload).toBase64(),
      signatures: envObj.signatures,
    };
    const tamperedRes = verifyProvenance(
      JSON.stringify(tamperedEnv),
      new TextEncoder().encode("compiled-binary-bytes-v1"),
      pair.publicKey,
    );
    assert(!tamperedRes.ok, "tampered payload must fail verification");
    assert(
      tamperedRes.errors.some((e) =>
        e.includes("Ed25519 signature verification failed"),
      ),
      `expected signature failure, got: ${tamperedRes.errors.join("; ")}`,
    );

    // 4. Wrong public key -> FAIL (signature mismatch)
    const otherPair = generateKeyPairSync("ed25519");
    const wrongKeyRes = verifyProvenanceFile(
      provPath,
      artifact,
      otherPair.publicKey,
    );
    assert(!wrongKeyRes.ok, "wrong public key must fail verification");
    assert(
      wrongKeyRes.errors.some((e) =>
        e.includes("Ed25519 signature verification failed"),
      ),
      `expected signature failure for wrong key, got: ${wrongKeyRes.errors.join("; ")}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});

test("registry index format has explicit schemaVersion and stays backward-compatible with v1/unversioned entries", () => {
  const root = scratch("fish-index-ver-");
  try {
    const idxDir = join(root, "index");
    const sha1 = "1".repeat(64);
    const sha2 = "2".repeat(64);
    const provSha = "a".repeat(64);
    write(
      join(idxDir, "de", "demo"),
      [
        // Unversioned v1 line (no schemaVersion field)
        `{"name":"demo","version":"1.0.0","dependencies":{},"sha256":"${sha1}","yanked":false}`,
        // Explicit v2 line with provenance sha256
        `{"schemaVersion":2,"name":"demo","version":"2.0.0","dependencies":{},"sha256":"${sha2}","yanked":false,"unsafe":false,"provenance":"${provSha}"}`,
      ].join("\n") + "\n",
    );

    const parsed = versions(`file://${idxDir}`, idxDir, "demo");
    assert(parsed.length === 2, "two index versions parsed");
    same(parsed[0]!.text, "1.0.0", "first version");
    assert(parsed[0]!.schemaVersion === 1, "unversioned entry defaults to schemaVersion 1");
    assert(parsed[0]!.provenance === undefined, "v1 entry has no provenance");

    same(parsed[1]!.text, "2.0.0", "second version");
    assert(parsed[1]!.schemaVersion === INDEX_SCHEMA_VERSION, "v2 entry has schemaVersion 2");
    same(parsed[1]!.provenance ?? "", provSha, "v2 entry preserves provenance sha256");

    // Unsupported future schemaVersion and non-positive schemaVersion must be refused.
    for (const badVer of [99, 0, -1]) {
      const pkgName = badVer > 0 ? "future" : badVer === 0 ? "zero" : "neg";
      write(
        join(idxDir, pkgName.slice(0, 2), pkgName),
        `{"schemaVersion":${badVer},"name":"${pkgName}","version":"1.0.0","dependencies":{},"sha256":"${sha1}","yanked":false}\n`,
      );
      let refused = false;
      try {
        versions(`file://${idxDir}`, idxDir, pkgName);
      } catch (e) {
        refused = (e as { message: string }).message.includes(
          `unsupported index schemaVersion ${badVer}`,
        );
      }
      assert(refused, `schemaVersion ${badVer} must be rejected`);
    }
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});

test("packageProvenanceStatement signs packed archive and prepare writes schemaVersion 2 with provenance", () => {
  const root = scratch("fish-pkg-prov-");
  try {
    const pkgDir = join(root, "pkg");
    const manifestPath = join(pkgDir, "fish.toml");
    write(
      manifestPath,
      `[package]\nname = "provpkg"\nversion = "1.0.0"\ndescription = "provenance test package"\nlicense = "MIT"\n`,
    );
    write(
      join(pkgDir, "src", "lib.fsh"),
      `export function value(): i64 {\n  let x: i64 = 41;\n  unsafe {\n    x = x + 1;\n  }\n  return x;\n}\n`,
    );
    gitIn(pkgDir, ["init", "-q"]);
    gitIn(pkgDir, ["add", "."]);
    gitIn(pkgDir, ["commit", "-q", "-m", "initial"]);

    const packed = pack(manifestPath, false);
    const stmt = packageProvenanceStatement(packed, false);
    same(stmt._type, STATEMENT_TYPE, "package statement _type");
    same(stmt.predicateType, SLSA_PREDICATE_TYPE, "package predicateType");
    same(stmt.subject[0]!.digest.sha256, packed.sha256, "package archive sha256");
    same(stmt.predicate.fishcVersion, VERSION, "package fishcVersion");
    assert(stmt.predicate.unsafeBlocks.count === 1, "package unsafe block count");

    const pair = generateKeyPairSync("ed25519");
    const env = signStatement(stmt, pair.privateKey);
    const provPath = `${packed.file}.provenance.json`;
    const provSha = writeProvenance(env, provPath);
    assert(existsSync(provPath), "provenance file written");

    const ver = verifyProvenanceFile(provPath, packed.file, pair.publicKey);
    assert(
      ver.ok,
      `package provenance should verify: ${ver.errors.join("; ")}`,
    );
    assert(/^[0-9a-f]{64}$/.test(provSha), "provenance sha256 is valid");

    // Verify prepare() emits schemaVersion: 2 and commits provenance when index is a local git repo.
    const idxDir = join(root, "reg-index");
    write(
      join(idxDir, "config.json"),
      JSON.stringify({ dl: "file:///archives/{name}/{version}.tar.gz" }),
    );
    gitIn(idxDir, ["init", "-q"]);
    gitIn(idxDir, ["add", "."]);
    gitIn(idxDir, ["commit", "-q", "-m", "init index"]);

    // Point manifest to this local registry and prepare.
    const url = `file://${idxDir}`;
    write(
      manifestPath,
      `[package]\nname = "provpkg"\nversion = "1.0.0"\ndescription = "provenance test package"\nlicense = "MIT"\n\n[registry]\nurl = "${url}"\n`,
    );
    gitIn(pkgDir, ["add", "."]);
    gitIn(pkgDir, ["commit", "-q", "-m", "set registry"]);

    // Pre-create the publish clone with local git user config so commitIn succeeds
    // even when GIT_CONFIG_GLOBAL=/dev/null.
    const cloneDir = join(
      cacheDir(),
      "publish",
      `provpkg-${createHash("sha256").update(url).digest("hex").slice(0, 12)}`,
    );
    mkdirSync(cloneDir, { recursive: true });
    gitIn(cloneDir, [
      "-c",
      "protocol.file.allow=always",
      "clone",
      "--quiet",
      "--",
      url,
      ".",
    ]);
    gitIn(cloneDir, ["config", "user.name", "Test"]);
    gitIn(cloneDir, ["config", "user.email", "test@example.com"]);

    const packed2 = pack(manifestPath, false);
    const stmt2 = packageProvenanceStatement(packed2, false);
    const env2 = signStatement(stmt2, pair.privateKey);
    const provPath2 = `${packed2.file}.provenance.json`;
    const provSha2 = writeProvenance(env2, provPath2);

    const prepared = prepare(packed2, provPath2);
    const indexEntries = versions(url, prepared.clone, "provpkg");
    assert(indexEntries.length === 1, "one prepared entry");
    assert(indexEntries[0]!.schemaVersion === INDEX_SCHEMA_VERSION, "prepared entry has schemaVersion 2");
    same(indexEntries[0]!.provenance ?? "", provSha2, "prepared entry records provenance sha256");

    const committedProv = join(
      prepared.clone,
      "archives",
      "provpkg",
      "1.0.0.provenance.json",
    );
    assert(existsSync(committedProv), "provenance committed into index clone");
    const committedArchive = join(
      prepared.clone,
      "archives",
      "provpkg",
      "1.0.0.tar.gz",
    );
    assert(
      verifyProvenanceFile(committedProv, committedArchive, pair.publicKey).ok,
      "committed provenance verifies against committed archive",
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});

test("helpOf documents provenance flags for build, audit and publish", () => {
  const buildHelp = helpOf("build") ?? "";
  assert(
    buildHelp.includes("--attest") && buildHelp.includes("--sign-key"),
    `build help should document --attest and --sign-key:\n${buildHelp}`,
  );
  const auditHelp = helpOf("audit") ?? "";
  assert(
    auditHelp.includes("--provenance") && auditHelp.includes("--verify-key"),
    `audit help should document --provenance and --verify-key:\n${auditHelp}`,
  );
  const publishHelp = helpOf("publish") ?? "";
  assert(
    publishHelp.includes("--attest") && publishHelp.includes("--sign-key"),
    `publish help should document --attest and --sign-key:\n${publishHelp}`,
  );
});

test("verifyProvenance fails closed on whitespace/empty payloads, invalid base64, missing signatures, and malformed statements", () => {
  const pair = generateKeyPairSync("ed25519");
  const fakeBytes = new TextEncoder().encode("artifact-bytes");
  const fakeSha = createHash("sha256").update(fakeBytes.clone()).digest("hex");

  // Whitespace-only payloads (" ", "\n") and empty payload ("") must never pass.
  for (const badPayload of [" ", "\n", "\t\r\n", ""]) {
    const envJson = JSON.stringify({
      payloadType: DSSE_PAYLOAD_TYPE,
      payload: badPayload,
      signatures: [{ keyid: "deadbeef", sig: "AAAA" }],
    });
    const res = verifyProvenance(envJson, fakeBytes, pair.publicKey);
    assert(
      !res.ok && res.errors.length > 0,
      `payload ${JSON.stringify(badPayload)} must fail verification`,
    );
  }

  // Empty signatures list must fail.
  const validStmt: ProvenanceStatement = {
    _type: STATEMENT_TYPE,
    predicateType: SLSA_PREDICATE_TYPE,
    subject: [{ name: "bin", digest: { sha256: fakeSha } }],
    predicate: {
      sourceCommit: { commit: "", dirty: false },
      fishcVersion: VERSION,
      lock: { present: false },
      sbom: {
        bomFormat: "CycloneDX",
        specVersion: "1.6",
        sha256: "0".repeat(64),
        components: 1 as i64,
      },
      capabilities: [],
      unsafeBlocks: { count: 0 as i64, sites: [] },
    },
  };
  const validEnv = signStatement(validStmt, pair.privateKey);
  const noSigs = verifyProvenance(
    JSON.stringify({
      payloadType: DSSE_PAYLOAD_TYPE,
      payload: validEnv.payload,
      signatures: [],
    }),
    fakeBytes,
    pair.publicKey,
  );
  assert(
    !noSigs.ok && noSigs.errors.some((e) => e.includes("no signatures")),
    `empty signatures must fail: ${noSigs.errors.join("; ")}`,
  );

  // Invalid base64 payload must fail.
  const badB64Payload = verifyProvenance(
    JSON.stringify({
      payloadType: DSSE_PAYLOAD_TYPE,
      payload: "!!!not-base64!!!",
      signatures: validEnv.signatures.clone(),
    }),
    fakeBytes,
    pair.publicKey,
  );
  assert(
    !badB64Payload.ok &&
      badB64Payload.errors.some((e) => e.includes("not valid base64")),
    `invalid base64 payload must fail: ${badB64Payload.errors.join("; ")}`,
  );

  // Invalid base64 signature must fail.
  const badB64Sig = verifyProvenance(
    JSON.stringify({
      payloadType: DSSE_PAYLOAD_TYPE,
      payload: validEnv.payload,
      signatures: [{ keyid: "abc", sig: "!!!not-base64!!!" }],
    }),
    fakeBytes,
    pair.publicKey,
  );
  assert(
    !badB64Sig.ok &&
      badB64Sig.errors.some((e) =>
        e.includes("Ed25519 signature verification failed"),
      ),
    `invalid base64 signature must fail: ${badB64Sig.errors.join("; ")}`,
  );

  // Wrong payloadType must fail.
  const wrongType = verifyProvenance(
    JSON.stringify({
      payloadType: "application/json",
      payload: validEnv.payload,
      signatures: validEnv.signatures,
    }),
    fakeBytes,
    pair.publicKey,
  );
  assert(
    !wrongType.ok &&
      wrongType.errors.some((e) => e.includes("unexpected DSSE payloadType")),
    `wrong payloadType must fail: ${wrongType.errors.join("; ")}`,
  );

  // Wrong _type, wrong predicateType, and empty subject (even when validly signed) must fail.
  const badStmtTypeStmt: ProvenanceStatement = {
    ...validStmt.clone(),
    _type: "https://example.com/Other/v1",
  };
  const badStmtType = signStatement(badStmtTypeStmt, pair.privateKey);
  const badStmtTypeRes = verifyProvenance(
    JSON.stringify(badStmtType),
    fakeBytes,
    pair.publicKey,
  );
  assert(
    !badStmtTypeRes.ok &&
      badStmtTypeRes.errors.some((e) => e.includes("unexpected statement _type")),
    `wrong _type must fail: ${badStmtTypeRes.errors.join("; ")}`,
  );

  const badPredTypeStmt: ProvenanceStatement = {
    ...validStmt.clone(),
    predicateType: "https://example.com/other/v1",
  };
  const badPredType = signStatement(badPredTypeStmt, pair.privateKey);
  const badPredTypeRes = verifyProvenance(
    JSON.stringify(badPredType),
    fakeBytes,
    pair.publicKey,
  );
  assert(
    !badPredTypeRes.ok &&
      badPredTypeRes.errors.some((e) =>
        e.includes("unexpected predicateType"),
      ),
    `wrong predicateType must fail: ${badPredTypeRes.errors.join("; ")}`,
  );

  const emptySubjectStmt: ProvenanceStatement = {
    ...validStmt.clone(),
    subject: [],
  };
  const emptySubject = signStatement(emptySubjectStmt, pair.privateKey);
  const emptySubjectRes = verifyProvenance(
    JSON.stringify(emptySubject),
    fakeBytes,
    pair.publicKey,
  );
  assert(
    !emptySubjectRes.ok &&
      emptySubjectRes.errors.some((e) => e.includes("no subject")),
    `empty subject must fail: ${emptySubjectRes.errors.join("; ")}`,
  );
});
