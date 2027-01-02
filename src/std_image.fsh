// Saved std check image: builds, serializes, validates, and loads a compact versioned binary
// image of Fish's standard library declarations, checked prelude metadata, type records, and
// instance summaries. Shipped beside `bin/fishc` at `share/fishc/std.fshimg` (or overridden via
// `FISH_STD_IMAGE`) and strictly validated against `VERSION` and the SHA-256 of `STD_SOURCE` and
// `STD_MODULES`; any mismatch or corruption cleanly falls back to fresh std checking.
import { target } from "std:build";
import { createHash, randomUUID } from "std:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import { bodyOf, type ClassId, type InstanceId } from "./arenas.fsh";
import { check } from "./check.fsh";
import { VERSION } from "./commands.fsh";
import { newCompilation, newSession, type Session } from "./compilation.fsh";
import type { CompileError } from "./diag.fsh";
import { lowerNamespaces } from "./namespaces.fsh";
import { parse, parseRange, type Stmt } from "./parser.fsh";
import {
  renameJsonStatements,
  STD_BASE,
  STD_MODULES,
  STD_SOURCE,
  stdDeclaredNames,
  stdForeignSignature,
  stdSectionRanges,
} from "./std.fsh";

export const STD_IMAGE_MAGIC = "FSHSTD01";
export const STD_IMAGE_FORMAT: u32 = 1;
export const BUNDLED_STD_IMAGE_REL = join("share", "fishc", "std.fshimg");
export const STD_IMAGE_ENV = "FISH_STD_IMAGE";

// Symbol declaration kind tags stored in the binary image.
export const STD_SYM_FUNCTION: u8 = 0;
export const STD_SYM_CLASS: u8 = 1;
export const STD_SYM_INTERFACE: u8 = 2;
export const STD_SYM_TYPE_ALIAS: u8 = 3;
export const STD_SYM_ENUM: u8 = 4;
export const STD_SYM_VAR: u8 = 5;
export const STD_SYM_FOREIGN: u8 = 6;

// Symbol declaration flag bits.
export const STD_SYM_FLAG_FOREIGN: u8 = 1;
export const STD_SYM_FLAG_ASYNC: u8 = 2;
export const STD_SYM_FLAG_GENERIC: u8 = 4;
export const STD_SYM_FLAG_EXPORTED: u8 = 8;
export const STD_SYM_FLAG_ABSTRACT: u8 = 16;

// Type record kind tags.
export const STD_TYPE_CLASS: u8 = 0;
export const STD_TYPE_ENUM: u8 = 1;
export const STD_TYPE_INTERFACE: u8 = 2;
export const STD_TYPE_ALIAS: u8 = 3;

// Instance summary flag bits.
export const STD_INST_FLAG_FOREIGN: u8 = 1;
export const STD_INST_FLAG_ASYNC: u8 = 2;
export const STD_INST_FLAG_GENERIC: u8 = 4;
export const STD_INST_FLAG_METHOD: u8 = 8;

// Section summary flag bits.
export const STD_SEC_FLAG_INDEXED: u8 = 1;

const TRAILER_LEN: usize = 64;
const MAX_COUNT: u32 = 1_000_000;
const MAX_STR_LEN: u32 = 1_048_576;
const MAX_IMAGE_FILE_BYTES: i64 = 64 * 1024 * 1024;
const EAGER_INDEX_MAX_BYTES: usize = 24_576;

export type StdSectionSummary = {
  index: u32;
  start: u32;
  end: u32;
  flags: u8;
  stmtCount: u32;
  sha256: string;
  declaredNames: string[];
  foreignSignatures: [string, string][];
};

export type StdSymbolDecl = {
  name: string;
  kind: u8;
  start: u32;
  end: u32;
  flags: u8;
  typeParamCount: u16;
  paramCount: u16;
};

export type StdTypeRecord = {
  id: u32;
  kind: u8;
  name: string;
  fieldCount: u16;
  methodCount: u16;
  typeParamCount: u16;
};

export type StdInstanceSummary = {
  id: u32;
  bodyId: u32;
  name: string;
  owner: string;
  flags: u8;
  paramCount: u16;
};

export type StdCheckedMeta = {
  instanceCount: u32;
  bodyCount: u32;
  classCount: u32;
  localCount: u32;
  idsLast: u32;
};

export type StdModuleSummary = {
  name: string;
  sha256: string;
  exports: string[];
};

export type StdCheckImage = {
  format: u32;
  compilerVersion: string;
  stdDigest: string;
  targetFingerprint: string;
  sections: StdSectionSummary[];
  symbols: StdSymbolDecl[];
  types: StdTypeRecord[];
  instances: StdInstanceSummary[];
  checkedMeta: StdCheckedMeta;
  modules: StdModuleSummary[];
};

export type StdImageLoadResult = {
  ok: boolean;
  image?: StdCheckImage;
  reason: string;
};

// SHA-256 hex digest covering STD_SOURCE and every sorted (name, source) entry in STD_MODULES.
export function computeStdDigest(): string {
  let hash = createHash("sha256");
  hash.update("STD_SOURCE\0");
  hash.update(STD_SOURCE);
  hash.update("\0STD_MODULES\0");
  let names = Object.keys(STD_MODULES);
  names.sort();
  for (const name of names) {
    hash.update(name);
    hash.update("\0");
    hash.update(STD_MODULES[name] ?? "");
    hash.update("\0");
  }
  return hash.digest("hex");
}

// Target and feature fingerprint embedded in the image header.
export function currentTargetFingerprint(): string {
  return `${target.os}-${target.arch}`;
}

// Default bundled location beside `bin/fishc`: `<prefix>/share/fishc/std.fshimg`.
export function bundledStdImagePath(execPath: string = process.execPath): string {
  return join(dirname(execPath), "..", BUNDLED_STD_IMAGE_REL);
}

// Resolves which saved std image path to load on startup, if any.
// `FISH_STD_IMAGE` overrides the bundled path; setting it to `0`, `off`, or `none` disables
// auto-loading so callers can force fresh std checking.
export function resolveStdImagePath(
  execPath: string = process.execPath,
): string | undefined {
  const override = process.env[STD_IMAGE_ENV];
  if (override !== undefined && override !== "") {
    if (override === "0" || override === "off" || override === "none")
      return undefined;
    return override;
  }
  const bundled = bundledStdImagePath(execPath);
  return existsSync(bundled) ? bundled : undefined;
}

// Collects top-level symbol declaration metadata from a parsed statement.
function collectSymbolDecls(
  s: Ref<Stmt>,
  out: Mut<StdSymbolDecl[]>,
  exported: boolean,
  foreign: boolean,
): void {
  if (s.kind === "export") {
    collectSymbolDecls(s.body, out, true, foreign);
    return;
  }
  if (s.kind === "declare") {
    collectSymbolDecls(s.body, out, exported, true);
    return;
  }
  const relStart = (s.start >= STD_BASE ? s.start - STD_BASE : s.start) as u32;
  const relEnd = (s.end >= STD_BASE ? s.end - STD_BASE : s.end) as u32;
  let baseFlags: u8 = 0;
  if (foreign) baseFlags = (baseFlags | STD_SYM_FLAG_FOREIGN) as u8;
  if (exported) baseFlags = (baseFlags | STD_SYM_FLAG_EXPORTED) as u8;

  if (s.kind === "function") {
    let flags = baseFlags;
    if (s.body === undefined) flags = (flags | STD_SYM_FLAG_FOREIGN) as u8;
    if (s.async) flags = (flags | STD_SYM_FLAG_ASYNC) as u8;
    if (s.typeParams.length > 0) flags = (flags | STD_SYM_FLAG_GENERIC) as u8;
    out.push({
      name: s.name,
      kind: s.body === undefined ? STD_SYM_FOREIGN : STD_SYM_FUNCTION,
      start: relStart,
      end: relEnd,
      flags,
      typeParamCount: s.typeParams.length as u16,
      paramCount: s.params.length as u16,
    });
  } else if (s.kind === "class" && s.name !== undefined) {
    let flags = baseFlags;
    if (s.typeParams.length > 0) flags = (flags | STD_SYM_FLAG_GENERIC) as u8;
    if (s.abstract) flags = (flags | STD_SYM_FLAG_ABSTRACT) as u8;
    out.push({
      name: s.name,
      kind: STD_SYM_CLASS,
      start: relStart,
      end: relEnd,
      flags,
      typeParamCount: s.typeParams.length as u16,
      paramCount: 0,
    });
  } else if (s.kind === "interface") {
    let flags = baseFlags;
    if (s.typeParams.length > 0) flags = (flags | STD_SYM_FLAG_GENERIC) as u8;
    out.push({
      name: s.name,
      kind: STD_SYM_INTERFACE,
      start: relStart,
      end: relEnd,
      flags,
      typeParamCount: s.typeParams.length as u16,
      paramCount: 0,
    });
  } else if (s.kind === "typeAlias") {
    let flags = baseFlags;
    if (s.typeParams.length > 0) flags = (flags | STD_SYM_FLAG_GENERIC) as u8;
    out.push({
      name: s.name,
      kind: STD_SYM_TYPE_ALIAS,
      start: relStart,
      end: relEnd,
      flags,
      typeParamCount: s.typeParams.length as u16,
      paramCount: 0,
    });
  } else if (s.kind === "enum") {
    out.push({
      name: s.name,
      kind: STD_SYM_ENUM,
      start: relStart,
      end: relEnd,
      flags: baseFlags,
      typeParamCount: 0,
      paramCount: s.members.length as u16,
    });
  } else if (s.kind === "let") {
    for (const n of stdDeclaredNames(s)) {
      out.push({
        name: n,
        kind: STD_SYM_VAR,
        start: relStart,
        end: relEnd,
        flags: baseFlags,
        typeParamCount: 0,
        paramCount: 0,
      });
    }
  }
}

// Extracts top-level exported names from a std module source text via a fast line scan,
// avoiding full AST parsing of multi-megabyte std modules during image creation.
function extractModuleExports(src: string): string[] {
  let out: string[] = [];
  let seen = new Set<string>();
  const re =
    /^export\s+(?:declare\s+)?(?:async\s+)?(?:abstract\s+)?(?:function\*?|class|interface|type|enum|const|let)\s+([A-Za-z_$][A-Za-z0-9_$]*)/;
  for (const line of src.split("\n")) {
    if (!line.startsWith("export ")) continue;
    const m = re.exec(line);
    if (m !== null) {
      const name = m[1]!;
      if (!seen.has(name)) {
        seen.add(name);
        out.push(name);
      }
    }
  }
  return out;
}

// Builds a complete StdCheckImage by indexing std sections, checking the std prelude through
// the real Fish typechecker, and summarizing std modules.
/** @throws {CompileError} */
export function buildStdCheckImage(): StdCheckImage {
  const stdDigest = computeStdDigest();
  const targetFingerprint = currentTargetFingerprint();

  // 1. Index every section of STD_SOURCE in exact section order.
  const ranges = stdSectionRanges();
  let sections: StdSectionSummary[] = [];
  let symbols: StdSymbolDecl[] = [];
  let parseIds = { last: 0 as usize };

  for (const r of ranges) {
    const end = r.end < STD_SOURCE.length ? r.end : STD_SOURCE.length;
    const len = r.start < end ? end - r.start : 0;
    const slice = len > 0 ? STD_SOURCE.slice(r.start as i64, end as i64) : "";
    const sha256 = createHash("sha256").update(slice).digest("hex");
    let declaredNames: string[] = [];
    let foreignSignatures: [string, string][] = [];
    let stmtCount: u32 = 0;
    let flags: u8 = 0;

    // Always parse prelude (0), JSON sections (20, 21), AST (22), and small sections so stdFor
    // skips parsing unused sections like AST and JSON on every compilation.
    const shouldParse =
      len > 0 &&
      (r.index === 0 ||
        r.jsonRenamed ||
        r.index === 22 ||
        len <= EAGER_INDEX_MAX_BYTES);

    if (shouldParse) {
      let stmts = parseRange(STD_SOURCE, parseIds, r.start, end);
      lowerNamespaces(parseIds, stmts);
      if (r.jsonRenamed) renameJsonStatements(stmts);
      stmtCount = stmts.length as u32;
      flags = STD_SEC_FLAG_INDEXED;
      for (const s of stmts) {
        const names = stdDeclaredNames(s);
        const sig = stdForeignSignature(s);
        for (const n of names) {
          declaredNames.push(n);
          if (sig !== undefined) foreignSignatures.push([n, sig]);
        }
        if (r.index === 0) collectSymbolDecls(s, symbols, false, false);
      }
    } else if (len === 0) {
      flags = STD_SEC_FLAG_INDEXED;
    }

    sections.push({
      index: r.index as u32,
      start: r.start as u32,
      end: end as u32,
      flags,
      stmtCount,
      sha256,
      declaredNames,
      foreignSignatures,
    });
  }

  // 2. Run the real checker on a minimal program so the std prelude is checked end-to-end.
  let session = newSession();
  session.stdImageChecked = true;
  let compilation = newCompilation(session);
  const stub = parse("function main(): void {}\n", compilation.ids);
  const checked = check(compilation, stub, false, false, false);

  const arenas = checked.tables.arenas;
  const checkedMeta: StdCheckedMeta = {
    instanceCount: arenas.instanceCount() as u32,
    bodyCount: arenas.bodyCount() as u32,
    classCount: arenas.classCount() as u32,
    localCount: arenas.localCount() as u32,
    idsLast: checked.tables.ids.last as u32,
  };

  // Extract std class type records from the checked arenas.
  let types: StdTypeRecord[] = [];
  const totalClasses = arenas.classCount();
  for (let cid: usize = 1; cid <= totalClasses; cid++) {
    const cls = arenas.classOf(cid as ClassId);
    const node = arenas.classNodeOf(cid as ClassId);
    if (node.start < STD_BASE) continue;
    types.push({
      id: cid as u32,
      kind: STD_TYPE_CLASS,
      name: node.name ?? "",
      fieldCount: cls.fields.length as u16,
      methodCount: cls.methods.size as u16,
      typeParamCount: cls.scope.size as u16,
    });
  }

  // Build owner lookup from bodyId -> class name for std class methods and constructors.
  let bodyOwners = new Map<usize, string>();
  for (let cid: usize = 1; cid <= totalClasses; cid++) {
    const cls = arenas.classOf(cid as ClassId);
    const className = arenas.classNodeOf(cid as ClassId).name ?? "";
    bodyOwners.set(cls.constructor as usize, className);
    for (const [, bid] of cls.methods) bodyOwners.set(bid as usize, className);
    for (const [, bid] of cls.statics) bodyOwners.set(bid as usize, className);
    for (const [, bid] of cls.getters) bodyOwners.set(bid as usize, className);
    for (const [, bid] of cls.setters) bodyOwners.set(bid as usize, className);
  }

  // Extract checked std instance summaries.
  let instances: StdInstanceSummary[] = [];
  const totalInstances = arenas.instanceCount();
  for (let iid: usize = 1; iid <= totalInstances; iid++) {
    const inst = arenas.instanceOf(iid as InstanceId);
    const body = bodyOf(arenas, inst);
    if (body.start < STD_BASE) continue;
    const owner = bodyOwners.get(inst.body as usize) ?? "";
    let flags: u8 = 0;
    if (body.foreign === true) flags = (flags | STD_INST_FLAG_FOREIGN) as u8;
    if (body.async === true) flags = (flags | STD_INST_FLAG_ASYNC) as u8;
    if (inst.bindings.size > 0) flags = (flags | STD_INST_FLAG_GENERIC) as u8;
    if (owner !== "") flags = (flags | STD_INST_FLAG_METHOD) as u8;
    instances.push({
      id: iid as u32,
      bodyId: inst.body as u32,
      name: inst.symbol,
      owner,
      flags,
      paramCount: body.params.length as u16,
    });
  }

  // 3. Summarize all STD_MODULES in deterministic sorted order.
  let modules: StdModuleSummary[] = [];
  let modNames = Object.keys(STD_MODULES);
  modNames.sort();
  for (const name of modNames) {
    const src = STD_MODULES[name] ?? "";
    modules.push({
      name,
      sha256: createHash("sha256").update(src).digest("hex"),
      exports: extractModuleExports(src),
    });
  }

  return {
    format: STD_IMAGE_FORMAT,
    compilerVersion: VERSION,
    stdDigest,
    targetFingerprint,
    sections,
    symbols,
    types,
    instances,
    checkedMeta,
    modules,
  };
}

// Compact little-endian binary writer.
class BinWriter {
  out: u8[] = [];
  private encoder = new TextEncoder();

  writeBytes(this: Mut<this>, bytes: Ref<u8[]>): void {
    for (let i: usize = 0; i < bytes.length; i++) this.out.push(bytes[i]!);
  }

  writeU8(this: Mut<this>, v: u8): void {
    this.out.push(v);
  }

  writeU16(this: Mut<this>, v: u16): void {
    this.out.push((v & 0xff) as u8);
    this.out.push(((v >> 8) & 0xff) as u8);
  }

  writeU32(this: Mut<this>, v: u32): void {
    this.out.push((v & 0xff) as u8);
    this.out.push(((v >> 8) & 0xff) as u8);
    this.out.push(((v >> 16) & 0xff) as u8);
    this.out.push(((v >> 24) & 0xff) as u8);
  }

  writeString(this: Mut<this>, s: string): void {
    const raw = this.encoder.encode(s);
    this.writeU32(raw.length as u32);
    this.writeBytes(raw);
  }
}

// Strictly bounds-checked little-endian binary reader.
class BinReader {
  pos: usize = 0;
  limit: usize;
  err: string | undefined = undefined;
  private decoder = new TextDecoder();

  constructor(limit: usize) {
    this.limit = limit;
  }

  private need(this: Mut<this>, n: usize): boolean {
    if (this.err !== undefined) return false;
    if (n > this.limit || this.pos > this.limit - n) {
      this.err = `unexpected end of std image at offset ${this.pos}`;
      return false;
    }
    return true;
  }

  readU8(this: Mut<this>, bytes: Ref<u8[]>): u8 {
    if (!this.need(1)) return 0;
    const v = bytes[this.pos]!;
    this.pos += 1;
    return v;
  }

  readU16(this: Mut<this>, bytes: Ref<u8[]>): u16 {
    if (!this.need(2)) return 0;
    const b0 = bytes[this.pos]! as u16;
    const b1 = bytes[this.pos + 1]! as u16;
    this.pos += 2;
    return (b0 | (b1 << 8)) as u16;
  }

  readU32(this: Mut<this>, bytes: Ref<u8[]>): u32 {
    if (!this.need(4)) return 0;
    const b0 = bytes[this.pos]! as u32;
    const b1 = bytes[this.pos + 1]! as u32;
    const b2 = bytes[this.pos + 2]! as u32;
    const b3 = bytes[this.pos + 3]! as u32;
    this.pos += 4;
    return (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)) as u32;
  }

  readCount(this: Mut<this>, bytes: Ref<u8[]>, label: string): usize {
    const n = this.readU32(bytes);
    if (this.err !== undefined) return 0;
    if (n > MAX_COUNT) {
      this.err = `std image ${label} count ${n} exceeds limit`;
      return 0;
    }
    return n as usize;
  }

  readString(this: Mut<this>, bytes: Ref<u8[]>): string {
    const len = this.readU32(bytes);
    if (this.err !== undefined) return "";
    if (len > MAX_STR_LEN) {
      this.err = `std image string length ${len} exceeds limit`;
      return "";
    }
    const n = len as usize;
    if (!this.need(n)) return "";
    if (n === 0) return "";
    let slice: u8[] = [];
    for (let i: usize = 0; i < n; i++) slice.push(bytes[this.pos + i]!);
    this.pos += n;
    return this.decoder.decode(slice);
  }
}

// Encodes a StdCheckImage into its compact binary representation with a trailing SHA-256 trailer.
export function encodeStdCheckImage(image: Ref<StdCheckImage>): u8[] {
  let w = new BinWriter();
  const magic = new TextEncoder().encode(STD_IMAGE_MAGIC);
  w.writeBytes(magic);
  w.writeU32(image.format);
  w.writeString(image.compilerVersion);
  w.writeString(image.stdDigest);
  w.writeString(image.targetFingerprint);

  w.writeU32(image.sections.length as u32);
  for (const sec of image.sections) {
    w.writeU32(sec.index);
    w.writeU32(sec.start);
    w.writeU32(sec.end);
    w.writeU8(sec.flags);
    w.writeU32(sec.stmtCount);
    w.writeString(sec.sha256);
    w.writeU32(sec.declaredNames.length as u32);
    for (const n of sec.declaredNames) w.writeString(n);
    w.writeU32(sec.foreignSignatures.length as u32);
    for (const [fnName, sig] of sec.foreignSignatures) {
      w.writeString(fnName);
      w.writeString(sig);
    }
  }

  w.writeU32(image.symbols.length as u32);
  for (const sym of image.symbols) {
    w.writeString(sym.name);
    w.writeU8(sym.kind);
    w.writeU32(sym.start);
    w.writeU32(sym.end);
    w.writeU8(sym.flags);
    w.writeU16(sym.typeParamCount);
    w.writeU16(sym.paramCount);
  }

  w.writeU32(image.types.length as u32);
  for (const t of image.types) {
    w.writeU32(t.id);
    w.writeU8(t.kind);
    w.writeString(t.name);
    w.writeU16(t.fieldCount);
    w.writeU16(t.methodCount);
    w.writeU16(t.typeParamCount);
  }

  w.writeU32(image.instances.length as u32);
  for (const inst of image.instances) {
    w.writeU32(inst.id);
    w.writeU32(inst.bodyId);
    w.writeString(inst.name);
    w.writeString(inst.owner);
    w.writeU8(inst.flags);
    w.writeU16(inst.paramCount);
  }

  w.writeU32(image.checkedMeta.instanceCount);
  w.writeU32(image.checkedMeta.bodyCount);
  w.writeU32(image.checkedMeta.classCount);
  w.writeU32(image.checkedMeta.localCount);
  w.writeU32(image.checkedMeta.idsLast);

  w.writeU32(image.modules.length as u32);
  for (const m of image.modules) {
    w.writeString(m.name);
    w.writeString(m.sha256);
    w.writeU32(m.exports.length as u32);
    for (const ex of m.exports) w.writeString(ex);
  }

  const trailerHex = createHash("sha256").update(w.out.clone()).digest("hex");
  const trailerBytes = new TextEncoder().encode(trailerHex);
  w.writeBytes(trailerBytes);
  return w.out;
}

// Decodes and strictly validates a binary StdCheckImage. Any magic, version, digest, target,
// checksum, bounds, or trailing-byte mismatch returns `{ ok: false, reason }` without throwing.
export function decodeStdCheckImage(
  bytes: Ref<u8[]>,
  expectedVersion: string = VERSION,
  expectedDigest: string = computeStdDigest(),
  expectedTarget: string = currentTargetFingerprint(),
): StdImageLoadResult {
  const magicBytes = new TextEncoder().encode(STD_IMAGE_MAGIC);
  const minLen: usize = magicBytes.length + 4 + TRAILER_LEN;
  if (bytes.length < minLen) {
    return {
      ok: false,
      reason: `std image too small (${bytes.length} bytes, minimum ${minLen})`,
    };
  }

  for (let i: usize = 0; i < magicBytes.length; i++) {
    if (bytes[i]! !== magicBytes[i]!) {
      return { ok: false, reason: "invalid std image magic header" };
    }
  }

  // Verify the trailing 64-byte hex SHA-256 over the entire header and payload before decoding.
  const payloadEnd: usize = bytes.length - TRAILER_LEN;
  let payloadBytes: u8[] = [];
  for (let i: usize = 0; i < payloadEnd; i++) payloadBytes.push(bytes[i]!);
  let trailerBytes: u8[] = [];
  for (let i: usize = payloadEnd; i < bytes.length; i++)
    trailerBytes.push(bytes[i]!);
  const expectedTrailer = createHash("sha256")
    .update(payloadBytes)
    .digest("hex");
  const actualTrailer = new TextDecoder().decode(trailerBytes);
  if (actualTrailer !== expectedTrailer) {
    return { ok: false, reason: "std image integrity checksum mismatch" };
  }

  let r = new BinReader(payloadEnd);
  r.pos = magicBytes.length;

  const format = r.readU32(bytes);
  if (r.err !== undefined) return { ok: false, reason: r.err! };
  if (format !== STD_IMAGE_FORMAT) {
    return {
      ok: false,
      reason: `unsupported std image format ${format} (expected ${STD_IMAGE_FORMAT})`,
    };
  }

  const compilerVersion = r.readString(bytes);
  const stdDigest = r.readString(bytes);
  const targetFingerprint = r.readString(bytes);
  if (r.err !== undefined) return { ok: false, reason: r.err! };

  if (expectedVersion !== "" && compilerVersion !== expectedVersion) {
    return {
      ok: false,
      reason: `std image compiler version mismatch (got ${compilerVersion}, expected ${expectedVersion})`,
    };
  }
  if (expectedDigest !== "" && stdDigest !== expectedDigest) {
    return {
      ok: false,
      reason: `std image digest mismatch (got ${stdDigest}, expected ${expectedDigest})`,
    };
  }
  if (expectedTarget !== "" && targetFingerprint !== expectedTarget) {
    return {
      ok: false,
      reason: `std image target mismatch (got ${targetFingerprint}, expected ${expectedTarget})`,
    };
  }

  const sectionCount = r.readCount(bytes, "section");
  if (r.err !== undefined) return { ok: false, reason: r.err! };
  let sections: StdSectionSummary[] = [];
  for (let i: usize = 0; i < sectionCount; i++) {
    const index = r.readU32(bytes);
    const start = r.readU32(bytes);
    const end = r.readU32(bytes);
    const flags = r.readU8(bytes);
    const stmtCount = r.readU32(bytes);
    const sha256 = r.readString(bytes);
    const declCount = r.readCount(bytes, "section declaredNames");
    if (r.err !== undefined) return { ok: false, reason: r.err! };
    let declaredNames: string[] = [];
    for (let j: usize = 0; j < declCount; j++) {
      declaredNames.push(r.readString(bytes));
      if (r.err !== undefined) return { ok: false, reason: r.err! };
    }
    const sigCount = r.readCount(bytes, "section foreignSignatures");
    if (r.err !== undefined) return { ok: false, reason: r.err! };
    let foreignSignatures: [string, string][] = [];
    for (let j: usize = 0; j < sigCount; j++) {
      const fnName = r.readString(bytes);
      const sig = r.readString(bytes);
      if (r.err !== undefined) return { ok: false, reason: r.err! };
      foreignSignatures.push([fnName, sig]);
    }
    sections.push({
      index,
      start,
      end,
      flags,
      stmtCount,
      sha256,
      declaredNames,
      foreignSignatures,
    });
  }

  const expectedRanges = stdSectionRanges();
  if (sections.length !== expectedRanges.length) {
    return {
      ok: false,
      reason: `std image section count mismatch (got ${sections.length}, expected ${expectedRanges.length})`,
    };
  }
  for (let i: usize = 0; i < expectedRanges.length; i++) {
    const wantStart = expectedRanges[i]!.start;
    const rawEnd = expectedRanges[i]!.end;
    const wantEnd = rawEnd < STD_SOURCE.length ? rawEnd : STD_SOURCE.length;
    if (
      sections[i]!.index !== (i as u32) ||
      sections[i]!.start !== (wantStart as u32) ||
      sections[i]!.end !== (wantEnd as u32)
    ) {
      return {
        ok: false,
        reason: `std image section ${i} range mismatch (got ${sections[i]!.index}:${sections[i]!.start}..${sections[i]!.end}, expected ${i}:${wantStart}..${wantEnd})`,
      };
    }
  }

  const symbolCount = r.readCount(bytes, "symbol");
  if (r.err !== undefined) return { ok: false, reason: r.err! };
  let symbols: StdSymbolDecl[] = [];
  for (let i: usize = 0; i < symbolCount; i++) {
    const name = r.readString(bytes);
    const kind = r.readU8(bytes);
    const start = r.readU32(bytes);
    const end = r.readU32(bytes);
    const flags = r.readU8(bytes);
    const typeParamCount = r.readU16(bytes);
    const paramCount = r.readU16(bytes);
    if (r.err !== undefined) return { ok: false, reason: r.err! };
    symbols.push({
      name,
      kind,
      start,
      end,
      flags,
      typeParamCount,
      paramCount,
    });
  }

  const typeCount = r.readCount(bytes, "type");
  if (r.err !== undefined) return { ok: false, reason: r.err! };
  let types: StdTypeRecord[] = [];
  for (let i: usize = 0; i < typeCount; i++) {
    const id = r.readU32(bytes);
    const kind = r.readU8(bytes);
    const name = r.readString(bytes);
    const fieldCount = r.readU16(bytes);
    const methodCount = r.readU16(bytes);
    const typeParamCount = r.readU16(bytes);
    if (r.err !== undefined) return { ok: false, reason: r.err! };
    types.push({
      id,
      kind,
      name,
      fieldCount,
      methodCount,
      typeParamCount,
    });
  }

  const instanceCount = r.readCount(bytes, "instance");
  if (r.err !== undefined) return { ok: false, reason: r.err! };
  let instances: StdInstanceSummary[] = [];
  for (let i: usize = 0; i < instanceCount; i++) {
    const id = r.readU32(bytes);
    const bodyId = r.readU32(bytes);
    const name = r.readString(bytes);
    const owner = r.readString(bytes);
    const flags = r.readU8(bytes);
    const paramCount = r.readU16(bytes);
    if (r.err !== undefined) return { ok: false, reason: r.err! };
    instances.push({
      id,
      bodyId,
      name,
      owner,
      flags,
      paramCount,
    });
  }

  const checkedMeta: StdCheckedMeta = {
    instanceCount: r.readU32(bytes),
    bodyCount: r.readU32(bytes),
    classCount: r.readU32(bytes),
    localCount: r.readU32(bytes),
    idsLast: r.readU32(bytes),
  };
  if (r.err !== undefined) return { ok: false, reason: r.err! };

  const moduleCount = r.readCount(bytes, "module");
  if (r.err !== undefined) return { ok: false, reason: r.err! };
  let modules: StdModuleSummary[] = [];
  for (let i: usize = 0; i < moduleCount; i++) {
    const name = r.readString(bytes);
    const sha256 = r.readString(bytes);
    const exportCount = r.readCount(bytes, "module exports");
    if (r.err !== undefined) return { ok: false, reason: r.err! };
    let exports: string[] = [];
    for (let j: usize = 0; j < exportCount; j++) {
      exports.push(r.readString(bytes));
      if (r.err !== undefined) return { ok: false, reason: r.err! };
    }
    modules.push({ name, sha256, exports });
  }

  if (r.pos !== payloadEnd) {
    return {
      ok: false,
      reason: `std image has ${payloadEnd - r.pos} unexpected trailing byte(s)`,
    };
  }

  return {
    ok: true,
    reason: "",
    image: {
      format,
      compilerVersion,
      stdDigest,
      targetFingerprint,
      sections,
      symbols,
      types,
      instances,
      checkedMeta,
      modules,
    },
  };
}

// Writes a StdCheckImage atomically to `path` via a sibling temporary file and rename.
/** @throws {CompileError | IoError} */
export function writeStdCheckImage(
  path: string,
  given?: StdCheckImage,
): { image: StdCheckImage; byteLength: usize } {
  const image = given !== undefined ? given! : buildStdCheckImage();
  const bytes = encodeStdCheckImage(image);
  const byteLength = bytes.length;
  const parent = dirname(path);
  if (parent !== "" && parent !== ".") mkdirSync(parent, { recursive: true });
  const temp = `${path}.${randomUUID()}`;
  try {
    writeFileSync(temp, bytes);
    renameSync(temp, path);
  } catch (e) {
    try {
      rmSync(temp, { force: true });
    } catch (_ignore) {}
    throw e;
  }
  return { image, byteLength };
}

// Loads and validates a saved StdCheckImage from `path`. Never throws; returns `{ ok: false }`
// on missing file, I/O error, or validation failure so callers cleanly fall back to fresh std.
export function loadStdCheckImage(
  path: string,
  expectedVersion: string = VERSION,
  expectedDigest: string = computeStdDigest(),
  expectedTarget: string = currentTargetFingerprint(),
): StdImageLoadResult {
  try {
    if (!existsSync(path))
      return { ok: false, reason: `std image not found at ${path}` };
    const st = statSync(path);
    if (!st.isFile() || st.size === 0)
      return { ok: false, reason: `std image at ${path} is empty or not a file` };
    if (st.size > MAX_IMAGE_FILE_BYTES)
      return {
        ok: false,
        reason: `std image at ${path} exceeds maximum size of ${MAX_IMAGE_FILE_BYTES} bytes`,
      };
    const bytes = readFileSync(path);
    return decodeStdCheckImage(
      bytes,
      expectedVersion,
      expectedDigest,
      expectedTarget,
    );
  } catch (e) {
    return { ok: false, reason: `failed to read std image: ${e.message}` };
  }
}

// Attaches a validated StdCheckImage to `session` when available on disk (from `explicitPath`,
// `$FISH_STD_IMAGE`, or `<prefix>/share/fishc/std.fshimg`). Returns true when attached, false
// when unavailable or invalid (cleanly falling back to fresh std checking).
export function attachStdImage(
  session: Mut<Session>,
  explicitPath?: string,
): boolean {
  if (session.stdImage !== undefined) return true;
  if (session.stdImageChecked === true && explicitPath === undefined)
    return false;
  session.stdImageChecked = true;
  const path = explicitPath ?? resolveStdImagePath();
  if (path === undefined) return false;
  const loaded = loadStdCheckImage(path);
  if (loaded.ok && loaded.image !== undefined) {
    session.stdImage = loaded.image!;
    return true;
  }
  return false;
}
