import { spawn, spawnSync, which, type ChildProcess } from "std:child_process";
import { createHash, randomUUID } from "std:crypto";
import {
  closeSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { availableParallelism, tmpdir } from "std:os";
import { basename, dirname, join, resolve } from "std:path";
import { runBuildScript } from "./buildscript.fsh";
import { runNpmNativeProbe } from "./npm_native.fsh";
import { newSession, stopAfter, type Session } from "./compilation.fsh";
import { structCost } from "./layout.fsh";
import { type MirUnit, tryObjectOfMirUnit } from "./mir.fsh";
import { joinBuilds } from "./objectcache.fsh";
import {
  resolveRuntimeUnitBackend,
  runtimeUnitCacheKey,
} from "./runtime_units.fsh";
import { seedFromBundled } from "./runtimeseed.fsh";
import { cacheDir, vendoredFlags } from "./target.fsh";

// The runtime's `Math` functions: src/runtime/math.cpp over LLVM libc's correctly rounded ones,
// and CORE-MATH's hyperbolic ones, both vendored. Compiling them takes seconds, so each clang
// and target compiles them once into objects in a cache directory, which every program links.
// Each object is named by a hash of the sources, flags, clang and target, so a change to any of
// them builds anew. The C runtime and the JS engine are cached the same way.

// The functions it defines, which an export can't replace.
export const MATH_RUNTIME = [
  "acos",
  "acosh",
  "asin",
  "asinh",
  "atan",
  "atan2",
  "atanh",
  "cbrt",
  "cos",
  "cosh",
  "exp",
  "expm1",
  "hypot",
  "log",
  "log10",
  "log1p",
  "log2",
  "pow",
  "sin",
  "sinh",
  "tan",
  "tanh",
];

// Where the vendored sources and the math runtime's are: `../share/fishc` beside the executable, as
// a release unpacks them, or else the source tree this fishc was built from. Found when a build
// first needs them rather than while compiling, which a compiler built by Fish would otherwise do.
export function sourceRoot(): string {
  const shared = join(dirname(process.execPath), "..", "share", "fishc");
  if (existsSync(join(shared, "vendor"))) return shared;
  return join(import.meta.dir, "..");
}

function vendor(): string {
  return join(sourceRoot(), "vendor");
}

// Without contraction into fused multiply-adds, so every target computes the same steps and the
// exact two-term arithmetic the functions round with stays exact. Position-independent, so a
// shared library can hold them.
function mathSources(): { source: string; flags: string[] }[] {
  const common = ["-O2", "-ffp-contract=off", "-fPIC"];
  const libc = join(vendor(), "llvm-libc", "libc");
  let sources = [
    {
      source: join(sourceRoot(), "src", "runtime", "math.cpp"),
      flags: [
        "-x",
        "c++",
        "-std=c++17",
        "-fno-exceptions",
        "-fno-rtti",
        `-I${libc}`,
        ...common,
      ],
    },
  ];
  for (const f of ["acosh", "asinh", "atanh", "cosh", "sinh", "tanh"])
    sources.push({
      source: join(vendor(), "core-math", "src", "binary64", f, `${f}.c`),
      flags: ["-x", "c", "-std=c11", ...common],
    });
  return sources;
}

/** @throws {IoError} */
export function files(dir: string): string[] {
  let names = readdirSync(dir);
  names.sort();
  let found: string[] = [];
  for (const name of names) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) found = found.concat(files(path));
    else found.push(path);
  }
  return found;
}

// One object clang compiles and the cache keeps: `args` are its flags and input, `stdin` its source
// when the input is `-`, and `inputs` the other files its text depends on, such as headers. `kept`
// is a file holding the source in place of `stdin`, so no unit's text is held while clang runs.
export type Unit = {
  name: string;
  args: string[];
  stdin?: string;
  kept?: string;
  inputs: string[];
};

// The source clang is given for a unit, empty when it reads a file its args name.
/** @throws {IoError} */
export const unitText = (u: Ref<Unit>): string =>
  u.kept === undefined ? (u.stdin ?? "") : readFileSync(u.kept!, "utf8");

// A unit whose args are this alone is IR for the native backend, `fishc native-object`, rather
// than for clang.
export const NATIVE_UNIT = "--fish-native";

// A unit whose first arg is this compiles a Fish runtime port `.fsh` file via `fishc build --emit-obj`.
export const FISH_RUNTIME_UNIT = "--fish-runtime-unit";

const isNative = (u: Ref<Unit>): boolean =>
  u.args.length === 1 && u.args[0]! === NATIVE_UNIT;

const isFishRuntime = (u: Ref<Unit>): boolean =>
  u.args.length >= 2 && u.args[0]! === FISH_RUNTIME_UNIT;

// A session that builds objects as well as compiling, with the caches only building reads.
// `clang`: `clang --version`, which names the target as well as the compiler.
// `digests`: each source a cached object depends on, hashed, by path, size and modification time.
// `mathUnits`: the Math runtime's objects to compile.
// `backend`: what compiles a dev build's IR, `native` or `llvm`, when one was chosen.
export type BuildSession = Session & {
  clang?: string;
  clangCc?: string;
  cc?: string;
  digests: Map<string, string>;
  mathUnits?: Unit[];
  backend?: string;
  joined?: boolean;
  mirNames?: string[];
  mirUnits?: MirUnit[];
};

// `session` given the caches building needs, keeping any it already has.
export function buildSession(
  session: Session & {
    clang?: string;
    clangCc?: string;
    cc?: string;
    digests?: Map<string, string>;
    mathUnits?: Unit[];
  },
): BuildSession {
  return { ...session, digests: session.digests ?? new Map<string, string>() };
}

// The session the CLI, the language server and the tests compile with. Each parses std itself.
export function cachedSession(): BuildSession {
  return buildSession(scriptedSession());
}

// A fresh session that runs a package's build script for `build:`, as the CLI's all do.
export function scriptedSession(): Session {
  let session = newSession();
  session.buildScripts = runBuildScript;
  session.npmNativeProbe = runNpmNativeProbe;
  return session;
}

// `clang --version`, which names the target as well as the compiler, run once a session per `cc`.
/** @throws {Error | IoError} */
function clangVersion(session: Mut<BuildSession>): string {
  const cc = session.cc ?? "clang";
  const known = session.clang;
  if (known !== undefined && (session.clangCc ?? "clang") === cc) return known;
  const clang = spawnSync(cc, ["--version"]);
  if (clang.status !== 0)
    throw new Error(`${cc} failed:\n${new TextDecoder().decode(clang.stderr)}`);
  const version = new TextDecoder().decode(clang.stdout);
  session.clang = version;
  session.clangCc = cc;
  return version;
}

// Remembered by size and modification time too, so an edit in a long-lived session is seen.
/** @throws {IoError} */
function digestOf(session: Mut<BuildSession>, path: string): string {
  const { size, mtimeMs } = statSync(path);
  const key = `${path}:${size}:${mtimeMs}`;
  const known = session.digests.get(key);
  if (known !== undefined) return known;
  const digest = createHash("sha256").update(readFileSync(path)).digest("hex");
  session.digests.set(key, digest);
  return digest;
}

// Where a unit's object lives, named by a hash of clang, the target, the flags and every source
// text, so a change to any of them is a new object rather than a stale one.
/** @throws {Error | IoError} */
export function objectPath(session: Mut<BuildSession>, u: Ref<Unit>): string {
  if (session.joined !== true) {
    joinBuilds();
    session.joined = true;
  }
  const version = clangVersion(session);
  let hash = createHash("sha256");
  hash
    .update(version)
    .update(u.args.join("\0"))
    .update("\0")
    .update(unitText(u))
    .update("\0");
  if (session.layoutSeed !== undefined)
    hash.update(`layout-seed:${session.layoutSeed!}\0`);
  if (session.runtimeUnits !== undefined) {
    const unitKey = runtimeUnitCacheKey(session.runtimeUnits!);
    if (unitKey !== "") hash.update(`runtime-units:${unitKey}\0`);
  }
  // A native object or Fish runtime port object is this fishc's, so a fishc built again makes it again.
  if (isNative(u) || isFishRuntime(u)) {
    const { size, mtimeMs } = statSync(process.execPath);
    hash.update(`${process.execPath}:${size}:${mtimeMs}`).update("\0");
  }
  for (const f of u.inputs) {
    const digest = digestOf(session, f);
    hash.update(f).update(digest);
  }
  const ltoTag = u.args.includes("-flto=thin") ? "-thinlto" : "";
  return join(
    cacheDir(),
    "objects",
    `${u.name}${ltoTag}-${hash.digest("hex").slice(0, 16)}.o`,
  );
}

// Each object is built into a file of its own, then renamed into place, so builds running at
// once never see one half-written, and a failed build leaves nothing behind.
/** @throws {IoError} */
export function partial(out: string): string {
  mkdirSync(dirname(out), { recursive: true });
  return `${out}.${randomUUID()}`;
}

// FISH_SHARED_CACHE: objects shared between machines, in a directory or under an https base URL
// that answers GET and PUT. The local cache stays first: the store is read for an object the local
// cache lacks, and written with each object built here. Each object sits beside `<name>.sha256`,
// its SHA-256 in hex, which a fetched object must match before it is used, so a torn upload or a
// corrupted file is built again rather than linked. The digest catches corruption, not a store
// that rewrites both files.
const SHARED_CACHE_WARNED = new Lock<{ warned: boolean }>({ warned: false });

function allowInsecureSharedHttp(): boolean {
  return process.env.FISH_SHARED_CACHE_ALLOW_HTTP === "1";
}

/** @throws {Error} */
function sharedStore(): string | undefined {
  const given = process.env.FISH_SHARED_CACHE;
  if (given === undefined || given === "") return undefined;
  const store = given.replace(/\/+$/, "");
  if (store.startsWith("http://") && !allowInsecureSharedHttp())
    throw new Error(
      "FISH_SHARED_CACHE refuses plaintext http:// URLs because fetched objects are linked directly; use https://, or set FISH_SHARED_CACHE_ALLOW_HTTP=1 to allow http://",
    );
  return store;
}

const isHttp = (store: string): boolean =>
  store.startsWith("http://") || store.startsWith("https://");

function warnRemoteSharedCache(store: string): void {
  const first = SHARED_CACHE_WARNED.update((state): boolean => {
    if (state.warned) return false;
    state.warned = true;
    return true;
  });
  if (!first) return;
  if (store.startsWith("http://"))
    console.error(
      `warning: linking native objects over plaintext http:// from FISH_SHARED_CACHE (${store}); only use a trusted cache`,
    );
  else
    console.error(
      `warning: linking native objects from remote FISH_SHARED_CACHE (${store}); only use a cache you trust`,
    );
}

// What a fetch from the store found: the object, none, or a store that can't be reached, which a
// build stops asking.
export type Shared = "hit" | "miss" | "down";

// `curl` with the user's ~/.curlrc kept out, giving the HTTP status, "000" when nothing answered.
/** @throws {Error | IoError} */
function curl(args: string[]): string {
  if (which("curl") === null)
    throw new Error(
      "FISH_SHARED_CACHE names a URL, which needs the curl command; install curl",
    );
  const protos = allowInsecureSharedHttp() ? "=https,http" : "=https";
  const got = spawnSync("curl", [
    "-q",
    "--silent",
    "--proto",
    protos,
    "--proto-redir",
    protos,
    "--max-time",
    "120",
    "--write-out",
    "%{http_code}",
    ...args,
  ]);
  const code = new TextDecoder().decode(got.stdout).trim();
  return code === "" ? "000" : code;
}

// The store's object for `out`, put in place there if its digest matches.
/** @throws {Error | IoError} */
export function fromShared(out: string): Shared {
  const store = sharedStore();
  if (store === undefined) return "miss";
  const name = basename(out);
  const temp = partial(out);
  try {
    let digest: string;
    if (isHttp(store!)) {
      warnRemoteSharedCache(store!);
      const code = curl(["-o", temp, "--", `${store!}/${name}`]);
      if (code === "404") return "miss";
      if (code !== "200") {
        console.error(
          `warning: the shared cache at ${store!} answered ${code} for ${name}; building without it`,
        );
        return "down";
      }
      if (
        curl(["-o", `${temp}.sha256`, "--", `${store!}/${name}.sha256`]) !==
        "200"
      )
        return "miss";
      digest = readFileSync(`${temp}.sha256`, "utf8");
    } else {
      const from = join(store!, name);
      if (!existsSync(from) || !existsSync(`${from}.sha256`)) return "miss";
      digest = readFileSync(`${from}.sha256`, "utf8");
      copyFileSync(from, temp);
    }
    if (
      createHash("sha256").update(readFileSync(temp)).digest("hex") !==
      digest.trim()
    ) {
      console.error(
        `warning: the shared cache's ${name} doesn't match its digest; building it here`,
      );
      return "miss";
    }
    renameSync(temp, out);
    return "hit";
  } finally {
    rmSync(temp, { force: true });
    rmSync(`${temp}.sha256`, { force: true });
  }
}

// `out`, built here, written to the store: its digest first, so a reader never finds the object
// without one. A store that can't be written warns, and the build goes on.
/** @throws {Error | IoError} */
export function toShared(out: string): void {
  const store = sharedStore();
  if (store === undefined) return;
  const name = basename(out);
  const digest = createHash("sha256").update(readFileSync(out)).digest("hex");
  try {
    if (isHttp(store!)) {
      const temp = partial(out);
      writeFileSync(temp, digest);
      const first = curl([
        "--upload-file",
        temp,
        "--",
        `${store!}/${name}.sha256`,
      ]);
      rmSync(temp, { force: true });
      const code = first.startsWith("2")
        ? curl(["--upload-file", out, "--", `${store!}/${name}`])
        : first;
      if (!code.startsWith("2"))
        console.error(
          `warning: the shared cache at ${store!} answered ${code} storing ${name}`,
        );
      return;
    }
    mkdirSync(store!, { recursive: true });
    const temp = join(store!, `${name}.${randomUUID()}`);
    writeFileSync(temp, digest);
    renameSync(temp, join(store!, `${name}.sha256`));
    copyFileSync(out, temp);
    renameSync(temp, join(store!, name));
  } catch (e) {
    console.error(
      `warning: can't write ${name} to the shared cache at ${store!}: ${e.message}`,
    );
  }
}

/** @throws {Error | IoError} */
function finish(
  u: Ref<Unit>,
  code: i64 | null,
  stderr: string,
  temp: string,
  out: string,
) {
  if (code !== 0) {
    rmSync(temp, { force: true });
    throw new Error(
      `${isNative(u) ? "the native backend" : isFishRuntime(u) ? "fishc" : "clang"} failed building ${u.name}:\n${stderr}`,
    );
  }
  renameSync(temp, out);
}

const command = (cc: string, u: Ref<Unit>, temp: string): string[] =>
  isNative(u)
    ? [process.execPath, "native-object", "-o", temp]
    : isFishRuntime(u)
      ? [
          process.execPath,
          "build",
          ...u.args.slice(1),
          "--lib",
          "--runtime-unit-obj",
          "--emit-obj",
          "-o",
          temp,
        ]
      : [cc, ...u.args, "-c", "-o", temp];
/** @throws {IoError} */
const input = (u: Ref<Unit>): Uint8Array | undefined =>
  u.stdin === undefined && u.kept === undefined
    ? undefined
    : new TextEncoder().encode(unitText(u));

// Clang runs in an empty directory of its own, since a quoted include in source read from stdin
// is looked for in the working directory, which no key covers.
/** @throws {IoError} */
function emptyDir(): string {
  return mkdtempSync(join(tmpdir(), "fish-cc-"));
}

// What a clang compiling `u` is taken to hold at its peak, which is also how long it takes, near
// enough to order the units by: clang itself, its source, and above all its large struct values.
// Fitted to 106 of the compiler's own units at -O2, where it follows their peaks at a correlation
// of 0.88 and their times at 0.84.
const CLANG_BASE = 90_000_000;
const CLANG_PER_BYTE = 30;
const I64_MAX: i64 = 9_223_372_036_854_775_807;

// The native backend holds a unit's text and one function's arrays at a time: about 65 MB for
// the compiler's largest unit, of 3.6 MB.
const NATIVE_BASE = 20_000_000;
const NATIVE_PER_BYTE = 20;

/** @throws {IoError} */
function clangBytes(u: Ref<Unit>): i64 {
  const text = unitText(u);
  if (isNative(u)) return NATIVE_BASE + (text.length as i64) * NATIVE_PER_BYTE;
  return CLANG_BASE + (text.length as i64) * CLANG_PER_BYTE + structCost(text);
}

// This machine's memory in bytes, or 0 when it can't be read.
function machineMemory(): i64 {
  try {
    if (process.platform === "linux") {
      const found = /^MemTotal:\s+(\d+) kB/m.exec(
        readFileSync("/proc/meminfo", "utf8"),
      );
      return found === null ? 0 : (parseInt(found[1]!) ?? 0) * 1024;
    }
    const asked = spawnSync("sysctl", ["-n", "hw.memsize"]);
    return asked.status === 0
      ? (parseInt(new TextDecoder().decode(asked.stdout).trim()) ?? 0)
      : 0;
  } catch (_e) {
    return 0;
  }
}

const quoted = (s: string): string => "'" + s.replaceAll("'", "'\\''") + "'";

// Starts each unit's script in the order listed, once those running leave room for it: no more
// than `cores` at once, and none while the clangs running are taken to hold so much that its own
// estimate would pass `budget`, unless nothing runs. A unit is done once its exit code is written.
const SCHEDULER = `budget=$1; cores=$2; list=$3; held=0; running=""
reap() {
  left=""; freed=0
  for r in $running; do
    if [ -e "\${r%:*}.code" ]; then held=$((held - \${r#*:})); freed=1; else left="$left $r"; fi
  done
  running=$left
  [ $freed = 1 ] || sleep 0.05
}
while read -r k e; do
  while [ -n "$running" ]; do
    n=0; for r in $running; do n=$((n + 1)); done
    [ $n -lt $cores ] && [ $((held + e)) -le $budget ] && break
    reap
  done
  sh "$k.sh" &
  running="$running $k:$e"; held=$((held + e))
done < "$list"
wait
`;

// The units at `wanted` compiled into their places in `outs`, in that order, as many at a time as
// `SCHEDULER` lets `budget` and `cores` hold: a shell script for each gives clang the unit's
// source and keeps its errors and exit code in files of the unit's own. A unit's text is dropped
// once it is written, so none is held while clang runs. Throws the first failure once every object
// that did compile is in the cache.
/** @throws {Error | IoError} */
function compiledTogether(
  cc: string,
  units: Mut<Unit[]>,
  outs: Ref<string[]>,
  wanted: Ref<usize[]>,
  costs: Ref<i64[]>,
  budget: i64,
  cores: usize,
): void {
  const work = mkdtempSync(join(tmpdir(), "fish-cc-"));
  const cwd = join(work, "empty");
  mkdirSync(cwd);
  try {
    let temps: string[] = [];
    let scripts: string[] = [];
    for (let k: usize = 0; k < wanted.length; k++) {
      const u: Ref<Unit> = units[wanted[k]!]!;
      const temp = partial(outs[wanted[k]!]!);
      temps.push(temp);
      const at = join(work, `${k}`);
      let from = "/dev/null";
      if (u.kept !== undefined) from = resolve(u.kept!);
      else if (u.stdin !== undefined) {
        from = `${at}.in`;
        writeFileSync(from, u.stdin!);
      }
      let words: string[] = [];
      for (const word of command(cc, u, temp)) words.push(quoted(word));
      units[wanted[k]!]!.stdin = undefined;
      writeFileSync(
        `${at}.sh`,
        `cd ${quoted(cwd)} && ${words.join(" ")} < ${quoted(from)} 2> ${quoted(`${at}.err`)}\necho $? > ${quoted(`${at}.code.part`)} && mv ${quoted(`${at}.code.part`)} ${quoted(`${at}.code`)}\n`,
      );
      scripts.push(`${at} ${costs[k]!}\n`);
    }
    writeFileSync(join(work, "units"), scripts.join(""));
    writeFileSync(join(work, "run.sh"), SCHEDULER);
    spawnSync("sh", [
      join(work, "run.sh"),
      `${budget}`,
      `${cores}`,
      join(work, "units"),
    ]);
    let failed: string | undefined = undefined;
    for (let k: usize = 0; k < wanted.length; k++) {
      const at = join(work, `${k}`);
      const code = existsSync(`${at}.code`)
        ? (parseInt(readFileSync(`${at}.code`, "utf8").trim()) ?? 1)
        : 1;
      if (code === 0) {
        renameSync(temps[k]!, outs[wanted[k]!]!);
        continue;
      }
      rmSync(temps[k]!, { force: true });
      const stderr = existsSync(`${at}.err`)
        ? readFileSync(`${at}.err`, "utf8")
        : "";
      if (failed === undefined)
        failed = `${isNative(units[wanted[k]!]!) ? "the native backend" : isFishRuntime(units[wanted[k]!]!) ? "fishc" : "clang"} failed building ${units[wanted[k]!]!.name}:\n${stderr}`;
    }
    if (failed !== undefined) throw new Error(failed!);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

// What the clangs compiling a build's units side by side may hold together. Half of it leaves
// `-O2` too few at once to keep the build from getting slower.
const CLANG_MEMORY: i64 = 4_000_000_000;

// The units' objects, in their order, those the cache has none of compiled first: largest first,
// as many at a time as the machine has cores and the clangs running are taken to fit in
// `CLANG_MEMORY`, or half the machine's memory if that is less. A build cut into small units uses
// every core and stays in its budget, and a huge unit runs alone.
/** @throws {Error | IoError} */
export function cachedObjects(
  session: Mut<BuildSession>,
  given: Unit[],
): string[] {
  let units = given;
  let outs: string[] = [];
  let missing: usize[] = [];
  let shared: Shared = "miss";
  for (let i: usize = 0; i < units.length; i++) {
    const out = objectPath(session, units[i]!);
    if (!existsSync(out)) seedFromBundled(out);
    if (!existsSync(out)) shared = shared === "down" ? "down" : fromShared(out);
    if (!existsSync(out)) missing.push(i);
    else if (session.timings !== undefined) session.timings!.objects.cached++;
    outs.push(out);
  }
  if (missing.length === 0) return outs;
  if (session.timings !== undefined)
    for (const i of missing)
      session.timings!.objects.built.push(units[i]!.name);
  stopAfter(session, "split");
  // Native units with in-memory MIR lower directly via arm64/macho without spawning a subprocess
  // or re-parsing LLVM IR text.
  let inMemory: usize[] = [];
  let external: usize[] = [];
  for (const i of missing) {
    const u: Ref<Unit> = units[i]!;
    if (
      isNative(u) &&
      session.mirNames !== undefined &&
      session.mirNames!.includes(u.name)
    )
      inMemory.push(i);
    else external.push(i);
  }
  let inMemoryFailed: string | undefined = undefined;
  for (const i of inMemory) {
    if (session.mirNames === undefined || session.mirUnits === undefined) break;
    const idx = session.mirNames.indexOf(units[i]!.name);
    if (idx < 0) continue;
    session.mirNames.splice(idx, 1);
    let taken = session.mirUnits.splice(idx, 1);
    const mir = taken.pop()!;
    const built = tryObjectOfMirUnit(mir);
    if (built.ok) {
      const temp = partial(outs[i]!);
      writeFileSync(temp, built.bytes);
      renameSync(temp, outs[i]!);
      if (shared !== "down") toShared(outs[i]!);
    } else if (inMemoryFailed === undefined) {
      inMemoryFailed = `the native backend failed building ${units[i]!.name}:\n${built.refusal}`;
    }
  }
  if (external.length > 0) {
    // Each unit's estimate and the key it is started by: the largest first, and a C source, whose
    // cost can't be read from its text, before any of the IR.
    let costed: [i64, i64, usize][] = [];
    for (const i of external) {
      const cost = clangBytes(units[i]!);
      costed.push([
        units[i]!.stdin === undefined && units[i]!.kept === undefined
          ? I64_MAX
          : cost,
        cost,
        i,
      ]);
    }
    costed.sort((a, b) => (b[0] > a[0] ? 1 : b[0] < a[0] ? -1 : 0));
    let wanted: usize[] = [];
    let costs: i64[] = [];
    for (const [_key, cost, i] of costed) {
      wanted.push(i);
      costs.push(cost);
    }
    const half = machineMemory() / 2;
    compiledTogether(
      session.cc ?? "clang",
      units,
      outs,
      wanted,
      costs,
      half < CLANG_MEMORY ? half : CLANG_MEMORY,
      availableParallelism() as usize,
    );
    if (shared !== "down") for (const i of wanted) toShared(outs[i]!);
  }
  if (inMemoryFailed !== undefined) throw new Error(inMemoryFailed!);
  return outs;
}

export type StreamingPoolOptions = {
  budget?: i64;
  cores?: usize;
  cc?: string;
};

export type StreamingPoolStats = {
  submitted: usize;
  cached: usize;
  started: usize;
  overlapped: usize;
  built: string[];
};

type QueuedCompile = {
  index: usize;
  name: string;
  cost: i64;
  sortKey: i64;
  scriptPath: string;
  codePath: string;
  errPath: string;
  temp: string;
  out: string;
  kind: "clang" | "native" | "fishc";
};

type RunningCompile = {
  index: usize;
  name: string;
  cost: i64;
  child: ChildProcess;
  codePath: string;
  errPath: string;
  temp: string;
  out: string;
  kind: "clang" | "native" | "fishc";
};

function childPidAlive(pid: i64): boolean {
  if (pid <= 0) return false;
  try {
    return process.kill(pid, 0);
  } catch (e) {
    return (e as IoError).code === "EPERM";
  }
}

// Compiles units concurrently as they are submitted while codegen continues, respecting the
// same memory budget (`CLANG_MEMORY` or half machine memory), core count, and object cache keys
// as `cachedObjects`.
export class StreamingClangPool {
  cc: string;
  budget: i64;
  cores: usize;
  work: string;
  cwd: string;
  shared: Shared;
  held: i64;
  outs: string[];
  queued: QueuedCompile[];
  running: RunningCompile[];
  failed: string | undefined;
  closed: boolean;
  cached: usize;
  started: usize;
  overlapped: usize;
  built: string[];
  nextJob: usize;

  constructor(options: StreamingPoolOptions = {}) {
    const half = machineMemory() / 2;
    const defaultBudget =
      half > 0 && half < CLANG_MEMORY ? half : CLANG_MEMORY;
    const defaultCores = availableParallelism() as usize;
    this.cc = options.cc ?? "clang";
    this.budget = options.budget ?? defaultBudget;
    this.cores =
      options.cores !== undefined && options.cores > 0
        ? options.cores
        : defaultCores > 0
          ? defaultCores
          : 1;
    this.work = "";
    this.cwd = "";
    this.shared = "miss";
    this.held = 0;
    this.outs = [];
    this.queued = [];
    this.running = [];
    this.failed = undefined;
    this.closed = false;
    this.cached = 0;
    this.started = 0;
    this.overlapped = 0;
    this.built = [];
    this.nextJob = 0;
  }

  private ensureWork(this: Mut<this>): void throws IoError {
    if (this.work !== "") return;
    this.work = mkdtempSync(join(tmpdir(), "fish-cc-"));
    this.cwd = join(this.work, "empty");
    mkdirSync(this.cwd);
  }

  // Submits one unit, returning its index in the final `finish()` object list. Cache misses are
  // dispatched immediately up to `cores` and `budget` while codegen keeps running.
  /** @throws {Error | IoError} */
  submit(
    this: Mut<this>,
    session: Mut<BuildSession>,
    u: Ref<Unit>,
    streaming: boolean = true,
  ): usize {
    const index = this.outs.length;
    const out = objectPath(session, u);
    if (!existsSync(out)) seedFromBundled(out);
    if (!existsSync(out))
      this.shared = this.shared === "down" ? "down" : fromShared(out);
    this.outs.push(out.clone());
    if (existsSync(out)) {
      this.cached++;
      if (session.timings !== undefined) session.timings!.objects.cached++;
      return index;
    }
    this.built.push(u.name.clone());
    if (session.timings !== undefined)
      session.timings!.objects.built.push(u.name.clone());

    if (this.failed !== undefined) return index;

    this.ensureWork();
    const jobId = this.nextJob;
    this.nextJob++;
    const at = join(this.work, `${jobId}`);
    const temp = partial(out);
    let from = "/dev/null";
    if (u.kept !== undefined) from = resolve(u.kept!);
    else if (u.stdin !== undefined) {
      from = `${at}.in`;
      writeFileSync(from, u.stdin!);
    }
    const cc = session.cc ?? this.cc;
    let words: string[] = [];
    for (const word of command(cc, u, temp)) words.push(quoted(word));
    const scriptPath = `${at}.sh`;
    const errPath = `${at}.err`;
    const codePath = `${at}.code`;
    writeFileSync(
      scriptPath,
      `cd ${quoted(this.cwd)} && ${words.join(" ")} < ${quoted(from)} 2> ${quoted(errPath)}\necho $? > ${quoted(`${at}.code.part`)} && mv ${quoted(`${at}.code.part`)} ${quoted(codePath)}\n`,
    );
    const cost = clangBytes(u);
    const sortKey =
      u.stdin === undefined && u.kept === undefined ? I64_MAX : cost;
    const kind: "clang" | "native" | "fishc" = isNative(u)
      ? "native"
      : isFishRuntime(u)
        ? "fishc"
        : "clang";
    this.queued.push({
      index,
      name: u.name.clone(),
      cost,
      sortKey,
      scriptPath,
      codePath,
      errPath,
      temp,
      out,
      kind,
    });
    this.pump(streaming);
    return index;
  }

  // Reaps any finished jobs and launches queued jobs that fit in `cores` and `budget`.
  /** @throws {Error | IoError} */
  pump(this: Mut<this>, streaming: boolean = false): void {
    let still: RunningCompile[] = [];
    let active = this.running.splice(0);
    while (active.length > 0) {
      const job = active.shift()!;
      if (!existsSync(job.codePath)) {
        if (!childPidAlive(job.child.pid) && !existsSync(job.codePath)) {
          this.held -= job.cost;
          if (this.held < 0) this.held = 0;
          try {
            rmSync(job.temp, { force: true });
          } catch (_e) {}
          const stderr = existsSync(job.errPath)
            ? readFileSync(job.errPath, "utf8")
            : "";
          if (this.failed === undefined) {
            const tool =
              job.kind === "native"
                ? "the native backend"
                : job.kind === "fishc"
                  ? "fishc"
                  : "clang";
            this.failed = `${tool} failed building ${job.name} (process exited before writing status):\n${stderr}`;
          }
          continue;
        }
        still.push(job);
        continue;
      }
      this.held -= job.cost;
      if (this.held < 0) this.held = 0;
      const code =
        parseInt(readFileSync(job.codePath, "utf8").trim()) ?? 1;
      if (code === 0) {
        renameSync(job.temp, job.out);
        if (this.shared !== "down") toShared(job.out);
      } else {
        rmSync(job.temp, { force: true });
        const stderr = existsSync(job.errPath)
          ? readFileSync(job.errPath, "utf8")
          : "";
        if (this.failed === undefined) {
          const tool =
            job.kind === "native"
              ? "the native backend"
              : job.kind === "fishc"
                ? "fishc"
                : "clang";
          this.failed = `${tool} failed building ${job.name}:\n${stderr}`;
        }
      }
    }
    this.running = still;

    while (
      this.failed === undefined &&
      this.queued.length > 0 &&
      this.running.length < this.cores
    ) {
      let best: i64 = -1;
      let bestKey: i64 = -1;
      for (let i: usize = 0; i < this.queued.length; i++) {
        const q: Ref<QueuedCompile> = this.queued[i]!;
        const fits =
          this.running.length === 0 || this.held + q.cost <= this.budget;
        if (!fits) continue;
        if (best < 0 || q.sortKey > bestKey) {
          best = i as i64;
          bestKey = q.sortKey;
        }
      }
      if (best < 0) break;
      let taken = this.queued.splice(best, 1);
      const q = taken.pop()!;
      const child = spawn("sh", [q.scriptPath], {
        stdio: "ignore",
        detached: true,
      });
      this.held += q.cost;
      this.started++;
      if (streaming) this.overlapped++;
      this.running.push({
        index: q.index,
        name: q.name,
        cost: q.cost,
        child,
        codePath: q.codePath,
        errPath: q.errPath,
        temp: q.temp,
        out: q.out,
        kind: q.kind,
      });
    }
  }

  // Waits for all submitted jobs to complete, cleans up temporary files, and returns the
  // compiled object paths in submission order.
  /** @throws {Error | IoError} */
  finish(this: Mut<this>): string[] {
    try {
      while (
        this.running.length > 0 ||
        (this.queued.length > 0 && this.failed === undefined)
      ) {
        this.pump(false);
        if (
          this.running.length > 0 ||
          (this.queued.length > 0 && this.failed === undefined)
        )
          Bun.sleepSync(15);
      }
      for (const q of this.queued) {
        try {
          rmSync(q.temp, { force: true });
        } catch (_e) {}
      }
      this.queued = [];
      if (this.failed !== undefined) throw new Error(this.failed!);
      return [...this.outs];
    } finally {
      this.closed = true;
      if (this.work !== "") {
        try {
          rmSync(this.work, { recursive: true, force: true });
        } catch (_e) {}
        this.work = "";
      }
    }
  }

  // Kills any in-flight compile processes and removes all temporary files and directories.
  abort(this: Mut<this>): void {
    if (this.closed) return;
    this.closed = true;
    for (const job of this.running) {
      if (job.child.pid > 0) {
        try {
          process.kill(-job.child.pid, 9);
        } catch (_e) {
          job.child.kill("SIGKILL");
        }
      }
      try {
        rmSync(job.temp, { force: true });
      } catch (_e) {}
    }
    for (const q of this.queued) {
      try {
        rmSync(q.temp, { force: true });
      } catch (_e) {}
    }
    this.running = [];
    this.queued = [];
    this.held = 0;
    if (this.work !== "") {
      try {
        rmSync(this.work, { recursive: true, force: true });
      } catch (_e) {}
      this.work = "";
    }
  }

  stats(): StreamingPoolStats {
    return {
      submitted: this.outs.length,
      cached: this.cached,
      started: this.started,
      overlapped: this.overlapped,
      built: [...this.built],
    };
  }
}

// One unit's object, compiled first if the cache has none.
/** @throws {Error | IoError} */
export function cachedObject(session: Mut<BuildSession>, u: Ref<Unit>): string {
  return cachedObjects(session, [u.clone()])[0]!;
}

// One unit's object, compiled first if the cache has none, without blocking. A lock file beside the object keeps builds running at once, in
// this process or another, from compiling it twice: the rest wait for it to be there instead.
/** @throws {Error | IoError} */
export async function cachedObjectAsync(
  session: Mut<BuildSession>,
  u: Unit,
): Promise<string> {
  const out = objectPath(session, u);
  return await objectAsync(u, out, session.cc ?? "clang");
}

// The object at `out`, `objectPath`'s for `u`, compiled first if the cache has none. It reads no
// session, so builds running at once can each wait on their own.
// Short cache lock/probe metadata ops around the async clang subprocess during a single build.
@allow("blocking")
/** @throws {Error | IoError} */
export async function objectAsync(
  u: Ref<Unit>,
  out: string,
  cc = "clang",
): Promise<string> {
  const lock = `${out}.lock`;
  let failed = 0;
  while (!existsSync(out)) {
    let mine = false;
    try {
      mine = claimed(lock);
    } catch (e) {
      const code = (e as IoError).code;
      if (CACHE_UNWRITABLE.includes(code))
        throw new Error(
          `can't write the object cache at ${dirname(lock)}: ${(e as IoError).message}; set FISH_CACHE_DIR to a directory you can write`,
        );
      failed++;
      if (failed >= LOCK_TRIES)
        throw new Error(
          `can't make the lock ${lock}, tried ${LOCK_TRIES} times: ${(e as IoError).message}`,
        );
    }
    if (!mine) {
      // ponytail: polled, as another process holds the lock and nothing tells this one it is
      // released; a wait on the compile itself if many builds contend.
      await sleep(20);
      continue;
    }
    try {
      if (
        !existsSync(out) &&
        !seedFromBundled(out) &&
        fromShared(out) !== "hit"
      ) {
        await compiledAsync(cc, u, out);
        toShared(out);
      }
    } catch (e) {
      rmSync(lock, { force: true });
      throw e;
    }
    rmSync(lock, { force: true });
  }
  return out;
}

// Why a lock can't be made that no wait clears. Any other failure, such as too many open files or
// the directory removed under it, may pass, and is tried again up to `LOCK_TRIES` times, a second
// at the poll's pace.
const CACHE_UNWRITABLE = ["EACCES", "EROFS", "ENOSPC", "EPERM"];
const LOCK_TRIES = 50;

// Whether this build made the lock and so compiles the object. A lock older than any compile takes
// was left by a build that died, and is cleared for the next try. Only a lock that is there means
// another build; any other failure is thrown, the directory made again on the next try.
/** @throws {IoError} */
function claimed(lock: string): boolean {
  mkdirSync(dirname(lock), { recursive: true });
  try {
    closeSync(openSync(lock, "wx"));
    return true;
  } catch (e) {
    if ((e as IoError).code !== "EEXIST") throw e;
    try {
      if ((Date.now() as f64) - statSync(lock).mtimeMs > 300_000)
        rmSync(lock, { force: true });
    } catch (_gone) {
      // Removed by its build in the meantime.
    }
    return false;
  }
}

/** @throws {IoError} */
async function feedStdin(
  child: Ref<ChildProcess>,
  data: string | u8[] | null,
): Promise<void> {
  try {
    await child.stdin.end(data);
  } catch (e) {
    if ((e as IoError).code !== "EPIPE") throw e;
  }
}

// Short temp-dir and cache-file ops around the async clang subprocess during a single build.
@allow("blocking")
/** @throws {Error | IoError} */
async function compiledAsync(
  cc: string,
  u: Ref<Unit>,
  out: string,
): Promise<void> {
  const temp = partial(out);
  const cwd = emptyDir();
  try {
    const args = command(cc, u, temp);
    const clang = spawn(args[0]!, args.slice(1), {
      stdio: ["pipe", "ignore", "pipe"],
      cwd,
    });
    const errors = new Response(clang.stderr);
    const [code, stderr] = await Promise.all([
      clang.exited,
      errors.text(),
      feedStdin(clang, input(u) ?? null),
    ]);
    finish(u, code, stderr, temp, out);
  } catch (e) {
    rmSync(cwd, { recursive: true, force: true });
    throw e;
  }
  rmSync(cwd, { recursive: true, force: true });
}

/** @throws {IoError} */
function units(session: Mut<BuildSession>): Unit[] {
  const known: Ref<Unit[] | undefined> = session.mathUnits;
  if (known !== undefined) return [...known];
  const inputs = [
    ...files(join(vendor(), "llvm-libc", "libc")),
    ...files(join(vendor(), "core-math", "src")),
  ];
  // A quoted include is looked for beside its source first, so the source's whole directory is
  // hashed.
  let made: Unit[] = [];
  for (const { source, flags } of mathSources())
    made.push({
      name: basename(source).replace(/\.\w+$/, ""),
      args: [...flags, source],
      inputs: [...files(dirname(source)), ...inputs],
    });
  session.mathUnits = [...made];
  return made;
}

// The units of the objects to link, for `target`, the clang flags of a target other than the host's.
/** @throws {IoError} */
export function mathUnits(
  session: Mut<BuildSession>,
  target: string[] = [],
): Unit[] {
  if (resolveRuntimeUnitBackend("math", session.runtimeUnits ?? []) === "fish")
    return [];
  let all: Unit[] = [];
  const flags = vendoredFlags(target);
  for (const u of units(session))
    all.push(flags.length === 0 ? u : { ...u, args: [...flags, ...u.args] });
  return all;
}

// The objects to link, built first if this clang and target have none yet.
/** @throws {Error | IoError} */
export function mathObjects(
  session: Mut<BuildSession>,
  target: string[] = [],
): string[] {
  const all = mathUnits(session, target);
  return cachedObjects(session, all);
}

// `mathObjects`, without blocking: every path is found first, then each object compiled in turn.
// ponytail: one at a time, as Fish can't map to promises yet; Promise.all over them once it can.
// Short path/cache-dir setup before compiling units during a single build.
@allow("blocking")
/** @throws {Error | IoError} */
export async function mathObjectsAsync(
  session: Mut<BuildSession>,
): Promise<string[]> {
  if (resolveRuntimeUnitBackend("math", session.runtimeUnits ?? []) === "fish")
    return [];
  const cc = session.cc ?? "clang";
  const all = units(session);
  let outs: string[] = [];
  for (const u of all) outs.push(objectPath(session, u));
  let objects: string[] = [];
  for (let i: usize = 0; i < all.length; i++) {
    const object = await objectAsync(all[i]!, outs[i]!, cc);
    objects.push(object);
  }
  return objects;
}
