// `fishc crash`: resolve a Fish crash report's backtrace addresses to Fish function names and
// source lines using the report's build ID, split debug info (.dSYM on macOS, .debug on Linux),
// and the build's `.fshnames` table.
import { spawnSync, which } from "std:child_process";
import { existsSync, readdirSync, readFileSync, statSync } from "std:fs";
import { homedir } from "std:os";
import { basename, dirname, join, resolve } from "std:path";
import { demangled, namesFrom, plainName } from "./demangle.fsh";

export type CrashReport = {
  fishc: string | undefined;
  buildId: string | undefined;
  loadAddress: string | undefined;
  binary: string | undefined;
  signal: string | undefined;
  message: string;
  addresses: string[];
};

export type ResolvedFrame = {
  index: i64;
  address: string;
  symbol: string | undefined;
  name: string | undefined;
  file: string | undefined;
  line: i64 | undefined;
  offset: string | undefined;
  resolved: boolean;
};

export type SymbolSources = {
  debugPath: string;
  binaryPath: string | undefined;
  namesPath: string | undefined;
  buildId: string | undefined;
};

export type SymbolicatedReport = {
  fishc: string | undefined;
  buildId: string | undefined;
  loadAddress: string | undefined;
  binary: string | undefined;
  debugInfo: string;
  namesTable: string | undefined;
  signal: string | undefined;
  message: string;
  frames: ResolvedFrame[];
};

// Parses a Fish runtime crash report into its header fields, message and raw backtrace addresses.
/** @throws {Error} */
export function parseCrashReport(text: string): CrashReport {
  const lines = text.replaceAll("\r\n", "\n").split("\n");
  let start: i64 = 0;
  while (start < (lines.length as i64) && lines[start as usize]!.trim() === "")
    start++;
  if (
    start >= (lines.length as i64) ||
    !lines[start as usize]!.trim().startsWith("fish crash report")
  )
    throw new Error(
      "not a Fish crash report (expected 'fish crash report' header)",
    );

  let fishc: string | undefined = undefined;
  let buildId: string | undefined = undefined;
  let loadAddress: string | undefined = undefined;
  let binary: string | undefined = undefined;
  let signal: string | undefined = undefined;
  let messageLines: string[] = [];
  let addresses: string[] = [];

  // 0 = header, 1 = message, 2 = backtrace
  let section: i64 = 0;
  for (let i: i64 = start + 1; i < (lines.length as i64); i++) {
    const raw = lines[i as usize]!;
    const trimmed = raw.trim();
    if (section === 0) {
      if (trimmed === "") continue;
      if (trimmed === "message:") {
        section = 1;
        continue;
      }
      if (trimmed === "backtrace:") {
        section = 2;
        continue;
      }
      const colon = raw.indexOf(":");
      if (colon > 0) {
        const key = raw.slice(0, colon).trim().toLowerCase();
        const val = raw.slice(colon + 1).trim();
        if (key === "fishc") fishc = val === "" ? undefined : val;
        else if (key === "build id")
          buildId = val === "" || val === "none" ? undefined : val;
        else if (key === "load address") {
          if (val !== "") {
            if (parseHexU64(val) === undefined)
              throw new Error(`invalid load address '${val}'`);
            loadAddress = val;
          }
        } else if (key === "binary") binary = val === "" ? undefined : val;
        else if (key === "signal") signal = val === "" ? undefined : val;
      }
    } else if (section === 1) {
      if (trimmed === "backtrace:") {
        section = 2;
        continue;
      }
      messageLines.push(raw);
    } else {
      if (trimmed === "") continue;
      const m = /0x[0-9a-fA-F]+/.exec(trimmed);
      if (m !== null) addresses.push(m![0]!);
    }
  }

  while (
    messageLines.length > 0 &&
    messageLines[messageLines.length - 1]!.trim() === ""
  )
    messageLines.pop();

  return {
    fishc,
    buildId,
    loadAddress,
    binary,
    signal,
    message: messageLines.join("\n"),
    addresses,
  };
}

// Normalizes a build ID or Mach-O UUID for comparison: lowercase hex without hyphens.
export function normalizeBuildId(id: string): string {
  return id.trim().replaceAll("-", "").toLowerCase();
}

// Whether a build ID or UUID contains only valid hex digits (and optional hyphens).
export function isValidBuildId(id: string): boolean {
  const raw = id.trim();
  if (!/^[0-9a-fA-F-]+$/.test(raw)) return false;
  const norm = normalizeBuildId(raw);
  return /^[0-9a-f]+$/.test(norm);
}

// Whether two build IDs or UUIDs denote the same build.
export function buildIdsMatch(a: string, b: string): boolean {
  const na = normalizeBuildId(a);
  const nb = normalizeBuildId(b);
  return na !== "" && na === nb;
}

// Parses a hex string (with or without `0x`) into an unsigned 64-bit integer.
export function parseHexU64(text: string): u64 | undefined {
  let s = text.trim();
  if (s.startsWith("0x") || s.startsWith("0X")) s = s.slice(2);
  if (s.length === 0 || (s.length as i64) > 16) return undefined;
  let value: u64 = 0 as u64;
  for (let i: usize = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    let digit: u64 = 0 as u64;
    if (c >= 48 && c <= 57) digit = (c - 48) as u64;
    else if (c >= 65 && c <= 70) digit = (c - 55) as u64;
    else if (c >= 97 && c <= 102) digit = (c - 87) as u64;
    else return undefined;
    value = ((value << (4 as u64)) | digit) as u64;
  }
  return value;
}

// Computes the file-relative address (`address - loadAddress`) for ELF symbolizers like
// `llvm-symbolizer` and `addr2line`. Returns `address` unchanged if `loadAddress` is absent
// or larger than `address`.
export function relativeAddress(
  address: string,
  loadAddress: string | undefined,
): string {
  if (loadAddress === undefined) return address;
  const addr = parseHexU64(address);
  const base = parseHexU64(loadAddress!);
  if (addr === undefined || base === undefined || addr! < base!) return address;
  const rel: u64 = (addr! - base!) as u64;
  return `0x${rel.toString(16)}`;
}

function u16le(b: Ref<Uint8Array>, off: usize): i64 {
  return (b[off] as i64) | ((b[off + 1] as i64) << 8);
}

function u16be(b: Ref<Uint8Array>, off: usize): i64 {
  return ((b[off] as i64) << 8) | (b[off + 1] as i64);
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
  const lo = u32le(b, off);
  const hi = u32le(b, off + 4);
  return lo | (hi << 32);
}

function u64be(b: Ref<Uint8Array>, off: usize): i64 {
  const hi = u32be(b, off);
  const lo = u32be(b, off + 4);
  return (hi << 32) | lo;
}

function hexByte(n: u8, upper: boolean): string {
  const s = (n as i64).toString(16).padStart(2, "0");
  return upper ? s.toUpperCase() : s;
}

function formatUuid(b: Ref<Uint8Array>, off: usize): string {
  let out = "";
  for (let i: usize = 0; i < 16; i++) {
    if (i === 4 || i === 6 || i === 8 || i === 10) out += "-";
    out += hexByte(b[off + i], true);
  }
  return out;
}

function pushUnique(list: Mut<string[]>, value: string): void {
  if (!list.includes(value)) list.push(value);
}

function parseMachoSlice(
  b: Ref<Uint8Array>,
  start: usize,
  end: usize,
  out: Mut<string[]>,
): void {
  if (end < start || end - start < 28) return;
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
    } else return;
  }
  if (end - start < headerSize) return;
  const ncmds = le ? u32le(b, start + 16) : u32be(b, start + 16);
  let pos: usize = start + headerSize;
  for (let i: i64 = 0; i < ncmds; i++) {
    if (pos + 8 > end) break;
    const cmd = le ? u32le(b, pos) : u32be(b, pos);
    const cmdsize = le ? u32le(b, pos + 4) : u32be(b, pos + 4);
    if (cmdsize < 8 || pos + (cmdsize as usize) > end) break;
    // LC_UUID = 0x1b
    if (cmd === 0x1b && cmdsize >= 24) {
      pushUnique(out, formatUuid(b, pos + 8));
      return;
    }
    pos += cmdsize as usize;
  }
}

function parseElfNoteRegion(
  b: Ref<Uint8Array>,
  start: usize,
  size: usize,
  le: boolean,
  out: Mut<string[]>,
): void {
  if (start > b.length || size > b.length - start) return;
  const end = start + size;
  let pos = start;
  while (pos + 12 <= end) {
    const namesz = le ? u32le(b, pos) : u32be(b, pos);
    const descsz = le ? u32le(b, pos + 4) : u32be(b, pos + 4);
    const type = le ? u32le(b, pos + 8) : u32be(b, pos + 8);
    if (namesz < 0 || descsz < 0) break;
    const nameOff = pos + 12;
    const nameAligned = ((namesz + 3) & ~3) as usize;
    const descOff = nameOff + nameAligned;
    const descAligned = ((descsz + 3) & ~3) as usize;
    if (descOff + (descsz as usize) > end) break;
    // NT_GNU_BUILD_ID = 3, name = "GNU\0"
    if (
      type === 3 &&
      namesz === 4 &&
      b[nameOff] === 71 &&
      b[nameOff + 1] === 78 &&
      b[nameOff + 2] === 85 &&
      b[nameOff + 3] === 0 &&
      descsz > 0
    ) {
      let hex = "";
      const limit = descsz < 64 ? descsz : 64;
      for (let k: i64 = 0; k < limit; k++)
        hex += hexByte(b[descOff + (k as usize)], false);
      pushUnique(out, hex);
      return;
    }
    pos = descOff + descAligned;
  }
}

function parseElf(b: Ref<Uint8Array>, out: Mut<string[]>): void {
  if (b.length < 52) return;
  const cls = b[4]; // 1 = 32-bit, 2 = 64-bit
  const data = b[5]; // 1 = LE, 2 = BE
  if ((cls !== 1 && cls !== 2) || (data !== 1 && data !== 2)) return;
  const le = data === 1;
  const is64 = cls === 2;
  if (is64 && b.length < 64) return;

  // Check SHT_NOTE (7) sections first: split `.debug` files preserve section headers.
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

  if (shoff > 0 && shentsize >= (is64 ? 40 : 24) && shnum > 0) {
    for (let i: i64 = 0; i < shnum; i++) {
      const off = (shoff + i * shentsize) as usize;
      if (off + (shentsize as usize) > b.length) break;
      const shType = le ? u32le(b, off + 4) : u32be(b, off + 4);
      if (shType !== 7) continue;
      const secOff = is64
        ? le
          ? u64le(b, off + 24)
          : u64be(b, off + 24)
        : le
          ? u32le(b, off + 16)
          : u32be(b, off + 16);
      const secSize = is64
        ? le
          ? u64le(b, off + 32)
          : u64be(b, off + 32)
        : le
          ? u32le(b, off + 20)
          : u32be(b, off + 20);
      if (secOff >= 0 && secSize > 0)
        parseElfNoteRegion(b, secOff as usize, secSize as usize, le, out);
    }
  }

  // Also check PT_NOTE (4) program headers for executables whose section headers were stripped.
  const phoff = is64
    ? le
      ? u64le(b, 32)
      : u64be(b, 32)
    : le
      ? u32le(b, 28)
      : u32be(b, 28);
  const phentsize = is64
    ? le
      ? u16le(b, 54)
      : u16be(b, 54)
    : le
      ? u16le(b, 42)
      : u16be(b, 42);
  const phnum = is64
    ? le
      ? u16le(b, 56)
      : u16be(b, 56)
    : le
      ? u16le(b, 44)
      : u16be(b, 44);

  if (phoff > 0 && phentsize >= (is64 ? 40 : 20) && phnum > 0) {
    for (let i: i64 = 0; i < phnum; i++) {
      const off = (phoff + i * phentsize) as usize;
      if (off + (phentsize as usize) > b.length) break;
      const pType = le ? u32le(b, off) : u32be(b, off);
      if (pType !== 4) continue;
      const segOff = is64
        ? le
          ? u64le(b, off + 8)
          : u64be(b, off + 8)
        : le
          ? u32le(b, off + 4)
          : u32be(b, off + 4);
      const segFilesz = is64
        ? le
          ? u64le(b, off + 32)
          : u64be(b, off + 32)
        : le
          ? u32le(b, off + 16)
          : u32be(b, off + 16);
      if (segOff >= 0 && segFilesz > 0)
        parseElfNoteRegion(b, segOff as usize, segFilesz as usize, le, out);
    }
  }
}

// Extracts Mach-O UUIDs or ELF GNU build IDs from raw object/executable bytes.
export function buildIdsFromBytes(bytes: Ref<Uint8Array>): string[] {
  let out: string[] = [];
  if (bytes.length < 4) return out;
  // ELF magic: 0x7f 'E' 'L' 'F'
  if (
    bytes[0] === 0x7f &&
    bytes[1] === 0x45 &&
    bytes[2] === 0x4c &&
    bytes[3] === 0x46
  ) {
    parseElf(bytes, out);
    return out;
  }
  // Mach-O fat/universal magic: 0xcafebabe (big-endian)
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
          (sliceOff as usize) + (sliceSize as usize) <= bytes.length
        )
          parseMachoSlice(
            bytes,
            sliceOff as usize,
            (sliceOff + sliceSize) as usize,
            out,
          );
      }
      return out;
    }
  }
  parseMachoSlice(bytes, 0, bytes.length, out);
  return out;
}

// Returns the Mach-O DWARF file inside a `.dSYM` bundle directory, if present.
export function dsymDwarfFile(dsymDir: string): string | undefined {
  const dwarfDir = join(dsymDir, "Contents", "Resources", "DWARF");
  if (!existsSync(dwarfDir)) return undefined;
  try {
    const entries = readdirSync(dwarfDir);
    const stem = basename(dsymDir).endsWith(".dSYM")
      ? basename(dsymDir).slice(0, -5)
      : basename(dsymDir);
    if (entries.includes(stem)) {
      const preferred = join(dwarfDir, stem);
      if (statSync(preferred).isFile()) return preferred;
    }
    for (const entry of entries) {
      const full = join(dwarfDir, entry);
      if (statSync(full).isFile()) return full;
    }
  } catch (e) {
    return undefined;
  }
  return undefined;
}

// Reads Mach-O UUIDs or ELF GNU build IDs from a binary, `.debug` file, or `.dSYM` bundle.
export function readBuildIds(path: string): string[] {
  if (!existsSync(path)) return [];
  try {
    const st = statSync(path);
    if (st.isDirectory()) {
      const dwarf = dsymDwarfFile(path);
      if (dwarf === undefined) return [];
      const bytes = readFileSync(dwarf!);
      return buildIdsFromBytes(bytes);
    }
    if (!st.isFile()) return [];
    const bytes = readFileSync(path);
    return buildIdsFromBytes(bytes);
  } catch (e) {
    return [];
  }
}

// Infers the binary name stem from a crash report filename like `prog-12345-1.crash`.
export function reportBinaryStem(
  reportPath: string | undefined,
): string | undefined {
  if (reportPath === undefined) return undefined;
  let name = basename(reportPath!);
  if (name.endsWith(".crash")) name = name.slice(0, -6);
  const m = /^(.+)-\d+-\d+$/.exec(name);
  if (m !== null) return m![1]!;
  return name === "" ? undefined : name;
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

// Resolves a candidate path (which may be a `.dSYM` directory, `.debug` file, or binary) into
// the actual file passed to symbolizers.
function symbolFileOf(candidate: string): string | undefined {
  if (isDirectory(candidate)) return dsymDwarfFile(candidate);
  if (isRegularFile(candidate)) return candidate;
  return undefined;
}

function matchedBuildId(
  path: string,
  expected: string | undefined,
): { ok: boolean; id: string | undefined } {
  const ids = readBuildIds(path);
  if (expected === undefined) return { ok: true, id: ids[0] };
  for (const id of ids) {
    if (buildIdsMatch(id, expected!)) return { ok: true, id };
  }
  return { ok: false, id: ids[0] };
}

function dsymBasePath(debugPath: string): string | undefined {
  const marker = ".dSYM/Contents/Resources/DWARF/";
  const at = debugPath.indexOf(marker);
  if (at >= 0) return debugPath.slice(0, at);
  return undefined;
}

// Finds the `.fshnames` table corresponding to a binary, debug info file, or symbols directory.
export function findNamesTable(
  binaryPath: string | undefined,
  debugPath: string,
  symbolsDir: string | undefined,
  buildId: string | undefined,
  stem: string | undefined,
): string | undefined {
  let candidates: string[] = [];
  if (binaryPath !== undefined) candidates.push(`${binaryPath!}.fshnames`);
  const dsymBase = dsymBasePath(debugPath);
  if (dsymBase !== undefined) candidates.push(`${dsymBase!}.fshnames`);
  if (debugPath.endsWith(".debug"))
    candidates.push(`${debugPath.slice(0, -6)}.fshnames`);
  candidates.push(`${debugPath}.fshnames`);
  if (symbolsDir !== undefined) {
    if (binaryPath !== undefined)
      candidates.push(join(symbolsDir!, `${basename(binaryPath!)}.fshnames`));
    if (stem !== undefined)
      candidates.push(join(symbolsDir!, `${stem!}.fshnames`));
    if (buildId !== undefined && isValidBuildId(buildId!)) {
      candidates.push(join(symbolsDir!, `${buildId!.trim()}.fshnames`));
      candidates.push(
        join(symbolsDir!, `${normalizeBuildId(buildId!)}.fshnames`),
      );
    }
  }
  for (const c of candidates) {
    if (isRegularFile(c)) return c;
  }
  return undefined;
}

function buildIdDebugPaths(dir: string, buildId: string): string[] {
  if (!isValidBuildId(buildId)) return [];
  const norm = normalizeBuildId(buildId);
  if ((norm.length as i64) < 3) return [];
  const head = norm.slice(0, 2);
  const tail = norm.slice(2);
  return [
    join(dir, ".build-id", head, `${tail}.debug`),
    join(dir, head, `${tail}.debug`),
  ];
}

// Searches a directory for a matching `.dSYM`, `.debug` file, `.build-id` entry, or binary.
function searchDirectoryForDebug(
  dir: string,
  buildId: string | undefined,
  stem: string | undefined,
  allowPlainBinary: boolean,
):
  | {
      debugPath: string;
      binaryPath: string | undefined;
      id: string | undefined;
    }
  | undefined {
  if (!isDirectory(dir)) return undefined;

  // 1. Standard `.build-id/<xx>/<rest>.debug` layout inside `dir`.
  if (buildId !== undefined) {
    for (const p of buildIdDebugPaths(dir, buildId!)) {
      if (isRegularFile(p)) {
        const m = matchedBuildId(p, buildId);
        if (m.ok) return { debugPath: p, binaryPath: undefined, id: m.id };
      }
    }
  }

  // 2. Direct stem-named artifacts first: `<stem>.dSYM`, `<stem>.debug`, `<stem>`.
  if (stem !== undefined) {
    const stemDsym = join(dir, `${stem!}.dSYM`);
    const stemDsymFile = symbolFileOf(stemDsym);
    if (stemDsymFile !== undefined) {
      const m = matchedBuildId(stemDsymFile!, buildId);
      if (m.ok) {
        const bin = join(dir, stem!);
        return {
          debugPath: stemDsymFile!,
          binaryPath: isRegularFile(bin) ? bin : undefined,
          id: m.id,
        };
      }
    }
    const stemDebug = join(dir, `${stem!}.debug`);
    if (isRegularFile(stemDebug)) {
      const m = matchedBuildId(stemDebug, buildId);
      if (m.ok) {
        const bin = join(dir, stem!);
        return {
          debugPath: stemDebug,
          binaryPath: isRegularFile(bin) ? bin : undefined,
          id: m.id,
        };
      }
    }
    if (allowPlainBinary) {
      const stemBin = join(dir, stem!);
      if (isRegularFile(stemBin)) {
        const m = matchedBuildId(stemBin, buildId);
        if (m.ok) return { debugPath: stemBin, binaryPath: stemBin, id: m.id };
      }
    }
  }

  // 3. Scan directory entries by build ID (prefer .dSYM and .debug before plain binaries).
  if (buildId !== undefined) {
    let entries: string[] = [];
    try {
      entries = readdirSync(dir);
    } catch (e) {
      return undefined;
    }
    let dsyms: string[] = [];
    let debugs: string[] = [];
    let others: string[] = [];
    for (const entry of entries) {
      if (entry.endsWith(".dSYM")) dsyms.push(entry);
      else if (entry.endsWith(".debug")) debugs.push(entry);
      else if (
        !entry.endsWith(".crash") &&
        !entry.endsWith(".fsh") &&
        !entry.endsWith(".fshnames") &&
        !entry.endsWith(".json")
      )
        others.push(entry);
    }
    for (const entry of dsyms) {
      const full = join(dir, entry);
      const dwarf = symbolFileOf(full);
      if (dwarf === undefined) continue;
      const m = matchedBuildId(dwarf!, buildId);
      if (m.ok) {
        const bin = join(dir, entry.slice(0, -5));
        return {
          debugPath: dwarf!,
          binaryPath: isRegularFile(bin) ? bin : undefined,
          id: m.id,
        };
      }
    }
    for (const entry of debugs) {
      const full = join(dir, entry);
      if (!isRegularFile(full)) continue;
      const m = matchedBuildId(full, buildId);
      if (m.ok) {
        const bin = join(dir, entry.slice(0, -6));
        return {
          debugPath: full,
          binaryPath: isRegularFile(bin) ? bin : undefined,
          id: m.id,
        };
      }
    }
    if (allowPlainBinary) {
      for (const entry of others) {
        const full = join(dir, entry);
        if (!isRegularFile(full)) continue;
        const m = matchedBuildId(full, buildId);
        if (m.ok) return { debugPath: full, binaryPath: full, id: m.id };
      }
    }
  }

  return undefined;
}

// Locates matching debug info (`.dSYM`, `.debug`, or binary) and `.fshnames` for a crash report.
/** @throws {Error} */
export function locateSymbols(
  report: Ref<CrashReport>,
  reportPath: string | undefined,
  binaryOpt: string | undefined,
  symbolsDir: string | undefined,
): SymbolSources {
  const stem = reportBinaryStem(reportPath);

  if (symbolsDir !== undefined && !isDirectory(symbolsDir!))
    throw new Error(`symbols directory '${symbolsDir!}' doesn't exist`);

  // Case 1: explicit `--binary <path>`
  if (binaryOpt !== undefined) {
    if (!existsSync(binaryOpt!))
      throw new Error(`binary '${binaryOpt!}' doesn't exist`);
    const binSym = symbolFileOf(binaryOpt!);
    if (binSym === undefined)
      throw new Error(`'${binaryOpt!}' is not a binary or .dSYM bundle`);

    const binCheck = matchedBuildId(binSym!, report.buildId);
    if (
      report.buildId !== undefined &&
      !binCheck.ok &&
      binCheck.id !== undefined
    )
      throw new Error(
        `build id mismatch: crash report has ${report.buildId!}, but '${binaryOpt!}' has ${binCheck.id!}`,
      );

    // Prefer adjacent split debug info (.dSYM or .debug) matching the build ID.
    let debugPath = binSym!;
    let foundId = binCheck.id;
    const adjDsym = symbolFileOf(`${binaryOpt!}.dSYM`);
    const adjDsymMatch =
      adjDsym !== undefined
        ? matchedBuildId(adjDsym!, report.buildId)
        : undefined;
    if (adjDsym !== undefined && adjDsymMatch!.ok) {
      debugPath = adjDsym!;
      foundId = adjDsymMatch!.id ?? foundId;
    } else if (isRegularFile(`${binaryOpt!}.debug`)) {
      const adjDebugPath = `${binaryOpt!}.debug`;
      const adjDebugMatch = matchedBuildId(adjDebugPath, report.buildId);
      if (adjDebugMatch.ok) {
        debugPath = adjDebugPath;
        foundId = adjDebugMatch.id ?? foundId;
      }
    } else if (symbolsDir !== undefined) {
      const fromSymDir = searchDirectoryForDebug(
        symbolsDir!,
        report.buildId ?? foundId,
        basename(binaryOpt!),
        false,
      );
      if (fromSymDir !== undefined) {
        debugPath = fromSymDir!.debugPath;
        foundId = fromSymDir!.id ?? foundId;
      }
    }

    const binPath = isDirectory(binaryOpt!) ? undefined : binaryOpt!;
    const namesPath = findNamesTable(
      binPath,
      debugPath,
      symbolsDir,
      report.buildId ?? foundId,
      basename(binaryOpt!),
    );
    return { debugPath, binaryPath: binPath, namesPath, buildId: foundId };
  }

  // Case 2: explicit `--symbols <dir>` (takes precedence over untrusted report.binary)
  if (symbolsDir !== undefined) {
    const found = searchDirectoryForDebug(
      symbolsDir!,
      report.buildId,
      stem,
      true,
    );
    if (found !== undefined) {
      const namesPath = findNamesTable(
        found!.binaryPath,
        found!.debugPath,
        symbolsDir,
        report.buildId ?? found!.id,
        stem,
      );
      return {
        debugPath: found!.debugPath,
        binaryPath: found!.binaryPath,
        namesPath,
        buildId: found!.id,
      };
    }
  }

  // Case 3: report itself names a binary path
  if (report.binary !== undefined && existsSync(report.binary!)) {
    const repBin = report.binary!;
    const repSym = symbolFileOf(repBin);
    const repMatch =
      repSym !== undefined
        ? matchedBuildId(repSym!, report.buildId)
        : undefined;
    if (repSym !== undefined && repMatch!.ok) {
      let debugPath = repSym!;
      let id = repMatch!.id;
      const adjDsym = symbolFileOf(`${repBin}.dSYM`);
      const adjDsymMatch =
        adjDsym !== undefined
          ? matchedBuildId(adjDsym!, report.buildId)
          : undefined;
      if (adjDsym !== undefined && adjDsymMatch!.ok) {
        debugPath = adjDsym!;
        id = adjDsymMatch!.id ?? id;
      } else if (isRegularFile(`${repBin}.debug`)) {
        const adjDebugPath = `${repBin}.debug`;
        const adjDebugMatch = matchedBuildId(adjDebugPath, report.buildId);
        if (adjDebugMatch.ok) {
          debugPath = adjDebugPath;
          id = adjDebugMatch.id ?? id;
        }
      }
      const namesPath = findNamesTable(
        isDirectory(repBin) ? undefined : repBin,
        debugPath,
        symbolsDir,
        report.buildId ?? id,
        basename(repBin),
      );
      return {
        debugPath,
        binaryPath: isDirectory(repBin) ? undefined : repBin,
        namesPath,
        buildId: id,
      };
    }
  }

  // Case 4: directory containing the crash report
  if (reportPath !== undefined) {
    const reportDir = dirname(resolve(reportPath!));
    const found = searchDirectoryForDebug(
      reportDir,
      report.buildId,
      stem,
      true,
    );
    if (found !== undefined) {
      const namesPath = findNamesTable(
        found!.binaryPath,
        found!.debugPath,
        symbolsDir,
        report.buildId ?? found!.id,
        stem,
      );
      return {
        debugPath: found!.debugPath,
        binaryPath: found!.binaryPath,
        namesPath,
        buildId: found!.id,
      };
    }
  }

  // Case 5: current working directory (when stem or build ID matches)
  const cwdFound = searchDirectoryForDebug(
    process.cwd(),
    report.buildId,
    stem,
    true,
  );
  if (cwdFound !== undefined) {
    const namesPath = findNamesTable(
      cwdFound!.binaryPath,
      cwdFound!.debugPath,
      symbolsDir,
      report.buildId ?? cwdFound!.id,
      stem,
    );
    return {
      debugPath: cwdFound!.debugPath,
      binaryPath: cwdFound!.binaryPath,
      namesPath,
      buildId: cwdFound!.id,
    };
  }

  // Case 6: standard system build-id cache paths
  if (report.buildId !== undefined && isValidBuildId(report.buildId!)) {
    const norm = normalizeBuildId(report.buildId!);
    if ((norm.length as i64) >= 3) {
      const head = norm.slice(0, 2);
      const tail = norm.slice(2);
      const stdPaths = [
        `/usr/lib/debug/.build-id/${head}/${tail}.debug`,
        join(homedir(), ".cache", "debuginfod_client", norm, "debuginfo"),
      ];
      for (const p of stdPaths) {
        if (isRegularFile(p) && matchedBuildId(p, report.buildId).ok) {
          const namesPath = findNamesTable(
            undefined,
            p,
            symbolsDir,
            report.buildId,
            stem,
          );
          return {
            debugPath: p,
            binaryPath: undefined,
            namesPath,
            buildId: report.buildId,
          };
        }
      }
    }
  }

  throw new Error(
    `no matching debug info or binary found${report.buildId !== undefined ? ` for build id ${report.buildId!}` : ""}; pass --binary <path> or --symbols <dir>`,
  );
}

// Maps a raw symbol name from a symbolizer to its Fish name via `.fshnames` or Fish demangling.
export function fishSymbolName(
  rawSymbol: string,
  names: Ref<Map<string, string>>,
): string {
  const unprefixed = rawSymbol.startsWith("_fsh.")
    ? rawSymbol.slice(1)
    : rawSymbol;
  const exact = names.get(unprefixed);
  if (exact !== undefined) return exact!;
  if (unprefixed.startsWith("fsh.")) return plainName(unprefixed);
  return demangled(rawSymbol, names);
}

// Parses a single line of `atos` output into a ResolvedFrame.
export function parseAtosLine(
  line: string,
  address: string,
  index: i64,
  names: Ref<Map<string, string>>,
): ResolvedFrame {
  const trimmed = line.trim();
  if (trimmed === "" || /^0x[0-9a-fA-F]+(\s+\(in\s+[^)]+\))?$/.test(trimmed)) {
    return {
      index,
      address,
      symbol: undefined,
      name: undefined,
      file: undefined,
      line: undefined,
      offset: undefined,
      resolved: false,
    };
  }

  // Format: `<sym> (in <image>) (<file>:<line>)`
  const withLoc = /^(.+?)\s+\(in\s+[^)]+\)\s+\((.+):(\d+)\)$/.exec(trimmed);
  if (withLoc !== null) {
    const rawSym = withLoc![1]!.trim();
    const file = withLoc![2]!.trim();
    const lineNum = parseInt(withLoc![3]!) ?? undefined;
    return {
      index,
      address,
      symbol: rawSym,
      name: fishSymbolName(rawSym, names),
      file,
      line: lineNum,
      offset: undefined,
      resolved: true,
    };
  }

  // Format: `<sym> (in <image>) + <offset>`
  const withOff = /^(.+?)\s+\(in\s+[^)]+\)\s+\+\s+(\d+)$/.exec(trimmed);
  if (withOff !== null) {
    const rawSym = withOff![1]!.trim();
    return {
      index,
      address,
      symbol: rawSym,
      name: fishSymbolName(rawSym, names),
      file: undefined,
      line: undefined,
      offset: `+${withOff![2]!}`,
      resolved: rawSym !== "<deduplicated_symbol>",
    };
  }

  // Format: `<sym> (in <image>)`
  const withImg = /^(.+?)\s+\(in\s+[^)]+\)$/.exec(trimmed);
  if (withImg !== null) {
    const rawSym = withImg![1]!.trim();
    return {
      index,
      address,
      symbol: rawSym,
      name: fishSymbolName(rawSym, names),
      file: undefined,
      line: undefined,
      offset: undefined,
      resolved: true,
    };
  }

  return {
    index,
    address,
    symbol: trimmed,
    name: fishSymbolName(trimmed, names),
    file: undefined,
    line: undefined,
    offset: undefined,
    resolved: true,
  };
}

// Parses GNU-style 2-line-per-address output from `llvm-symbolizer --output-style=GNU` or `addr2line -f`.
export function parseGnuSymbolizerOutput(
  output: string,
  addresses: Ref<string[]>,
  names: Ref<Map<string, string>>,
): ResolvedFrame[] {
  const rawLines = output.replaceAll("\r\n", "\n").split("\n");
  let frames: ResolvedFrame[] = [];
  for (let i: i64 = 0; i < (addresses.length as i64); i++) {
    const addr = addresses[i as usize]!;
    const symLine =
      2 * i < (rawLines.length as i64)
        ? rawLines[(2 * i) as usize]!.trim()
        : "";
    const locLine =
      2 * i + 1 < (rawLines.length as i64)
        ? rawLines[(2 * i + 1) as usize]!.trim()
        : "";

    const rawSym = symLine === "" || symLine === "??" ? undefined : symLine;
    // Strip optional ` (discriminator N)` suffix from addr2line/llvm-symbolizer
    const cleanLoc = locLine.replace(/\s+\(discriminator\s+\d+\)$/, "");
    let file: string | undefined = undefined;
    let lineNum: i64 | undefined = undefined;
    const colon = cleanLoc.lastIndexOf(":");
    if (colon > 0) {
      const f = cleanLoc.slice(0, colon);
      const l = cleanLoc.slice(colon + 1);
      if (f !== "??" && f !== "") {
        file = f;
        const parsed = parseInt(l);
        if (parsed !== null && parsed! > 0) lineNum = parsed!;
      }
    }

    frames.push({
      index: i,
      address: addr,
      symbol: rawSym,
      name: rawSym !== undefined ? fishSymbolName(rawSym!, names) : undefined,
      file,
      line: lineNum,
      offset: undefined,
      resolved: rawSym !== undefined || file !== undefined,
    });
  }
  return frames;
}

// Resolves raw backtrace addresses against `debugPath` via `atos` (macOS) or
// `llvm-symbolizer` / `addr2line` (Linux and fallback).
/** @throws {Error} */
export function resolveAddresses(
  debugPath: string,
  loadAddress: string | undefined,
  addresses: Ref<string[]>,
  names: Ref<Map<string, string>>,
): ResolvedFrame[] {
  if (addresses.length === 0) return [];
  const decoder = new TextDecoder();
  const resolvedDebug = resolve(debugPath);

  let canonicalLoad: string | undefined = undefined;
  if (loadAddress !== undefined) {
    const parsedLoad = parseHexU64(loadAddress!);
    if (parsedLoad === undefined)
      throw new Error(`invalid load address '${loadAddress!}'`);
    canonicalLoad = `0x${parsedLoad!.toString(16)}`;
  }

  let canonicalAddrs: string[] = [];
  for (const a of addresses) {
    const parsed = parseHexU64(a);
    if (parsed === undefined)
      throw new Error(`invalid backtrace address '${a}'`);
    canonicalAddrs.push(`0x${parsed!.toString(16)}`);
  }

  if (process.platform === "darwin" && which("atos") !== null) {
    let args: string[] = ["-o", resolvedDebug];
    if (canonicalLoad !== undefined) {
      args.push("-l");
      args.push(canonicalLoad!);
    }
    for (const a of canonicalAddrs) args.push(a);
    const run = spawnSync("atos", args);
    if (run.error !== null)
      throw new Error(`failed to run atos: ${run.error!.message}`);
    if ((run.status ?? -1) !== 0) {
      const err = decoder.decode(run.stderr).trim();
      throw new Error(
        `atos failed${err !== "" ? `: ${err}` : ` with exit code ${run.status ?? -1}`}`,
      );
    }
    const lines = decoder
      .decode(run.stdout)
      .replaceAll("\r\n", "\n")
      .split("\n");
    let frames: ResolvedFrame[] = [];
    for (let i: i64 = 0; i < (addresses.length as i64); i++) {
      const line = i < (lines.length as i64) ? lines[i as usize]! : "";
      frames.push(parseAtosLine(line, addresses[i as usize]!, i, names));
    }
    return frames;
  }

  let relAddrs: string[] = [];
  for (const a of canonicalAddrs)
    relAddrs.push(relativeAddress(a, canonicalLoad));

  const llvmSym = which("llvm-symbolizer");
  if (llvmSym !== null) {
    let args: string[] = [
      `--obj=${resolvedDebug}`,
      "--no-demangle",
      "--inlining=false",
      "--output-style=GNU",
      "--",
    ];
    for (const a of relAddrs) args.push(a);
    const run = spawnSync(llvmSym!, args);
    if (run.error !== null)
      throw new Error(`failed to run llvm-symbolizer: ${run.error!.message}`);
    if ((run.status ?? -1) !== 0) {
      const err = decoder.decode(run.stderr).trim();
      throw new Error(
        `llvm-symbolizer failed${err !== "" ? `: ${err}` : ` with exit code ${run.status ?? -1}`}`,
      );
    }
    return parseGnuSymbolizerOutput(
      decoder.decode(run.stdout),
      addresses,
      names,
    );
  }

  const addr2line = which("addr2line");
  if (addr2line !== null) {
    let args: string[] = ["-f", "-e", resolvedDebug, "--"];
    for (const a of relAddrs) args.push(a);
    const run = spawnSync(addr2line!, args);
    if (run.error !== null)
      throw new Error(`failed to run addr2line: ${run.error!.message}`);
    if ((run.status ?? -1) !== 0) {
      const err = decoder.decode(run.stderr).trim();
      throw new Error(
        `addr2line failed${err !== "" ? `: ${err}` : ` with exit code ${run.status ?? -1}`}`,
      );
    }
    return parseGnuSymbolizerOutput(
      decoder.decode(run.stdout),
      addresses,
      names,
    );
  }

  throw new Error(
    "no symbolizer found on PATH (need atos on macOS, or llvm-symbolizer / addr2line on Linux)",
  );
}

// End-to-end symbolication of a crash report file.
/** @throws {Error | IoError} */
export function symbolicateCrash(
  reportPath: string,
  binaryOpt: string | undefined,
  symbolsDir: string | undefined,
): SymbolicatedReport {
  if (!existsSync(reportPath))
    throw new Error(`crash report '${reportPath}' doesn't exist`);
  const text = readFileSync(reportPath, "utf8");
  const parsed = parseCrashReport(text);
  const sources = locateSymbols(parsed, reportPath, binaryOpt, symbolsDir);

  let names = new Map<string, string>();
  if (sources.namesPath !== undefined) {
    try {
      names = namesFrom(readFileSync(sources.namesPath!, "utf8"));
    } catch (e) {
      throw new Error(
        `invalid names table '${sources.namesPath!}': ${(e as { message: string }).message}`,
      );
    }
  }

  const frames = resolveAddresses(
    sources.debugPath,
    parsed.loadAddress,
    parsed.addresses,
    names,
  );

  return {
    fishc: parsed.fishc,
    buildId: parsed.buildId ?? sources.buildId,
    loadAddress: parsed.loadAddress,
    binary: sources.binaryPath ?? parsed.binary,
    debugInfo: sources.debugPath,
    namesTable: sources.namesPath,
    signal: parsed.signal,
    message: parsed.message,
    frames,
  };
}

// Formats a symbolicated crash report as human-readable text.
export function formatCrashText(report: Ref<SymbolicatedReport>): string {
  let lines: string[] = ["fish crash report"];
  if (report.fishc !== undefined) lines.push(`fishc: ${report.fishc!}`);
  if (report.buildId !== undefined) lines.push(`build id: ${report.buildId!}`);
  if (report.signal !== undefined) lines.push(`signal: ${report.signal!}`);
  if (report.binary !== undefined) lines.push(`binary: ${report.binary!}`);
  lines.push(`debug info: ${report.debugInfo}`);
  if (report.namesTable !== undefined)
    lines.push(`names table: ${report.namesTable!}`);
  if (report.message !== "") {
    lines.push("message:");
    for (const m of report.message.split("\n")) lines.push(`  ${m}`);
  }
  lines.push("backtrace:");
  if (report.frames.length === 0) {
    lines.push("  (no frames)");
  } else {
    for (const f of report.frames) {
      const idx = `#${f.index}`.padEnd(4);
      let desc = "<unresolved>";
      if (f.name !== undefined) {
        desc = f.name!;
        if (f.file !== undefined) {
          desc +=
            f.line !== undefined
              ? ` at ${f.file!}:${f.line!}`
              : ` at ${f.file!}`;
        } else if (f.offset !== undefined) {
          desc += ` ${f.offset!}`;
        }
      } else if (f.file !== undefined) {
        desc = f.line !== undefined ? `${f.file!}:${f.line!}` : f.file!;
      }
      lines.push(`  ${idx}${f.address}  ${desc}`);
    }
  }
  return lines.join("\n") + "\n";
}

// Formats a symbolicated crash report as JSON.
export function formatCrashJson(report: Ref<SymbolicatedReport>): string {
  return (
    JSON.stringify(
      {
        fishc: report.fishc ?? null,
        buildId: report.buildId ?? null,
        loadAddress: report.loadAddress ?? null,
        binary: report.binary ?? null,
        debugInfo: report.debugInfo,
        namesTable: report.namesTable ?? null,
        signal: report.signal ?? null,
        message: report.message,
        frames: report.frames.map((f) => ({
          index: f.index,
          address: f.address,
          symbol: f.symbol ?? null,
          name: f.name ?? null,
          file: f.file ?? null,
          line: f.line ?? null,
          offset: f.offset ?? null,
          resolved: f.resolved,
        })),
      },
      null,
      2,
    ) + "\n"
  );
}
