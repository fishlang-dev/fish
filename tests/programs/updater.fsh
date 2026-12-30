// case: updater_verify_and_manifest
// expect: true false false -1 1 0 darwin-arm64
import { generateKeyPairSync, hash, sign } from "std:crypto";
import {
  compareVersions,
  parseManifest,
  type UpdateError,
  verifyArtifact,
} from "std:updater";

function main(): void throws UpdateError {
  const kp = generateKeyPairSync("ed25519");
  const other = generateKeyPairSync("ed25519");
  const payload = new TextEncoder().encode("release-binary-v2");
  const sig = sign(null, payload.clone(), kp.privateKey).toBase64();
  const sha = hash("sha256", payload.clone(), "hex");
  const pubPem = kp.publicKey.export({ format: "pem" });

  const ok = verifyArtifact(payload, sig, pubPem, { sha256: sha });
  const badData = verifyArtifact(
    new TextEncoder().encode("tampered"),
    sig,
    pubPem,
  );
  const badKey = verifyArtifact(payload, sig, other.publicKey);

  const manifest = parseManifest(
    JSON.stringify({
      version: "2.0.0",
      platforms: {
        "darwin-arm64": {
          url: "https://example.com/bin",
          signature: sig,
          sha256: sha,
        },
      },
    }),
    "darwin-arm64",
  );

  console.log(
    ok,
    badData,
    badKey,
    compareVersions("1.0.0", "2.0.0"),
    compareVersions("2.0.0", "2.0.0-rc.1"),
    compareVersions("v2.0.0", "2.0.0"),
    manifest.release.platform ?? "",
  );
}
