// Unit tests for private registry authentication: origin matching, 0600 credentials storage,
// CI environment variable overrides, redirect Authorization stripping, and secret redaction.
import { spawn, spawnSync, type ChildProcess } from "std:child_process";
import { createHash } from "std:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { platform } from "std:os";
import { join } from "std:path";
import { gzipSync } from "std:zlib";
import {
  checkCredentialsPermissions,
  envVarNamesForOrigin,
  fetchWithAuth,
  parseRegistryOrigin,
  redactSecret,
  registryOrigin,
  removeRegistryToken,
  resolveRedirectUrl,
  resolveRegistryToken,
  sameOrigin,
  sanitizeUrl,
  saveRegistryToken,
} from "../../src/registry_auth.fsh";
import { openIndex } from "../../src/registry_index.fsh";
import { resolvePackages, unpacked } from "../../src/dependencies.fsh";
import { tar } from "../../src/tar.fsh";
import { freePort, removed, same, scratch, text } from "./support.fsh";

test("origin normalization, sameOrigin, sanitizeUrl, and redirect resolution", () => {
  same(
    registryOrigin("sparse+https://Registry.Example.COM:443/index/") ?? "",
    "https://registry.example.com",
    "strips sparse+, default 443 port, path, and lowercases host",
  );
  same(
    registryOrigin("http://127.0.0.1:80/index") ?? "",
    "http://127.0.0.1",
    "strips default http port 80",
  );
  same(
    registryOrigin("http://127.0.0.1:8080/index") ?? "",
    "http://127.0.0.1:8080",
    "preserves non-default port",
  );
  same(
    registryOrigin("registry.internal.dev") ?? "",
    "https://registry.internal.dev",
    "bare host defaults to https",
  );
  same(
    registryOrigin("https://user:supersecret@reg.example.com/index") ?? "",
    "https://reg.example.com",
    "strips userinfo from origin",
  );
  assert(
    parseRegistryOrigin("-evil") === undefined,
    "rejects leading dash",
  );
  assert(
    parseRegistryOrigin("https://attacker.example\\@reg.example.com/steal") ===
      undefined,
    "rejects backslash authority parser differential",
  );
  assert(
    !sameOrigin(
      "https://attacker.example\\@reg.example.com/steal",
      "https://reg.example.com",
    ),
    "backslash authority never matches target origin",
  );

  assert(
    sameOrigin(
      "sparse+https://reg.example.com:443/index",
      "https://reg.example.com/api/v1/packages/a/1.0.0/download",
    ),
    "same origin matches across paths and default port",
  );
  assert(
    !sameOrigin("http://127.0.0.1:8001/a", "http://127.0.0.1:8002/a"),
    "different port is not same origin",
  );
  assert(
    !sameOrigin("https://reg.example.com/a", "http://reg.example.com/a"),
    "different scheme is not same origin",
  );
  assert(
    !sameOrigin("https://reg.example.com/a", "https://cdn.example.com/a"),
    "different host is not same origin",
  );

  same(
    sanitizeUrl("sparse+https://alice:tok123@reg.example.com/index"),
    "sparse+https://reg.example.com/index",
    "sanitizeUrl strips credentials",
  );
  same(
    resolveRedirectUrl("https://reg.example.com/api/v1/pkg", "/storage/a.tgz") ?? "",
    "https://reg.example.com/storage/a.tgz",
    "root-relative redirect",
  );
  same(
    resolveRedirectUrl("https://reg.example.com/api/v1/pkg", "v2/pkg") ?? "",
    "https://reg.example.com/api/v1/v2/pkg",
    "relative redirect",
  );
  same(
    resolveRedirectUrl("https://reg.example.com/api/v1/pkg", "//cdn.other.test/a.tgz") ?? "",
    "https://cdn.other.test/a.tgz",
    "protocol-relative redirect",
  );
  same(
    envVarNamesForOrigin("http://127.0.0.1:8080").join(","),
    "FISH_REGISTRY_TOKEN_127_0_0_1_8080,FISH_REGISTRY_TOKEN_127_0_0_1",
    "host+port and host env var names",
  );
});

test("credentials file uses 0600 permissions, scopes tokens by origin, and refuses world/group-readable files", () => {
  const dir = scratch("fish-cred-perms-");
  const credFile = join(dir, "cfg", "credentials.json");
  const prevCred = process.env.FISH_CREDENTIALS_FILE;
  const prevNoKc = process.env.FISH_NO_KEYCHAIN;
  const prevTok = process.env.FISH_REGISTRY_TOKEN;
  process.env.FISH_CREDENTIALS_FILE = credFile;
  process.env.FISH_NO_KEYCHAIN = "1";
  delete process.env.FISH_REGISTRY_TOKEN;
  try {
    const tokenA = "tok_private_alpha_999";
    const tokenB = "tok_private_beta_888";
    const savedA = saveRegistryToken(
      "sparse+https://reg-a.example.test/index",
      tokenA,
      false,
    );
    same(savedA.origin, "https://reg-a.example.test", "normalized origin A");
    same(savedA.storage, credFile, "saved to credentials file");

    saveRegistryToken("http://127.0.0.1:4321/index", tokenB, false);

    if (platform() !== "win32") {
      const fileMode = statSync(credFile).mode & 0o777;
      const dirMode = statSync(join(dir, "cfg")).mode & 0o777;
      assert(fileMode === 0o600, `expected 0600 credentials file, got ${fileMode}`);
      assert(dirMode === 0o700, `expected 0700 parent dir, got ${dirMode}`);
    }

    // Exact origin matches return the right token; other hosts/ports/schemes get undefined.
    same(
      resolveRegistryToken(
        "https://reg-a.example.test/api/v1/packages/foo/1.0.0/download",
        "sparse+https://reg-a.example.test/index",
        false,
      ) ?? "",
      tokenA,
      "matches origin A",
    );
    same(
      resolveRegistryToken(
        "http://127.0.0.1:4321/index/config.json",
        "sparse+http://127.0.0.1:4321/index",
        false,
      ) ?? "",
      tokenB,
      "matches origin B",
    );
    assert(
      resolveRegistryToken(
        "https://other.example.test/pkg.tgz",
        "sparse+https://reg-a.example.test/index",
        false,
      ) === undefined,
      "does not send token A to different host",
    );
    assert(
      resolveRegistryToken(
        "http://127.0.0.1:4322/index/config.json",
        "sparse+http://127.0.0.1:4321/index",
        false,
      ) === undefined,
      "does not send token B to different port",
    );

    // Overly permissive file permissions must be refused without leaking the token.
    if (platform() !== "win32") {
      chmodSync(credFile, 0o644);
      let refusedMsg = "";
      try {
        checkCredentialsPermissions(credFile);
      } catch (e) {
        refusedMsg = (e as { message: string }).message;
      }
      assert(
        refusedMsg.includes("chmod 600") && refusedMsg.includes("0644"),
        `expected permission refusal, got: ${refusedMsg}`,
      );
      assert(
        !refusedMsg.includes(tokenA) && !refusedMsg.includes(tokenB),
        "permission error must not contain tokens",
      );

      let readRefused = "";
      try {
        resolveRegistryToken(
          "https://reg-a.example.test/index/config.json",
          "sparse+https://reg-a.example.test/index",
          false,
        );
      } catch (e) {
        readRefused = (e as { message: string }).message;
      }
      assert(
        readRefused.includes("chmod 600"),
        `resolveRegistryToken must refuse 0644 file, got: ${readRefused}`,
      );
      chmodSync(credFile, 0o600);

      // Symlink credentials files must be refused even when their target is 0600.
      const linkPath = join(dir, "cfg", "credentials-link.json");
      symlinkSync(credFile, linkPath);
      let symlinkRefused = "";
      try {
        checkCredentialsPermissions(linkPath);
      } catch (e) {
        symlinkRefused = (e as { message: string }).message;
      }
      assert(
        symlinkRefused.includes("symbolic link"),
        `expected symlink refusal, got: ${symlinkRefused}`,
      );
      process.env.FISH_CREDENTIALS_FILE = linkPath;
      let resolveLinkRefused = "";
      try {
        resolveRegistryToken(
          "https://reg-a.example.test/index/config.json",
          "sparse+https://reg-a.example.test/index",
          false,
        );
      } catch (e) {
        resolveLinkRefused = (e as { message: string }).message;
      }
      assert(
        resolveLinkRefused.includes("symbolic link"),
        `resolveRegistryToken must refuse symlink credentials file, got: ${resolveLinkRefused}`,
      );
      assert(
        !resolveLinkRefused.includes(tokenA) &&
          !resolveLinkRefused.includes(tokenB),
        "symlink error must not leak tokens",
      );
      process.env.FISH_CREDENTIALS_FILE = credFile;
    }

    // Logout removes the stored token for that origin only.
    const removedA = removeRegistryToken("https://reg-a.example.test", false);
    assert(removedA.removed, "removed origin A");
    assert(
      resolveRegistryToken(
        "https://reg-a.example.test/index/config.json",
        "sparse+https://reg-a.example.test/index",
        false,
      ) === undefined,
      "token A gone after logout",
    );
    same(
      resolveRegistryToken(
        "http://127.0.0.1:4321/index/config.json",
        "sparse+http://127.0.0.1:4321/index",
        false,
      ) ?? "",
      tokenB,
      "token B still present",
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    if (prevCred === undefined) delete process.env.FISH_CREDENTIALS_FILE;
    else process.env.FISH_CREDENTIALS_FILE = prevCred;
    if (prevNoKc === undefined) delete process.env.FISH_NO_KEYCHAIN;
    else process.env.FISH_NO_KEYCHAIN = prevNoKc;
    if (prevTok === undefined) delete process.env.FISH_REGISTRY_TOKEN;
    else process.env.FISH_REGISTRY_TOKEN = prevTok;
    removed(dir);
  }
});

test("CI environment variables override stored tokens and still respect origin boundaries", () => {
  const dir = scratch("fish-cred-env-");
  const credFile = join(dir, "credentials.json");
  const prevCred = process.env.FISH_CREDENTIALS_FILE;
  const prevNoKc = process.env.FISH_NO_KEYCHAIN;
  const prevTok = process.env.FISH_REGISTRY_TOKEN;
  const prevHostTok = process.env.FISH_REGISTRY_TOKEN_PKG_CORP_TEST;
  process.env.FISH_CREDENTIALS_FILE = credFile;
  process.env.FISH_NO_KEYCHAIN = "1";
  try {
    saveRegistryToken("https://pkg.corp.test", "file_token_111", false);

    // Generic FISH_REGISTRY_TOKEN overrides file token for matching origin.
    process.env.FISH_REGISTRY_TOKEN = "ci_generic_token_222";
    delete process.env.FISH_REGISTRY_TOKEN_PKG_CORP_TEST;
    same(
      resolveRegistryToken(
        "https://pkg.corp.test/index/config.json",
        "sparse+https://pkg.corp.test/index",
        false,
      ) ?? "",
      "ci_generic_token_222",
      "FISH_REGISTRY_TOKEN overrides credentials file",
    );
    // Even with FISH_REGISTRY_TOKEN set, a cross-origin request gets NO token.
    assert(
      resolveRegistryToken(
        "https://external-cdn.test/archive.tar.gz",
        "sparse+https://pkg.corp.test/index",
        false,
      ) === undefined,
      "FISH_REGISTRY_TOKEN is never sent to a different origin",
    );

    // Host-specific env var overrides generic FISH_REGISTRY_TOKEN.
    process.env.FISH_REGISTRY_TOKEN_PKG_CORP_TEST = "ci_host_token_333";
    same(
      resolveRegistryToken(
        "https://pkg.corp.test/index/config.json",
        "sparse+https://pkg.corp.test/index",
        false,
      ) ?? "",
      "ci_host_token_333",
      "host-specific env var overrides generic FISH_REGISTRY_TOKEN",
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    if (prevCred === undefined) delete process.env.FISH_CREDENTIALS_FILE;
    else process.env.FISH_CREDENTIALS_FILE = prevCred;
    if (prevNoKc === undefined) delete process.env.FISH_NO_KEYCHAIN;
    else process.env.FISH_NO_KEYCHAIN = prevNoKc;
    if (prevTok === undefined) delete process.env.FISH_REGISTRY_TOKEN;
    else process.env.FISH_REGISTRY_TOKEN = prevTok;
    if (prevHostTok === undefined)
      delete process.env.FISH_REGISTRY_TOKEN_PKG_CORP_TEST;
    else process.env.FISH_REGISTRY_TOKEN_PKG_CORP_TEST = prevHostTok;
    removed(dir);
  }
});

test("redactSecret strips literal tokens and Authorization headers from errors", () => {
  const secret = "fsh_super_secret_token_xyz789";
  const raw = `request failed with Authorization: Bearer ${secret} while using ${secret}`;
  const clean = redactSecret(raw, secret);
  assert(!clean.includes(secret), `secret leaked: ${clean}`);
  assert(
    clean.includes("[REDACTED]"),
    `expected [REDACTED] placeholder: ${clean}`,
  );
});

const PY_SERVER = String.raw`
import http.server
import json
import sys
import threading

port_a = int(sys.argv[1])
port_b = int(sys.argv[2])
secret = sys.argv[3]
tarball_path = sys.argv[4]
sha256_hex = sys.argv[5]
log_path = sys.argv[6]

with open(tarball_path, "rb") as f:
    tarball_bytes = f.read()

log_lock = threading.Lock()
def record(tag, path, auth):
    with log_lock:
        with open(log_path, "a") as f:
            f.write(f"{tag} {path} auth={auth or 'NONE'}\n")

class HandlerA(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass
    def do_GET(self):
        auth = self.headers.get("Authorization")
        record("A", self.path, auth)
        expected = f"Bearer {secret}"
        if self.path == "/health":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")
            return
        if self.path == "/redirect-same":
            self.send_response(302)
            self.send_header("Location", "/echo-auth")
            self.end_headers()
            return
        if self.path == "/redirect-cross":
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{port_b}/echo-auth")
            self.end_headers()
            return
        if self.path == "/redirect-bounce":
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{port_b}/bounce-back")
            self.end_headers()
            return
        if self.path == "/echo-auth":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(f"A:{auth or 'NONE'}".encode())
            return
        if self.path == "/index/config.json":
            if auth != expected:
                self.send_response(401)
                self.end_headers()
                self.wfile.write(b"unauthorized")
                return
            body = json.dumps({
                "dl": f"http://127.0.0.1:{port_a}/api/v1/packages/{{name}}/{{version}}/download"
            }).encode()
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path == "/index/gr/greet":
            if auth != expected:
                self.send_response(401)
                self.end_headers()
                return
            line = json.dumps({
                "schemaVersion": 2,
                "name": "greet",
                "version": "1.0.0",
                "dependencies": {},
                "sha256": sha256_hex,
                "yanked": False,
                "unsafe": False,
            }) + "\n"
            self.send_response(200)
            self.end_headers()
            self.wfile.write(line.encode())
            return
        if self.path == "/index/advisories/gr/greet":
            self.send_response(404)
            self.end_headers()
            return
        if self.path == "/api/v1/packages/greet/1.0.0/download":
            if auth != expected:
                self.send_response(401)
                self.end_headers()
                return
            self.send_response(302)
            self.send_header("Location", "/storage/greet-1.0.0.tar.gz")
            self.end_headers()
            return
        if self.path == "/storage/greet-1.0.0.tar.gz":
            if auth != expected:
                self.send_response(401)
                self.end_headers()
                return
            self.send_response(200)
            self.end_headers()
            self.wfile.write(tarball_bytes)
            return
        self.send_response(404)
        self.end_headers()

class HandlerB(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass
    def do_GET(self):
        auth = self.headers.get("Authorization")
        record("B", self.path, auth)
        if self.path == "/echo-auth":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(f"B:{auth or 'NONE'}".encode())
            return
        if self.path == "/bounce-back":
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{port_a}/echo-auth")
            self.end_headers()
            return
        self.send_response(404)
        self.end_headers()

srv_a = http.server.HTTPServer(("127.0.0.1", port_a), HandlerA)
srv_b = http.server.HTTPServer(("127.0.0.1", port_b), HandlerB)
t_b = threading.Thread(target=srv_b.serve_forever, daemon=True)
t_b.start()
srv_a.serve_forever()
`;

test("sends Bearer token to matching registry host, keeps on same-origin redirect, drops on cross-origin redirect, and never writes token to fish.lock", () => {
  const dir = scratch("fish-priv-reg-");
  const portA = freePort();
  const portB = freePort();
  const secret = "tok_live_private_registry_secret_42";
  const credFile = join(dir, "credentials.json");
  const cachePath = join(dir, "cache");
  const logFile = join(dir, "server.log");
  const scriptFile = join(dir, "server.py");
  const tarballFile = join(dir, "greet-1.0.0.tar.gz");

  // Build a real package tarball for `greet 1.0.0`.
  const pkgManifest = `[package]\nname = "greet"\nversion = "1.0.0"\ndescription = "private pkg"\nlicense = "MIT"\n`;
  const pkgLib = `export function hello(): string {\n  return "hello from private registry";\n}\n`;
  const tarBytes = tar([
    {
      path: "fish.toml",
      data: new Uint8Array(new TextEncoder().encode(pkgManifest)),
      executable: false,
    },
    {
      path: "src/lib.fsh",
      data: new Uint8Array(new TextEncoder().encode(pkgLib)),
      executable: false,
    },
  ]);
  let gzBytes = new Uint8Array(0);
  try {
    gzBytes = new Uint8Array(gzipSync(tarBytes, { level: 9 }));
  } catch (e) {
    assert(false, `gzip failed: ${(e as { message: string }).message}`);
  }
  const sha256 = createHash("sha256").update(gzBytes.slice()).digest("hex");
  try {
    writeFileSync(tarballFile, gzBytes);
    writeFileSync(scriptFile, PY_SERVER);
  } catch (e) {
    assert(false, `write setup failed: ${(e as { message: string }).message}`);
  }

  const prevCred = process.env.FISH_CREDENTIALS_FILE;
  const prevNoKc = process.env.FISH_NO_KEYCHAIN;
  const prevCache = process.env.FISH_CACHE_DIR;
  const prevTok = process.env.FISH_REGISTRY_TOKEN;
  process.env.FISH_CREDENTIALS_FILE = credFile;
  process.env.FISH_NO_KEYCHAIN = "1";
  process.env.FISH_CACHE_DIR = cachePath;
  delete process.env.FISH_REGISTRY_TOKEN;

  let srv: ChildProcess | undefined = undefined;
  try {
    srv = spawn("python3", [
      scriptFile,
      `${portA}`,
      `${portB}`,
      secret,
      tarballFile,
      sha256,
      logFile,
    ]);
    // Wait until server A is ready.
    let ready = false;
    for (let i: i64 = 0; i < 60; i++) {
      const ping = spawnSync("curl", [
        "-s",
        "-o",
        "/dev/null",
        `http://127.0.0.1:${portA}/health`,
      ]);
      if (ping.status === 0) {
        ready = true;
        break;
      }
      spawnSync("sleep", ["0.05"]);
    }
    assert(ready, "local test registry server did not start");

    const regUrl = `sparse+http://127.0.0.1:${portA}/index`;
    saveRegistryToken(regUrl, secret, false);

    // 1. Same-origin redirect keeps Authorization header.
    const sameRes = fetchWithAuth(`http://127.0.0.1:${portA}/redirect-same`, {
      allowHttp: true,
      maxRedirects: 5,
      registryUrl: regUrl,
    });
    same(sameRes.error, "", "same-origin redirect error");
    assert(sameRes.status === 200, `same-origin status ${sameRes.status}`);
    same(
      text(sameRes.body),
      `A:Bearer ${secret}`,
      "same-origin redirect preserves Authorization",
    );

    // 2. Cross-origin redirect (different port) MUST drop Authorization header.
    const crossRes = fetchWithAuth(`http://127.0.0.1:${portA}/redirect-cross`, {
      allowHttp: true,
      maxRedirects: 5,
      registryUrl: regUrl,
    });
    same(crossRes.error, "", "cross-origin redirect error");
    assert(crossRes.status === 200, `cross-origin status ${crossRes.status}`);
    same(
      text(crossRes.body),
      "B:NONE",
      "cross-origin redirect drops Authorization header",
    );

    // 2b. Bounce-back redirect (A -> B -> A) MUST keep Authorization dropped permanently.
    const bounceRes = fetchWithAuth(
      `http://127.0.0.1:${portA}/redirect-bounce`,
      {
        allowHttp: true,
        maxRedirects: 5,
        registryUrl: regUrl,
      },
    );
    same(bounceRes.error, "", "bounce-back redirect error");
    assert(bounceRes.status === 200, `bounce-back status ${bounceRes.status}`);
    same(
      text(bounceRes.body),
      "A:NONE",
      "A -> B -> A bounce-back redirect keeps Authorization dropped",
    );

    // 3. Full sparse index + tarball download (through same-origin redirect) + lockfile write.
    const index = openIndex(regUrl, true);
    const listed = index.versions("greet");
    assert(listed.length === 1, "fetched 1 version from private sparse index");
    const unpackedDir = unpacked(index, listed[0]!);
    assert(
      existsSync(join(unpackedDir, "src", "lib.fsh")),
      "unpacked private package tarball",
    );

    // Resolve a consumer app depending on `greet` so fish.lock is generated.
    const appDir = join(dir, "app");
    mkdirSync(join(appDir, "src"), { recursive: true });
    writeFileSync(
      join(appDir, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[registry]\nurl = "${regUrl}"\n\n[dependencies]\ngreet = "^1.0.0"\n`,
    );
    writeFileSync(
      join(appDir, "src", "main.fsh"),
      `import { hello } from "greet";\nconsole.log(hello());\n`,
    );
    const pkgs = resolvePackages(
      join(appDir, "src", "main.fsh"),
      { locked: false, offline: false, dryRun: false, update: undefined },
    );
    assert(pkgs !== undefined && pkgs!.length === 2, "resolved app + greet");

    const lockText = readFileSync(join(appDir, "fish.lock"), "utf8");
    assert(
      lockText.includes('name = "greet"'),
      "fish.lock recorded greet package",
    );
    assert(
      !lockText.includes(secret),
      "fish.lock must never contain the registry token",
    );
    assert(
      !lockText.toLowerCase().includes("bearer"),
      "fish.lock must never contain bearer auth",
    );

    // Verify server B never saw the secret token in any request.
    const logText = readFileSync(logFile, "utf8");
    for (const line of logText.split("\n")) {
      if (line.startsWith("B ")) {
        assert(
          !line.includes(secret),
          `cross-origin server B received secret: ${line}`,
        );
      }
    }

    // 4. Without a valid token, accessing the private registry fails cleanly without leaking any token.
    removeRegistryToken(regUrl, false);
    let authFail = "";
    try {
      openIndex(regUrl, true);
    } catch (e) {
      authFail = (e as { message: string }).message;
    }
    assert(
      authFail.includes("401"),
      `expected 401 without token, got: ${authFail}`,
    );
    assert(!authFail.includes(secret), "401 error must not leak token");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    if (srv !== undefined) srv!.kill();
    if (prevCred === undefined) delete process.env.FISH_CREDENTIALS_FILE;
    else process.env.FISH_CREDENTIALS_FILE = prevCred;
    if (prevNoKc === undefined) delete process.env.FISH_NO_KEYCHAIN;
    else process.env.FISH_NO_KEYCHAIN = prevNoKc;
    if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
    else process.env.FISH_CACHE_DIR = prevCache;
    if (prevTok === undefined) delete process.env.FISH_REGISTRY_TOKEN;
    else process.env.FISH_REGISTRY_TOKEN = prevTok;
    removed(dir);
  }
});
