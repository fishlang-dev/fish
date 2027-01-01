// `fishc debug --attach <pid>` and `fishc debug --core <file> <binary>`:
// argument validation, build-identity extraction, split debug info discovery,
// lldb invocation construction, and attach-refusal diagnostics.
import { spawnSync, which } from "std:child_process";
import {
  existsSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  statSync,
} from "std:fs";
import { homedir } from "std:os";
import { basename, dirname, join, resolve } from "std:path";
import {
  buildIdsMatch,
  dsymDwarfFile,
  isValidBuildId,
  normalizeBuildId,
  readBuildIds,
} from "./crash.fsh";

export type DebugMode =
  | { kind: "attach"; pid: i64; symbolsDir: string | undefined }
  | {
      kind: "core";
      coreFile: string;
      binary: string;
      symbolsDir: string | undefined;
    };

export type DebugInfoResult = {
  buildId: string | undefined;
  symbolFile: string | undefined;
  searchPaths: string[];
  embedded: boolean;
  warning: string | undefined;
};

export type AttachPreflight = {
  ok: boolean;
  error: string | undefined;
  warning: string | undefined;
};

// Parses a positive base-10 process ID, returning undefined for zero, negative, or non-integer text.
export function parsePid(raw: string): i64 | undefined {
  const trimmed = raw.trim();
  if (!/^[1-9]\d*$/.test(trimmed)) return undefined;
  const n = Number(trimmed);
  if (n === undefined || !Number.isFinite(n!) || n! <= 0 || n! > 2147483647)
    return undefined;
  return n! as i64;
}

// Validates CLI flags and positionals for `fishc debug --attach` and `fishc debug --core`.
/** @throws {Error} */
export function parseDebugMode(
  attachOpt: string | undefined,
  coreOpt: string | undefined,
  symbolsDir: string | undefined,
  positionals: Ref<string[]>,
  flags: Ref<string[]>,
  panicName: string,
): DebugMode {
  if (attachOpt !== undefined && coreOpt !== undefined)
    throw new Error("fishc debug: --attach and --core cannot be used together");
  if (attachOpt === undefined && coreOpt === undefined)
    throw new Error(
      "fishc debug: expected --attach <pid> or --core <file> <binary>",
    );

  if (panicName !== "unwind")
    throw new Error(
      `fishc debug: '--panic=${panicName}' applies only when building a program, not with --attach or --core`,
    );

  for (const k of flags) {
    if (k !== "attach" && k !== "core" && k !== "symbols" && k !== "panic")
      throw new Error(
        `fishc debug: '--${k}' cannot be used with ${attachOpt !== undefined ? "--attach" : "--core"}`,
      );
  }

  if (attachOpt !== undefined) {
    const pid = parsePid(attachOpt!);
    if (pid === undefined)
      throw new Error(
        `fishc debug --attach: expected a positive integer PID, not '${attachOpt!}'`,
      );
    if (positionals.length > 0)
      throw new Error(
        `fishc debug --attach: takes no source file or extra arguments (got '${positionals[0]!}')`,
      );
    return { kind: "attach", pid: pid!, symbolsDir };
  }

  const coreFile = coreOpt!.trim();
  if (coreFile === "")
    throw new Error(
      "fishc debug --core: expected a core dump path (usage: fishc debug --core <file> <binary>)",
    );
  if (positionals.length === 0)
    throw new Error(
      "fishc debug --core: expected a binary path after --core <file> (usage: fishc debug --core <file> <binary>)",
    );
  if (positionals.length > 1)
    throw new Error(
      `fishc debug --core: expected one binary path after --core <file>, got extra argument '${positionals[1]!}'`,
    );
  return {
    kind: "core",
    coreFile,
    binary: positionals[0]!,
    symbolsDir,
  };
}

function isRegularFile(path: string): boolean {
  if (!existsSync(path)) return false;
  try {
    return statSync(path).isFile();
  } catch (e) {
    return false;
  }
}

function isDirectory(path: string): boolean {
  if (!existsSync(path)) return false;
  try {
    return statSync(path).isDirectory();
  } catch (e) {
    return false;
  }
}

// Validates that the files and directories named by `--core` or `--symbols` exist.
/** @throws {Error} */
export function validateDebugTarget(mode: Ref<DebugMode>): void {
  if (mode.symbolsDir !== undefined) {
    if (!existsSync(mode.symbolsDir!))
      throw new Error(
        `fishc debug: symbols directory '${mode.symbolsDir!}' does not exist`,
      );
    if (!isDirectory(mode.symbolsDir!))
      throw new Error(
        `fishc debug: symbols path '${mode.symbolsDir!}' is not a directory`,
      );
  }
  if (mode.kind === "core") {
    if (!existsSync(mode.coreFile))
      throw new Error(
        `fishc debug --core: core file '${mode.coreFile}' does not exist`,
      );
    if (!isRegularFile(mode.coreFile))
      throw new Error(
        `fishc debug --core: '${mode.coreFile}' is not a regular file`,
      );
    if (!existsSync(mode.binary))
      throw new Error(
        `fishc debug --core: binary '${mode.binary}' does not exist`,
      );
    if (!isRegularFile(mode.binary))
      throw new Error(
        `fishc debug --core: '${mode.binary}' is not a regular file`,
      );
  }
}

// Parses a Mach-O UUID from `dwarfdump --uuid <binary>` output.
export function parseDwarfdumpUuid(output: string): string | undefined {
  for (const line of output.split("\n")) {
    const m =
      /\bUUID:\s+([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\b/.exec(
        line,
      );
    if (m !== null) return m![1]!.toUpperCase();
  }
  return undefined;
}

// Parses a Mach-O LC_UUID from `otool -l <binary>` output.
export function parseOtoolUuid(output: string): string | undefined {
  let inUuid = false;
  for (const raw of output.split("\n")) {
    const line = raw.trim();
    if (line.startsWith("cmd ")) {
      inUuid = line === "cmd LC_UUID";
      continue;
    }
    if (inUuid) {
      const m =
        /^uuid\s+([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\b/.exec(
          line,
        );
      if (m !== null) return m![1]!.toUpperCase();
    }
  }
  return undefined;
}

// Parses an ELF GNU build ID from `readelf -n <binary>` output.
export function parseReadelfBuildId(output: string): string | undefined {
  for (const line of output.split("\n")) {
    const m = /\bBuild ID:\s*([0-9a-fA-F]{8,})\b/.exec(line);
    if (m !== null) return m![1]!.toLowerCase();
  }
  return undefined;
}

function decodeUtf8(bytes: Ref<Uint8Array>): string {
  return new TextDecoder().decode(bytes);
}

// Extracts the build identity (Mach-O LC_UUID or ELF GNU build ID) of `binaryPath`.
// Reads binary headers directly first, falling back to `dwarfdump`, `otool`, or `readelf`.
export function extractBuildId(binaryPath: string): string | undefined {
  const direct = readBuildIds(binaryPath);
  if (direct.length > 0) return direct[0]!;
  if (!isRegularFile(binaryPath)) return undefined;

  if (process.platform === "darwin") {
    const dd = which("dwarfdump");
    if (dd !== null) {
      const ran = spawnSync(dd!, ["--uuid", binaryPath]);
      if (ran.status === 0) {
        const id = parseDwarfdumpUuid(decodeUtf8(ran.stdout));
        if (id !== undefined) return id;
      }
    }
    const otool = which("otool");
    if (otool !== null) {
      const ran = spawnSync(otool!, ["-l", binaryPath]);
      if (ran.status === 0) {
        const id = parseOtoolUuid(decodeUtf8(ran.stdout));
        if (id !== undefined) return id;
      }
    }
  } else {
    const readelf = which("readelf") ?? which("llvm-readelf");
    if (readelf !== null) {
      const ran = spawnSync(readelf!, ["-n", binaryPath]);
      if (ran.status === 0) {
        const id = parseReadelfBuildId(decodeUtf8(ran.stdout));
        if (id !== undefined) return id;
      }
    }
  }
  return undefined;
}

function u16le(b: Ref<Uint8Array>, off: usize): i64 {
  return ((b[off] as i64) | ((b[off + 1] as i64) << 8)) as i64;
}

function u16be(b: Ref<Uint8Array>, off: usize): i64 {
  return (((b[off] as i64) << 8) | (b[off + 1] as i64)) as i64;
}

function u32le(b: Ref<Uint8Array>, off: usize): i64 {
  return (
    (b[off] as i64) |
    ((b[off + 1] as i64) << 8) |
    ((b[off + 2] as i64) << 16) |
    ((b[off + 3] as i64) << 24)
  );
}

function u32be(b: Ref<Uint8Array>, off: usize): i64 {
  return (
    ((b[off] as i64) << 24) |
    ((b[off + 1] as i64) << 16) |
    ((b[off + 2] as i64) << 8) |
    (b[off + 3] as i64)
  );
}

function u64le(b: Ref<Uint8Array>, off: usize): i64 {
  return u32le(b, off) + u32le(b, off + 4) * 4294967296;
}

function u64be(b: Ref<Uint8Array>, off: usize): i64 {
  return u32be(b, off) * 4294967296 + u32be(b, off + 4);
}

function asciiAt(b: Ref<Uint8Array>, start: usize, maxLen: usize): string {
  let out = "";
  const end = start + maxLen < b.length ? start + maxLen : b.length;
  for (let i = start; i < end; i++) {
    const ch = b[i];
    if (ch === 0) break;
    out += String.fromCharCode(ch as u16);
  }
  return out;
}

function machoSliceHasDwarf(
  b: Ref<Uint8Array>,
  start: usize,
  end: usize,
): boolean {
  if (end - start < 28) return false;
  const magic = u32le(b, start);
  let headerSize: usize = 0;
  let le = true;
  if (magic === 0xfeedfacf) {
    headerSize = 32;
    le = true;
  } else if (magic === 0xfeedface) {
    headerSize = 28;
    le = true;
  } else {
    const beMagic = u32be(b, start);
    if (beMagic === 0xfeedfacf) {
      headerSize = 32;
      le = false;
    } else if (beMagic === 0xfeedface) {
      headerSize = 28;
      le = false;
    } else return false;
  }
  if (end - start < headerSize) return false;
  const ncmds = le ? u32le(b, start + 16) : u32be(b, start + 16);
  let pos: usize = start + headerSize;
  for (let i: i64 = 0; i < ncmds; i++) {
    if (pos + 8 > end) break;
    const cmd = le ? u32le(b, pos) : u32be(b, pos);
    const cmdsize = le ? u32le(b, pos + 4) : u32be(b, pos + 4);
    if (cmdsize < 8 || pos + (cmdsize as usize) > end) break;
    // LC_SEGMENT = 0x1, LC_SEGMENT_64 = 0x19; segname is 16 bytes at offset 8.
    if ((cmd === 0x1 || cmd === 0x19) && cmdsize >= 24) {
      const segname = asciiAt(b, pos + 8, 16);
      if (segname === "__DWARF") return true;
    }
    pos += cmdsize as usize;
  }
  return false;
}

function elfHasDwarf(b: Ref<Uint8Array>): boolean {
  if (b.length < 52) return false;
  const cls = b[4];
  const data = b[5];
  if ((cls !== 1 && cls !== 2) || (data !== 1 && data !== 2)) return false;
  const le = data === 1;
  const is64 = cls === 2;
  if (is64 && b.length < 64) return false;

  const shoff = is64
    ? le
      ? u64le(b, 40)
      : u64be(b, 40)
    : le
      ? u32le(b, 32)
      : u32be(b, 32);
  const shentsize = is64
    ? le
      ? u16le(b, 58)
      : u16be(b, 58)
    : le
      ? u16le(b, 46)
      : u16be(b, 46);
  const shnum = is64
    ? le
      ? u16le(b, 60)
      : u16be(b, 60)
    : le
      ? u16le(b, 48)
      : u16be(b, 48);
  const shstrndx = is64
    ? le
      ? u16le(b, 62)
      : u16be(b, 62)
    : le
      ? u16le(b, 50)
      : u16be(b, 50);

  if (
    shoff <= 0 ||
    shentsize < (is64 ? 40 : 24) ||
    shnum <= 0 ||
    shstrndx < 0 ||
    shstrndx >= shnum
  )
    return false;

  const strHdr = (shoff + shstrndx * shentsize) as usize;
  if (strHdr + (shentsize as usize) > b.length) return false;
  const strOff = is64
    ? le
      ? u64le(b, strHdr + 24)
      : u64be(b, strHdr + 24)
    : le
      ? u32le(b, strHdr + 16)
      : u32be(b, strHdr + 16);
  const strSize = is64
    ? le
      ? u64le(b, strHdr + 32)
      : u64be(b, strHdr + 32)
    : le
      ? u32le(b, strHdr + 20)
      : u32be(b, strHdr + 20);
  if (strOff < 0 || strSize <= 0 || ((strOff + strSize) as usize) > b.length)
    return false;

  for (let i: i64 = 0; i < shnum; i++) {
    const off = (shoff + i * shentsize) as usize;
    if (off + (shentsize as usize) > b.length) break;
    const nameOff = le ? u32le(b, off) : u32be(b, off);
    if (nameOff < 0 || nameOff >= strSize) continue;
    const name = asciiAt(
      b,
      (strOff + nameOff) as usize,
      (strSize - nameOff) as usize,
    );
    if (name === ".debug_info" || name === ".zdebug_info") return true;
  }
  return false;
}

// Returns true if raw Mach-O or ELF bytes embed DWARF debug info sections.
export function hasEmbeddedDebugInfoBytes(bytes: Ref<Uint8Array>): boolean {
  if (bytes.length < 4) return false;
  if (
    bytes[0] === 0x7f &&
    bytes[1] === 0x45 &&
    bytes[2] === 0x4c &&
    bytes[3] === 0x46
  )
    return elfHasDwarf(bytes);
  const beMagic = u32be(bytes, 0);
  if (beMagic === 0xcafebabe && bytes.length >= 8) {
    const nfat = u32be(bytes, 4);
    if (nfat > 0 && nfat <= 32) {
      for (let i: i64 = 0; i < nfat; i++) {
        const entryOff = (8 + i * 20) as usize;
        if (entryOff + 20 > bytes.length) break;
        const sliceOff = u32be(bytes, entryOff + 8);
        const sliceSize = u32be(bytes, entryOff + 12);
        if (
          sliceOff >= 0 &&
          sliceSize > 0 &&
          (sliceOff as usize) + (sliceSize as usize) <= bytes.length &&
          machoSliceHasDwarf(
            bytes,
            sliceOff as usize,
            (sliceOff + sliceSize) as usize,
          )
        )
          return true;
      }
      return false;
    }
  }
  return machoSliceHasDwarf(bytes, 0, bytes.length);
}

// Returns true if `binaryPath` embeds DWARF debug info directly.
export function hasEmbeddedDebugInfo(binaryPath: string): boolean {
  if (!isRegularFile(binaryPath)) return false;
  try {
    return hasEmbeddedDebugInfoBytes(readFileSync(binaryPath));
  } catch (e) {
    return false;
  }
}

function pushUnique(list: Mut<string[]>, value: string): void {
  if (!list.includes(value)) list.push(value);
}

function symbolMatchesBuildId(
  symbolPath: string,
  expected: string | undefined,
): { ok: boolean; foundId: string | undefined } {
  const ids = readBuildIds(symbolPath);
  if (expected === undefined) return { ok: true, foundId: ids[0] };
  for (const id of ids) {
    if (buildIdsMatch(id, expected!)) return { ok: true, foundId: id };
  }
  return { ok: false, foundId: ids[0] };
}

function searchDirForSplitDebug(
  dir: string,
  buildId: string | undefined,
  stem: string,
): string | undefined {
  if (!isDirectory(dir)) return undefined;

  if (buildId !== undefined && isValidBuildId(buildId!)) {
    const norm = normalizeBuildId(buildId!);
    if ((norm.length as i64) >= 3) {
      const head = norm.slice(0, 2);
      const tail = norm.slice(2);
      for (const p of [
        join(dir, ".build-id", head, `${tail}.debug`),
        join(dir, head, `${tail}.debug`),
      ]) {
        if (isRegularFile(p) && symbolMatchesBuildId(p, buildId).ok) return p;
      }
    }
  }

  const stemDsym = dsymDwarfFile(join(dir, `${stem}.dSYM`));
  if (stemDsym !== undefined && symbolMatchesBuildId(stemDsym!, buildId).ok)
    return stemDsym!;

  const stemDebug = join(dir, `${stem}.debug`);
  if (isRegularFile(stemDebug) && symbolMatchesBuildId(stemDebug, buildId).ok)
    return stemDebug;

  if (buildId !== undefined) {
    let entries: string[] = [];
    try {
      entries = readdirSync(dir);
    } catch (e) {
      return undefined;
    }
    for (const entry of entries) {
      if (entry.endsWith(".dSYM")) {
        const dwarf = dsymDwarfFile(join(dir, entry));
        if (dwarf !== undefined && symbolMatchesBuildId(dwarf!, buildId).ok)
          return dwarf!;
      }
    }
    for (const entry of entries) {
      if (entry.endsWith(".debug")) {
        const full = join(dir, entry);
        if (isRegularFile(full) && symbolMatchesBuildId(full, buildId).ok)
          return full;
      }
    }
  }
  return undefined;
}

// Locates split debug info (`.dSYM`, `.debug`, or `.build-id` cache) matching `binaryPath`'s
// build identity, and produces a clear warning when none is found and the binary has no embedded DWARF.
export function findSplitDebugInfo(
  binaryPath: string,
  symbolsDir: string | undefined,
  extraSearchDirs: Ref<string[]>,
): DebugInfoResult {
  const fullBinary = resolve(binaryPath);
  const buildId = extractBuildId(fullBinary);
  const stem = basename(fullBinary);
  let searchPaths: string[] = [];
  let mismatchPath: string | undefined = undefined;
  let mismatchId: string | undefined = undefined;

  if (symbolsDir !== undefined) pushUnique(searchPaths, resolve(symbolsDir!));

  // 1. Adjacent `<binary>.dSYM` and `<binary>.debug`.
  const adjDsymDir = `${fullBinary}.dSYM`;
  const adjDsym = dsymDwarfFile(adjDsymDir);
  if (adjDsym !== undefined) {
    const check = symbolMatchesBuildId(adjDsym!, buildId);
    if (check.ok) {
      pushUnique(searchPaths, dirname(fullBinary));
      return {
        buildId,
        symbolFile: adjDsym!,
        searchPaths,
        embedded: false,
        warning: undefined,
      };
    }
    mismatchPath = adjDsymDir;
    mismatchId = check.foundId;
  }

  const adjDebug = `${fullBinary}.debug`;
  if (isRegularFile(adjDebug)) {
    const check = symbolMatchesBuildId(adjDebug, buildId);
    if (check.ok) {
      pushUnique(searchPaths, dirname(fullBinary));
      return {
        buildId,
        symbolFile: adjDebug,
        searchPaths,
        embedded: false,
        warning: undefined,
      };
    }
    if (mismatchPath === undefined) {
      mismatchPath = adjDebug;
      mismatchId = check.foundId;
    }
  }

  // 2. Explicit `--symbols <dir>`, caller-supplied search dirs, binary directory, and caches.
  let dirs: string[] = [];
  if (symbolsDir !== undefined) pushUnique(dirs, resolve(symbolsDir!));
  for (const d of extraSearchDirs) pushUnique(dirs, resolve(d));
  pushUnique(dirs, dirname(fullBinary));
  pushUnique(dirs, join(homedir(), ".cache", "fish", "symbols"));
  pushUnique(dirs, join(homedir(), "Library", "Caches", "fish", "symbols"));

  for (const dir of dirs) {
    const found = searchDirForSplitDebug(dir, buildId, stem);
    if (found !== undefined) {
      pushUnique(searchPaths, dir);
      return {
        buildId,
        symbolFile: found!,
        searchPaths,
        embedded: false,
        warning: undefined,
      };
    }
  }

  // 3. Standard system build-id and debuginfod cache locations.
  if (buildId !== undefined && isValidBuildId(buildId!)) {
    const norm = normalizeBuildId(buildId!);
    if ((norm.length as i64) >= 3) {
      const head = norm.slice(0, 2);
      const tail = norm.slice(2);
      const stdPaths = [
        `/usr/lib/debug/.build-id/${head}/${tail}.debug`,
        `/usr/lib/debug${fullBinary}.debug`,
        join(homedir(), ".cache", "debuginfod_client", norm, "debuginfo"),
      ];
      for (const p of stdPaths) {
        if (isRegularFile(p) && symbolMatchesBuildId(p, buildId).ok) {
          pushUnique(searchPaths, dirname(p));
          return {
            buildId,
            symbolFile: p,
            searchPaths,
            embedded: false,
            warning: undefined,
          };
        }
      }
    }
  }

  // 4. Check whether the binary itself embeds DWARF debug info.
  const embedded = hasEmbeddedDebugInfo(fullBinary);
  if (embedded) {
    return {
      buildId,
      symbolFile: undefined,
      searchPaths,
      embedded: true,
      warning: undefined,
    };
  }

  // 5. No debug info found anywhere: emit a clear diagnostic warning.
  const idPart = buildId !== undefined ? ` (build id ${buildId!})` : "";
  const warning =
    mismatchPath !== undefined && mismatchId !== undefined
      ? `fishc debug: no matching debug info found for '${binaryPath}'${idPart}; '${mismatchPath!}' has build id ${mismatchId!}. Rebuild with '-g' or pass '--symbols <dir>' with matching split debug info.`
      : `fishc debug: no debug info found for '${binaryPath}'${idPart}; lldb will open without source lines or Fish variable types. Build with '-g' or pass '--symbols <dir>'.`;

  return {
    buildId,
    symbolFile: undefined,
    searchPaths,
    embedded: false,
    warning,
  };
}

// Parses the main executable path from `lsof -a -p <pid> -d txt -Fn` output.
export function parseLsofExecutable(output: string): string | undefined {
  let sawTxt = false;
  for (const line of output.split("\n")) {
    if (line === "ftxt") {
      sawTxt = true;
      continue;
    }
    if (sawTxt && line.startsWith("n")) {
      const path = line.slice(1).trim();
      if (path !== "" && path.startsWith("/")) return path;
      sawTxt = false;
    }
  }
  return undefined;
}

// Attempts to resolve the executable binary path for a running process `pid`.
export function processBinaryPath(pid: i64): string | undefined {
  if (process.platform === "linux") {
    try {
      const target = readlinkSync(`/proc/${pid}/exe`);
      // Linux appends " (deleted)" when the executable was unlinked while running.
      const clean = target.endsWith(" (deleted)")
        ? target.slice(0, -10)
        : target;
      return isRegularFile(clean) ? clean : undefined;
    } catch (e) {
      return undefined;
    }
  }
  if (process.platform === "darwin") {
    const lsof = which("lsof");
    if (lsof !== null) {
      const ran = spawnSync(lsof!, ["-a", "-p", `${pid}`, "-d", "txt", "-Fn"]);
      if (ran.status === 0) {
        const path = parseLsofExecutable(decodeUtf8(ran.stdout));
        if (path !== undefined && isRegularFile(path!)) return path!;
      }
    }
    const ps = which("ps");
    if (ps !== null) {
      const ran = spawnSync(ps!, ["-ww", "-p", `${pid}`, "-o", "comm="]);
      if (ran.status === 0) {
        const comm = decodeUtf8(ran.stdout).trim();
        if (comm.startsWith("/") && isRegularFile(comm)) return comm;
      }
    }
  }
  return undefined;
}

// Reads Linux's `/proc/sys/kernel/yama/ptrace_scope`, or undefined when absent.
export function readYamaPtraceScope(): string | undefined {
  const path = "/proc/sys/kernel/yama/ptrace_scope";
  if (!isRegularFile(path)) return undefined;
  try {
    return readFileSync(path, "utf8").trim();
  } catch (e) {
    return undefined;
  }
}

// Translates raw OS / lldb attach failure output into a clear, actionable message.
export function diagnoseAttachError(
  stderrText: string,
  pid: i64,
  platform: string,
  yamaScope: string | undefined = undefined,
): string | undefined {
  const lower = stderrText.toLowerCase();
  if (
    lower.includes("no such process") ||
    lower.includes("could not find a process") ||
    lower.includes("unable to find process") ||
    lower.includes("esrch")
  )
    return `fishc debug --attach: process ${pid} does not exist (it may have already exited)`;

  if (
    lower.includes("not allowed to attach") ||
    lower.includes("system integrity protection") ||
    lower.includes("task_for_pid") ||
    lower.includes("get-task-allow") ||
    lower.includes("developer mode") ||
    (platform === "darwin" && lower.includes("debugserver"))
  )
    return `fishc debug --attach: macOS refused the attach to PID ${pid} (System Integrity Protection or missing com.apple.security.get-task-allow entitlement). Enable Developer Mode ('DevToolsSecurity -enable') and ensure the target is not a SIP-protected system binary.`;

  if (
    lower.includes("ptrace_scope") ||
    lower.includes("yama") ||
    (platform === "linux" &&
      (lower.includes("operation not permitted") ||
        lower.includes("ptrace") ||
        lower.includes("permission denied")) &&
      (yamaScope === "1" || yamaScope === "2" || yamaScope === "3"))
  ) {
    if (yamaScope === "3")
      return `fishc debug --attach: Linux refused ptrace attach to PID ${pid} (kernel.yama.ptrace_scope=3 disables all ptrace attaches until reboot).`;
    const scope = yamaScope ?? "1";
    return `fishc debug --attach: Linux refused ptrace attach to PID ${pid} (kernel.yama.ptrace_scope=${scope}). Run with CAP_SYS_PTRACE/sudo or allow attaching with 'sudo sysctl -w kernel.yama.ptrace_scope=0'.`;
  }

  if (
    lower.includes("operation not permitted") ||
    lower.includes("permission denied") ||
    lower.includes("eperm") ||
    lower.includes("attach failed")
  )
    return `fishc debug --attach: the system refused to attach to PID ${pid} (permission denied). Check that you own the process and have debugger permissions.`;

  return undefined;
}

// Checks whether `pid` exists and whether OS policy is likely to refuse attaching before opening lldb.
export function preflightAttach(
  pid: i64,
  binaryPath: string | undefined,
): AttachPreflight {
  const killBin = which("kill") ?? "/bin/kill";
  const probe = spawnSync(killBin, ["-0", `${pid}`]);
  if (probe.status !== 0) {
    const errText = decodeUtf8(probe.stderr);
    const diag = diagnoseAttachError(
      errText,
      pid,
      process.platform,
      readYamaPtraceScope(),
    );
    return {
      ok: false,
      error:
        diag ??
        `fishc debug --attach: cannot signal PID ${pid}${errText.trim() !== "" ? `: ${errText.trim()}` : ""}`,
      warning: undefined,
    };
  }

  if (process.platform === "linux") {
    const scope = readYamaPtraceScope();
    if (scope === "3")
      return {
        ok: false,
        error: diagnoseAttachError("ptrace_scope", pid, "linux", "3"),
        warning: undefined,
      };
    if (scope === "1" || scope === "2") {
      return {
        ok: true,
        error: undefined,
        warning: `fishc debug --attach: kernel.yama.ptrace_scope=${scope!} may block non-child attaches; if lldb refuses the attach, run with CAP_SYS_PTRACE/sudo or 'sudo sysctl -w kernel.yama.ptrace_scope=0'.`,
      };
    }
  }

  if (
    process.platform === "darwin" &&
    binaryPath !== undefined &&
    (binaryPath!.startsWith("/System/") ||
      binaryPath!.startsWith("/usr/bin/") ||
      binaryPath!.startsWith("/bin/") ||
      binaryPath!.startsWith("/sbin/") ||
      binaryPath!.startsWith("/usr/sbin/"))
  ) {
    return {
      ok: true,
      error: undefined,
      warning: `fishc debug --attach: '${binaryPath!}' is a system binary protected by macOS System Integrity Protection; lldb may refuse the attach.`,
    };
  }

  return { ok: true, error: undefined, warning: undefined };
}

// Quotes a path for lldb command lines, also escaping backticks so lldb does not
// evaluate embedded expressions inside double-quoted arguments.
function lldbQuote(p: string): string {
  return JSON.stringify(p).replaceAll("`", "\\`");
}

// Builds the `lldb` argument list for `--attach <pid>` or `--core <file> <binary>`,
// loading Fish's display rules, configuring split debug info, and ensuring detach leaves
// attached processes running.
export function buildLldbArgs(
  mode: Ref<DebugMode>,
  rulesPath: string,
  debugInfo: Ref<DebugInfoResult>,
): string[] {
  let args: string[] = ["-O", `command script import ${lldbQuote(rulesPath)}`];

  if (debugInfo.searchPaths.length > 0) {
    const quotedPaths = debugInfo.searchPaths
      .map((p) => lldbQuote(p))
      .join(" ");
    args.push("-O");
    args.push(`settings set target.debug-file-search-paths ${quotedPaths}`);
  }

  if (mode.kind === "attach") {
    // Ensure detaching resumes the target and leaves the program running.
    args.push("-O");
    args.push("settings set target.process.detach-keeps-stopped false");
    args.push("-O");
    args.push("settings set target.detach-on-error true");
    args.push("-o");
    args.push(`process attach --pid ${mode.pid}`);
    if (debugInfo.symbolFile !== undefined) {
      args.push("-o");
      args.push(`target symbols add ${lldbQuote(debugInfo.symbolFile!)}`);
    }
    return args;
  }

  args.push("--core");
  args.push(mode.coreFile);
  if (debugInfo.symbolFile !== undefined) {
    args.push("-o");
    args.push(`target symbols add ${lldbQuote(debugInfo.symbolFile!)}`);
  }
  args.push("--");
  args.push(mode.binary);
  return args;
}
