// Sandboxed documentation generation, doc-test execution and badging, safe versioned doc hosting
// helpers, and cross-package documentation search for the package registry.
import { spawnSync, which } from "std:child_process";
import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join, resolve } from "std:path";
import { gunzipSync } from "std:zlib";
import { untar, type TarFile } from "../src/tar.fsh";

export const MAX_UNPACKED: usize = 64 * 1024 * 1024;
export const MAX_DOC_FILES: usize = 500;
export const MAX_DOC_FILE_BYTES: usize = 2 * 1024 * 1024;
export const MAX_DOC_TOTAL_BYTES: usize = 16 * 1024 * 1024;
export const DOC_BUILD_TIMEOUT_MS: i64 = 30_000;
export const DOCTEST_TIMEOUT_MS: i64 = 30_000;
export const MAX_SEARCH_QUERY_LEN: i64 = 200;
export const MAX_SEARCH_TERMS: i64 = 10;
export const SANDBOX_UNAVAILABLE_ERR =
  "sandbox unavailable: require macOS sandbox-exec or Linux bwrap";

export type DocSymbol = {
  module: string;
  page: string;
  symbol: string;
  kind: string;
  signature: string;
  summary: string;
  snippet: string;
};

export type DocBuildResult = {
  docStatus: string;
  doctestStatus: string;
  passed: i64;
  failed: i64;
  skipped: i64;
  total: i64;
  pagesCount: i64;
  detail: string | null;
  symbols: DocSymbol[];
};

export type DocSearchEntry = {
  pkg: string;
  version: string;
  module: string;
  page: string;
  symbol: string;
  kind: string;
  signature: string;
  summary: string;
  snippet: string;
  doctestStatus: string;
};

export type DocSearchHit = {
  pkg: string;
  version: string;
  module: string;
  symbol: string;
  kind: string;
  signature: string;
  summary: string;
  snippet: string;
  url: string;
  doctestStatus: string;
  badgeUrl: string;
  score: i64;
};

export type BadgeInfo = {
  label: string;
  message: string;
  color: string;
  status: string;
  passed: i64;
  failed: i64;
  skipped: i64;
  total: i64;
};

export type PackageDocSummary = {
  name: string;
  version: string;
  doctestStatus: string;
  passed: i64;
  total: i64;
};

// System read-only paths needed by dyld and system libraries on macOS.
const MACOS_SYSTEM_READS = [
  "/usr",
  "/System",
  "/Library",
  "/private/etc",
  "/private/var/db",
  "/dev",
  "/opt/homebrew",
  "/usr/local",
];

function quotedSb(s: string): string {
  return `"${s.replaceAll("\\", "\\\\").replaceAll('"', '\\"')}"`;
}

// macOS Seatbelt profile for `fishc doc`: no network, no subprocess spawning, writes confined
// strictly to `outDir` and `/dev`, reads confined to system libraries, fishc, `srcDir`, and `outDir`.
export function docSandboxProfile(
  fishcDir: string,
  srcDir: string,
  outDir: string,
): string {
  const sysReads = MACOS_SYSTEM_READS.map((d) => ` (subpath "${d}")`).join("");
  return [
    "(version 1)",
    "; registry doc build sandbox: no network, no fork/exec, read-only package source, bounded output dir",
    "(allow default)",
    "(deny network*)",
    "(deny process-fork)",
    '(deny process-exec* (require-not (literal (param "PROGRAM"))))',
    `(deny file-write* (require-not (require-any (subpath "/dev") (subpath ${quotedSb(outDir)}))))`,
    `(deny file-read-data (require-not (require-any (literal (param "PROGRAM")) (literal "/")${sysReads} (subpath ${quotedSb(fishcDir)}) (subpath ${quotedSb(srcDir)}) (subpath ${quotedSb(outDir)}))))`,
    "",
  ].join("\n");
}

// Narrow read-only system mounts for Linux bubblewrap sandboxes.
const LINUX_BWRAP_RO_MOUNTS = [
  "/usr",
  "/lib",
  "/lib64",
  "/bin",
  "/sbin",
  "/etc/ld.so.cache",
  "/etc/ld.so.conf",
  "/etc/ld.so.conf.d",
  "/etc/alternatives",
];

// macOS Seatbelt profile for `fishc test`: no network, writes confined strictly to `workDir` and
// `/dev`, and reads confined to system/toolchain paths, `fishcDir` (plus its sibling runtime dirs
// when run from a build tree), `srcDir`, and `workDir`.
export function doctestSandboxProfile(
  fishcDir: string,
  srcDir: string,
  workDir: string,
): string {
  const sysReads = MACOS_SYSTEM_READS.map((d) => ` (subpath "${d}")`).join("");
  const toolchainReads =
    ' (subpath "/Library/Developer/CommandLineTools") (subpath "/Applications/Xcode.app")';
  const fishcParent = dirname(fishcDir);
  const fishcExtra = ` (subpath ${quotedSb(join(fishcParent, "vendor"))}) (subpath ${quotedSb(join(fishcParent, "src"))}) (subpath ${quotedSb(join(fishcParent, "share"))})`;
  return [
    "(version 1)",
    "; registry doctest sandbox: no network, writes confined to scratch work dir, reads confined to toolchain and package",
    "(allow default)",
    "(deny network*)",
    `(deny file-write* (require-not (require-any (subpath "/dev") (subpath ${quotedSb(workDir)}))))`,
    `(deny file-read-data (require-not (require-any (literal (param "PROGRAM")) (literal "/")${sysReads}${toolchainReads} (subpath ${quotedSb(fishcDir)})${fishcExtra} (subpath ${quotedSb(srcDir)}) (subpath ${quotedSb(workDir)}))))`,
    "",
  ].join("\n");
}

// Builds narrowed Linux bubblewrap arguments with namespace isolation, `/tmp` tmpfs, read-only
// system/fishc/source mounts, and a single writable bind mount for `writeDir`.
export function bwrapSandboxArgs(
  fishcDir: string,
  srcDir: string,
  writeDir: string,
  command: string[],
): string[] {
  let args: string[] = [
    "--unshare-net",
    "--unshare-pid",
    "--unshare-ipc",
    "--unshare-uts",
    "--die-with-parent",
    "--new-session",
    "--dev",
    "/dev",
    "--proc",
    "/proc",
    "--tmpfs",
    "/tmp",
  ];
  for (const m of LINUX_BWRAP_RO_MOUNTS) {
    args.push("--ro-bind-try");
    args.push(m);
    args.push(m);
  }
  args.push("--ro-bind");
  args.push(fishcDir);
  args.push(fishcDir);
  const fishcParent = dirname(fishcDir);
  for (const sub of ["vendor", "src", "share"]) {
    const p = join(fishcParent, sub);
    args.push("--ro-bind-try");
    args.push(p);
    args.push(p);
  }
  args.push("--ro-bind");
  args.push(srcDir);
  args.push(srcDir);
  args.push("--bind");
  args.push(writeDir);
  args.push(writeDir);
  args.push("--chdir");
  args.push(srcDir);
  for (const c of command) args.push(c);
  return args;
}

// Resolves the sandbox launcher for `platform`, returning null when no supported sandbox binary
// is available so callers always fail closed.
export function resolveSandboxLauncher(
  platform: string,
  sbExecPath: string | null,
  bwrapPath: string | null,
): { kind: string; bin: string } | null {
  if (platform === "darwin") {
    if (sbExecPath !== null && sbExecPath !== "")
      return { kind: "sandbox-exec", bin: sbExecPath };
    return null;
  }
  if (platform === "linux") {
    if (bwrapPath !== null && bwrapPath !== "")
      return { kind: "bwrap", bin: bwrapPath };
    return null;
  }
  return null;
}

export function escapeHtml(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

export function unescapeHtml(text: string): string {
  return text
    .replaceAll("&quot;", '"')
    .replaceAll("&#39;", "'")
    .replaceAll("&apos;", "'")
    .replaceAll("&gt;", ">")
    .replaceAll("&lt;", "<")
    .replaceAll("&amp;", "&");
}

function stripTags(html: string): string {
  return unescapeHtml(html.replace(/<[^>]*>/g, " "))
    .replace(/\s+/g, " ")
    .trim();
}

// Validates a requested doc file path under `/docs/:pkg/:version/<path>` against path traversal,
// encoded traversal, null bytes, backslashes, and disallowed file extensions.
export function safeDocRelPath(rawPath: string): string | null {
  const trimmed = rawPath.replace(/^\/+/, "");
  if (trimmed === "") return "index.html";
  const lower = trimmed.toLowerCase();
  if (
    trimmed.includes("..") ||
    trimmed.includes("\\") ||
    trimmed.includes("\0") ||
    lower.includes("%2e") ||
    lower.includes("%2f") ||
    lower.includes("%5c") ||
    lower.includes("%00")
  )
    return null;
  let decoded: string;
  try {
    decoded = decodeURIComponent(trimmed);
  } catch (_e) {
    return null;
  }
  if (
    decoded === "" ||
    decoded.startsWith("/") ||
    decoded.includes("..") ||
    decoded.includes("\\") ||
    decoded.includes("\0")
  )
    return null;
  const parts = decoded.split("/");
  for (const part of parts) {
    if (part === "" || part === "." || part === "..") return null;
    if (!/^[A-Za-z0-9_.-]+$/.test(part)) return null;
  }
  const normalized = parts.join("/");
  if (
    !normalized.endsWith(".html") &&
    !normalized.endsWith(".json") &&
    !normalized.endsWith(".css")
  )
    return null;
  return normalized;
}

export function contentTypeForDoc(relPath: string): string {
  if (relPath.endsWith(".html")) return "text/html; charset=utf-8";
  if (relPath.endsWith(".json")) return "application/json; charset=utf-8";
  if (relPath.endsWith(".css")) return "text/css; charset=utf-8";
  return "application/octet-stream";
}

// Headers for hosted package documentation: CSP `sandbox` (without allow-scripts or
// allow-same-origin) isolates untrusted package HTML into an opaque origin with scripts disabled.
export function docSecurityHeaders(contentType: string): Headers {
  let headers = new Headers();
  headers.set("content-type", contentType);
  headers.set(
    "content-security-policy",
    "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  );
  headers.set("x-content-type-options", "nosniff");
  headers.set("x-frame-options", "DENY");
  headers.set("referrer-policy", "no-referrer");
  headers.set("cross-origin-opener-policy", "same-origin");
  headers.set("cache-control", "public, max-age=300");
  return headers;
}

export function searchPageSecurityHeaders(): Headers {
  let headers = new Headers();
  headers.set("content-type", "text/html; charset=utf-8");
  headers.set(
    "content-security-policy",
    "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
  );
  headers.set("x-content-type-options", "nosniff");
  headers.set("x-frame-options", "DENY");
  headers.set("referrer-policy", "no-referrer");
  return headers;
}

export function badgeSvgHeaders(): Headers {
  let headers = new Headers();
  headers.set("content-type", "image/svg+xml; charset=utf-8");
  headers.set(
    "content-security-policy",
    "default-src 'none'; style-src 'unsafe-inline'",
  );
  headers.set("x-content-type-options", "nosniff");
  headers.set("cache-control", "no-cache");
  return headers;
}

// Extracts documented symbols, signatures, summaries, and doc snippets from a `fishc doc` module page.
export function extractSymbolsFromModuleHtml(
  page: string,
  html: string,
): DocSymbol[] {
  const h1 = /<h1>([\s\S]*?)<\/h1>/.exec(html);
  const moduleName = h1 !== null ? stripTags(h1[1]!) : page;
  let symbols: DocSymbol[] = [];
  let pos: i64 = 0;
  const marker = '<div class="item"';
  while (true) {
    const start = html.indexOf(marker, pos);
    if (start < 0) break;
    const nextItem = html.indexOf(marker, start + (marker.length as i64));
    const end = nextItem >= 0 ? nextItem : (html.length as i64);
    const block = html.slice(start, end);
    pos = end;

    const idMatch = /id="([^"]+)"/.exec(block);
    const symName = idMatch !== null ? unescapeHtml(idMatch[1]!) : "";
    if (symName === "") continue;

    // Split top-level item body from any nested class member blocks.
    const memberAt = block.indexOf('<div class="member"');
    const ownBlock = memberAt >= 0 ? block.slice(0, memberAt) : block;
    const parsed = parseDocBlock(ownBlock);
    symbols.push({
      module: moduleName.clone(),
      page: page.clone(),
      symbol: symName.clone(),
      kind: parsed.kind,
      signature: parsed.signature,
      summary: parsed.summary,
      snippet: parsed.snippet,
    });

    if (memberAt >= 0) {
      let mPos: i64 = memberAt;
      const memberMarker = '<div class="member"';
      while (true) {
        const mStart = block.indexOf(memberMarker, mPos);
        if (mStart < 0) break;
        const mNext = block.indexOf(
          memberMarker,
          mStart + (memberMarker.length as i64),
        );
        const mEnd = mNext >= 0 ? mNext : (block.length as i64);
        const mBlock = block.slice(mStart, mEnd);
        mPos = mEnd;
        const mp = parseDocBlock(mBlock);
        const memberName = memberNameFromSignature(mp.signature);
        if (memberName !== "") {
          symbols.push({
            module: moduleName.clone(),
            page: page.clone(),
            symbol: `${symName}.${memberName}`,
            kind: mp.kind,
            signature: mp.signature,
            summary: mp.summary,
            snippet: mp.snippet,
          });
        }
      }
    }
  }
  return symbols;
}

function parseDocBlock(block: string): {
  kind: string;
  signature: string;
  summary: string;
  snippet: string;
} {
  const kindMatch = /<span class="kind">([\s\S]*?)<\/span>/.exec(block);
  const kind = kindMatch !== null ? stripTags(kindMatch[1]!) : "symbol";
  const sigMatch = /<pre><code>([\s\S]*?)<\/code><\/pre>/.exec(block);
  const signature = sigMatch !== null ? unescapeHtml(sigMatch[1]!).trim() : "";
  const afterSig =
    sigMatch !== null
      ? block.slice(
          (block.indexOf("</code></pre>") as i64) + 13,
          block.length as i64,
        )
      : block;
  const pMatch = /<p>([\s\S]*?)<\/p>/.exec(afterSig);
  const summary = pMatch !== null ? stripTags(pMatch[1]!) : "";
  const fullText = stripTags(afterSig);
  const snippet =
    fullText.length > 240 ? `${fullText.slice(0, 237)}...` : fullText;
  return { kind, signature, summary, snippet };
}

function memberNameFromSignature(signature: string): string {
  const cleaned = signature
    .replace(
      /^(?:public|static|readonly|async|get|set|override|abstract)\s+/g,
      "",
    )
    .trim();
  const m = /^([A-Za-z_$][A-Za-z0-9_$]*)/.exec(cleaned);
  return m !== null ? m[1]! : "";
}

type JsonTestRecord = {
  file: string;
  name: string;
  status: string;
};

type JsonTestReport = {
  tests: JsonTestRecord[];
};

// Parses `fishc test --reporter json` output, counting only doc example tests.
// Never exposes raw untrusted `stderr` in `detail`.
export function parseDoctestReport(
  stdout: string,
  exitStatus: i64,
  stderr: string,
): {
  status: string;
  passed: i64;
  failed: i64;
  skipped: i64;
  total: i64;
  detail: string | null;
} {
  const trimmed = stdout.trim();
  if (trimmed === "") {
    if (exitStatus === 0)
      return {
        status: "none",
        passed: 0,
        failed: 0,
        skipped: 0,
        total: 0,
        detail: null,
      };
    const detail = stderr.includes("sandbox unavailable")
      ? SANDBOX_UNAVAILABLE_ERR
      : "doc tests failed";
    return {
      status: "error",
      passed: 0,
      failed: 0,
      skipped: 0,
      total: 0,
      detail,
    };
  }
  let report: JsonTestReport;
  try {
    report = JSON.parse<JsonTestReport>(trimmed);
  } catch (_e) {
    return {
      status: "error",
      passed: 0,
      failed: 0,
      skipped: 0,
      total: 0,
      detail: "doc tests failed",
    };
  }
  let passed: i64 = 0;
  let failed: i64 = 0;
  let skipped: i64 = 0;
  for (const t of report.tests) {
    if (!t.name.startsWith("doc example at ")) continue;
    if (t.status === "passed" || t.status === "flaky") passed++;
    else if (t.status === "failed") failed++;
    else skipped++;
  }
  const total = passed + failed + skipped;
  if (total === 0) {
    if (exitStatus !== 0) {
      return {
        status: "error",
        passed: 0,
        failed: 0,
        skipped: 0,
        total: 0,
        detail: "doc tests failed",
      };
    }
    return {
      status: "none",
      passed: 0,
      failed: 0,
      skipped: 0,
      total: 0,
      detail: null,
    };
  }
  const status = failed > 0 ? "failed" : "passed";
  return {
    status,
    passed,
    failed,
    skipped,
    total,
    detail: failed > 0 ? `${failed} of ${total} doc examples failed` : null,
  };
}

export function badgeInfoFor(
  status: string,
  passed: i64,
  failed: i64,
  skipped: i64,
  total: i64,
): BadgeInfo {
  if (status === "passed") {
    return {
      label: "doctests",
      message: `${passed}/${total} passing`,
      color: "#2ea043",
      status,
      passed,
      failed,
      skipped,
      total,
    };
  }
  if (status === "failed") {
    return {
      label: "doctests",
      message: `${passed}/${total} passing (${failed} failed)`,
      color: "#cf222e",
      status,
      passed,
      failed,
      skipped,
      total,
    };
  }
  if (status === "none") {
    return {
      label: "doctests",
      message: "no doctests",
      color: "#6e7781",
      status,
      passed,
      failed,
      skipped,
      total,
    };
  }
  if (status === "pending") {
    return {
      label: "doctests",
      message: "pending",
      color: "#bf8700",
      status,
      passed,
      failed,
      skipped,
      total,
    };
  }
  return {
    label: "doctests",
    message: "error",
    color: "#cf222e",
    status: "error",
    passed,
    failed,
    skipped,
    total,
  };
}

export function renderBadgeSvg(info: Ref<BadgeInfo>): string {
  const labelW = ((info.label.length as i64) * 7) + 12;
  const msgW = ((info.message.length as i64) * 7) + 12;
  const totalW = labelW + msgW;
  const labelX = labelW / 2;
  const msgX = labelW + msgW / 2;
  const labelEsc = escapeHtml(info.label);
  const msgEsc = escapeHtml(info.message);
  const aria = escapeHtml(`${info.label}: ${info.message}`);
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${totalW}" height="20" role="img" aria-label="${aria}"><title>${aria}</title><clipPath id="r"><rect width="${totalW}" height="20" rx="3" fill="#fff"/></clipPath><g clip-path="url(#r)"><rect width="${labelW}" height="20" fill="#555"/><rect x="${labelW}" width="${msgW}" height="20" fill="${info.color}"/></g><g fill="#fff" text-anchor="middle" font-family="Verdana,Geneva,DejaVu Sans,sans-serif" font-size="11"><text x="${labelX}" y="14">${labelEsc}</text><text x="${msgX}" y="14">${msgEsc}</text></g></svg>`;
}

export function renderBadgeJson(
  info: Ref<BadgeInfo>,
  pkg: string,
  version: string,
): string {
  return JSON.stringify({
    schemaVersion: 1,
    label: info.label,
    message: info.message,
    color: info.color,
    package: pkg,
    version,
    status: info.status,
    passed: info.passed,
    failed: info.failed,
    skipped: info.skipped,
    total: info.total,
  });
}

// Recursively sets permissions on a directory tree: files get `fileMode` and directories get `dirMode`.
function chmodTree(root: string, dirMode: i64, fileMode: i64): void {
  try {
    const entries = readdirSync(root);
    for (const entry of entries) {
      const full = join(root, entry);
      const st = lstatSync(full);
      if (st.isDirectory()) {
        chmodSync(full, 0o700);
        chmodTree(full, dirMode, fileMode);
        chmodSync(full, dirMode);
      } else if (st.isFile()) {
        chmodSync(full, fileMode);
      }
    }
    chmodSync(root, dirMode);
  } catch (_e) {
    // Best-effort permission hardening/restoration.
  }
}

function sandboxEnv(workDir: string): { [name: string]: string } {
  let env: { [name: string]: string } = {};
  const pathVal = process.env.PATH;
  if (pathVal !== null && pathVal !== "") env.PATH = pathVal;
  env.HOME = workDir.clone();
  env.TMPDIR = workDir.clone();
  env.FISH_CACHE_DIR = join(workDir, "cache");
  env.NO_COLOR = "1";
  return env;
}

function runSandboxedDoc(
  fishc: string,
  srcDir: string,
  outDir: string,
  workDir: string,
): { status: i64; stdout: string; stderr: string } throws IoError {
  const realFishc = realpathSync(resolve(fishc));
  const fishcDir = dirname(realFishc);
  const realSrc = realpathSync(srcDir);
  const realOut = realpathSync(outDir);
  const env = sandboxEnv(workDir);
  const launcher = resolveSandboxLauncher(
    process.platform,
    process.platform === "darwin" ? which("sandbox-exec") : null,
    process.platform === "linux" ? which("bwrap") : null,
  );
  if (launcher === null) {
    return { status: 1, stdout: "", stderr: SANDBOX_UNAVAILABLE_ERR };
  }
  if (launcher.kind === "sandbox-exec") {
    const profilePath = join(workDir, "doc.sb");
    writeFileSync(
      profilePath,
      docSandboxProfile(fishcDir, realSrc, realOut),
    );
    const res = spawnSync(
      launcher.bin,
      [
        "-D",
        `PROGRAM=${realFishc}`,
        "-f",
        profilePath,
        realFishc,
        "doc",
        "-o",
        realOut,
      ],
      { cwd: realSrc, env, timeout: DOC_BUILD_TIMEOUT_MS },
    );
    return {
      status: res.status ?? 1,
      stdout: new TextDecoder().decode(res.stdout),
      stderr: new TextDecoder().decode(res.stderr),
    };
  }
  const bwrapArgs = bwrapSandboxArgs(fishcDir, realSrc, realOut, [
    realFishc,
    "doc",
    "-o",
    realOut,
  ]);
  const res = spawnSync(launcher.bin, bwrapArgs, {
    cwd: realSrc,
    env,
    timeout: DOC_BUILD_TIMEOUT_MS,
  });
  return {
    status: res.status ?? 1,
    stdout: new TextDecoder().decode(res.stdout),
    stderr: new TextDecoder().decode(res.stderr),
  };
}

function runSandboxedTestCmd(
  fishc: string,
  srcDir: string,
  workDir: string,
  args: string[],
): { status: i64; stdout: string; stderr: string } throws IoError {
  const realFishc = realpathSync(resolve(fishc));
  const fishcDir = dirname(realFishc);
  const realSrc = realpathSync(srcDir);
  const realWork = realpathSync(workDir);
  const env = sandboxEnv(realWork);
  const launcher = resolveSandboxLauncher(
    process.platform,
    process.platform === "darwin" ? which("sandbox-exec") : null,
    process.platform === "linux" ? which("bwrap") : null,
  );
  if (launcher === null) {
    return { status: 1, stdout: "", stderr: SANDBOX_UNAVAILABLE_ERR };
  }
  if (launcher.kind === "sandbox-exec") {
    const profilePath = join(realWork, "doctest.sb");
    writeFileSync(
      profilePath,
      doctestSandboxProfile(fishcDir, realSrc, realWork),
    );
    let cmdArgs = ["-D", `PROGRAM=${realFishc}`, "-f", profilePath, realFishc];
    for (const a of args) cmdArgs.push(a);
    const res = spawnSync(launcher.bin, cmdArgs, {
      cwd: realSrc,
      env,
      timeout: DOCTEST_TIMEOUT_MS,
    });
    return {
      status: res.status ?? 1,
      stdout: new TextDecoder().decode(res.stdout),
      stderr: new TextDecoder().decode(res.stderr),
    };
  }
  let cmd = [realFishc];
  for (const a of args) cmd.push(a);
  const bwrapArgs = bwrapSandboxArgs(fishcDir, realSrc, realWork, cmd);
  const res = spawnSync(launcher.bin, bwrapArgs, {
    cwd: realSrc,
    env,
    timeout: DOCTEST_TIMEOUT_MS,
  });
  return {
    status: res.status ?? 1,
    stdout: new TextDecoder().decode(res.stdout),
    stderr: new TextDecoder().decode(res.stderr),
  };
}

// Builds `fishc doc` pages and runs doc tests for a published archive inside the capability sandbox.
export function buildVersionDocs(
  fishc: string,
  docsRoot: string,
  name: string,
  version: string,
  archive: u8[],
): DocBuildResult throws IoError {
  const scratch = mkdtempSync(join(tmpdir(), "registry-docs-"));
  const srcDir = join(scratch, name);
  const outDir = join(scratch, "_out");
  const workDir = join(scratch, "_work");
  mkdirSync(srcDir, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  mkdirSync(join(workDir, "cache"), { recursive: true });

  try {
    let files: TarFile[];
    try {
      const tarBytes = gunzipSync(archive, {
        maxOutputLength: (MAX_UNPACKED + 1024 * 1024) as i64,
      });
      files = untar(tarBytes, MAX_UNPACKED);
    } catch (e) {
      return {
        docStatus: "failed",
        doctestStatus: "error",
        passed: 0,
        failed: 0,
        skipped: 0,
        total: 0,
        pagesCount: 0,
        detail: `could not unpack archive: ${e.message}`,
        symbols: [],
      };
    }

    for (const f of files) {
      const dest = join(srcDir, f.path);
      mkdirSync(dirname(dest), { recursive: true });
      writeFileSync(dest, f.data.clone());
    }

    // Lock package source read-only before running any tool on it.
    chmodTree(srcDir, 0o555, 0o444);

    const docRun = runSandboxedDoc(fishc, srcDir, outDir, workDir);
    if (docRun.status !== 0) {
      const detail = docRun.stderr.includes("sandbox unavailable")
        ? SANDBOX_UNAVAILABLE_ERR
        : "documentation build failed";
      return {
        docStatus: "failed",
        doctestStatus: "error",
        passed: 0,
        failed: 0,
        skipped: 0,
        total: 0,
        pagesCount: 0,
        detail,
        symbols: [],
      };
    }

    // Validate generated output files: no symlinks, safe names, bounded counts and bytes.
    const generated = readdirSync(outDir);
    if (generated.length > MAX_DOC_FILES) {
      return {
        docStatus: "failed",
        doctestStatus: "error",
        passed: 0,
        failed: 0,
        skipped: 0,
        total: 0,
        pagesCount: 0,
        detail: `doc output exceeded ${MAX_DOC_FILES} files`,
        symbols: [],
      };
    }

    const pkgDocsDir = join(docsRoot, name);
    mkdirSync(pkgDocsDir, { recursive: true });
    const stageDir = mkdtempSync(join(pkgDocsDir, `.stage-${version}-`));
    const finalDir = join(pkgDocsDir, version);
    let totalBytes: usize = 0;
    let pagesCount: i64 = 0;
    let symbols: DocSymbol[] = [];

    try {
      for (const entry of generated) {
        const safe = safeDocRelPath(entry);
        if (safe === null) continue;
        const srcFile = join(outDir, entry);
        const st = lstatSync(srcFile);
        if (!st.isFile() || st.isSymbolicLink()) continue;
        const data = readFileSync(srcFile);
        if (data.length > MAX_DOC_FILE_BYTES) {
          return {
            docStatus: "failed",
            doctestStatus: "error",
            passed: 0,
            failed: 0,
            skipped: 0,
            total: 0,
            pagesCount: 0,
            detail: `doc file '${safe}' exceeded ${MAX_DOC_FILE_BYTES} bytes`,
            symbols: [],
          };
        }
        totalBytes += data.length;
        if (totalBytes > MAX_DOC_TOTAL_BYTES) {
          return {
            docStatus: "failed",
            doctestStatus: "error",
            passed: 0,
            failed: 0,
            skipped: 0,
            total: 0,
            pagesCount: 0,
            detail: `doc output exceeded ${MAX_DOC_TOTAL_BYTES} bytes`,
            symbols: [],
          };
        }
        writeFileSync(join(stageDir, safe), data.clone());
        if (safe.endsWith(".html")) {
          pagesCount++;
          if (safe !== "index.html") {
            const html = new TextDecoder().decode(data);
            for (const sym of extractSymbolsFromModuleHtml(safe, html))
              symbols.push(sym.clone());
          }
        }
      }

      writeFileSync(
        join(stageDir, "search-index.json"),
        JSON.stringify({ package: name, version, symbols: symbols.clone() }),
      );

      if (existsSync(finalDir)) rmSync(finalDir, { recursive: true, force: true });
      renameSync(stageDir, finalDir);
    } finally {
      if (existsSync(stageDir)) rmSync(stageDir, { recursive: true, force: true });
    }

    // Discover whether any doc examples exist before compiling tests.
    const listed = runSandboxedTestCmd(fishc, srcDir, workDir, [
      "test",
      "--list",
    ]);
    const hasDocExamples = listed.stdout.includes("> doc example at ");
    if (!hasDocExamples) {
      return {
        docStatus: "ready",
        doctestStatus: "none",
        passed: 0,
        failed: 0,
        skipped: 0,
        total: 0,
        pagesCount,
        detail: null,
        symbols,
      };
    }

    const testRun = runSandboxedTestCmd(fishc, srcDir, workDir, [
      "test",
      "--offline",
      "--timeout",
      "15000",
      "--reporter",
      "json",
    ]);
    const parsed = parseDoctestReport(
      testRun.stdout,
      testRun.status,
      testRun.stderr,
    );
    return {
      docStatus: "ready",
      doctestStatus: parsed.status,
      passed: parsed.passed,
      failed: parsed.failed,
      skipped: parsed.skipped,
      total: parsed.total,
      pagesCount,
      detail: parsed.detail,
      symbols,
    };
  } finally {
    chmodTree(srcDir, 0o700, 0o600);
    rmSync(scratch, { recursive: true, force: true });
  }
}

// Ranks cross-package documentation entries matching `query`, with optional package and kind filters.
export function searchDocEntries(
  entries: Ref<DocSearchEntry[]>,
  query: string,
  pkgFilter: string,
  kindFilter: string,
  limit: i64,
): DocSearchHit[] {
  const capped = limit < 1 ? 1 : limit > 100 ? 100 : limit;
  const trimmedQ = query.trim();
  const boundedQ =
    (trimmedQ.length as i64) > MAX_SEARCH_QUERY_LEN
      ? trimmedQ.slice(0, MAX_SEARCH_QUERY_LEN)
      : trimmedQ;
  const qNorm = boundedQ.toLowerCase();
  const allTerms =
    qNorm === ""
      ? []
      : qNorm.split(/\s+/).filter((t) => t !== "");
  const terms =
    (allTerms.length as i64) > MAX_SEARCH_TERMS
      ? allTerms.slice(0, MAX_SEARCH_TERMS)
      : allTerms;
  const pkgNorm = pkgFilter.trim().toLowerCase();
  const kindNorm = kindFilter.trim().toLowerCase();
  let hits: DocSearchHit[] = [];

  for (const e of entries) {
    if (pkgNorm !== "" && e.pkg.toLowerCase() !== pkgNorm) continue;
    if (kindNorm !== "" && e.kind.toLowerCase() !== kindNorm) continue;
    const symLow = e.symbol.toLowerCase();
    const pkgLow = e.pkg.toLowerCase();
    const modLow = e.module.toLowerCase();
    const sigLow = e.signature.toLowerCase();
    const sumLow = e.summary.toLowerCase();
    const snipLow = e.snippet.toLowerCase();

    let score: i64 = 0;
    if (terms.length === 0) {
      score = 1;
    } else {
      let matchedAll = true;
      for (const term of terms) {
        let termScore: i64 = 0;
        if (symLow === term) termScore += 100;
        else if (symLow.startsWith(term)) termScore += 60;
        else if (symLow.includes(term)) termScore += 40;
        if (pkgLow === term) termScore += 30;
        else if (pkgLow.includes(term)) termScore += 20;
        if (sigLow.includes(term)) termScore += 15;
        if (sumLow.includes(term)) termScore += 10;
        if (snipLow.includes(term) || modLow.includes(term)) termScore += 5;
        if (termScore === 0) {
          matchedAll = false;
          break;
        }
        score += termScore;
      }
      if (!matchedAll) continue;
      if (symLow === qNorm) score += 100;
    }

    const anchor = e.symbol.includes(".")
      ? e.symbol.slice(0, e.symbol.indexOf("."))
      : e.symbol;
    let encodedAnchor = anchor.clone();
    try {
      encodedAnchor = encodeURIComponent(anchor);
    } catch (_e) {}
    hits.push({
      pkg: e.pkg.clone(),
      version: e.version.clone(),
      module: e.module.clone(),
      symbol: e.symbol.clone(),
      kind: e.kind.clone(),
      signature: e.signature.clone(),
      summary: e.summary.clone(),
      snippet: e.snippet.clone(),
      url: `/docs/${e.pkg}/${e.version}/${e.page}#${encodedAnchor}`,
      doctestStatus: e.doctestStatus.clone(),
      badgeUrl: `/badge/${e.pkg}/${e.version}/doctests.svg`,
      score,
    });
  }

  hits.sort((a, b) => {
    if (b.score !== a.score) return b.score > a.score ? 1 : -1;
    if (a.pkg !== b.pkg) return a.pkg < b.pkg ? -1 : 1;
    if (a.symbol !== b.symbol) return a.symbol < b.symbol ? -1 : 1;
    return 0;
  });

  if ((hits.length as i64) > capped) {
    return hits.slice(0, capped);
  }
  return hits;
}

const SEARCH_STYLE =
  "body{font:15px/1.55 system-ui,sans-serif;max-width:58rem;margin:2rem auto;padding:0 1rem;color:#222}header{display:flex;justify-content:space-between;align-items:baseline;border-bottom:1px solid #ddd;padding-bottom:.75rem;margin-bottom:1.25rem}form{display:flex;gap:.5rem;flex-wrap:wrap;margin-bottom:1.5rem}input,select,button{font:inherit;padding:.45rem .65rem;border:1px solid #ccc;border-radius:4px}input[name=q]{flex:1;min-width:14rem}button{background:#1f6feb;color:#fff;border-color:#1f6feb;cursor:pointer}.hit{border-top:1px solid #e5e5e5;padding:.85rem 0}.hit-head{display:flex;gap:.5rem;align-items:center;flex-wrap:wrap}.kind{font-size:.8em;padding:.1rem .4rem;border-radius:3px;background:#eef;color:#335}.pkg{font-size:.9em;color:#555}pre{background:#f5f5f5;padding:.5rem .7rem;overflow:auto;border-radius:4px;margin:.4rem 0}code{font-family:ui-monospace,monospace}.summary{margin:.3rem 0}.pkgs{list-style:none;padding:0}.pkgs li{display:flex;align-items:center;gap:.75rem;padding:.45rem 0;border-top:1px solid #eee}@media(prefers-color-scheme:dark){body{background:#141414;color:#e0e0e0}header,.hit,.pkgs li{border-color:#333}input,select{background:#1f1f1f;color:#e0e0e0;border-color:#444}pre{background:#1e1e1e}.kind{background:#233;color:#9cf}.pkg{color:#aaa}}";

// Renders the cross-package documentation search and package directory HTML page.
export function renderSearchPage(
  query: string,
  pkgFilter: string,
  kindFilter: string,
  hits: Ref<DocSearchHit[]>,
  packages: Ref<PackageDocSummary[]>,
): string {
  const qEsc = escapeHtml(query);
  const pkgEsc = escapeHtml(pkgFilter);
  const kindEsc = escapeHtml(kindFilter);
  let body = `<header><h1>Fish Registry Docs</h1><a href="/docs">All Packages</a></header>\n`;
  body += `<form action="/docs/search" method="get">`;
  body += `<input name="q" value="${qEsc}" placeholder="Search symbols, signatures, and docs across packages..." aria-label="Search documentation">`;
  body += `<input name="pkg" value="${pkgEsc}" placeholder="Package (optional)" aria-label="Package filter">`;
  body += `<input name="kind" value="${kindEsc}" placeholder="Kind (function, class, type...)" aria-label="Symbol kind filter">`;
  body += `<button type="submit">Search</button></form>\n`;

  if (query.trim() !== "" || pkgFilter.trim() !== "" || kindFilter.trim() !== "") {
    body += `<p>${hits.length} result${hits.length === 1 ? "" : "s"}</p>\n`;
    for (const h of hits) {
      body += `<article class="hit">`;
      body += `<div class="hit-head"><span class="kind">${escapeHtml(h.kind)}</span>`;
      body += `<a href="${escapeHtml(h.url)}"><strong>${escapeHtml(h.symbol)}</strong></a>`;
      body += `<span class="pkg"><a href="/docs/${escapeHtml(h.pkg)}/${escapeHtml(h.version)}/index.html">${escapeHtml(h.pkg)}@${escapeHtml(h.version)}</a> (${escapeHtml(h.module)})</span>`;
      body += `<img src="${escapeHtml(h.badgeUrl)}" alt="doctests ${escapeHtml(h.doctestStatus)}"></div>`;
      if (h.signature !== "")
        body += `<pre><code>${escapeHtml(h.signature)}</code></pre>`;
      if (h.summary !== "")
        body += `<p class="summary">${escapeHtml(h.summary)}</p>`;
      else if (h.snippet !== "")
        body += `<p class="summary">${escapeHtml(h.snippet)}</p>`;
      body += `</article>\n`;
    }
  } else {
    body += `<h2>Published Package Documentation</h2>\n`;
    if (packages.length === 0) {
      body += `<p>No documented packages published yet.</p>\n`;
    } else {
      body += `<ul class="pkgs">\n`;
      for (const p of packages) {
        body += `<li><a href="/docs/${escapeHtml(p.name)}/${escapeHtml(p.version)}/index.html"><strong>${escapeHtml(p.name)}</strong> ${escapeHtml(p.version)}</a>`;
        body += `<img src="/badge/${escapeHtml(p.name)}/${escapeHtml(p.version)}/doctests.svg" alt="doctests ${escapeHtml(p.doctestStatus)}"></li>\n`;
      }
      body += `</ul>\n`;
    }
  }

  return `<!doctype html>\n<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>${query.trim() !== "" ? `Search: ${qEsc} - ` : ""}Fish Registry Docs</title><style>${SEARCH_STYLE}</style></head><body>\n${body}</body></html>\n`;
}
