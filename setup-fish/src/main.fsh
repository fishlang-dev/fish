// The setup-fish GitHub Action, compiled with `fishc build --target js --lib` and driven by
// `setup-fish/dist/index.js`. Resolves the release version, ensures clang 15 or newer is on PATH,
// restores fishc from cache or downloads, verifies sha256, unpacks, and smoke-tests it, and writes
// GITHUB_PATH and GITHUB_OUTPUT.
import { basename, join } from "std:path";

export type ExecResult = {
  status: i64;
  stdout: string;
  stderr: string;
};

export type SetupHost = {
  env: (name: string) => string;
  platform: () => string;
  arch: () => string;
  pid: () => i64;
  which: (cmd: string, pathPrepend: string) => string;
  exec: (cmd: string, args: string[], pathPrepend: string) => ExecResult;
  isExecutable: (path: string) => boolean;
  mkdir: (path: string) => void;
  rmrf: (path: string) => void;
  symlink: (target: string, linkPath: string) => void;
  readFile: (path: string) => string;
  writeFile: (path: string, content: string) => void;
  appendFile: (path: string, content: string) => void;
  sha256File: (path: string) => string;
  log: (msg: string) => void;
  error: (msg: string) => void;
};

const CLANG_CANDIDATES = [
  "clang",
  "clang-21",
  "clang-20",
  "clang-19",
  "clang-18",
  "clang-17",
  "clang-16",
  "clang-15",
];

function fail(host: Ref<SetupHost>, message: string): i64 {
  host.error(`::error::setup-fish: ${message}`);
  return 1;
}

export function mapArch(raw: string): string {
  if (raw === "x64" || raw === "x86_64" || raw === "amd64") return "x64";
  if (raw === "arm64" || raw === "aarch64") return "arm64";
  return "";
}

export function mapOs(raw: string): string {
  if (raw === "darwin" || raw === "Darwin") return "darwin";
  if (raw === "linux" || raw === "Linux") return "linux";
  return "";
}

export function parseClangMajor(versionOutput: string): i64 {
  const marker = "clang version ";
  const at = versionOutput.indexOf(marker);
  if (at < 0) return 0;
  let i = (at + (marker.length as i64)) as usize;
  let digits = "";
  while (i < versionOutput.length) {
    const ch = versionOutput.slice(i as i64, (i + 1) as i64);
    if (ch >= "0" && ch <= "9") {
      digits += ch;
      i += 1;
    } else {
      break;
    }
  }
  if (digits === "") return 0;
  let n: i64 = 0;
  for (let k: usize = 0; k < digits.length; k++) {
    const d = digits.charCodeAt(k) - 48;
    n = n * 10 + (d as i64);
  }
  return n;
}

type FoundClang = {
  path: string;
  major: i64;
};

function findClang(host: Ref<SetupHost>, pathPrepend: string): FoundClang {
  let bestPath = "";
  let bestMajor: i64 = 0;
  for (const cc of CLANG_CANDIDATES) {
    const found = host.which(cc, pathPrepend);
    if (found === "") continue;
    const res = host.exec(found, ["--version"], pathPrepend);
    if (res.status !== 0) continue;
    const major = parseClangMajor(res.stdout);
    if (major >= 15 && major > bestMajor) {
      bestPath = found;
      bestMajor = major;
    }
  }
  return { path: bestPath, major: bestMajor };
}

function firstToken(text: string): string {
  const trimmed = text.trim();
  let i: usize = 0;
  while (i < trimmed.length) {
    const ch = trimmed.slice(i as i64, (i + 1) as i64);
    if (ch === " " || ch === "\t" || ch === "\r" || ch === "\n") break;
    i += 1;
  }
  return trimmed.slice(0, i as i64).toLowerCase();
}

function isValidRepo(repo: string): boolean {
  if (!repo.startsWith("https://") && !repo.startsWith("http://")) return false;
  const hostStart: usize = repo.startsWith("https://") ? 8 : 7;
  if (repo.length <= hostStart) return false;
  for (let i: usize = 0; i < repo.length; i++) {
    const c = repo.charCodeAt(i);
    if (c <= 32 || c >= 127) return false;
  }
  return true;
}

function isValidVersion(version: string): boolean {
  if (version === "" || version.includes("..")) return false;
  for (let i: usize = 0; i < version.length; i++) {
    const c = version.charCodeAt(i);
    const ok =
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c === 46 ||
      c === 95 ||
      c === 43 ||
      c === 45;
    if (!ok) return false;
  }
  return true;
}

function resolveVersion(host: Ref<SetupHost>, repo: string): string {
  const raw = host.env("INPUT_VERSION").trim();
  let version = raw === "" ? "latest" : raw;
  if (version === "latest") {
    const res = host.exec(
      "curl",
      [
        "-fsSLI",
        "-o",
        "/dev/null",
        "-w",
        "%{url_effective}",
        `${repo}/releases/latest`,
      ],
      "",
    );
    if (res.status !== 0) return "";
    const url = res.stdout.trim();
    const slash = url.lastIndexOf("/");
    const tag = slash >= 0 ? url.slice(slash + 1) : url;
    if (!tag.startsWith("v")) return "__NO_RELEASE__";
    version = tag;
  }
  return version.startsWith("v") ? version.slice(1) : version;
}

export function runSetup(host: SetupHost): i64 {
  const rawArch = host.arch();
  const arch = mapArch(rawArch);
  if (arch === "") {
    return fail(host, `fishc has no release for ${rawArch} processors`);
  }
  const rawOs = host.platform();
  const os = mapOs(rawOs);
  if (os === "") {
    return fail(host, `fishc runs on macOS and Linux runners, not ${rawOs}`);
  }

  const repoEnv = host.env("FISHC_REPO").trim();
  const repo =
    repoEnv === "" ? "https://github.com/fishlang-dev/fish" : repoEnv;
  if (!isValidRepo(repo)) {
    return fail(host, `invalid FISHC_REPO '${repo}'`);
  }
  const homeEnv = host.env("FISHC_HOME").trim();
  const home = homeEnv === "" ? join(host.env("HOME"), ".fishc") : homeEnv;
  const bin = join(home, "bin");
  const githubOutput = host.env("GITHUB_OUTPUT");
  const githubPath = host.env("GITHUB_PATH");

  const version = resolveVersion(host, repo);
  if (version === "") {
    return fail(host, `couldn't reach ${repo}`);
  }
  if (version === "__NO_RELEASE__") {
    return fail(host, `${repo} has no release yet`);
  }
  if (!isValidVersion(version)) {
    return fail(host, `invalid version '${version}'`);
  }

  const target = `${arch}-${os}`;
  const name = `fishc-${version}-${target}`;

  // Step 1: ensure clang 15+ before installing fishc so the hello-world build has a clang.
  const wantClang = host.env("INPUT_CLANG").trim() !== "false";
  let addedBinToPath = false;
  if (wantClang) {
    let found = findClang(host, "");
    if (
      found.path === "" &&
      os === "linux" &&
      host.which("apt-get", "") !== ""
    ) {
      const upd = host.exec("sudo", ["apt-get", "update", "-qq"], "");
      if (upd.status === 0) {
        host.exec("sudo", ["apt-get", "install", "-y", "-qq", "clang"], "");
      }
      found = findClang(host, "");
    }
    if (found.path === "") {
      if (os === "darwin") {
        return fail(
          host,
          "fishc needs clang 15 or newer; this runner has none (xcode-select --install)",
        );
      }
      return fail(
        host,
        "fishc needs clang 15 or newer, and none could be found or installed",
      );
    }
    host.mkdir(bin);
    if (basename(found.path) !== "clang") {
      host.symlink(found.path, join(bin, "clang"));
    }
    if (githubPath !== "") {
      host.appendFile(githubPath, `${bin}\n`);
      addedBinToPath = true;
    }
    host.log(`using ${found.path}, clang ${found.major}`);
  }

  // Step 2: restore from cache or download, verify sha256, unpack, and smoke-test.
  host.mkdir(bin);
  const fishcBin = join(home, name, "bin", "fishc");
  const linkedBin = join(bin, "fishc");
  const useCache = host.env("INPUT_CACHE").trim() !== "false";

  if (useCache && host.isExecutable(fishcBin)) {
    host.symlink(fishcBin, linkedBin);
    host.log(`fishc ${version} restored from the cache`);
  } else {
    if (host.which("curl", "") === "") {
      return fail(host, "curl is needed to download fishc");
    }
    if (host.which("tar", "") === "") {
      return fail(host, "tar is needed to unpack fishc");
    }
    const runnerTemp = host.env("RUNNER_TEMP").trim();
    const tmpDir = host.env("TMPDIR").trim();
    const tmpBase =
      runnerTemp !== "" ? runnerTemp : tmpDir !== "" ? tmpDir : "/tmp";
    const work = join(tmpBase, `setup-fish-${host.pid()}`);
    host.rmrf(work);
    host.mkdir(work);
    try {
      const tag = `v${version}`;
      const tarball = join(work, `${name}.tar.gz`);
      const shaFile = join(work, `${name}.tar.gz.sha256`);
      host.log(`downloading fishc ${version} for ${target}`);
      const dl = host.exec(
        "curl",
        [
          "-fsSL",
          "-o",
          tarball,
          `${repo}/releases/download/${tag}/${name}.tar.gz`,
        ],
        "",
      );
      if (dl.status !== 0) {
        return fail(
          host,
          `there is no ${tag} build for ${target}; the releases are at ${repo}/releases`,
        );
      }
      const dlSha = host.exec(
        "curl",
        [
          "-fsSL",
          "-o",
          shaFile,
          `${repo}/releases/download/${tag}/${name}.tar.gz.sha256`,
        ],
        "",
      );
      if (dlSha.status !== 0) {
        return fail(host, `${tag} has no sha256 for ${name}.tar.gz`);
      }
      const want = firstToken(host.readFile(shaFile));
      const got = host.sha256File(tarball).toLowerCase();
      if (got !== want) {
        return fail(
          host,
          `${name}.tar.gz has sha256 ${got}, and the release says ${want}`,
        );
      }
      host.mkdir(home);
      host.mkdir(bin);
      host.rmrf(join(home, name));
      const unpack = host.exec("tar", ["-xzf", tarball, "-C", home], "");
      if (unpack.status !== 0) {
        return fail(host, `couldn't unpack ${name}.tar.gz`);
      }
      if (!host.isExecutable(fishcBin)) {
        return fail(host, `${name}.tar.gz holds no bin/fishc`);
      }
      host.symlink(fishcBin, linkedBin);
      host.log(`installed ${join(home, name)}, linked as ${linkedBin}`);

      const clangNow = findClang(host, bin);
      if (clangNow.major >= 15) {
        host.log(
          "checking fishc with a hello world (the first build compiles its runtime once)",
        );
        const helloSrc = join(work, "hello.fsh");
        const helloOut = join(work, "hello");
        host.writeFile(
          helloSrc,
          'function main() {\n  console.log("hello from fish");\n}\n',
        );
        const built = host.exec(
          linkedBin,
          ["build", helloSrc, "-o", helloOut],
          bin,
        );
        if (built.status !== 0) {
          return fail(
            host,
            `fishc couldn't build a hello world; report it at ${repo}/issues`,
          );
        }
        const ran = host.exec(helloOut, [], bin);
        if (ran.status !== 0 || ran.stdout.trim() !== "hello from fish") {
          return fail(
            host,
            `fishc couldn't build a hello world; report it at ${repo}/issues`,
          );
        }
        host.log("fishc works");
      }
    } finally {
      host.rmrf(work);
    }
  }

  if (githubPath !== "" && !addedBinToPath) {
    host.appendFile(githubPath, `${bin}\n`);
  }
  if (githubOutput !== "") {
    host.appendFile(githubOutput, `version=${version}\nfishc=${fishcBin}\n`);
  }

  const ver = host.exec(linkedBin, ["--version"], bin);
  if (ver.status !== 0) {
    return fail(host, `${linkedBin} --version exited with ${ver.status}`);
  }
  const shown = ver.stdout.trim();
  if (shown !== "") host.log(shown);
  return 0;
}
