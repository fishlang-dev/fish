const $fsh = (() => {
  const G = globalThis;
  const RELEASE = false;
  const WIDTH = { i8: 8, i16: 16, i32: 32, i64: 64, isize: 64, i128: 128, u8: 8, u16: 16, u32: 32, u64: 64, usize: 64, u128: 128 };
  const SIGNED = { i8: true, i16: true, i32: true, i64: true, isize: true, i128: true };
  const BIG = { i128: true, u64: true, u128: true, bigint: true };
  const SAFE = { i64: true, isize: true, usize: true };
  const VERB = { "+": "add", "-": "subtract", "*": "multiply", "**": "multiply", "/": "divide", "%": "calculate the remainder" };
  class Panic extends G.Error {}
  function panic(reason, at) {
    const text = "panicked at " + at + ":\n" + reason + "\n";
    const p = G.process;
    if (p !== undefined && p.stderr !== undefined) {
      p.stderr.write(text);
      p.exitCode = 101;
    } else G.console.error(text.slice(0, -1));
    throw new Panic(reason);
  }
  function limits(t) {
    const bits = G.BigInt(WIDTH[t]);
    return SIGNED[t] === true ? [-(1n << (bits - 1n)), (1n << (bits - 1n)) - 1n] : [0n, (1n << bits) - 1n];
  }
  function wrapped(r, t) {
    return SIGNED[t] === true ? G.BigInt.asIntN(WIDTH[t], r) : G.BigInt.asUintN(WIDTH[t], r);
  }
  function out(r, t, verb, at) {
    if (BIG[t] === true) return r;
    const n = G.Number(r);
    if (SAFE[t] === true && !G.Number.isSafeInteger(n)) return panic("attempt to " + verb + " with overflow", at);
    return n;
  }
  function fits(r, t, verb, at) {
    if (t === "bigint") return r;
    const [lo, hi] = limits(t);
    if (r < lo || r > hi) {
      if (!RELEASE) return panic("attempt to " + verb + " with overflow", at);
      r = wrapped(r, t);
    }
    return BIG[t] === true ? r : G.Number(r);
  }
  function ar(op, a, b, t, at, verb) {
    const v = verb === undefined ? VERB[op] : verb;
    if ((op === "/" || op === "%") && (b === 0 || b === 0n)) return panic(t === "bigint" ? "Division by zero" : op === "/" ? "attempt to divide by zero" : "attempt to calculate the remainder with a divisor of zero", at);
    if (SAFE[t] === true) {
      const r = (op === "+" ? a + b : op === "-" ? a - b : op === "*" ? a * b : op === "**" ? a ** b : op === "/" ? (a - (a % b)) / b : a % b) + 0;
      if (!G.Number.isSafeInteger(r) || (t === "usize" && r < 0)) return panic("attempt to " + v + " with overflow", at);
      return r;
    }
    const A = G.BigInt(a);
    const B = G.BigInt(b);
    if ((op === "/" || op === "%") && t !== "bigint" && SIGNED[t] === true && B === -1n && A === limits(t)[0]) return panic("attempt to " + v + " with overflow", at);
    if (op === "**" && B < 0n) return panic("Exponent must be non-negative", at);
    return fits(op === "+" ? A + B : op === "-" ? A - B : op === "*" ? A * B : op === "**" ? A ** B : op === "/" ? A / B : A % B, t, v, at);
  }
  function made(v, from, to) {
    if (to === "f64") return G.Number(v);
    if (to === "f32") return G.Math.fround(G.Number(v));
    if (from === "f64" || from === "f32") {
      if (G.Number.isNaN(v)) return 0n;
      if (to === "bigint") return G.BigInt(G.Math.trunc(v));
      const [lo, hi] = limits(to);
      return v <= G.Number(lo) ? lo : v >= G.Number(hi) ? hi : G.BigInt(G.Math.trunc(v));
    }
    const r = G.BigInt(v);
    return to === "bigint" ? r : wrapped(r, to);
  }
  function held(r, to, at) {
    if (BIG[to] === true || typeof r !== "bigint") return r;
    const n = G.Number(r);
    if (!G.Number.isSafeInteger(n)) return panic("attempt to convert to " + to + " with overflow", at);
    return n;
  }
  function cast(v, from, to, at) {
    return held(made(v, from, to), to, at);
  }
  function at(xs, i, place) {
    if (i < 0 || i >= xs.length) return panic("index out of bounds: the len is " + xs.length + " but the index is " + i, place);
    return xs[i];
  }
  function own(o, k, v) {
    if (k === "__proto__") G.Object.defineProperty(o, k, { value: v, writable: true, enumerable: true, configurable: true });
    else o[k] = v;
  }
  const BLANK = {};
  function clone(v) {
    if (typeof v !== "object" || v === null) return v;
    if (G.Array.isArray(v)) return v.map(clone);
    const from = G.Object.getPrototypeOf(v);
    if (from === G.Object.prototype) {
      const o = { ...v };
      for (const k in o) if (typeof o[k] === "object") o[k] = clone(o[k]);
      return o;
    }
    if (v instanceof G.Map) return new v.constructor([...v].map(([k, x]) => [clone(k), clone(x)]));
    if (v instanceof G.Set) return new v.constructor([...v].map(clone));
    if (v instanceof Lazy) return v.again();
    if (v instanceof G.Promise) {
      const p = v.then(clone);
      p.catch(() => {});
      return p;
    }
    if (v instanceof G.RegExp || v[G.Symbol.toStringTag] !== undefined) return v;
    const o = v.$fsh_copy !== undefined ? new from.constructor(BLANK) : G.Object.create(from);
    for (const k of G.Object.keys(v)) own(o, k, clone(v[k]));
    if (v.$fsh_copy !== undefined) o.$fsh_copy(v, clone);
    return o;
  }
  function pass(e) {
    if (e instanceof Panic) throw e;
  }
  class Inner {
    constructor(e) {
      this.e = e;
    }
  }
  function convert(e, wrap, inside) {
    pass(e);
    const to = e instanceof Inner ? e.e : wrap === undefined ? e : wrap(e);
    throw inside ? new Inner(to) : to;
  }
  function once(f) {
    let made = false;
    let v;
    const read = () => {
      if (!made) {
        v = f();
        made = true;
      }
      return v;
    };
    read.set = (x) => {
      v = x;
      made = true;
    };
    return read;
  }
  const Lazy = class Promise extends G.Promise {
    static get [G.Symbol.species]() {
      return G.Promise;
    }
    #run;
    #made;
    constructor(run) {
      super(() => {});
      this.#run = run;
    }
    go() {
      return (this.#made ??= this.#run());
    }
    again() {
      return new Lazy(this.#run);
    }
    then(a, b) {
      return this.go().then(a, b);
    }
  };
  const go = (v) => (v instanceof Lazy ? v.go() : v);
  function text(v) {
    return typeof v === "bigint" ? G.String(v) : v;
  }
  const failed = (e) => typeof e === "object" && e !== null && "stack" in e && "message" in e;
  const shown = (e) => (failed(e) ? "[" + e.name + ": " + e.message + "]" : typeof e === "object" && e !== null ? e.constructor.name : G.String(e));
  const ended = (e) => {
    if (e instanceof Panic) return;
    if (e instanceof G.Error) throw e;
    G.console.error("Error:", failed(e) ? shown(e) : e);
    if (G.process !== undefined) G.process.exitCode = 1;
  };
  const hold = (p, failed = ended) => {
    const alive = G.setInterval(() => {}, 1000000000);
    p.finally(() => G.clearInterval(alive)).catch(failed);
  };
  const start = (v) => (v instanceof G.Promise ? hold(go(v)) : v);
  return { Panic, panic, ar, cast, at, clone, BLANK, own, pass, once, go, start, text };
})();

function mapArch(raw) {
  if ((((raw === "x64") || (raw === "x86_64")) || (raw === "amd64"))) {
    return "x64";
  }
  if (((raw === "arm64") || (raw === "aarch64"))) {
    return "arm64";
  }
  return "";
}
function mapOs(raw) {
  if (((raw === "darwin") || (raw === "Darwin"))) {
    return "darwin";
  }
  if (((raw === "linux") || (raw === "Linux"))) {
    return "linux";
  }
  return "";
}
function parseClangMajor(versionOutput) {
  const marker = "clang version ";
  const at = versionOutput.indexOf(marker);
  if ((at < 0)) {
    return 0;
  }
  let i = $fsh.cast($fsh.ar("+", at, $fsh.cast(marker.length, "usize", "i64", "setup-fish/src/main.fsh:64:18"), "i64", "setup-fish/src/main.fsh:64:12"), "i64", "usize", "setup-fish/src/main.fsh:64:12");
  let digits = "";
  while ((i < versionOutput.length)) {
    const ch = versionOutput.slice($fsh.cast(i, "usize", "i64", "setup-fish/src/main.fsh:67:36"), $fsh.cast($fsh.ar("+", i, 1, "usize", "setup-fish/src/main.fsh:67:47"), "usize", "i64", "setup-fish/src/main.fsh:67:47"));
    if (((ch >= "0") && (ch <= "9"))) {
      (digits += ch);
      (i = $fsh.ar("+", i, 1, "usize", "setup-fish/src/main.fsh:70:7"));
    } else {
      break;
    }
  }
  if ((digits === "")) {
    return 0;
  }
  let n = 0;
  for (let k = 0; (k < digits.length); (($fshOld) => (k = $fsh.ar("+", $fshOld, 1, "usize", "setup-fish/src/main.fsh:77:45"), $fshOld))(k)) {
    const d = $fsh.ar("-", $fsh.at(digits, k, "setup-fish/src/main.fsh:78:15").charCodeAt(0), 48, "u16", "setup-fish/src/main.fsh:78:15");
    (n = $fsh.ar("+", $fsh.ar("*", n, 10, "i64", "setup-fish/src/main.fsh:79:9"), $fsh.cast(d, "u16", "i64", "setup-fish/src/main.fsh:79:19"), "i64", "setup-fish/src/main.fsh:79:9"));
  }
  return n;
}
function runSetup(host) {
  const rawArch = host.arch();
  const arch = mapArch(rawArch);
  if ((arch === "")) {
    return fail(host, `fishc has no release for ${rawArch} processors`);
  }
  const rawOs = host.platform();
  const os = mapOs(rawOs);
  if ((os === "")) {
    return fail(host, `fishc runs on macOS and Linux runners, not ${rawOs}`);
  }
  const repoEnv = host.env("FISHC_REPO").trim();
  const repo = ((repoEnv === "") ? "https://github.com/fishlang-dev/fish" : repoEnv);
  if ((!isValidRepo(repo))) {
    return fail(host, `invalid FISHC_REPO '${repo}'`);
  }
  const homeEnv = host.env("FISHC_HOME").trim();
  const home = ((homeEnv === "") ? join(host.env("HOME"), ".fishc") : homeEnv);
  const bin = join(home, "bin");
  const githubOutput = host.env("GITHUB_OUTPUT");
  const githubPath = host.env("GITHUB_PATH");
  const version = resolveVersion(host, repo);
  if ((version === "")) {
    return fail(host, `couldn't reach ${repo}`);
  }
  if ((version === "__NO_RELEASE__")) {
    return fail(host, `${repo} has no release yet`);
  }
  if ((!isValidVersion(version))) {
    return fail(host, `invalid version '${version}'`);
  }
  const target = `${arch}-${os}`;
  const name = `fishc-${version}-${target}`;
  const wantClang = (host.env("INPUT_CLANG").trim() !== "false");
  let addedBinToPath = false;
  if (wantClang) {
    let found = findClang(host, "");
    if ((((found.path === "") && (os === "linux")) && (host.which("apt-get", "") !== ""))) {
      const upd = host.exec("sudo", ["apt-get", "update", "-qq"], "");
      if ((upd.status === 0)) {
        $fsh.start(host.exec("sudo", ["apt-get", "install", "-y", "-qq", "clang"], ""));
      }
      (found = findClang(host, ""));
    }
    if ((found.path === "")) {
      if ((os === "darwin")) {
        return fail(host, "fishc needs clang 15 or newer; this runner has none (xcode-select --install)");
      }
      return fail(host, "fishc needs clang 15 or newer, and none could be found or installed");
    }
    $fsh.start(host.mkdir(bin));
    if ((basename(found.path) !== "clang")) {
      $fsh.start(host.symlink(found.path, join(bin, "clang")));
    }
    if ((githubPath !== "")) {
      $fsh.start(host.appendFile(githubPath, `${bin}\n`));
      (addedBinToPath = true);
    }
    $fsh.start(host.log(`using ${found.path}, clang ${found.major}`));
  }
  $fsh.start(host.mkdir(bin));
  const fishcBin = join(home, name, "bin", "fishc");
  const linkedBin = join(bin, "fishc");
  const useCache = (host.env("INPUT_CACHE").trim() !== "false");
  if ((useCache && host.isExecutable(fishcBin))) {
    $fsh.start(host.symlink(fishcBin, linkedBin));
    $fsh.start(host.log(`fishc ${version} restored from the cache`));
  } else {
    if ((host.which("curl", "") === "")) {
      return fail(host, "curl is needed to download fishc");
    }
    if ((host.which("tar", "") === "")) {
      return fail(host, "tar is needed to unpack fishc");
    }
    const runnerTemp = host.env("RUNNER_TEMP").trim();
    const tmpDir = host.env("TMPDIR").trim();
    const tmpBase = ((runnerTemp !== "") ? runnerTemp : ((tmpDir !== "") ? tmpDir : "/tmp"));
    const work = join(tmpBase, `setup-fish-${host.pid()}`);
    $fsh.start(host.rmrf(work));
    $fsh.start(host.mkdir(work));
    {
    let $fshOver8206 = false;
    try {
      const tag = `v${version}`;
      const tarball = join(work, `${name}.tar.gz`);
      const shaFile = join(work, `${name}.tar.gz.sha256`);
      $fsh.start(host.log(`downloading fishc ${version} for ${target}`));
      const dl = host.exec("curl", ["-fsSL", "-o", tarball, `${repo}/releases/download/${tag}/${name}.tar.gz`], "");
      if ((dl.status !== 0)) {
        return fail(host, `there is no ${tag} build for ${target}; the releases are at ${repo}/releases`);
      }
      const dlSha = host.exec("curl", ["-fsSL", "-o", shaFile, `${repo}/releases/download/${tag}/${name}.tar.gz.sha256`], "");
      if ((dlSha.status !== 0)) {
        return fail(host, `${tag} has no sha256 for ${name}.tar.gz`);
      }
      const want = firstToken(host.readFile(shaFile));
      const got = host.sha256File(tarball).toLowerCase();
      if ((got !== want)) {
        return fail(host, `${name}.tar.gz has sha256 ${got}, and the release says ${want}`);
      }
      $fsh.start(host.mkdir(home));
      $fsh.start(host.mkdir(bin));
      $fsh.start(host.rmrf(join(home, name)));
      const unpack = host.exec("tar", ["-xzf", tarball, "-C", home], "");
      if ((unpack.status !== 0)) {
        return fail(host, `couldn't unpack ${name}.tar.gz`);
      }
      if ((!host.isExecutable(fishcBin))) {
        return fail(host, `${name}.tar.gz holds no bin/fishc`);
      }
      $fsh.start(host.symlink(fishcBin, linkedBin));
      $fsh.start(host.log(`installed ${join(home, name)}, linked as ${linkedBin}`));
      const clangNow = findClang(host, bin);
      if ((clangNow.major >= 15)) {
        $fsh.start(host.log("checking fishc with a hello world (the first build compiles its runtime once)"));
        const helloSrc = join(work, "hello.fsh");
        const helloOut = join(work, "hello");
        $fsh.start(host.writeFile(helloSrc, "function main() {\n  console.log(\"hello from fish\");\n}\n"));
        const built = host.exec(linkedBin, ["build", helloSrc, "-o", helloOut], bin);
        if ((built.status !== 0)) {
          return fail(host, `fishc couldn't build a hello world; report it at ${repo}/issues`);
        }
        const ran = host.exec(helloOut, [], bin);
        if (((ran.status !== 0) || (ran.stdout.trim() !== "hello from fish"))) {
          return fail(host, `fishc couldn't build a hello world; report it at ${repo}/issues`);
        }
        $fsh.start(host.log("fishc works"));
      }
    } catch ($e) {
      $fshOver8206 = $e instanceof $fsh.Panic;
      throw $e;
    } finally {
      if (!$fshOver8206) {
        $fsh.start(host.rmrf(work));
      }
    }
    }
  }
  if (((githubPath !== "") && (!addedBinToPath))) {
    $fsh.start(host.appendFile(githubPath, `${bin}\n`));
  }
  if ((githubOutput !== "")) {
    $fsh.start(host.appendFile(githubOutput, `version=${version}\nfishc=${fishcBin}\n`));
  }
  const ver = host.exec(linkedBin, ["--version"], bin);
  if ((ver.status !== 0)) {
    return fail(host, `${linkedBin} --version exited with ${ver.status}`);
  }
  const shown = ver.stdout.trim();
  if ((shown !== "")) {
    $fsh.start(host.log(shown));
  }
  return 0;
}
function fail(host, message) {
  $fsh.start(host.error(`::error::setup-fish: ${message}`));
  return 1;
}
function isValidRepo(repo) {
  if (((!repo.startsWith("https://")) && (!repo.startsWith("http://")))) {
    return false;
  }
  const hostStart = (repo.startsWith("https://") ? 8 : 7);
  if ((repo.length <= hostStart)) {
    return false;
  }
  for (let i = 0; (i < repo.length); (($fshOld) => (i = $fsh.ar("+", $fshOld, 1, "usize", "setup-fish/src/main.fsh:121:43"), $fshOld))(i)) {
    const c = $fsh.at(repo, i, "setup-fish/src/main.fsh:122:15").charCodeAt(0);
    if (((c <= 32) || (c >= 127))) {
      return false;
    }
  }
  return true;
}
function join(...args) {
  let parts = [];
  for (const arg of args) {
    if ((size_fsh11580765(arg) > 0)) {
      parts.push(arg);
    }
  }
  if ((parts.length === 0)) {
    return ".";
  }
  return normalize(parts.join("/"));
}
function resolveVersion(host, repo) {
  const raw = host.env("INPUT_VERSION").trim();
  let version = ((raw === "") ? "latest" : raw);
  if ((version === "latest")) {
    const res = host.exec("curl", ["-fsSLI", "-o", "/dev/null", "-w", "%{url_effective}", `${repo}/releases/latest`], "");
    if ((res.status !== 0)) {
      return "";
    }
    const url = res.stdout.trim();
    const slash = url.lastIndexOf("/");
    const tag = ((slash >= 0) ? url.slice($fsh.ar("+", slash, 1, "i64", "setup-fish/src/main.fsh:164:40")) : url);
    if ((!tag.startsWith("v"))) {
      return "__NO_RELEASE__";
    }
    (version = tag);
  }
  return (version.startsWith("v") ? version.slice(1) : version);
}
function isValidVersion(version) {
  if (((version === "") || version.includes(".."))) {
    return false;
  }
  for (let i = 0; (i < version.length); (($fshOld) => (i = $fsh.ar("+", $fshOld, 1, "usize", "setup-fish/src/main.fsh:130:46"), $fshOld))(i)) {
    const c = $fsh.at(version, i, "setup-fish/src/main.fsh:131:15").charCodeAt(0);
    const ok = ((((((((c >= 48) && (c <= 57)) || ((c >= 65) && (c <= 90))) || ((c >= 97) && (c <= 122))) || (c === 46)) || (c === 95)) || (c === 43)) || (c === 45));
    if ((!ok)) {
      return false;
    }
  }
  return true;
}
function findClang(host, pathPrepend) {
  let bestPath = "";
  let bestMajor = 0;
  for (const cc of const_CLANG_CANDIDATES$const()) {
    const found = host.which(cc, pathPrepend);
    if ((found === "")) {
      continue;
    }
    const res = host.exec(found, ["--version"], pathPrepend);
    if ((res.status !== 0)) {
      continue;
    }
    const major = parseClangMajor(res.stdout);
    if (((major >= 15) && (major > bestMajor))) {
      (bestPath = found);
      (bestMajor = major);
    }
  }
  return ({ path: bestPath, major: bestMajor });
}
function basename(path, suffix = null) {
  let start = 0;
  let end = $fsh.ar("-", 0, 1, "i64", "std:path:193:18", "negate");
  let matchedSlash = true;
  if ((((suffix != null) && (size_fsh11580765(suffix) > 0)) && (size_fsh11580765(suffix) <= size_fsh11580765(path)))) {
    if ((suffix === path)) {
      return "";
    }
    let extIdx = $fsh.ar("-", size_fsh11580765(suffix), 1, "i64", "std:path:197:23");
    let firstNonSlashEnd = $fsh.ar("-", 0, 1, "i64", "std:path:198:33", "negate");
    for (let i = $fsh.ar("-", size_fsh11580765(path), 1, "i64", "std:path:199:23"); (i >= 0); (i = $fsh.ar("-", i, 1, "i64", "std:path:199:47"))) {
      const code = at_fsh11580765(path, i);
      if ((code === 47)) {
        if ((!matchedSlash)) {
          (start = $fsh.ar("+", i, 1, "i64", "std:path:203:19"));
          break;
        }
      } else {
        if ((firstNonSlashEnd === $fsh.ar("-", 0, 1, "i64", "std:path:207:34", "negate"))) {
          (matchedSlash = false);
          (firstNonSlashEnd = $fsh.ar("+", i, 1, "i64", "std:path:209:30"));
        }
        if ((extIdx >= 0)) {
          if ((code === at_fsh11580765(suffix, extIdx))) {
            if (((extIdx = $fsh.ar("-", extIdx, 1, "i64", "std:path:213:17")) === $fsh.ar("-", 0, 1, "i64", "std:path:213:30", "negate"))) {
              (end = i);
            }
          } else {
            (extIdx = $fsh.ar("-", 0, 1, "i64", "std:path:215:22", "negate"));
            (end = firstNonSlashEnd);
          }
        }
      }
    }
    if ((start === end)) {
      (end = firstNonSlashEnd);
    } else {
      if ((end === $fsh.ar("-", 0, 1, "i64", "std:path:222:22", "negate"))) {
        (end = size_fsh11580765(path));
      }
    }
    return path.slice(start, end);
  }
  for (let i = $fsh.ar("-", size_fsh11580765(path), 1, "i64", "std:path:225:21"); (i >= 0); (i = $fsh.ar("-", i, 1, "i64", "std:path:225:45"))) {
    if ((at_fsh11580765(path, i) === 47)) {
      if ((!matchedSlash)) {
        (start = $fsh.ar("+", i, 1, "i64", "std:path:228:17"));
        break;
      }
    } else {
      if ((end === $fsh.ar("-", 0, 1, "i64", "std:path:231:24", "negate"))) {
        (matchedSlash = false);
        (end = $fsh.ar("+", i, 1, "i64", "std:path:233:13"));
      }
    }
  }
  if ((end === $fsh.ar("-", 0, 1, "i64", "std:path:236:15", "negate"))) {
    return "";
  }
  return path.slice(start, end);
}
function firstToken(text) {
  const trimmed = text.trim();
  let i = 0;
  while ((i < trimmed.length)) {
    const ch = trimmed.slice($fsh.cast(i, "usize", "i64", "setup-fish/src/main.fsh:110:30"), $fsh.cast($fsh.ar("+", i, 1, "usize", "setup-fish/src/main.fsh:110:41"), "usize", "i64", "setup-fish/src/main.fsh:110:41"));
    if (((((ch === " ") || (ch === "\t")) || (ch === "\r")) || (ch === "\n"))) {
      break;
    }
    (i = $fsh.ar("+", i, 1, "usize", "setup-fish/src/main.fsh:112:5"));
  }
  return trimmed.slice(0, $fsh.cast(i, "usize", "i64", "setup-fish/src/main.fsh:114:27")).toLowerCase();
}
function size_fsh11580765(s) {
  return $fsh.cast(s.length, "usize", "i64", "std:path:5:10");
}
function normalize(path) {
  if ((size_fsh11580765(path) === 0)) {
    return ".";
  }
  const isAbsolute = (at_fsh11580765(path, 0) === 47);
  const trailingSeparator = (at_fsh11580765(path, $fsh.ar("-", size_fsh11580765(path), 1, "i64", "std:path:119:38")) === 47);
  let out = normalizeString(path, (!isAbsolute));
  if ((size_fsh11580765(out) === 0)) {
    if (isAbsolute) {
      return "/";
    }
    return (trailingSeparator ? "./" : ".");
  }
  if (trailingSeparator) {
    (out = (out + "/"));
  }
  return (isAbsolute ? ("/" + out) : out);
}
const const_CLANG_CANDIDATES$const = $fsh.once(function () {
  return ["clang", "clang-21", "clang-20", "clang-19", "clang-18", "clang-17", "clang-16", "clang-15"];
});
function at_fsh11580765(s, i) {
  return (((i >= 0) && (i < size_fsh11580765(s))) ? $fsh.cast($fsh.at(s, $fsh.cast(i, "i64", "usize", "std:path:10:48"), "std:path:10:35").charCodeAt(0), "u16", "i64", "std:path:10:35") : $fsh.ar("-", 0, 1, "i64", "std:path:10:70", "negate"));
}
function normalizeString(path, allowAboveRoot) {
  let res = "";
  let lastSegmentLength = 0;
  let lastSlash = $fsh.ar("-", 0, 1, "i64", "std:path:26:24", "negate");
  let dots = 0;
  let code = 0;
  for (let i = 0; (i <= size_fsh11580765(path)); (i = $fsh.ar("+", i, 1, "i64", "std:path:29:41"))) {
    if ((i < size_fsh11580765(path))) {
      (code = at_fsh11580765(path, i));
    } else {
      if ((code === 47)) {
        break;
      } else {
        (code = 47);
      }
    }
    if ((code === 47)) {
      if (((lastSlash === $fsh.ar("-", i, 1, "i64", "std:path:34:25")) || (dots === 1))) {
      } else {
        if ((dots === 2)) {
          if (((((size_fsh11580765(res) < 2) || (lastSegmentLength !== 2)) || (at_fsh11580765(res, $fsh.ar("-", size_fsh11580765(res), 1, "i64", "std:path:39:19")) !== 46)) || (at_fsh11580765(res, $fsh.ar("-", size_fsh11580765(res), 2, "i64", "std:path:40:19")) !== 46))) {
            if ((size_fsh11580765(res) > 2)) {
              const lastSlashIndex = $fsh.ar("-", $fsh.ar("-", size_fsh11580765(res), lastSegmentLength, "i64", "std:path:43:36"), 1, "i64", "std:path:43:36");
              if ((lastSlashIndex === $fsh.ar("-", 0, 1, "i64", "std:path:44:36", "negate"))) {
                (res = "");
                (lastSegmentLength = 0);
              } else {
                (res = res.slice(0, lastSlashIndex));
                (lastSegmentLength = $fsh.ar("-", $fsh.ar("-", size_fsh11580765(res), 1, "i64", "std:path:49:35"), lastSlashOf(res), "i64", "std:path:49:35"));
              }
              (lastSlash = i);
              (dots = 0);
              continue;
            } else {
              if ((size_fsh11580765(res) !== 0)) {
                (res = "");
                (lastSegmentLength = 0);
                (lastSlash = i);
                (dots = 0);
                continue;
              }
            }
          }
          if (allowAboveRoot) {
            (res = ((size_fsh11580765(res) > 0) ? (res + "/..") : ".."));
            (lastSegmentLength = 2);
          }
        } else {
          if ((size_fsh11580765(res) > 0)) {
            (res = ((res + "/") + path.slice($fsh.ar("+", lastSlash, 1, "i64", "std:path:67:57"), i)));
          } else {
            (res = path.slice($fsh.ar("+", lastSlash, 1, "i64", "std:path:68:31"), i));
          }
          (lastSegmentLength = $fsh.ar("-", $fsh.ar("-", i, lastSlash, "i64", "std:path:69:29"), 1, "i64", "std:path:69:29"));
        }
      }
      (lastSlash = i);
      (dots = 0);
    } else {
      if (((code === 46) && (dots !== $fsh.ar("-", 0, 1, "i64", "std:path:73:40", "negate")))) {
        (dots = $fsh.ar("+", dots, 1, "i64", "std:path:74:7"));
      } else {
        (dots = $fsh.ar("-", 0, 1, "i64", "std:path:76:14", "negate"));
      }
    }
  }
  return res;
}
function lastSlashOf(s) {
  for (let i = $fsh.ar("-", size_fsh11580765(s), 1, "i64", "std:path:14:16"); (i >= 0); (($fshOld) => (i = $fsh.ar("-", $fshOld, 1, "i64", "std:path:14:37"), $fshOld))(i)) {
    if ((at_fsh11580765(s, i) === 47)) {
      return i;
    }
  }
  return $fsh.ar("-", 0, 1, "i64", "std:path:15:10", "negate");
}
function runSetup$2(...$v) {
  $v[0] = $fsh.clone($v[0]);
  return runSetup(...$v);
}
export { mapArch as mapArch, mapOs as mapOs, parseClangMajor as parseClangMajor, runSetup$2 as runSetup };
