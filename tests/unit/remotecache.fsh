// Unit tests for the shared remote golden build cache: packing, Ed25519 signing, verification,
// HTTP hydration, tamper/traversal rejection, offline mode, and fallback on unreachable servers.
import { generateKeyPairSync } from "std:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { createServerAsync } from "std:http";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { keptBuild } from "../goldencache.fsh";
import {
  fetchMissingEntries,
  MANIFEST_FILE,
  MAX_BLOB_BYTES,
  MAX_SIGNATURE_BYTES,
  publishCacheBundle,
  remoteScopePath,
  SIGNATURE_FILE,
  signManifest,
  validateRemoteUrl,
  verifyManifest,
  type CacheManifest,
  type CacheMeta,
} from "../remotecache.fsh";

const META: CacheMeta = {
  generation: "0123456789abcdef0123456789abcdef",
  target: "darwin-arm64",
  release: false,
};

const KEY_A = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const KEY_B = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

function makeKeyPair(): { pubPem: string; privPem: string } {
  const pair = generateKeyPairSync("ed25519");
  return {
    pubPem: pair.publicKey.export({ format: "pem" }),
    privPem: pair.privateKey.export({ format: "pem" }),
  };
}

function seedCacheEntry(
  cacheDir: string,
  key: string,
  binName: string,
  binContent: string,
  stdout: string,
): void throws IoError {
  const entryDir = join(cacheDir, key);
  mkdirSync(entryDir, { recursive: true });
  const binPath = join(entryDir, binName);
  writeFileSync(binPath, binContent);
  chmodSync(binPath, 0o755);
  writeFileSync(
    join(entryDir, "result.json"),
    JSON.stringify({ stdout, stderr: "", exitCode: 0 }),
  );
}

type TestServer = {
  baseUrl: string;
  requests: shared<{ count: Atomic<i64>; paths: Lock<string[]> }>;
  stopCtrl: AbortController;
  task: JoinHandle<void>;
};

async function stopServer(srv: TestServer): Promise<void> {
  srv.stopCtrl.abort();
  try {
    await srv.task.join();
  } catch (_e) {}
}

async function startBundleServer(rootDir: string): Promise<TestServer> {
  const requests = shared({
    count: new Atomic<i64>(0),
    paths: new Lock<string[]>([]),
  });
  const reqForServer = requests.clone();
  const root = rootDir.clone();

  const server = createServerAsync(async (req, res) => {
    try {
      const urlPath = req.url;
      reqForServer.count.add(1);
      reqForServer.paths.update((list) => {
        list.push(urlPath.clone());
      });
      const rel = urlPath.startsWith("/") ? urlPath.slice(1) : urlPath;
      if (rel === "" || rel.includes("..")) {
        res.writeHead(400);
        res.end("bad path");
        return;
      }
      const full = join(root, rel);
      if (!existsSync(full)) {
        res.writeHead(404);
        res.end("not found");
        return;
      }
      const data = readFileSync(full);
      res.writeHead(200);
      res.end(data);
    } catch (_e) {
      try {
        res.writeHead(500);
        res.end("read error");
      } catch (_e2) {}
    }
  });

  const stopCtrl = new AbortController();
  const stopForServer = stopCtrl.clone();
  const found = shared({ port: new Atomic<i64>(0) });
  const seen = found.clone();
  const task = spawn(async () => {
    try {
      await server.listen(
        { port: 0, host: "127.0.0.1", signal: stopForServer.signal },
        (addr) => {
          seen.port.store(addr.port);
        },
      );
    } catch (_e) {}
  });
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();

  return {
    baseUrl: `http://127.0.0.1:${port}`,
    requests,
    stopCtrl,
    task,
  };
}

test("URL validation allows https and loopback http, rejecting plain remote http, file://, and credentials", () => {
  assert(
    validateRemoteUrl("https://cache.fishlang.dev/goldens") === "",
    "https URL is valid",
  );
  assert(
    validateRemoteUrl("http://127.0.0.1:8080/cache") === "",
    "loopback IPv4 http is valid",
  );
  assert(
    validateRemoteUrl("http://localhost:9000") === "",
    "localhost http is valid",
  );
  assert(
    validateRemoteUrl("http://[::1]:9000") === "",
    "loopback IPv6 http is valid",
  );
  assert(
    validateRemoteUrl("http://example.com/cache") !== "",
    "non-loopback http is rejected",
  );
  assert(
    validateRemoteUrl("http://localhost.evil.com/cache") !== "",
    "localhost prefix spoof is rejected",
  );
  assert(
    validateRemoteUrl("file:///tmp/cache") !== "",
    "file:// is rejected by default",
  );
  assert(
    validateRemoteUrl("file:///tmp/cache", true) === "",
    "file:// is allowed when explicitly enabled",
  );
  assert(
    validateRemoteUrl("https://user:pass@cache.fishlang.dev") !== "",
    "embedded credentials are rejected",
  );
  assert(
    validateRemoteUrl("https://cache.fishlang.dev/goldens?token=1") !== "",
    "query strings are rejected",
  );
});

test("pack, sign, verify, and hydrate round-trip against a local HTTP server", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-rt-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    const devCache = join(dir, "dev-cache");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "#!/bin/sh\necho a\n", "ok-a\n");
    seedCacheEntry(srcCache, KEY_B, "prog_b", "#!/bin/sh\necho b\n", "ok-b\n");

    const keys = makeKeyPair();
    const published = publishCacheBundle(
      srcCache,
      bundleDir,
      META,
      keys.privPem,
    );
    assert(published.entryCount === 2, "published 2 entries");
    assert(published.blobCount === 4, "published 4 unique blobs");

    const srv = await startBundleServer(bundleDir);
    let err = "";
    try {
      const res = await fetchMissingEntries(
        devCache,
        srv.baseUrl,
        META.clone(),
        keys.pubPem,
      );
      assert(res.error === "", `unexpected error: ${res.error}`);
      assert(!res.offline, "not offline");
      assert(res.fetched === 2, `expected 2 fetched, got ${res.fetched}`);
      assert(res.skipped === 0, `expected 0 skipped, got ${res.skipped}`);
      assert(res.rejected === 0, `expected 0 rejected, got ${res.rejected}`);

      const binA = join(devCache, KEY_A, "prog_a");
      assert(existsSync(binA), "binary A exists");
      assert(
        readFileSync(binA, "utf8") === "#!/bin/sh\necho a\n",
        "binary A contents match",
      );
      const stA = statSync(binA);
      assert((stA.mode & 0o777) === 0o755, "binary A is executable (0755)");

      const backA = keptBuild(join(devCache, KEY_A));
      assert(
        backA !== undefined && backA!.stdout === "ok-a\n",
        "keptBuild reads hydrated result.json",
      );
    } catch (e) {
      err = e.message;
    }
    await stopServer(srv);
    if (err !== "") assert(false, err);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("already-present local entries are skipped and not re-downloaded", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-skip-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    const devCache = join(dir, "dev-cache");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "bin-a", "a");
    seedCacheEntry(srcCache, KEY_B, "prog_b", "bin-b", "b");
    // Pre-populate KEY_A locally with a marker so we verify it is untouched.
    seedCacheEntry(devCache, KEY_A, "prog_a", "local-a", "local-a-out");

    const keys = makeKeyPair();
    publishCacheBundle(srcCache, bundleDir, META, keys.privPem);

    const srv = await startBundleServer(bundleDir);
    let err = "";
    try {
      const res = await fetchMissingEntries(
        devCache,
        srv.baseUrl,
        META.clone(),
        keys.pubPem,
      );
      assert(res.error === "", `unexpected error: ${res.error}`);
      assert(res.fetched === 1, `expected 1 fetched, got ${res.fetched}`);
      assert(res.skipped === 1, `expected 1 skipped, got ${res.skipped}`);
      assert(
        readFileSync(join(devCache, KEY_A, "prog_a"), "utf8") === "local-a",
        "existing entry was not overwritten",
      );
      assert(
        readFileSync(join(devCache, KEY_B, "prog_b"), "utf8") === "bin-b",
        "missing entry was hydrated",
      );
      // 1 manifest + 1 signature + 2 blobs for KEY_B = 4 requests total.
      assert(
        srv.requests.count.load() === 4,
        `expected 4 requests, got ${srv.requests.count.load()}`,
      );
    } catch (e) {
      err = e.message;
    }
    await stopServer(srv);
    if (err !== "") assert(false, err);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("offline mode skips fetching completely with zero requests to the server", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-offline-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    const devCache = join(dir, "dev-cache");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "bin-a", "a");

    const keys = makeKeyPair();
    publishCacheBundle(srcCache, bundleDir, META, keys.privPem);

    const srv = await startBundleServer(bundleDir);
    const res = await fetchMissingEntries(
      devCache,
      srv.baseUrl,
      META.clone(),
      keys.pubPem,
      { offline: true },
    );
    const reqCount = srv.requests.count.load();
    await stopServer(srv);
    assert(res.offline, "reported offline");
    assert(res.fetched === 0, "fetched 0 entries");
    assert(res.error === "", "no error under offline");
    assert(reqCount === 0, `expected 0 HTTP requests, got ${reqCount}`);
    assert(!existsSync(join(devCache, KEY_A)), "nothing written to cache");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("tampered manifest, wrong signature, and missing public key are rejected", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-tamper-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "bin-a", "a");

    const keys = makeKeyPair();
    const otherKeys = makeKeyPair();
    const published = publishCacheBundle(
      srcCache,
      bundleDir,
      META,
      keys.privPem,
    );

    const srv = await startBundleServer(bundleDir);
    let err = "";
    try {
      // Wrong public key is rejected.
      const wrongKeyCache = join(dir, "wrong-key");
      const wrongKeyRes = await fetchMissingEntries(
        wrongKeyCache,
        srv.baseUrl,
        META.clone(),
        otherKeys.pubPem,
      );
      assert(wrongKeyRes.error !== "", "wrong public key rejected");
      assert(wrongKeyRes.fetched === 0, "nothing fetched with wrong key");
      assert(!existsSync(join(wrongKeyCache, KEY_A)), "entry not created");

      // Missing public key is rejected without contacting server.
      const noKeyCache = join(dir, "no-key");
      const noKeyRes = await fetchMissingEntries(
        noKeyCache,
        srv.baseUrl,
        META.clone(),
        "",
      );
      assert(noKeyRes.error !== "", "missing public key rejected");
      assert(noKeyRes.fetched === 0, "nothing fetched without key");

      // Tamper with manifest.json on disk without re-signing.
      const rawManifest = readFileSync(published.manifestPath, "utf8");
      writeFileSync(published.manifestPath, `${rawManifest} `);
      const tamperedCache = join(dir, "tampered");
      const tamperedRes = await fetchMissingEntries(
        tamperedCache,
        srv.baseUrl,
        META.clone(),
        keys.pubPem,
      );
      assert(tamperedRes.error !== "", "tampered manifest rejected");
      assert(tamperedRes.rejected === 1, "counted manifest rejection");
      assert(
        tamperedRes.fetched === 0,
        "nothing fetched for tampered manifest",
      );
      assert(!existsSync(join(tamperedCache, KEY_A)), "entry not created");
    } catch (e) {
      err = e.message;
    }
    await stopServer(srv);
    if (err !== "") assert(false, err);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("tampered binary blob hash is rejected and leaves no partial entry", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-blob-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    const devCache = join(dir, "dev-cache");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "good-binary-bytes", "ok");

    const keys = makeKeyPair();
    const published = publishCacheBundle(
      srcCache,
      bundleDir,
      META,
      keys.privPem,
    );
    const binFile = published.manifest.entries[0]!.files.find(
      (f) => f.name === "prog_a",
    )!;
    // Corrupt the blob with same length so size matches but SHA-256 differs.
    const blobPath = join(published.scopeDir, "blobs", binFile.sha256);
    writeFileSync(blobPath, "evil-binary-bytes");

    const srv = await startBundleServer(bundleDir);
    const res = await fetchMissingEntries(
      devCache,
      srv.baseUrl,
      META.clone(),
      keys.pubPem,
    );
    await stopServer(srv);
    assert(res.error === "", `manifest verified cleanly: ${res.error}`);
    assert(res.fetched === 0, "tampered entry was not accepted");
    assert(res.rejected === 1, "tampered entry was counted as rejected");
    assert(!existsSync(join(devCache, KEY_A)), "no partial entry kept");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("wrong generation, target, release mode, and path traversal entries are rejected even when signed", () => {
  try {
    const keys = makeKeyPair();
    const validSha =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    const baseManifest: CacheManifest = {
      version: 1,
      generation: META.generation,
      target: META.target,
      release: META.release,
      entries: [
        {
          key: KEY_A,
          files: [
            {
              name: "result.json",
              sha256: validSha,
              size: 10,
              executable: false,
            },
          ],
        },
      ],
    };
    const baseJson = JSON.stringify(baseManifest);
    const baseSig = signManifest(baseJson, keys.privPem);

    // Wrong generation
    const wrongGen = verifyManifest(
      baseJson,
      baseSig,
      { ...META, generation: "fedcba9876543210fedcba9876543210" },
      keys.pubPem,
    );
    assert(!wrongGen.ok, "wrong generation rejected");

    // Wrong target
    const wrongTarget = verifyManifest(
      baseJson,
      baseSig,
      { ...META, target: "linux-x64" },
      keys.pubPem,
    );
    assert(!wrongTarget.ok, "wrong target rejected");

    // Wrong release mode
    const wrongRelease = verifyManifest(
      baseJson,
      baseSig,
      { ...META, release: true },
      keys.pubPem,
    );
    assert(!wrongRelease.ok, "wrong release mode rejected");

    // Path traversal in entry key (`../evil`), even with a valid signature
    const traversalKey: CacheManifest = {
      ...baseManifest,
      entries: [
        {
          key: "../evil",
          files: [
            {
              name: "result.json",
              sha256: validSha,
              size: 10,
              executable: false,
            },
          ],
        },
      ],
    };
    const tkJson = JSON.stringify(traversalKey);
    const tkSig = signManifest(tkJson, keys.privPem);
    const tkRes = verifyManifest(tkJson, tkSig, META, keys.pubPem);
    assert(!tkRes.ok, "path traversal entry key rejected");

    // Path traversal in filename (`../pwn`), even with a valid signature
    const traversalFile: CacheManifest = {
      ...baseManifest,
      entries: [
        {
          key: KEY_A,
          files: [
            {
              name: "result.json",
              sha256: validSha,
              size: 10,
              executable: false,
            },
            { name: "../pwn", sha256: validSha, size: 10, executable: true },
          ],
        },
      ],
    };
    const tfJson = JSON.stringify(traversalFile);
    const tfSig = signManifest(tfJson, keys.privPem);
    const tfRes = verifyManifest(tfJson, tfSig, META, keys.pubPem);
    assert(!tfRes.ok, "path traversal filename rejected");
  } catch (e) {
    assert(false, e.message);
  }
});

test("unreachable server falls back cleanly without crashing", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-down-"));
    const devCache = join(dir, "dev-cache");
    const keys = makeKeyPair();
    // Port 1 on loopback is unreachable (connection refused).
    const res = await fetchMissingEntries(
      devCache,
      "http://127.0.0.1:1",
      META.clone(),
      keys.pubPem,
      { timeoutMs: 2000 },
    );
    assert(res.fetched === 0, "fetched 0 from unreachable server");
    assert(res.error !== "", "reported connection error cleanly");
    assert(!res.offline, "not offline");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("remoteScopePath formats generation, target, and mode cleanly", () => {
  try {
    assert(
      remoteScopePath(META) === `${META.generation}/${META.target}/debug`,
      "debug scope path",
    );
    assert(
      remoteScopePath({ ...META, release: true }) ===
        `${META.generation}/${META.target}/release`,
      "release scope path",
    );
    assert(MANIFEST_FILE === "manifest.json", "manifest filename");
    assert(SIGNATURE_FILE === "manifest.sig", "signature filename");
  } catch (e) {
    assert(false, e.message);
  }
});

test("HTTP 302 redirect responses are rejected without following", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-redir-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    const devCache = join(dir, "dev-cache");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "bin-a", "a");

    const keys = makeKeyPair();
    publishCacheBundle(srcCache, bundleDir, META, keys.privPem);

    const targetSrv = await startBundleServer(bundleDir);
    const targetBase = targetSrv.baseUrl.clone();

    const redirectServer = createServerAsync(async (req, res) => {
      try {
        res.setHeader("Location", `${targetBase}${req.url}`);
        res.writeHead(302);
        res.end();
      } catch (_e) {}
    });
    const stopCtrl = new AbortController();
    const stopForServer = stopCtrl.clone();
    const found = shared({ port: new Atomic<i64>(0) });
    const seen = found.clone();
    const task = spawn(async () => {
      try {
        await redirectServer.listen(
          { port: 0, host: "127.0.0.1", signal: stopForServer.signal },
          (addr) => {
            seen.port.store(addr.port);
          },
        );
      } catch (_e) {}
    });
    while (found.port.load() === 0) await sleep(1);
    const redirUrl = `http://127.0.0.1:${found.port.load()}`;

    const res = await fetchMissingEntries(
      devCache,
      redirUrl,
      META.clone(),
      keys.pubPem,
    );
    const targetHits = targetSrv.requests.count.load();

    stopCtrl.abort();
    try {
      await task.join();
    } catch (_e) {}
    await stopServer(targetSrv);

    assert(res.error !== "", "302 redirect was rejected");
    assert(res.fetched === 0, "nothing fetched across redirect");
    assert(targetHits === 0, "redirect target was never contacted");
    assert(!existsSync(join(devCache, KEY_A)), "no entry written");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("oversized signature, oversized blob, and oversized manifest file size are rejected", async () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-size-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "small", "ok");

    const keys = makeKeyPair();
    const published = publishCacheBundle(
      srcCache,
      bundleDir,
      META,
      keys.privPem,
    );

    // 1. Oversized blob (larger than manifest's declared file.size) is rejected by maxResponseBytes.
    const binFile = published.manifest.entries[0]!.files.find(
      (f) => f.name === "prog_a",
    )!;
    const blobPath = join(published.scopeDir, "blobs", binFile.sha256);
    writeFileSync(blobPath, "x".repeat(4096));

    const srv = await startBundleServer(bundleDir);
    const blobCache = join(dir, "blob-oversize");
    const blobRes = await fetchMissingEntries(
      blobCache,
      srv.baseUrl,
      META.clone(),
      keys.pubPem,
    );
    assert(blobRes.fetched === 0, "oversized blob was not accepted");
    assert(blobRes.rejected === 1, "oversized blob counted as rejected");
    assert(
      !existsSync(join(blobCache, KEY_A)),
      "no entry written for oversized blob",
    );

    // 2. Oversized manifest.sig (> MAX_SIGNATURE_BYTES) is rejected.
    writeFileSync(
      published.signaturePath,
      "A".repeat((MAX_SIGNATURE_BYTES + 256) as usize),
    );
    const sigCache = join(dir, "sig-oversize");
    const sigRes = await fetchMissingEntries(
      sigCache,
      srv.baseUrl,
      META.clone(),
      keys.pubPem,
    );
    await stopServer(srv);
    assert(sigRes.error !== "", "oversized signature was rejected");
    assert(sigRes.fetched === 0, "nothing fetched for oversized signature");

    // 3. Manifest declaring a file larger than MAX_BLOB_BYTES is rejected even if signed.
    const hugeSha =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    const hugeManifest: CacheManifest = {
      version: 1,
      generation: META.generation,
      target: META.target,
      release: META.release,
      entries: [
        {
          key: KEY_A,
          files: [
            {
              name: "result.json",
              sha256: hugeSha,
              size: 10,
              executable: false,
            },
            {
              name: "huge_bin",
              sha256: hugeSha,
              size: MAX_BLOB_BYTES + 1,
              executable: true,
            },
          ],
        },
      ],
    };
    const hugeJson = JSON.stringify(hugeManifest);
    const hugeSig = signManifest(hugeJson, keys.privPem);
    const hugeCheck = verifyManifest(hugeJson, hugeSig, META, keys.pubPem);
    assert(!hugeCheck.ok, "manifest with file > MAX_BLOB_BYTES is rejected");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("publishCacheBundle skips symlinks inside the cache directory", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-remotecache-symlink-"));
    const srcCache = join(dir, "ci-cache");
    const bundleDir = join(dir, "bundle");
    const outsideSecret = join(dir, "outside-secret.txt");
    writeFileSync(outsideSecret, "secret-data");
    seedCacheEntry(srcCache, KEY_A, "prog_a", "bin-a", "ok");
    symlinkSync(outsideSecret, join(srcCache, KEY_A, "linked_secret"));

    const keys = makeKeyPair();
    const published = publishCacheBundle(
      srcCache,
      bundleDir,
      META,
      keys.privPem,
    );
    assert(published.entryCount === 1, "one entry published");
    const names = published.manifest.entries[0]!.files.map((f) => f.name);
    assert(!names.includes("linked_secret"), "symlinked file was not packed");
    assert(names.includes("prog_a"), "regular binary was packed");
    assert(names.includes("result.json"), "result.json was packed");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});
