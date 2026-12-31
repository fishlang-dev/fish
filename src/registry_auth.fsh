import { spawnSync, which } from "std:child_process";
import { randomUUID } from "std:crypto";
import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { homedir, platform, tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { cacheDir } from "./target.fsh";

const KEYCHAIN_SERVICE = "fishc-registry";

// Normalized scheme, host, optional non-default port, and canonical origin string.
export type ParsedOrigin = {
  scheme: string;
  host: string;
  port: string;
  origin: string;
};

// Parses a registry or HTTP(S) URL into its normalized origin (scheme, lowercased host, and
// non-default port). Strips a leading "sparse+" prefix and any embedded userinfo. Bare hostnames
// such as "registry.example.com" default to "https://".
export function parseRegistryOrigin(rawUrl: string): ParsedOrigin | undefined {
  let s = rawUrl.trim();
  if (s === "" || s.startsWith("-")) return undefined;
  if (s.startsWith("sparse+")) s = s.slice(7);
  if (!s.includes("://")) {
    if (/[\s/\\@]/.test(s.split("/")[0]!)) return undefined;
    s = `https://${s}`;
  }
  const sep = s.indexOf("://");
  if (sep <= 0) return undefined;
  const scheme = s.slice(0, sep).toLowerCase();
  if (scheme !== "http" && scheme !== "https") return undefined;
  const afterScheme = s.slice(sep + 3);
  let end: i64 = afterScheme.length as i64;
  for (let i: i64 = 0; i < (afterScheme.length as i64); i++) {
    const ch = afterScheme.charAt(i);
    if (ch === "/" || ch === "?" || ch === "#") {
      end = i;
      break;
    }
  }
  let authority = afterScheme.slice(0, end);
  if (authority === "") return undefined;
  // Reject backslashes in authority to prevent parser differentials with libcurl.
  if (authority.includes("\\")) return undefined;
  const at = authority.lastIndexOf("@");
  if (at >= 0) authority = authority.slice(at + 1);
  if (authority === "" || /[\s\r\n\0]/.test(authority)) return undefined;

  let host = "";
  let port = "";
  if (authority.startsWith("[")) {
    const close = authority.indexOf("]");
    if (close < 2) return undefined;
    host = authority.slice(0, close + 1).toLowerCase();
    if (!/^\[[0-9a-f:.]+\]$/.test(host)) return undefined;
    const rest = authority.slice(close + 1);
    if (rest !== "") {
      if (!rest.startsWith(":")) return undefined;
      port = rest.slice(1);
    }
  } else {
    const colon = authority.indexOf(":");
    if (colon >= 0) {
      host = authority.slice(0, colon).toLowerCase();
      port = authority.slice(colon + 1);
    } else {
      host = authority.toLowerCase();
    }
    if (!/^[a-z0-9.-]+$/.test(host) || host.startsWith(".") || host.includes(".."))
      return undefined;
  }
  if (port !== "") {
    if (!/^\d{1,5}$/.test(port)) return undefined;
    const n = parseInt(port, 10);
    if (n === null || n < 1 || n > 65535) return undefined;
    port = `${n}`;
  }
  if ((scheme === "http" && port === "80") || (scheme === "https" && port === "443")) {
    port = "";
  }
  const origin = port === "" ? `${scheme}://${host}` : `${scheme}://${host}:${port}`;
  return { scheme, host, port, origin };
}

// Canonical origin string ("scheme://host[:port]") for a registry or HTTP(S) URL.
export function registryOrigin(url: string): string | undefined {
  const parsed = parseRegistryOrigin(url);
  return parsed === undefined ? undefined : parsed.origin;
}

// Whether two URLs share the exact same normalized origin (scheme, host, and port).
export function sameOrigin(urlA: string, urlB: string): boolean {
  const a = registryOrigin(urlA);
  const b = registryOrigin(urlB);
  return a !== undefined && b !== undefined && a === b;
}

// Removes any embedded userinfo ("user:pass@") from an HTTP(S) or sparse+HTTP(S) URL so
// credentials are never written to fish.lock, logs, or error messages.
export function sanitizeUrl(url: string): string {
  return url.replace(/^((?:sparse\+)?https?:\/\/)[^/?#\s]*@/i, "$1");
}

// Resolves a redirect Location header against the URL that returned it.
export function resolveRedirectUrl(
  baseUrl: string,
  location: string,
): string | undefined {
  const loc = location.trim();
  if (loc === "" || /[\r\n\0]/.test(loc)) return undefined;
  if (/^https?:\/\//i.test(loc)) return loc;
  const base = parseRegistryOrigin(baseUrl);
  if (base === undefined) return undefined;
  if (loc.startsWith("//")) return `${base.scheme}:${loc}`;
  if (loc.startsWith("/")) return `${base.origin}${loc}`;
  const stripped = baseUrl.startsWith("sparse+") ? baseUrl.slice(7) : baseUrl;
  const sep = stripped.indexOf("://");
  if (sep < 0) return undefined;
  const afterScheme = stripped.slice(sep + 3);
  const slash = afterScheme.indexOf("/");
  let path = slash >= 0 ? afterScheme.slice(slash) : "/";
  const q = path.indexOf("?");
  if (q >= 0) path = path.slice(0, q);
  const h = path.indexOf("#");
  if (h >= 0) path = path.slice(0, h);
  const lastSlash = path.lastIndexOf("/");
  const baseDir = lastSlash >= 0 ? path.slice(0, lastSlash + 1) : "/";
  return `${base.origin}${baseDir}${loc}`;
}

// Redacts a known token and any "Authorization: Bearer ..." header values from text so secrets
// never appear in logs or error messages.
export function redactSecret(text: string, token: string | undefined): string {
  let out = text;
  if (token !== undefined && token !== "") {
    out = out.replaceAll(token, "[REDACTED]");
  }
  out = out.replace(
    /authorization\s*:\s*bearer\s+\S+/gi,
    "Authorization: Bearer [REDACTED]",
  );
  return out;
}

// Validates that a registry token is non-empty and free of control characters that could inject
// HTTP headers.
/** @throws {Error} */
export function validateToken(rawToken: string): string {
  const token = rawToken.trim();
  if (token === "") throw new Error("registry token cannot be empty");
  if (/[\r\n\0]/.test(token))
    throw new Error("registry token cannot contain line breaks or null bytes");
  return token;
}

// Host-specific CI environment variable names for a normalized registry origin, most specific
// first (host + port, then host alone).
export function envVarNamesForOrigin(origin: string): string[] {
  const parsed = parseRegistryOrigin(origin);
  if (parsed === undefined) return [];
  const hostKey = parsed.host
    .replace(/[^A-Za-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .toUpperCase();
  if (hostKey === "") return [];
  let names: string[] = [];
  if (parsed.port !== "")
    names.push(`FISH_REGISTRY_TOKEN_${hostKey}_${parsed.port}`);
  names.push(`FISH_REGISTRY_TOKEN_${hostKey}`);
  return names;
}

// Reads a registry token from CI environment variables for `origin`: host-specific first, then
// generic FISH_REGISTRY_TOKEN.
/** @throws {Error} */
export function envTokenForOrigin(origin: string): string | undefined {
  for (const name of envVarNamesForOrigin(origin)) {
    const val = process.env[name];
    if (val !== undefined && val !== "") return validateToken(val);
  }
  const generic = process.env.FISH_REGISTRY_TOKEN;
  if (generic !== undefined && generic !== "") return validateToken(generic);
  return undefined;
}

// Where the owner-only credentials file lives. FISH_CREDENTIALS_FILE overrides the default path.
export function credentialsPath(): string {
  const override = process.env.FISH_CREDENTIALS_FILE;
  if (override !== undefined && override !== "") return override;
  const xdg = process.env.XDG_CONFIG_HOME;
  if (xdg !== undefined && xdg !== "")
    return join(xdg, "fish", "credentials.json");
  const home = homedir();
  if (home !== "") return join(home, ".config", "fish", "credentials.json");
  return join(cacheDir(), "credentials.json");
}

function octalPerms(mode: i64): string {
  const m = mode & 0o777;
  const d1 = (m >> 6) & 7;
  const d2 = (m >> 3) & 7;
  const d3 = m & 7;
  return `0${d1}${d2}${d3}`;
}

// Refuses a credentials file that is a symbolic link, not a regular file, or whose permissions
// grant any group or world access.
/** @throws {Error | IoError} */
export function checkCredentialsPermissions(path: string): void {
  const info = lstatSync(path);
  if (info.isSymbolicLink()) {
    throw new Error(
      `refusing to use credentials file '${path}': it is a symbolic link`,
    );
  }
  if (!info.isFile()) {
    throw new Error(
      `refusing to use credentials file '${path}': it is not a regular file`,
    );
  }
  if (platform() === "win32") return;
  if ((info.mode & 0o077) !== 0) {
    throw new Error(
      `refusing to use credentials file '${path}' with permissions ${octalPerms(info.mode)}; it must only be readable by its owner (run 'chmod 600 ${path}')`,
    );
  }
}

// Creates an empty file, restricts its permissions to 0600 on POSIX, and only then writes the
// secret bytes so secrets are never exposed under a permissive umask.
/** @throws {IoError} */
function writeSecretFile(path: string, content: string): void {
  writeFileSync(path, "");
  if (platform() !== "win32") chmodSync(path, 0o600);
  writeFileSync(path, content);
}

type CredentialsDoc = {
  registries?: { [origin: string]: string };
};

/** @throws {Error | IoError} */
function readCredentialsFile(path: string): Map<string, string> {
  let out = new Map<string, string>();
  if (!existsSync(path)) return out;
  checkCredentialsPermissions(path);
  const raw = readFileSync(path, "utf8").trim();
  if (raw === "") return out;
  let doc: CredentialsDoc = {};
  try {
    doc = JSON.parse<CredentialsDoc>(raw);
  } catch (_e) {
    throw new Error(`credentials file '${path}' is not valid JSON`);
  }
  const regs = doc.registries;
  if (regs !== undefined) {
    for (const [k, v] of Object.entries(regs)) {
      if (typeof v === "string" && v !== "") out.set(k, v);
    }
  }
  return out;
}

/** @throws {Error | IoError} */
function writeCredentialsFile(
  path: string,
  tokens: Ref<Map<string, string>>,
): void {
  const dir = dirname(path);
  mkdirSync(dir, { recursive: true });
  if (platform() !== "win32") {
    chmodSync(dir, 0o700);
    if (existsSync(path)) checkCredentialsPermissions(path);
  }
  let registries: { [origin: string]: string } = {};
  let keys = [...tokens.keys()];
  keys.sort();
  for (const k of keys) registries[k] = tokens.get(k)!;
  const content = `${JSON.stringify({ registries }, null, 2)}\n`;
  const tmp = `${path}.${randomUUID()}.tmp`;
  try {
    writeSecretFile(tmp, content);
    renameSync(tmp, path);
    if (platform() !== "win32") chmodSync(path, 0o600);
  } catch (e) {
    rmSync(tmp, { force: true });
    throw e;
  }
}

function keychainAllowed(useKeychain: boolean): boolean {
  if (!useKeychain) return false;
  if ((process.env.FISH_NO_KEYCHAIN ?? "") === "1") return false;
  if ((process.env.FISH_CREDENTIALS_FILE ?? "") !== "") return false;
  return true;
}

function keychainQuote(s: string): string {
  return `"${s.replaceAll("\\", "\\\\").replaceAll("\"", "\\\"")}"`;
}

function saveToKeychain(origin: string, token: string): boolean {
  const os = platform();
  if (os === "darwin") {
    if (which("security") === null) return false;
    // Pass the command on stdin via `security -i` so the token never appears in process arguments.
    const cmd = `add-generic-password -U -s ${keychainQuote(KEYCHAIN_SERVICE)} -a ${keychainQuote(origin)} -w ${keychainQuote(token)}\n`;
    const res = spawnSync("security", ["-i"], { input: cmd });
    return res.status === 0;
  }
  if (os === "linux") {
    if (which("secret-tool") === null) return false;
    const res = spawnSync(
      "secret-tool",
      [
        "store",
        "--label",
        "fishc registry",
        "service",
        KEYCHAIN_SERVICE,
        "registry",
        origin,
      ],
      { input: token },
    );
    return res.status === 0;
  }
  return false;
}

function readFromKeychain(origin: string): string | undefined {
  const os = platform();
  if (os === "darwin") {
    if (which("security") === null) return undefined;
    const res = spawnSync("security", [
      "find-generic-password",
      "-s",
      KEYCHAIN_SERVICE,
      "-a",
      origin,
      "-w",
    ]);
    if (res.status !== 0) return undefined;
    const val = new TextDecoder().decode(res.stdout).trim();
    return val === "" ? undefined : val;
  }
  if (os === "linux") {
    if (which("secret-tool") === null) return undefined;
    const res = spawnSync("secret-tool", [
      "lookup",
      "service",
      KEYCHAIN_SERVICE,
      "registry",
      origin,
    ]);
    if (res.status !== 0) return undefined;
    const val = new TextDecoder().decode(res.stdout).trim();
    return val === "" ? undefined : val;
  }
  return undefined;
}

function deleteFromKeychain(origin: string): boolean {
  const os = platform();
  if (os === "darwin") {
    if (which("security") === null) return false;
    const res = spawnSync("security", [
      "delete-generic-password",
      "-s",
      KEYCHAIN_SERVICE,
      "-a",
      origin,
    ]);
    return res.status === 0;
  }
  if (os === "linux") {
    if (which("secret-tool") === null) return false;
    const res = spawnSync("secret-tool", [
      "clear",
      "service",
      KEYCHAIN_SERVICE,
      "registry",
      origin,
    ]);
    return res.status === 0;
  }
  return false;
}

// Saves a token for `registryUrl` in the system keychain when available, otherwise in the
// owner-only credentials file (mode 0600 inside a mode 0700 directory).
/** @throws {Error | IoError} */
export function saveRegistryToken(
  registryUrl: string,
  rawToken: string,
  useKeychain: boolean = true,
): { origin: string; storage: string } {
  const origin = registryOrigin(registryUrl);
  if (origin === undefined)
    throw new Error(`'${sanitizeUrl(registryUrl)}' isn't a valid registry URL`);
  const token = validateToken(rawToken);
  if (keychainAllowed(useKeychain) && saveToKeychain(origin, token)) {
    return { origin, storage: "system keychain" };
  }
  const path = credentialsPath();
  let tokens = readCredentialsFile(path);
  tokens.set(origin, token);
  writeCredentialsFile(path, tokens);
  return { origin, storage: path };
}

// Removes a saved token for `registryUrl` from the system keychain and credentials file.
/** @throws {Error | IoError} */
export function removeRegistryToken(
  registryUrl: string,
  useKeychain: boolean = true,
): { origin: string; removed: boolean } {
  const origin = registryOrigin(registryUrl);
  if (origin === undefined)
    throw new Error(`'${sanitizeUrl(registryUrl)}' isn't a valid registry URL`);
  let removed = false;
  if (keychainAllowed(useKeychain) && deleteFromKeychain(origin)) {
    removed = true;
  }
  const path = credentialsPath();
  if (existsSync(path)) {
    let tokens = readCredentialsFile(path);
    if (tokens.delete(origin)) {
      writeCredentialsFile(path, tokens);
      removed = true;
    }
  }
  return { origin, removed };
}

// Resolves the bearer token to send for `requestUrl` on behalf of `registryUrl`.
// Returns undefined whenever `requestUrl` does not match `registryUrl`'s exact origin.
// Precedence: host-specific env var -> FISH_REGISTRY_TOKEN -> system keychain -> credentials file.
/** @throws {Error | IoError} */
export function resolveRegistryToken(
  requestUrl: string,
  registryUrl: string,
  useKeychain: boolean = true,
): string | undefined {
  const origin = registryOrigin(registryUrl);
  if (origin === undefined) return undefined;
  if (!sameOrigin(requestUrl, registryUrl)) return undefined;
  const fromEnv = envTokenForOrigin(origin);
  if (fromEnv !== undefined) return fromEnv;
  if (keychainAllowed(useKeychain)) {
    const fromKeychain = readFromKeychain(origin);
    if (fromKeychain !== undefined) return validateToken(fromKeychain);
  }
  const path = credentialsPath();
  const fromFile = readCredentialsFile(path).get(origin);
  if (fromFile !== undefined) return validateToken(fromFile);
  return undefined;
}

export type HttpFetchOptions = {
  method?: string;
  headers?: string;
  bodyFile?: string;
  outputFile?: string;
  allowHttp: boolean;
  maxSize?: i64;
  maxTime?: i64;
  maxRedirects?: i64;
  registryUrl: string;
  token?: string;
};

export type HttpFetchResult = {
  status: i64;
  body: Uint8Array;
  finalUrl: string;
  error: string;
};

function parseLocationHeader(headersText: string): string | undefined {
  let found: string | undefined = undefined;
  for (const rawLine of headersText.split(/\r?\n/)) {
    const colon = rawLine.indexOf(":");
    if (colon <= 0) continue;
    const name = rawLine.slice(0, colon).trim().toLowerCase();
    if (name === "location") {
      found = rawLine.slice(colon + 1).trim();
    }
  }
  return found;
}

// Executes an HTTP(S) request via curl with explicit redirect handling:
// - Passes Authorization: Bearer <token> via a 0600 temp file (never in process argv).
// - Sends Authorization ONLY when the request target has the exact same origin as `registryUrl`.
// - Drops Authorization immediately on any redirect to a different origin (scheme, host, or port).
// - Redacts the token from any error text.
/** @throws {Error | IoError} */
export function fetchWithAuth(
  startUrl: string,
  opts: HttpFetchOptions,
): HttpFetchResult {
  if (which("curl") === null)
    throw new Error(
      "network requests need the curl command, which isn't on PATH; install curl",
    );
  const token =
    opts.token !== undefined
      ? opts.token !== ""
        ? validateToken(opts.token!)
        : undefined
      : resolveRegistryToken(startUrl, opts.registryUrl);
  const maxRedirects = opts.maxRedirects ?? 10;
  const maxTime = opts.maxTime ?? 60;
  const work = mkdtempSync(join(tmpdir(), "fish-http-"));
  if (platform() !== "win32") chmodSync(work, 0o700);
  try {
    let currentUrl = startUrl;
    let sendAuth =
      token !== undefined &&
      token !== "" &&
      sameOrigin(currentUrl, opts.registryUrl);

    for (let hop: i64 = 0; hop <= maxRedirects; hop++) {
      const lower = currentUrl.toLowerCase();
      if (!lower.startsWith("https://") && !lower.startsWith("http://")) {
        return {
          status: 0,
          body: new Uint8Array(0),
          finalUrl: currentUrl,
          error: `unsupported protocol in '${sanitizeUrl(currentUrl)}'`,
        };
      }
      if (lower.startsWith("http://") && !opts.allowHttp) {
        return {
          status: 0,
          body: new Uint8Array(0),
          finalUrl: currentUrl,
          error: `refusing insecure http redirect to '${sanitizeUrl(currentUrl)}'`,
        };
      }

      const hdrIn = join(work, `req-${hop}.headers`);
      const hdrOut = join(work, `res-${hop}.headers`);
      const bodyOut =
        opts.outputFile !== undefined
          ? opts.outputFile!
          : join(work, `res-${hop}.body`);

      let reqHeaders = "";
      if (sendAuth && token !== undefined && token !== "") {
        reqHeaders += `Authorization: Bearer ${token}\n`;
      }
      if (opts.headers !== undefined && opts.headers !== "") {
        reqHeaders += opts.headers!;
      }

      let args: string[] = [
        "-q",
        "--silent",
        "--show-error",
        "--proto",
        opts.allowHttp ? "=https,http" : "=https",
        "--max-time",
        `${maxTime}`,
        "-D",
        hdrOut,
        "-o",
        bodyOut,
        "-w",
        "%{http_code}",
      ];
      if (opts.maxSize !== undefined && opts.maxSize! > 0) {
        args.push("--max-filesize");
        args.push(`${opts.maxSize!}`);
      }
      if (opts.method !== undefined && opts.method !== "") {
        args.push("-X");
        args.push(opts.method!);
      }
      if (reqHeaders !== "") {
        writeSecretFile(hdrIn, reqHeaders);
        args.push("-H");
        args.push(`@${hdrIn}`);
      }
      if (opts.bodyFile !== undefined && opts.bodyFile !== "") {
        args.push("--data-binary");
        args.push(`@${opts.bodyFile!}`);
      }
      args.push("--");
      args.push(currentUrl);

      const got = spawnSync("curl", args);
      const statusText = new TextDecoder().decode(got.stdout).trim();
      const parsedStatus = /^\d{3}$/.test(statusText)
        ? parseInt(statusText, 10)
        : null;
      const statusNum: i64 = parsedStatus ?? 0;

      if (got.status !== 0) {
        const stderr = new TextDecoder()
          .decode(got.stderr)
          .trim()
          .replace(/^curl: \(\d+\) /, "");
        return {
          status: statusNum,
          body: new Uint8Array(0),
          finalUrl: currentUrl,
          error: redactSecret(stderr !== "" ? stderr : "curl failed", token),
        };
      }

      if (
        statusNum === 301 ||
        statusNum === 302 ||
        statusNum === 303 ||
        statusNum === 307 ||
        statusNum === 308
      ) {
        if (hop >= maxRedirects) {
          return {
            status: statusNum,
            body: new Uint8Array(0),
            finalUrl: currentUrl,
            error: "too many redirects",
          };
        }
        const rawHeaders = existsSync(hdrOut)
          ? readFileSync(hdrOut, "utf8")
          : "";
        const location = parseLocationHeader(rawHeaders);
        if (location === undefined) {
          return {
            status: statusNum,
            body: new Uint8Array(0),
            finalUrl: currentUrl,
            error: `redirect (${statusNum}) had no Location header`,
          };
        }
        const nextUrl = resolveRedirectUrl(currentUrl, location);
        if (
          nextUrl === undefined ||
          parseRegistryOrigin(nextUrl) === undefined
        ) {
          return {
            status: statusNum,
            body: new Uint8Array(0),
            finalUrl: currentUrl,
            error: "redirect had an invalid Location header",
          };
        }
        // Once redirected to another origin, drop Authorization and never send it again.
        if (!sameOrigin(nextUrl, opts.registryUrl)) {
          sendAuth = false;
        }
        currentUrl = nextUrl;
        continue;
      }

      const body =
        opts.outputFile !== undefined
          ? new Uint8Array(0)
          : existsSync(bodyOut)
            ? new Uint8Array(readFileSync(bodyOut))
            : new Uint8Array(0);
      return {
        status: statusNum,
        body,
        finalUrl: currentUrl,
        error: "",
      };
    }

    return {
      status: 0,
      body: new Uint8Array(0),
      finalUrl: currentUrl,
      error: "too many redirects",
    };
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}
