// `fishc sandbox`: an OS sandbox profile allowing what a program uses and denying the rest. The
// capabilities come from the program's source, as dependencies' are checked, or with --learn from
// what a run of the built program did, recorded by `src/runtime/sandbox_learn.c` preloaded into it.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join, resolve } from "std:path";
import { readText } from "std:comptime";
import { expanded, sourced } from "./analysis.fsh";
import { programUses } from "./capabilities.fsh";
import { newCompilation, type Session } from "./compilation.fsh";
import { CompileError, copyNames } from "./diag.fsh";
import type { Capability } from "./manifest.fsh";
import { load } from "./modules.fsh";

const LEARN_C = readText("src/runtime/sandbox_learn.c");

export type SandboxOs = "macos" | "linux";

// What a profile allows: the capabilities, why each is there, and after --learn the files read and
// written, which narrow fs to their directories. `program` is the binary's path, the one systemd
// may still run without spawn.
export type Allowed = {
  capabilities: Map<Capability, string>;
  reads: string[];
  writes: string[];
  learned: boolean;
  program: string;
};

// Where a program reads at start without asking: dyld, the system's libraries and settings, and
// Homebrew's libraries a build links.
const SYSTEM_READS = [
  "/usr",
  "/System",
  "/Library",
  "/private/etc",
  "/private/var/db",
  "/dev",
  "/opt/homebrew",
  "/usr/local",
];

// What a capability lets the program do, in the words a profile's comment uses.
function allows(allowed: Ref<Allowed>, c: Capability): boolean {
  if (allowed.capabilities.has(c)) return true;
  // C and unsafe code can make any call, so a program using them gets all three.
  return (
    (c === "fs" || c === "net" || c === "spawn") &&
    (allowed.capabilities.has("ffi") || allowed.capabilities.has("unsafe"))
  );
}

function header(allowed: Ref<Allowed>, comment: string): string {
  let lines: string[] = [];
  const source = allowed.learned
    ? "seen in a run of the program"
    : "found in the program's source";
  if (allowed.capabilities.size === 0)
    lines.push(
      `${comment} No capabilities ${source}: no files, network or processes.`,
    );
  for (const [c, why] of allowed.capabilities)
    lines.push(`${comment} ${c}: ${why}`);
  return lines.join("\n");
}

function quotedSb(s: string): string {
  return `"${s.replaceAll("\\", "\\\\").replaceAll('"', '\\"')}"`;
}

// The directories of `paths`, once each, in order.
function dirsOf(paths: Ref<string[]>): string[] {
  let dirs: string[] = [];
  for (const p of paths) {
    const d = dirname(p);
    if (!dirs.includes(d)) dirs.push(d);
  }
  return dirs;
}

// A profile for macOS's sandbox, run as `sandbox-exec -D PROGRAM=<real path> -f <profile> <program>`:
// everything allowed but what the program doesn't use. PROGRAM is the binary, which dyld reads and
// sandbox-exec runs.
export function sbplProfile(allowed: Ref<Allowed>): string {
  let out = `(version 1)
; fishc sandbox: run as sandbox-exec -D PROGRAM=<the program's real path> -f <this file> <program>
${header(allowed, ";")}
(allow default)
`;
  if (!allows(allowed, "net")) out += "(deny network*)\n";
  if (!allows(allowed, "spawn"))
    out += `(deny process-fork)\n(deny process-exec* (require-not (literal (param "PROGRAM"))))\n`;
  const fsLearned = allowed.learned && allowed.capabilities.has("fs");
  if (!allows(allowed, "fs") || fsLearned) {
    const writes = fsLearned
      ? dirsOf(allowed.writes)
          .map((d) => ` (subpath ${quotedSb(d)})`)
          .join("")
      : "";
    out += `(deny file-write* (require-not (require-any (subpath "/dev")${writes})))\n`;
    const reads = fsLearned
      ? dirsOf(allowed.reads)
          .concat(dirsOf(allowed.writes))
          .map((d) => ` (subpath ${quotedSb(d)})`)
          .join("")
      : "";
    // "/" itself is read by dyld as the program starts.
    out += `(deny file-read-data (require-not (require-any (literal (param "PROGRAM")) (literal "/")${SYSTEM_READS.map((d) => ` (subpath "${d}")`).join("")}${reads})))\n`;
  }
  return out;
}

// A systemd service drop-in, for `systemctl edit <service>` or a file under
// `/etc/systemd/system/<service>.service.d/`: systemd applies it through seccomp and mount
// namespaces as it starts the program. Without fs the file system is read-only and home directories
// hidden; after --learn, the directories the run wrote in stay writable. Without spawn nothing but
// the program itself may be run.
export function systemdProfile(allowed: Ref<Allowed>): string {
  let out = `# fishc sandbox: a drop-in for the service running ${allowed.program}
${header(allowed, "#")}
[Service]
NoNewPrivileges=yes
`;
  if (!allows(allowed, "net"))
    out += "PrivateNetwork=yes\nRestrictAddressFamilies=AF_UNIX\n";
  if (!allows(allowed, "spawn"))
    out += `NoExecPaths=/\nExecPaths=${allowed.program}\n`;
  const fsLearned = allowed.learned && allowed.capabilities.has("fs");
  if (!allows(allowed, "fs") || fsLearned) {
    out += "ProtectSystem=strict\nPrivateTmp=yes\nPrivateDevices=yes\n";
    if (!fsLearned) out += "ProtectHome=yes\n";
    for (const d of dirsOf(allowed.writes)) out += `ReadWritePaths=${d}\n`;
  }
  return out;
}

export function profileFor(allowed: Ref<Allowed>, os: SandboxOs): string {
  return os === "macos" ? sbplProfile(allowed) : systemdProfile(allowed);
}

// The capabilities in a --learn log, the lines `sandbox_learn.c` wrote: a file read outside the
// system's directories and the program's own, any written outside /dev, a connection or bound
// address other than a Unix socket, and any program run.
export function learnedOf(log: string, program: string): Allowed {
  let allowed: Allowed = {
    capabilities: new Map(),
    reads: [],
    writes: [],
    learned: true,
    program: program.clone(),
  };
  const dir = dirname(program);
  for (const line of log.split("\n")) {
    const space = line.indexOf(" ");
    if (space < 0) continue;
    const kind = line.slice(0, space);
    const what = line.slice(space + 1);
    if (kind === "read" || kind === "write") {
      if (!what.startsWith("/")) continue;
      const system =
        what === "/" ||
        what === program ||
        what === dir ||
        what === `${dir}/Info.plist` ||
        SYSTEM_READS.some((d) => what === d || what.startsWith(`${d}/`));
      if (kind === "read" && system) continue;
      if (kind === "write" && (what === "/dev" || what.startsWith("/dev/")))
        continue;
      if (kind === "read" && !allowed.reads.includes(what))
        allowed.reads.push(what);
      if (kind === "write" && !allowed.writes.includes(what))
        allowed.writes.push(what);
      if (!allowed.capabilities.has("fs"))
        allowed.capabilities.set(
          "fs",
          `${kind === "read" ? "read" : "wrote"} ${what}`,
        );
    } else if ((kind === "connect" || kind === "bind") && what !== "unix") {
      if (!allowed.capabilities.has("net"))
        allowed.capabilities.set(
          "net",
          kind === "connect" ? "made a connection" : "bound an address",
        );
    } else if (kind === "spawn") {
      if (!allowed.capabilities.has("spawn"))
        allowed.capabilities.set(
          "spawn",
          what === "fork" ? "forked" : `ran ${what}`,
        );
    }
  }
  return allowed;
}

// The capabilities the program at `file` uses in its own files and its dependencies'.
/** @throws {CompileError | Error | IoError} */
export function derivedOf(
  session: Session,
  file: string,
  src: string,
): Allowed {
  let compilation = newCompilation(session);
  let loaded = load(compilation, file, src);
  try {
    expanded(compilation, loaded, false);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
  // The binary `fishc build` writes by default.
  const program = resolve(file.slice(0, (file.length as i64) - 4));
  return {
    capabilities: programUses(loaded),
    reads: [],
    writes: [],
    learned: false,
    program,
  };
}

// Runs `command` with the recorder preloaded, giving what it did and its exit status. The recorder
// is compiled with clang into a scratch directory removed after.
/** @throws {Error | IoError} */
export function learnRun(
  command: string[],
  os: SandboxOs,
): { allowed: Allowed; status: i64 } {
  const program = command[0]!;
  if (!existsSync(program))
    throw new Error(
      `'${program}' doesn't exist; --learn runs a built program, as in fishc sandbox --learn -- ./app`,
    );
  const real = realpathSync(resolve(program));
  const dir = mkdtempSync(join(tmpdir(), "fish-sandbox-"));
  try {
    const lib = join(dir, os === "macos" ? "learn.dylib" : "learn.so");
    writeFileSync(join(dir, "learn.c"), LEARN_C);
    let flags = ["-shared", "-fPIC", "-O1", "-o", lib, join(dir, "learn.c")];
    if (os === "linux") flags.push("-ldl");
    const cc = spawnSync("clang", flags);
    if (cc.status !== 0)
      throw new Error(
        `clang couldn't build the recorder: ${new TextDecoder().decode(cc.stderr).trim()}`,
      );
    const log = join(dir, "learned.txt");
    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env)) env[k] = v;
    env[os === "macos" ? "DYLD_INSERT_LIBRARIES" : "LD_PRELOAD"] = lib;
    env["FISH_SANDBOX_LEARN"] = log;
    let argv = [real];
    for (const a of command.slice(1)) argv.push(a);
    const run = Bun.spawnSync(argv, {
      env,
      stdin: "inherit",
      stdout: "inherit",
      stderr: "inherit",
    });
    const seen = existsSync(log) ? readFileSync(log, "utf8") : "";
    return { allowed: learnedOf(seen, real), status: run.exitCode ?? 1 };
  } finally {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
}

// The capabilities with why each is there, on one line.
export function describe(allowed: Ref<Allowed>): string {
  if (allowed.capabilities.size === 0) return "no capabilities";
  let parts: string[] = [];
  for (const [c, why] of allowed.capabilities) parts.push(`${c} (${why})`);
  return parts.join(", ");
}

export function hostOs(): SandboxOs {
  return process.platform === "darwin" ? "macos" : "linux";
}
