// Signed single-binary self-updater (`std:updater`) and `fishc build --sign` signing helpers:
// Ed25519 signing/verification, manifest parsing, semver comparison, atomic executable
// replacement, and end-to-end HTTP check/apply flows.
import { spawnSync } from "std:child_process";
import {
  generateKeyPairSync,
  hash,
  sign,
  type JsonWebKey,
} from "std:crypto";
import {
  chmodSync,
  existsSync,
  readdirSync,
  readFileSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import {
  buildReleaseManifest,
  loadSigningKey,
  parseSigningKey,
  signBinaryBytes,
  signBinaryFile,
} from "../../src/sign.fsh";
import {
  applyUpdate,
  checkForUpdate,
  compareVersions,
  currentPlatform,
  parseManifest,
  replaceExecutable,
  UpdateError,
  verifyArtifact,
} from "../../src/std/modules/updater.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { flagsOf, usageOf } from "../../src/commands.fsh";
import { STD_MODULES, STD_ONLY } from "../../src/std.fsh";
import { removed, same, scratch, text } from "./support.fsh";

test("Ed25519 signing and verification accept valid signatures and reject tampering or wrong keys", () => {
  const dir = scratch("fish-updater-sign-");
  try {
    const kp = generateKeyPairSync("ed25519");
    const other = generateKeyPairSync("ed25519");
    const privPem = kp.privateKey.export({ format: "pem" });
    const pubPem = kp.publicKey.export({ format: "pem" });
    const privJwk = kp.privateKey.export({ format: "jwk" });
    const pubJwk = kp.publicKey.export({ format: "jwk" });

    const payload = new TextEncoder().encode("#!/bin/sh\necho hello v1\n");
    const tampered = new TextEncoder().encode("#!/bin/sh\necho hello v2\n");
    const expectedSha = hash("sha256", payload.clone(), "hex");

    // Sign with PEM, JWK, raw hex seed, and raw base64 seed.
    const keyFromPem = parseSigningKey(privPem);
    const keyFromJwk = parseSigningKey(JSON.stringify(privJwk));
    const seedBytes = ((): u8[] => {
      try {
        return u8.fromBase64(privJwk.d!, { alphabet: "base64url" });
      } catch (e) {
        assert(false, e.message);
        const empty: u8[] = [];
        return empty;
      }
    })();
    const keyFromHex = parseSigningKey(seedBytes.toHex());
    const keyFromB64 = parseSigningKey(seedBytes.toBase64());

    const sigPem = signBinaryBytes(payload, keyFromPem);
    const sigJwk = signBinaryBytes(payload, keyFromJwk);
    const sigHex = signBinaryBytes(payload, keyFromHex);
    const sigB64 = signBinaryBytes(payload, keyFromB64);
    same(sigPem, sigJwk, "PEM and JWK produce identical deterministic Ed25519 signature");
    same(sigPem, sigHex, "PEM and raw hex seed produce identical signature");
    same(sigPem, sigB64, "PEM and raw base64 seed produce identical signature");

    // Verify with PEM, KeyObject, JWK JSON, raw hex pubkey, and raw base64 pubkey.
    const pubRaw = ((): u8[] => {
      try {
        return u8.fromBase64(pubJwk.x, { alphabet: "base64url" });
      } catch (e) {
        assert(false, e.message);
        const empty: u8[] = [];
        return empty;
      }
    })();
    assert(
      verifyArtifact(payload, sigPem, pubPem, { sha256: expectedSha }),
      "PEM public key + matching SHA-256 passes",
    );
    assert(
      verifyArtifact(payload, sigPem, kp.publicKey),
      "KeyObject public key passes",
    );
    assert(
      verifyArtifact(payload, sigPem, JSON.stringify(pubJwk)),
      "JWK public key passes",
    );
    assert(
      verifyArtifact(payload, sigPem, pubRaw.toHex()),
      "raw hex public key passes",
    );
    assert(
      verifyArtifact(payload, sigPem, pubRaw.toBase64()),
      "raw base64 public key passes",
    );

    // Signature formats: raw bytes, hex, base64url.
    const sigRaw = sign(null, payload.clone(), kp.privateKey);
    assert(verifyArtifact(payload, sigRaw.clone(), pubPem), "raw u8[] signature passes");
    assert(verifyArtifact(payload, sigRaw.toHex(), pubPem), "hex signature passes");
    assert(
      verifyArtifact(
        payload,
        sigRaw.toBase64({ alphabet: "base64url", omitPadding: true }),
        pubPem,
      ),
      "base64url signature passes",
    );

    // Rejection cases: tampered binary, wrong public key, bad SHA-256, corrupted signature.
    assert(
      !verifyArtifact(tampered, sigPem, pubPem),
      "tampered binary must be rejected",
    );
    assert(
      !verifyArtifact(payload, sigPem, other.publicKey),
      "wrong public key must be rejected",
    );
    assert(
      !verifyArtifact(payload, sigPem, pubPem, { sha256: "0".repeat(64) }),
      "mismatched SHA-256 must be rejected",
    );
    assert(
      !verifyArtifact(payload, "not-a-valid-signature", pubPem),
      "malformed signature must be rejected",
    );

    // Non-Ed25519 (EC P-256) keys must be rejected cleanly.
    const ec = generateKeyPairSync("ec", { namedCurve: "P-256" });
    let ecSignRejected = false;
    try {
      parseSigningKey(ec.privateKey.export({ format: "pem" }));
    } catch (e) {
      ecSignRejected = e.message.includes("Ed25519");
    }
    assert(ecSignRejected, "EC private key must be rejected for --sign");

    let ecVerifyRejected = false;
    try {
      verifyArtifact(payload, sigPem, ec.publicKey);
    } catch (e) {
      ecVerifyRejected = e instanceof UpdateError && e.code === "KEY_INVALID";
    }
    assert(ecVerifyRejected, "EC public key must be rejected with KEY_INVALID");

    // File-based signing: default `<out>.sig` and custom `--sign-out`.
    const keyFile = join(dir, "release.pem");
    const binFile = join(dir, "myapp");
    const customSigFile = join(dir, "custom.sig");
    writeFileSync(keyFile, privPem);
    writeFileSync(binFile, payload.clone());

    const loaded = loadSigningKey(keyFile);
    const defaultSigned = signBinaryFile(binFile, loaded);
    same(defaultSigned.sigPath, `${binFile}.sig`, "default sig path");
    same(defaultSigned.sha256, expectedSha, "signed sha256");
    assert(existsSync(defaultSigned.sigPath), "<out>.sig created");
    const writtenSig = readFileSync(defaultSigned.sigPath, "utf8");
    assert(
      verifyArtifact(payload, writtenSig, pubPem, { sha256: defaultSigned.sha256 }),
      "written <out>.sig verifies against binary",
    );

    const customSigned = signBinaryFile(binFile, loaded, customSigFile);
    same(customSigned.sigPath, customSigFile, "custom sig path");
    assert(existsSync(customSigFile), "custom sig file created");

    // Missing key file gives a clear error.
    let missingKeyErr = "";
    try {
      loadSigningKey(join(dir, "does-not-exist.pem"));
    } catch (e) {
      missingKeyErr = e.message;
    }
    assert(
      missingKeyErr.includes("couldn't read signing key"),
      "missing key file reports clear error",
    );

    // buildReleaseManifest produces a manifest that parseManifest + verifyArtifact accept.
    const manifestJson = buildReleaseManifest({
      version: "2.1.0",
      url: "https://example.com/myapp-2.1.0",
      binaryPath: binFile,
      keyPath: keyFile,
      platform: "darwin-arm64",
      notes: "Signed release",
    });
    const parsed = parseManifest(manifestJson, "darwin-arm64");
    same(parsed.release.version, "2.1.0", "manifest version");
    same(parsed.release.platform ?? "", "darwin-arm64", "manifest platform");
    assert(
      verifyArtifact(payload, parsed.release.signature, pubPem, {
        sha256: parsed.release.sha256,
      }),
      "manifest signature and sha256 verify",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("compareVersions and parseManifest handle semver ordering, platforms, and errors", () => {
  try {
    assert(compareVersions("1.0.0", "1.0.1") < 0, "patch bump");
    assert(compareVersions("1.2.0", "1.10.0") < 0, "numeric minor");
    assert(compareVersions("v2.0.0", "1.9.9") > 0, "leading v and major bump");
    assert(compareVersions("1.0.0", "1.0.0") === 0, "equal versions");
    assert(compareVersions("1.0.0+build.1", "1.0.0+build.2") === 0, "build metadata ignored");
    assert(compareVersions("1.0.0-alpha.1", "1.0.0-alpha.2") < 0, "prerelease numeric");
    assert(compareVersions("1.0.0-alpha.2", "1.0.0-beta.1") < 0, "prerelease lexical");
    assert(compareVersions("1.0.0-rc.1", "1.0.0") < 0, "prerelease < release");

    // Multi-platform manifest selects the matching platform.
    const multi = JSON.stringify({
      version: "1.4.0",
      notes: "Bug fixes",
      platforms: {
        "darwin-arm64": {
          url: "https://example.com/app-darwin-arm64",
          signature: "sig-mac",
          sha256: "a".repeat(64),
        },
        "linux-x64": {
          url: "https://example.com/app-linux-x64",
          signature: "sig-linux",
        },
      },
    });
    const mac = parseManifest(multi, "darwin-arm64");
    same(mac.release.url, "https://example.com/app-darwin-arm64", "mac url");
    same(mac.release.signature, "sig-mac", "mac signature");

    const linux = parseManifest(multi, "linux-x64");
    same(linux.release.url, "https://example.com/app-linux-x64", "linux url");

    let unsupportedCode = "";
    try {
      parseManifest(multi, "windows-x64");
    } catch (e) {
      if (e instanceof UpdateError) unsupportedCode = e.code;
    }
    same(unsupportedCode, "PLATFORM_UNSUPPORTED", "unsupported platform error code");

    let badVersionCode = "";
    try {
      parseManifest('{"version":"not-semver","url":"https://x","signature":"s"}');
    } catch (e) {
      if (e instanceof UpdateError) badVersionCode = e.code;
    }
    same(badVersionCode, "MANIFEST_INVALID", "invalid version error code");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("replaceExecutable atomically replaces target with 0o755 mode and leaves no temp files", () => {
  const dir = scratch("fish-updater-replace-");
  try {
    const target = join(dir, "mybin");
    writeFileSync(target, "#!/bin/sh\necho old-version\n");
    chmodSync(target, 0o755);

    const newBytes = new TextEncoder().encode("#!/bin/sh\necho new-version\n");
    const replaced = replaceExecutable(newBytes, target);
    assert(replaced.endsWith("mybin"), "replaced path points to target");

    const mode = statSync(target).mode & 0o777;
    assert(mode === 0o755, `expected mode 0o755, got 0o${mode.toString(8)}`);

    const out = text(spawnSync(target, []).stdout);
    same(out, "new-version\n", "replaced executable runs new code");

    const entries = readdirSync(dir);
    assert(
      entries.length === 1 && entries[0]! === "mybin",
      `expected only 'mybin' in dir, found: ${entries.join(", ")}`,
    );

    // Symlink target is followed and its real target replaced.
    const link = join(dir, "mybin-link");
    symlinkSync(target, link);
    const v3Bytes = new TextEncoder().encode("#!/bin/sh\necho v3-version\n");
    replaceExecutable(v3Bytes, link);
    same(
      text(spawnSync(link, []).stdout),
      "v3-version\n",
      "symlinked target updated cleanly",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test(
  "checkForUpdate and applyUpdate verify signatures over HTTP and leave target untouched on failure",
  async () => {
    const dir = scratch("fish-updater-http-");
    try {
      const kp = generateKeyPairSync("ed25519");
      const wrongKp = generateKeyPairSync("ed25519");
      const pubPem = kp.publicKey.export({ format: "pem" });

      const oldScript = "#!/bin/sh\necho v1.0.0\n";
      const newScript = "#!/bin/sh\necho v1.2.0\n";
      const newBytes = new TextEncoder().encode(newScript);
      const validSig = signBinaryBytes(newBytes, kp.privateKey);
      const validSha = hash("sha256", newBytes.clone(), "hex");
      const tamperedBytes = new TextEncoder().encode("#!/bin/sh\necho pwned\n");

      const plat = currentPlatform();

      let app = new Router();
      const portBox = shared({ port: new Atomic(0) });
      const portForManifest = portBox.clone();
      const portForTampered = portBox.clone();
      const seenPort = portBox.clone();
      const sigForManifest = validSig.clone();
      const shaForManifest = validSha.clone();
      const sigForTampered = validSig.clone();

      app.get("/manifest.json", async (_req) => {
        const port = portForManifest.port.load();
        const url = `http://127.0.0.1:${String(port)}/bin/v1.2.0`;
        const body = `{"version":"1.2.0","platforms":{${JSON.stringify(plat)}:{"url":${JSON.stringify(url)},"signature":${JSON.stringify(sigForManifest)},"sha256":${JSON.stringify(shaForManifest)}}}}`;
        let h = new Headers();
        h.set("content-type", "application/json");
        return new Response(body, { headers: h });
      });

      app.get("/manifest-tampered.json", async (_req) => {
        const port = portForTampered.port.load();
        const body = JSON.stringify({
          version: "1.2.0",
          url: `http://127.0.0.1:${String(port)}/bin/tampered`,
          signature: sigForTampered,
        });
        let h = new Headers();
        h.set("content-type", "application/json");
        return new Response(body, { headers: h });
      });

      app.get("/bin/v1.2.0", async (_req) => new Response(newBytes.clone()));
      app.get("/bin/tampered", async (_req) => new Response(tamperedBytes.clone()));

      const stop = new AbortController();
      const serverTask = spawn(
        serve(
          {
            port: 0,
            hostname: "127.0.0.1",
            signal: stop.signal,
            onListen: (info) => {
              seenPort.port.store(info.port);
            },
          },
          app.handler(),
        ),
      );
      while (portBox.port.load() === 0) await sleep(1);
      const base = `http://127.0.0.1:${String(portBox.port.load())}`;

      let testErr = "";
      try {
        // 1. Already up to date -> updateAvailable is false.
        const upToDate = await checkForUpdate({
          manifestUrl: `${base}/manifest.json`,
          currentVersion: "1.2.0",
        });
        assert(!upToDate.updateAvailable, "1.2.0 should be up to date");
        same(upToDate.latestVersion, "1.2.0", "latestVersion");

        // 2. Newer available -> updateAvailable is true.
        const available = await checkForUpdate({
          manifestUrl: `${base}/manifest.json`,
          currentVersion: "1.0.0",
        });
        assert(available.updateAvailable, "1.0.0 -> 1.2.0 should have update");
        assert(available.release !== undefined, "release resolved");

        const target = join(dir, "app");
        writeFileSync(target, oldScript);
        chmodSync(target, 0o755);

        // 3. Wrong public key fails and leaves original untouched.
        let wrongKeyCode = "";
        try {
          await applyUpdate({
            manifestUrl: `${base}/manifest.json`,
            currentVersion: "1.0.0",
            publicKey: wrongKp.publicKey,
            targetPath: target,
          });
        } catch (e) {
          if (e instanceof UpdateError) wrongKeyCode = e.code;
        }
        same(wrongKeyCode, "SIGNATURE_INVALID", "wrong key rejected");
        same(readFileSync(target, "utf8"), oldScript, "original untouched after wrong key");

        // 4. Tampered binary fails and leaves original untouched.
        let tamperedCode = "";
        try {
          await applyUpdate({
            manifestUrl: `${base}/manifest-tampered.json`,
            currentVersion: "1.0.0",
            publicKey: pubPem,
            targetPath: target,
          });
        } catch (e) {
          if (e instanceof UpdateError) tamperedCode = e.code;
        }
        same(tamperedCode, "SIGNATURE_INVALID", "tampered binary rejected");
        same(readFileSync(target, "utf8"), oldScript, "original untouched after tampering");

        // 5. Valid signature + SHA-256 replaces binary atomically with mode 0o755.
        const applied = await applyUpdate({
          manifestUrl: `${base}/manifest.json`,
          currentVersion: "1.0.0",
          publicKey: pubPem,
          targetPath: target,
        });
        assert(applied.updated, "valid update applied");
        same(applied.version, "1.2.0", "applied version");
        same(applied.sha256, validSha, "applied sha256");
        same(
          text(spawnSync(target, []).stdout),
          "v1.2.0\n",
          "updated binary executes new version",
        );
        const mode = statSync(target).mode & 0o777;
        assert(mode === 0o755, "updated binary keeps 0o755 permissions");

        // 6. Re-running applyUpdate at 1.2.0 is a no-op.
        const noop = await applyUpdate({
          manifestUrl: `${base}/manifest.json`,
          currentVersion: "1.2.0",
          publicKey: pubPem,
          targetPath: target,
        });
        assert(!noop.updated, "already up to date is a no-op");
      } catch (e) {
        testErr = e.message;
      }
      stop.abort();
      try {
        await serverTask;
      } catch (_e) {}
      if (testErr !== "") assert(false, `unexpected error: ${testErr}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000, leaks: false },
);

test(
  "HTTPS is enforced by default, allowInsecureHttp opts in, and cross-origin downloads strip sensitive headers",
  async () => {
    const dir = scratch("fish-updater-sec-");
    try {
      const kp = generateKeyPairSync("ed25519");
      const pubPem = kp.publicKey.export({ format: "pem" });
      const newBytes = new TextEncoder().encode("#!/bin/sh\necho secure-v2\n");
      const validSig = signBinaryBytes(newBytes, kp.privateKey);

      // 1. Non-HTTPS remote manifest URL is rejected by default.
      let manifestHttpCode = "";
      try {
        await checkForUpdate({
          manifestUrl: "http://example.com/manifest.json",
          currentVersion: "1.0.0",
        });
      } catch (e) {
        if (e instanceof UpdateError) manifestHttpCode = e.code;
      }
      same(
        manifestHttpCode,
        "MANIFEST_INVALID",
        "non-HTTPS remote manifestUrl must be rejected by default",
      );

      // 2. Non-HTTP(S) scheme in parseManifest is rejected.
      let badSchemeCode = "";
      try {
        parseManifest(
          '{"version":"2.0.0","url":"file:///etc/passwd","signature":"sig"}',
        );
      } catch (e) {
        if (e instanceof UpdateError) badSchemeCode = e.code;
      }
      same(
        badSchemeCode,
        "MANIFEST_INVALID",
        "file:// artifact URL in manifest must be rejected",
      );

      // 3. Non-HTTPS remote release.url in applyUpdate is rejected by default.
      let releaseHttpCode = "";
      try {
        await applyUpdate({
          release: {
            version: "2.0.0",
            url: "http://example.com/app-v2",
            signature: validSig,
          },
          currentVersion: "1.0.0",
          publicKey: pubPem,
          targetPath: join(dir, "app"),
        });
      } catch (e) {
        if (e instanceof UpdateError) releaseHttpCode = e.code;
      }
      same(
        releaseHttpCode,
        "MANIFEST_INVALID",
        "non-HTTPS remote release.url must be rejected by default",
      );

      // 4. Non-loopback http://0.0.0.0:1 is rejected by default, and allowInsecureHttp: true
      //    permits it past URL validation (failing only on TCP connect, not MANIFEST_INVALID).
      let nonLoopbackCode = "";
      try {
        await checkForUpdate({
          manifestUrl: "http://0.0.0.0:1/manifest.json",
          currentVersion: "1.0.0",
        });
      } catch (e) {
        if (e instanceof UpdateError) nonLoopbackCode = e.code;
      }
      same(
        nonLoopbackCode,
        "MANIFEST_INVALID",
        "non-loopback http://0.0.0.0 rejected by default",
      );

      let optInErrCode = "";
      try {
        await checkForUpdate({
          manifestUrl: "http://0.0.0.0:1/manifest.json",
          currentVersion: "1.0.0",
          allowInsecureHttp: true,
        });
      } catch (e) {
        if (e instanceof UpdateError) optInErrCode = e.code;
      }
      assert(
        optInErrCode !== "MANIFEST_INVALID",
        "allowInsecureHttp: true must allow non-loopback http:// URLs past validation",
      );

      // 5. Cross-origin download (server A manifest -> server B binary on different port)
      //    forwards Authorization/Cookie to manifestUrl, but strips them on cross-origin download.
      const seenHeaders = shared({
        state: new Lock({
          manifestAuth: "",
          manifestCookie: "",
          downloadAuth: "unset",
          downloadCookie: "unset",
          downloadCustom: "",
        }),
      });
      const portA = shared({ port: new Atomic(0) });
      const portB = shared({ port: new Atomic(0) });
      const portAStore = portA.clone();
      const portBStore = portB.clone();
      const portBForA = portB.clone();
      const hForA = seenHeaders.clone();
      const hForB = seenHeaders.clone();
      const sigForA = validSig.clone();

      let appA = new Router();
      appA.get("/manifest.json", async (req) => {
        const auth = req.headers.get("authorization") ?? "";
        const cookie = req.headers.get("cookie") ?? "";
        hForA.state.update((s) => {
          s.manifestAuth = auth;
          s.manifestCookie = cookie;
        });
        const bPort = portBForA.port.load();
        const body = JSON.stringify({
          version: "2.0.0",
          url: `http://127.0.0.1:${String(bPort)}/bin/v2`,
          signature: sigForA,
        });
        return new Response(body);
      });

      let appB = new Router();
      appB.get("/bin/v2", async (req) => {
        const auth = req.headers.get("authorization") ?? "";
        const cookie = req.headers.get("cookie") ?? "";
        const custom = req.headers.get("x-updater-test") ?? "";
        hForB.state.update((s) => {
          s.downloadAuth = auth;
          s.downloadCookie = cookie;
          s.downloadCustom = custom;
        });
        return new Response(newBytes.clone());
      });

      const stopA = new AbortController();
      const stopB = new AbortController();
      const taskA = spawn(
        serve(
          {
            port: 0,
            hostname: "127.0.0.1",
            signal: stopA.signal,
            onListen: (info) => {
              portAStore.port.store(info.port);
            },
          },
          appA.handler(),
        ),
      );
      const taskB = spawn(
        serve(
          {
            port: 0,
            hostname: "127.0.0.1",
            signal: stopB.signal,
            onListen: (info) => {
              portBStore.port.store(info.port);
            },
          },
          appB.handler(),
        ),
      );
      while (portA.port.load() === 0 || portB.port.load() === 0) await sleep(1);

      let testErr = "";
      try {
        const target = join(dir, "app");
        writeFileSync(target, "#!/bin/sh\necho v1\n");
        chmodSync(target, 0o755);

        let reqHeaders: Record<string, string> = {};
        reqHeaders["Authorization"] = "Bearer secret-token";
        reqHeaders["Cookie"] = "session=abc";
        reqHeaders["X-Updater-Test"] = "keep-me";

        const applied = await applyUpdate({
          manifestUrl: `http://127.0.0.1:${String(portA.port.load())}/manifest.json`,
          currentVersion: "1.0.0",
          publicKey: pubPem,
          targetPath: target,
          headers: reqHeaders,
        });
        assert(applied.updated, "cross-origin loopback update applied");
        const snap = seenHeaders.state.update((s) => ({
          manifestAuth: s.manifestAuth.clone(),
          manifestCookie: s.manifestCookie.clone(),
          downloadAuth: s.downloadAuth.clone(),
          downloadCookie: s.downloadCookie.clone(),
          downloadCustom: s.downloadCustom.clone(),
        }));
        same(
          snap.manifestAuth,
          "Bearer secret-token",
          "manifest request received Authorization",
        );
        same(
          snap.manifestCookie,
          "session=abc",
          "manifest request received Cookie",
        );
        same(
          snap.downloadAuth,
          "",
          "cross-origin download stripped Authorization",
        );
        same(
          snap.downloadCookie,
          "",
          "cross-origin download stripped Cookie",
        );
        same(
          snap.downloadCustom,
          "keep-me",
          "cross-origin download preserved non-sensitive header",
        );
      } catch (e) {
        testErr = e.message;
      }
      stopA.abort();
      stopB.abort();
      try {
        await taskA;
      } catch (_e) {}
      try {
        await taskB;
      } catch (_e) {}
      if (testErr !== "") assert(false, `unexpected error: ${testErr}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000, leaks: false },
);

test("CLI flags, std:updater registration, and capabilities are wired", () => {
  const buildFlags = flagsOf("build");
  assert(buildFlags.includes("--sign"), "build flags include --sign");
  assert(buildFlags.includes("--sign-out"), "build flags include --sign-out");
  assert(usageOf("build").includes("--sign"), "build usage documents --sign");

  assert(STD_MODULES["updater"] !== undefined, "STD_MODULES registers updater");
  assert(STD_ONLY.has("updater"), "STD_ONLY includes updater");

  const checkNeeds = moduleNeeds("updater", "checkForUpdate");
  assert(
    checkNeeds !== undefined && checkNeeds.length === 1 && checkNeeds[0]! === "net",
    "checkForUpdate requires net",
  );
  const replaceNeeds = moduleNeeds("updater", "replaceExecutable");
  assert(
    replaceNeeds !== undefined && replaceNeeds.length === 1 && replaceNeeds[0]! === "fs",
    "replaceExecutable requires fs",
  );
  const applyNeeds = moduleNeeds("updater", "applyUpdate");
  assert(
    applyNeeds !== undefined &&
      applyNeeds.includes("fs") &&
      applyNeeds.includes("net"),
    "applyUpdate requires fs and net",
  );
  const verifyNeeds = moduleNeeds("updater", "verifyArtifact");
  assert(
    verifyNeeds !== undefined && verifyNeeds.length === 0,
    "verifyArtifact requires no capabilities",
  );
});
